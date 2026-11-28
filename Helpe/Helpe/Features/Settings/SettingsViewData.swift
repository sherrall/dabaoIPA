//
//  SettingsViewData.swift
//  Helpe/Features/Settings
//
//  设置的展示模型。设计约束（文档 §5.8）：
//  · 分组卡片 radius lg，行高 56，组间 24；破坏性项**只用 danger 文字、不加底色**。
//  · View 不认识任何领域枚举：中断强度、兑换规则、开关状态全部由 VM 变成字符串 / Bool 再进来。
//  · **不出现应用明文名**（架构 §10.3）：目标应用只在子页里以用户别名出现，本屏只显示数量。
//  · 全部 Equatable，便于 VM 用 `if newValue != oldValue` 拦截无谓刷新。
//
//  为什么行是一个「通用行模型」而不是每种行一个 struct：
//  设置页有 5 组 18 行，若逐类建模会得到 18 个类型 + 18 个 View 分支，改动成本高到没人愿意加一项设置。
//  这里用「样式枚举 + 可选字段」换取新增一项设置 = 加一条数据（VM 侧），而不是加一个类型。
//
//  为什么行里**没有图标字段**：文档 §5.8 的线框是纯文字行（标题 + 值）。
//  设置页是全 App 信息密度最高的一屏，18 行各配一个图标只会制造噪音；
//  且「设计上好看但没人读的字段」是负债（架构 §7 约束 4 的同一条理由），所以宁可不放。
//
//  唯一真正有语义的开关：`showPurposeOnShield`（「屏蔽页显示我的目的」，**默认开**）。
//  默认开是因为「看见自己写下的目的」正是这道门的作用所在；关掉它的用户是在为隐私让路，
//  属于少数派显式选择，因此不提供「默认关」的兜底路径。
//

import SwiftUI

// MARK: - 行的样式

/// 行样式决定交互控件，不决定内容。
enum SettingsRowStyle: Equatable {
    /// 值 + chevron，点进入子页（例：每日基础额度 ›）
    case navigation
    /// 开关（例：屏蔽页显示我的目的）
    case toggle
    /// 纯动作，无 chevron 无值（例：导出备份）
    case action
    /// 破坏性动作：danger 文字、无底色，点后必须二次确认（例：抹除全部数据）
    case destructive
}

// MARK: - 单行

/// 一行设置（已格式化）。
/// - `valueText` 只给右侧值（"30 分钟" / "3 个"），View 不拼接、不格式化。
/// - `subtitle` 是行内第二行小字（说明性），默认 nil。
/// - `isOn` 只对 `.toggle` 生效；其余样式忽略。
/// - `confirmationText` 只对 `.destructive` 生效，作为二次确认框的说明正文。
struct SettingsRowViewData: Identifiable, Equatable {

    let id: String
    var title: String
    var subtitle: String?
    var valueText: String?
    var style: SettingsRowStyle
    var isOn: Bool
    var isEnabled: Bool
    var confirmationText: String?

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        valueText: String? = nil,
        style: SettingsRowStyle = .navigation,
        isOn: Bool = false,
        isEnabled: Bool = true,
        confirmationText: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.valueText = valueText
        self.style = style
        self.isOn = isOn
        self.isEnabled = isEnabled
        self.confirmationText = confirmationText
    }

    var isDestructive: Bool { style == .destructive }

    /// chevron 只属于「还能往里走」的行。
    /// `.action` / `.destructive` 执行完留在原地，画箭头会误导用户以为有下一屏。
    var showsChevron: Bool { style == .navigation }

    /// VoiceOver 读一整行：标题 + 值
    var accessibilityLabel: String {
        if let valueText = valueText, !valueText.isEmpty {
            return "\(title)，\(valueText)"
        }
        return title
    }
}

// MARK: - 分组

/// 一组设置 = 一张卡片 + 一句可选脚注。
struct SettingsGroupViewData: Identifiable, Equatable {

    let id: String
    var title: String
    /// 组下方 caption 说明（如心跳窗的耗电代价）
    var footerText: String?
    var rows: [SettingsRowViewData]

    init(id: String, title: String, footerText: String? = nil, rows: [SettingsRowViewData] = []) {
        self.id = id
        self.title = title
        self.footerText = footerText
        self.rows = rows
    }
}

// MARK: - 行 id 常量

/// 行 id。**View 不直接读这些常量做分支判断**（那会把业务知识搬进视图），
/// 它们的作用是让 VM 与 View 在「回传哪个 id」上有唯一说法，避免手写字面量拼错。
enum SettingsRowID {
    static let manageApps = "apps.manage"
    static let aliases = "apps.aliases"

    static let baseDailyMinutes = "earn.baseDaily"
    static let ruleStep = "earn.rule.step"
    static let ruleExercise = "earn.rule.exercise"
    static let ruleMindful = "earn.rule.mindful"
    static let ruleStudy = "earn.rule.study"
    static let carryOverCap = "earn.carryOver"

    static let gateStrength = "exp.gateStrength"
    static let heartbeat = "exp.heartbeat"
    static let healthSync = "exp.healthSync"

    static let showPurposeOnShield = "privacy.showPurposeOnShield"
    static let privacyNote = "privacy.note"

    static let exportBackup = "data.export"
    static let importBackup = "data.import"
    static let eraseAll = "data.eraseAll"
}

// MARK: - 屏级数据

struct SettingsViewData: Equatable {

