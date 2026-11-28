//
//  SettingsView.swift
//  Helpe/Features/Settings
//
//  设置（纯视图）。分组卡片 + 通用行模型，行高 56，组间 24。
//
//  设计要点（文档 §5.8）：
//  · 卡片 **radius lg（20）**，行与行之间 1px `border` 分隔线（不用 `Divider()`：它在 iOS 16 上
//    叠 `.overlay` 改色不可靠，直接画 `Rectangle` 稳）。
//  · 行标题 `headline`，右侧值 `caption` + `textTertiary`；chevron 只在「还能往里走」的行出现。
//  · **破坏性项只用 danger 文字、不加底色**：抹除数据不该是最显眼的按钮，但也不能藏起来。
//    点击后走 `.confirmationDialog`（系统 alert 样式），不做自定义弹层——破坏性操作越「土」越好。
//  · AX 字号下「标题 / 值」改上下两行（文档 §9 三处布局切换之一），开关行交给系统 `Toggle` 自行换行。
//
//  为什么用 `Toggle` 而不是自己画开关：系统开关自带无障碍（VoiceOver 会读出「开关，开/关」、
//  支持双击切换、支持 Switch Control 扫描）。自绘开关要自己补齐这些，收益为零。
//  代价是 `get` 读到的是**本帧快照**——VM 必须把新值写回 ViewData 并重新下发，
//  否则开关会在下一次重绘时弹回原状（见交付说明「接线最容易搞错的点」第 2 条）。
//

import SwiftUI

struct SettingsView: View {

    let data: SettingsViewData

    // 命令（全部闭包回传，默认空实现，保证 Preview 可用）
    /// 点击非破坏性行（navigation / action）
    var onTapRow: (String) -> Void = { _ in }
    /// 切换开关：(rowID, 新值)
    var onToggleRow: (String, Bool) -> Void = { _, _ in }
    /// 错误态重试
    var onRetry: () -> Void = {}

