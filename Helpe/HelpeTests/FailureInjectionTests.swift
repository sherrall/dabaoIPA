//
//  FailureInjectionTests.swift
//  HelpeTests
//
//  D1 / C1 / C2 / C3 / R2 / R5 / R7 的故障注入用例。
//  **这些测试的判据是「把修复回退后必须变红」**：
//
//  C1（settle 违反 INV-4）：用「上盾必失败」的盾，在上盾回调里抓 pacts.json 的当前状态 ——
//      正确实现抓到 `.active`（说明盾在记账之前）；若有人把顺序改回「先记账后上盾」→ 抓到终态 → 红。
//  C2（create 排窗失败不回滚）：注入排窗失败，断言余额恢复、pact 变 cancelled、state 清空。
//  C3（门关不上）：注入一次瞬时上盾失败，断言账务与状态仍然收敛，且 INV-3 能把门补上。
//  R2（上盾失败剪断了补救链）：断言 `stoppedHeartbeats` 为空 —— 判据是「补救通道还在不在」，
//      不是「这次调用有没有抛错」。配一条正例，否则「根本不调 stopHeartbeat」的实现也能绿。
//  R5（补偿规则的反例）：进行中且未到期的 pact **不得**被退钱（否则放宽规则 = D1 造钱回来了）。
//  R7（D1 的结构性可测）：`InMemoryFileStore` 的锁探针断言「孤儿判定确实发生在 state 锁内」。
//
//  为什么 D1 的竞态本身不用单线程测试复现：竞态测不出来，但「读有没有发生在锁内」测得出 ——
//  R7 就是把后者钉死的那个探针。
//

import XCTest
import FamilyControls
@testable import Helpe

