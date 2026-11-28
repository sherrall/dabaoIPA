//
//  BankView.swift
//  Helpe/Features/Bank
//
//  额度银行（纯视图）：余额 56pt + 今日收支 + 同步 + 按逻辑日分组的流水。
//
//  设计要点（文档 §5.3）：
//  · 余额 **56pt**，不是 96pt —— 全 App 只允许 Dashboard 有一个大数字主角。
//  · 一个逻辑日一张卡片（03:00 切日由 VM 决定分组文本，View 只按 `dayGroupText` 切段）。
//  · 空态 / 错误态 / 加载态都必须有内容，不允许留白。
//

import SwiftUI

struct BankView: View {

    let data: BankViewData

    /// 命令（全部闭包回传，默认空实现，保证 Preview 可用）
    var onSync: () -> Void = {}
    var onRetry: () -> Void = {}
    var onRowTap: (String) -> Void = { _ in }

    @ScaledMetric(relativeTo: .largeTitle) private var balanceSize: CGFloat = 56

    private var fittedBalanceSize: CGFloat {
        min(balanceSize, 56 * HelpeLayout.displayMaxScaleFactor)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header
                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .critical,
                        title: "同步或校验未通过",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }
                balanceBlock
                todayBlock
                syncBlock
                ledgerBlock
            }
            .padding(.horizontal, HelpeSpacing.pageHorizontal)
            .padding(.top, HelpeSpacing.s6)
            .padding(.bottom, HelpeSpacing.s9)
            .frame(maxWidth: HelpeLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(HelpeColor.background.ignoresSafeArea())
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
            Text("额度银行")
                .font(HelpeFont.title1)
                .foregroundColor(HelpeColor.textPrimary)
            Text(data.balanceCaption)
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 余额（56pt，无卡片、无边框，与 Dashboard 同族但降一档）

    private var balanceBlock: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
            OverlineText(text: "当前余额")

            HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s2) {
                Text(data.balanceText)
                    .font(HelpeFont.display(size: fittedBalanceSize))
                    .foregroundColor(HelpeColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(HelpeLayout.displayMinimumScale)

                Text(data.balanceUnitText)
                    .font(HelpeFont.title3)
                    .foregroundColor(HelpeColor.textTertiary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("当前余额 \(data.balanceText) \(data.balanceUnitText)")
        }
        .padding(.top, HelpeSpacing.s1)
    }

    // MARK: 今日收支（双列，不用卡片：与余额同处一个视觉区块）

    private var todayBlock: some View {
        HStack(spacing: HelpeSpacing.s3) {
            todayCell(label: "今日收入", value: data.todayEarnText, tone: .earn)
            todayCell(label: "今日支出", value: data.todaySpendText, tone: .spend)
        }
    }

    private func todayCell(label: String, value: String, tone: HelpeTone) -> some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
            Text(label)
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
            HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s1) {
                Text(value)
                    .font(HelpeFont.display(size: 26))
                    .foregroundColor(HelpeColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("分")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }
        }
        .padding(.vertical, HelpeSpacing.s3)
        .padding(.horizontal, HelpeSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                .fill(HelpeColor.surface)
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(tone.foreground)
                .frame(width: 3)
                .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
        }
        .clipShape(RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous))
        .helpeElevation(.e1, radius: HelpeRadius.md)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value) 分钟")
    }

    // MARK: 同步

    @ViewBuilder
    private var syncBlock: some View {
        VStack(spacing: HelpeSpacing.s2) {
            if data.isLoading {
                HStack(spacing: HelpeSpacing.s2) {
                    ProgressView()
                        .tint(HelpeColor.accent)
                    Text("正在同步今日活动…")
                        .font(HelpeFont.headline)
                        .foregroundColor(HelpeColor.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: HelpeLayout.buttonHeight)
                .background(
                    Capsule(style: .continuous).fill(HelpeColor.surfaceElevated)
                )
                .overlay(
                    Capsule(style: .continuous).strokeBorder(HelpeColor.border, lineWidth: 1)
                )
                .accessibilityLabel("正在同步今日活动")
            } else {
                PrimaryButton(
                    title: "同步今日活动",
                    systemImage: "arrow.triangle.2.circlepath",
                    action: onSync
                )
                .disabled(!data.canSync)
            }

            if let updatedAt = data.updatedAtText {
                Text(updatedAt)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            } else if !data.canSync && !data.isLoading {
                Text("额度已达今日上限，或健康授权未开启")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    // MARK: 流水

    @ViewBuilder
    private var ledgerBlock: some View {
        if data.isEmpty && !data.isLoading {
            EmptyStateView(
                systemImage: "leaf",
                title: "还没有流水",
                message: "同步今天的活动，或立一次约定之后，每一笔收支都会出现在这里。"
            )
        } else if data.rows.isEmpty && data.isLoading {
            // 首屏加载：给三行占位骨架（不用红色/灰色大块，避免"闪白"）
            VStack(spacing: HelpeSpacing.s3) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                        .fill(HelpeColor.surface)
                        .frame(height: HelpeLayout.rowMinHeight)
                }
            }
            .accessibilityHidden(true)
        } else {
            VStack(alignment: .leading, spacing: HelpeSpacing.s5) {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                        if let title = section.title {
                            OverlineText(text: title)
                                .padding(.leading, HelpeSpacing.s1)
                        }
                        card(for: section)
                    }
                }
            }
        }
    }

    private func card(for section: BankSection) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                Button {
                    onRowTap(row.id)
                } label: {
                    LedgerRowView(row: row)
                }
                .buttonStyle(.plain)

                if index < section.rows.count - 1 {
                    Rectangle()
                        .fill(HelpeColor.border)
                        .frame(height: 1)
                }
            }
        }
        .padding(.horizontal, HelpeSpacing.s5)
        .background(
            RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                .fill(HelpeColor.surface)
        )
        .helpeElevation(.e1, radius: HelpeRadius.lg)
    }

    // MARK: 分组（由 dayGroupText 切段，行必须已倒序）

    private var sections: [BankSection] {
        var result: [BankSection] = []
        for row in data.rows {
            if var last = result.last, last.title == row.dayGroupText {
                last.rows.append(row)
                result[result.count - 1] = last
            } else {
                result.append(
                    BankSection(
                        id: "\(row.dayGroupText ?? "ungrouped")-\(row.id)",
                        title: row.dayGroupText,
                        rows: [row]
                    )
                )
            }
        }
        return result
    }

    private struct BankSection: Identifiable {
        let id: String
        let title: String?
        var rows: [LedgerRowViewData]
    }
}

