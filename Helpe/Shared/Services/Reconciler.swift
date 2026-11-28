//
//  Reconciler.swift
//  Shared/Services
//
//  幂等自愈（架构 §2.4 失败回滚 / §4.3 不变量）。
//
//  ── 两个入口（审阅 C6 / N3：**必须分开，不许合一**）：
//
//  | 入口 | 内容 | 调用者 | 允许读什么 |
//  |---|---|---|---|
//  | `runLight()` | 孤儿 Pact 结转 + 屏蔽范围检查 + INV-3/4 纠正 | Monitor / 心跳 / 所有扩展 | `state.json`、`pacts.json`，**绝不 `allEntries()`** |
//  | `runFull()`  | Light 全部 + 孤儿扣款补偿 + 钱包自检（verify/rebuild） | 主 App 前台 / 日切后 | 全量分片 |
//
//  为什么必须拆：扩展进程有严格时间预算（心跳窗 ~10 s、ShieldAction ~2 s），
//  `allEntries()` 要按月 decode 最多 12 个分片，进去就是被杀进程的下场。
//
//  ⚠️ `runFull()` 入口带 **appex 守卫**：有人在扩展里调错入口时**自动降级**成 Light，
//  而不是挂一秒被杀（结构保证，不靠纪律）。
//
//  ⚠️ `runIfNeeded()` 是「结构性入口」：它**自己**在末尾闭合 INV-3（审阅 C3），
//  不依赖调用方记得再调一次 `assertShieldInvariant()`。
//
//  五类修复（顺序有依赖，别调换）：
//    0. 屏蔽范围丢失：`selection.json` 主文件与 .bak 都解不出 → 记 `shieldScopeLost`
//         （**空 selection 的含义是「什么都没被拦」**，必须让用户知道，不能静默）
//    1. 孤儿扣款：ledger 有 `pact-spend:<id>` 但 pacts.json 无该 id
//         → **先过 RC-13 守卫**（pacts 总数 < meta.lastKnownPactCount → 历史丢失：
//           记 `pactHistoryLost` + 置 needsVerify，冻结退款）；守卫放行才补偿退款 + 写 events
//    2. 孤儿 Pact：pacts.json 里 status==active 且 endAt < now → 结转为 expired
//    3. state 与实际不一致：state.activePact 指向不存在/已终结的 Pact → 清空
//         （反向不一致：state 空了但还有未终结 Pact → 收养回 state，保护用户已付的时间）
//    4. 钱包不变量：replayedBalance != index.balance → 重建 index
//    5. 链式哈希不符 → **只记 event，不覆盖数据**（用户数据优先）
//
//  ⚠️ INV-4：第 3 步里凡是要把 phase 推到终态的，都必须**先关门**再清 state。
//
//  为什么不做 try/catch 反向补偿：进程可能被系统直接 kill，来不及补偿（架构 §2.4）。
//

import Foundation

// MARK: - 报告

struct ReconciliationReport: Equatable, Sendable {

    var orphanSpendRefunded: [String] = []
    var orphanPactsSettled: [String] = []
    var adoptedPactID: String?
    var stateCleared = false
    var indexRebuilt = false
    var chainHashMismatch = false
    var balanceMismatch = false
    /// 屏蔽范围丢失（空 selection = 什么都没被拦）
    var shieldScopeLost = false
    /// RC-13：pacts 总数少于 meta 哨兵 → 历史疑似丢失，孤儿退款已冻结（fail-closed）
    var pactHistorySuspected = false
    /// 本次是否只跑了 Light 档（扩展路径 / appex 降级）
    var ranLightOnly = false
    var corrections: [String] = []

    var isClean: Bool {
        orphanSpendRefunded.isEmpty
            && orphanPactsSettled.isEmpty
            && adoptedPactID == nil
            && !stateCleared
            && !indexRebuilt
            && !chainHashMismatch
            && !balanceMismatch
            && !shieldScopeLost
            && !pactHistorySuspected
    }
}

// MARK: - 实现

final class Reconciler {

