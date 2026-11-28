//
//  ReviewViewData.swift
//  Helpe/Features/Review
//
//  复盘的展示模型（日 / 周切换 + 折线 + 拒绝次数 + 徽章）。
//
//  约定：
//  · 图表点只放**已格式化好的 X 轴标签**（"11/22" / "周一"）与 Double 值，不放 Date。
//    折线用 String 分类轴（Swift Charts 的 `.value(String)`），周视图的缺口不会因为时区/夏令时错位。
//  · 统计卡与徽章都用独立的小 struct，VM 只负责填字。
//  · **不出现应用明文名**（架构 §10.3）：应用别名由 VM 决定，这里只接收最终文本。
//

import Foundation

// MARK: - 分段控件

enum ReviewMode: String, Equatable, CaseIterable {
    case day
    case week

    var title: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .day: return "按日查看"
        case .week: return "按周查看"
        }
    }
}

// MARK: - 折线点

struct ReviewPoint: Identifiable, Equatable {
    let id: String
    /// X 轴标签（"11/22" / "周一"）
    var label: String
    /// 净额度消耗（分钟，正=消耗、负=盈余）
    var minutes: Double

    init(id: String, label: String, minutes: Double) {
        self.id = id
        self.label = label
        self.minutes = minutes
    }
}

// MARK: - 统计卡

struct StatItem: Identifiable, Equatable {
    let id: String
    var label: String
    var valueText: String
    var iconName: String?
    var tone: HelpeTone

    init(id: String, label: String, valueText: String, iconName: String? = nil, tone: HelpeTone = .neutral) {
        self.id = id
        self.label = label
        self.valueText = valueText
        self.iconName = iconName
        self.tone = tone
    }
}

// MARK: - 徽章

struct BadgeItem: Identifiable, Equatable {
    let id: String
    var title: String
    /// 副标题（达成条件或日期），可为空
    var caption: String?
    /// SF Symbol
    var iconName: String
    /// 是否已获得（未获得 = 描边 + 三级文字）
    var isEarned: Bool

    init(id: String, title: String, caption: String? = nil, iconName: String, isEarned: Bool) {
        self.id = id
        self.title = title
        self.caption = caption
        self.iconName = iconName
        self.isEarned = isEarned
    }
}

// MARK: - 屏级数据

struct ReviewViewData: Equatable {

    var mode: ReviewMode
    /// 区间标题，例：「今天」「11 月 18 日 – 11 月 24 日」
    var rangeTitle: String
    /// 折线点（按时间正序；周视图可只有 1–7 个点）
    var points: [ReviewPoint]
    /// 2×2 统计卡（顺序即展示顺序，最多 4 个）
    var summary: [StatItem]
    /// 徽章（横向滚动）
    var badges: [BadgeItem]
    /// 成功拒绝次数（单独字段，便于无障碍播报与后续图表扩展）
    var rejectCount: Int
    /// 加载中
    var isLoading: Bool
    /// 错误提示
    var errorText: String?
    /// 区间内没有任何数据
    var isEmpty: Bool

    init(
        mode: ReviewMode,
        rangeTitle: String,
        points: [ReviewPoint] = [],
        summary: [StatItem] = [],
        badges: [BadgeItem] = [],
        rejectCount: Int = 0,
        isLoading: Bool = false,
        errorText: String? = nil,
        isEmpty: Bool = false
    ) {
        self.mode = mode
        self.rangeTitle = rangeTitle
        self.points = points
        self.summary = summary
        self.badges = badges
        self.rejectCount = rejectCount
        self.isLoading = isLoading
        self.errorText = errorText
        self.isEmpty = isEmpty
    }

    /// 净消耗合计（分钟），用于图表无障碍摘要
    var totalMinutes: Double {
        points.reduce(0) { $0 + $1.minutes }
    }

    /// 图表峰值（分钟）
    var peakMinutes: Double {
        points.map { $0.minutes }.max() ?? 0
    }
}
