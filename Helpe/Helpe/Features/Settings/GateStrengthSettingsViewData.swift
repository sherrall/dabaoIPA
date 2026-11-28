//
//  GateStrengthSettingsViewData.swift
//  Helpe/Features/Settings
//
//  中断强度（轻柔 / 标准 / 深度）的展示模型。
//
//  ## 这一屏最容易做歪的地方
//
//  三个选项叫「轻柔 / 标准 / 深度」，如果不解释，用户只能靠名字猜——而名字是最不可靠的信息载体：
//  「标准」到底要不要呼吸？「深度」是不是会锁我半小时？
//  所以每一档都必须写清**实际会发生什么**（`details` 逐条），以及**大概要花多久**（`durationText`）。
//  这不是「补充说明」，这是这一屏的全部内容。
//
//  ## 一条必须说清的事实（否则用户会误解产品）
//
//  强度只决定「你在 Helpe 里立约时要走几步」，**不影响屏蔽本身**——
//  约一旦立下，门就关着，跟强度无关。不写这句，用户会以为选「轻柔」就等于「拦得松」，
//  于是为了少走两步把强度调到轻柔，然后发现根本没用，最后不再相信这个产品。
//  这句话放在 `shieldNoteText`，由 View 常驻在底部。
//
//  ## 三档的事实（对应 `GateStrength`）
//
//  | 档 | 呼吸 | 写目的 | 10 秒倒计时 | 大约耗时 |
//  |----|------|--------|-------------|----------|
//  | 轻柔 | ✗ | ✓ | ✗ | 5 秒 |
//  | 标准 | ✓ 6 秒 | ✓ | ✗ | 20 秒 |
//  | 深度 | ✓ 6 秒 | ✓（必须） | ✓ | 40 秒 |
//

import Foundation

// MARK: - 一档

struct GateOptionViewData: Identifiable, Equatable {

    let id: String
    var title: String
    /// 一句话概括，例：「呼吸 + 提问」
    var subtitle: String
    /// 预计耗时，例：「约 20 秒」
    var durationText: String
    /// 逐条「实际会发生什么」
    var details: [String]

    init(
        id: String,
        title: String,
        subtitle: String,
        durationText: String,
        details: [String]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.durationText = durationText
        self.details = details
    }

    var accessibilityLabel: String {
        "\(title)，\(subtitle)，\(durationText)"
    }
}

// MARK: - 屏级数据

struct GateStrengthSettingsViewData: Equatable {

    var title: String
    var body: String
    var options: [GateOptionViewData]
    /// 当前选中的档 id（`GateStrength.rawValue`）；nil 表示读不到，全部未选
    var selectedID: String?

    /// 底部常驻说明：强度不影响屏蔽本身
    var shieldNoteText: String

    var isLoading: Bool
    var errorText: String?

    init(
        title: String = "中断强度",
        body: String = "强度决定的是「你打开 Helpe 立约时要走几步」。它不改变拦截力度，只改变你被拦下时的那几十秒。",
        options: [GateOptionViewData] = [],
        selectedID: String? = nil,
        shieldNoteText: String = "已经立好的约，屏蔽强度和这里选什么无关：约在，门就关着。",
        isLoading: Bool = false,
        errorText: String? = nil
    ) {
        self.title = title
        self.body = body
        self.options = options
        self.selectedID = selectedID
        self.shieldNoteText = shieldNoteText
        self.isLoading = isLoading
        self.errorText = errorText
    }

    var isEmpty: Bool { options.isEmpty }

    /// 当前选中的档（供 VM 拼确认文案时读）
    var selectedOption: GateOptionViewData? {
        options.first { $0.id == selectedID }
    }
}

// MARK: - 预览数据（接线时删除）

extension GateStrengthSettingsViewData {

    static let preview = GateStrengthSettingsViewData(
        options: [
            GateOptionViewData(
                id: "gentle",
                title: "轻柔",
                subtitle: "只问一句",
                durationText: "约 5 秒",
                details: [
                    "写一句你要做什么",
                    "不呼吸、不倒计时",
                    "适合已经很稳的时候"
                ]
            ),
            GateOptionViewData(
                id: "standard",
                title: "标准",
                subtitle: "呼吸 + 提问",
                durationText: "约 20 秒",
                details: [
                    "6 秒呼吸引导，跟着圆放大缩小",
                    "写一句你要做什么",
                    "写完就能开始，不额外等待"
                ]
            ),
            GateOptionViewData(
                id: "deep",
                title: "深度",
                subtitle: "呼吸 + 提问 + 倒计时",
                durationText: "约 40 秒",
                details: [
                    "6 秒呼吸引导",
                    "必须写目的，空着不能继续",
                    "最后 10 秒倒计时，中途不能跳过"
                ]
            )
        ],
        selectedID: "standard"
    )

    /// 读不到选中项（settings 损坏、回落默认值的过程中）
    static let previewNoSelection: GateStrengthSettingsViewData = {
        var data = GateStrengthSettingsViewData.preview
        data.selectedID = nil
        return data
    }()

    static let previewError: GateStrengthSettingsViewData = {
        var data = GateStrengthSettingsViewData.preview
        data.errorText = "读不到当前强度，已显示默认档。改一次就会重新写入。"
        return data
    }()
}
