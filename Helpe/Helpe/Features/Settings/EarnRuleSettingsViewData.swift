//
//  EarnRuleSettingsViewData.swift
//  Helpe/Features/Settings
//
//  兑换规则的展示模型（四类赚法：步数 / 运动 / 正念 / 学习）。
//
//  ## 为什么每条规则有两个数字，而不是一个「倍率」
//
//  四个来源的 `rate` 语义**根本不同**（`EarnRule` 的注释里就写了）：
//  · 步数   ：分钟 / 步      —— 1000 步 = 1 分钟
//  · 运动   ：分钟 / 原始分钟 —— 2 分钟运动 = 1 分钟额度
//  · 正念   ：分钟 / 原始分钟 —— 1 分钟 = 1 分钟
//  · 学习   ：分钟 / **一次会话** —— 完成一次计时 = 5 分钟
//  用「一个倍率」表达这四件事，用户永远不知道自己按了 + 之后变成什么。
//  所以这里拆成两句人话：`rateText`（「每 1000 步 = 1 分钟」）+ `capText`（「每天最多 20 分钟」）。
//
//  ## 为什么用 Stepper 不用 Slider
//
//  Slider 拖不准（手指 1pt ≈ 数值 1/8），**VoiceOver 下几乎不可用**（可调但只能按步进键），
//  而且拖动过程会持续触发写入。Stepper 是原生「可调整」控件：一次一下、有确定值、AX 下能按。
//
//  `onAdjustRate/onAdjustCap` 传的是 **delta = ±1（一档）**，
//  「一档等于多少」由 VM 决定（步数一档 200 步、运动一档 0.1 分钟、正念/学习一档 1 分钟）——
//  View 不该知道这些单位换算。
//
//  ## Stepper 到边界时箭头不会置灰，怎么办
//
//  `UIStepper` 不开放「只禁一侧」，所以边界处的加号/减号仍然是可点的，点了没反应，看起来像坏了。
//  解法不是自绘控件（会丢掉原生「可调整」无障碍能力），而是**给这个「没反应」一个解释**：
//  `rateHintText` / `capHintText` 在数值后面跟一句极轻的 caption（「已达最高」/「已到最低」）。
//  文案由 VM 给——**只有 VM 知道边界在哪**（上下限来自设置策略，不是 UI 常量）。
//

import Foundation

// MARK: - 单条规则

struct EarnRuleRowViewData: Identifiable, Equatable {

    let id: String
    var title: String
    var iconName: String
    var isEnabled: Bool

    /// 「兑换比例」这一行的标题（学习类可改成「每完成一次」）
    var rateTitle: String
    /// 「每 1000 步 = 1 分钟」——**整句由 VM 拼**，View 不做单位运算
    var rateText: String
    /// 比例已到边界时的一句极轻提示（「已到最低」），nil = 正常可用
    var rateHintText: String?

    /// 「每日上限」
    var capTitle: String
    /// 「20 分钟」
    var capText: String
    /// 上限已到边界时的提示（「已达最高」），nil = 正常可用
    var capHintText: String?

    /// 「今日 12 / 20 分钟」
    var todayText: String
    /// 已封顶：今日文案改用 `textTertiary`，**不用警告色**（赚满了是好事，不是异常）
    var isCapReached: Bool

    init(
        id: String,
        title: String,
        iconName: String,
        isEnabled: Bool = true,
        rateTitle: String = "兑换比例",
        rateText: String,
        rateHintText: String? = nil,
        capTitle: String = "每日上限",
        capText: String,
        capHintText: String? = nil,
        todayText: String,
        isCapReached: Bool = false
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.isEnabled = isEnabled
        self.rateTitle = rateTitle
        self.rateText = rateText
        self.rateHintText = rateHintText
        self.capTitle = capTitle
        self.capText = capText
        self.capHintText = capHintText
        self.todayText = todayText
        self.isCapReached = isCapReached
    }

    var accessibilityLabel: String {
        "\(title)，\(rateText)，\(todayText)"
    }
}

// MARK: - 屏级数据

struct EarnRuleSettingsViewData: Equatable {

    var title: String
    var body: String
    var rows: [EarnRuleRowViewData]

    /// 顶部汇总，例：「今天已赚 28 分钟额度」
    var todaySummaryText: String

    var isEmpty: Bool
    var isLoading: Bool
    var errorText: String?
    var footerNote: String

    init(
        title: String = "兑换规则",
        body: String = "每种赚法各自换算、各自封顶。改完当天就生效。",
        rows: [EarnRuleRowViewData] = [],
        todaySummaryText: String = "",
        isEmpty: Bool = false,
        isLoading: Bool = false,
        errorText: String? = nil,
        footerNote: String = "按当天累计计算，跨天不累计。四种上限互相独立，不共享。"
    ) {
        self.title = title
        self.body = body
        self.rows = rows
        self.todaySummaryText = todaySummaryText
        self.isEmpty = isEmpty
        self.isLoading = isLoading
        self.errorText = errorText
        self.footerNote = footerNote
    }
}

// MARK: - 预览数据（接线时删除）

extension EarnRuleSettingsViewData {

    static let preview = EarnRuleSettingsViewData(
        rows: [
            EarnRuleRowViewData(
                id: "rule.step",
                title: "步数",
                iconName: "figure.walk",
                rateText: "每 1000 步 = 1 分钟",
                capText: "20 分钟",
                todayText: "今日 12 / 20 分钟"
            ),
            EarnRuleRowViewData(
                id: "rule.exercise",
                title: "运动",
                iconName: "figure.run",
                rateText: "每 2 分钟运动 = 1 分钟",
                capText: "20 分钟",
                capHintText: "已达最高",
                todayText: "今日 20 / 20 分钟",
                isCapReached: true
            ),
            EarnRuleRowViewData(
                id: "rule.mindful",
                title: "正念",
                iconName: "circle.dashed",
                rateText: "每 1 分钟 = 1 分钟",
                capText: "10 分钟",
                todayText: "今日 0 / 10 分钟"
            ),
            EarnRuleRowViewData(
                id: "rule.study",
                title: "学习",
                iconName: "book",
                isEnabled: false,
                rateTitle: "每完成一次",
                rateText: "完成一次计时 = 5 分钟",
                capText: "15 分钟",
                todayText: "已关闭",
                isCapReached: true
            )
        ],
        todaySummaryText: "今天已赚 32 分钟额度"
    )

    static let previewEmpty = EarnRuleSettingsViewData(
        todaySummaryText: "今天还没有任何兑换记录",
        isEmpty: true
    )

    static let previewError: EarnRuleSettingsViewData = {
        var data = EarnRuleSettingsViewData.preview
        data.errorText = "规则没能读取，已使用默认值。改过之后再试试保存。"
        return data
    }()
}
