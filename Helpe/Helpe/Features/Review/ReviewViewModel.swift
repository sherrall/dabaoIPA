//
//  ReviewViewModel.swift
//  Helpe（主 App target）
//
//  复盘的 ViewModel（架构 §8 + RootView 接线注记：**只读 `ledgerRepo.index().byLogicalDay`，
//  不碰原始流水**——F6 的口径）。组装规则：
//  · 折线点：日模式 = 最近 7 个逻辑日（含今天，最后一点即今天）；
//    周模式 = 本周一至周日逐日净消耗。标签全部是已格式化字符串（"11/22" / "周一"）。
//    ⚠️ 小时粒度需要读原始流水，违反 F6 口径，本轮不做（见回传说明）。
//  · 统计卡：区间内 ΣDayAggregate（earn / spend / pactCount）+ events 的 gateRejected 计数
//    （拒绝不在账本里，`LedgerIndex.apply` 不维护 rejectCount，必须从 events.json 取）。
//  · 徽章：由索引数据确定性推导（首笔账 / 拒绝 5 次 / 盈余 / 累计 7 天有记录）。
//
//  ⚠️ `refresh()` 幂等且**永不抛错**：读失败 → 空态 / 0 值 / 错误文案，不 crash。
//

import Foundation
import Combine

@MainActor
final class ReviewViewModel: ObservableObject {

    // MARK: 状态

    @Published var data: ReviewViewData

    private let env: AppEnvironment

    // MARK: 生命周期

    init(env: AppEnvironment, initialMode: ReviewMode = .day) {
        self.env = env
        self.data = ReviewViewData(mode: initialMode, rangeTitle: "", isLoading: true)
        refresh()
    }

    /// Preview / 测试专用
    static func preview() -> ReviewViewModel {
        ReviewViewModel(env: .preview(), initialMode: .day)
    }

    // MARK: 刷新

    func refresh() {
        rebuild(mode: data.mode)
    }

    /// 切换 日 / 周。同模式重复调用是空操作（幂等）。
    func setMode(_ mode: ReviewMode) {
        guard mode != data.mode else { return }
        rebuild(mode: mode)
    }

    /// 错误态重试
    func retry() {
        refresh()
    }

    // MARK: - 私有：组装

