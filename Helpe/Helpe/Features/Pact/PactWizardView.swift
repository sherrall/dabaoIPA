//
//  PactWizardView.swift
//  Helpe/Features/Pact
//
//  立约向导（纯视图，三步：目的 → 时长 → 确认）。
//
//  设计要点（文档 §5.4）：
//  · 顶部三段 2pt 步进条（间距 4），已完成/当前段 accent，未到段 border。
//  · 每步只有一个 title1 问句（「这次打开它，你要做什么？」/「这次用多久？」/「确认一下」）。
//  · 时长格 3 列 × 64pt；选中 = accentSubtle 底 + 1.5pt accent 描边；AX 字号自动降为 2 列。
//  · ≤14 分钟必须出现「15 分钟粒度」info 提示条（架构 §5.2 的 UI 兜底要求）。
//  · 余额不足时主按钮 disabled + 一句 caption 说明；**不使用红色**（不够钱不是错误）。
//
//  步骤状态是本文件内的 @State（纯展示），业务校验全部走 ViewData。
//

import SwiftUI

struct PactWizardView: View {

    let data: PactWizardViewData

    // 命令
    var onPurposeChange: (String) -> Void = { _ in }
    var onMinutesChange: (Int) -> Void = { _ in }
    var onCustomMinutesTap: () -> Void = {}
    var onStart: (Int) -> Void = { _ in }
    var onCancel: () -> Void = {}

    @State private var step: Int = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var gridColumnCount: Int {
        typeSize.isAccessibilitySize ? 2 : 3
    }

