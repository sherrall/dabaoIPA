//
//  PrivacyView.swift
//  Helpe/Features/Settings
//
//  隐私说明（纯视图）。信任页，不是法律页。
//
//  排版顺序是刻意的，不要为了「更像隐私条款」把它调回去：
//
//  1. **标题 + 一句定位**（「完整答案，不是法律条款」）；
//  2. **三问三答**——第一屏就回答「能不能看到我打开什么」「数据在哪」「删了真没了吗」。
//     绝大多数隐私页把结论埋在第四屏之后，读者读不到就默认你在藏东西；
//  3. **三个技术事实**——包括 TrollStore 伪签名的代价（用 `textSecondary` + 图标，
//     **不用警告色**：这是「将来可能发生的事实」，不是「当下已经出的故障」，
//     把将来的事实染成当下的故障，就是制造焦虑）；
//  4. **数据归属**——导出/导入备份。读完「数据只属于你、删了就没了」之后，
//     下一句必须是「那怎么带走它」，否则前面那段话等于只说了一半。
//
//  为什么这里只有一个主按钮：导出是「保护数据」的动作（唯一的数据保险），
//  导入是「恢复数据」的动作（低频、且通常意味着已经出事了）。
//  两者都做成次级样式会让这一页没有落点，都做成主按钮又等于没说哪个更重要。
//

import SwiftUI

struct PrivacyView: View {

    let data: PrivacyViewData

    // 命令
    var onExport: () -> Void = {}
    var onImport: () -> Void = {}
    var onRetry: () -> Void = {}

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header

                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .info,
                        title: "有一项读不到",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }

                if data.isLoading {
                    loadingSkeleton
                } else {
                    qaCard
                    factsSection
                    dataSection
                }

                Text(data.footerText)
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

            Text(data.subtitle)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 三问三答（先给结论）

    private var qaCard: some View {
        HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
            VStack(spacing: 0) {
                ForEach(Array(data.qaItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Rectangle()
                            .fill(HelpeColor.border)
                            .frame(height: 1)
                    }
                    qaBlock(item)
                }
            }
        }
    }

    private func qaBlock(_ item: PrivacyQAViewData) -> some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
            Text(item.question)
                .font(HelpeFont.headline)
                .foregroundColor(HelpeColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(item.answer)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, HelpeSpacing.s4)
        .accessibilityElement(children: .combine)
    }

    // MARK: 三个技术事实

    private var factsSection: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
            OverlineText(text: data.factsTitle)

            VStack(alignment: .leading, spacing: HelpeSpacing.s5) {
                ForEach(data.facts) { fact in
                    HStack(alignment: .top, spacing: HelpeSpacing.s3) {
                        Image(systemName: fact.iconName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(HelpeColor.textTertiary)
                            .frame(width: 22, height: 22)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                            Text(fact.title)
                                .font(HelpeFont.headline)
                                .foregroundColor(HelpeColor.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(fact.body)
                                .font(HelpeFont.callout)
                                .foregroundColor(HelpeColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: 数据归属（F8 备份入口）

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            OverlineText(text: data.dataSectionTitle)

            HelpeCard(padding: HelpeSpacing.s5, elevation: .e1, radius: HelpeRadius.lg) {
                VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
                    if let lastExported = data.lastExportedText {
                        Text(lastExported)
                            .font(HelpeFont.caption)
                            .foregroundColor(HelpeColor.textTertiary)
                    }

                    if let hint = data.neverExportedHint {
                        HStack(alignment: .top, spacing: HelpeSpacing.s2) {
                            Image(systemName: "tray.and.arrow.up")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(HelpeColor.textTertiary)
                                .frame(width: 18, height: 18)
                                .accessibilityHidden(true)

                            Text(hint)
                                .font(HelpeFont.callout)
                                .foregroundColor(HelpeColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }

                    VStack(spacing: HelpeSpacing.s3) {
                        PrimaryButton(title: data.exportTitle, action: onExport)
                        SecondaryButton(title: data.importTitle, fullWidth: true, action: onImport)
                    }

                    Text(data.dataNote)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: 加载骨架

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
            ForEach(Array(0..<3), id: \.self) { _ in
                VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(width: 180, height: 14)
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(height: 10)
                    RoundedRectangle(cornerRadius: HelpeRadius.sm, style: .continuous)
                        .fill(HelpeColor.border)
                        .frame(width: 220, height: 10)
                }
            }
        }
        .padding(HelpeSpacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                .fill(HelpeColor.surface)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载隐私说明")
    }
}

// MARK: - Preview

struct PrivacyView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            PrivacyView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 已导出过")

            PrivacyView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 已导出过")

            PrivacyView(data: .previewNeverExported)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 从未导出")

            PrivacyView(data: .previewError)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 一项读不到")

            PrivacyView(data: .previewNeverExported)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 从未导出")
        }
    }
}
