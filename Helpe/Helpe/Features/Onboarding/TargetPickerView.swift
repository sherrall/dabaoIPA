//
//  TargetPickerView.swift
//  Helpe/Features/Onboarding
//
//  屏蔽范围选择的**外壳页**（纯视图）。
//
//  它不是「应用列表」：系统 `FamilyActivityPicker` 是 Apple 的私有界面，
//  我们拿不到应用名与图标（只有 `ApplicationToken`）。所以这里只做三件事——
//  摘要（选了几个、谁）、上次选择时间、唤起系统选择器的入口。
//  **不要在数据里塞应用原名**：架构 §10.3 的隐私约束，库边泄露一次整条隐私设计就白做了。
//  上屏只允许别名首字，完整别名只给 VoiceOver。
//
//  状态覆盖：默认 / 空（从未选过）/ 未授权（按钮置灰 + 路径）/ 溢出（5 + 「还有 N 个」）/ 加载 / 错误。
//  加载与空态刻意分开：空态要引导「去选」，加载态只该安静地等。
//

import SwiftUI

struct TargetPickerView: View {

    let data: TargetPickerViewData

    // 命令
    /// 唤起系统 `FamilyActivityPicker`（由 ios-coder 的 Platform 层实现）
    var onPickTapped: () -> Void = {}
    /// 未授权时跳去授权页 / 系统设置
    var onGoAuthorize: () -> Void = {}
    var onNext: () -> Void = {}
    var onRetry: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                    header

                    if let errorText = data.errorText {
                        SeverityBanner(
                            level: .critical,
                            title: "读不到上次的选择",
                            message: errorText,
                            actionTitle: "重试",
                            action: onRetry
                        )
                    }

                    if data.requiresScreenTime, let hint = data.screenTimeHint {
                        SeverityBanner(
                            level: .warning,
                            title: "还差一步授权",
                            message: hint,
                            actionTitle: "去授权",
                            action: onGoAuthorize
                        )
                    }

                    selectionCard
                    privacyNote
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

    // MARK: 标题

    private var header: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            Text(data.title)
                .font(HelpeFont.title1)
                .foregroundColor(HelpeColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(data.body)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 选择摘要（加载 / 空 / 已选）

    @ViewBuilder
    private var selectionCard: some View {
        if data.isLoading {
            loadingSkeleton
        } else if data.isSelectionEmpty {
            HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
                EmptyStateView(
                    systemImage: "square.grid.2x2",
                    title: data.emptyTitle,
                    message: data.emptyMessage,
                    actionTitle: data.requiresScreenTime ? nil : data.pickButtonTitle,
                    action: { onPickTapped() }
                )
                .frame(maxWidth: .infinity)
            }
        } else {
            HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
                VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
                    HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s2) {
                        Text(data.selectionCountText)
                            .font(HelpeFont.headline)
                            .foregroundColor(HelpeColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)

                        if let lastPicked = data.lastPickedText {
                            Text(lastPicked)
                                .font(HelpeFont.caption)
                                .foregroundColor(HelpeColor.textTertiary)
                                .lineLimit(1)
                        }
                    }

                    badgeRow

                    SecondaryButton(
                        title: data.pickButtonTitle,
                        fullWidth: true,
                        action: onPickTapped
                    )
                    .disabled(data.requiresScreenTime)
                }
            }
        }
    }

    private var badgeRow: some View {
        HStack(spacing: HelpeSpacing.s2) {
            ForEach(data.badges) { badge in
                badgeView(badge)
            }

            if let overflow = data.overflowText {
                Text(overflow)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .padding(.horizontal, HelpeSpacing.s3)
                    .padding(.vertical, HelpeSpacing.s1)
                    .frame(height: 40)
                    .background(
                        Capsule(style: .continuous).fill(HelpeColor.surfaceElevated)
                    )
            }

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(badgeAccessibilityLabel)
    }

    private func badgeView(_ badge: TargetAppBadge) -> some View {
        Text(badge.initial)
            .font(HelpeFont.headline)
            .foregroundColor(HelpeColor.accent)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: 40, height: 40)
            .background(
                Circle().fill(HelpeColor.accentSubtle)
            )
    }

    private var badgeAccessibilityLabel: String {
        if data.badges.isEmpty { return data.selectionCountText }
        let names = data.badges.map { $0.aliasName }.joined(separator: "、")
        if let overflow = data.overflowText {
            return "\(data.selectionCountText)：\(names)，\(overflow)"
        }
        return "\(data.selectionCountText)：\(names)"
    }

    // MARK: 隐私说明

    private var privacyNote: some View {
        Text("只显示你设置的别名。Helpe 拿不到应用原名，也不会上传你打开过什么。")
            .font(HelpeFont.caption)
            .foregroundColor(HelpeColor.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 底部

    private var footer: some View {
        PrimaryButton(title: data.nextTitle, action: onNext)
            .disabled(!data.canContinue)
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

    // MARK: 加载骨架

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
            RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                .fill(HelpeColor.border)
                .frame(width: 120, height: 16)

            HStack(spacing: HelpeSpacing.s2) {
                ForEach(Array(0..<3), id: \.self) { _ in
                    Circle()
                        .fill(HelpeColor.border)
                        .frame(width: 40, height: 40)
                }
                Spacer(minLength: 0)
            }

            RoundedRectangle(cornerRadius: HelpeRadius.pill, style: .continuous)
                .fill(HelpeColor.border)
                .frame(height: HelpeLayout.buttonSecondaryHeight)
        }
        .padding(HelpeSpacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                .fill(HelpeColor.surface)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在读取上次的选择")
    }
}

// MARK: - Preview

struct TargetPickerView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            TargetPickerView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 已选 3 个")

            TargetPickerView(data: .previewEmpty)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 空态")

            TargetPickerView(data: .previewNeedsAuth)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 未授权")

            TargetPickerView(data: .previewOverflow)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 溢出 8 个")

            TargetPickerView(data: .previewError)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 读取失败")

            TargetPickerView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 已选 3 个")
        }
    }
}
