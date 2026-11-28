//
//  MindfulGateViewData.swift
//  Helpe（主 App target）
//
//  正念门槛页的展示模型（组件层不依赖领域模型，与其它 *ViewData 同构）。
//  三档强度（架构 §5.4 / GateStrength）在这里展开为布尔开关，
//  View 只认开关，不认枚举——新增第四档时只改本文件的 make(:)。
//
//  ⚠️ 本页**不出现任何金额/额度数字**（视觉纪律：门槛是「延迟与反思」，
//     不是交易界面），也不负责拉起目标 App（iOS 无此能力，语义见 PactService.consumePendingGate）。
//

import Foundation

// MARK: - 展示模型

struct MindfulGateViewData: Equatable {

    /// 是否显示呼吸圆（standard / deep）
    let showBreathing: Bool
    /// 深度档的门内倒计时秒数（deep = 10，其它 = 0 即不倒计时）
    let countdownSeconds: Int
    /// 是否必须输入目的才能通过（deep）
    let requirePurpose: Bool
    /// 提问文案（三档共用一句，随档位微调前缀）
    let questionText: String
    /// 目标应用名（意图里拿不到令牌时为 nil，显示通用文案）
    let targetAppName: String?
    /// 主按钮标题
    let primaryTitle: String
    /// 次按钮标题（放弃进入）
    let secondaryTitle: String

    /// 门内倒计时上限（深度档），与架构 §5.4 一致
    static let deepCountdownSeconds: Int = 10

    // MARK: 组装

    static func make(
        strength: GateStrength,
        targetAppName: String?
    ) -> MindfulGateViewData {
        let question: String
        switch strength {
        case .gentle:
            question = "现在打开它，是想做什么？"
        case .standard, .deep:
            question = "先呼吸几次，再回答：现在打开它，是想做什么？"
        }
        return MindfulGateViewData(
            showBreathing: strength != .gentle,
            countdownSeconds: strength == .deep ? deepCountdownSeconds : 0,
            requirePurpose: strength == .deep,
            questionText: question,
            targetAppName: targetAppName,
            primaryTitle: "我知道自己在做什么",
            secondaryTitle: "算了，不打开了"
        )
    }
}

// MARK: - Preview

extension MindfulGateViewData {

    static let previewGentle = MindfulGateViewData.make(strength: .gentle, targetAppName: "短视频")
    static let previewStandard = MindfulGateViewData.make(strength: .standard, targetAppName: nil)
    static let previewDeep = MindfulGateViewData.make(strength: .deep, targetAppName: "小游戏")
}
