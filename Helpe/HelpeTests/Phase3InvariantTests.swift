//
//  Phase3InvariantTests.swift
//  HelpeTests
//
//  Phase 3 不变量故障注入（架构 §4.3 INV-1..INV-4 + §10.0 原则 2/6/7）。
//
//  ⚠️ 这三条用例的判据是「把修复回退后必须变红」，而不是「正常路径能跑通」：
//   A. settle 的**第一个动作**是关门 → 用「退款写盘失败」证明关门没被记账挡住。
//      （反例：若顺序改回「退款 → pacts → 上盾」，退款一抛错，上盾永不执行 → applyCount == 0）
//   B. create 的排窗失败必须回滚 → 用「排窗必失败」证明余额回到调用前、phase 归 idle。
//   C. 孤儿判定必须与写方共用同一把锁 → 用「扣款已落、pact 未写」的**中间态 + 并发 Reconciler**
//      证明自愈不会凭空造钱（等价于 §10.0 原则 7 的最小可执行版本）。
//
//  替身命名与 `HelpeTests/Fakes.swift` 对齐：`RecordingShield` / `ThrowingShield` /
//  `RecordingScheduler` / `FakeClock` / `InMemoryFileStore` 全部复用，本文件只新增
//  `FaultInjectingStore`（按路径注入写失败）与 `Box`（跨线程传非 Sendable 容器）。
//

import XCTest
import FamilyControls
@testable import Helpe

// MARK: - 跨线程传值（AppEnvironment 不是 Sendable，测试里用这个装一下）

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

// MARK: - 替身：可注入「第 N 次写某个文件失败」

/// 包装 `InMemoryFileStore`，对指定路径的第 N 次写入抛 `AppError.storage(.ioFailed)`。
///
/// 为什么要这一层而不是给 `InMemoryFileStore` 加开关：失败注入必须落在 **`FileStoring` 协议边界**上，
/// 这样它才同时适用于 `AtomicJSONStore` 与内存实现，也不会让生产代码为测试多一个分支。
///
/// ⚠️ `withLock` 必须转发给**同一个** base 实例，否则「跨线程互斥」这件事就测不出来了（用例 C 依赖它）。
private final class FaultInjectingStore: FileStoring {

    let base: InMemoryFileStore
    /// 只匹配这个相对路径
    var failWritesTo: String?
    /// 第几次匹配到的写失败（1 = 第一次匹配的写）
    var failOnWriteNumber: Int = 1

    private var matchedWriteCount = 0
    private(set) var writeLog: [String] = []

    init(_ base: InMemoryFileStore = InMemoryFileStore()) {
        self.base = base
    }

    var rootURL: URL { base.rootURL }

    func ensureDirectories() throws { try base.ensureDirectories() }
    func url(_ relativePath: String) -> URL { base.url(relativePath) }
    func exists(_ relativePath: String) -> Bool { base.exists(relativePath) }

    func read<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T? {
        try base.read(type, relativePath)
    }

    func write<T: Encodable>(_ value: T, to relativePath: String) throws {
        writeLog.append(relativePath)
        if let target = failWritesTo, relativePath == target {
            matchedWriteCount += 1
            if matchedWriteCount == failOnWriteNumber {
                throw AppError.storage(.ioFailed(path: relativePath, underlying: "injected-write-failure"))
            }
        }
        try base.write(value, to: relativePath)
    }

    func readData(_ relativePath: String) throws -> Data? { try base.readData(relativePath) }
    func writeData(_ data: Data, to relativePath: String) throws { try base.writeData(data, to: relativePath) }
    func remove(_ relativePath: String) throws { try base.remove(relativePath) }
    func childFileNames(_ relativeDirectory: String) throws -> [String] { try base.childFileNames(relativeDirectory) }

    func withLock<T>(_ name: LockName, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        try base.withLock(name, timeout: timeout, body)
    }
}

// MARK: - 用例

