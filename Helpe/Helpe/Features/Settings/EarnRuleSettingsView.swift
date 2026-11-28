//
//  EarnRuleSettingsView.swift
//  Helpe/Features/Settings
//
//  兑换规则（纯视图）。四条规则各一张卡：开关 + 两个 Stepper（比例 / 上限）+ 今日进度。
//
//  三条刻意的选择：
//  1. **一条规则一张卡**，不是四条塞进一张。每条有「开关 + 两个可调数字 + 今日进度」四层信息，
//     塞进一张卡会让四个 Stepper 在视觉上串成一列，用户分不清哪个加号属于谁。
//  2. **Stepper 不用 Slider**：Slider 拖不准、拖动过程持续写入、VoiceOver 下几乎不可用。
//     Stepper 是原生「可调整」控件，一次一下、有确定值、AX 下能按。
//  3. **今日封顶不用警告色**：赚满上限是好事，不是异常。用 `textTertiary` 降下去就够了——
//     警告色留给「出问题了」，不能因为「进度到 100%」就亮红。
//
//  Stepper 到达边界时不置灰：`UIStepper` 没有「只禁一侧」的能力，
//  让 VM 对越界回调做 no-op 即可（数值文本不变，用户看到的是「按了没反应」，而不是一个坏掉的控件）。
//

import SwiftUI

struct EarnRuleSettingsView: View {

    let data: EarnRuleSettingsViewData