    /// 待二次确认的破坏性行。**只存行本身**，不存 id：
    /// 确认框要显示「确定要抹除全部数据吗？」，从行里取标题比从 id 反查稳。
    @State private var pendingDestructiveRow: SettingsRowViewData?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header

                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .critical,
                        title: "设置没能读取",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }

                content
                footerNote
            }
            .padding(.horizontal, HelpeSpacing.pageHorizontal)
            .padding(.top, HelpeSpacing.s6)
            .padding(.bottom, HelpeSpacing.s9)
            .frame(maxWidth: HelpeLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(HelpeColor.background.ignoresSafeArea())
        .confirmationDialog(
            eraseDialogTitle,
            isPresented: isShowingEraseDialog,
            titleVisibility: .visible
        ) {
            Button("抹除全部数据", role: .destructive) {
                if let row = pendingDestructiveRow {
                    onTapRow(row.id)
                }
                pendingDestructiveRow = nil
            }
            Button("取消", role: .cancel) {
                pendingDestructiveRow = nil
            }
        } message: {
            Text(pendingDestructiveRow?.confirmationText ?? data.eraseConfirmationText)
        }
    }

    // MARK: 顶部

    private var header: some View {
        Text("设置")
            .font(HelpeFont.title1)
            .foregroundColor(HelpeColor.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 主体（加载 / 空 / 正常）

    @ViewBuilder
    private var content: some View {
        if data.isLoading {
            loadingSkeleton
        } else if data.isEmpty || data.groups.isEmpty {
            EmptyStateView(
                systemImage: "gearshape",
                title: "没有可显示的设置",
                message: "试试重新打开 Helpe。如果一直这样，先导出备份再重新导入。"
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, HelpeSpacing.s10)
        } else {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                ForEach(data.groups) { group in
                    groupView(group)
                }
            }
        }
    }

    // MARK: 分组卡片

    private func groupView(_ group: SettingsGroupViewData) -> some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            OverlineText(text: group.title)

            HelpeCard(padding: 0, elevation: .e1, radius: HelpeRadius.lg) {
                VStack(spacing: 0) {
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            separator
                        }
                        rowView(row)
                    }
                }
            }

            if let footer = group.footerText {
                Text(footer)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, HelpeSpacing.s1)
            }
        }
    }

    /// 1px 分隔线。**不从卡片最左端起画**：与行内文字对齐（缩进 16），
    /// 这是 iOS 列表的既有范式，不给用户「这两行是不是同一个东西」的疑惑。
    private var separator: some View {
        Rectangle()
            .fill(HelpeColor.border)
            .frame(height: 1)
            .padding(.leading, HelpeSpacing.s4)
    }

    // MARK: 单行

    @ViewBuilder
    private func rowView(_ row: SettingsRowViewData) -> some View {
        switch row.style {
        case .toggle:
            toggleRow(row)
        case .navigation, .action, .destructive:
            tapRow(row)
        }
    }

    private func toggleRow(_ row: SettingsRowViewData) -> some View {
        Toggle(
            isOn: Binding(
                get: { row.isOn },
                set: { onToggleRow(row.id, $0) }
            )
        ) {
            titleBlock(row)
        }
        .toggleStyle(.switch)
        .tint(HelpeColor.accent)
        .disabled(!row.isEnabled)
        .padding(.horizontal, HelpeSpacing.s4)
        .padding(.vertical, HelpeSpacing.s3)
        .frame(minHeight: HelpeLayout.rowMinHeight)
    }

    private func tapRow(_ row: SettingsRowViewData) -> some View {
        Button {
            handleTap(row)
        } label: {
            HStack(spacing: HelpeSpacing.s3) {
                if typeSize.isAccessibilitySize {
                    // AX：值换到标题下一行，避免「标准（呼吸 + 提问）」把标题挤成两行
                    VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                        titleBlock(row)
                        if let value = row.valueText {
                            valueText(value)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    titleBlock(row)
                    Spacer(minLength: HelpeSpacing.s2)
                    if let value = row.valueText {
                        valueText(value)
                    }
                }

                if row.showsChevron {
                    chevron
                }
            }
            .padding(.horizontal, HelpeSpacing.s4)
            .padding(.vertical, HelpeSpacing.s3)
            .frame(minHeight: HelpeLayout.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!row.isEnabled)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.isDestructive ? "需要再次确认" : "")
    }

    private func titleBlock(_ row: SettingsRowViewData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(HelpeFont.headline)
                .foregroundColor(titleColor(row))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle = row.subtitle {
                Text(subtitle)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func titleColor(_ row: SettingsRowViewData) -> Color {
        if !row.isEnabled {
            return HelpeColor.textTertiary
        }
        return row.isDestructive ? HelpeColor.danger : HelpeColor.textPrimary
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .font(HelpeFont.caption)
            .foregroundColor(HelpeColor.textTertiary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(HelpeColor.textTertiary)
            .accessibilityHidden(true)
    }

    // MARK: 破坏性确认

    private func handleTap(_ row: SettingsRowViewData) {
        if row.isDestructive {
            pendingDestructiveRow = row
        } else {
            onTapRow(row.id)
        }
    }

    private var isShowingEraseDialog: Binding<Bool> {
        Binding(
            get: { pendingDestructiveRow != nil },
            set: { newValue in
                if !newValue {
                    pendingDestructiveRow = nil
                }
            }
        )
    }

    private var eraseDialogTitle: String {
        guard let row = pendingDestructiveRow else { return "确认操作" }
        return "确定要\(row.title)吗？"
    }

    // MARK: 加载骨架

    /// 骨架屏用 `border` 而不是 `surfaceElevated`：后者在浅色下与卡片底几乎同色，会「空屏」。
    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
                    skeletonBar(width: 64, height: 12)

                    VStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { _ in
                            HStack {
                                skeletonBar(width: 128, height: 14)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, HelpeSpacing.s4)
                            .frame(height: HelpeLayout.rowMinHeight)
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
        .accessibilityLabel("正在读取设置")
    }

    private func skeletonBar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
            .fill(HelpeColor.border)
            .frame(width: width, height: height)
    }

    // MARK: 底部说明

    private var footerNote: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
            if !data.appVersionText.isEmpty {
                Text(data.appVersionText)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }
            Text(data.footnote)
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, HelpeSpacing.s2)
    }
}

// MARK: - Preview

struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            SettingsView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 默认")

            SettingsView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 默认")

            SettingsView(data: .previewError)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 读取失败")

            SettingsView(data: .previewLoading)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 加载中")

            SettingsView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 默认")
        }
    }
}