final class Phase3InvariantTests: XCTestCase {

    private var clock = FakeClock("2026-11-28T10:00:00+08:00")

    override func setUpWithError() throws {
        try super.setUpWithError()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
    }

    // MARK: - A. INV-4：settle 的第一个动作必须是关门

    /// 判据：**退款写盘失败**时，盾仍然已经关了。
    ///
    /// 为什么不用「上盾失败」来测顺序：`RecordingShield.applyShield` 是「先计数再抛错」，
    /// 用 `applyError` 注入时 `applyCount` 一样会 +1，测不出顺序。
    /// 反过来把**记账**打坏才有判别力：
    ///   · 正确实现（关门 → 退款 → pacts → state）：applyCount == 1 且 isShieldActive == true；
    ///   · 回退到旧顺序（退款 → pacts → 上盾）：退款先抛 → applyCount == 0 且 isShieldActive == false。
    func testSettleClosesGateEvenWhenRefundWriteFails() throws {
        let store = FaultInjectingStore()
        try store.ensureDirectories()
        let shield = RecordingShield(initiallyActive: true)
        let env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: shield,
            scheduling: RecordingScheduler(),
            health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()                                   // 余额 30
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 20)
        clock.advance(minutes: 4)                                             // 用掉 4 分钟 → 应退 6

        let appliesAtStart = shield.applyCount
        store.failWritesTo = Paths.ledgerShard(month: "2026-11")
        store.failOnWriteNumber = 1

        XCTAssertThrowsError(try env.pacts.endEarly(), "退款写盘失败必须向上抛（留给下一轮重试）") { error in
            XCTAssertTrue(error is AppError)
        }

        // ── 核心断言：门关没关，与「抛没抛错」无关
        XCTAssertEqual(shield.applyCount, appliesAtStart + 1, "INV-4：关门是第一个动作，必须已执行")
        XCTAssertTrue(shield.isShieldActive, "记账失败不得让门开着（这是「门永远开着」的唯一判据）")

        // ── 状态不前推：留给下一轮（Bootstrap / 心跳）重试，而不是把用户卡在「已结束但没退款」
        let state = env.runtime.snapshot()
        XCTAssertEqual(state.phase, .active, "记账失败 → phase 不前推")
        XCTAssertEqual(state.activePact?.id, pact.id)

        // ── 重试一次（熔断解除）：只退一次，余额正确
        store.failWritesTo = nil
        try env.pacts.endEarly()

        XCTAssertEqual(try env.ledger.balance(), 26, "30 - 10（扣）+ 6（退，用了 4 分钟）")
        XCTAssertEqual(env.runtime.snapshot().phase, .ended)

        let refunds = try env.ledgerRepo.allEntries()
            .filter { $0.idempotencyKey == IdempotencyKey.pactRefund(pactID: pact.id) }
        XCTAssertEqual(refunds.count, 1, "退款幂等：key = pact-refund:<id>")
        XCTAssertEqual(refunds.first?.amount, 6)

