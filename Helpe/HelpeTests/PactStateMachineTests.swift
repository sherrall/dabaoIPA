//
//  PactStateMachineTests.swift
//  HelpeTests
//
//  立约状态机关键转移（架构 §4.2）：T2 创建 / T3 开门 / T5 提前结束 / T6 到期 / T7 加时。
//  重点是**顺序**：扣款 → pacts → state → 排窗 → 清盾。
//

import XCTest
import FamilyControls
@testable import Helpe

final class PactStateMachineTests: XCTestCase {

    private var store = InMemoryFileStore()
    private var clock = FakeClock("2026-11-28T10:00:00+08:00")
    private var shield = RecordingShield(initiallyActive: true)
    private var scheduler = RecordingScheduler()
    private var env: AppEnvironment = .preview()

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = InMemoryFileStore()
        try store.ensureDirectories()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
        shield = RecordingShield(initiallyActive: true)   // 门初始是关着的（idle）
        scheduler = RecordingScheduler()
        env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: shield,
            scheduling: scheduler,
            health: FakeHealth()
        )
        // 每天的基础额度先发下来，余额 30
        _ = try env.dayCycle.ensureSettled()
        XCTAssertEqual(try env.ledger.balance(), 30)
    }

    // MARK: T2 + T3：创建 → 扣款 → 排窗 → 清盾

    func testCreateDebitsBalanceAndOpensGate() throws {
        let pact = try env.pacts.create(purpose: "看朋友动态", minutes: 15, tokenData: nil)

        // 扣款：30 - 15 = 15
        XCTAssertEqual(try env.ledger.balance(), 15)

        // 流水带 pact-spend 幂等键
        let entries = try env.ledgerRepo.allEntries()
        XCTAssertTrue(entries.contains { $0.idempotencyKey == "pact-spend:\(pact.id.uuidString)" })
        XCTAssertTrue(entries.contains { $0.pactID == pact.id && $0.amount == -15 })

        // 状态：scheduled → 因 startAt == now，create 末尾立即激活为 active
        let state = env.runtime.snapshot()
        XCTAssertEqual(state.activePact?.id, pact.id)
        XCTAssertEqual(state.phase, .active)
        XCTAssertNil(state.pendingGate, "创建成功后必须清掉门控意图")

        // INV-2 的证据：先排窗（scheduleEnd 被调用过），再清盾（removeCount > 0）
        XCTAssertTrue(scheduler.scheduleEndCalls.contains(pact.id))
        XCTAssertGreaterThan(shield.removeCount, 0, "立约后门必须打开")
        XCTAssertFalse(shield.isShieldActive)

        // 历史落盘
        let stored = try XCTUnwrap(try env.pactsRepo.pact(id: pact.id))
        XCTAssertEqual(stored.purpose, "看朋友动态")
        XCTAssertEqual(stored.status, .active)
        XCTAssertEqual(stored.plannedMinutes, 15)
    }

    func testCreateRejectsInsufficientBalance() throws {
        // 余额 30，要求 45
        assertThrowsAppError(.pact(.insufficientBalance(required: 45, available: 30))) {
            try self.env.pacts.create(purpose: "看视频", minutes: 45, tokenData: nil)
        }

        XCTAssertEqual(try env.ledger.balance(), 30, "余额不足时不得扣款")
        XCTAssertTrue(try env.pactsRepo.all().isEmpty, "余额不足时不得写历史")
        XCTAssertEqual(env.runtime.snapshot().phase, .idle)
    }

    func testCreateRejectsSecondPactWhileActive() throws {
        let first = try env.pacts.create(purpose: "回消息", minutes: 10, tokenData: nil)

        do {
            _ = try env.pacts.create(purpose: "看视频", minutes: 5, tokenData: nil)
            XCTFail("INV-1：同一时刻只允许一个进行中的立约")
        } catch let error as AppError {
            XCTAssertEqual(error, .pact(.alreadyActive(existingID: first.id)))
        }

        XCTAssertEqual(try env.ledger.balance(), 20, "第二次创建不得扣款")
    }

    func testCreateRejectsInvalidInput() throws {
        assertThrowsAppError(.pact(.invalidPurpose)) {
            try self.env.pacts.create(purpose: "   ", minutes: 10, tokenData: nil)
        }
        assertThrowsAppError(.pact(.invalidDuration(minutes: 0))) {
            try self.env.pacts.create(purpose: "看视频", minutes: 0, tokenData: nil)
        }
        assertThrowsAppError(.pact(.invalidDuration(minutes: 61))) {
            try self.env.pacts.create(purpose: "看视频", minutes: 61, tokenData: nil)
        }
    }

    // MARK: T5：提前结束 → 退款 → 先上盾 → 清 state

    func testEndEarlyRefundsUnusedMinutes() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 15, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 15)

        // 用了 5 分钟（向上取整到分钟 → 用掉 5）
        clock.advance(minutes: 5)
        try env.pacts.endEarly()

        // 退 10 分钟 → 余额 25
        XCTAssertEqual(try env.ledger.balance(), 25)

        let state = env.runtime.snapshot()
        XCTAssertNil(state.activePact, "结束后必须清 state.activePact")
        XCTAssertEqual(state.phase, .ended)

        // ⚠️ 顺序证据：先上盾（applyCount 增加），再清 state
        XCTAssertGreaterThan(shield.applyCount, 0)
        XCTAssertTrue(shield.isShieldActive, "INV-3：终态必须有盾")

        let stored = try XCTUnwrap(try env.pactsRepo.pact(id: pact.id))
        XCTAssertEqual(stored.status, .endedEarly)
        XCTAssertEqual(stored.refundedMinutes, 10)
        XCTAssertEqual(stored.usedSeconds, 300)

        // 退款只有一笔（幂等 key = pact-refund:<id>）
        let refunds = try env.ledgerRepo.allEntries().filter { $0.idempotencyKey == "pact-refund:\(pact.id.uuidString)" }
        XCTAssertEqual(refunds.count, 1)

        // 重复结束：幂等（不重复退款）
        assertThrowsAppError(.pact(.noActivePact)) { try self.env.pacts.endEarly() }
        XCTAssertEqual(try env.ledger.balance(), 25)
    }

    // MARK: T6：到期 → 上盾 → 清 state

    func testExpireIfDueSettlesAndClosesGate() throws {
        let pact = try env.pacts.create(purpose: "查资料", minutes: 10, tokenData: nil)

        // 还没到期 → 不动作
        try env.pacts.expireIfDue()
        XCTAssertEqual(env.runtime.snapshot().phase, .active)

        clock.advance(minutes: 11)
        try env.pacts.expireIfDue()

        let state = env.runtime.snapshot()
        XCTAssertEqual(state.phase, .expired)
        XCTAssertNil(state.activePact)
        XCTAssertTrue(shield.isShieldActive)

        let stored = try XCTUnwrap(try env.pactsRepo.pact(id: pact.id))
        XCTAssertEqual(stored.status, .expired)
        XCTAssertEqual(stored.usedSeconds, 600)

        // 幂等：再调一次不改变任何东西
        try env.pacts.expireIfDue()
        XCTAssertEqual(env.runtime.snapshot().phase, .expired)
        XCTAssertEqual(try env.ledger.balance(), 20)
    }

    // MARK: T3 幂等

    func testActivateIfDueIsIdempotent() throws {
        _ = try env.pacts.create(purpose: "回消息", minutes: 10, tokenData: nil)
        let removesAfterCreate = shield.removeCount

        try env.pacts.activateIfDue()
        try env.pacts.activateIfDue()

        XCTAssertEqual(env.runtime.snapshot().phase, .active)
        XCTAssertEqual(shield.removeCount, removesAfterCreate, "已 active 时不得重复清盾")
    }

    // MARK: T7：加时

    func testExtendDebitsAndPostponesEnd() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 20)

        try env.pacts.extend(minutes: 5)

        XCTAssertEqual(try env.ledger.balance(), 15)
        let state = env.runtime.snapshot()
        XCTAssertEqual(state.activePact?.plannedMinutes, 15)
        XCTAssertEqual(state.activePact?.endAt, pact.endAt.addingTimeInterval(300))

        let stored = try XCTUnwrap(try env.pactsRepo.pact(id: pact.id))
        XCTAssertEqual(stored.extendCount, 1)
        XCTAssertTrue(
            try env.ledgerRepo.allEntries().contains { $0.idempotencyKey == "pact-extend:\(pact.id.uuidString):1" }
        )
    }

    func testExtendRejectsWhenBalanceTooLow() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 28, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 2)

        assertThrowsAppError(.pact(.insufficientBalance(required: 5, available: 2))) {
            try self.env.pacts.extend(minutes: 5)
        }

        let stored = try XCTUnwrap(try env.pactsRepo.pact(id: pact.id))
        XCTAssertEqual(stored.extendCount, 0, "扣款失败不得写 pact（整笔回滚）")
        XCTAssertEqual(stored.plannedMinutes, 28)
    }

    // MARK: T1：门控意图（独立信箱，不进 state.json）

    func testGateIntentIsStoredAndConsumedOnce() throws {
        env.pacts.registerGateIntent(tokenData: nil)      // C6：不加锁、不抛错

        // 信箱化：意图写在 `data/gate-intent.json`，**不再写 state.json**
        XCTAssertNotNil(env.gateIntent.peek(now: clock.now))
        XCTAssertNil(env.runtime.snapshot().pendingGate, "意图不再进 state.json（避免让用户等 Monitor 的事务）")
        XCTAssertEqual(env.runtime.snapshot().phase, .idle, "T1 不改 phase")

        let consumed = try XCTUnwrap(env.pacts.consumePendingGate())
        XCTAssertNotNil(consumed)
        XCTAssertNil(env.gateIntent.peek(now: clock.now), "取走即清空（信箱是单条覆盖写）")
        XCTAssertNil(env.pacts.consumePendingGate(), "只能被消费一次")
    }

    func testExpiredGateIntentIsDiscarded() throws {
        env.pacts.registerGateIntent(tokenData: nil)
        clock.advance(minutes: 11)
        XCTAssertNil(env.pacts.consumePendingGate(), "超过 10 分钟的意图必须丢弃")
        XCTAssertNil(env.gateIntent.peek(now: clock.now), "过期的信不能一直躺在信箱里")
    }

    // MARK: 排窗全失败 → fail-closed + 回滚

    func testSchedulingFailureKeepsGateClosedAndThrows() throws {
        scheduler.scheduleEndError = .platform(.schedulingFailed(underlying: "test"))

        do {
            _ = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
            XCTFail("排窗失败必须抛出，不允许静默成功")
        } catch let error as AppError {
            XCTAssertEqual(error, .platform(.schedulingFailed(underlying: "test")))
        }

        // C2：排窗失败必须**整笔回滚**（退款 + 标 cancelled + 清 state），
        // 不能把「已扣款但没有回收窗」的约定留在运行态（用户付了钱却没人管门）。
        XCTAssertEqual(try env.ledger.balance(), 30, "排窗失败必须全额退款")
        let pacts = try env.pactsRepo.all()
        XCTAssertEqual(pacts.count, 1, "§3.1：pacts.json 永久保留历史 —— 回滚是标 cancelled 而不是删除")
        XCTAssertEqual(pacts.first?.status, .cancelled)
        XCTAssertEqual(pacts.first?.refundedMinutes, 10)
        XCTAssertEqual(env.runtime.snapshot().phase, .idle)
        XCTAssertNil(env.runtime.snapshot().activePact)

        // 门从来没有开过：fail-closed（INV-2）
        XCTAssertTrue(shield.isShieldActive)
        XCTAssertEqual(shield.removeCount, 0, "排窗失败时绝不能清盾（INV-2）")
    }

    // MARK: INV-1 自愈（R6）

    func testCreateSelfHealsStaleActivePactLeftByFailedRollback() throws {
        // 模拟 `rollbackCreate` 第 3 步（清 state）失败留下的残留：
        // phase 停在 scheduled + activePact 指向一条 cancelled pact
        let stale = Pact(
            purpose: "看视频",
            plannedMinutes: 10,
            startAt: clock.now,
            endAt: clock.now.addingTimeInterval(600),
            status: .cancelled,
            createdAt: clock.now
        )
        try env.pactsRepo.upsert(stale)
        try env.runtime.mutate { state in
            state.activePact = ActivePactSnapshot(pact: stale)
            state.phase = .scheduled
        }

        // 余额仍是 30（这条残留从没扣过款），直接再立一次约即可验证守卫是否放行
        let fresh = try env.pacts.create(purpose: "写周报", minutes: 5, tokenData: nil)

        XCTAssertEqual(fresh.status, .active)
        XCTAssertEqual(env.runtime.snapshot().activePact?.id, fresh.id, "残留必须被自愈清掉，而不是让用户永远立不了约")
        XCTAssertEqual(try env.pactsRepo.pact(id: stale.id)?.status, .cancelled, "历史记录仍在（终态不变）")
    }
}
