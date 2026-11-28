//
//  DayCycleService.swift
//  Shared/Services
//
//  日切（架构 §3.4）：03:00 逻辑日边界，四步**全部幂等**。
//
//    1. 结转裁剪：`balance > carryOverCap` → 一条 `carryoverForfeit` 负向流水（key = `carryover:<昨天>`）
//    2. 重置当日收入上限计数：**无需显式重置**（判定基于 earnedByReasonOnDay[dateKey]，dateKey 变了自然归零）
//    3. 发当日基础额度：`base:<今天>`
//    4. 归档：400 天前的日聚合折叠进 archive/，写 `lastSettlementDateKey`
//
//  跨多天未打开 App：**只裁一次**（不是每天裁一次）——多天不用时余额本来就该被裁到上限，
//  重复裁剪会归零。规则写死：一次裁剪，以「昨天」为 key。
//
//  触发点两处（互为兜底）：Monitor 的 `helpe.daily.settle` 窗 + 主 App 每次前台。
//

import Foundation

struct DaySettlementReport: Equatable, Sendable {
    let dateKey: String
    let forfeitedMinutes: Int
    let baseGrantedMinutes: Int
    let archivedDayCount: Int
    let balanceAfter: Int
}

final class DayCycleService {

    private let storage: FileStoring
    private let runtime: RuntimeStateRepository
    private let ledger: LedgerService
    private let ledgerRepo: LedgerRepository
    private let settings: SettingsRepository
    private let clock: ClockProviding
    private let events: EventsRepository

    init(
        storage: FileStoring,
        runtime: RuntimeStateRepository,
        ledger: LedgerService,
        ledgerRepo: LedgerRepository,
        settings: SettingsRepository,
        clock: ClockProviding,
        events: EventsRepository
    ) {
        self.storage = storage
        self.runtime = runtime
        self.ledger = ledger
        self.ledgerRepo = ledgerRepo
        self.settings = settings
        self.clock = clock
        self.events = events
    }

    /// 幂等入口：`lastSettlementDateKey == today` 时直接返回 nil（Monitor 会被重复唤醒，靠它挡）。
    @discardableResult
    func ensureSettled() throws -> DaySettlementReport? {
        let now = clock.now
        let today = clock.dateKey(for: now)

        let state = runtime.snapshot()
        guard state.lastSettlementDateKey != today else { return nil }

        let settingsValue = settings.load()
        let yesterday = clock.dateKey(for: clock.startOfLogicalDay(containing: now).addingTimeInterval(-1))

        // ── 第 1 步：结转裁剪（以「昨天」为 key，跨多天只裁一次）
        let forfeited = try ledger.carryoverTrimIfNeeded(
            forDay: yesterday,
            cap: settingsValue.carryOverCap
        )

        // ── 第 2 步：上限计数自然归零（无代码，这是按日分桶的直接收益）

        // ── 第 3 步：发当日基础额度（key = base:<今天>）
        let granted = try ledger.grantDailyBaseIfNeeded()

        // ── 第 4 步：归档 + 写幂等标记
        let archivedCount = try archiveOldDays(now: now)

        let balanceAfter = try ledgerRepo.balance()

        // ⚠️ state 写入放在账本写之后：即使中途被杀，账本已一致，只是标记未写 → 下次重跑幂等。
        try runtime.mutate { state in
            state.lastSettlementDateKey = today
            if granted > 0 {
                state.lastGrantedBaseDateKey = today
            }
            state.lastSettleAudit = LastSettleAudit(
                dateKey: today,
                forfeitedMinutes: forfeited,
                baseGrantedMinutes: granted,
                archivedDayCount: archivedCount,
                settledAt: now
            )
            // 时钟基线由 `RuntimeStateRepository.mutate` 统一推进（取 max(旧值, now)），
            // 业务层不再自己写 —— 两处都写会让「回拨检测」的判据漂移。
        }

        let report = DaySettlementReport(
            dateKey: today,
            forfeitedMinutes: forfeited,
            baseGrantedMinutes: granted,
            archivedDayCount: archivedCount,
            balanceAfter: balanceAfter
        )
        Log.dayCycle.notice(
            "日切完成 \(today, privacy: .public)：作废 \(forfeited, privacy: .public)，发放 \(granted, privacy: .public)，归档 \(archivedCount, privacy: .public) 天"
        )
        return report
    }

    /// 强制重跑（设置页/测试用）；仍然受 idempotencyKey 保护，不会重复发额度。
    @discardableResult
    func ensureSettledForcing() throws -> DaySettlementReport? {
        try runtime.mutate { state in
            state.lastSettlementDateKey = nil
        }
        return try ensureSettled()
    }

    // MARK: 私有

    /// 归档 400 天前的日聚合（只动统计字段，不影响余额与链式哈希）
    private func archiveOldDays(now: Date) throws -> Int {
        let cutoffDate = clock.calendar.date(byAdding: .day, value: -LedgerIndex.dayRetentionLimit, to: now) ?? now
        let cutoffKey = clock.dateKey(for: cutoffDate)
        let removed = try ledgerRepo.archiveDays(olderThan: cutoffKey)
        return removed.count
    }
}
