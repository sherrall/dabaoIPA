//
//  AliasSettingsViewData.swift
//  Helpe/Features/Settings
//
//  应用别名管理的展示模型。
//
//  ## 为什么这一屏不是「可选项」
//
//  `FamilyActivityPicker` 只返回 `ApplicationToken`——**Apple 不给我们应用名、图标、包名**。
//  所以「哪个应用」在库里永远是 `Token`，而复盘（F6）要说人话：「本周在小红书上用了 42 分钟」。
//  没有别名，复盘只能说「应用 3 用了 42 分钟」，那份复盘没人看得懂，也就没人会看第二遍。
//  别名是「Token → 人话」的唯一桥梁，它属于 F6 的前置条件，不是锦上添花。
//
//  ## 两种必须处理的异常态
//
//  1. `isExpired`：用户把某个应用从屏蔽范围里删了，但别名还留着。
//     → 标灰、说明「已不在你的选择里」、给一个清理入口。**不要静默删掉**：
//       用户可能只是临时移出，下周又加回来，别名还在才是对的。
//  2. `isUnknown`：`Token` 无法对应到任何应用（选择器返回的 token 在重装/系统更新后失效）。
//     → 显示「未知应用」，**不要显示空白**。空白行会让用户以为 App 坏了。
//

import Foundation

// MARK: - 单行

/// 一行别名。
/// - `monogram` 是左侧 40pt 圆里的那个字，由 VM 算好（取别名首字；未命名时取占位序号的数字）。
/// - `currentAlias` 为空串表示未命名——**空串不等于 nil**：它就是要被输入框的占位文字填满的那个状态。
/// - `usageText` 是复盘里那句话的来源（「本周 42 分钟」）；nil 表示还没有数据，不显示。
struct AliasRowViewData: Identifiable, Equatable {

    let id: String
    var monogram: String
    var currentAlias: String
    var placeholder: String
    var usageText: String?
    var isExpired: Bool
    var expiredNote: String?
    var isUnknown: Bool

    init(
        id: String,
        monogram: String,
        currentAlias: String = "",
        placeholder: String,
        usageText: String? = nil,
        isExpired: Bool = false,
        expiredNote: String? = nil,
        isUnknown: Bool = false
    ) {
        self.id = id
        self.monogram = monogram
        self.currentAlias = currentAlias
        self.placeholder = placeholder
        self.usageText = usageText
        self.isExpired = isExpired
        self.expiredNote = expiredNote
        self.isUnknown = isUnknown
    }

    /// 已命名（有内容）——决定要不要显示「重置」
    var isNamed: Bool {
        !currentAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 这一行还能不能改名字。异常态（失效 / 已移出）只允许清理，不允许改名：
    /// 给一个对应不上任何应用的名字，只会让下一次复盘更难读。
    var isEditable: Bool {
        !isUnknown && !isExpired
    }

    /// 右侧动作的文案：「重置」还是「清理」
    var actionTitle: String {
        isEditable ? "重置" : "清理"
    }

    var accessibilityLabel: String {
        let name = isNamed ? currentAlias : placeholder
        if let usageText = usageText {
            return "\(name)，\(usageText)"
        }
        return name
    }
}

// MARK: - 屏级数据

struct AliasSettingsViewData: Equatable {

    var title: String
    var body: String
    var rows: [AliasRowViewData]
    /// `isUnknown` 行显示的名字
    var unknownTitle: String

    var isEmpty: Bool
    var emptyTitle: String
    var emptyMessage: String

    var isLoading: Bool
    var errorText: String?
    var footerNote: String

    /// 「重新选择应用」入口（有失效行时才有意义）
    var showsEditTargets: Bool
    var editTargetsTitle: String

    init(
        title: String = "应用别名",
        body: String = "系统不会把应用名字告诉我们。你给它们起个名字，复盘时说人话——不然只能看到「应用 3 用了 42 分钟」。",
        rows: [AliasRowViewData] = [],
        unknownTitle: String = "未知应用",
        isEmpty: Bool = false,
        emptyTitle: String = "还没有可命名的应用",
        emptyMessage: String = "先去「管理的应用」里选几个，回来就能给它们起名。",
        isLoading: Bool = false,
        errorText: String? = nil,
        footerNote: String = "别名只保存在这台设备上，不会上传。",
        showsEditTargets: Bool = false,
        editTargetsTitle: String = "重新选择应用"
    ) {
        self.title = title
        self.body = body
        self.rows = rows
        self.unknownTitle = unknownTitle
        self.isEmpty = isEmpty
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.isLoading = isLoading
        self.errorText = errorText
        self.footerNote = footerNote
        self.showsEditTargets = showsEditTargets
        self.editTargetsTitle = editTargetsTitle
    }

    /// 有失效行时才需要「重新选择」入口（VM 不必自己算）
    var hasBrokenRows: Bool {
        rows.contains { $0.isExpired || $0.isUnknown }
    }
}

// MARK: - 预览数据（接线时删除）

extension AliasSettingsViewData {

    static let preview = AliasSettingsViewData(
        rows: [
            AliasRowViewData(
                id: "token.1",
                monogram: "朋",
                currentAlias: "朋友动态",
                placeholder: "应用 1",
                usageText: "本周 42 分钟"
            ),
            AliasRowViewData(
                id: "token.2",
                monogram: "视",
                currentAlias: "视频",
                placeholder: "应用 2",
                usageText: "本周 1 小时 8 分钟"
            ),
            AliasRowViewData(
                id: "token.3",
                monogram: "3",
                placeholder: "应用 3"
            )
        ]
    )

    /// 两种异常态同时出现（这是接线后最常见的真实状态）
    static let previewBroken = AliasSettingsViewData(
        rows: [
            AliasRowViewData(
                id: "token.1",
                monogram: "朋",
                currentAlias: "朋友动态",
                placeholder: "应用 1",
                usageText: "本周 42 分钟"
            ),
            AliasRowViewData(
                id: "token.2",
                monogram: "购",
                currentAlias: "购物",
                placeholder: "应用 2",
                usageText: "本周 6 分钟",
                isExpired: true,
                expiredNote: "这个应用已不在你的选择里，别名可以清理。"
            ),
            AliasRowViewData(
                id: "token.9",
                monogram: "?",
                placeholder: "应用 4",
                isUnknown: true,
                expiredNote: "这条记录对应不上任何应用，可以清理。"
            )
        ],
        showsEditTargets: true
    )

    static let previewEmpty = AliasSettingsViewData(isEmpty: true)

    static let previewError: AliasSettingsViewData = {
        var data = AliasSettingsViewData.preview
        data.errorText = "读不到别名表，可能刚更新过应用选择。可以重试一次。"
        return data
    }()
}
