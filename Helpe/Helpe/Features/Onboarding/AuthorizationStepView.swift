//
//  AuthorizationStepView.swift
//  Helpe/Features/Onboarding
//
//  授权页（纯视图）。三步授权里只有「屏幕使用时间」是必需的，另外两个可降级。
//
//  ## 权重的视觉表达（这一屏最容易做歪的地方，逐条对应）
//
//  1. **结构**：必需项独占一张卡 + 独占一个 overline；可选项同处第二张卡。
//     不是「同卡不同色」——同卡就意味着同权。
//  2. **图标**：必需项 icon 底 `accentSubtle` + `accent` 前景；可选项 `surfaceElevated` + `textTertiary`。
//     深浅两套里这两个组合的对比差都在 3 档以上，肉眼一眼能分出主次。
//  3. **字重**：必需项标题 `headline`；可选项标题 `body`。同一张屏里只允许一个 headline 级的行标题。
//  4. **状态色**：必需项「去授权」是 `accent`（在推动你）；可选项「稍后」是 `textTertiary`（不催）。
//     **可选项在任何状态下都不会用 `accent` 推动、也不会用 `danger` 惩罚**——拒绝它是合理选择。
//  5. **拒绝的表达**：必需项被拒 → 行下方展开 `SeverityBanner(.critical)` + 「去系统设置」按钮，
//     并把底部主按钮**降级成描边次级样式**（主路径被堵住时不能装作没事）。
//     可选项被拒 → 行内一句 `textTertiary` caption（「少一种赚法，其他照常」），无 banner、无图标、无警告色。
//  6. **通知**：最轻。被拒只把状态文字换成「未开启」，连 caption 都可能没有（由 VM 决定是否给 `deniedNote`）。
//
//  另：拒绝态**不弹 Alert**（文档 §5.1）。Alert 会打断流程，而且无法承载「去系统设置」这条路径。
//

import SwiftUI

struct AuthorizationStepView: View {

    let data: AuthorizationStepViewData

    // 命令
    var onRowTap: (String) -> Void = { _ in }
    var onOpenSystemSettings: () -> Void = {}
    var onContinue: () -> Void = {}
    var onRetry: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                    header

                    if let errorText = data.errorText {
                        SeverityBanner(
                            level: .critical,
                            title: "授权没有完成",
                            message: errorText,
                            actionTitle: "重试",
                            action: onRetry
                        )
                    }

                    if data.isLoading {
                        loadingSkeleton
                    } else {
                        requiredSection
                        optionalSection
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

    // MARK: 标题

    private var header: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            Text(data.title)
                .font(HelpeFont.title2)
                .foregroundColor(HelpeColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(data.body)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 必需项

    private var requiredSection: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            OverlineText(text: data.requiredGroupTitle)

            card(rows: data.requiredRows)

            // 常驻解释：这一句决定用户会不会继续，所以用 callout + secondary，不用 caption + tertiary
            Text(data.requiredNoteText)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let deniedNote = data.deniedNoteText {
                SeverityBanner(
                    level: .critical,
                    title: data.deniedTitle,
                    message: deniedNote,
                    actionTitle: "去系统设置",
                    action: onOpenSystemSettings
                )
            }
        }
    }

    // MARK: 可选项

