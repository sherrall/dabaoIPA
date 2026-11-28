//
//  AuthorizationStepViewData.swift
//  Helpe/Features/Onboarding
//
//  授权页（F1 关键路径）的展示模型。
//
//  ## 这一屏的权重是不对称的，数据结构必须体现出来
//
//  | 权限              | 地位 | 拒绝的后果                     | 视觉待遇 |
//  |-------------------|------|--------------------------------|----------|
//  | 屏幕使用时间      | 必需 | **F5 屏蔽能力直接失效**        | 独占一张卡 + 常驻解释 + 拒绝时 critical banner + 去系统设置 |
//  | 健康数据          | 可选 | 少步数/运动/正念三种赚法       | 与通知同卡、行内一句 caption、**无 banner、无警告色** |
//  | 通知              | 可选 | 不会提醒你，其余照常           | 同上，更轻：连 caption 都不展开 |
//
//  所以 `requiredRows` 与 `optionalRows` 是**两个字段**而不是一个带 `isRequired` 的数组：
//  只要它们还能被放在同一个数组里，就一定有人写出 `rows.append(...)` 然后把必需项渲染成一条普通行。
//  **字段分开 = 想犯错得先改类型。**
//
//  ## 拒绝必须可解释、可补救
//
//  屏幕使用时间一旦被拒绝，产品核心能力归零（架构 §5.4 / F5）。这一屏是她最后一次愿意读解释的地方，
//  所以拒绝态**不弹 Alert**（Alert 会打断、且无法给路径），改用行下方展开的 `SeverityBanner(.critical)`
//  + 明确的「去系统设置」按钮。文案由 VM 提供（`deniedNoteText`），必须包含「怎么改回来」。
//

import Foundation

// MARK: - 授权状态（展示枚举，不用 FamilyControls / HealthKit 的类型）

enum AuthorizationDisplayState: String, Equatable {
    /// 还没问过用户
    case notRequested
    /// 已授权
    case granted
    /// 用户拒绝过
    case denied

    var isGranted: Bool { self == .granted }
    var isDenied: Bool { self == .denied }
}

// MARK: - 行 id

enum AuthorizationRowID {
    static let screenTime = "auth.screenTime"
    static let health = "auth.health"
    static let notifications = "auth.notifications"
}

// MARK: - 单行

/// 一条授权项（已格式化）。
/// - `statusText` 由 VM 填：必需项「去授权」、可选项「稍后」——
///   **推动力不同，所以文案不同，View 不负责生成这句话**。
/// - `reason` 是常驻的行内说明（「只有它能替你关上那几个 App」），不是错误信息。
/// - `deniedNote` 只给可选项用：被拒时的一句话替代（「少一种赚法，其他照常」）。
struct AuthorizationRowViewData: Identifiable, Equatable {

    let id: String
    var title: String
    var reason: String
    var iconName: String
    var state: AuthorizationDisplayState
    var statusText: String
    var isRequired: Bool
    var isBusy: Bool
    var deniedNote: String?

    init(
        id: String,
        title: String,
        reason: String,
        iconName: String,
        state: AuthorizationDisplayState,
        statusText: String,
        isRequired: Bool,
        isBusy: Bool = false,
        deniedNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.reason = reason
        self.iconName = iconName
        self.state = state
        self.statusText = statusText
        self.isRequired = isRequired
        self.isBusy = isBusy
        self.deniedNote = deniedNote
    }

    /// 已授权或正在请求中时不再响应点击
    var isTappable: Bool {
        !isBusy && !state.isGranted
    }

    var accessibilityLabel: String {
        "\(title)，\(statusText)"
    }
}

// MARK: - 底部主按钮的强调级别

/// 必需项被拒时，主按钮**降级成次级样式**：主路径被堵住了，就不该装作没事发生。
enum AuthorizationPrimaryStyle: Equatable {
    /// 正常：accent 填充
    case prominent
    /// 必需项被拒：描边次级样式（「仍然继续，只用记账」）
    case quiet
}

// MARK: - 屏级数据

struct AuthorizationStepViewData: Equatable {

    // 标题区
    var title: String
    var body: String

    // 必需项（当前只有屏幕使用时间，用数组留扩展余地）
    var requiredGroupTitle: String
    var requiredRows: [AuthorizationRowViewData]
    /// 常驻解释：「不用这个权限，Helpe 只是一个记账本」+ 我们到底能看到什么
    var requiredNoteText: String
    /// 必需项被拒时的 banner 标题
    var deniedTitle: String
    /// 必需项被拒时的 banner 正文（含补救路径）；nil = 没被拒，不展开
    var deniedNoteText: String?

    // 可选项
    var optionalGroupTitle: String
    var optionalRows: [AuthorizationRowViewData]
    /// 可选项的统一脚注（「关掉它们，记账、立约、拦截照常。」）
    var optionalNoteText: String

    // 底部
    var primaryTitle: String
    var primaryStyle: AuthorizationPrimaryStyle
    var canContinue: Bool

    // 状态
    var isLoading: Bool
    var errorText: String?