    var body: some View {
        VStack(spacing: 0) {
            navigationRow
            stepIndicator

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                    switch step {
                    case 0: purposeStep
                    case 1: durationStep
                    default: confirmStep
                    }
                }
                .padding(.horizontal, HelpeSpacing.pageHorizontal)
                .padding(.top, HelpeSpacing.s6)
                .padding(.bottom, HelpeSpacing.s8)
                .frame(maxWidth: HelpeLayout.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }

            footer
        }
        .background(HelpeColor.background.ignoresSafeArea())
    }

    // MARK: 顶部：关闭 + 步数

    private var navigationRow: some View {
        HStack {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(HelpeColor.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")

            Spacer(minLength: 0)

            Text("第 \(step + 1) / 3 步")
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
                .accessibilityLabel("第 \(step + 1) 步，共 3 步")
        }
        .padding(.horizontal, HelpeSpacing.s3)
    }

    private var stepIndicator: some View {
        HStack(spacing: HelpeSpacing.s1) {
            ForEach(0..<3, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(index <= step ? HelpeColor.accent : HelpeColor.border)
                    .frame(height: 2)
            }
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .padding(.top, HelpeSpacing.s1)
        .animation(HelpeMotion.easeBoth, value: step)
        .accessibilityHidden(true)
    }

    // MARK: 第 1 步 · 目的

    private var purposeStep: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s5) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                Text("这次打开它，你要做什么？")
                    .font(HelpeFont.title1)
                    .foregroundColor(HelpeColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("写下来，是为了十分钟后你还记得。")
                    .font(HelpeFont.callout)
                    .foregroundColor(HelpeColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .trailing, spacing: HelpeSpacing.s1) {
                TextField(
                    data.purposePlaceholder,
                    text: Binding(
                        get: { data.purposeText },
                        set: { onPurposeChange($0) }
                    ),
                    axis: .vertical
                )
                .font(HelpeFont.body)
                .foregroundColor(HelpeColor.textPrimary)
                .lineLimit(2...4)
                .padding(.horizontal, HelpeSpacing.s4)
                .padding(.vertical, HelpeSpacing.s3)
                .background(
                    RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                        .fill(HelpeColor.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                        .strokeBorder(HelpeColor.borderStrong, lineWidth: 1)
                )
                .accessibilityLabel("这次的目的")

                Text("\(data.purposeText.count)/\(data.purposeLimit)")
                    .font(HelpeFont.caption)
                    .foregroundColor(
                        data.purposeText.count > data.purposeLimit
                            ? HelpeColor.warning
                            : HelpeColor.textTertiary
                    )
            }

            VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                OverlineText(text: "常用")

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96), spacing: HelpeSpacing.s2)],
                    spacing: HelpeSpacing.s2
                ) {
                    ForEach(data.purposeSuggestions, id: \.self) { suggestion in
                        Button {
                            onPurposeChange(suggestion)
                        } label: {
                            Text(suggestion)
                                .font(HelpeFont.caption)
                                .foregroundColor(
                                    data.purposeText == suggestion
                                        ? HelpeColor.accent
                                        : HelpeColor.textSecondary
                                )
                                .lineLimit(1)
                                .padding(.vertical, HelpeSpacing.s2)
                                .padding(.horizontal, HelpeSpacing.s3)
                                .frame(maxWidth: .infinity)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            data.purposeText == suggestion
                                                ? HelpeColor.accentSubtle
                                                : HelpeColor.surface
                                        )
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            data.purposeText == suggestion
                                                ? HelpeColor.accent
                                                : HelpeColor.border,
                                            lineWidth: 1
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("使用常用目的：\(suggestion)")
                    }
                }
            }
        }
    }

    // MARK: 第 2 步 · 时长

    private var durationStep: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s5) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                Text("这次用多久？")
                    .font(HelpeFont.title1)
                    .foregroundColor(HelpeColor.textPrimary)

                HStack(spacing: HelpeSpacing.s1) {
                    Text("余额")
                        .font(HelpeFont.callout)
                        .foregroundColor(HelpeColor.textSecondary)
                    Text(data.balanceText)
                        .font(HelpeFont.monoNumber)
                        .foregroundColor(HelpeColor.textPrimary)
                    Text(data.balanceUnitText)
                        .font(HelpeFont.callout)
                        .foregroundColor(HelpeColor.textSecondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("余额 \(data.balanceText) \(data.balanceUnitText)")
            }

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: HelpeSpacing.s3),
                    count: gridColumnCount
                ),
                spacing: HelpeSpacing.s3
            ) {
                ForEach(data.minuteOptions, id: \.self) { minutes in
                    minuteCell(minutes: minutes, isSelected: minutes == data.selectedMinutes)
                }

                if data.allowsCustomMinutes {
                    customMinuteCell
                }
            }

            if data.showsGranularityNotice {
                SeverityBanner(
                    level: .info,
                    title: "这次时长较短",
                    message: data.granularityNoticeText
                )
            }
        }
    }

    private func minuteCell(minutes: Int, isSelected: Bool) -> some View {
        Button {
            onMinutesChange(minutes)
        } label: {
            VStack(spacing: 2) {
                Text("\(minutes)")
                    .font(HelpeFont.display(size: 24))
                    .foregroundColor(isSelected ? HelpeColor.accent : HelpeColor.textPrimary)
                    .lineLimit(1)
                Text("分钟")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(
                RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                    .fill(isSelected ? HelpeColor.accentSubtle : HelpeColor.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                    .strokeBorder(
                        isSelected ? HelpeColor.accent : HelpeColor.border,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(minutes) 分钟")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var customMinuteCell: some View {
        let isSelected = data.isCustomMinutesSelected

        return Button(action: onCustomMinutesTap) {
            VStack(spacing: 2) {
                Text(isSelected ? "\(data.selectedMinutes)" : "自定义")
                    .font(isSelected ? HelpeFont.display(size: 24) : HelpeFont.headline)
                    .foregroundColor(isSelected ? HelpeColor.accent : HelpeColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("分钟")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(
                RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                    .fill(isSelected ? HelpeColor.accentSubtle : HelpeColor.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                    .strokeBorder(
                        isSelected ? HelpeColor.accent : HelpeColor.borderStrong,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSelected ? "自定义 \(data.selectedMinutes) 分钟" : "自定义时长")
    }

    // MARK: 第 3 步 · 确认

    private var confirmStep: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s5) {
            Text("确认一下")
                .font(HelpeFont.title1)
                .foregroundColor(HelpeColor.textPrimary)

            HelpeCard(padding: HelpeSpacing.s5, elevation: .e1) {
                VStack(spacing: HelpeSpacing.s4) {
                    summaryRow(label: "屏蔽范围", value: data.targetScopeText)
                    Rectangle().fill(HelpeColor.border).frame(height: 1)
                    summaryRow(label: "目的", value: data.purposeText.isEmpty ? "未填写" : data.purposeText)
                    Rectangle().fill(HelpeColor.border).frame(height: 1)
                    summaryRow(label: "时长", value: "\(data.selectedMinutes) \(data.balanceUnitText)")
                }
            }

            Text(data.deductSummaryText)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if data.showsGranularityNotice {
                SeverityBanner(
                    level: .info,
                    title: "这次时长较短",
                    message: data.granularityNoticeText
                )
            }

            if let hint = data.insufficientHint {
                SeverityBanner(level: .warning, title: "余额不足", message: hint)
            }
        }
    }

    private func summaryRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s3) {
            Text(label)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textTertiary)
            Spacer(minLength: HelpeSpacing.s2)
            Text(value)
                .font(HelpeFont.body)
                .foregroundColor(HelpeColor.textPrimary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)：\(value)")
    }

    // MARK: 底部主按钮

    private var canProceed: Bool {
        switch step {
        case 0: return data.hasPurpose
        case 1: return data.selectedMinutes > 0
        default: return data.canStart
        }
    }

    private var primaryTitle: String {
        step < 2 ? "下一步" : "立约并开始"
    }

    private var footer: some View {
        VStack(spacing: HelpeSpacing.s2) {
            PrimaryButton(title: primaryTitle) {
                if step < 2 {
                    withAnimation(HelpeMotion.easeBoth) { step += 1 }
                } else {
                    onStart(data.selectedMinutes)
                }
            }
            .accessibilityIdentifier(AccessibilityID.pactWizardStartButton)
            .disabled(!canProceed)

            if step == 2, let hint = data.insufficientHint {
                Text(hint)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if step > 0 {
                TextButton(title: "返回上一步") {
                    withAnimation(HelpeMotion.easeBoth) { step -= 1 }
                }
            } else if step == 0 {
                // 第一步没有返回：用等高的空白保持按钮不跳动
                Color.clear
                    .frame(height: HelpeLayout.buttonSecondaryHeight)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .padding(.top, HelpeSpacing.s3)
        .padding(.bottom, HelpeSpacing.s4)
        .background(
            HelpeColor.background
                .overlay(alignment: .top) {
                    Rectangle().fill(HelpeColor.border).frame(height: 1)
                }
        )
    }
}

// MARK: - 预览数据（接线时删除）

extension PactWizardViewData {

    static let preview = PactWizardViewData(
        purposeText: "看朋友动态",
        balanceText: "33",
        selectedMinutes: 15,
        showsGranularityNotice: false,
        canStart: true,
        deductSummaryText: "将从余额扣除 15 分钟，剩余 18 分钟。",
        targetScopeText: "3 个应用"
    )

    static let previewShort = PactWizardViewData(
        purposeText: "看一眼消息",
        balanceText: "33",
        selectedMinutes: 10,
        showsGranularityNotice: true,
        canStart: true,
        deductSummaryText: "将从余额扣除 10 分钟，剩余 23 分钟。",
        targetScopeText: "3 个应用"
    )

    static let previewInsufficient = PactWizardViewData(
        purposeText: "看视频",
        balanceText: "8",
        selectedMinutes: 20,
        canStart: false,
        insufficientHint: "还差 12 分钟，去同步今天的步数或做一次正念。",
        deductSummaryText: "需要 20 分钟，当前余额 8 分钟。",
        targetScopeText: "3 个应用"
    )
}

// MARK: - Preview

struct PactWizardView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            PactWizardView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 默认")

            PactWizardView(data: .previewShort)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 短时长提示")

            PactWizardView(data: .previewInsufficient)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 余额不足")

            PactWizardView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 默认")
        }
    }
}
