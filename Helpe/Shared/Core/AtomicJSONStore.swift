//
//  AtomicJSONStore.swift
//  Shared/Core
//
//  唯一的文件原语（架构 §2.3）。**这是全项目唯一允许使用 FileManager 的文件之一**
//  （另一个是 `Paths` 不含 IO，`SystemClock` 只用 ProcessInfo）。
//
//  写入流程（顺序不可换）：
//    写临时文件 → fsync(synchronize) → replaceItemAt(backupItemName:) 原子替换并保留 .bak
//  读取流程：
//    读主文件 → **IO 失败或文件缺失**回退 `.bak`（上一版仍是一致的快照）→ 都失败才抛错
//    解码失败时的 `.bak` 回退在 `read<T>` 里做（它才拿得到泛型类型）
//
//  ⚠️ 纪律：`.bak` 回退是**原语自身的属性**，不是某个便利重载的属性。
//  `readData` 与 `read<T>` 都必须具备回退能力 —— 否则任何走 `readData` 的调用点
//  都会在文件损坏时静默拿到 nil（历史事故：selection.json 损坏 → 空 selection → 盾不下发）。
//
//  ⚠️ 为什么不用 `UserDefaults(suiteName:)` 存状态：cfprefsd 跨进程可见性有延迟且
//  没有比较交换语义，两个进程同时读改写必丢更新（架构 §2.1 第 2 条）。
//

import Foundation

// MARK: - FileStoring 协议（架构 §7）

protocol FileStoring: AnyObject {

    var rootURL: URL { get }

    func ensureDirectories() throws

    func url(_ relativePath: String) -> URL
    func exists(_ relativePath: String) -> Bool

    func read<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T?
    func write<T: Encodable>(_ value: T, to relativePath: String) throws

    /// 原始字节（备份 / 校验用）
    func readData(_ relativePath: String) throws -> Data?
    func writeData(_ data: Data, to relativePath: String) throws
    func remove(_ relativePath: String) throws

    /// 目录下的文件名（不含子目录递归），已排序；用于遍历账本分片
    func childFileNames(_ relativeDirectory: String) throws -> [String]

    /// 跨进程独占临界区；`name` 决定用哪把锁文件
    func withLock<T>(_ name: LockName, timeout: TimeInterval, _ body: () throws -> T) throws -> T
}

enum FileStoringDefaults {
    /// 默认等锁超时（架构 §2.3：5 ms 轮询，最多 2 s）
    static let lockTimeout: TimeInterval = 2

    /// 扩展进程的等锁超时（150 ms）。
    /// ⚠️ 为什么必须短：ShieldAction 整个回调预算只有 ~2 s，而系统在超时后会**直接杀掉扩展进程**。
    /// 等满 2 s 再抛错 = 用户点了「继续立约」毫无反应。扩展宁可放弃写入意图，也必须按时回调。
    static let extensionLockTimeout: TimeInterval = 0.15
}

extension FileStoring {

    /// 便利重载：协议要求里不能带默认参数，所以在扩展里给默认超时。
    func withLock<T>(_ name: LockName, _ body: () throws -> T) throws -> T {
        try withLock(name, timeout: FileStoringDefaults.lockTimeout, body)
    }
}

// MARK: - 实现

final class AtomicJSONStore: FileStoring {

    let rootURL: URL

    private let fileManager = FileManager.default

