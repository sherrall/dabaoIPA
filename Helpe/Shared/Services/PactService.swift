//
//  PactService.swift
//  Shared/Services
//
//  立约状态机（架构 §4.2，T1–T10）。**这是全项目最危险的 400 行**，改动前请先读三遍顺序注释。
//
//  四条不可违反的不变量：
//    INV-1 唯一性：`state.activePact != nil` 至多一个，任何写入前先校验；
//    INV-2 先闭后开：清盾之前必须已排定评估窗/心跳窗（实现点在 `ShieldOrchestrator.openGate`）；
//    INV-3 结论一致：phase 终态 ⇒ 门必须闭（`ShieldOrchestrator.assertShieldInvariant`）；
//    INV-4 先关门再记账：所有「终结/回收」转移（T5/T6/T8）的**第一个动作**必须是关门。
//          理由：记账失败有 Reconciler 幂等补偿（分钟数退得回来），
//          关门失败留下的是一扇永远开着的门，而且没人会发现。
//
//  与规格的修正（架构 §4.1 已说明）：`gatePending` 必须发生在**扣款之前**，
//  所以实际拓扑是 idle → gatePending(意图) → scheduled(已扣款) → active → running → ended/expired → settled。
//
//  ⚠️ 两条容易被「顺手简化」掉的纪律：
//  1. T1 的门控意图**不在 state.json 里**，走独立信箱 `data/gate-intent.json`（不加锁、不抛错）。
//     让用户按一个按钮去排队等 Monitor 的日切事务是设计错误，不是超时参数问题。
//  2. 上盾失败时**不许停心跳窗**：M4 心跳是「终结态但门还开着」的唯一自动补关门触发器。
//     判断依据是「补救通道还在不在」，不是「这次调用有没有抛错」。
//

import Foundation

// MARK: - 协议

protocol PactServiceProtocol {
    /// 消费 ShieldAction 写入的意图（10 分钟过期）
    func consumePendingGate() -> PendingGate?
    /// T1：记录 ShieldAction 的意图（**不扣款**，phase 不变）。
    ///
    /// ⚠️ 意图走**独立信箱** `data/gate-intent.json`（`GateIntentStoring`），
    /// **不写 `state.json`、不加任何锁、永不抛错**（审阅 C6 补充 2）。
    /// 原实现让用户「按一下按钮」去排队等 Monitor 的日切事务 —— 那是设计错误，
    /// 不是超时参数调得不对；搬进信箱后 150 ms 在正常路径上不可能触发。
    func registerGateIntent(tokenData: Data?)
    @discardableResult
    func create(purpose: String, minutes: Int, tokenData: Data?) throws -> Pact
    /// scheduled → active（幂等）
    func activateIfDue() throws
    /// T4：active → running（Monitor / 前台兜底，幂等）
    func markRunningIfNeeded() throws
    /// +N 分钟（T7）
    func extend(minutes: Int) throws
    /// 提前结束：先上盾 + 再退款（T5，INV-4）
    func endEarly() throws
    /// 到期兜底回收（T6，幂等，INV-4）
    func expireIfDue() throws
    /// T9：settled → idle（幂等）
    func settleToIdleIfNeeded() throws
    /// 用户回拨系统时间：立即上盾 + 把 endAt 收敛到已观测到的最大墙钟（幂等）
    func settleClockJumpIfNeeded() throws
    /// active/running 时有效
    var remainingSeconds: Int? { get }
    /// 当前权威状态快照（供 Bootstrap / UI 读取，不写文件）
    var currentState: RuntimeState { get }
}

// MARK: - 实现

final class PactService: PactServiceProtocol {