        // ── 账本自洽没有被失败路径破坏
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent)
    }

    /// INV-4 的第二半：上盾**真的失败**时，结算仍必须收敛（不能卡在运行态）。
    func testSettleStillConvergesWhenShieldApplyThrows() throws {
        let store = FaultInjectingStore()
        try store.ensureDirectories()
        let shield = RecordingShield(initiallyActive: true)
        let env = AppEnvironment.testing(
            storage: store, clock: clock, shield: shield,
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()
        let pact = try env.pacts.create(purpose: "查资料", minutes: 10, tokenData: nil)
        clock.advance(minutes: 10)

        // 同一个容器上换一个「上盾必失败一次」的盾（等价于另一个进程的一次尝试）
        let throwing = ThrowingShield(initiallyActive: true, failingTimes: 1)
        let env2 = AppEnvironment.testing(
            storage: store, clock: clock, shield: throwing,
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        try env2.pacts.endEarly()

        XCTAssertEqual(throwing.applyCount, 1, "必须尝试过关门")
        XCTAssertFalse(throwing.isShieldActive, "这一次确实没关上")
        // 状态收敛（钱退得回来、状态能前进）——失败的是「关门」，靠 INV-3 下一轮补
        XCTAssertEqual(try env2.pactsRepo.pact(id: pact.id)?.status, .endedEarly)
        XCTAssertEqual(env2.runtime.snapshot().phase, .ended)
        XCTAssertEqual(try env2.ledger.balance(), 20, "10 分钟用满 → 退 0（30 - 10）")

        // INV-3：下一次前台/心跳把门补上
        let corrected = try env2.shieldOrchestrator.assertShieldInvariant()
        XCTAssertTrue(corrected, "INV-3 必须纠正「该闭却开着」")
        XCTAssertTrue(throwing.isShieldActive)
    }

    // MARK: - B. create 排窗失败必须回滚（钱扣了门没开）

    /// 判据：余额回到调用前 + phase == .idle + pacts.json 里这条**不是** active/scheduled +
    /// 自愈不得二次退款。
    ///
    /// ⚠️ 与任务描述的一处修正（按 §10.0 原则 5「先 grep 再报」）：
    /// 任务写的是「pact 已删」，但架构 §3.1 规定 `pacts.json` **永久保留全部历史**，
    /// 现有实现（`PactService.rollbackCreate`）是标 `.cancelled` 而**不删除**。
    /// 断言按实现契约写：`status == .cancelled`，`count == 1`（记录了、但已作废）。
    func testCreateRollsBackFullyWhenSchedulingFails() throws {
        let env = AppEnvironment.testing(
            storage: InMemoryFileStore(), clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        try env.storage.ensureDirectories()
        _ = try env.dayCycle.ensureSettled()                                  // 30
        let before = try env.ledger.balance()

        let scheduler = RecordingScheduler()
        scheduler.scheduleEndError = .platform(.schedulingFailed(underlying: "injected"))
        let env2 = AppEnvironment.testing(
            storage: env.storage, clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: scheduler, health: FakeHealth()
        )

        XCTAssertThrowsError(
            try env2.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil),
            "排窗失败必须抛错（不允许静默成功）"
        )

        // 1) 钱回去了
        XCTAssertEqual(try env2.ledger.balance(), before, "排窗失败必须全额退款")

        // 2) 状态回到 idle，没有 activePact（否则用户卡在 scheduled，永远开不了门）
        let state = env2.runtime.snapshot()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertNil(state.activePact)

        // 3) 历史保留但作废
        let pacts = try env2.pactsRepo.all()
        XCTAssertEqual(pacts.count, 1, "pacts.json 永久保留历史")
        XCTAssertEqual(pacts.first?.status, .cancelled)
        XCTAssertEqual(pacts.first?.refundedMinutes, 10)

        // 4) 门全程是关的（从未 openGate）
        XCTAssertTrue(env2.shield.isShieldActive)

        // 5) 自愈必须理解 cancelled：既不能二次退款，也不能把 cancelled 当未终结约定收养
        let report = try env2.reconciler.runIfNeeded()
        XCTAssertTrue(report.orphanSpendRefunded.isEmpty, "退款幂等，不得重复补偿")
        XCTAssertNil(report.adoptedPactID, "cancelled 是终态")
        XCTAssertEqual(try env2.ledger.balance(), before)

        // 6) 账本自洽
        XCTAssertTrue(try env2.ledgerRepo.verify().isConsistent)
    }

    // MARK: - C. 孤儿判定与写方共用同一把锁（不许读中间态）

    /// 场景：`PactService.create()` 的临界区正在执行「扣款已落盘、pact 还没写」的**中间态**，
    /// 此时另一个线程（等价于 Monitor 唤醒的另一个进程）跑 `Reconciler.runIfNeeded()`。
    ///
    /// 期望：Reconciler 被 `.state` 锁挡住 → 它只能看到事务**提交后**的状态 → 不退款。
    /// 如果读方不拿锁（D1 的原始形态），它会在 300 ms 内读完并追加 `pact-refund-orphan`
    /// → 用户既留着约定又拿回钱（余额凭空变多，而 `verify()` 因为「余额 == 流水求和」依然通过）。
    func testReconcilerCannotSeeIntermediateStateWhileCreateHoldsTheLock() throws {
        let store = InMemoryFileStore()
        try store.ensureDirectories()
        let env = AppEnvironment.testing(
            storage: store, clock: clock,
            shield: RecordingShield(initiallyActive: false),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()                                   // 30
        XCTAssertEqual(try env.ledger.balance(), 30)

        let pactID = UUID()
        let now = clock.now
        let day = clock.dateKey(for: now)
        let spend = LedgerEntry.expense(
            minutes: 10, reason: .pact, dateKey: day, createdAt: now,
            key: IdempotencyKey.pactSpend(pactID: pactID), pactID: pactID
        )
        let pact = Pact(
            id: pactID, purpose: "看视频", plannedMinutes: 10,
            startAt: now, endAt: now.addingTimeInterval(600),
            status: .active, createdAt: now
        )

        let box = Box(env)
        let spendPersisted = DispatchSemaphore(value: 0)
        let allowCommit = DispatchSemaphore(value: 0)

        // ── 写方：手工复刻 create() 的事务体（扣款 → 停住 → 写 pact），全程持 .state 锁
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? store.withLock(.state) {
                _ = try? box.value.ledgerRepo.appendWithoutLock([spend])
                spendPersisted.signal()                 // 「钱已经扣了」
                allowCommit.wait()                      // 停在这里 = 中间态
                try? box.value.pactsRepo.upsertWithoutLock(pact)
            }
        }

        XCTAssertEqual(spendPersisted.wait(timeout: .now() + 5), .success, "写方应已落扣款")

        // ── 读方：另一个线程跑自愈
        let reconcilerDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? box.value.reconciler.runIfNeeded()
            reconcilerDone.signal()
        }

        // 中间态窗口内，Reconciler 必须还没跑完（被同一把锁挡住 = 看不到中间态）
        XCTAssertEqual(
            reconcilerDone.wait(timeout: .now() + 0.3), .timedOut,
            "Reconciler 必须申请 create 用的那把 .state 锁；不申请就会读到「钱扣了、pact 没有」"
        )

        // ── 让写方提交（pact 落盘），再看 Reconciler 的结论
        allowCommit.signal()
        XCTAssertEqual(reconcilerDone.wait(timeout: .now() + 5), .success, "自愈应能在事务提交后完成")

        XCTAssertEqual(try env.pactsRepo.pact(id: pactID)?.status, .active, "约定存在")
        XCTAssertEqual(try env.ledger.balance(), 20, "30 - 10，**不得**出现孤儿补偿")
        let orphanRefunds = try env.ledgerRepo.allEntries()
            .filter { $0.idempotencyKey == IdempotencyKey.pactRefundOrphan(pactID: pactID) }
        XCTAssertTrue(orphanRefunds.isEmpty, "中间态被判成孤儿 = 余额凭空多 10 分钟")
    }

    /// 反面：**真孤儿**（崩溃残留，pact 永远不会被写进来）必须被补偿，且只补一次。
    func testRealOrphanSpendIsRefundedExactlyOnce() throws {
        let env = AppEnvironment.testing(
            storage: InMemoryFileStore(), clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        try env.storage.ensureDirectories()
        _ = try env.dayCycle.ensureSettled()

        let orphanID = UUID()
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(
                minutes: 12, reason: .pact, dateKey: day, createdAt: now,
                key: IdempotencyKey.pactSpend(pactID: orphanID), pactID: orphanID
            )
        ])
        XCTAssertEqual(try env.ledger.balance(), 18)

        let first = try env.reconciler.runIfNeeded()
        XCTAssertEqual(first.orphanSpendRefunded, [orphanID.uuidString])
        XCTAssertEqual(try env.ledger.balance(), 30)

        let second = try env.reconciler.runIfNeeded()
        XCTAssertTrue(second.orphanSpendRefunded.isEmpty, "幂等：`pact-refund-orphan:<id>` 挡住第二次")
        XCTAssertEqual(try env.ledger.balance(), 30)

        // 同一 Pact 的两种退款 key 加起来不得超过扣款额（这是「余额凭空变多」的最终判据）
        let refundTotal = try env.ledgerRepo.allEntries()
            .filter { $0.pactID == orphanID && $0.amount > 0 }
            .reduce(0) { $0 + $1.amount }
        XCTAssertEqual(refundTotal, 12, "退款总额必须恰好等于扣款额")
    }

    // MARK: - 状态机剩余转移的判据（T1 / T4 / T9 / T10）

    /// T1（C6 补充 2 后的契约）：意图走**独立信箱** `data/gate-intent.json`，
    /// **不写 `state.json`、不加锁、不抛错**。
    /// 判据有两面：① 信箱里有；② `state.pendingGate` 是 nil（否则「扩展又去抢大锁了」会悄悄回来）。
    func testGateIntentGoesToMailboxNotState() throws {
        let env = AppEnvironment.testing(
            storage: InMemoryFileStore(), clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        try env.storage.ensureDirectories()

        env.pacts.registerGateIntent(tokenData: nil)          // 不再 throws、不再接 timeout

        XCTAssertNil(env.runtime.snapshot().pendingGate, "意图不得再写回 state.json（那是扩展抢大锁的入口）")
        XCTAssertNotNil(env.gateIntent.peek(now: clock.now), "意图必须在信箱里")

        let consumed = env.pacts.consumePendingGate()
        XCTAssertNotNil(consumed)
        XCTAssertNil(env.gateIntent.peek(now: clock.now), "消费后信箱必须清空")
        XCTAssertNil(env.pacts.consumePendingGate(), "只能消费一次")

        // 过期意图：信箱里也不该再被读出
        env.pacts.registerGateIntent(tokenData: nil)
        clock.advance(minutes: 11)
        XCTAssertNil(env.gateIntent.peek(now: clock.now), "超过 10 分钟的意图必须视为不存在")
        XCTAssertNil(env.pacts.consumePendingGate())
    }

    /// D1 的**结构性**判据（比 CC-02 的多线程版更确定，两者互补）：
    /// `InMemoryFileStore` 的锁探针记录每一次「读发生在锁内还是锁外」。
    /// `Reconciler` 里 5 处 `storage.assertInLock(Paths.pactsFile, …)` 只要被挪出临界区，
    /// `lockViolations` 立刻非空。
    ///
    /// 为什么还要这条：CC-02 证明的是「端到端不退款」，这条证明「读本身在锁内」——
    /// 前者可能因为超时/调度巧合而假绿，后者是纯结构断言。
    func testOrphanDetectionStaysInsideStateLock() throws {
        let store = InMemoryFileStore()
        try store.ensureDirectories()
        let env = AppEnvironment.testing(
            storage: store, clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()                                   // 30

        // 造一个真孤儿：扣款在、pact 不在（这样 repairOrphanSpends / repairOrphanPacts 都会被走到）
        let orphanID = UUID()
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(
                minutes: 7, reason: .pact, dateKey: day, createdAt: now,
                key: IdempotencyKey.pactSpend(pactID: orphanID), pactID: orphanID
            )
        ])

        store.resetProbes()
        _ = try env.reconciler.runIfNeeded()

        XCTAssertTrue(
            store.lockViolations.isEmpty,
            "孤儿判定 / state 重判 / 收养判定里的 pacts.json 读必须全在 state 锁内，违规：\(store.lockViolations)"
        )
        XCTAssertEqual(try env.ledger.balance(), 30, "真孤儿仍要被正确补偿（探针不能改变行为）")
    }

    func testPhaseTransitionsT4AndT9() throws {
        let env = AppEnvironment.testing(
            storage: InMemoryFileStore(), clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        try env.storage.ensureDirectories()
        _ = try env.dayCycle.ensureSettled()
        _ = try env.pacts.create(purpose: "回消息", minutes: 10, tokenData: nil)

        // T4：startAt + 60s 之前不得标 running
        XCTAssertEqual(env.runtime.snapshot().phase, .active)
        try env.pacts.markRunningIfNeeded()
        XCTAssertEqual(env.runtime.snapshot().phase, .active, "< 60s 不转 running")

        clock.advance(seconds: 61)
        try env.pacts.markRunningIfNeeded()
        XCTAssertEqual(env.runtime.snapshot().phase, .running)

        // T9：settled/ended/expired → idle，且幂等
        try env.pacts.endEarly()
        XCTAssertEqual(env.runtime.snapshot().phase, .ended)
        try env.pacts.settleToIdleIfNeeded()
        XCTAssertEqual(env.runtime.snapshot().phase, .idle)
        try env.pacts.settleToIdleIfNeeded()
        XCTAssertEqual(env.runtime.snapshot().phase, .idle, "幂等")
    }

    /// T10：抹除必须「先停监控 → 再清盾」。
    /// 顺序用共享调用日志断言（`RecordingShield` / `RecordingScheduler` 各自只记次数，测不出顺序）。
    func testWipeStopsMonitoringBeforeClearingShield() throws {
        let log = CallLog()
        let shield = LoggingShield(log: log)
        let scheduler = LoggingScheduler(log: log)
        let env = AppEnvironment.testing(
            storage: InMemoryFileStore(), clock: clock,
            shield: shield, scheduling: scheduler, health: FakeHealth()
        )
        try env.storage.ensureDirectories()

        try env.shieldOrchestrator.clearAll()

        XCTAssertEqual(log.calls, ["scheduler.cancelAll", "shield.clearAllSettings"],
                       "T10 顺序：先停监控再清盾（反了会留下「监控已停但门还开着」）")
    }
}

