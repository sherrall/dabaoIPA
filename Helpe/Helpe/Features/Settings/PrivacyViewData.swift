//
//  PrivacyViewData.swift
//  Helpe/Features/Settings
//
//  隐私说明页的展示模型。
//
//  ## 这一屏是「信任页」，不是「法律页」
//
//  绝大多数 App 的隐私页写的是免责：篇幅长、术语多、读完不知道到底发生了什么。
//  这一页要反过来——**先回答三个具体问题，再讲三个技术事实**，全部用人话，
//  一句「我们重视您的隐私」都不许出现（那种句子不提供任何信息，只提供情绪）。
//
//  ## 三个必须诚实说出来的技术事实（这个 App 的特殊性，用户有权知道）
//
//  1. **我们看不到你打开了什么应用。** 这是 Screen Time 的机制限制，不是我们的设计选择：
//     第三方 App 只能拿到「用户选进屏蔽范围的那几个 Token 是否处于屏蔽状态」，
//     拿不到使用明细。写清楚这一点，比任何承诺都有说服力——因为它同时解释了「为什么我们做不到」。
//  2. **不联网、没有服务器。** 所以「数据只在你这台设备上」是字面意思，不是营销话术。
//  3. **TrollStore 伪签名的代价。** 系统升级可能导致 App 失效，数据仍在容器里但你未必取得出来。
//     这是安装方式的固有代价，我们消除不了；能给的唯一保险是「定期导出备份」。
//     ⚠️ 这段**不用警告色**：它是事实告知，不是故障提示。用警告色会让用户以为「现在就有问题」，
//     而实际风险是「将来可能发生」——把「将来的事实」染成「当下的故障」，是制造焦虑。
//
//  ## 为什么 F8 的备份入口放在这一页
//
//  备份本质上是「数据归属权」的一部分：既然我们说你拥有这些数据、删了就没了、没有云端副本，
//  那就必须在这句话旁边给出「那我要怎么带走它」。放在设置首页只是又一个功能入口，
//  放在这里才是「你刚读完的这段话」的兑现方式。
//

import Foundation

// MARK: - 三问三答

/// 「先给结论」的那三条。
struct PrivacyQAViewData: Identifiable, Equatable {

    let id: String
    /// 问题本身，例：「你们能看到我打开了哪些应用吗」
    var question: String
    /// 一句话人话答案（**不许出现「我们重视」这类不提供信息的句子**）
    var answer: String

    init(id: String, question: String, answer: String) {
        self.id = id
        self.question = question
        self.answer = answer
    }
}

// MARK: - 技术事实

struct PrivacyFactViewData: Identifiable, Equatable {

    let id: String
    var title: String
    var body: String
    /// SF Symbol 名（由 VM 给，View 不按 id 分支）
    var iconName: String

    init(id: String, title: String, body: String, iconName: String) {
        self.id = id
        self.title = title
        self.body = body
        self.iconName = iconName
    }
}

// MARK: - 屏级数据

struct PrivacyViewData: Equatable {

    var title: String
    /// 标题下一句定位：「完整答案，不是法律条款」
    var subtitle: String

    var qaItems: [PrivacyQAViewData]

    var factsTitle: String
    var facts: [PrivacyFactViewData]

    // F8 备份（数据归属权）
    var dataSectionTitle: String
    var dataNote: String
    var exportTitle: String
    var importTitle: String
    /// 「上次导出：11 月 20 日」；nil = 从未导出过（此时更该提醒）
    var lastExportedText: String?
    /// 从未导出过时的提醒文案；nil = 不需要提醒
    var neverExportedHint: String?

    var footerText: String

    var isLoading: Bool
    var errorText: String?