    // 注：本类型不再直接持有 `FileStoring` —— 所有写入都经 Repository / 信箱，
    // 避免「顺手在业务层绕过大锁」的诱惑（审阅 C6 之后唯一例外是信箱，它自己就无锁）。
    private let runtime: RuntimeStateRepository
    private let pacts: PactRepository
    private let ledgerRepo: LedgerRepository
    private let ledger: LedgerService
    private let settings: SettingsRepository
    private let scheduler: PactScheduling
    private let notifications: NotificationScheduling
    private let orchestrator: ShieldOrchestrator
    private let events: EventsRepository
    private let clock: ClockProviding
    /// ShieldAction 的正念意图信箱（不加锁的单条覆盖写）
    private let gateIntent: GateIntentStoring

    init(
        runtime: RuntimeStateRepository,
        pacts: PactRepository,
        ledgerRepo: LedgerRepository,
        ledger: LedgerService,
        settings: SettingsRepository,
        scheduler: PactScheduling,
        notifications: NotificationScheduling,
        orchestrator: ShieldOrchestrator,
        events: EventsRepository,
        clock: ClockProviding,
        gateIntent: GateIntentStoring
    ) {
        self.runtime = runtime
        self.pacts = pacts
        self.ledgerRepo = ledgerRepo
        self.ledger = ledger
        self.settings = settings
        self.scheduler = scheduler
        self.notifications = notifications
        self.orchestrator = orchestrator
        self.events = events
        self.clock = clock
        self.gateIntent = gateIntent
    }

    // MARK: - 便捷读取

    var currentState: RuntimeState { runtime.snapshot() }

    var remainingSeconds: Int? {
        let state = runtime.snapshot()
        guard state.phase == .active || state.phase == .running || state.phase == .scheduled,
              let active = state.activePact else { return nil }
        return active.remainingSeconds(now: clock.now)
    }

    // MARK: - T1：idle → gatePending（ShieldAction 写信箱，不扣款）

    /// ShieldAction 扩展在按钮回调里调用。**不加锁、不抛错、不做任何状态机转移**：
    /// 只把一封 `{tokenData, at, expiresAt}` 覆盖写到 `data/gate-intent.json`。
    /// 写失败可以接受（用户进 App 后手动立约），回调超时不可接受（系统杀进程）。
    func registerGateIntent(tokenData: Data?) {
        let now = clock.now
        gateIntent.post(tokenData: tokenData, at: now)
        Log.pact.notice("已记录门控意图（10 分钟内有效）")
    }

    /// 主 App 启动/前台消费意图。返回 nil 表示没有待处理的（或已过期）。
    /// 信箱是单条覆盖写，所以「消费」天然是「取走即清空」，不会重复消费。
    func consumePendingGate() -> PendingGate? {
        guard let intent = gateIntent.consume(now: clock.now) else { return nil }
        // 兼容历史的 `state.pendingGate` 残留：顺手清掉（不参与判定，只做收尾）
        try? runtime.mutate { state in
            state.pendingGate = nil
            if state.phase == .gatePending {
                state.phase = .idle
            }
        }
        return intent.pendingGate
    }

    // MARK: - T2：gatePending → scheduled（校验 → 扣款 → pacts → state）