    private let storage: FileStoring
    private let runtime: RuntimeStateRepository
    private let ledgerRepo: LedgerRepository
    private let pactsRepo: PactRepository
    /// RC-13：meta.json 哨兵（lastKnownPactCount）的读取口
    private let metaRepo: MetaRepository
    private let ledger: LedgerService
    private let orchestrator: ShieldOrchestrator
    private let scheduling: PactScheduling
    private let selection: SelectionRepository
    private let events: EventsRepository
    private let clock: ClockProviding

    init(
        storage: FileStoring,
        runtime: RuntimeStateRepository,
        ledgerRepo: LedgerRepository,
        pactsRepo: PactRepository,
        metaRepo: MetaRepository,
        ledger: LedgerService,
        orchestrator: ShieldOrchestrator,
        scheduling: PactScheduling,
        selection: SelectionRepository,
        events: EventsRepository,
        clock: ClockProviding
    ) {
        self.storage = storage
        self.runtime = runtime
        self.ledgerRepo = ledgerRepo
        self.pactsRepo = pactsRepo
        self.metaRepo = metaRepo
        self.ledger = ledger
        self.orchestrator = orchestrator
        self.scheduling = scheduling
        self.selection = selection
        self.events = events
        self.clock = clock
    }

    // MARK: - 入口

    /// ⚠️ 当前进程是不是扩展。用 bundle 路径后缀判断（`Bundle.main.bundleURL` 在扩展里以 `.appex` 结尾）。
    static var isAppExtension: Bool {
        Bundle.main.bundlePath.hasSuffix(".appex")
    }

    /// 结构性入口：按进程类型自动选档，**并在末尾自己闭合 INV-3**（审阅 C3）。
    @discardableResult
    func runIfNeeded() throws -> ReconciliationReport {
        if Self.isAppExtension {
            return try runLight()
        }
        return try runFull()
    }

    // MARK: - Light 档（扩展唯一可用入口）

    /// 只读 `state.json` 与 `pacts.json`。**这里不许出现 `allEntries()` / `verify()` / `rebuildIndex()`**
    /// （验收：`grep -n "allEntries\|rebuildIndex\|verify(" MonitorExtension/` 必须 0 命中）。
    @discardableResult
    func runLight() throws -> ReconciliationReport {
        var report = ReconciliationReport()
        report.ranLightOnly = true
        let now = clock.now

        // ── 0. 屏蔽范围（空 selection = 什么都没被拦，必须显式告知）
        repairShieldScope(report: &report)

        // ── 2. 孤儿 Pact 结转（只碰 pacts.json 一个文件）
        repairOrphanPacts(report: &report, now: now)

        // ── 3. state 与实际不一致（CAS 三段式，见方法注释）
        try repairStateMismatch(report: &report, now: now)

        // ── INV-3/INV-4：门该闭必须闭（C3：自己闭合，不指望调用方）
        try closeInvariant(report: &report)

        recordIfNeeded(report)
        return report
    }

    // MARK: - Full 档（主 App）

    /// 加：孤儿扣款补偿 + 钱包自检。**入口自带 appex 守卫**：调错档位时自动降级，不挂一秒被杀。
    @discardableResult
    func runFull() throws -> ReconciliationReport {
        guard !Self.isAppExtension else {
            return try runLight()
        }

        var report = ReconciliationReport()
        let now = clock.now

        // ── 0. 屏蔽范围丢失
        repairShieldScope(report: &report)

        // ── 1. 孤儿扣款补偿（需要全量流水 → 只有 Full 档能做）
        repairOrphanSpends(report: &report, now: now)

        // ── 2. 孤儿 Pact 结转
        repairOrphanPacts(report: &report, now: now)

        // ── 3. state 与实际不一致
        try repairStateMismatch(report: &report, now: now)

        // ── 4 & 5. 钱包不变量 + 链式哈希
        verifyWallet(report: &report)

        // ── INV-3/INV-4（C3）
        try closeInvariant(report: &report)

        recordIfNeeded(report)
        return report
    }

    // MARK: - INV-3 委托（保持单一实现点）

    @discardableResult
    func assertShieldInvariant() throws -> Bool {
        try orchestrator.assertShieldInvariant()
    }