    // 命令
    /// 调比例：(ruleID, delta)。delta = ±1 表示「一档」，一档等于多少由 VM 决定。
    var onAdjustRate: (String, Int) -> Void = { _, _ in }
    /// 调上限：(ruleID, delta)
    var onAdjustCap: (String, Int) -> Void = { _, _ in }
    /// 开关某种赚法：(ruleID, 新值)
    var onToggleRule: (String, Bool) -> Void = { _, _ in }
    var onRetry: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header

                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .critical,
                        title: "规则没能读取",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }

                if !data.todaySummaryText.isEmpty {
                    Text(data.todaySummaryText)
                        .font(HelpeFont.callout)
                        .foregroundColor(HelpeColor.textSecondary)
                }

                content

                if !data.rows.isEmpty {
                    Text(data.footerNote)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
        } else if data.isEmpty || data.rows.isEmpty {
            HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
                EmptyStateView(
                    systemImage: "chart.bar.doc.horizontal",
                    title: "没有可配置的规则",
                    message: "正常情况下四种赚法都会在这里。试试重启 Helpe。"
                )
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: HelpeSpacing.s4) {
                ForEach(data.rows) { row in
                    ruleCard(row)
                }
            }
        }
    }

    // MARK: 一条规则

    private func ruleCard(_ row: EarnRuleRowViewData) -> some View {
        HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
                // 标题 + 开关（开关保持全对比度：关掉的规则也要能一眼看见怎么打开）
                HStack(spacing: HelpeSpacing.s3) {
                    iconBadge(row)
                    Text(row.title)
                        .font(HelpeFont.headline)
                        .foregroundColor(HelpeColor.textPrimary)

                    Spacer(minLength: HelpeSpacing.s2)

                    Toggle("", isOn: Binding(
                        get: { row.isEnabled },
                        set: { onToggleRule(row.id, $0) }
                    ))
                    .labelsHidden()
                    .tint(HelpeColor.accent)
                    .accessibilityLabel("启用\(row.title)兑换")
                }

                Rectangle()
                    .fill(HelpeColor.border)
                    .frame(height: 1)

                adjustLine(
                    row: row,
                    title: row.rateTitle,
                    value: row.rateText,
                    hint: row.rateHintText,
                    accessibilitySuffix: row.rateTitle,
                    adjust: { delta in onAdjustRate(row.id, delta) }
                )

                adjustLine(
                    row: row,
                    title: row.capTitle,
                    value: row.capText,
                    hint: row.capHintText,
                    accessibilitySuffix: row.capTitle,
                    adjust: { delta in onAdjustCap(row.id, delta) }
                )

                Text(row.todayText)
                    .font(HelpeFont.caption)
                    .foregroundColor(row.isCapReached ? HelpeColor.textTertiary : HelpeColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 不整卡压暗：关闭态的「降一档」由图标底色、数值颜色、Stepper 禁用各自表达。
            // 整卡 opacity 会让开关本身也变淡——而那正是用户要回来点的东西。
        }
    }

    /// 一行「标题 / 值 / Stepper」。AX 字号下值换到第二行，避免 Stepper 把句子挤成三行。
    /// `hint` 非 nil 时把一句极轻的 caption 接在值后面（「已达最高」），
    /// 用来解释「箭头还在但按了没反应」——这是 `UIStepper` 不给单侧禁用的代价。
    @ViewBuilder
    private func adjustLine(
        row: EarnRuleRowViewData,
        title: String,
        value: String,
        hint: String?,
        accessibilitySuffix: String,
        adjust: @escaping (Int) -> Void
    ) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                Text(title)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                HStack(spacing: HelpeSpacing.s2) {
                    valueText(row: row, value: value, hint: hint)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: HelpeSpacing.s2)
                    stepper(row: row, value: value, accessibilitySuffix: accessibilitySuffix, adjust: adjust)
                }
            }
        } else {
            HStack(spacing: HelpeSpacing.s3) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                    valueText(row: row, value: value, hint: hint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: HelpeSpacing.s2)

                stepper(row: row, value: value, accessibilitySuffix: accessibilitySuffix, adjust: adjust)
            }
        }
    }

    /// 值 + 可选提示。用 `Text` 拼接而不是另起一行：提示只在边界出现，
    /// 而每次都多出一行会让同一张卡的高度随状态跳动。
    private func valueText(row: EarnRuleRowViewData, value: String, hint: String?) -> Text {
        let base = Text(value)
            .font(HelpeFont.body)
            .foregroundColor(textColor(row))

        guard let hint = hint else { return base }

        return base + Text("　\(hint)")
            .font(HelpeFont.caption)
            .foregroundColor(HelpeColor.textTertiary)
    }

    private func stepper(
        row: EarnRuleRowViewData,
        value: String,
        accessibilitySuffix: String,
        adjust: @escaping (Int) -> Void
    ) -> some View {
        Stepper(
            onIncrement: { adjust(1) },
            onDecrement: { adjust(-1) }
        ) {
            EmptyView()
        }
        .labelsHidden()
        .disabled(!row.isEnabled)
        .accessibilityLabel("\(row.title)\(accessibilitySuffix)")
        .accessibilityValue(value)
    }

    private func textColor(_ row: EarnRuleRowViewData) -> Color {
        row.isEnabled ? HelpeColor.textPrimary : HelpeColor.textTertiary
    }

    private func iconBadge(_ row: EarnRuleRowViewData) -> some View {
        Image(systemName: row.iconName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(row.isEnabled ? HelpeColor.accent : HelpeColor.textTertiary)
            .frame(width: 34, height: 34)
            .background(
                Circle().fill(row.isEnabled ? HelpeColor.accentSubtle : HelpeColor.surfaceElevated)
            )
            .accessibilityHidden(true)
    }

    // MARK: 加载骨架

    private var loadingSkeleton: some View {
        VStack(spacing: HelpeSpacing.s4) {
            ForEach(Array(0..<3), id: \.self) { _ in
                VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
                    HStack(spacing: HelpeSpacing.s3) {
                        Circle()
                            .fill(HelpeColor.border)
                            .frame(width: 34, height: 34)
                        RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                            .fill(HelpeColor.border)
                            .frame(width: 72, height: 14)
                        Spacer(minLength: 0)
                    }

                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(height: 12)

                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(width: 160, height: 12)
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
        .accessibilityLabel("正在读取兑换规则")
    }
}

// MARK: - Preview

struct EarnRuleSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            EarnRuleSettingsView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 四条规则")

            EarnRuleSettingsView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 四条规则")

            EarnRuleSettingsView(data: .previewEmpty)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 空态")

            EarnRuleSettingsView(data: .previewError)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 读取失败")

            EarnRuleSettingsView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 四条规则")
        }
    }
}