    /// 生产路径：App Group 容器。
    /// ⚠️ Phase 0 V2：伪签名下 `containerURL` 有可能返回 nil，此时退化为 App 沙盒目录并记错误日志
    /// （功能降级为「扩展读不到数据」，但不崩溃；真机验证不通就必须改方案）。
    convenience init(groupID: String = Paths.appGroupID) {
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: groupID
        ) {
            self.init(rootURL: container)
        } else {
            let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            Log.storage.fault("App Group 容器不可用（\(groupID, privacy: .public)），退化为沙盒目录")
            self.init(rootURL: fallback.appendingPathComponent("HelpeShared", isDirectory: true))
        }
    }

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    // MARK: 路径

    func url(_ relativePath: String) -> URL {
        rootURL.appendingPathComponent(relativePath)
    }

    func exists(_ relativePath: String) -> Bool {
        fileManager.fileExists(atPath: url(relativePath).path)
    }

    // MARK: 目录

    func ensureDirectories() throws {
        let directories = [
            Paths.dataDirectory,
            Paths.locksDirectory,
            Paths.archiveDirectory,
            Paths.outboxDirectory
        ]
        for directory in directories {
            let target = url(directory)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue {
                    throw AppError.storage(.ioFailed(path: directory, underlying: "同名文件已存在但不是目录"))
                }
                continue
            }
            do {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            } catch {
                throw AppError.storageIO(directory, error)
            }
        }
    }

    // MARK: 读

    func read<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T? {
        guard let data = try readData(relativePath) else { return nil }
        if let value = JSONCoding.decodeIfPossible(type, from: data) {
            return value
        }
        // 主文件字节读到了但解不出（写坏 / 版本漂移）→ 再试一次 .bak 的字节
        Log.storage.error("解码失败，尝试 .bak：\(relativePath, privacy: .public)")
        if let backup = try readData(relativePath + ".bak"),
           let value = JSONCoding.decodeIfPossible(type, from: backup) {
            Log.storage.notice("已从 .bak 恢复：\(relativePath, privacy: .public)")
            return value
        }
        throw AppError.decode(T.self, path: relativePath)
    }

    /// 原始字节读取。**自带 `.bak` 回退**（回退是原语的属性，不是某个重载的属性）。
    func readData(_ relativePath: String) throws -> Data? {
        do {
            if let data = try readDataOnce(relativePath) {
                return data
            }
        } catch {
            // 主文件 IO 失败（权限 / 被截断 / 文件系统异常）→ 试 .bak
            Log.storage.error("主文件读取失败，回退 .bak：\(relativePath, privacy: .public)")
            if let backup = try? readDataOnce(relativePath + ".bak") {
                Log.storage.notice("已从 .bak 恢复（IO 层）：\(relativePath, privacy: .public)")
                return backup
            }
            throw AppError.storageIO(relativePath, error)
        }
        // 主文件不存在：如果存在 .bak（主文件被误删），也用它
        if let backup = try? readDataOnce(relativePath + ".bak") {
            Log.storage.error("主文件缺失，已从 .bak 恢复：\(relativePath, privacy: .public)")
            return backup
        }
        return nil
    }

    /// 只读主文件、不做任何回退（供 `readData` 的回退链与备份导出使用）
    private func readDataOnce(_ relativePath: String) throws -> Data? {
        let target = url(relativePath)
        guard fileManager.fileExists(atPath: target.path) else { return nil }
        do {
            return try Data(contentsOf: target)
        } catch {
            throw AppError.storageIO(relativePath, error)
        }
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
        let destination = url(relativePath)
        try createParentDirectoryIfNeeded(for: destination)

        let temporary = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")

        do {
            // 1. 完整写入临时文件
            try data.write(to: temporary, options: .atomic)
            // 2. fsync，防掉电丢内容
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw AppError.storageIO(relativePath, error)
        }

        do {
            if fileManager.fileExists(atPath: destination.path) {
                // 3. rename(2) 原子替换 + 4. 自动保留上一版到 .bak
                _ = try fileManager.replaceItemAt(
                    destination,
                    withItemAt: temporary,
                    backupItemName: "\(destination.lastPathComponent).bak",
                    options: []
                )
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw AppError.storageIO(relativePath, error)
        }
    }

    func remove(_ relativePath: String) throws {
        let target = url(relativePath)
        guard fileManager.fileExists(atPath: target.path) else { return }
        do {
            try fileManager.removeItem(at: target)
        } catch {
            throw AppError.storageIO(relativePath, error)
        }
        // 一并清掉影子副本，避免「删了又被 .bak 复活」
        let backup = url(relativePath + ".bak")
        if fileManager.fileExists(atPath: backup.path) {
            try? fileManager.removeItem(at: backup)
        }
        #if DEBUG
        // 删除是唯一「少一份数据」的路径，所以在这里钉一个断言：
        // 主文件与 .bak 必须同时消失，否则下次启动会从 .bak 把刚删掉的东西复活。
        assert(
            !fileManager.fileExists(atPath: target.path),
            "remove 之后主文件仍在：\(relativePath)"
        )
        assert(
            !fileManager.fileExists(atPath: backup.path),
            "remove 之后 .bak 仍在（会被复活）：\(relativePath)"
        )
        #endif
    }

    func childFileNames(_ relativeDirectory: String) throws -> [String] {
        let directory = url(relativeDirectory)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        do {
            let names = try fileManager.contentsOfDirectory(atPath: directory.path)
            return names.filter { !$0.hasPrefix(".") }.sorted()
        } catch {
            throw AppError.storageIO(relativeDirectory, error)
        }
    }

    // MARK: 锁

    func withLock<T>(_ name: LockName, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        try ensureDirectories()
        return try LockRegistry.shared.withLock(
            name,
            url: url(Paths.lockFile(name)),
            timeout: timeout,
            body
        )
    }

    // MARK: 私有

    private func createParentDirectoryIfNeeded(for destination: URL) throws {
        let directory = destination.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw AppError.storageIO(directory.lastPathComponent, error)
        }
    }
}
