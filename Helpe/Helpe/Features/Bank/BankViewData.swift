//
//  BankViewData.swift
//  Helpe/Features/Bank
//
//  额度银行的**展示模型**。设计约束：
//  · 只放「已经格式化好的展示值」，不放 Date、不放 Shared/Domain 枚举 —— ViewModel 负责映射与格式化。
//  · 全部 Equatable，便于 ViewModel 用 `if newValue != oldValue` 做无谓刷新拦截。
//  · **命名说明**：`LedgerRowModel` 这个类型已存在于 `Helpe/UI/Components.swift`（Dashboard 在用，
//    字段是 deltaMinutes/isIncome）。为避免同模块重复声明，这里叫 `LedgerRowViewData`，
//    并由本目录的 `LedgerRowView` 渲染。Dashboard 重接 ViewModel 后，两者应合并为一个（见文档）。
//

import SwiftUI

// MARK: - 语调（展示层专属，不映射领域枚举）

/// 展示语调。**不要**改成 `LedgerReason`：账本模型加字段不应该波及 UI，反之亦然。
/// 这套枚举是「视觉语义」：earn=收入、spend=支出、warn=被裁剪/降级、danger=异常、neutral=无倾向。
enum HelpeTone: Equatable {
    case neutral
    case earn
    case spend
    case warn
    case danger

    var foreground: Color {
        switch self {
        case .neutral: return HelpeColor.accent
        case .earn: return HelpeColor.success
        case .spend: return HelpeColor.danger
        case .warn: return HelpeColor.warning
        case .danger: return HelpeColor.danger
        }
    }

    var background: Color {
        foreground.opacity(0.12)
    }
}

// MARK: - 单条流水

/// 一条流水（已格式化）。
/// - `amountText` 已含正负号（如 `"+8 分"` / `"−15 分"`），View 不再拼接符号。
/// - `amountIsSpend` 只在 `tone == .neutral` 时作为颜色回退；`tone` 优先。
/// - `dayGroupText` 用于分组：**行必须已按时间倒序排好**，同一天的若干行填同一个值（如「今天」），
///   View 在值发生变化时插入一枚分组标题。为 nil 时不显示分组。
struct LedgerRowViewData: Identifiable, Equatable {
    let id: String
    var iconName: String
    var title: String
    var subtitle: String
    var amountText: String
    var amountIsSpend: Bool
    var tone: HelpeTone
    var dayGroupText: String?

    init(
        id: String,
        iconName: String,
        title: String,
        subtitle: String,
        amountText: String,
        amountIsSpend: Bool,
        tone: HelpeTone = .neutral,
        dayGroupText: String? = nil
    ) {
        self.id = id
        self.iconName = iconName
        self.title = title
        self.subtitle = subtitle
        self.amountText = amountText
        self.amountIsSpend = amountIsSpend
        self.tone = tone
        self.dayGroupText = dayGroupText
    }

    var resolvedTone: HelpeTone {
        tone == .neutral ? (amountIsSpend ? .spend : .earn) : tone
    }
}

// MARK: - 屏级数据

/// 额度银行。所有金额/余额都是**已格式化的字符串**（含单位），View 不做数字格式化。
struct BankViewData: Equatable {

    /// 余额大数字（56pt 专用），例：「48」
    var balanceText: String
    /// 余额单位，例：「分钟」
    var balanceUnitText: String
    /// 余额下方一句说明，例：「余额由每一笔收支累计得出」
    var balanceCaption: String
    /// 今日收入，例：「28」
    var todayEarnText: String
    /// 今日支出，例：「15」
    var todaySpendText: String
    /// 流水行（已按时间倒序，含 dayGroupText）
    var rows: [LedgerRowViewData]
    /// 空态：无任何流水
    var isEmpty: Bool
    /// 正在同步（HealthKit 查询中）
    var isLoading: Bool
    /// 错误提示（同步失败、账本校验失败等）；nil = 无错误
    var errorText: String?
    /// 「同步今日活动」是否可用（余额上限已满 / 未授权时由 VM 置 false）
    var canSync: Bool
    /// 最近一次同步时间，例：「21:04 已同步」；nil 不显示
    var updatedAtText: String?

    init(
        balanceText: String,
        balanceUnitText: String = "分钟",
        balanceCaption: String = "余额由每一笔收支累计得出",
        todayEarnText: String,
        todaySpendText: String,
        rows: [LedgerRowViewData] = [],
        isEmpty: Bool = false,
        isLoading: Bool = false,
        errorText: String? = nil,
        canSync: Bool = true,
        updatedAtText: String? = nil
    ) {
        self.balanceText = balanceText
        self.balanceUnitText = balanceUnitText
        self.balanceCaption = balanceCaption
        self.todayEarnText = todayEarnText
        self.todaySpendText = todaySpendText
        self.rows = rows
        self.isEmpty = isEmpty
        self.isLoading = isLoading
        self.errorText = errorText
        self.canSync = canSync
        self.updatedAtText = updatedAtText
    }
}