// MARK: - 顺序断言用的调用日志（`Fakes.swift` 缺这一对，建议后续合并进去）

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ call: String) {
        lock.lock(); defer { lock.unlock() }
        storage.append(call)
    }

    var calls: [String] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

private final class LoggingShield: ShieldControlling {

    private let log: CallLog
    private(set) var isShieldActive = true

    init(log: CallLog) { self.log = log }

    func applyShield(selection: FamilyActivitySelection) throws {
        log.append("shield.applyShield")
        isShieldActive = true
    }

    func removeShield() throws {
        log.append("shield.removeShield")
        isShieldActive = false
    }

    func clearAllSettings() throws {
        log.append("shield.clearAllSettings")
        isShieldActive = false
    }
}

private final class LoggingScheduler: PactScheduling {

    private let log: CallLog

    init(log: CallLog) { self.log = log }

    var monitoredActivities: [String] { [] }

    @discardableResult
    func scheduleEnd(for pact: Pact) throws -> SchedulingPrecision {
        log.append("scheduler.scheduleEnd")
        return .exactMinute
    }

    func cancelEnd(pactID: UUID) throws { log.append("scheduler.cancelEnd") }
    func startHeartbeat(pactID: UUID, everyMinutes: Int) throws { log.append("scheduler.startHeartbeat") }
    func stopHeartbeat(pactID: UUID) throws { log.append("scheduler.stopHeartbeat") }
    func scheduleDailySettlement() throws { log.append("scheduler.scheduleDailySettlement") }

    func cancelAll() throws {
        log.append("scheduler.cancelAll")
    }
}
