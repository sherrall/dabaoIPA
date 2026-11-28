//
//  PactWizardViewData.swift
//  Helpe/Features/Pact
//
//  立约向导的展示模型。三步：① 目的 ② 时长 ③ 确认。
//
//  职责边界：
//  · 三步「当前在第几步」是**纯展示状态**，放在 View 的 @State（不占 ViewData）。
//  · 用户填了什么、能不能开始、余额够不够，全部由 ViewModel 通过 ViewData 下发。
//  · 所有文案/数值都已格式化（balanceText 是 "33" 而不是 Int + 单位拼接）。
//

import Foundation

struct PactWizardViewData: Equatable {

    // ── 第 1 步：目的 ────────────────────────────────────────
    /// 当前输入内容（VM 持有）
    var purposeText: String
    /// 占位提示
    var purposePlaceholder: String
    /// 常用目的快捷选项（点了直接填入）
    var purposeSuggestions: [String]
    /// 字数上限（与库/UI 的 60 字对齐）
    var purposeLimit: Int

    // ── 第 2 步：时长 ────────────────────────────────────────
    /// 余额数字，例：「33」
    var balanceText: String
    /// 余额单位，例：「分钟」
    var balanceUnitText: String
    /// 可选时长（分钟），例：[5, 10, 15, 20, 30, 45, 60]
    var minuteOptions: [Int]
    /// 当前选中（可能不在分钟表里，表示用户自定义）
    var selectedMinutes: Int
    /// 是否允许自定义时长（架构 §10.2 第 3 条未拍板，先由 VM 控制开/关）
    var allowsCustomMinutes: Bool
    /// 是否显示「系统最短校验粒度 15 分钟」提示（≤14 分钟时必须为 true）
    var showsGranularityNotice: Bool
    /// 提示正文（VM 可随精度降级换文案）
    var granularityNoticeText: String

    // ── 第 3 步：确认 ────────────────────────────────────────
    /// 余额是否足够、目的是否合法等最终校验结果
    var canStart: Bool
    /// 不足时的说明，例：「还差 2 分钟，去同步今天的步数」；nil = 无问题
    var insufficientHint: String?
    /// 扣款摘要，例：「将从余额扣除 15 分钟，剩余 18 分钟」
    var deductSummaryText: String
    /// 本条约定会屏蔽的范围，例：「3 个应用」
    var targetScopeText: String

    init(
        purposeText: String,
        purposePlaceholder: String = "例如：看朋友动态",
        purposeSuggestions: [String] = ["看朋友动态", "回消息", "查资料", "看视频", "买东西", "其他"],
        purposeLimit: Int = 60,
        balanceText: String,
        balanceUnitText: String = "分钟",
        minuteOptions: [Int] = [5, 10, 15, 20, 30, 45, 60],
        selectedMinutes: Int = 15,
        allowsCustomMinutes: Bool = true,
        showsGranularityNotice: Bool = false,
        granularityNoticeText: String = "系统最短校验粒度是 15 分钟：Helpe 会在前台精确结束；若 App 被关闭，最迟 15 分钟内完成回收。",
        canStart: Bool = true,
        insufficientHint: String? = nil,
        deductSummaryText: String = "",
        targetScopeText: String = ""
    ) {
        self.purposeText = purposeText
        self.purposePlaceholder = purposePlaceholder
        self.purposeSuggestions = purposeSuggestions
        self.purposeLimit = purposeLimit
        self.balanceText = balanceText
        self.balanceUnitText = balanceUnitText
        self.minuteOptions = minuteOptions
        self.selectedMinutes = selectedMinutes
        self.allowsCustomMinutes = allowsCustomMinutes
        self.showsGranularityNotice = showsGranularityNotice
        self.granularityNoticeText = granularityNoticeText
        self.canStart = canStart
        self.insufficientHint = insufficientHint
        self.deductSummaryText = deductSummaryText
        self.targetScopeText = targetScopeText
    }

    /// 目的是否已填（第 1 步的「下一步」门槛，纯展示判定）
    var hasPurpose: Bool {
        !purposeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 当前时长是否在预设分钟表内
    var isCustomMinutesSelected: Bool {
        !minuteOptions.contains(selectedMinutes)
    }
}