    @discardableResult
    func create(purpose: String, minutes: Int, tokenData: Data?) throws -> Pact {
        let trimmed = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(trimmed.count) else {
            throw AppError.pact(.invalidPurpose)
        }
        guard (1...60).contains(minutes) else {
            throw AppError.pact(.invalidDuration(minutes: minutes))
        }

        let now = clock.now
        let dayKey = clock.dateKey(for: now)
        // 固定 startAt = now：MVP 的「立约并开始」是同一个动作（延迟开始留给下一轮的「5 分钟后开始」）
        let pact = Pact(
            purpose: trimmed,
            plannedMinutes: minutes,
            startAt: now,
            endAt: now.addingTimeInterval(Double(minutes) * 60),
            status: .active,
            createdAt: now,
            appTokenData: tokenData
        )

        try runtime.mutate { state in
            // INV-1：唯一性校验。**但必须认终态**（审阅 R6）：
            // `rollbackCreate` 第 3 步（清 state）失败会留下「phase 停在 scheduled +
            // activePact 指向一条 cancelled pact」。若这里一律拒绝，用户看到的是
            // 「你已有一个进行中的约定」而界面上什么都没有 —— 而且**再也立不了约**。
            // 所以：phase 说要拦、但那条 pact 在 pacts.json 里已终结（或根本不存在）→ 顺手自愈再继续。
            if let existing = state.activePact, state.phase.blocksNewPact {
                let stored = try self.pacts.pact(id: existing.id)
                let isStale = stored.map { $0.status.isTerminal } ?? true
                if isStale {
                    state.activePact = nil
                    state.phase = .idle
                    state.pendingGate = nil
                    Log.pact.notice("清掉残留运行态：\(existing.id.uuidString, privacy: .public) 已是终态")
                } else {
                    throw AppError.pact(.alreadyActive(existingID: existing.id))
                }
            }
            // 余额校验走索引（O(1)，不扫流水）
            let index = try self.ledgerRepo.index()
            guard minutes <= index.balance else {
                throw AppError.pact(.insufficientBalance(required: minutes, available: index.balance))
            }

            // ⚠️ 顺序不可换：扣款 → 写 pacts → 写 state.activePact → 清 pendingGate
            // 任何一步失败都由 Reconciler 兜底（孤儿扣款 → 追加 pact-refund-orphan）
            let spend = LedgerEntry.expense(
                minutes: minutes,
                reason: .pact,
                dateKey: dayKey,
                createdAt: now,
                key: IdempotencyKey.pactSpend(pactID: pact.id),
                pactID: pact.id
            )
            let outcome = try self.ledgerRepo.appendWithoutLock([spend])
            guard !outcome.appended.isEmpty else {
                // 幂等命中：说明这笔扣款已经存在（重复提交），直接拒绝，避免状态与扣款错位
                throw AppError.pact(.alreadyActive(existingID: pact.id))
            }

            try self.pacts.upsertWithoutLock(pact)

            state.activePact = ActivePactSnapshot(pact: pact)
            state.phase = .scheduled
            state.pendingGate = nil
            // 门此刻仍是关着的（scheduled），快照保持「已拦截」语义；
            // 文案预渲染统一由 ShieldOrchestrator 在锁外写，避免嵌套临界区。
        }

        // 预渲染「约定中」文案（含目的），供 ShieldConfig 在开门失败时立刻可读
        do {
            try orchestrator.refreshSnapshot(reason: .noPact, purpose: trimmed, isActive: true)
        } catch {
            recordEvent(.shieldInvariantCorrected, detail: "预渲染快照失败：\(shortDescription(error))")
        }

        // ── 锁外：系统调用（排窗、心跳、通知）
        let settingsValue = settings.load()
        var precision: SchedulingPrecision = .degraded
        do {
            precision = try scheduler.scheduleEnd(for: pact)
            if settingsValue.heartbeatEnabled {
                do {
                    try scheduler.startHeartbeat(pactID: pact.id, everyMinutes: 15)
                } catch {
                    recordEvent(.schedulingDegraded, detail: "心跳窗注册失败：\(shortDescription(error))")
                }
            }
            notifications.schedulePactEndNotice(pactID: pact.id, at: pact.endAt, purpose: pact.purpose)
            if pact.plannedMinutes > 2 {
                notifications.scheduleWarningNotice(
                    pactID: pact.id,
                    at: pact.endAt.addingTimeInterval(-120),
                    minutesLeft: 2
                )
            }
        } catch let error as AppError {
            // C2：排窗全失败 → **必须回滚**（退款 + pact 标 cancelled + 清 state），
            // 不能把「已扣款但没有回收窗」的约定留在运行态（那会让用户付了钱却没人管门）。
            rollbackCreate(pact: pact, reason: "排窗失败")
            recordEvent(.schedulingDegraded, detail: "立约排窗失败：\(shortDescription(error))")
            throw error
        } catch {
            rollbackCreate(pact: pact, reason: "排窗异常")
            recordEvent(.schedulingDegraded, detail: "立约排窗失败：\(shortDescription(error))")
            throw AppError.scheduling(error)
        }

        var saved = pact
        saved.precision = precision
        try? pacts.upsert(saved)

        if precision == .degraded {
            recordEvent(.schedulingDegraded, detail: "立约 \(pact.id.uuidString) 仅剩心跳与前台回收")
        }

        // ── T3：startAt 已到（就是现在）→ 立刻开门
        // ⚠️ C2b：开门也可能失败（`openGate` 内部会再排一次窗）。失败必须与 C2 一样回滚，
        // 否则结局是「用户扣了款、门没开、到期还被按用满结算」。
        do {
            try activateIfDue()
        } catch {
            rollbackCreate(pact: saved, reason: "开门失败")
            recordEvent(.schedulingDegraded, detail: "立约开门失败已回滚：\(shortDescription(error))")
            throw error
        }
        return saved
    }

