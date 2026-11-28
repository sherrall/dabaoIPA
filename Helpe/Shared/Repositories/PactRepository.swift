//
//  PactRepository.swift
//  Shared/Repositories
//
//  `pacts.json` —— 立约历史（MVP 单文件，架构 §2.2）。
//
//  📌 契约（架构 §3.1）：**永久保留全部 pact 历史**。因此本类型**故意不提供**：
//    - `remove(id:)` / `prune(before:)` / `archive(...)` 任何一个删除或裁剪路径；
//    - 唯一能「少一条」的入口是 `replaceAll`，它只给备份导入用（当前无调用方）。
//  建约失败（排窗失败）也用 `PactStatus.cancelled` 标记而不是删除，
//  这样「用户付过钱但没开始」的记录仍然可查，Reconciler 也能据此判断要不要补偿退款。
//
//  ⚠️ `upsertWithoutLock` 只能在已持有 state 锁的临界区内使用（见 RuntimeStateRepository 文件头）。
//
//  ⚠️ RC-13：本类型的三条写路径（`upsert` / `upsertWithoutLock` / `replaceAll`）在写
//  pacts.json 成功后都会推进 `meta.json` 的 `lastKnownPactCount` 哨兵（单调 max，
//  见 `MetaRepository`）。Reconciler 靠「pacts 总数 < 哨兵」判定历史丢失并冻结退款 ——
//  所以任何新增写路径都必须同步推进哨兵，否则守卫会被绕过（哨兵偏低只漏拦一次，
//  但一个从不推进的写路径会让封堵永久失效）。
//
//  ⚪ R9（口径先定，第 18 步写复盘/徽章时按这个来）：
//  `cancelled` **不计入**「完成次数 / 连续天数 / 总专注分钟」三者中的任何一个，
//  它只在历史列表里显示「未开始」。`recent()` 目前零调用方，但一旦开始喂统计就必须先过滤掉它 ——
//  否则「用户点了立约但排窗失败」会被算成一次专注，徽章会白送。
//

import Foundation

protocol PactRepository: AnyObject {
    func all() throws -> [Pact]
    func pact(id: UUID) throws -> Pact?
    func recent(limit: Int) throws -> [Pact]
    func upsert(_ pact: Pact) throws
    func replaceAll(with pacts: [Pact]) throws
    /// ⚠️ 已持有 state 锁时的无锁写法（协议要求，保证通过协议类型也能动态派发到实现）。
    func upsertWithoutLock(_ pact: Pact) throws
}

final class JSONPactRepository: PactRepository {

    private let storage: FileStoring
    /// RC-13 哨兵（`meta.json` 的 `lastKnownPactCount`）的持有者
    private let meta: MetaRepository

    init(storage: FileStoring, meta: MetaRepository) {
        self.storage = storage
        self.meta = meta
    }

    func all() throws -> [Pact] {
        (try storage.read([Pact].self, Paths.pactsFile)) ?? []
    }

    func pact(id: UUID) throws -> Pact? {
        try all().first(where: { $0.id == id })
    }

    func recent(limit: Int) throws -> [Pact] {
        guard limit > 0 else { return [] }
        let sorted = try all().sorted { $0.createdAt > $1.createdAt }
        return Array(sorted.prefix(limit))
    }

    func upsert(_ pact: Pact) throws {
        try storage.withLock(.state) {
            try writeAll(upserting: pact)
        }
    }

    func upsertWithoutLock(_ pact: Pact) throws {
        try writeAll(upserting: pact)
    }

    func replaceAll(with pacts: [Pact]) throws {
        try storage.withLock(.state) {
            try storage.write(pacts, to: Paths.pactsFile)
            // RC-13：备份导入同样推进哨兵（单调 max）。⚠️ 导入比现有历史**少**时哨兵不降，
            // 导入后 Reconciler 会把「ledger 有 spend、新 pacts 没有」判成历史丢失并冻结退款
            // —— 这是有意的 fail-closed：旧历史里那些扣款不能因为换了一份 pacts.json 就白拿回来。
            try meta.bumpLastKnownPactCountWithoutLock(pacts.count)
        }
    }

    // MARK: 私有

    private func writeAll(upserting pact: Pact) throws {
        var pacts = (try storage.read([Pact].self, Paths.pactsFile)) ?? []
        if let index = pacts.firstIndex(where: { $0.id == pact.id }) {
            pacts[index] = pact
        } else {
            pacts.append(pact)
        }
        pacts.sort { $0.createdAt < $1.createdAt }
        try storage.write(pacts, to: Paths.pactsFile)
        // RC-13：写成功后立即推进哨兵。⚠️ 本方法会在 `.state` 锁内被调
        // （`upsertWithoutLock` 路径），所以必须走无锁写路径（照 `appendWithoutLock` 的模式）。
        // 失败要向外抛而不是吞掉：宁可不落 pact（调用方回滚），也不能留下
        // 「哨兵落后于 pacts」的静默窗口 —— 哨兵偏小只会漏拦一次，沉默吞错等于拆掉封堵。
        try meta.bumpLastKnownPactCountWithoutLock(pacts.count)
    }
}
