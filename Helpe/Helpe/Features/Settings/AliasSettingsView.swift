//
//  AliasSettingsView.swift
//  Helpe/Features/Settings
//
//  应用别名管理（纯视图）。行内直接改名，不弹 sheet。
//
//  为什么用行内 `TextField` 而不是「点一行 → 弹输入框」：
//  这一屏的任务就是「把 3 个『应用 1/2/3』改成你自己认得的名字」，如果每个都要点进去、输入、再点完成，
//  三行就是六次操作。行内编辑把成本压到「点一下开始打」，改完直接走人。
//  代价是没有「放弃编辑」这个动作——但别名不是破坏性数据，改错了再改回来即可。
//
//  异常态（已移出 / Token 失效）：
//  · 整行内容降到 55% 不透明度，但**右侧动作按钮保持全对比度**——
//    把一个「可以清理」的入口也一起调暗，等于让用户找不到它。
//  · 失效行**不可改名**，只可清理：留一个对应不上任何应用的别名，只会让下次复盘更难读。
//  · Token 失效显示「未知应用」，绝不显示空白行——空白会让用户以为 App 坏了。
//

import SwiftUI

struct AliasSettingsView: View {

    let data: AliasSettingsViewData

    // 命令
    /// 改名：(rowID, 新名字)。**每次按键都会回调**，VM 自己做防抖与落库。
    var onRename: (String, String) -> Void = { _, _ in }
    /// 重置 / 清理：恢复成占位名（「应用 3」）
    var onResetAlias: (String) -> Void = { _ in }
    /// 跳到「重新选择应用」（有失效行时才有意义）
    var onEditTargets: () -> Void = {}
    var onRetry: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header

                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .critical,
                        title: "别名没能读取",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }

                content

                if !data.rows.isEmpty {
                    Text(data.footerNote)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if data.showsEditTargets || data.hasBrokenRows {
                    SecondaryButton(
                        title: data.editTargetsTitle,
                        fullWidth: true,
                        action: onEditTargets
                    )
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
                    systemImage: "character.cursor.ibeam",
                    title: data.emptyTitle,
                    message: data.emptyMessage
                )
                .frame(maxWidth: .infinity)
            }
        } else {
            HelpeCard(padding: 0, elevation: .e1, radius: HelpeRadius.lg) {
                VStack(spacing: 0) {
                    ForEach(Array(data.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(HelpeColor.border)
                                .frame(height: 1)
                                .padding(.leading, HelpeSpacing.s4 + 40 + HelpeSpacing.s3)
                        }
                        rowView(row)
                    }
                }
            }
        }
    }

    // MARK: 单行

    private func rowView(_ row: AliasRowViewData) -> some View {
        HStack(alignment: .center, spacing: HelpeSpacing.s3) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                    contentBlock(row)
                    actionButton(row)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                contentBlock(row)
                Spacer(minLength: HelpeSpacing.s2)
                actionButton(row)
            }
        }
        .padding(.horizontal, HelpeSpacing.s4)
        .padding(.vertical, HelpeSpacing.s3)
        .frame(minHeight: 64)
    }

    private func contentBlock(_ row: AliasRowViewData) -> some View {
        HStack(alignment: .center, spacing: HelpeSpacing.s3) {
            monogramBadge(row)

            VStack(alignment: .leading, spacing: 2) {
                nameField(row)

                if let note = row.expiredNote {
                    Text(note)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let usage = row.usageText {
                    Text(usage)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        // 异常态只压暗内容，右侧动作按钮不压暗（否则等于藏起了唯一的出口）
        .opacity(row.isEditable ? 1 : 0.55)
    }

    @ViewBuilder
    private func nameField(_ row: AliasRowViewData) -> some View {
        if row.isEditable {
            TextField(
                row.placeholder,
                text: Binding(
                    get: { row.currentAlias },
                    set: { onRename(row.id, $0) }
                )
            )
            .font(HelpeFont.title3)
            .foregroundColor(HelpeColor.textPrimary)
            .textFieldStyle(.plain)
            .submitLabel(.done)
            .lineLimit(1)
            .accessibilityLabel("给「\(row.placeholder)」起的名字")
        } else {
            Text(displayName(row))
                .font(HelpeFont.title3)
                .foregroundColor(HelpeColor.textTertiary)
                .lineLimit(1)
        }
    }

    private func displayName(_ row: AliasRowViewData) -> String {
        if row.isUnknown { return data.unknownTitle }
        return row.isNamed ? row.currentAlias : row.placeholder
    }

    private func monogramBadge(_ row: AliasRowViewData) -> some View {
        Text(row.monogram)
            .font(HelpeFont.headline)
            .foregroundColor(row.isNamed ? HelpeColor.accent : HelpeColor.textTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: 40, height: 40)
            .background(
                Circle().fill(row.isNamed ? HelpeColor.accentSubtle : HelpeColor.surfaceElevated)
            )
            .accessibilityHidden(true)
    }

    /// 只有「有名字可重置」或「有烂数据可清理」时才出现
    @ViewBuilder
    private func actionButton(_ row: AliasRowViewData) -> some View {
        if row.isNamed || !row.isEditable {
            Button {
                onResetAlias(row.id)
            } label: {
                Text(row.actionTitle)
                    .font(HelpeFont.caption)
                    .foregroundColor(row.isEditable ? HelpeColor.accent : HelpeColor.textSecondary)
                    .padding(.vertical, HelpeSpacing.s2)
                    .padding(.horizontal, HelpeSpacing.s3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(row.actionTitle)「\(displayName(row))」的别名")
        }
    }

    // MARK: 加载骨架

    private var loadingSkeleton: some View {
        VStack(spacing: 0) {
            ForEach(Array(0..<3), id: \.self) { _ in
                HStack(spacing: HelpeSpacing.s3) {
                    Circle()
                        .fill(HelpeColor.border)
                        .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                        RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                            .fill(HelpeColor.border)
                            .frame(width: 120, height: 14)
                        RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                            .fill(HelpeColor.border)
                            .frame(width: 88, height: 10)
                    }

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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在读取应用别名")
    }
}

// MARK: - Preview

struct AliasSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            AliasSettingsView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 三行（含未命名）")

            AliasSettingsView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 三行")

            AliasSettingsView(data: .previewBroken)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 已移出 + 未知应用")

            AliasSettingsView(data: .previewEmpty)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 空态")

            AliasSettingsView(data: .previewError)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 读取失败")

            AliasSettingsView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 三行")
        }
    }
}