    @ViewBuilder
    private var optionalSection: some View {
        // 可选项一个都没有时不要留一张空卡 + 一个空 overline（授权页已经够吓人了）
        if !data.optionalRows.isEmpty {
            VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
                OverlineText(text: data.optionalGroupTitle)

                card(rows: data.optionalRows)

                Text(data.optionalNoteText)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 卡片

    @ViewBuilder
    private func card(rows: [AuthorizationRowViewData]) -> some View {
        if !rows.isEmpty {
            HelpeCard(padding: 0, elevation: .e1, radius: HelpeRadius.lg) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(HelpeColor.border)
                                .frame(height: 1)
                                // 与文字对齐：左内边距 + 图标直径 + 图标与文字间距
                                .padding(.leading, HelpeSpacing.s4 + 34 + HelpeSpacing.s3)
                        }
                        rowView(row)
                    }
                }
            }
        }
    }

    // MARK: 单行

    private func rowView(_ row: AuthorizationRowViewData) -> some View {
        Button {
            onRowTap(row.id)
        } label: {
            HStack(alignment: .center, spacing: HelpeSpacing.s3) {
                iconBadge(row)

                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                        titleBlock(row)
                        statusView(row)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    titleBlock(row)
                    Spacer(minLength: HelpeSpacing.s2)
                    statusView(row)
                }

                if row.isTappable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(HelpeColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, HelpeSpacing.s4)
            .padding(.vertical, HelpeSpacing.s3)
            .frame(minHeight: HelpeLayout.rowMinHeight)
            .contentShape(Rectangle())
            .opacity(row.isBusy ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .disabled(!row.isTappable)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.state.isDenied ? "会打开系统设置" : "")
    }

    private func titleBlock(_ row: AuthorizationRowViewData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(row.isRequired ? HelpeFont.headline : HelpeFont.body)
                .foregroundColor(HelpeColor.textPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Text(row.reason)
                .font(HelpeFont.caption)
                .foregroundColor(row.isRequired ? HelpeColor.textSecondary : HelpeColor.textTertiary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            // 可选项被拒时的一句话替代：不是错误，只是少了一种方式
            if let deniedNote = row.deniedNote {
                Text(deniedNote)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 34pt 圆底图标。必需项用 accent 家族，可选项用中性色——这是全屏最强的权重信号。
    private func iconBadge(_ row: AuthorizationRowViewData) -> some View {
        Image(systemName: row.iconName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(iconForeground(row))
            .frame(width: 34, height: 34)
            .background(Circle().fill(iconBackground(row)))
            .accessibilityHidden(true)
    }

    private func iconBackground(_ row: AuthorizationRowViewData) -> Color {
        switch row.state {
        case .granted:
            return HelpeColor.success.opacity(0.12)
        case .denied:
            return row.isRequired ? HelpeColor.danger.opacity(0.12) : HelpeColor.surfaceElevated
        case .notRequested:
            return row.isRequired ? HelpeColor.accentSubtle : HelpeColor.surfaceElevated
        }
    }

    private func iconForeground(_ row: AuthorizationRowViewData) -> Color {
        switch row.state {
        case .granted:
            return HelpeColor.success
        case .denied:
            return row.isRequired ? HelpeColor.danger : HelpeColor.textTertiary
        case .notRequested:
            return row.isRequired ? HelpeColor.accent : HelpeColor.textTertiary
        }
    }

    @ViewBuilder
    private func statusView(_ row: AuthorizationRowViewData) -> some View {
        HStack(spacing: HelpeSpacing.s1) {
            if row.isBusy {
                ProgressView()
                    .scaleEffect(0.7)
                    .accessibilityHidden(true)
            }

            Text(row.statusText)
                .font(HelpeFont.caption)
                .foregroundColor(statusColor(row))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 状态色：可选项永远不用 accent 催促、不用 danger 惩罚
    private func statusColor(_ row: AuthorizationRowViewData) -> Color {
        switch row.state {
        case .granted:
            return HelpeColor.success
        case .denied:
            return row.isRequired ? HelpeColor.danger : HelpeColor.textTertiary
        case .notRequested:
            return row.isRequired ? HelpeColor.accent : HelpeColor.textTertiary
        }
    }

    // MARK: 底部主按钮（必需项被拒时降级）

    private var footer: some View {
        VStack(spacing: 0) {
            Group {
                if data.primaryStyle == .quiet {
                    SecondaryButton(title: data.primaryTitle, fullWidth: true, action: onContinue)
                } else {
                    PrimaryButton(title: data.primaryTitle, action: onContinue)
                }
            }
            .disabled(!data.canContinue)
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

    // MARK: 加载骨架

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
            ForEach(0..<2, id: \.self) { groupIndex in
                VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(width: 96, height: 12)

                    VStack(spacing: 0) {
                        // 用 Array(...) 而不是 Range：ForEach 对「非常量 Range」有运行时告警
                        ForEach(Array(0..<(groupIndex == 0 ? 1 : 2)), id: \.self) { _ in
                            HStack(spacing: HelpeSpacing.s3) {
                                Circle()
                                    .fill(HelpeColor.border)
                                    .frame(width: 34, height: 34)
                                RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                                    .fill(HelpeColor.border)
                                    .frame(width: 140, height: 14)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, HelpeSpacing.s4)
                            .frame(height: 64)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                            .fill(HelpeColor.surface)
                    )
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在读取授权状态")
    }
}

// MARK: - Preview

struct AuthorizationStepView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            AuthorizationStepView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 未请求")

            AuthorizationStepView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 未请求")

            AuthorizationStepView(data: .previewDenied)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 屏幕时间被拒（主按钮降级）")

            AuthorizationStepView(data: .previewGranted)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 已授权 + 通知未开")

            AuthorizationStepView(data: .previewError)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 请求失败")

            AuthorizationStepView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 未请求")
        }
    }
}
