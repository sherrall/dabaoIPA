//
//  DayCycleTests.swift
//  HelpeTests
//
//  日切四步 + 结转裁剪 + 跨多天只裁一次（架构 §3.4）。
//

import XCTest
import FamilyControls
@testable import Helpe

final class DayCycleTests: XCTestCase {

    private var store = InMemoryFileStore()
    private var clock = FakeClock("2026-11-28T10:00:00+08:00")
    private var health = FakeHealth()
    private var env: AppEnvironment = .preview()

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = InMemoryFileStore()
        try store.ensureDirectories()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
        health = FakeHealth()
        env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: RecordingShield(),
            scheduling: RecordingScheduler(),
            health: health
        )
    }

    // MARK: 首次日切

    func testFirstSettleGrantsBaseAndMarksDay() throws {
        let report = try XCTUnwrap(try env.dayCycle.ensureSettled())

        XCTAssertEqual(report.dateKey, "2026-11-28")
        XCTAssertEqual(report.baseGrantedMinutes, 30)
        XCTAssertEqual(report.forfeitedMinutes, 0)
        XCTAssertEqual(try env.ledger.balance(), 30)

        let state = env.runtime.snapshot()
        XCTAssertEqual(state.lastSettlementDateKey, "2026-11-28")
        XCTAssertEqual(state.lastGrantedBaseDateKey, "2026-11-28")
        XCTAssertEqual(state.lastSettleAudit?.baseGrantedMinutes, 30)
    }

    func testSettleIsIdempotentWithinSameDay() throws {
        _ = try env.dayCycle.ensureSettled()
        let second = try env.dayCycle.ensureSettled()
        XCTAssertNil(second, "同一天第二次必须直接返回 nil")
        XCTAssertEqual(try env.ledger.balance(), 30)
    }

    // MARK: 结转裁剪

    func testCarryoverTrimCapsBalance() throws {
        // 造一个 300 分钟的余额
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 300, reason: .base, dateKey: day, createdAt: now, key: "seed:300")
        ])
        XCTAssertEqual(try env.ledger.balance(), 300)

        let report = try XCTUnwrap(try env.dayCycle.ensureSettled())

        // 上限 120：作废 180，再发 30 → 150（裁剪在发放之前，顺序按架构 §3.4）
        XCTAssertEqual(report.forfeitedMinutes, 180)
        XCTAssertEqual(try env.ledger.balance(), 150)

        // 裁剪是一条显式负向流水，所以「余额 == 流水求和」仍然成立
        let verification = try env.ledgerRepo.verify()
        XCTAssertTrue(verification.isConsistent)

        let forfeits = try env.ledgerRepo.entries(inLogicalDay: day)
            .filter { $0.reason == .carryoverForfeit }
        XCTAssertEqual(forfeits.count, 1)
        XCTAssertEqual(forfeits.first?.amount, -180)
        XCTAssertEqual(forfeits.first?.idempotencyKey, "carryover:2026-11-27", "key 用「昨天」")
    }

    func testMultiDayOfflineTrimsOnlyOnce() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 500, reason: .base, dateKey: day, createdAt: now, key: "seed:500")
        ])

        // 三天没打开 App，然后一次日切
        clock.advance(days: 3)
        let report = try XCTUnwrap(try env.dayCycle.ensureSettled())

        XCTAssertEqual(report.forfeitedMinutes, 380, "500 - 120 = 380，只裁一次")
        XCTAssertEqual(try env.ledger.balance(), 150, "裁到 120 后再发 30")

        let all = try env.ledgerRepo.allEntries()
        let forfeitCount = all.filter { $0.reason == .carryoverForfeit }.count
        XCTAssertEqual(forfeitCount, 1, "跨多天只允许一条裁剪流水")

        // 同一天再调一次不会重复裁
        XCTAssertNil(try env.dayCycle.ensureSettled())
        let after = try env.ledgerRepo.allEntries().filter { $0.reason == .carryoverForfeit }.count
        XCTAssertEqual(after, 1)
    }

    func testBalanceBelowCapIsNotTrimmed() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 60, reason: .base, dateKey: day, createdAt: now, key: "seed:60")
        ])

        let report = try XCTUnwrap(try env.dayCycle.ensureSettled())
        XCTAssertEqual(report.forfeitedMinutes, 0, "60 < 120，不裁剪")
    }

    // MARK: 上限计数自然归零

    func testDailyCapResetsOnNewLogicalDay() async throws {
        // 第一天：步数顶满 20
        health.steps = 100_000
        let day1 = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(day1, 20)

        // 跨过 03:00 边界
        clock.advance(days: 1)
        _ = try env.dayCycle.ensureSettled()
        XCTAssertEqual(env.runtime.snapshot().lastSettlementDateKey, "2026-11-29")

        // 第二天同样的原始数据 → 重新赚满（因为 earnedByReasonOnDay 的 key 变了）
        let day2 = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(day2, 20)
        XCTAssertEqual(try env.ledgerRepo.earned(onLogicalDay: "2026-11-29", reason: .step), 20)
    }

    // MARK: 逻辑日边界（03:00）

    func testLogicalDayBoundaryIsThreeAM() throws {
        let beforeBoundary = FakeClock("2026-11-28T02:30:00+08:00")
        XCTAssertEqual(beforeBoundary.dateKey(for: beforeBoundary.now), "2026-11-27")

        let afterBoundary = FakeClock("2026-11-28T03:00:00+08:00")
        XCTAssertEqual(afterBoundary.dateKey(for: afterBoundary.now), "2026-11-28")
    }
}