    // MARK: - T3：scheduled → active（幂等）

    func activateIfDue() throws {
        let state = runtime.snapshot()
        guard state.phase == .scheduled else { return }
        guard let active = state.activePact else {
            // state 丢了快照但 phase 还在 scheduled：先关门（INV-4），再回到 idle
            _ = try? orchestrator.applyShield(reason: .noPact, pact: nil, detail: "scheduledWithoutPact")
            try runtime.mutate { $0.phase = .idle }
            return
        }
        let now = clock.now
        guard now >= active.startAt else { return }

        // ⚠️ INV-2：openGate 内部保证「先排窗、再清盾」
        let precision = try orchestrator.openGate(pact: active)

        // openGate 已在锁外写好 shield 快照（isActive = false），这里只推进 phase
        try runtime.mutate { state in
            state.phase = .active
        }

        if precision == .degraded {
            recordEvent(.schedulingDegraded, detail: "开门后仅剩心跳（\(active.id.uuidString)）")
        }
        Log.pact.notice("立约已开始（\(active.id.uuidString, privacy: .public)）")
    }

    // MARK: - T4：active → running（Monitor 观测到真实使用）

    func markRunningIfNeeded() throws {
        let state = runtime.snapshot()
        guard state.phase == .active else { return }
        guard let active = state.activePact else { return }
        // 前台兜底：startAt + 60s 之后仍未收到 Monitor 事件，也标记为 running（用于统计口径）
        guard clock.now >= active.startAt.addingTimeInterval(60) else { return }
        try runtime.mutate { $0.phase = .running }
    }

    // MARK: - T7：加时（+N 分钟）

    func extend(minutes: Int) throws {
        guard (1...60).contains(minutes) else {
            throw AppError.pact(.invalidDuration(minutes: minutes))
        }

        var updated: Pact?
        let now = clock.now

        try runtime.mutate { state in
            guard let active = state.activePact else {
                throw AppError.pact(.noActivePact)
            }
            guard state.phase == .active || state.phase == .running else {
                throw AppError.pact(.invalidPhase(current: state.phase, action: "extend"))
            }
            guard var pact = try self.pacts.pact(id: active.id) else {
                throw AppError.pact(.notFound(active.id))
            }

            let index = try self.ledgerRepo.index()
            guard minutes <= index.balance else {
                throw AppError.pact(.insufficientBalance(required: minutes, available: index.balance))
            }

            let seq = pact.extendCount + 1
            // ⚠️ 顺序不可换：先扣款，扣款失败整笔回滚（不写 pact、不重排）
            let spend = LedgerEntry.expense(
                minutes: minutes,
                reason: .pact,
                dateKey: self.clock.dateKey(for: now),
                createdAt: now,
                key: IdempotencyKey.pactExtend(pactID: pact.id, seq: seq),
                pactID: pact.id
            )
            let outcome = try self.ledgerRepo.appendWithoutLock([spend])
            guard !outcome.appended.isEmpty else {
                throw AppError.ledger(.insufficient(required: minutes, available: index.balance))
            }

            pact.extendCount = seq
            pact.plannedMinutes += minutes
            pact.endAt = pact.endAt.addingTimeInterval(Double(minutes) * 60)
            try self.pacts.upsertWithoutLock(pact)

            state.activePact?.plannedMinutes = pact.plannedMinutes
            state.activePact?.endAt = pact.endAt
            updated = pact
        }

        guard let pact = updated else { return }

        // 锁外重排评估窗 + 通知
        try? scheduler.cancelEnd(pactID: pact.id)
        do {
            _ = try scheduler.scheduleEnd(for: pact)
        } catch {
            recordEvent(.schedulingDegraded, detail: "加时重排失败：\(shortDescription(error))")
        }
        notifications.schedulePactEndNotice(pactID: pact.id, at: pact.endAt, purpose: pact.purpose)
        Log.pact.notice("已加时 \(minutes, privacy: .public) 分钟（\(pact.id.uuidString, privacy: .public)）")
    }

