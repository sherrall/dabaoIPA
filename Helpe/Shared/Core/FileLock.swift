//
//  FileLock.swift
//  Shared/Core
//
//  跨进程互斥（架构 §2.3 (b)）。三层，缺一不可：
//  1. `open` + `fcntl(F_SETLK)` 建议锁 —— 跨进程有效（App Group 容器上可用，比 NSFileCoordinator 可测）；
//  2. **进程内每把锁唯一 fd**（`LockRegistry` 单例持有，永不关闭）——
//     因为 fcntl 锁是进程级的：同进程内任何 fd 关闭都会释放该文件的**全部**锁；
//  3. 同进程内再一层串行队列 —— fcntl 锁对同进程的两个线程不互斥。
//
//  ⚠️ 纪律（违反即死锁）：
//  - 临界区内禁止再获取同名锁 → `LockRegistry` 用 `DispatchSpecificKey` 检测并抛 `lockReentrancy`；
//  - 本项目**所有写事务统一只拿 `state` 这一把大锁**（写入总量 < 100 KB，耗时 < 5 ms），
//    跨文件事务因此天然原子，也不存在锁顺序问题（详见 Shared/Repositories 的说明）。
//

import Foundation

// MARK: - 锁名

enum LockName: String, CaseIterable, Sendable {
    /// 跨文件写事务的唯一大锁（本项目实际使用的写锁）
    case state = "state.lock"
    /// 保留：仅在「单文件独立写」场景使用（当前实现统一走 state，见文件头说明）
    case ledger = "ledger.lock"
    case pacts = "pacts.lock"
    case settings = "settings.lock"
}

// MARK: - POSIX 锁

/// 一个锁文件对应一个 `FileLock` 实例，实例的生命周期 = 进程生命周期（由 LockRegistry 持有）。
final class FileLock {

    private let fd: Int32
    private let path: String

    init(path: String) throws {
        let descriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            throw AppError.storage(.lockOpenFailed(path: path, errnoValue: errno))
        }
        self.fd = descriptor
        self.path = path
    }

    deinit {
        // 只有进程退出或 Registry 释放时才会走到这里；关闭 fd 会释放该文件全部锁，
        // 所以正常路径下 Registry 永不释放 Entry。
        close(fd)
    }

    /// 独占加锁；轮询间隔 5 ms，超时抛 `lockTimeout`。
    func acquire(timeout: TimeInterval) throws {
        let deadline = DispatchTime.now() + .milliseconds(Int(max(0, timeout) * 1000))
        var request = FileLock.makeFlock(Int16(F_WRLCK))

        while true {
            if fcntl(fd, F_SETLK, &request) != -1 {
                return
            }
            let code = errno
            let isBusy = (code == EWOULDBLOCK || code == EAGAIN || code == EACCES || code == EINTR)
            if !isBusy {
                throw AppError.storage(.lockOpenFailed(path: path, errnoValue: code))
            }
            if DispatchTime.now() >= deadline {
                throw AppError.storage(.lockTimeout(lock: path, timeout: timeout))
            }
            usleep(5_000)
        }
    }

    func release() {
        var request = FileLock.makeFlock(Int16(F_UNLCK))
        _ = fcntl(fd, F_SETLK, &request)
    }

    private static func makeFlock(_ type: Int16) -> flock {
        var spec = flock()
        spec.l_type = type
        spec.l_whence = Int16(SEEK_SET)
        spec.l_start = 0
        spec.l_len = 0
        spec.l_pid = 0
        return spec
    }
}

// MARK: - 进程内注册表（唯一 fd + 串行队列 + 重入检测）

final class LockRegistry {

    static let shared = LockRegistry()

    private struct Entry {
        let fileLock: FileLock
        let queue: DispatchQueue
        let specificKey: DispatchSpecificKey<UInt8>
    }

    private let tableLock = NSLock()
    private var entries: [String: Entry] = [:]

    private init() {}

    /// 在指定锁文件上执行临界区。
    /// - Parameters:
    ///   - name: 锁名（决定 fd 唯一性与进程内串行队列）
    ///   - url: 锁文件绝对路径
    ///   - timeout: 等锁超时（默认 2 s，见 `FileStoring` 的便利重载）
    func withLock<T>(_ name: LockName, url: URL, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        let entry = try entry(for: name, url: url)

        // 进程内重入检测：若当前已在同名串行队列上执行，说明临界区里又拿了同一把锁（必自死锁）
        if DispatchQueue.getSpecific(key: entry.specificKey) != nil {
            throw AppError.storage(.lockReentrancy(lock: name.rawValue))
        }

        return try entry.queue.sync {
            guard DispatchQueue.getSpecific(key: entry.specificKey) != nil else {
                // setSpecific 在 entry 创建时已注册，这里只是防御性断言（不成立说明队列配置被改坏）
                throw AppError.storage(.lockReentrancy(lock: name.rawValue))
            }
            try entry.fileLock.acquire(timeout: timeout)
            defer { entry.fileLock.release() }
            return try body()
        }
    }

    private func entry(for name: LockName, url: URL) throws -> Entry {
        tableLock.lock()
        defer { tableLock.unlock() }

        // ⚠️ key 必须含绝对路径：同进程可能同时存在多个 store（Preview / 单测 / 备份导出各自一个
        // rootURL）。只按锁名索引会让第二个 store 拿到第一个 store 的 fd ——
        // 锁加在错误的文件上，表现为「测试偶发通过、预览偶发卡住」。
        let key = "\(name.rawValue)|\(url.path)"

        if let existing = entries[key] {
            return existing
        }

        let queue = DispatchQueue(label: "local.helpe.lock.\(name.rawValue).\(url.path.hashValue)")
        let specificKey = DispatchSpecificKey<UInt8>()
        queue.setSpecific(key: specificKey, value: 1)

        let fileLock = try FileLock(path: url.path)
        let entry = Entry(fileLock: fileLock, queue: queue, specificKey: specificKey)
        entries[key] = entry
        return entry
    }

    /// 仅供测试重置（正常路径不调用）
    func resetForTesting() {
        tableLock.lock()
        defer { tableLock.unlock() }
        entries.removeAll()
    }
}