    var groups: [SettingsGroupViewData]
    /// 读取中（首次进入 / 导入备份后重载）
    var isLoading: Bool
    /// 读取失败提示（settings.json 损坏时会走默认值 + 这条提示）；nil = 正常
    var errorText: String?
    /// 没有任何可显示的分组（防御态，理论上不该发生）
    var isEmpty: Bool
    /// 版本号，例：「Helpe 0.1.0 (1)」
    var appVersionText: String
    /// 底部说明，例：「所有数据只保存在这台设备上」
    var footnote: String

    init(
        groups: [SettingsGroupViewData] = [],
        isLoading: Bool = false,
        errorText: String? = nil,
        isEmpty: Bool = false,
        appVersionText: String = "",
        footnote: String = "所有数据只保存在这台设备上，不上传服务器。"
    ) {
        self.groups = groups
        self.isLoading = isLoading
        self.errorText = errorText
        self.isEmpty = isEmpty
        self.appVersionText = appVersionText
        self.footnote = footnote
    }

    /// 「屏蔽页显示我的目的」当前值。
    /// **唯一事实来源是行内 `isOn`**——不要在 ViewData 里另存一份 Bool，否则开关与行显示会漂移。
    /// 找不到该行时返回 true：默认开是本产品的既定默认值，缺失应视为开，而不是静默关掉。
    var showPurposeOnShield: Bool {
        for group in groups {
            if let row = group.rows.first(where: { $0.id == SettingsRowID.showPurposeOnShield }) {
                return row.isOn
            }
        }
        return true
    }

    /// 抹除数据的二次确认正文（从行里取，取不到用固定兜底）
    var eraseConfirmationText: String {
        for group in groups {
            if let row = group.rows.first(where: { $0.id == SettingsRowID.eraseAll }),
               let text = row.confirmationText {
                return text
            }
        }
        return "账本、立约记录与设置都会被清除，且无法恢复。"
    }

    /// 所有行（供 VM 侧自检「id 是否重复」）
    var allRows: [SettingsRowViewData] {
        groups.flatMap { $0.rows }
    }
}

// MARK: - 预览数据（接线时删除）

extension SettingsViewData {

    static let preview = SettingsViewData(
        groups: [
            SettingsGroupViewData(
                id: "apps",
                title: "目标应用",
                rows: [
                    SettingsRowViewData(
                        id: SettingsRowID.manageApps,
                        title: "管理的应用",
                        valueText: "3 个"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.aliases,
                        title: "应用别名",
                        subtitle: "只在这台设备上使用，不同步"
                    )
                ]
            ),
            SettingsGroupViewData(
                id: "earn",
                title: "赚取规则",
                footerText: "兑换按当天累计计算，跨天不累计。",
                rows: [
                    SettingsRowViewData(
                        id: SettingsRowID.baseDailyMinutes,
                        title: "每日基础额度",
                        valueText: "30 分钟"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.ruleStep,
                        title: "步数兑换",
                        valueText: "1000 步 / 分钟"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.ruleExercise,
                        title: "运动兑换",
                        valueText: "1 分钟 = 0.5 分钟"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.ruleMindful,
                        title: "正念兑换",
                        valueText: "1 分钟 = 1 分钟"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.ruleStudy,
                        title: "学习奖励",
                        valueText: "一次 = 5 分钟"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.carryOverCap,
                        title: "结转上限",
                        valueText: "120 分钟"
                    )
                ]
            ),
            SettingsGroupViewData(
                id: "experience",
                title: "体验",
                footerText: "定时检查能让屏蔽更准，但会增加耗电。",
                rows: [
                    SettingsRowViewData(
                        id: SettingsRowID.gateStrength,
                        title: "中断强度",
                        valueText: "标准（呼吸 + 提问）"
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.heartbeat,
                        title: "立约期间定时检查",
                        subtitle: "每 15 分钟确认一次屏蔽仍然生效",
                        style: .toggle,
                        isOn: true
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.healthSync,
                        title: "用健康数据赚额度",
                        subtitle: "步数、运动与正念来自「健康」",
                        style: .toggle,
                        isOn: true
                    )
                ]
            ),
            SettingsGroupViewData(
                id: "privacy",
                title: "隐私",
                footerText: "关闭后，屏蔽页只说明拦截原因，不显示你写下的目的。",
                rows: [
                    SettingsRowViewData(
                        id: SettingsRowID.showPurposeOnShield,
                        title: "屏蔽页显示我的目的",
                        subtitle: "默认开启：让你看见自己为什么来这里",
                        style: .toggle,
                        isOn: true
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.privacyNote,
                        title: "隐私说明"
                    )
                ]
            ),
            SettingsGroupViewData(
                id: "data",
                title: "数据",
                rows: [
                    SettingsRowViewData(
                        id: SettingsRowID.exportBackup,
                        title: "导出备份",
                        style: .action
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.importBackup,
                        title: "导入备份",
                        style: .action
                    ),
                    SettingsRowViewData(
                        id: SettingsRowID.eraseAll,
                        title: "抹除全部数据",
                        style: .destructive,
                        confirmationText: "账本、立约记录与设置都会被清除，且无法恢复。健康数据不受影响。"
                    )
                ]
            )
        ],
        appVersionText: "Helpe 0.1.0 (1)"
    )

    /// 错误态：设置读取失败（已回落到默认值）
    static let previewError: SettingsViewData = {
        var data = SettingsViewData.preview
        data.errorText = "设置文件无法解析，已使用默认值。你的账本不受影响。"
        return data
    }()

    /// 加载态
    static let previewLoading: SettingsViewData = {
        var data = SettingsViewData.preview
        data.isLoading = true
        return data
    }()

    /// 空态（防御）
    static let previewEmpty = SettingsViewData(
        groups: [],
        isEmpty: true,
        appVersionText: "Helpe 0.1.0 (1)"
    )
}