    // MARK: - T5：提前结束（退款 → pacts → 先上盾 → 清 state）

    func endEarly() throws {
        let state = runtime.snapshot()
        guard let active = state.activePact else {
            throw AppError.pact(.noActivePact)
        }
        guard state.phase == .active || state.phase == .running || state.phase == .scheduled else {
            throw AppError.pact(.invalidPhase(current: state.phase, action: "endEarly"))
        }

        let now = clock.now
        let usedSeconds = max(0, Int(now.timeIntervalSince(active.startAt).rounded()))
        // 📌 退款取整口径（team-lead 已定，改之前先读这句）：
        //    refund = floor(unusedSeconds / 60) ≡ planned - ceil(usedSeconds / 60)
        // 理由只有一条：**永远不能退得比实际未使用的多**。
        // 例：15 分钟的约定用掉 8 分 01 秒 → 未用 419 秒 → 退 6 分钟（不是 7）。
        // 规格 TC-07 写的「8 分钟退 7」是按整分算的示意，按秒算就是 6。
        let usedMinutes = Int(ceil(Double(usedSeconds) / 60.0))
        let refund = max(0, active.plannedMinutes - usedMinutes)

        try settle(
            active: active,
            status: .endedEarly,
            refundMinutes: refund,
            usedSeconds: usedSeconds,
            terminalPhase: .ended,
            shieldReason: .pactEnded
        )
        Log.pact.notice("提前结束：退回 \(refund, privacy: .public) 分钟（\(active.id.uuidString, privacy: .public)）")
    }

    // MARK: - T6：到期（pacts → 先上盾 → 清 state，幂等）

    func expireIfDue() throws {
        let state = runtime.snapshot()
        let now = clock.now

        guard let active = state.activePact else {
            // state 已清但 phase 仍停在运行态 → INV-4：先关门，再纠正为终态
            if state.phase == .active || state.phase == .running || state.phase == .scheduled {
                _ = try? orchestrator.applyShield(reason: .pactEnded, pact: nil, detail: "expireWithoutPact")
                try runtime.mutate { $0.phase = .ended }
            }
            return
        }

        guard now >= active.endAt else { return }
        guard state.phase == .active || state.phase == .running || state.phase == .scheduled else { return }

        try settle(
            active: active,
            status: .expired,
            refundMinutes: 0,
            usedSeconds: active.plannedMinutes * 60,
            terminalPhase: .expired,
            shieldReason: .pactEnded
        )
        Log.pact.notice("立约到期（\(active.id.uuidString, privacy: .public)）")
    }

    // MARK: - T9：settled → idle（由 Reconciler / Bootstrap 调用，幂等）

    func settleToIdleIfNeeded() throws {
        let state = runtime.snapshot()
        guard state.activePact == nil else { return }
        guard state.phase == .ended || state.phase == .expired || state.phase == .settled else { return }
        try runtime.mutate { $0.phase = .idle }
    }

