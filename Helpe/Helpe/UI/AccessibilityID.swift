//
//  AccessibilityID.swift
//  Helpe（主 App target）
//
//  UI 测试专用的稳定标识（毕达成 · 测试方案 §Accessibility）。
//  ⚠️ 纪律：
//  - 只加 `.accessibilityIdentifier(...)`，**绝不覆盖** `.accessibilityLabel(...)`
//    （Label 是 VoiceOver 用户读到的内容，Identifier 只给 XCUIApplication 用）；
//  - 一个视图一个常量，字符串改动视为破坏 UI 测试契约，需同步改测试。
//

import Foundation

enum AccessibilityID {

    // MARK: 今日（Dashboard）

    /// 时间余额卡（「还可刷 X 分钟」主数字）
    static let dashboardBalance = "helpe.dashboard.balance"

    // MARK: 立约向导

    /// 「开始专注」主按钮
    static let pactWizardStartButton = "helpe.pactWizard.startButton"

    // MARK: 专注进行中

    /// 剩余时间倒计时文本
    static let pactRunningCountdown = "helpe.pactRunning.countdown"
    /// 「提前结束」按钮
    static let pactRunningEndEarlyButton = "helpe.pactRunning.endEarlyButton"

    // MARK: 正念门槛

    /// 呼吸圆容器
    static let gateBreathingRing = "helpe.gate.breathingRing"
    /// 相位/提问文本
    static let gatePhaseText = "helpe.gate.phaseText"
    /// 深度档目的输入框
    static let gatePurposeField = "helpe.gate.purposeField"
    /// 主按钮（通过）
    static let gatePrimaryButton = "helpe.gate.primaryButton"
    /// 次按钮（放弃）
    static let gateSecondaryButton = "helpe.gate.secondaryButton"
}
