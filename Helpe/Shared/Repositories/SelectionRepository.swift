//
//  SelectionRepository.swift
//  Shared/Repositories
//
//  `selection.json` —— 屏蔽范围的**唯一来源**（架构 §2.2）。
//
//  要点：
//  1. `FamilyActivitySelection` 是系统给的不透明令牌集合，我们只负责**原样存取**，不解析；
//  2. 解码失败必须返回**空 selection**（架构 §7），绝不让读取失败把 4 个进程全带崩；
//  3. 存储用版本化信封（`schemaVersion` + `selection`），为将来迁移留位置。
//
//  🚨 但「返回空 selection」绝不等于「没事」：空 selection 的含义是**什么都没被拦**，
//  用户以为在自律、其实没人拦。所以读失败必须在 `lastLoadFailed` 上留痕，
//  由 Reconciler 在锁外记一条 `shieldScopeLost` 事件并在 UI 提示「屏蔽范围丢失，请重新选择应用」。
//  （第 1 批审阅必修 1 的收尾：`.bak` 回退已下沉到 `readData`，这里是「回退也失败」时的显式降级。）
//
//  ⚠️ 若某 iOS 版本上 `FamilyActivitySelection` 不是 Codable（编译报错），
//  改为 `NSKeyedArchiver` 分支即可（本文件已把编解码收敛在 `encode` / `decode` 两个私有方法里）。
//

import Foundation
import FamilyControls

protocol SelectionRepository: AnyObject {
    /// 缺失 / 解码失败返回空 selection（**不抛错**：读失败不该让调用方连盾都不敢上）
    func load() throws -> FamilyActivitySelection
    func save(_ selection: FamilyActivitySelection) throws
    /// 不抛错的轻量判断（Shield 路径用：空 selection 上盾没有意义）
    var isEmpty: Bool { get }
    /// 最近一次 `load()` 是否发生「主文件与 .bak 都解不出」。由 Reconciler 消费并记事件。
    var lastLoadFailed: Bool { get }
}

// MARK: - 信封

private struct SelectionEnvelope: Codable {
    var schemaVersion: Int
    var selection: FamilyActivitySelection

    init(selection: FamilyActivitySelection) {
        self.schemaVersion = 1
        self.selection = selection
    }
}

// MARK: - 实现

final class JSONSelectionRepository: SelectionRepository {

    private let storage: FileStoring

    /// 「主文件与 .bak 都解不出」的留痕（读路径上不写事件，避免在别人事务的临界区里重入）
    private(set) var lastLoadFailed = false

    init(storage: FileStoring) {
        self.storage = storage
    }

    func load() throws -> FamilyActivitySelection {
        // 两个文件都不存在 = 用户还没选过目标应用，这不是故障
        guard storage.exists(Paths.selectionFile) || storage.exists(Paths.selectionFile + ".bak") else {
            lastLoadFailed = false
            return FamilyActivitySelection()
        }
        // ⚠️ 走 `readData`（它自带 IO 层 `.bak` 回退），解码失败再显式试一次 `.bak` 的字节
        if let selection = decodeSelection(at: Paths.selectionFile) {
            lastLoadFailed = false
            return selection
        }
        if let selection = decodeSelection(at: Paths.selectionFile + ".bak") {
            Log.storage.error("selection.json 主文件解码失败，已从 .bak 恢复（屏蔽范围未丢失）")
            lastLoadFailed = false
            return selection
        }
        lastLoadFailed = true
        Log.storage.fault("selection.json 主文件与 .bak 均解码失败 → 屏蔽范围为空（盾不会下发）")
        return FamilyActivitySelection()
    }

    func save(_ selection: FamilyActivitySelection) throws {
        let data = try encode(selection)
        try storage.withLock(.state) {
            try storage.writeData(data, to: Paths.selectionFile)
        }
    }

    var isEmpty: Bool {
        guard let selection = try? load() else { return true }
        return selection.applicationTokens.isEmpty
            && selection.categoryTokens.isEmpty
            && selection.webDomainTokens.isEmpty
    }

    // MARK: 编解码收敛点

    /// 读一个文件并解出 selection；文件缺失或两种格式都解不出 → nil
    private func decodeSelection(at path: String) -> FamilyActivitySelection? {
        guard let data = try? storage.readData(path) else { return nil }
        if let envelope = JSONCoding.decodeIfPossible(SelectionEnvelope.self, from: data) {
            return envelope.selection
        }
        // 兼容裸 selection（早期版本 / 备份导入）
        return JSONCoding.decodeIfPossible(FamilyActivitySelection.self, from: data)
    }

    private func encode(_ selection: FamilyActivitySelection) throws -> Data {
        do {
            return try JSONCoding.encoder(sortedKeys: false).encode(SelectionEnvelope(selection: selection))
        } catch {
            throw AppError.decode(SelectionEnvelope.self, path: Paths.selectionFile)
        }
    }
}

// MARK: - 无操作实现（预览 / 未授权场景）

/// 内存里的空 selection：不写文件，因此不会污染真实容器。
final class NoopSelectionRepository: SelectionRepository {

    private var cached: FamilyActivitySelection

    /// 空实现永不「读失败」：它根本没有磁盘文件
    var lastLoadFailed: Bool { false }

    init(selection: FamilyActivitySelection = FamilyActivitySelection()) {
        self.cached = selection
    }

    func load() throws -> FamilyActivitySelection { cached }

    func save(_ selection: FamilyActivitySelection) throws { cached = selection }

    var isEmpty: Bool {
        cached.applicationTokens.isEmpty && cached.categoryTokens.isEmpty && cached.webDomainTokens.isEmpty
    }
}