    // MARK: - 结算核心（T5 / T6 / T8 共用）

    /// ⚠️ INV-4：**第一个动作必须是关门**（`orchestrator.applyShield`），然后才记账。
    /// 顺序：关门 → 退款 → pacts 状态 → 清 state → 取消窗口 → 审计。
    /// 为什么不是原来的「退款 → pacts → 上盾 → 清 state」：
    /// 退款/记账失败有 Reconciler 幂等补偿（分钟数退得回来）；
    /// 而「pacts.json 写失败导致 shield.apply 永不执行」= 一扇永远开着的门，且无人知晓。
    private func settle(
        active: ActivePactSnapshot,
        status: PactStatus,
        refundMinutes: Int,
        usedSeconds: Int,
        terminalPhase: PactPhase,
        shieldReason: ShieldReason
    ) throws {
        let now = clock.now

        // 1. ⚠️ INV-4：第一个动作必须是关门（失败则整笔重试；盾没关上前不允许记账）
        var snapshotPact = active
        snapshotPact.usedSecondsAtSettle = usedSeconds
        // 门是否已进入安全状态：成功关盾，或根本没有可屏蔽目标（emptySelection）
        var doorIsSafe = false
        do {
            _ = try orchestrator.applyShield(reason: shieldReason, pact: snapshotPact, detail: "settle")
            doorIsSafe = true
        } catch let error as AppError {
            // 空 selection 属于「配置未完成」，不是致命错误：门本来就没有目标可屏蔽
            if case .pact(.emptySelection) = error {
                doorIsSafe = true
                recordEvent(.shieldInvariantCorrected, detail: "结算上盾跳过：selection 为空")
            } else {
                // 其他上盾失败：**仍然继续记账**（否则用户卡死在运行态，且已扣的分钟永远不结清），
                // 但必须留痕，并且**保留心跳窗**（见第 5 步）让 INV-3 有机会补救。
                recordEvent(.shieldInvariantCorrected, detail: "结算上盾失败：\(shortDescription(error))")
            }
        } catch {
            recordEvent(.shieldInvariantCorrected, detail: "结算上盾失败：\(shortDescription(error))")
        }

        // 2. 退款（幂等 key = pact-refund:<id>；重复执行不会多退）
        if refundMinutes > 0 {
            _ = try ledger.refund(pactID: active.id, minutes: refundMinutes)
        }

        // 3. 写历史状态
        var pact: Pact
        if let stored = try? pacts.pact(id: active.id) {
            pact = stored
        } else {
            pact = Pact(
                id: active.id,
                purpose: active.purpose,
                plannedMinutes: active.plannedMinutes,
                startAt: active.startAt,
                endAt: active.endAt,
                status: status,
                createdAt: active.startAt
            )
        }
        pact.status = status
        pact.usedSeconds = usedSeconds
        pact.refundedMinutes = max(pact.refundedMinutes, refundMinutes)
        pact.settledAt = now
        try pacts.upsert(pact)

        // 4. 清 state（唯一 active 归零）
        try runtime.mutate { state in
            state.phase = terminalPhase
            state.activePact = nil
            state.pendingGate = nil
        }

        // 5. 取消窗口与通知
        //    `cancelEnd` 可以无条件删：评估窗已经过点，它不会再触发。
        //    ⚠️ `stopHeartbeat` **只在门已确认安全时才删**（审阅 N2 / R2）：
        //    M4 心跳窗的唯一职责就是调 `assertShieldInvariant()`，也就是「终结态但门还开着」
        //    的**唯一自动补关门触发器**。上盾失败时把它删掉 = 亲手剪断补救链，
        //    门会一直开到用户下次主动打开 App 或次日日切（**最长 24 小时**）。
        //    判据是「补救通道还在不在」，不是「这次调用有没有抛错」。
        try? scheduler.cancelEnd(pactID: active.id)
        if doorIsSafe {
            try? scheduler.stopHeartbeat(pactID: active.id)
        } else {
            Log.pact.fault("上盾失败：保留心跳窗 \(active.id.uuidString, privacy: .public) 以等待 INV-3 补关门")
        }
        notifications.cancel(ids: [
            NotificationID.pactEnd(pactID: active.id),
            NotificationID.pactWarning(pactID: active.id)
        ])

        // 6. 审计
        recordEvent(
            .pactSettled,
            detail: "\(status.rawValue) used=\(usedSeconds)s refund=\(refundMinutes)m"
        )
    }