    /// ⚠️ C3：`runIfNeeded` 族必须**自己**闭合不变量，不能靠调用方记得再调一次。
    /// 连跑两遍是幂等的（`assertShieldInvariant` 本身就是幂等纠偏），代价是一次 `isShieldActive` 查询。
    private func closeInvariant(report: inout ReconciliationReport) throws {
        do {
            if try assertShieldInvariant() {
                report.corrections.append("INV-3 已纠正：门状态与 phase 不一致")
            }
        } catch let error as AppError {
            // 空 selection 时 assertShieldInvariant 自己返回 false，不会走到这里；
            // 其他错误不能吞（否则「门关不上」被静默），但也不该让整轮自愈失败 → 记账后继续。
            report.corrections.append("INV-3 纠正失败：\(String("\(error)".prefix(80)))")
            Log.reconciler.error("INV-3 纠正失败：\(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - 0. 屏蔽范围

    private func repairShieldScope(report: inout ReconciliationReport) {
        // 触发一次 load 让 Repository 更新 lastLoadFailed（load 失败不抛错，返回空 selection）
        _ = try? selection.load()
        guard selection.lastLoadFailed else { return }
        report.shieldScopeLost = true
        report.corrections.append("屏蔽范围丢失（selection.json 主文件与 .bak 均损坏）→ 需用户重新选择应用")
        record(kind: .shieldScopeLost, detail: "selection.json 双坏，空 selection + 盾不下发")
        Log.reconciler.fault("屏蔽范围丢失：请引导用户到「目标应用」重新选择")
    }

    // MARK: - 1. 孤儿扣款

    /// ⚠️ D1：「读 → 判定 → 写」必须在**同一个** `state` 临界区内完成。
    /// 反例（会凭空造钱）：先后两次独立读 — 我们读到「pacts.json 里没有这个 id」，
    /// 而另一个进程（App / Monitor）刚好把这条 Pact 写进去，我们仍然补偿退款 →
    /// 用户既保留了约定，又拿回了钱。加时间窗口、二次校验都不算修，只有同锁才算。
    ///
    /// ⚠️ 口袋边界：本方法**只属于 Full 档**（要 `allEntries()`）。
    private func repairOrphanSpends(report: inout ReconciliationReport, now: Date) {
        var refunded: [String] = []
        var corrections: [String] = []
        // RC-13 守卫触发时的详情（锁内置值，锁外上报 —— event 写不进临界区）
        var historyLostDetail: String?
        do {
            try storage.withLock(.state) {
                let entries = try ledgerRepo.allEntries()
                // 探针（R7）：这一行读如果被挪到闭包外，深度为 0 → 违规记录 → 测试变红
                storage.assertInLock(Paths.pactsFile, "孤儿扣款判定读 pacts.json")
                let allPacts = try pactsRepo.all()

                // ── RC-13 守卫（在补偿退款**之前**）：总数缩水 = 历史丢失，冻结退款。
                //
                // 📌 钉子（区分依据，请勿删）：真实崩溃残留是「pacts 数量正常、只缺这一条」——
                //    单条 pact 丢失（写 pacts.json 与写 ledger 之间崩溃）时总数不变，守卫放行，
                //    正常补偿；历史丢失是「**总数变少**」（pacts.json 被清空/截断且 .bak 也坏）——
                //    此时「不在 pacts.json 里 = 孤儿」的判据会把每一笔历史扣款都判成孤儿全额退款，
                //    用户清一次 pacts.json 就能把全部历史消费白拿回来（RC-13 的攻击面）。
                //    所以总数缩水时宁可冻结退款（fail-closed：不退钱），置 needsVerify 并
                //    记 `pactHistoryLost`，等用户从备份恢复，而不是把钱发出去。
                //    哨兵读不到（meta.json 损坏）时退化为 0 → 守卫放行（与旧行为一致）——
                //    这是已知的 fail-open 残留窗口，代价是哨兵自身损坏，而非可被用户主动触发。
                let lastKnownPactCount = (try? self.metaRepo.lastKnownPactCount()) ?? 0
                if allPacts.count < lastKnownPactCount {
                    historyLostDetail = "pacts=\(allPacts.count) < lastKnownPactCount=\(lastKnownPactCount)"
                    try? markIndexNeedsVerify()
                    return
                }

                let knownPactIDs = Set(allPacts.map { $0.id })
                // 「已取消但没退款到账」也要补偿：`rollbackCreate` 的第 2 步成功、第 1 步（退款）失败时
                // 会留下这个状态（pact 已 cancelled，钱还在账上被扣着）。
                let cancelledPactIDs = Set(allPacts.filter { $0.status == .cancelled }.map { $0.id })

                var spentByPact: [UUID: Int] = [:]
                var alreadyRefunded: Set<UUID> = []

                for entry in entries {
                    let key = entry.idempotencyKey
                    if key.hasPrefix("pact-spend:"), let pactID = IdempotencyKey.pactID(from: key) {
                        spentByPact[pactID, default: 0] += -entry.amount
                    } else if key.hasPrefix("pact-refund-orphan:"), let pactID = IdempotencyKey.pactID(from: key) {
                        alreadyRefunded.insert(pactID)
                    } else if key.hasPrefix("pact-refund:"), let pactID = IdempotencyKey.pactID(from: key) {
                        alreadyRefunded.insert(pactID)
                    }
                }

                // 📌 钉子（架构 §3.1，请勿删）：**本判定依赖 `pacts.json` 永久保留全部历史。**
                // 因为「不在 pacts.json 里」被当作「孤儿」的唯一证据 —— 一旦将来有人给
                // PactRepository 加上 `remove/prune/archive`，一条正常结束的 pact 被清掉后，
                // 它那笔 `pact-spend` 就会被判成孤儿而补偿退款：**每一笔历史消费都被退一次钱**。
                // 这也是 `PactRepository` 故意不提供任何删除路径的原因。
                // 📌 前提钉子（架构 §3.1）：本判据等价的前提是
                // **「pacts.json 永久保留全部历史」+「一条 pact 只有一次退款流水、且金额 = 扣款额」**。
                // 今天的实现满足这两条（`rollbackCreate` 全额退、只追加一条 `pact-refund:<id>`）。
                // ⚠️ 一旦将来出现「部分退款后再取消」，这个判据会**静默少退且不报错**
                //    （因为它判的是「有没有任何退款流水」，不是「退款金额是否等于扣款金额」）。
                //    届时必须改成比较金额，别只加一条 `||`。
                for (pactID, spent) in spentByPact where spent > 0 && !alreadyRefunded.contains(pactID) {
                    let isOrphan = !knownPactIDs.contains(pactID)
                    let isCancelledWithoutRefund = cancelledPactIDs.contains(pactID)
                    // ⚠️ M5 反例守在这里：**进行中且未到期的 pact 绝不能被退**
                    //（放宽成「任何未退款 spend 都退」= D1 的造钱路径回来了）
                    guard isOrphan || isCancelledWithoutRefund else { continue }

                    let entry = LedgerEntry.income(
                        minutes: spent,
                        reason: .refund,
                        dateKey: clock.dateKey(for: now),
                        createdAt: now,
                        // 孤儿用专用 key（与正常退款区分，便于审计）；已取消的用正常退款 key
                        key: isOrphan
                            ? IdempotencyKey.pactRefundOrphan(pactID: pactID)
                            : IdempotencyKey.pactRefund(pactID: pactID),
                        pactID: pactID
                    )
                    let outcome = try ledgerRepo.appendWithoutLock([entry])
                    if !outcome.appended.isEmpty {
                        refunded.append(pactID.uuidString)
                        corrections.append("孤儿扣款补偿 \(spent) 分钟（\(pactID.uuidString)）")
                    }
                }
            }
        } catch {
            Log.reconciler.error("孤儿扣款补偿失败：\(String(describing: error), privacy: .public)")
            return
        }
        // RC-13：历史丢失 → 上报 + 记事件 + 不发钱（退款明细保持为空）
        if let detail = historyLostDetail {
            report.pactHistorySuspected = true
            report.corrections.append("pacts 历史疑似丢失（\(detail)）→ 冻结孤儿扣款补偿，等待备份恢复")
            record(kind: .pactHistoryLost, detail: "\(detail) → 不发孤儿退款（fail-closed）")
            Log.reconciler.fault("pacts 历史疑似丢失（\(detail, privacy: .public)），孤儿退款已冻结，请引导用户从备份恢复")
            return
        }
        report.orphanSpendRefunded.append(contentsOf: refunded)
        report.corrections.append(contentsOf: corrections)
    }

    /// RC-13：历史丢失时把 `LedgerIndex.needsVerify` 置 true（经索引现有字段），
    /// 让下一轮自检/重建优先复核钱包。直接写 `ledger-index.json` 的理由：
    /// 本方法只在已持有 `.state` 锁的临界区内调用，与 `appendCore` 的写互斥。
    private func markIndexNeedsVerify() {
        guard var index = try? ledgerRepo.index() else { return }
        guard !index.needsVerify else { return }
        index.needsVerify = true
        try? storage.write(index, to: Paths.ledgerIndexFile)
    }

    // MARK: - 2. 孤儿 Pact

    private func repairOrphanPacts(report: inout ReconciliationReport, now: Date) {
        var settled: [String] = []
        var corrections: [String] = []
        do {
            // 同样整体进锁：判定与写必须原子（否则两条路径可能同时把同一条 Pact 结转两次）
            try storage.withLock(.state) {
                storage.assertInLock(Paths.pactsFile, "孤儿 Pact 结转读 pacts.json")
                let allPacts = try pactsRepo.all()
                for var pact in allPacts where pact.status == .active && pact.endAt < now {
                    pact.status = .expired
                    pact.settledAt = now
                    pact.usedSeconds = pact.plannedMinutes * 60
                    try pactsRepo.upsertWithoutLock(pact)
                    settled.append(pact.id.uuidString)
                    corrections.append("孤儿 Pact 结转 expired（\(pact.id.uuidString)）")
                }
            }
        } catch {
            Log.reconciler.error("孤儿 Pact 结转失败：\(String(describing: error), privacy: .public)")
            return
        }
        report.orphanPactsSettled.append(contentsOf: settled)
        report.corrections.append(contentsOf: corrections)
    }

    // MARK: - 3. state 与实际不一致

    /// 三个子函数各管一件事，**不要抽泛型 helper**（审阅：抽象会把「哪一段必须持锁」藏起来）。
    ///
    /// 判据（架构 §10.0 原则 7）：
    /// | 被外提的东西 | 例子 | 锁内该做什么 |
    /// |---|---|---|
    /// | **副作用**（便宜、幂等） | `applyShield` | **锁内重新判定一次**（比 CAS 更强） |
    /// | **计算**（贵、O(n)、IO 密集） | `allEntries()` + `replay()` | 锁内校验版本号（CAS） |
    ///
    /// 所以本文件里 `applyShield` 一律「锁外调、锁内重判」，只有 `LedgerRepository.rebuildIndex`
    /// 用 CAS —— 因为它的计算无法在锁内重做。
    private func repairStateMismatch(report: inout ReconciliationReport, now: Date) throws {
        try repairDoorMismatch(report: &report, now: now)
        try repairAdoption(report: &report, now: now)
        try repairDuplicateActives(report: &report, now: now)
    }

    // MARK: 3a. 门与 phase 不一致（锁外关盾 + 锁内重新判定）

    /// ⚠️ 两段式，顺序不可换：
    /// 1. **锁外**判「门该不该关」并调 `applyShield` —— 它内部要 `runtime.mutate` 再拿 `.state` 锁，
    ///    在锁内调会直接 `lockReentrancy`；
    /// 2. **锁内**用 `mutate` 里**新读到的 state** 再判一次，才决定写什么。
    ///
    /// 为什么锁外那次判定允许过期：它唯一的作用是「关一次门」，而**多关一次门是幂等的、
    /// 方向 fail-closed、代价为零**。真正影响数据的写，全部在锁内用新鲜 state 重判。
    private func repairDoorMismatch(report: inout ReconciliationReport, now: Date) throws {
        // ── ① 锁外：先关门（读可能过期 → 最多多关一次门）
        let snapshot = runtime.snapshot()
        var reasonToUse: ShieldReason = .noPact
        var pactForText: ActivePactSnapshot?
        var shouldClose = false

        if let active = snapshot.activePact {
            let allPacts = (try? pactsRepo.all()) ?? []
            let stored = allPacts.first(where: { $0.id == active.id })
            if stored == nil || (stored?.status.isTerminal ?? false) {
                shouldClose = true                       // 指向无效/已终结 Pact
                reasonToUse = .noPact
            } else if now >= active.endAt, snapshot.phase.gateShouldBeOpen {
                shouldClose = true                       // 到点但没人结算
                reasonToUse = .pactEnded
                pactForText = active
            }
        }

        // 快速路径：没有「需要清 state」的迹象就整段跳过，别每次自愈都白写一次 state.json。
        // 这份判定读数可能过期 → 过期最多让我们「这一轮不动手」，下一轮用新快照再来。
        guard shouldClose else { return }

        let doorIsSafe = closeDoor(reason: reasonToUse, pact: pactForText, detail: "reconcile.mismatch")

        // ── ② 锁内：用新鲜 state 重新判定，再写
        var clearedID: UUID?
        var expiredByThisStep = false

        try runtime.mutate { state in
            guard let active = state.activePact else { return }
            // `pactsRepo.all()` 是纯读（不取锁），在临界区内调是安全的
            storage.assertInLock(Paths.pactsFile, "state 一致性重判读 pacts.json")
            let pactsNow = (try? self.pactsRepo.all()) ?? []
            let storedNow = pactsNow.first(where: { $0.id == active.id })
            let isStaleNow = storedNow == nil || (storedNow?.status.isTerminal ?? false)

            if isStaleNow {
                state.activePact = nil
                state.phase = .idle
                state.pendingGate = nil
                clearedID = active.id
            } else if now >= active.endAt, state.phase.gateShouldBeOpen {
                state.activePact = nil
                state.phase = .expired
                clearedID = active.id
                expiredByThisStep = true
            }
        }

        guard let clearedID else { return }
        report.stateCleared = true
        report.corrections.append(
            expiredByThisStep
                ? "运行态已过期未结算，已上盾并清 state"
                : "state.activePact 指向无效 Pact，已清空"
        )
        // 评估窗已经过点，删掉无害；心跳按**门是否确认安全**决定（与 settle 同一条纪律）
        try? scheduling.cancelEnd(pactID: clearedID)
        if doorIsSafe {
            try? scheduling.stopHeartbeat(pactID: clearedID)
        }
    }

    // MARK: 3b. 反向不一致：收养（判定全在 mutate 闭包内 → 天然原子）

    private func repairAdoption(report: inout ReconciliationReport, now: Date) throws {
        // 快速路径：state 里还有 activePact 或 phase 不是 idle 时，收养根本不适用（避免白写一次 state）
        let probe = runtime.snapshot()
        guard probe.activePact == nil, probe.phase == .idle else { return }

        var adopted: Pact?
        try runtime.mutate { state in
            guard state.activePact == nil, state.phase == .idle else { return }
            storage.assertInLock(Paths.pactsFile, "收养判定读 pacts.json")
            let allPacts = (try? self.pactsRepo.all()) ?? []
            let unfinished = allPacts.filter { $0.status == .active && $0.endAt > now }
            guard unfinished.count == 1, let pact = unfinished.first else { return }
            state.activePact = ActivePactSnapshot(pact: pact)
            state.phase = .scheduled
            adopted = pact
        }
        guard let pact = adopted else { return }
        report.adoptedPactID = pact.id.uuidString
        report.corrections.append("收养未终结 Pact（\(pact.id.uuidString)）")
    }

    // MARK: 3c. INV-1：多余的未终结 Pact（D1 模式：读-判-写同一把锁）

    private func repairDuplicateActives(report: inout ReconciliationReport, now: Date) throws {
        var settled: [UUID] = []
        try storage.withLock(.state) {
            storage.assertInLock(Paths.pactsFile, "INV-1 重判读 pacts.json")
            let allPacts = try pactsRepo.all()
            // 锁内重判：`actives.count > 1` 才是问题（别人的写可能已经把它修好了）
            let unfinished = allPacts.filter { $0.status == .active && $0.endAt > now }
            guard unfinished.count > 1 else { return }
            let sorted = unfinished.sorted { $0.createdAt > $1.createdAt }
            for id in sorted.dropFirst().map({ $0.id }) {
                guard var pact = allPacts.first(where: { $0.id == id }) else { continue }
                pact.status = .expired
                pact.settledAt = now
                try pactsRepo.upsertWithoutLock(pact)
                settled.append(id)
            }
        }
        guard !settled.isEmpty else { return }
        report.orphanPactsSettled.append(contentsOf: settled.map { $0.uuidString })
        report.corrections.append(contentsOf: settled.map { "INV-1 修正：多余未终结 Pact 结转（\($0.uuidString)）" })
    }

    // MARK: 关门（INV-4 落在 Reconciler 侧的复用点）

    /// 返回「门是否已确认安全」。空 selection 视同安全：没有目标可拦，门本来就是闭的语义。
    private func closeDoor(reason: ShieldReason, pact: ActivePactSnapshot?, detail: String) -> Bool {
        do {
            _ = try orchestrator.applyShield(reason: reason, pact: pact, detail: detail)
            return true
        } catch let error as AppError {
            if case .pact(.emptySelection) = error { return true }
            Log.reconciler.fault("自愈上盾失败：\(String(describing: error), privacy: .public)")
            return false
        } catch {
            Log.reconciler.fault("自愈上盾失败：\(String(describing: error), privacy: .public)")
            return false
        }
    }

    // MARK: - 4 & 5. 钱包不变量与链式哈希

    private func verifyWallet(report: inout ReconciliationReport) {
        do {
            let verification = try ledgerRepo.verify()

            if !verification.chainHashMatches {
                // 只记事件，保留数据（用户数据优先 —— 架构 §2.4 最后一条）
                report.chainHashMismatch = true
                report.corrections.append("链式哈希不符（entries=\(verification.entryCount)），保留数据不覆盖")
                record(
                    kind: .chainHashMismatch,
                    detail: "chainHash mismatch entries=\(verification.entryCount)"
                )
            }

            if !verification.isConsistent {
                report.balanceMismatch = true
                if let rebuilt = try ledgerRepo.rebuildIndex() {
                    report.indexRebuilt = true
                    report.corrections.append(
                        "余额不一致（index=\(verification.indexBalance) / replay=\(verification.replayedBalance)）→ 已重建为 \(rebuilt.balance)"
                    )
                } else {
                    // ⚠️ nil 不是错误，是「下一轮再来」：期间有新流水，CAS 主动放弃。
                    //    不要 `try!`、不要弹错、**不要置 indexRebuilt = true**（那会让 UI 误报「已修复」）。
                    report.corrections.append("余额不一致 → 重建因并发写入推迟到下一轮（不影响用户，别当错误报）")
                }
            }
        } catch {
            // 分片损坏等：rebuild 也救不了，只记录（下次导入备份或用户介入）
            Log.reconciler.error("账本自检失败：\(String(describing: error), privacy: .public)")
            report.corrections.append("账本自检失败：\(String(describing: error).prefix(80))")
        }
    }

    // MARK: 私有

    private func recordIfNeeded(_ report: ReconciliationReport) {
        guard !report.isClean else { return }
        Log.reconciler.notice("自愈完成：\(report.corrections.joined(separator: " | "), privacy: .public)")
        record(kind: .ledgerIndexRebuilt, detail: report.corrections.joined(separator: "; "))
    }

    private func record(kind: HelpeEvent.Kind, detail: String) {
        let now = clock.now
        do {
            try events.append(
                HelpeEvent(
                    kind: kind,
                    logicalDay: clock.dateKey(for: now),
                    createdAt: now,
                    detail: String(detail.prefix(160))
                )
            )
        } catch {
            Log.reconciler.fault("事件写入失败：\(String(describing: error), privacy: .public)")
        }
    }
}