final class FailureInjectionTests: XCTestCase {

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
        shield = RecordingShield(initiallyActive: true)
        scheduler = RecordingScheduler()
        env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: shield,
            scheduling: scheduler,
            health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()          // 余额 30
    }

    // MARK: - C1：settle 的第一个动作必须是关门

    func testSettleClosesDoorBeforeWritingPactHistory() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 20)

        // 同一个容器上再装一个「上盾必失败」的环境（等价于另一个进程的一次结算尝试）
        let throwing = ThrowingShield(initiallyActive: true, failingTimes: 1)
        var statusAtApply: PactStatus?
        throwing.onApply = { statusAtApply = try? self.env.pactsRepo.pact(id: pact.id)?.status }
        let env2 = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: throwing,
            scheduling: scheduler,
            health: FakeHealth()
        )

        try env2.pacts.endEarly()

        // 顺序证据：上盾发生时，pacts.json 里这条约定**还没被写成终态**
        XCTAssertEqual(throwing.applyCount, 1, "settle 必须尝试关门")
        XCTAssertEqual(statusAtApply, .active, "关门必须发生在记账之前（INV-4）")

        // 上盾失败不影响账务与状态收敛
        XCTAssertEqual(try env2.ledger.balance(), 30, "退款照常到账")
        XCTAssertEqual(try env2.pactsRepo.pact(id: pact.id)?.status, .endedEarly)
        XCTAssertEqual(env2.runtime.snapshot().phase, .ended)
        XCTAssertNil(env2.runtime.snapshot().activePact)
    }

    // MARK: - C2：排窗失败必须回滚（退款 + cancelled + 清 state）

    func testSchedulingFailureRollsBackCreateWithoutLosingMinutes() throws {
        let balanceBefore = try env.ledger.balance()
        scheduler.scheduleEndError = .storage(.lockTimeout(lock: "test", timeout: 0.1))

        XCTAssertThrowsError(try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)) { error in
            XCTAssertTrue(error is AppError, "必须是 AppError")
        }

        XCTAssertEqual(try env.ledger.balance(), balanceBefore, "排窗失败必须全额退款（不得产生负余额）")

        // §3.1：pacts.json 永久保留全部历史 —— 回滚是「标 cancelled」而不是删除
        let pacts = try env.pactsRepo.all()
        XCTAssertEqual(pacts.count, 1)
        XCTAssertEqual(pacts.first?.status, .cancelled)
        XCTAssertEqual(pacts.first?.refundedMinutes, 10)

        let state = env.runtime.snapshot()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertNil(state.activePact)
        XCTAssertTrue(shield.isShieldActive, "从未开过门 → 门仍是关的")

        // 自愈不得二次退款，也不得把 cancelled 当成未终结约定收养
        let report = try env.reconciler.runIfNeeded()
        XCTAssertTrue(report.orphanSpendRefunded.isEmpty, "退款幂等：不得重复补偿")
        XCTAssertNil(report.adoptedPactID, "cancelled 是终态，不得被收养")
        XCTAssertEqual(try env.ledger.balance(), balanceBefore)
    }

    func testCancelledPactWithoutRefundIsCompensatedByReconciler() throws {
        // 模拟「回滚第 2 步成功、第 1 步（退款）失败」：pact 已 cancelled，钱还扣着
        let pactID = UUID()
        let day = clock.dateKey(for: clock.now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(
                minutes: 10,
                reason: .pact,
                dateKey: day,
                createdAt: clock.now,
                key: IdempotencyKey.pactSpend(pactID: pactID),
                pactID: pactID
            )
        ])
        try env.pactsRepo.upsert(
            Pact(
                id: pactID,
                purpose: "看视频",
                plannedMinutes: 10,
                startAt: clock.now,
                endAt: clock.now.addingTimeInterval(600),
                status: .cancelled,
                createdAt: clock.now
            )
        )
        XCTAssertEqual(try env.ledger.balance(), 20)

        let report = try env.reconciler.runIfNeeded()

        XCTAssertEqual(report.orphanSpendRefunded, [pactID.uuidString])
        XCTAssertEqual(try env.ledger.balance(), 30, "已取消但未退款的扣款必须补偿回来")
    }

    // MARK: - C3：关门失败也不能让状态卡住，且 INV-3 能补上

    func testTransientShieldFailureStillSettlesAndIsCorrectedByInvariant() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)

        let throwing = ThrowingShield(initiallyActive: true, failingTimes: 1)   // 只失败一次
        let env2 = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: throwing,
            scheduling: scheduler,
            health: FakeHealth()
        )

        try env2.pacts.endEarly()

        // 🔴 R2/R3：上盾失败时**不得剪断补救通道**。
        // 判据是「心跳窗还在不在」，不是「有没有抛错」——M4 心跳是「终结态但门还开着」
        // 的唯一自动补关门触发器，删了它就要等到用户下次开 App 或次日日切（最长 24 h）。
        XCTAssertTrue(scheduler.stoppedHeartbeats.isEmpty, "上盾失败时不得删心跳窗——那是唯一的补救触发器")

        // 上盾失败，但账务与状态必须收敛（否则用户卡在运行态）
        XCTAssertEqual(env2.runtime.snapshot().phase, .ended)
        XCTAssertEqual(try env2.pactsRepo.pact(id: pact.id)?.status, .endedEarly)
        XCTAssertEqual(try env2.ledger.balance(), 30)
        XCTAssertFalse(throwing.isShieldActive, "这一次上盾确实失败了")

        // INV-3：下一次前台/心跳把门补上
        let corrected = try env2.shieldOrchestrator.assertShieldInvariant()
        XCTAssertTrue(corrected, "INV-3 必须纠正「该闭却开着」")
        XCTAssertTrue(throwing.isShieldActive)
        XCTAssertEqual(throwing.applyCount, 2)
    }

    /// R2 正例：上盾**成功**时心跳窗仍然必须被清掉。
    /// 没有这一条，「根本不调 `stopHeartbeat`」的实现也能让上面那条断言变绿 —— 那是假绿。
    func testSuccessfulShieldStillStopsHeartbeat() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertTrue(scheduler.startedHeartbeats.contains(pact.id), "开门时必须挂上心跳窗")

        try env.pacts.endEarly()

        XCTAssertEqual(scheduler.stoppedHeartbeats, [pact.id], "门已确认安全 → 心跳窗必须收掉，别让它空转")
        XCTAssertTrue(shield.isShieldActive)
    }

    // MARK: - C3 补充：到期兜底也必须先关门
    func testExpireClosesDoorBeforeWritingPactHistory() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)

        let throwing = ThrowingShield(initiallyActive: true, failingTimes: 1)
        var statusAtApply: PactStatus?
        throwing.onApply = { statusAtApply = try? self.env.pactsRepo.pact(id: pact.id)?.status }
        let env2 = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: throwing,
            scheduling: scheduler,
            health: FakeHealth()
        )

        clock.advance(minutes: 11)                    // 越过 endAt
        try env2.pacts.expireIfDue()

        XCTAssertEqual(statusAtApply, .active, "到期结算同样必须先关门再写历史")
        XCTAssertEqual(env2.runtime.snapshot().phase, .expired)
        XCTAssertEqual(try env2.pactsRepo.pact(id: pact.id)?.status, .expired)
    }

    // MARK: - R5：补偿规则的反例（进行中的约定不得被退款）

    /// 现在只有正例（cancelled 会退）。**反例必须也在** —— 否则有人把规则放宽成
    /// 「任何未退款 spend 都退」时，正例仍然绿，而 D1 的造钱路径就原封不动回来了。
    func testActivePactIsNeverRefundedAsOrphan() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 20)
        XCTAssertEqual(try env.pactsRepo.pact(id: pact.id)?.status, .active)

        let report = try env.reconciler.runIfNeeded()

        XCTAssertTrue(report.orphanSpendRefunded.isEmpty, "进行中且未到期的 pact 绝不能被当作孤儿退款")
        XCTAssertNil(report.adoptedPactID, "收养不该发生：state 与 pacts 本来就一致")
        XCTAssertEqual(try env.ledger.balance(), 20, "余额不得变化")
        XCTAssertEqual(try env.pactsRepo.pact(id: pact.id)?.refundedMinutes, 0)
    }

    // MARK: - R7：D1 的结构性证据（锁探针）

    /// 竞态本身单线程测不出来，但「读有没有发生在锁内」测得出。
    /// 谁把 `allEntries()` / `pactsRepo.all()` 挪出临界区 → 探针立刻发现 → 这条变红。
    func testOrphanDetectionReadsInsideStateLock() throws {
        // 造一条真孤儿扣款（pacts.json 里没有这个 id），确保判定分支真的被执行
        let orphanID = UUID()
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(
                minutes: 5,
                reason: .pact,
                dateKey: clock.dateKey(for: clock.now),
                createdAt: clock.now,
                key: IdempotencyKey.pactSpend(pactID: orphanID),
                pactID: orphanID
            )
        ])

        store.resetProbes()
        let report = try env.reconciler.runIfNeeded()

        XCTAssertEqual(report.orphanSpendRefunded, [orphanID.uuidString], "孤儿扣款必须被补偿（分支确实走到了）")
        XCTAssertTrue(store.lockedReads.contains(Paths.pactsFile), "pacts.json 必须有一次读发生在 state 锁内")
        XCTAssertFalse(
            store.unlockedReads.contains(Paths.pactsFile),
            "孤儿判定必须在锁内读 pacts.json（D1：锁外读会凭空造钱）"
        )
        // `state.json` 在 INV-3 的快速路径上是**故意**无锁读的（`snapshot()` 只读不判），
        // 但 CAS 的第一段（算决策）必须在锁内 —— 用「至少有一次锁内读」来证明 inspect 生效。
        XCTAssertTrue(store.lockedReads.contains(Paths.stateFile), "CAS 第一段必须锁内读 state.json（R1）")
        XCTAssertTrue(store.lockViolations.isEmpty, "锁纪律违规：\(store.lockViolations)")
    }

    // MARK: - C6：Light / Full 分档
    /// Light 档只读 `state.json` / `pacts.json`，**不得碰全量分片**。
    /// 判据：跑完 Light 后，账本分片与索引没有任何新增读（分片文件名以 `ledger-` 开头）。
    func testRunLightNeverTouchesLedgerShards() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertTrue(store.allKeys.contains { $0.hasPrefix("data/ledger-") })

        store.resetProbes()
        let report = try env.reconciler.runLight()

        XCTAssertTrue(report.ranLightOnly)
        // 只统计真正的账本分片（`ledger-index.json` 不算分片，用 Paths 的判定器过滤）
        let touchedShards = (store.lockedReads + store.unlockedReads).filter { path in
            let name = (path as NSString).lastPathComponent
            return Paths.month(fromLedgerShardFileName: name) != nil
        }
        XCTAssertTrue(touchedShards.isEmpty, "Light 档不许读账本分片（扩展会被杀进程）：\(touchedShards)")
        XCTAssertNotNil(try env.pactsRepo.pact(id: pact.id))
    }

    // MARK: - 并发窗口三条（C5 止损 / M4 / M3）

    /// 在「锁外读到 index」之后注入一笔收入，模拟并发 append。
    /// 用 `injectAfterUnlockedRead` 而不是多线程：**窗口是确定的**，判定也就是确定的。
    private func injectAppendAfterIndexRead(minutes: Int) {
        store.injectAfterUnlockedRead(of: Paths.ledgerIndexFile) {
            _ = try? self.env.ledgerRepo.append([
                LedgerEntry.income(
                    minutes: minutes,
                    reason: .step,
                    dateKey: self.clock.dateKey(for: self.clock.now),
                    createdAt: self.clock.now,
                    key: "test-concurrent:\(UUID().uuidString)"
                )
            ])
        }
    }

    /// T1：CAS 必须**主动放弃**，而不是把并发 append 的成果覆盖掉。
    func testRebuildIndexAbandonsWhenConcurrentAppendLands() throws {
        let trueBalance = try env.ledger.balance()          // 30

        // 造坏索引：balance 多 7（模拟历史漂移）
        var broken = try env.ledgerRepo.index()
        broken.balance += 7
        try store.write(broken, to: Paths.ledgerIndexFile)

        injectAppendAfterIndexRead(minutes: 5)

        let rebuilt = try env.ledgerRepo.rebuildIndex()

        // ① 期间有新流水 → 必须返回 nil（放弃），不能返回一个基于旧快照的结果
        XCTAssertNil(rebuilt, "并发写入时必须放弃本轮重建（CAS），而不是覆盖别人")
        // ② 那笔 5 分钟收入必须还在（旧实现「整段进锁」也要保留它）
        let after = try env.ledger.balance()
        XCTAssertEqual(after, trueBalance + 7 + 5, "重建不得吞掉窗口内写入的流水；实际 \(after)")

        // ③ 下一轮（没有并发）必须能收敛回真值
        store.afterUnlockedRead = nil
        let second = try env.ledgerRepo.rebuildIndex()
        XCTAssertEqual(second?.balance, trueBalance + 5, "第二轮应当把 +7 的漂移修掉")
    }

    /// T2：`verify()` 只改两个字段，**不得整结构回写**（否则并发 append 的余额被冲掉）。
    func testVerifyDoesNotClobberConcurrentAppend() throws {
        let trueBalance = try env.ledger.balance()

        injectAppendAfterIndexRead(minutes: 5)

        let report = try env.ledgerRepo.verify()
        // 这次自检看到的是「旧索引 vs 新流水」的一致快照，所以结论必然是不一致
        XCTAssertFalse(report.isConsistent, "注入的 append 落在读 index 之后，因此本轮应判不一致")

        let after = try env.ledger.balance()
        XCTAssertEqual(after, trueBalance + 5, "verify 只改 lastVerifyAt/needsVerify，不得回滚并发写入的余额；实际 \(after)")
    }

    /// T3：锁外判定读到「已终结」，但锁内重判时它变回了「进行中」→ **不得清 state**。
    /// 这是「副作用类外提」必须锁内重判的判据（这里用 CAS 反而会误放弃）。
    func testStateMismatchDoesNotClearStateWhenPactBecomesLiveBeforePublish() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertEqual(env.runtime.snapshot().activePact?.id, pact.id)

        // 先在 pacts.json 里把它改成终态，让「锁外判定」看到的是 cancelled
        var stored = try XCTUnwrap(try env.pactsRepo.pact(id: pact.id))
        stored.status = .cancelled
        try env.pactsRepo.upsert(stored)

        // 在「锁外读 pacts.json」之后，把它救回 active（模拟另一个进程把它写回）
        store.injectAfterUnlockedRead(of: Paths.pactsFile) {
            guard var live = try? self.env.pactsRepo.pact(id: pact.id) else { return }
            live.status = .active
            try? self.env.pactsRepo.upsert(live)
        }

        _ = try env.reconciler.runIfNeeded()

        // 锁外那次判定说「无效 Pact」，于是门被关了一次（幂等）；真正的写按锁内新鲜 pacts 判定
        XCTAssertEqual(
            env.runtime.snapshot().activePact?.id,
            pact.id,
            "锁内重判发现它又活了 → 不得清 state（否则用户已付的时间被吞掉）"
        )
    }
}
