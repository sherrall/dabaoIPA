//
//  MindfulGateView.swift
//  Helpe（主 App target）
//
//  正念门槛页（架构 §5.4 三档同屏分支）：
//  - gentle   ：仅提问
//  - standard ：呼吸 + 提问
//  - deep     ：呼吸 + 提问 + 10 秒倒计时 + 必须输入目的
//
//  交互语义（PactService.consumePendingGate）：
//  - 主按钮（通过）→ onPass()：容器消费 pendingGate 并关闭本页；不拉起目标 App
//    （iOS 无跨 App 拉起能力，通过后由用户自行返回目标应用）。
//  - 次按钮（放弃）→ 先弹二次确认（willAbandon），确认后 onAbandon()：同样关闭并留下事件。
//
//  ⚠️ 呼吸圆直接复用 BreathingGuide（自驱动 TimelineView），本文件不改其动效；
//     深度档只通过 `gateProgress` 传入门内进度。
//  ⚠️ iOS 16：`onChange(of:)` 用单参数闭包；`confirmationDialog` 为 iOS 15+ 可用。
//

import SwiftUI
import Combine

// MARK: - 门槛页

struct MindfulGateView: View {

    let data: MindfulGateViewData
    /// 通过门槛（三档条件全部满足后主按钮触发）
    let onPass: () -> Void
    /// 放弃进入（二次确认后触发）
    let onAbandon: () -> Void

    // MARK: 视图本地状态（倒计时/输入/确认框都是页面级，不进 ViewModel）

    /// 深度档剩余秒数；非深度档恒为 0
    @State private var remainingSeconds: Int = 0
    /// 深度档输入的目的
    @State private var purposeText: String = ""
    @State private var showAbandonConfirm: Bool = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// 倒计时是否走完（非深度档恒 true）
    private var countdownFinished: Bool {
        data.countdownSeconds == 0 || remainingSeconds <= 0
    }

    /// 主按钮可用条件：倒计时走完 + （非深度档 或 目的非空）
    private var canPass: Bool {
        countdownFinished && (!data.requirePurpose || !purposeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// 门内进度 0...1（BreathingGuide 外环；深度档专用）
    private var gateProgress: Double? {
        guard data.countdownSeconds > 0 else { return nil }
        return 1 - Double(max(remainingSeconds, 0)) / Double(data.countdownSeconds)
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: HelpeSpacing.s10)

            if data.showBreathing {
                // identifier 由 BreathingGuide 自带（AccessibilityID.gateBreathingRing），此处不重复
                BreathingGuide(diameter: 248, gateProgress: gateProgress)
                Spacer(minLength: HelpeSpacing.s6)
            }

            // 目标应用提示（拿不到名字时给通用文案，不打断流程）
            if let name = data.targetAppName {
                Text("你正想打开「\(name)」")
                    .font(HelpeFont.callout)
                    .foregroundColor(HelpeColor.textSecondary)
                    .multilineTextAlignment(.center)
            }

            // 提问
            Text(data.questionText)
                .font(HelpeFont.title3)
                .foregroundColor(HelpeColor.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, HelpeSpacing.s3)
                .accessibilityIdentifier(AccessibilityID.gatePhaseText)

            Spacer(minLength: HelpeSpacing.s6)

            // 深度档专属：倒计时数字 + 目的输入
            if data.countdownSeconds > 0 {
                Text(remainingSeconds > 0 ? "\(remainingSeconds) 秒后再回答" : "想好了")
                    .font(HelpeFont.callout)
                    .foregroundColor(remainingSeconds > 0 ? HelpeColor.textTertiary : HelpeColor.textSecondary)
                    .padding(.bottom, HelpeSpacing.s3)

                TextField("写下你想做的事（必填）", text: $purposeText)
                    .font(HelpeFont.body)
                    .foregroundColor(HelpeColor.textPrimary)
                    .padding(.horizontal, HelpeSpacing.s4)
                    .padding(.vertical, HelpeSpacing.s3)
                    .background(
                        RoundedRectangle(cornerRadius: HelpeRadius.md)
                            .fill(HelpeColor.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: HelpeRadius.md)
                            .strokeBorder(HelpeColor.border, lineWidth: 1)
                    )
                    .padding(.bottom, HelpeSpacing.s5)
                    .accessibilityIdentifier(AccessibilityID.gatePurposeField)
            }

            VStack(spacing: HelpeSpacing.s3) {
                PrimaryButton(title: data.primaryTitle, fullWidth: true) {
                    guard canPass else { return }
                    onPass()
                }
                .disabled(!canPass)
                .accessibilityIdentifier(AccessibilityID.gatePrimaryButton)

                SecondaryButton(title: data.secondaryTitle, fullWidth: true) {
                    showAbandonConfirm = true
                }
                .accessibilityIdentifier(AccessibilityID.gateSecondaryButton)
            }

            Text("通过后回到桌面自行打开；Helpe 不替你按开关。")
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
                .padding(.top, HelpeSpacing.s4)
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .padding(.bottom, HelpeSpacing.s6)
        .onAppear {
            remainingSeconds = data.countdownSeconds
        }
        .onReceive(ticker) { _ in
            guard data.countdownSeconds > 0, remainingSeconds > 0 else { return }
            remainingSeconds -= 1
        }
        .confirmationDialog(
            "确定不打开了吗？",
            isPresented: $showAbandonConfirm,
            titleVisibility: .visible
        ) {
            Button("不打开了", role: .destructive) {
                onAbandon()
            }
            Button("继续留下", role: .cancel) {}
        } message: {
            Text("放弃不会扣任何额度——额度本来就来自你的身体，不属于 Helpe。")
        }
    }
}

// MARK: - Preview

struct MindfulGateView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            MindfulGateView(data: .previewGentle, onPass: {}, onAbandon: {})
            MindfulGateView(data: .previewStandard, onPass: {}, onAbandon: {})
            MindfulGateView(data: .previewDeep, onPass: {}, onAbandon: {})
        }
        .background(HelpeColor.background)
        .preferredColorScheme(.dark)
    }
}
