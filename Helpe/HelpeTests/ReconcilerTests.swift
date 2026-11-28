//
//  ReconcilerTests.swift
//  HelpeTests
//
//  自愈（架构 §2.4 失败回滚）：模拟「扣款成功但后面的步骤没写完」这类真实崩溃场景。
//

import XCTest
import FamilyControls
@testable import Helpe

final class ReconcilerTests: XCTestCase {

    private var store = InMemoryFileStore()
    private var clock = FakeClock("2026-11-28T10:00:00+08:00")
    private var shield = RecordingShield(initiallyActive: true)
    private var env: AppEnvironment = .preview()

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = InMemoryFileStore()
        try store.ensureDirectories()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
        shield = RecordingShield(initiallyActive: true)
        env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: shield,
            scheduling: RecordingScheduler(),
            health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()   // 余额 30
    }

    // MARK: 1. 孤儿扣款 ← 「扣款后进程被杀」

    func testOrphanPactSpendIsRefunded() throws {
        let orphanPactID = UUID()
        let now = clock.now
        let day = clock.dateKey(for: now)

        // 模拟崩溃现场：账本里有 pact-spend，但 pacts.json 里没有这条 Pact
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(
                minutes: 20,
                reason: .pact,
                dateKey: day,
                createdAt: now,
                key: IdempotencyKey.pactSpend(pactID: orphanPactID),
                pactID: orphanPactID
            )
        ])
        XCTAssertEqual(try env.ledger.balance(), 10)
        XCTAssertTrue(try env.pactsRepo.all().isEmpty)

        let report = try env.reconciler.runIfNeeded()

        XCTAssertEqual(report.orphanSpendRefunded, [orphanPactID.uuidString])
        XCTAssertFalse(report.isClean)
        XCTAssertEqual(try env.ledger.balance(), 30, "孤儿扣款必须全额补偿")

        // 补偿用的是专用 key，不与正常退款混淆
        let compensation = try env.ledgerRepo.allEntries()
            .filter { $0.idempotencyKey == IdempotencyKey.pactRefundOrphan(pactID: orphanPactID) }
        XCTAssertEqual(compensation.count, 1)
        XCTAssertEqual(compensation.first?.amount, 20)

        // 再跑一次：幂等，不会二次补偿
        let second = try env.reconciler.runIfNeeded()
        XCTAssertTrue(second.orphanSpendRefunded.isEmpty)
        XCTAssertEqual(try env.ledger.balance(), 30)
    }

    func testOrphanSpendIsNotRefundedTwiceWhenNormalRefundExists() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        clock.advance(minutes: 2)
        try env.pacts.endEarly()

        // 正常退款已经存在，Reconciler 不应再补一笔
        let report = try env.reconciler.runIfNeeded()
        XCTAssertTrue(report.orphanSpendRefunded.isEmpty)
        XCTAssertEqual(try env.ledger.balance(), 28, "30 - 10 + 8 = 28（用了 2 分钟，退 8 分钟）")
        XCTAssertNotNil(try env.pactsRepo.pact(id: pact.id))
    }

    // MARK: 2. 孤儿 Pact ← 「到了 endAt 但 Monitor 没被唤醒」

    func testOrphanPactPastEndAtIsSettled() throws {
        // 直接写一条已过期但状态还是 active 的 Pact（模拟 Monitor 漏唤醒）
        let now = clock.now
        let stalePact = Pact(
            purpose: "查资料",
            plannedMinutes: 10,
            startAt: now.addingTimeInterval(-3600),
            endAt: now.addingTimeInterval(-600),
            status: .active,
            createdAt: now.addingTimeInterval(-3600)
        )
        try env.pactsRepo.upsert(stalePact)

        let report = try env.reconciler.runIfNeeded()
        XCTAssertEqual(report.orphanPactsSettled, [stalePact.id.uuidString])

        let stored = try XCTUnwrap(try env.pactsRepo.pact(id: stalePact.id))
        XCTAssertEqual(stored.status, .expired)
        XCTAssertNotNil(stored.settledAt)
    }

    // MARK: 3. state 与实际不一致

    func testStatePointingToMissingPactIsCleared() throws {
        let ghostID = UUID()
        try env.runtime.mutate { state in
            state.phase = .active
            state.activePact = ActivePactSnapshot(
                id: ghostID,
                purpose: "幽灵约定",
                plannedMinutes: 10,
                startAt: self.clock.now.addingTimeInterval(-60),
                endAt: self.clock.now.addingTimeInterval(540),
                status: .active
            )
        }

        let report = try env.reconciler.runIfNeeded()

        XCTAssertTrue(report.stateCleared)
        let state = env.runtime.snapshot()
        XCTAssertNil(state.activePact)
        XCTAssertEqual(state.phase, .idle)

        // 门必须重新关上（INV-3 由 Bootstrap 的 assertShieldInvariant 负责，
        // 这里手动跑一次确认契约成立）
        _ = try env.shieldOrchestrator.assertShieldInvariant()
        XCTAssertTrue(shield.isShieldActive)
    }

    // MARK: 4. 钱包不变量 ← 「索引余额被写坏」

    func testBalanceMismatchRebuildsIndex() throws {
        // 先造 3 条流水
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 5, reason: .mindful, dateKey: day, createdAt: now, key: "mindful:\(day):t5"),
            LedgerEntry.income(minutes: 4, reason: .step, dateKey: day, createdAt: now, key: "step:\(day):t4")
        ])
        let correctBalance = try env.ledgerRepo.balance()

        // 直接把索引里的余额写坏（模拟外部篡改 / 半写）
        var broken = try env.ledgerRepo.index()
        broken.balance += 999
        try store.write(broken, to: Paths.ledgerIndexFile)
        XCTAssertEqual(try env.ledgerRepo.balance(), correctBalance + 999)

        let report = try env.reconciler.runIfNeeded()

        XCTAssertTrue(report.balanceMismatch)
        XCTAssertTrue(report.indexRebuilt)
        XCTAssertEqual(try env.ledgerRepo.balance(), correctBalance, "重建后余额必须回到流水求和")
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent)
    }

    // MARK: 5. 链式哈希不符 → 只记事件、不覆盖数据

    func testChainHashMismatchDoesNotOverwriteData() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 5, reason: .mindful, dateKey: day, createdAt: now, key: "mindful:\(day):t5")
        ])

        // 篡改索引里的 chainHash（数据本身不动）
        var tampered = try env.ledgerRepo.index()
        tampered.chainHash = ChainHash.genesis
        try store.write(tampered, to: Paths.ledgerIndexFile)

        let report = try env.reconciler.runIfNeeded()

        XCTAssertTrue(report.chainHashMismatch, "必须报告链不一致")
        XCTAssertFalse(report.indexRebuilt, "余额仍然一致 → 不该重建")
        XCTAssertEqual(try env.ledgerRepo.balance(), 35, "用户数据不得被覆盖（30 + 5）")
        XCTAssertEqual(try env.ledgerRepo.earned(onLogicalDay: day, reason: .mindful), 5)
    }

    // MARK: INV-3：终态必须有盾

    func testShieldInvariantClosesGateWhenTerminal() throws {
        shield.forceActive(false)   // 模拟「该闭却开着」
        try env.runtime.mutate { state in
            state.phase = .expired
            state.activePact = nil
        }

        let corrected = try env.shieldOrchestrator.assertShieldInvariant()

        XCTAssertTrue(corrected)
        XCTAssertTrue(shield.isShieldActive)

        // 已经关闭时不再重复上盾
        let again = try env.shieldOrchestrator.assertShieldInvariant()
        XCTAssertFalse(again)
    }
}
