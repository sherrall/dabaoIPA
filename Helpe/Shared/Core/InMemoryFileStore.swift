//
//  InMemoryFileStore.swift
//  Shared/Core
//
//  内存版 `FileStoring`：给 SwiftUI Preview、`AppEnvironment.preview()` 与单测用。
//
//  行为对齐真实实现：
//  - 覆盖写时保留上一版到 `<key>.bak`（这样「读到损坏文件回退 .bak」的用例也能测）；
//  - `read` / `readData` 都具备 `.bak` 回退（与 `AtomicJSONStore` 同语义）；
//  - `childFileNames` 只返回直接子项（不递归）；
//  - 锁用 `NSRecursiveLock`（同进程可重入；测试里故意嵌套也不死锁，真实实现则会抛 lockReentrancy）。
//
//  🔍 锁探针（审阅 R7）：本类型额外记录「这次读有没有发生在 `withLock` 临界区内」。
//  目的：把 D1 这类**并发缺陷**从「靠人看代码」变成「回退必红」。
//      `_ = try env.reconciler.runIfNeeded()`
//      `XCTAssertFalse(store.unlockedReads.contains(Paths.pactsFile), "孤儿判定必须在锁内读 pacts.json")`
//  谁把 `allEntries()` / `pactsRepo.all()` 挪出临界区，这条断言立刻变红。
//
//  ⚠️ 探针只在内存实现里存在，不污染 `FileStoring` 协议（生产实现不需要为测试付成本）。
//

import Foundation

// MARK: - 探针协议

/// 实现者可以回答「现在处于第几层锁内」。没有探针能力的存储返回 0（= 未知，不当失败）。
protocol LockDepthProbing: AnyObject {
    var lockDepth: Int { get }
}

final class InMemoryFileStore: FileStoring, LockDepthProbing {

    let rootURL: URL

    private let lock = NSRecursiveLock()
    private var files: [String: Data] = [:]
    private var directories: Set<String> = []

    // MARK: 锁探针状态（仅测试可见）

    /// 当前 `withLock` 嵌套深度（0 = 不在临界区）
    private(set) var lockDepth = 0
    /// 在锁内发生的读（相对路径，含 `.bak` 与目录枚举）
    private(set) var lockedReads: [String] = []
    /// 在锁外发生的读 —— **D1 的判据就是「这里不该出现 pacts.json」**
    private(set) var unlockedReads: [String] = []
    /// 显式 `assertInLock` 的违规记录（应为空；非空即代码结构被破坏）
    private(set) var lockViolations: [String] = []

    /// 🔬 并发注入钩子：**锁外读**之后立刻回调（参数是刚读的相对路径）。
    ///
    /// 用途：模拟「读到旧快照 → 别人插进来一次写 → 我们按旧快照动手」的窗口，
    /// 这条窗口是 CAS / 锁外判定的唯一风险面，而它**单线程天然复现不了**。
    /// 三条注意点：
    ///   ① 回调在**释放内部锁之后**执行 —— 否则注入的 append 会撞自己的锁；
    ///   ② 回调里可以再调 repository（此时 `lockDepth == 0`），这正是要模拟的场景；
    ///   ③ 回调触发一次后自动置空，避免递归触发。
    var afterUnlockedRead: ((String) -> Void)?
    /// 同上，但**只在读到指定路径时**触发（且只触发一次）。
    /// 为什么需要它：通用钩子会被「第一个锁外读」吃掉（比如 `selection.load()`），
    /// 于是想卡 `pacts.json` 的用例根本等不到那一刻。
    private var afterUnlockedReadOfPath: (path: String, action: () -> Void)?

    /// 装一个「读到 `path` 之后触发一次」的注入钩子
    func injectAfterUnlockedRead(of path: String, _ action: @escaping () -> Void) {
        afterUnlockedReadOfPath = (path, action)
    }

    init(rootURL: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("helpe-memory-\(UUID().uuidString)", isDirectory: true)) {
        self.rootURL = rootURL
    }

    // MARK: 路径

    func ensureDirectories() throws {
        lock.lock()
        defer { lock.unlock() }
        directories.insert(Paths.dataDirectory)
        directories.insert(Paths.locksDirectory)
        directories.insert(Paths.archiveDirectory)
        directories.insert(Paths.outboxDirectory)
    }

