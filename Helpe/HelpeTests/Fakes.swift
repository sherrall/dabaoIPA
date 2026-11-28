//
//  Fakes.swift
//  HelpeTests
//
//  测试替身（架构 §8）。三条硬规则让这些 Fake 成为可能：
//  1. 时间只能来自 `ClockProviding`；
//  2. 文件只能来自 `FileStoring`；
//  3. 系统能力只能来自协议。
//
//  有了它们，「03:00 日切」「跨 3 天只裁一次」「扣款后崩溃」都能毫秒级复现。
//

import Foundation
import FamilyControls
import XCTest
@testable import Helpe

// MARK: - 存储

/// 内存存储。实现复用 `Shared/Core/InMemoryFileStore`（与 `AppEnvironment.preview()` 同一份），
/// 避免测试与预览两套语义漂移。
typealias InMemoryStore = InMemoryFileStore

// MARK: - 时钟

final class FakeClock: ClockProviding {

    var now: Date
    var calendar: Calendar

    init(_ iso: String, timeZone: TimeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? TimeZone.current) {
        self.now = ISO8601DateFormatter().date(from: iso) ?? Date(timeIntervalSince1970: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        self.calendar = calendar
    }

    func dateKey(for date: Date) -> String {
        LogicalDay.dateKey(for: date, calendar: calendar)
    }

    func startOfLogicalDay(containing date: Date) -> Date {
        LogicalDay.startOfLogicalDay(containing: date, calendar: calendar)
    }

    func secondsBetween(_ a: Date, _ b: Date) -> Double {
        b.timeIntervalSince(a)
    }

    /// 模拟「用户改系统时间」：注入后直接返回给定值（正数 = 回拨）
    var simulatedBackwardJump: TimeInterval?

    /// 默认行为与生产实现一致（策略纯函数，测试无需重复实现）；
    /// 需要精确控制时用 `simulatedBackwardJump` 覆盖。
    func backwardJump(highestObserved: Date, tolerance: TimeInterval) -> TimeInterval? {
        if let simulated = simulatedBackwardJump { return simulated }
        let back = highestObserved.timeIntervalSince(now)
        return back > tolerance ? back : nil
    }

    // MARK: 推进

    func advance(minutes: Int) {
        now = now.addingTimeInterval(Double(minutes) * 60)
    }

    func advance(seconds: Int) {
        now = now.addingTimeInterval(Double(seconds))
    }

    func advance(days: Int) {
        now = now.addingTimeInterval(Double(days) * 24 * 3600)
    }
}

// MARK: - 屏蔽

final class RecordingShield: ShieldControlling {

    private(set) var applyCount = 0
    private(set) var removeCount = 0
    private(set) var clearCount = 0
    private(set) var isShieldActive: Bool

    /// 上盾失败注入（验证 fail-closed 分支）
    var applyError: AppError?

    init(initiallyActive: Bool = true) {
        self.isShieldActive = initiallyActive
    }

    func applyShield(selection: FamilyActivitySelection) throws {
        applyCount += 1
        if let error = applyError { throw error }
        isShieldActive = true
    }

    func removeShield() throws {
        removeCount += 1
        isShieldActive = false
    }

    func clearAllSettings() throws {
        clearCount += 1
        isShieldActive = false
    }

    /// 模拟系统侧状态被外部改变
    func forceActive(_ value: Bool) {
        isShieldActive = value
    }
}

// MARK: - 故障注入：会失败的上盾

/// 上盾可按次失败的盾（`remainingApplyFailures` 次失败后恢复正常）。
///
/// 三个用途：
/// 1. 证明 `settle()` 的**第一个动作**是关门 —— `onApply` 在抛错前回调，
///    此刻 `pacts.json` 里应当还是 `.active`（若有人把顺序改回「先记账后上盾」，测试立刻红）；
/// 2. 证明上盾失败**不会**让账务与状态卡住（钱该退还是退、phase 该终态还是终态）；
/// 3. 证明「关门失败」之后 `assertShieldInvariant` 能把门补上（瞬时故障）。
final class ThrowingShield: ShieldControlling {

    private(set) var applyCount = 0
    private(set) var removeCount = 0
    private(set) var isShieldActive: Bool

    /// 还要失败几次（0 = 不再失败）
    var remainingApplyFailures: Int
    var applyError: AppError = .platform(.shieldApplyFailed(underlying: "injected-shield-failure"))
    var removeError: AppError?

    /// 每次上盾前回调（用于「顺序证据」）
    var onApply: (() -> Void)?

    init(initiallyActive: Bool = true, failingTimes: Int = 1) {
        self.isShieldActive = initiallyActive
        self.remainingApplyFailures = failingTimes
    }

    func applyShield(selection: FamilyActivitySelection) throws {
        applyCount += 1
        onApply?()
        if remainingApplyFailures > 0 {
            remainingApplyFailures -= 1
            throw applyError
        }
        isShieldActive = true
    }

