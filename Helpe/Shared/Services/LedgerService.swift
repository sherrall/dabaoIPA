//
//  LedgerService.swift
//  Shared/Services
//
//  记账策略层：所有「额度变化」的业务语义都在这里，Repository 只负责原子落盘。
//
//  四条纪律：
//  1. 每日上限判定**只读** `index.earnedByReasonOnDay[dateKey]`（O(1)），不扫流水；
//  2. 所有写入都带 idempotencyKey，重复调用天然去重（同步健康数据连点两次 → 新增 0）；
//  3. 余额不足在**这里**拦（业务判断），不在 Repository；
//  4. 时间只来自 `clock`，健康数据只来自 `HealthDataProviding`。
//
//  ⚠️ 全 Services 层通用纪律（违反必抛 `lockReentrancy`）：
//  `RuntimeStateRepository.mutate` 的临界区内**只允许**调用 `*WithoutLock` 系列
//  （`LedgerRepository.appendWithoutLock` / `PactRepository.upsertWithoutLock` /
//  `EventsRepository.appendWithoutLock`）。普通 `append` / `upsert` / `record` 会再拿一次
//  `.state` 大锁，重入检测直接抛错。事务外才用带锁版本。
//

import Foundation

// MARK: - 协议（架构 §7）

protocol LedgerServiceProtocol {
    func balance() throws -> Int
    func todaySummary() throws -> DayAggregate
    /// 当日只发一次（幂等 key = `base:<dateKey>`），返回本次实际发放分钟（已发过返回 0）
    @discardableResult
    func grantDailyBaseIfNeeded() throws -> Int
    /// 返回本次新增分钟（连调两次第二次必为 0）
    @discardableResult
    func syncHealthToLedger() async throws -> Int
    func recordStudySession(minutes: Int) throws
    func recentEntries(limit: Int) throws -> [LedgerEntry]
}

// MARK: - 实现

final class LedgerService: LedgerServiceProtocol {

    private let storage: FileStoring
    private let repo: LedgerRepository
    private let settings: SettingsRepository
    private let events: EventsRepository
    private let clock: ClockProviding
    /// 扩展上下文里为 nil（拿不到 HealthKit entitlement）
    private let health: HealthDataProviding?

    init(
        storage: FileStoring,
        repo: LedgerRepository,
        settings: SettingsRepository,
        events: EventsRepository,
        clock: ClockProviding,
        health: HealthDataProviding? = nil
    ) {
        self.storage = storage
        self.repo = repo
        self.settings = settings
        self.events = events
        self.clock = clock
        self.health = health
    }

    // MARK: 查询

    func balance() throws -> Int {
        try repo.balance()
    }

    func todaySummary() throws -> DayAggregate {
        let day = clock.dateKey(for: clock.now)
        var aggregate = try repo.index().aggregate(forLogicalDay: day)
        // 拒绝次数不在账本里（不涉及分钟），从 events 取
        aggregate.rejectCount = (try? events.count(ofKind: .gateRejected, logicalDay: day)) ?? 0
        return aggregate
    }

    func recentEntries(limit: Int) throws -> [LedgerEntry] {
        try repo.recentEntries(limit: limit)
    }

    /// 当日某来源已入账分钟（每日上限判定的唯一入口）
    func earnedToday(source: EarnSource) throws -> Int {
        let day = clock.dateKey(for: clock.now)
        return try repo.earned(onLogicalDay: day, reason: source.ledgerReason)
    }

    // MARK: 收入

    @discardableResult
    func grantDailyBaseIfNeeded() throws -> Int {
        let now = clock.now
        let day = clock.dateKey(for: now)
        let settingsValue = settings.load()

        guard settingsValue.baseDailyMinutes > 0 else { return 0 }
        guard try repo.earned(onLogicalDay: day, reason: .base) == 0 else { return 0 }

        let entry = LedgerEntry.income(
            minutes: settingsValue.baseDailyMinutes,
            reason: .base,
            dateKey: day,
            createdAt: now,
            key: IdempotencyKey.base(dateKey: day)
        )
        let outcome = try repo.append([entry])
        guard !outcome.appended.isEmpty else { return 0 }
        Log.ledger.notice("发放每日基础额度 \(settingsValue.baseDailyMinutes, privacy: .public) 分钟（\(day, privacy: .public)）")
        return settingsValue.baseDailyMinutes
    }

    @discardableResult
    func syncHealthToLedger() async throws -> Int {
        guard let health = health, health.isAvailable else {
            throw AppError.platform(.healthUnavailable)
        }
        let settingsValue = settings.load()
        guard settingsValue.healthSyncEnabled else { return 0 }

        let now = clock.now
        let day = clock.dateKey(for: now)
        let index = try repo.index()

        let steps = try await health.dailySteps(on: now)
        let exercise = try await health.dailyExerciseMinutes(on: now)
        let mindful = try await health.dailyMindfulMinutes(on: now)

        var entries: [LedgerEntry] = []

        let stepDelta = EarnConversionService.delta(
            source: .step,
            raw: Double(max(0, steps)),
            rule: settingsValue.rule(for: EarnSource.step),
            alreadyEarned: index.earned(onLogicalDay: day, reason: .step),
            dateKey: day
        )
        if let delta = stepDelta {
            entries.append(
                LedgerEntry.income(
                    minutes: delta.minutes,
                    reason: .step,
                    dateKey: day,
                    createdAt: now,
                    key: delta.idempotencyKey
                )
            )
        }

        let exerciseDelta = EarnConversionService.delta(
            source: .exercise,
            raw: max(0, exercise),
            rule: settingsValue.rule(for: EarnSource.exercise),
            alreadyEarned: index.earned(onLogicalDay: day, reason: .exercise),
            dateKey: day
        )
        if let delta = exerciseDelta {
            entries.append(
                LedgerEntry.income(
                    minutes: delta.minutes,
                    reason: .exercise,
                    dateKey: day,
                    createdAt: now,
                    key: delta.idempotencyKey
                )
            )
        }

        let mindfulDelta = EarnConversionService.delta(
            source: .mindful,
            raw: max(0, mindful),
            rule: settingsValue.rule(for: EarnSource.mindful),
            alreadyEarned: index.earned(onLogicalDay: day, reason: .mindful),
            dateKey: day
        )
        if let delta = mindfulDelta {
            entries.append(
                LedgerEntry.income(
                    minutes: delta.minutes,
                    reason: .mindful,
                    dateKey: day,
                    createdAt: now,
                    key: delta.idempotencyKey
                )
            )
        }

        guard !entries.isEmpty else { return 0 }

        let outcome = try repo.append(entries)
        let granted = outcome.appended.reduce(0) { $0 + $1.amount }
        if granted > 0 {
            Log.ledger.notice("健康数据入账 \(granted, privacy: .public) 分钟（\(day, privacy: .public)）")
        }
        return granted
    }