    // MARK: - C2：建约失败回滚

    /// 建约在「扣款 + 写 pacts + 写 state」之后才排窗；排窗失败必须回滚，否则用户
    /// 「付了钱、没有任何回收机制、门还开着」。顺序：**退款 → pact 标 cancelled → 清 state**。
    /// - 退款只会加钱，**不可能产生负余额**（这是顺序选择的唯一理由）；
    /// - pact 变 `.cancelled` 后不再参与收养（`isTerminal == true`），历史仍然保留（§3.1）；
    /// - 三步各自容错，任一步失败由 Reconciler 的「cancelled 但未退款」规则补偿。
    private func rollbackCreate(pact: Pact, reason: String) {
        let now = clock.now

        // 0. ⚠️ INV-4：先关门（`openGate` 可能已经清过盾，回滚必须把门放回安全方向）
        var doorIsSafe = false
        do {
            _ = try orchestrator.applyShield(reason: .noPact, pact: nil, detail: "rollbackCreate")
            doorIsSafe = true
        } catch let error as AppError {
            if case .pact(.emptySelection) = error { doorIsSafe = true }
            Log.pact.fault("建约回滚时上盾失败：\(self.shortDescription(error), privacy: .public)")
        } catch {
            Log.pact.fault("建约回滚时上盾失败：\(self.shortDescription(error), privacy: .public)")
        }

        // 1. 退款（与 settle 使用同一个 key `pact-refund:<id>` → 幂等，不会重复退）
        let refunded = (try? ledger.refund(pactID: pact.id, minutes: pact.plannedMinutes)) ?? 0

        // 2. 历史保留：标记 cancelled（不删除 —— pacts.json 永久保留全部历史）
        if var stored = try? pacts.pact(id: pact.id) {
            stored.status = .cancelled
            stored.refundedMinutes = max(stored.refundedMinutes, refunded)
            stored.settledAt = now
            try? pacts.upsert(stored)
        }

        // 3. 清 state（只清自己那条，避免覆盖并发写进来的新约定）
        try? runtime.mutate { state in
            guard state.activePact?.id == pact.id else { return }
            state.activePact = nil
            state.phase = .idle
            state.pendingGate = nil
        }

        // 3.5 文案回到「无约定」态：门一直是关的，不能还写着「约定中，剩余 10 分钟」
        try? orchestrator.refreshSnapshot(reason: .noPact, purpose: nil, isActive: true)

        // 4. 清掉可能已排上的窗与通知（同一原则：门不安全时保留心跳当补救通道）
        try? scheduler.cancelEnd(pactID: pact.id)
        if doorIsSafe {
            try? scheduler.stopHeartbeat(pactID: pact.id)
        }
        notifications.cancel(ids: [
            NotificationID.pactEnd(pactID: pact.id),
            NotificationID.pactWarning(pactID: pact.id)
        ])

        recordEvent(.schedulingDegraded, detail: "建约回滚（\(reason)）：已退 \(refunded) 分钟")
        Log.pact.error("建约失败已回滚：\(pact.id.uuidString, privacy: .public) reason=\(reason, privacy: .public)")
    }

