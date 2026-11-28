//
//  MetaRepository.swift
//  Shared/Repositories
//
//  `meta.json`（`Paths.metaFile`）—— 安装级元数据：installID / schemaVersion / 备份时间，
//  以及 RC-13 的关键哨兵 `lastKnownPactCount`（迄今见过的最大 pacts 条数）。
//
//  📌 RC-13 哨兵的语义（架构 §3.1「pacts 永久保留全部历史」的机械执行者）：
//  pacts.json 的**每一次成功写入**都必须推进哨兵（`max(旧值, 本次条数)`，单调只升不降）。
//  这样「pacts 总数比哨兵少」就成了「pacts 历史丢失」的**结构性证据**，
//  Reconciler 据此冻结孤儿扣款补偿（不退钱），把「删 pacts.json 白拿额度」的路径堵死。
//
//  ⚠️ 锁归属（与 PactRepository / LedgerRepository 同一口径，不允许「靠读实现猜」）：
//
//  | 方法 | 自带 `.state` 锁？ |
//  |---|---|
//  | `meta()` / `lastKnownPactCount()` | ❌ 纯读（照 `PactRepository.all()` 的既有模式） |
//  | `bumpLastKnownPactCount` | ✅ 全程自带锁 |
//  | `bumpLastKnownPactCountWithoutLock` | ❌ **要求调用方已持锁**（只允许在 state 临界区内用） |
//
//  为什么读不加锁：读是原语层的原子读（主文件 → .bak 回退，`AtomicJSONStore.readData`），
//  而写只发生在 `.state` 锁内 —— 读到的一定是某次完整写入的结果，不存在半截状态。
//

import Foundation

protocol MetaRepository: AnyObject {
    func meta() throws -> Meta
    func lastKnownPactCount() throws -> Int
    /// 单调推进：`lastKnownPactCount = max(旧值, observed)`。自带 `.state` 锁。
    func bumpLastKnownPactCount(_ observed: Int) throws
    /// ⚠️ 已持有 state 锁时的无锁变体（协议要求，保证通过协议类型也能动态派发到实现）。
    func bumpLastKnownPactCountWithoutLock(_ observed: Int) throws
}

final class JSONMetaRepository: MetaRepository {

    private let storage: FileStoring
    private let clock: ClockProviding

    init(storage: FileStoring, clock: ClockProviding) {
        self.storage = storage
        self.clock = clock
    }

    // MARK: 读

    func meta() throws -> Meta {
        try storage.read(Meta.self, Paths.metaFile) ?? Meta(createdAt: clock.now)
    }

    func lastKnownPactCount() throws -> Int {
        try meta().lastKnownPactCount
    }

    // MARK: 写

    func bumpLastKnownPactCount(_ observed: Int) throws {
        try storage.withLock(.state) {
            try bumpLastKnownPactCountWithoutLock(observed)
        }
    }

    func bumpLastKnownPactCountWithoutLock(_ observed: Int) throws {
        var current = try meta()
        // 单调（max）：meta.json 被回退 / 损坏时哨兵只会「偏低」，后果是守卫漏拦一次
        // （退化为旧漏洞），而绝不会把已立起来的哨兵降回去 —— 后者会让封堵整体失效。
        guard observed > current.lastKnownPactCount else { return }
        current.lastKnownPactCount = observed
        try storage.write(current, to: Paths.metaFile)
    }
}