    func url(_ relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath)
    }

    func exists(_ relativePath: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return files[relativePath] != nil
    }

    // MARK: 读

    func read<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T? {
        let wasLocked = recordRead(relativePath)
        lock.lock()
        let primary = files[relativePath]
        let backup = files[relativePath + ".bak"]
        lock.unlock()
        fireUnlockedReadHook(relativePath, wasLocked: wasLocked)

        if let data = primary, let value = JSONCoding.decodeIfPossible(type, from: data) {
            return value
        }
        if let data = backup, let value = JSONCoding.decodeIfPossible(type, from: data) {
            return value
        }
        if primary != nil || backup != nil {
            throw AppError.decode(T.self, path: relativePath)
        }
        return nil
    }

    /// 原始字节读取。与 `AtomicJSONStore` 对齐：**自带 `.bak` 回退**（原语的属性，不是重载的属性）。
    func readData(_ relativePath: String) throws -> Data? {
        let wasLocked = recordRead(relativePath)
        lock.lock()
        let primary = files[relativePath]
        let backup = files[relativePath + ".bak"]
        lock.unlock()
        fireUnlockedReadHook(relativePath, wasLocked: wasLocked)
        if let primary { return primary }
        return backup
    }

    // MARK: 写

    func write<T: Encodable>(_ value: T, to relativePath: String) throws {
        let data: Data
        do {
            data = try JSONCoding.encoder().encode(value)
        } catch {
            throw AppError.decode(T.self, path: relativePath)
        }
        try writeData(data, to: relativePath)
    }

    func writeData(_ data: Data, to relativePath: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let previous = files[relativePath] {
            files[relativePath + ".bak"] = previous
        }
        files[relativePath] = data
    }

    func remove(_ relativePath: String) throws {
        lock.lock()
        defer { lock.unlock() }
        files.removeValue(forKey: relativePath)
        files.removeValue(forKey: relativePath + ".bak")
    }

    func childFileNames(_ relativeDirectory: String) throws -> [String] {
        recordRead(relativeDirectory)
        lock.lock()
        defer { lock.unlock() }
        let prefix = relativeDirectory.hasSuffix("/") ? relativeDirectory : relativeDirectory + "/"
        var names: Set<String> = []
        for key in files.keys where key.hasPrefix(prefix) {
            let rest = String(key.dropFirst(prefix.count))
            guard !rest.isEmpty else { continue }
            if let slashIndex = rest.firstIndex(of: "/") {
                // 有子目录：返回目录名（模拟真实目录结构）
                names.insert(String(rest[rest.startIndex..<slashIndex]))
            } else {
                names.insert(rest)
            }
        }
        return names.filter { !$0.hasPrefix(".") }.sorted()
    }

    // MARK: 锁

    func withLock<T>(_ name: LockName, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        lock.lock()
        lockDepth += 1
        defer {
            lockDepth -= 1
            lock.unlock()
        }
        return try body()
    }

    // MARK: 测试辅助

    /// 直接注入一份「损坏的原始字节」（验证 .bak 回退）
    func injectRaw(_ data: Data, at relativePath: String) {
        lock.lock()
        defer { lock.unlock() }
        files[relativePath] = data
    }

    /// 只删主文件、**保留 `.bak`**（模拟「主文件被截断/丢失」——验证 `readData` 的回退能力）。
    /// 生产语义的 `remove` 会连 `.bak` 一起清，所以这里必须是独立入口。
    func removeRawFile(_ relativePath: String) {
        lock.lock()
        defer { lock.unlock() }
        files.removeValue(forKey: relativePath)
    }

    var allKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return files.keys.sorted()
    }

    /// 重置探针记录（每个用例开头调用，避免跨用例串味）
    func resetProbes() {
        lock.lock()
        defer { lock.unlock() }
        lockedReads.removeAll()
        unlockedReads.removeAll()
        lockViolations.removeAll()
        afterUnlockedRead = nil
        afterUnlockedReadOfPath = nil
    }

    // MARK: 探针私有

    /// ⚠️ 必须在 `lock.lock()` **之前**调用（并返回「当时是否在临界区内」），
    /// 这样读记录与并发注入钩子都基于「读发起时」的持锁状态。
    @discardableResult
    private func recordRead(_ relativePath: String) -> Bool {
        let wasLocked = lockDepth > 0
        if wasLocked {
            lockedReads.append(relativePath)
        } else {
            unlockedReads.append(relativePath)
        }
        return wasLocked
    }

    /// 锁外读之后的注入点（只在 `lockDepth == 0` 时触发，且每个钩子只触发一次）
    private func fireUnlockedReadHook(_ relativePath: String, wasLocked: Bool) {
        guard !wasLocked else { return }
        // 先摘钩子再调用：注入的写会再次触发读，不摘就会自我递归
        if let armed = afterUnlockedReadOfPath, armed.path == relativePath {
            afterUnlockedReadOfPath = nil
            armed.action()
            return
        }
        if let hook = afterUnlockedRead {
            afterUnlockedRead = nil
            hook(relativePath)
        }
    }
}

// MARK: - Repository 侧的显式断言（审阅 R7）

extension FileStoring {

    /// 断言「这次读发生在 `state` 锁内」。
    ///
    /// - 生产实现：没有探针能力 → 直接返回（零成本）。
    /// - 内存实现：深度为 0 时记一条违规，测试用 `XCTAssertNoLockViolations` 断言为空。
    ///
    /// 用法（放在**临界区闭包内部**，紧跟那次读）：
    /// ```swift
    /// try storage.withLock(.state) {
    ///     storage.assertInLock(Paths.pactsFile, "孤儿判定读 pacts.json")
    ///     let pacts = try pactsRepo.all()
    /// }
    /// ```
    /// 若有人把读挪出闭包而又忘了挪断言，深度为 0 → 违规记录 → 红。
    func assertInLock(
        _ path: String,
        _ note: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        #if DEBUG
        guard let probe = self as? LockDepthProbing, probe.lockDepth == 0 else { return }
        let detail = "\(path) 的读发生在 state 锁之外（\(note())）@ \(file):\(line)"
        Log.storage.fault("锁纪律违规：\(detail, privacy: .public)")
        (self as? InMemoryFileStore)?.recordViolation(detail)
        #endif
    }
}

extension InMemoryFileStore {

    fileprivate func recordViolation(_ detail: String) {
        lock.lock()
        defer { lock.unlock() }
        lockViolations.append(detail)
    }
}
