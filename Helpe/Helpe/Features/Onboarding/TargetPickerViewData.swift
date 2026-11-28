//
//  TargetPickerViewData.swift
//  Helpe/Features/Onboarding
//
//  屏蔽范围选择的**外壳页**展示模型。
//
//  职责边界（重要，别越界）：
//  真正的应用选择是系统的 `FamilyActivityPicker`——它跑在 Apple 的私有界面里，
//  我们能拿到的只有一枚 `ApplicationToken`，**拿不到应用名、图标、包名**。
//  所以这一屏不做「应用列表」：它只回答三个问题——
//  ① 我选了几个？② 上次什么时候选的？③ 要不要重新选？
//  选完之后的列表本身在系统 UI 里，我们无法也不必复刻。
//
//  隐私约束（架构 §10.3）：本屏**只显示别名首字**（`TargetAppBadge.initial`），
//  不显示应用原名，也不落库原名——库边泄露一次，屏蔽页的隐私设计就白做了。
//  `aliasName` 只用于 VoiceOver 播报，不上屏。
//

import Foundation

// MARK: - 别名徽标

/// 一个已选应用的别名徽标（圆形首字）。
struct TargetAppBadge: Identifiable, Equatable {

    let id: String
    /// 别名首字（1 个字/字母），上屏
    var initial: String
    /// 完整别名，**仅用于 VoiceOver**
    var aliasName: String

    init(id: String, initial: String, aliasName: String) {
        self.id = id
        self.initial = initial
        self.aliasName = aliasName
    }
}

// MARK: - 屏级数据

struct TargetPickerViewData: Equatable {

    var title: String
    var body: String

    /// 「已选 3 个应用」
    var selectionCountText: String
    /// 「上次选择：昨天 21:04」；nil 不显示
    var lastPickedText: String?
    /// 别名徽标（**VM 负责截断到 5 个**，溢出数量放 `overflowText`）
    var badges: [TargetAppBadge]
    /// 「还有 2 个」，nil 表示没有溢出
    var overflowText: String?

    /// 一个都没选
    var isSelectionEmpty: Bool
    var emptyTitle: String
    var emptyMessage: String

    /// 选择按钮文案：「选择应用」/「重新选择」（VM 按 `isSelectionEmpty` 决定）
    var pickButtonTitle: String

    /// 未授权「屏幕使用时间」时无法唤起系统选择器，此时按钮置灰并给出路径
    var requiresScreenTime: Bool
    var screenTimeHint: String?

    var isLoading: Bool
    var errorText: String?

    /// 底部主按钮文案
    var nextTitle: String

    init(
        title: String = "选哪些应用需要先立约",
        body: String = "选好之后，打开它们之前要先立约、先呼吸。其他应用不受影响。",
        selectionCountText: String = "",
        lastPickedText: String? = nil,
        badges: [TargetAppBadge] = [],
        overflowText: String? = nil,
        isSelectionEmpty: Bool = true,
        emptyTitle: String = "还没有选应用",
        emptyMessage: String = "从系统列表里挑几个最容易让你一走神的就是一小时的。",
        pickButtonTitle: String = "选择应用",
        requiresScreenTime: Bool = false,
        screenTimeHint: String? = nil,
        isLoading: Bool = false,
        errorText: String? = nil,
        nextTitle: String = "继续"
    ) {
        self.title = title
        self.body = body
        self.selectionCountText = selectionCountText
        self.lastPickedText = lastPickedText
        self.badges = badges
        self.overflowText = overflowText
        self.isSelectionEmpty = isSelectionEmpty
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.pickButtonTitle = pickButtonTitle
        self.requiresScreenTime = requiresScreenTime
        self.screenTimeHint = screenTimeHint
        self.isLoading = isLoading
        self.errorText = errorText
        self.nextTitle = nextTitle
    }

    /// 底部「继续」是否可用
    var canContinue: Bool {
        !isSelectionEmpty && !requiresScreenTime && !isLoading
    }
}

// MARK: - 预览数据（接线时删除）

extension TargetPickerViewData {

    /// 默认：已选 3 个
    static let preview = TargetPickerViewData(
        selectionCountText: "已选 3 个应用",
        lastPickedText: "上次选择：昨天 21:04",
        badges: [
            TargetAppBadge(id: "app.1", initial: "朋", aliasName: "朋友动态"),
            TargetAppBadge(id: "app.2", initial: "消", aliasName: "消息"),
            TargetAppBadge(id: "app.3", initial: "视", aliasName: "视频")
        ],
        isSelectionEmpty: false,
        pickButtonTitle: "重新选择"
    )

    /// 空态：还没选过
    static let previewEmpty = TargetPickerViewData()

    /// 未授权屏幕使用时间：按钮置灰 + warning 提示
    static let previewNeedsAuth = TargetPickerViewData(
        isSelectionEmpty: true,
        requiresScreenTime: true,
        screenTimeHint: "选择应用需要「屏幕使用时间」权限。先去授权，回来后就能选。"
    )

    /// 溢出：8 个里只展示 5 个 + 「还有 3 个」
    static let previewOverflow = TargetPickerViewData(
        selectionCountText: "已选 8 个应用",
        lastPickedText: "上次选择：11 月 24 日 21:04",
        badges: [
            TargetAppBadge(id: "app.1", initial: "朋", aliasName: "朋友动态"),
            TargetAppBadge(id: "app.2", initial: "消", aliasName: "消息"),
            TargetAppBadge(id: "app.3", initial: "视", aliasName: "视频"),
            TargetAppBadge(id: "app.4", initial: "逛", aliasName: "购物"),
            TargetAppBadge(id: "app.5", initial: "论", aliasName: "论坛")
        ],
        overflowText: "还有 3 个",
        isSelectionEmpty: false,
        pickButtonTitle: "重新选择"
    )

    static let previewError: TargetPickerViewData = {
        var data = TargetPickerViewData.preview
        data.errorText = "读不到上次的选择，可能权限被撤销了。可以重新选一次。"
        return data
    }()
}