    init(
        title: String = "隐私",
        subtitle: String = "这里是完整答案，不是法律条款。每一句都对应代码里实际做的事。",
        qaItems: [PrivacyQAViewData] = [],
        factsTitle: String = "三个技术事实",
        facts: [PrivacyFactViewData] = [],
        dataSectionTitle: String = "数据归属",
        dataNote: String = "备份文件由你自己保管，Helpe 不会把它传到任何地方。",
        exportTitle: String = "导出备份",
        importTitle: String = "导入备份",
        lastExportedText: String? = nil,
        neverExportedHint: String? = nil,
        footerText: String = "这份说明不是法律条款：它描述的是 Helpe 实际怎么做，代码改了这个页面就得跟着改。",
        isLoading: Bool = false,
        errorText: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.qaItems = qaItems
        self.factsTitle = factsTitle
        self.facts = facts
        self.dataSectionTitle = dataSectionTitle
        self.dataNote = dataNote
        self.exportTitle = exportTitle
        self.importTitle = importTitle
        self.lastExportedText = lastExportedText
        self.neverExportedHint = neverExportedHint
        self.footerText = footerText
        self.isLoading = isLoading
        self.errorText = errorText
    }
}

// MARK: - 预览数据（接线时删除）

extension PrivacyViewData {

    static let preview = PrivacyViewData(
        qaItems: [
            PrivacyQAViewData(
                id: "qa.apps",
                question: "你们能看到我打开了哪些应用吗",
                answer: "不能。Helpe 只能知道你选进屏蔽范围的那几个应用「正在被打开」——这是系统给第三方 App 的唯一信息。你的聊天内容、搜索记录、浏览历史，我们既看不到，也没有请求过权限。"
            ),
            PrivacyQAViewData(
                id: "qa.storage",
                question: "数据存在哪里",
                answer: "只在你这台手机上。Helpe 不联网，代码里没有一行上传逻辑，也不存在我们的服务器。卸载 App 时，这些数据会随它一起被系统删除。"
            ),
            PrivacyQAViewData(
                id: "qa.delete",
                question: "删掉之后真的没了吗",
                answer: "是。不联网就没有第二份副本可以恢复——这是「数据只属于你」的代价。所以下面放了导出备份的入口，那是你唯一的保险。"
            )
        ],
        facts: [
            PrivacyFactViewData(
                id: "fact.token",
                title: "我们只能看到「被选中的那几个」",
                body: "Screen Time 框架不允许任何第三方 App 读取你的应用使用明细。Helpe 拿得到的只有一件事：你选进屏蔽范围的那几个 Token，此刻是否处于被屏蔽状态。所以「我们不看你的手机」不是承诺，是机制上做不到。",
                iconName: "eye.slash"
            ),
            PrivacyFactViewData(
                id: "fact.offline",
                title: "App 完全不联网",
                body: "没有账号、没有同步、没有分析 SDK、没有崩溃上报。断网时功能一样完整——因为没有任何需要联网的部分。",
                iconName: "wifi.slash"
            ),
            PrivacyFactViewData(
                id: "fact.trollstore",
                title: "伪签名的代价：哪天可能打不开",
                body: "Helpe 通过 TrollStore 安装，不是从 App Store 下载的。iOS 系统升级后签名可能失效，届时 App 打不开——你的数据仍然在那台设备的容器里，但你未必能把它取出来。这是这种安装方式固有的代价，我们无法消除。所以：定期导出备份，是唯一的数据保险。",
                iconName: "exclamationmark.circle"
            )
        ],
        lastExportedText: "上次导出：11 月 20 日 21:04"
    )

    /// 从未导出过：这一态要更明确地推一把（但依然不用警告色）
    static let previewNeverExported = PrivacyViewData(
        qaItems: PrivacyViewData.preview.qaItems,
        facts: PrivacyViewData.preview.facts,
        neverExportedHint: "你还没有导出过备份。如果哪天 App 失效，数据就取不出来了——现在导一次大约只要几秒。"
    )

    static let previewError: PrivacyViewData = {
        var data = PrivacyViewData.preview
        data.errorText = "读不到上次导出的时间，其它内容不受影响。"
        return data
    }()
}
