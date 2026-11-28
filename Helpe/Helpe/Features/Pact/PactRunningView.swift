//
//  PactRunningView.swift
//  Helpe/Features/Pact
//
//  立约进行中（纯视图）。
//
//  设计要点（文档 §5.5）：
//  · 200pt 大环 + 64pt 倒计时居中；环只表达「还剩多少」，不做呼吸/脉冲/发光。
//  · 两个次按钮：「提前结束」（需二次确认）与「加时 5 分钟」。没有主按钮 ——
//    这一屏用户唯一的正事是「用掉这段时间」，不该再给他一个更诱人的动作。
//  · 时钟只有一个：本文件的 `TimelineView(.periodic, by: 1)`（全项目第二处、也是最后一处）。
//    VM 只改锚点（remainingSeconds），不推字符串。
//

import SwiftUI

struct PactRunningView: View {

    let data: PactRunningViewData

    var onEndEarly: () -> Void = {}
    var onExtend: () -> Void = {}

    @State private var endAt: Date?
    @State private var showEndEarlyDialog = false

    private var ringDiameter: CGFloat { 200 }
    private let ringLineWidth: CGFloat = 3

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: HelpeSpacing.s6) {
                OverlineText(text: "正在进行中")
                    .padding(.top, HelpeSpacing.s8)

                ringView

                VStack(spacing: HelpeSpacing.s2) {
                    Text("目的：\(data.purposeText)")
                        .font(HelpeFont.title3)
                        .foregroundColor(HelpeColor.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(data.remainingMinutesText)
                        .font(HelpeFont.caption)
                        .foregroundColor(
                            data.willExpireSoon ? HelpeColor.warning : HelpeColor.textTertiary
                        )
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityID.pactRunningCountdown)

                if let note = data.statusNoteText {
                    SeverityBanner(level: .warning, title: "到期回收可能延迟", message: note)
                }

                VStack(spacing: HelpeSpacing.s3) {
                    SecondaryButton(title: "提前结束", fullWidth: true) {
                        showEndEarlyDialog = true
                    }
                    .accessibilityIdentifier(AccessibilityID.pactRunningEndEarlyButton)
                    .disabled(data.isEnding)

                    SecondaryButton(
                        title: "加时 \(data.extendMinutes) 分钟",
                        fullWidth: true,
                        action: onExtend
                    )
                    .disabled(!data.canExtend || data.isEnding)
                }

                Text("未用完的额度会立即退回额度银行。")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, HelpeSpacing.s8)
            }
            .padding(.horizontal, HelpeSpacing.pageHorizontal)
            .frame(maxWidth: HelpeLayout.contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .background(HelpeColor.background.ignoresSafeArea())
        .onAppear {
            if endAt == nil {
                endAt = Date().addingTimeInterval(Double(max(0, data.remainingSeconds)))
            }
        }
        // iOS 16 只有单参数 onChange；VM 刷新锚点时重新对表
        .onChange(of: data.remainingSeconds) { newValue in
            endAt = Date().addingTimeInterval(Double(max(0, newValue)))
        }
        .confirmationDialog(
            "提前结束这次约定？",
            isPresented: $showEndEarlyDialog,
            titleVisibility: .visible
        ) {
            Button("结束并退回未用额度", role: .destructive) { onEndEarly() }
            Button("继续使用", role: .cancel) {}
        } message: {
            Text("未用完的额度会立即回到额度银行。")
        }
    }

    // MARK: 环 + 倒计时

    @ViewBuilder
    private var ringView: some View {
        if let deadline = endAt {
            TimelineView(.periodic(from: Date(), by: 1.0)) { context in
                let remaining = max(0, deadline.timeIntervalSince(context.date))
                ringBody(remaining: remaining)
            }
        } else {
            ringBody(remaining: Double(max(0, data.remainingSeconds)))
        }
    }

    private func ringBody(remaining: Double) -> some View {
        let planned = Double(max(1, data.plannedSeconds))
        let fraction = min(max(remaining / planned, 0), 1)
        let totalSeconds = Int(remaining.rounded(.up))

        return ZStack {
            Circle()
                .stroke(HelpeColor.border, lineWidth: ringLineWidth)

            Circle()
                .trim(from: 0, to: max(0.001, fraction))
                .stroke(
                    HelpeColor.accent,
                    style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: fraction)

            VStack(spacing: HelpeSpacing.s1) {
                Text(CountdownText.format(remaining: totalSeconds, showsHours: false))
                    .font(HelpeFont.display(size: 64))
                    .foregroundColor(HelpeColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Text("剩余")
                    .font(HelpeFont.overline)
                    .tracking(0.8)
                    .foregroundColor(HelpeColor.textTertiary)
            }
        }
        .frame(width: ringDiameter, height: ringDiameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("剩余时间")
        .accessibilityValue("\(totalSeconds / 60) 分 \(totalSeconds % 60) 秒")
    }
}

// MARK: - 预览数据（接线时删除）

extension PactRunningViewData {

    static let preview = PactRunningViewData(
        purposeText: "看朋友动态",
        remainingSeconds: 552,
        plannedSeconds: 900,
        remainingMinutesText: "15 分钟约定 · 20:14 开始",
        canExtend: true
    )

    static let previewExpiring = PactRunningViewData(
        purposeText: "回消息",
        remainingSeconds: 96,
        plannedSeconds: 600,
        remainingMinutesText: "10 分钟约定 · 还剩不到 2 分钟",
        canExtend: false,
        willExpireSoon: true,
        statusNoteText: "本次立约的系统评估窗未能精确排定，Helpe 会在前台精确结束；若 App 被关闭，最迟 15 分钟内回收。"
    )
}

// MARK: - Preview

struct PactRunningView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            PactRunningView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 默认")

            PactRunningView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 默认")

            PactRunningView(data: .previewExpiring)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 临近到期 + 降级")

            PactRunningView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.light)
                .previewDisplayName("AX3 · 默认")
        }
    }
}