    /// 学习打卡（规格 F2：完成一次计时 = 5 分钟，与计时长短无关；每日上限约束）。
    /// - Parameter minutes: 本次会话计时分钟数（用于有效性判断与审计，不参与换算）
    @discardableResult
    func recordStudySession(sessionMinutes: Int, sessionID: UUID) throws -> Int {
        let now = clock.now
        let day = clock.dateKey(for: now)
        let settingsValue = settings.load()
        let rule = settingsValue.rule(for: EarnSource.study)

        guard sessionMinutes > 0 else { return 0 }

        let already = try repo.earned(onLogicalDay: day, reason: .study)
        let credit = EarnConversionService.studySessionMinutes(rule: rule, alreadyEarned: already)
        guard credit > 0 else {
            Log.ledger.notice("学习打卡已达每日上限（\(day, privacy: .public)）")
            return 0
        }

        let entry = LedgerEntry.income(
            minutes: credit,
            reason: .study,
            dateKey: day,
            createdAt: now,
            key: IdempotencyKey.study(dateKey: day, sessionID: sessionID)
        )
        let outcome = try repo.append([entry])
        return outcome.appended.isEmpty ? 0 : credit
    }

    /// 协议签名（架构 §7）：自动生成会话 ID
    func recordStudySession(minutes: Int) throws {
        _ = try recordStudySession(sessionMinutes: minutes, sessionID: UUID())
    }

    // MARK: 支出与退款（供 PactService 在受控事务内调用）

    /// 立约扣款。**必须在 PactService 的 state 锁临界区内通过 `appendWithoutLock` 调用**，
    /// 这里给出的是「自带加锁」版本（独立用例，如加时）。
    @discardableResult
    func applySpend(minutes: Int, reason: LedgerReason, pactID: UUID, key: String) throws -> LedgerEntry? {
        guard minutes > 0 else { return nil }
        let balance = try repo.balance()
        guard minutes <= balance else {
            throw AppError.pact(.insufficientBalance(required: minutes, available: balance))
        }
        let entry = LedgerEntry.expense(
            minutes: minutes,
            reason: reason,
            dateKey: clock.dateKey(for: clock.now),
            createdAt: clock.now,
            key: key,
            pactID: pactID
        )
        let outcome = try repo.append([entry])
        return outcome.appended.first
    }

    /// 退款（一个 Pact 只退一次，key = `pact-refund:<id>`）。返回实际退回分钟。
    @discardableResult
    func refund(pactID: UUID, minutes: Int, key: String? = nil) throws -> Int {
        guard minutes > 0 else { return 0 }
        let now = clock.now
        let entry = LedgerEntry.income(
            minutes: minutes,
            reason: .refund,
            dateKey: clock.dateKey(for: now),
            createdAt: now,
            key: key ?? IdempotencyKey.pactRefund(pactID: pactID),
            pactID: pactID
        )
        let outcome = try repo.append([entry])
        return outcome.appended.reduce(0) { $0 + $1.amount }
    }

    // MARK: 结转裁剪（DayCycle 调用）

    /// 日切时的结转裁剪：`balance > carryOverCap` 的部分用**显式负向流水**作废，
    /// 保证「余额 == 流水求和」永不破（架构 §3.4 第 1 步）。
    /// - Parameter dayKey: 用「昨天」的 key，保证跨多天只裁一次。
    @discardableResult
    func carryoverTrimIfNeeded(forDay dayKey: String, cap: Int) throws -> Int {
        let balance = try repo.balance()
        guard cap >= 0, balance > cap else { return 0 }
        let forfeited = balance - cap
        let now = clock.now
        let entry = LedgerEntry.expense(
            minutes: forfeited,
            reason: .carryoverForfeit,
            dateKey: clock.dateKey(for: now),
            createdAt: now,
            key: IdempotencyKey.carryover(dateKey: dayKey)
        )
        let outcome = try repo.append([entry])
        let applied = outcome.appended.isEmpty ? 0 : forfeited
        if applied > 0 {
            Log.dayCycle.notice("结转超额作废 \(applied, privacy: .public) 分钟（key: carryover:\(dayKey, privacy: .public)）")
        }
        return applied
    }

    // MARK: 上限

    func remainingCapToday(source: EarnSource) throws -> Int {
        let settingsValue = settings.load()
        let rule = settingsValue.rule(for: source)
        let already = try earnedToday(source: source)
        return EarnConversionService.remainingCap(rule: rule, alreadyEarned: already)
    }
}