    private func rebuild(mode: ReviewMode) {
        let now = env.clock.now
        let calendar = env.clock.calendar
        let todayStart = env.clock.startOfLogicalDay(containing: now)
        let todayKey = env.clock.dateKey(for: now)

        var index: LedgerIndex?
        var readFailed = false
        do {
            index = try env.ledgerRepo.index()
        } catch {
            readFailed = true
            Log.app.error("复盘读取账本索引失败：\(String(describing: error), privacy: .public)")
        }

        // 区间：mode 决定参与聚合的逻辑日集合（正序，不含未来日）
        var dayKeys: [String] = []
        var rangeTitle = ""
        var pointLabels: [String] = []

        switch mode {
        case .day:
            // 日模式：最近 7 个逻辑日（含今天）。折线最后一点即今天；
            // 汇总卡只统计今天。小时粒度需要原始流水，违反 F6 口径，不做。
            for offset in (0...6).reversed() {
                let dayStart = calendar.date(byAdding: .day, value: -offset, to: todayStart) ?? now
                dayKeys.append(env.clock.dateKey(for: dayStart))
                pointLabels.append(Self.shortDateFormatter.string(from: dayStart))
            }
            rangeTitle = "今天 · \(Self.longDateFormatter.string(from: todayStart))"

        case .week:
            // 周模式：本周一 03:00 起的 7 个逻辑日（周一…周日）
            let weekday = calendar.component(.weekday, from: todayStart) // 1=周日 … 7=周六
            let daysSinceMonday = (weekday + 5) % 7
            let weekStart = calendar.date(byAdding: .day, value: -daysSinceMonday, to: todayStart) ?? now
            for offset in 0...6 {
                let dayStart = calendar.date(byAdding: .day, value: offset, to: weekStart) ?? now
                dayKeys.append(env.clock.dateKey(for: dayStart))
                pointLabels.append(Self.weekdayLabel(dayStart, calendar: calendar))
            }
            let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? now
            rangeTitle = "\(Self.longDateFormatter.string(from: weekStart)) – \(Self.longDateFormatter.string(from: weekEnd))"
        }

        // 聚合：日模式只统计今天，周模式统计全区间
        let statDayKeys = (mode == .day) ? [todayKey] : dayKeys

        var earnedTotal = 0
        var spentTotal = 0
        var pactCount = 0
        var rejectTotal = 0
        var hasAnyData = false

        for key in statDayKeys {
            let aggregate = index?.byLogicalDay[key] ?? .zero
            earnedTotal += aggregate.earn
            spentTotal += aggregate.spend
            pactCount += aggregate.pactCount
            if aggregate.earn > 0 || aggregate.spend > 0 {
                hasAnyData = true
            }
            // 拒绝次数只在 events.json（LedgerIndex.apply 不维护 rejectCount）
            rejectTotal += (try? env.eventsRepo.count(ofKind: .gateRejected, logicalDay: key)) ?? 0
        }

        // 折线点（净消耗 = 支出 − 收入，正 = 消耗、负 = 盈余）
        let points: [ReviewPoint] = dayKeys.enumerated().map { offset, key in
            let aggregate = index?.byLogicalDay[key] ?? .zero
            return ReviewPoint(
                id: key,
                label: pointLabels[offset],
                minutes: Double(aggregate.net)
            )
        }

        let summary: [StatItem] = [
            StatItem(
                id: "s.earn",
                label: mode == .day ? "今日收入" : "本周收入",
                valueText: "\(earnedTotal) 分",
                iconName: "arrow.down.circle.fill",
                tone: .earn
            ),
            StatItem(
                id: "s.spend",
                label: mode == .day ? "今日支出" : "本周支出",
                valueText: "\(spentTotal) 分",
                iconName: "arrow.up.circle.fill",
                tone: .spend
            ),
            StatItem(
                id: "s.reject",
                label: "成功拒绝",
                valueText: "\(rejectTotal)",
                iconName: "hand.raised.slash.fill",
                tone: .warn
            ),
            StatItem(
                id: "s.net",
                label: "净消耗",
                valueText: "\(spentTotal - earnedTotal) 分",
                iconName: "hourglass",
                tone: .spend
            )
        ]

        data = ReviewViewData(
            mode: mode,
            rangeTitle: rangeTitle,
            points: points,
            summary: readFailed ? [] : summary,
            badges: readFailed ? [] : badges(index: index, rejectTotal: rejectTotal),
            rejectCount: rejectTotal,
            isLoading: false,
            errorText: readFailed
                ? "复盘数据未能读取，可以重试一次。你的账本不受影响。"
                : nil,
            isEmpty: !readFailed && !hasAnyData
        )
    }

    // MARK: 徽章

    /// 由索引数据确定性推导，不引入新的持久化状态。
    /// 拒绝计数上限是 events 环形缓冲（200 条），caption 措辞与之对齐，不夸口。
    private func badges(index: LedgerIndex?, rejectTotal: Int) -> [BadgeItem] {
        let entriesCount = index?.entriesCount ?? 0
        let balance = index?.balance ?? 0
        let activeDays = index?.byLogicalDay.values.filter { $0.earn > 0 || $0.spend > 0 }.count ?? 0

        return [
            BadgeItem(
                id: "b.first",
                title: "第一笔账",
                caption: "记账开始",
                iconName: "chart.bar.fill",
                isEarned: entriesCount >= 1
            ),
            BadgeItem(
                id: "b.reject5",
                title: "拒绝五次",
                caption: "成功拒绝 5 次",
                iconName: "hand.raised.fill",
                isEarned: rejectTotal >= 5
            ),
            BadgeItem(
                id: "b.surplus",
                title: "额度盈余",
                caption: "余额为正",
                iconName: "leaf.fill",
                isEarned: balance > 0
            ),
            BadgeItem(
                id: "b.week",
                title: "坚持一周",
                caption: "累计 7 天有记录",
                iconName: "moon.stars.fill",
                isEarned: activeDays >= 7
            )
        ]
    }

    // MARK: 格式化

    /// 折线 X 轴短标签 "11/22"（固定数字格式，不随用户区域漂移）
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    /// 区间标题 "11 月 22 日"
    private static let longDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日"
        return formatter
    }()

    /// "周一" … "周日"（Calendar.weekday：1=周日 … 7=周六）
    private static func weekdayLabel(_ date: Date, calendar: Calendar) -> String {
        let symbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let weekday = calendar.component(.weekday, from: date)
        guard symbols.indices.contains(weekday - 1) else { return "" }
        return symbols[weekday - 1]
    }
}