    // MARK: - 时钟回拨处理（架构 §10.2 第 6 条）
    /// 只处理「往回拨」：`now < highestObservedWallClock - 60s`。
    /// ⚠️ INV-4：先关门，再把 `endAt` 收敛到已观测到的最大墙钟并终结。
    /// 幂等：收敛后 `endAt <= highest`，第二次进来 `now >= endAt` 不会再触发。
    func settleClockJumpIfNeeded() throws {
        let baseline = runtime.snapshot().clockBaseline
        guard let highest = baseline?.highestObservedWallClock else { return }
        guard let back = clock.backwardJump(highestObserved: highest) else { return }

        Log.pact.fault("检测到系统时间回拨 \(Int(back), privacy: .public) 秒")

        let state = runtime.snapshot()
        guard state.phase == .active || state.phase == .running,
              let active = state.activePact else {
            // 没有进行中的约定 = 没有可被「多换时间」的东西，不打扰用户也不写审计
            Log.pact.notice("检测到系统时间回拨 \(Int(back), privacy: .public) 秒，但无进行中的约定")
            return
        }
        // 约定本身就在观测范围内（例如用户先回拨时间、再立约）→ 无需收敛，避免把新约定立刻杀掉
        guard active.endAt > highest else {
            Log.pact.notice("回拨 \(Int(back), privacy: .public) 秒，但约定 endAt 已在观测范围内，不处理")
            return
        }

        // 1. INV-4：先关门（用已观测到的最大墙钟作为「现在」，此时刻之后的时间不可信）
        var snapshotPact = active
        snapshotPact.endAt = min(active.endAt, highest)
        var doorIsSafe = false
        do {
            _ = try orchestrator.applyShield(reason: .pactEnded, pact: snapshotPact, detail: "clockJump")
            doorIsSafe = true
        } catch let error as AppError {
            if case .pact(.emptySelection) = error {
                doorIsSafe = true
                recordEvent(.shieldInvariantCorrected, detail: "回拨上盾跳过：selection 为空")
            } else {
                recordEvent(.shieldInvariantCorrected, detail: "回拨上盾失败：\(shortDescription(error))")
            }
        } catch {
            // 上盾失败也继续终结：留在 active 只会让「门开着」的时间更长（INV-3 下轮纠正）
            recordEvent(.shieldInvariantCorrected, detail: "回拨上盾失败：\(shortDescription(error))")
        }

        // 2. 收敛 endAt + 终结 phase（不退款：用户实际用掉的时间仍要计费）
        try runtime.mutate { state in
            state.activePact?.endAt = min(active.endAt, highest)
            state.phase = .expired
            state.activePact = nil
            state.pendingGate = nil
        }

        // 3. 清理窗口与通知（同一原则：门不安全就**保留心跳**当作补救通道，见 `settle` 第 5 步）
        try? scheduler.cancelEnd(pactID: active.id)
        if doorIsSafe {
            try? scheduler.stopHeartbeat(pactID: active.id)
        } else {
            Log.pact.fault("回拨上盾失败：保留心跳窗 \(active.id.uuidString, privacy: .public) 以等待 INV-3 补关门")
        }
        notifications.cancel(ids: [
            NotificationID.pactEnd(pactID: active.id),
            NotificationID.pactWarning(pactID: active.id)
        ])

        // 4. 写历史（失败由 Reconciler 的孤儿 Pact 结转兜底）
        if var pact = try? pacts.pact(id: active.id) {
            pact.status = .expired
            pact.endAt = min(pact.endAt, highest)
            pact.settledAt = clock.now
            try? pacts.upsert(pact)
        }

        recordEvent(.clockJumpDetected, detail: "回拨 \(Int(back))s，约定已终止且已上盾")
    }

    // MARK: 私有

    private func recordEvent(_ kind: HelpeEvent.Kind, detail: String) {
        let now = clock.now
        do {
            try events.append(
                HelpeEvent(
                    kind: kind,
                    logicalDay: clock.dateKey(for: now),
                    createdAt: now,
                    detail: String(detail.prefix(140))
                )
            )
        } catch {
            Log.pact.fault("事件写入失败：\(String(describing: error), privacy: .public)")
        }
    }

    private func shortDescription(_ error: Error) -> String {
        String("\(error)".prefix(100))
    }
}