// MARK: - 预览数据（接线时删除）

extension BankViewData {

    static let preview = BankViewData(
        balanceText: "48",
        todayEarnText: "28",
        todaySpendText: "15",
        rows: [
            LedgerRowViewData(
                id: "r4",
                iconName: "hourglass",
                title: "立约预支",
                subtitle: "今天 20:14 · 看朋友动态",
                amountText: "−15 分",
                amountIsSpend: true,
                tone: .spend,
                dayGroupText: "今天"
            ),
            LedgerRowViewData(
                id: "r3",
                iconName: "figure.run",
                title: "运动兑换",
                subtitle: "今天 07:32 · 晨跑 30 分钟",
                amountText: "+15 分",
                amountIsSpend: false,
                tone: .earn,
                dayGroupText: "今天"
            ),
            LedgerRowViewData(
                id: "r2",
                iconName: "shoeprints.fill",
                title: "步数兑换",
                subtitle: "今天 07:20 · 8,000 步",
                amountText: "+8 分",
                amountIsSpend: false,
                tone: .earn,
                dayGroupText: "今天"
            ),
            LedgerRowViewData(
                id: "r1",
                iconName: "scissors",
                title: "结转超额作废",
                subtitle: "昨天 03:00 · 超过 120 分钟的部分",
                amountText: "−32 分",
                amountIsSpend: true,
                tone: .warn,
                dayGroupText: "昨天"
            )
        ],
        updatedAtText: "21:04 已同步"
    )

    static let previewEmpty = BankViewData(
        balanceText: "20",
        todayEarnText: "20",
        todaySpendText: "0",
        rows: [],
        isEmpty: true
    )

    static let previewLoading = BankViewData(
        balanceText: "48",
        todayEarnText: "28",
        todaySpendText: "15",
        rows: [],
        isLoading: true
    )

    static let previewError = BankViewData(
        balanceText: "48",
        todayEarnText: "28",
        todaySpendText: "15",
        rows: preview.rows,
        errorText: "健康数据授权已失效，无法读取今日步数。请到「设置 › 授权状态」重新开启。",
        canSync: false
    )
}

// MARK: - Preview

struct BankView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            BankView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 默认")

            BankView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 默认")

            BankView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 默认")

            BankView(data: .previewEmpty)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 空态")
        }
    }
}
