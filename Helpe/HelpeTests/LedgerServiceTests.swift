//
//  LedgerServiceTests.swift
//  HelpeTests
//
//  账本三件事：幂等、每日上限、余额自洽（架构 §9 第 5/6 步的完成判据）。
//

import XCTest
import FamilyControls
@testable import Helpe

final class LedgerServiceTests: XCTestCase {

    // 不用隐式解包（`!`）声明：全部给默认值，setUp 里换成每个用例独立的实例
    private var store = InMemoryFileStore()
    private var clock = FakeClock("2026-11-28T10:00:00+08:00")
    private var health = FakeHealth()
    private var env: AppEnvironment = .preview()

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = InMemoryFileStore()
        try store.ensureDirectories()
        // 上午 10:00，逻辑日 = 2026-11-28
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

    // MARK: 每日基础额度

    func testGrantDailyBaseOnlyOncePerDay() throws {
        let first = try env.ledger.grantDailyBaseIfNeeded()
        XCTAssertEqual(first, 30, "默认 baseDailyMinutes = 30")

        let second = try env.ledger.grantDailyBaseIfNeeded()
        XCTAssertEqual(second, 0, "同一天第二次必须返回 0（幂等 key = base:<dateKey>）")

        XCTAssertEqual(try env.ledger.balance(), 30)

        // 换一天 → 再发一次
        clock.advance(days: 1)
        let nextDay = try env.ledger.grantDailyBaseIfNeeded()
        XCTAssertEqual(nextDay, 30)
        XCTAssertEqual(try env.ledger.balance(), 60)
    }

    // MARK: 健康数据幂等（TC-04）

    func testSyncHealthIsIdempotent() async throws {
        // 3400 步 × (1/1000) = 3.4 → 向下取整 3 分钟
        health.steps = 3400
        health.exerciseMinutes = 0
        health.mindfulMinutes = 0

        let first = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(first, 3)

        let second = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(second, 0, "连调两次第二次新增必须为 0")

        XCTAssertEqual(try env.ledger.balance(), 3)
        XCTAssertEqual(try env.ledgerRepo.earned(onLogicalDay: "2026-11-28", reason: .step), 3)
    }

    func testStepsRespectDailyCap() async throws {
        // 100000 步 = 100 分钟，但步数每日上限 20
        health.steps = 100_000

        let granted = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(granted, 20, "步数每日上限 20 分钟（spec F2）")

        let again = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(again, 0, "已达上限后再同步不产生流水")

        // 即使走了一整天的新步数，超上限也不再加
        health.steps = 200_000
        let more = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(more, 0)
    }

    func testExerciseConversionUsesRuleRate() async throws {
        // 运动 40 分钟 × 0.5 = 20 分钟（正好触顶 dailyCap 20）
        health.exerciseMinutes = 40
        let granted = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(granted, 20)

        health.exerciseMinutes = 60
        let again = try await env.ledger.syncHealthToLedger()
        XCTAssertEqual(again, 0)
    }

    // MARK: 学习打卡

    func testStudySessionRespectsDailyCap() throws {
        // 每次会话 +5 分钟，每日上限 15 → 第 4 次为 0
        let first = try (env.ledger as? LedgerService)?.recordStudySession(sessionMinutes: 25, sessionID: UUID())
        XCTAssertEqual(first, 5)
        _ = try (env.ledger as? LedgerService)?.recordStudySession(sessionMinutes: 25, sessionID: UUID())
        _ = try (env.ledger as? LedgerService)?.recordStudySession(sessionMinutes: 25, sessionID: UUID())

        let fourth = try (env.ledger as? LedgerService)?.recordStudySession(sessionMinutes: 25, sessionID: UUID())
        XCTAssertEqual(fourth, 0, "每日上限 15 分钟已用完")
        XCTAssertEqual(try env.ledgerRepo.earned(onLogicalDay: "2026-11-28", reason: .study), 15)
    }

    func testStudySessionSameSessionIDIsDeduplicated() throws {
        let sessionID = UUID()
        let ledger = try XCTUnwrap(env.ledger as? LedgerService)

        let first = try ledger.recordStudySession(sessionMinutes: 25, sessionID: sessionID)
        XCTAssertEqual(first, 5)

        // 同一个会话重复提交（进程重启后重放）→ 不应重复入账
        let replay = try ledger.recordStudySession(sessionMinutes: 25, sessionID: sessionID)
        XCTAssertEqual(try env.ledgerRepo.earned(onLogicalDay: "2026-11-28", reason: .study), 5)
        XCTAssertEqual(replay, 0, "幂等命中时返回 0")
    }

    // MARK: 余额自洽 + 链式哈希

    func testBalanceEqualsSumOfEntriesAndChainHashVerifies() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)

        let entries: [LedgerEntry] = [
            LedgerEntry.income(minutes: 30, reason: .base, dateKey: day, createdAt: now, key: "base:\(day)"),
            LedgerEntry.income(minutes: 8, reason: .step, dateKey: day, createdAt: now, key: "step:\(day):t8"),
            LedgerEntry.expense(minutes: 15, reason: .pact, dateKey: day, createdAt: now, key: "pact-spend:\(UUID().uuidString)")
        ]

        let outcome = try env.ledgerRepo.append(entries)
        XCTAssertEqual(outcome.appended.count, 3)
        XCTAssertTrue(outcome.skippedDuplicates.isEmpty)

        XCTAssertEqual(try env.ledgerRepo.balance(), 23)
        XCTAssertEqual(outcome.index.lifetimeEarned, 38)
        XCTAssertEqual(outcome.index.lifetimeSpent, 15)

        let report = try env.ledgerRepo.verify()
        XCTAssertTrue(report.isConsistent, "余额必须等于 Σ amount")
        XCTAssertTrue(report.chainHashMatches, "重放链式哈希必须与索引一致")
        XCTAssertEqual(report.replayedBalance, 23)
        XCTAssertEqual(report.entryCount, 3)
        XCTAssertNotEqual(outcome.index.chainHash, ChainHash.genesis)
    }

    func testAppendDeduplicatesByIdempotencyKey() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)
        let entry = LedgerEntry.income(minutes: 30, reason: .base, dateKey: day, createdAt: now, key: "base:\(day)")

        let first = try env.ledgerRepo.append([entry])
        XCTAssertEqual(first.appended.count, 1)

        let second = try env.ledgerRepo.append([entry])
        XCTAssertEqual(second.appended.count, 0, "同一 key 必须静默跳过")
        XCTAssertEqual(second.skippedDuplicates, ["base:\(day)"])
        XCTAssertEqual(try env.ledgerRepo.balance(), 30)
    }

    // MARK: 每日上限只读索引

    func testEarnedLookupUsesIndexNotFullScan() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 12, reason: .mindful, dateKey: day, createdAt: now, key: "mindful:\(day):t12")
        ])

        let index = try env.ledgerRepo.index()
        XCTAssertEqual(index.earned(onLogicalDay: day, reason: .mindful), 12)
        XCTAssertEqual(index.aggregate(forLogicalDay: day).earn, 12)
        XCTAssertEqual(index.entriesCount, 1)
        XCTAssertEqual(index.recentIdempotencyKeys, ["mindful:\(day):t12"])
    }
}