    func removeShield() throws {
        removeCount += 1
        if let error = removeError { throw error }
        isShieldActive = false
    }

    func clearAllSettings() throws {
        isShieldActive = false
    }
}

// MARK: - 排窗

final class RecordingScheduler: PactScheduling {

    private(set) var scheduleEndCalls: [UUID] = []
    private(set) var cancelEndCalls: [UUID] = []
    private(set) var startedHeartbeats: [UUID] = []
    private(set) var stoppedHeartbeats: [UUID] = []
    private(set) var cancelAllCount = 0
    private(set) var dailySettlementCount = 0
    private(set) var activityNames: Set<String> = []

    /// 预设排定精度（默认精确到分钟）
    var precision: SchedulingPrecision = .exactMinute
    /// 注入失败：验证「M1/M2 全失败 → degraded / 抛错」分支
    var scheduleEndError: AppError?
    var heartbeatError: AppError?

    var monitoredActivities: [String] { activityNames.sorted() }

    func scheduleEnd(for pact: Pact) throws -> SchedulingPrecision {
        scheduleEndCalls.append(pact.id)
        if let error = scheduleEndError {
            throw error
        }
        activityNames.insert(HelpeActivityName.end(pactID: pact.id))
        return precision
    }

    func cancelEnd(pactID: UUID) throws {
        cancelEndCalls.append(pactID)
        activityNames.remove(HelpeActivityName.end(pactID: pactID))
    }

    func startHeartbeat(pactID: UUID, everyMinutes: Int) throws {
        if let error = heartbeatError { throw error }
        startedHeartbeats.append(pactID)
        activityNames.insert(HelpeActivityName.heartbeat(pactID: pactID, slot: 0))
    }

    func stopHeartbeat(pactID: UUID) throws {
        stoppedHeartbeats.append(pactID)
        activityNames.remove(HelpeActivityName.heartbeat(pactID: pactID, slot: 0))
    }

    func scheduleDailySettlement() throws {
        dailySettlementCount += 1
        activityNames.insert(HelpeActivityName.dailySettle)
    }

    func cancelAll() throws {
        cancelAllCount += 1
        activityNames.removeAll()
    }
}

// MARK: - 健康数据

final class FakeHealth: HealthDataProviding {

    var available: Bool
    var steps: Int
    var exerciseMinutes: Double
    var mindfulMinutes: Double
    var authorizationError: AppError?
    var queryError: AppError?

    private(set) var authorizationRequestCount = 0
    private(set) var queryCount = 0

    init(steps: Int = 0,
         exerciseMinutes: Double = 0,
         mindfulMinutes: Double = 0,
         available: Bool = true) {
        self.steps = steps
        self.exerciseMinutes = exerciseMinutes
        self.mindfulMinutes = mindfulMinutes
        self.available = available
    }

    var isAvailable: Bool { available }

    func requestAuthorizationIfNeeded() async throws {
        authorizationRequestCount += 1
        if let error = authorizationError { throw error }
    }

    func dailySteps(on date: Date) async throws -> Int {
        queryCount += 1
        if let error = queryError { throw error }
        return steps
    }

    func dailyExerciseMinutes(on date: Date) async throws -> Double {
        if let error = queryError { throw error }
        return exerciseMinutes
    }

    func dailyMindfulMinutes(on date: Date) async throws -> Double {
        if let error = queryError { throw error }
        return mindfulMinutes
    }
}

// MARK: - 通知

/// 复用 Shared 里的记录式实现（主 App 与扩展都不会真的发通知）
typealias FakeNotifier = RecordingNotificationScheduler

// MARK: - 容器装配

extension AppEnvironment {

    static func testing(storage: FileStoring = InMemoryStore(),
                        clock: ClockProviding = FakeClock("2026-11-28T10:00:00+08:00"),
                        shield: ShieldControlling = RecordingShield(),
                        scheduling: PactScheduling = RecordingScheduler(),
                        health: HealthDataProviding = FakeHealth(),
                        notifications: NotificationScheduling = FakeNotifier()) -> AppEnvironment {
        assemble(
            storage: storage,
            clock: clock,
            shield: shield,
            scheduling: scheduling,
            health: health,
            notifications: notifications,
            backup: UnavailableBackupService()
        )
    }
}

// MARK: - 通用断言辅助

extension XCTestCase {

    /// 断言抛出的 `AppError` 等于期望值（`AppError` 是 Equatable，便于精确比对）
    func assertThrowsAppError<T>(
        _ expected: AppError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () throws -> T
    ) {
        do {
            _ = try body()
            XCTFail("应当抛出 \(expected)，但没有抛错", file: file, line: line)
        } catch let error as AppError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("抛出了非 AppError：\(error)", file: file, line: line)
        }
    }

    /// 断言不抛错并返回值
    func value<T>(file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) -> T? {
        do {
            return try body()
        } catch {
            XCTFail("不应抛错：\(error)", file: file, line: line)
            return nil
        }
    }
}
