//
//  GateStrengthSettingsView.swift
//  Helpe/Features/Settings
//
//  中断强度（纯视图）。三张可选卡片，不用 List row。
//
//  为什么是三张卡而不是三个单选行：
//  这一屏要让用户「感知差异」，而差异的信息量是「每档 3 条具体行为 + 一个耗时」。
//  塞进一行（标题 + 一行副标题）根本装不下，只能靠名字猜——名字是最不可靠的信息载体。
//  卡片能装下 details，于是「标准到底要不要呼吸」不用问人。
//
//  选中态沿用 PactWizard 时长格的语言：`accentSubtle` 底 + 1.5pt `accent` 描边。
//  额外加了一枚 20pt 单选圈（选中 = accent 环 + accent 实心点）：
//  卡片面积大时，仅靠底色差在深浅两套主题下都不足以「一眼看出选了哪个」，
//  而单选圈是这件事的既有范式，加它不破坏克制，反而减少一次扫视成本。
//

import SwiftUI

struct GateStrengthSettingsView: View {

    let data: GateStrengthSettingsViewData

    // 命令
    var onSelect: (String) -> Void = { _ in }
    var onRetry: () -> Void = {}

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header

                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .critical,
                        title: "读不到当前强度",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }

                content

                Text(data.shieldNoteText)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, HelpeSpacing.pageHorizontal)
            .padding(.top, HelpeSpacing.s6)
            .padding(.bottom, HelpeSpacing.s9)
            .frame(maxWidth: HelpeLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(HelpeColor.background.ignoresSafeArea())
    }

    // MARK: 标题

    private var header: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            Text(data.title)
                .font(HelpeFont.title1)
                .foregroundColor(HelpeColor.textPrimary)

            Text(data.body)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 主体

    @ViewBuilder
    private var content: some View {
        if data.isLoading {
            loadingSkeleton
        } else if data.isEmpty {
            HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
                EmptyStateView(
                    systemImage: "wind",
                    title: "没有可选的强度",
                    message: "正常情况下这里会列出三档。试试重启 Helpe。"
                )
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: HelpeSpacing.s3) {
                ForEach(data.options) { option in
                    optionCard(option)
                }
            }
        }
    }

    // MARK: 一张档位卡

    private func optionCard(_ option: GateOptionViewData) -> some View {
        // 选中态的唯一事实来源是 `data.selectedID`，选项本身不存 isSelected——
        // 存两份就能出现「两个都选中」或「都没选中」这种不可能状态。
        let isSelected = option.id == data.selectedID

        return Button {
            onSelect(option.id)
        } label: {
            HStack(alignment: .top, spacing: HelpeSpacing.s3) {
                radio(isSelected)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s2) {
                        Text(option.title)
                            .font(HelpeFont.headline)
                            .foregroundColor(HelpeColor.textPrimary)

                        durationPill(option, isSelected: isSelected)

                        Spacer(minLength: 0)
                    }

                    Text(option.subtitle)
                        .font(HelpeFont.callout)
                        .foregroundColor(isSelected ? HelpeColor.accent : HelpeColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                        ForEach(option.details, id: \.self) { detail in
                            HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s2) {
                                Text("·")
                                    .font(HelpeFont.caption)
                                    .foregroundColor(HelpeColor.textTertiary)
                                Text(detail)
                                    .font(HelpeFont.caption)
                                    .foregroundColor(HelpeColor.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(HelpeSpacing.s5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                    .fill(isSelected ? HelpeColor.accentSubtle : HelpeColor.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                    .strokeBorder(
                        isSelected ? HelpeColor.accent : HelpeColor.border,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.accessibilityLabel)
        .accessibilityValue(isSelected ? "已选中" : "未选中")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func radio(_ isSelected: Bool) -> some View {
        ZStack {
            Circle()
                .strokeBorder(
                    isSelected ? HelpeColor.accent : HelpeColor.borderStrong,
                    lineWidth: isSelected ? 1.5 : 1
                )
                .frame(width: 20, height: 20)

            if isSelected {
                Circle()
                    .fill(HelpeColor.accent)
                    .frame(width: 10, height: 10)
            }
        }
        .accessibilityHidden(true)
    }

    private func durationPill(_ option: GateOptionViewData, isSelected: Bool) -> some View {
        Text(option.durationText)
            .font(HelpeFont.caption)
            .foregroundColor(isSelected ? HelpeColor.accent : HelpeColor.textTertiary)
            .lineLimit(1)
            .padding(.vertical, 2)
            .padding(.horizontal, HelpeSpacing.s2)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? HelpeColor.surface : HelpeColor.surfaceElevated)
            )
    }

    // MARK: 加载骨架

    private var loadingSkeleton: some View {
        VStack(spacing: HelpeSpacing.s3) {
            ForEach(Array(0..<3), id: \.self) { _ in
                VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(width: 96, height: 16)
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(width: 200, height: 10)
                }
                .padding(HelpeSpacing.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                        .fill(HelpeColor.surface)
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在读取中断强度")
    }
}

// MARK: - Preview

struct GateStrengthSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            GateStrengthSettingsView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 标准选中")

            GateStrengthSettingsView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 标准选中")

            GateStrengthSettingsView(data: .previewNoSelection)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 读不到选中项")

            GateStrengthSettingsView(data: .previewError)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 读取失败")

            GateStrengthSettingsView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 标准选中")
        }
    }
}