    init(
        title: String,
        body: String,
        requiredGroupTitle: String = "必需 · 没有它 Helpe 拦不住任何东西",
        requiredRows: [AuthorizationRowViewData] = [],
        requiredNoteText: String,
        deniedTitle: String = "这一项被拒绝了",
        deniedNoteText: String? = nil,
        optionalGroupTitle: String = "可选 · 少一种也能用",
        optionalRows: [AuthorizationRowViewData] = [],
        optionalNoteText: String = "关掉它们，记账、立约、拦截都照常，只是少一种赚额度或提醒的方式。",
        primaryTitle: String = "继续",
        primaryStyle: AuthorizationPrimaryStyle = .prominent,
        canContinue: Bool = true,
        isLoading: Bool = false,
        errorText: String? = nil
    ) {
        self.title = title
        self.body = body
        self.requiredGroupTitle = requiredGroupTitle
        self.requiredRows = requiredRows
        self.requiredNoteText = requiredNoteText
        self.deniedTitle = deniedTitle
        self.deniedNoteText = deniedNoteText
        self.optionalGroupTitle = optionalGroupTitle
        self.optionalRows = optionalRows
        self.optionalNoteText = optionalNoteText
        self.primaryTitle = primaryTitle
        self.primaryStyle = primaryStyle
        self.canContinue = canContinue
        self.isLoading = isLoading
        self.errorText = errorText
    }

    /// 必需项是否全部已授权（供 VM 拼主按钮文案前判断）
    var hasBlockingDenial: Bool {
        requiredRows.contains { $0.state.isDenied }
    }

    var allRows: [AuthorizationRowViewData] {
        requiredRows + optionalRows
    }
}

// MARK: - 预览数据（接线时删除）

extension AuthorizationStepViewData {

    /// 默认：什么都没问过
    static let preview = AuthorizationStepViewData(
        title: "先决定 Helpe 能看到什么",
        body: "Helpe 只读两类数据：你选了哪几个应用、你今天走了多少步。不读内容、不上传。",
        requiredRows: [
            AuthorizationRowViewData(
                id: AuthorizationRowID.screenTime,
                title: "屏幕使用时间",
                reason: "只有它能替你关上那几个应用",
                iconName: "hourglass",
                state: .notRequested,
                statusText: "去授权",
                isRequired: true
            )
        ],
        requiredNoteText: "不用这个权限，Helpe 只是一个记账本——能记，但拦不住。我们看不到你打开了什么，只能看到「约定的那几个应用」是否在打开。",
        optionalRows: [
            AuthorizationRowViewData(
                id: AuthorizationRowID.health,
                title: "健康数据",
                reason: "步数、运动与正念用来换额度",
                iconName: "heart.text.square",
                state: .notRequested,
                statusText: "稍后",
                isRequired: false
            ),
            AuthorizationRowViewData(
                id: AuthorizationRowID.notifications,
                title: "通知",
                reason: "约定快到期时提醒你一句",
                iconName: "bell",
                state: .notRequested,
                statusText: "稍后",
                isRequired: false
            )
        ]
    )

    /// 必需项被拒：主按钮降级、banner 展开
    static let previewDenied: AuthorizationStepViewData = {
        var data = AuthorizationStepViewData.preview
        data.requiredRows = [
            AuthorizationRowViewData(
                id: AuthorizationRowID.screenTime,
                title: "屏幕使用时间",
                reason: "只有它能替你关上那几个应用",
                iconName: "hourglass",
                state: .denied,
                statusText: "已拒绝",
                isRequired: true
            )
        ]
        data.deniedNoteText = "没有这个权限，立约之后 Helpe 拦不住任何应用。可以在「设置 › 屏幕使用时间 › Helpe」里重新打开，再回到这里。"
        data.primaryTitle = "仍然继续，只用记账"
        data.primaryStyle = .quiet
        return data
    }()

    /// 全部已授权：最安静的完成态
    static let previewGranted: AuthorizationStepViewData = {
        var data = AuthorizationStepViewData.preview
        data.requiredRows = [
            AuthorizationRowViewData(
                id: AuthorizationRowID.screenTime,
                title: "屏幕使用时间",
                reason: "只有它能替你关上那几个应用",
                iconName: "hourglass",
                state: .granted,
                statusText: "已授权",
                isRequired: true
            )
        ]
        data.optionalRows = [
            AuthorizationRowViewData(
                id: AuthorizationRowID.health,
                title: "健康数据",
                reason: "步数、运动与正念用来换额度",
                iconName: "heart.text.square",
                state: .granted,
                statusText: "已授权",
                isRequired: false
            ),
            AuthorizationRowViewData(
                id: AuthorizationRowID.notifications,
                title: "通知",
                reason: "约定快到期时提醒你一句",
                iconName: "bell",
                state: .denied,
                statusText: "未开启",
                isRequired: false,
                deniedNote: "不会提醒你，其他功能照常。"
            )
        ]
        data.primaryTitle = "继续"
        return data
    }()

    /// 请求失败（例如 FamilyControls 授权弹窗被系统中断）
    static let previewError: AuthorizationStepViewData = {
        var data = AuthorizationStepViewData.preview
        data.errorText = "授权没有完成。可以再试一次，或先去系统设置里确认。"
        return data
    }()
}
