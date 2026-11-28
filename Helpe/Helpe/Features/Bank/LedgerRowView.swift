//
//  LedgerRowView.swift
//  Helpe/Features/Bank
//
//  单条流水行（Bank 专用，吃 `LedgerRowViewData`）。
//  与 Components.swift 里的 `LedgerRow` 视觉同源，但入参是「已格式化的展示模型」，
//  不含整数分钟与领域概念 —— ViewModel 换账本结构时这一层不用动。
//
//  规格：行高 ≥56pt；图标 34pt 圆底（tone 12% 底 + tone 前景）；
//        金额右对齐、等宽（列表纵向滚动时数字不跳）；AX 字号下金额换到第二行（不做横向挤压）。
//

import SwiftUI

struct LedgerRowView: View {

    let row: LedgerRowViewData

    @Environment(\.dynamicTypeSize) private var typeSize

    private var tint: Color { row.resolvedTone.foreground }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                accessibleLayout
            } else {
                compactLayout
            }
        }
        .frame(minHeight: HelpeLayout.rowMinHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    // MARK: 常规布局（图标 · 文案 · 金额）

    private var compactLayout: some View {
        HStack(spacing: HelpeSpacing.s3) {
            icon
            textBlock
            Spacer(minLength: HelpeSpacing.s2)
            amountText
        }
    }

    // MARK: AX 布局（图标 · 文案；金额落到右下）

    private var accessibleLayout: some View {
        HStack(alignment: .top, spacing: HelpeSpacing.s3) {
            icon
            VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                textBlock
                amountText
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, HelpeSpacing.s2)
    }

    // MARK: 零件

    private var icon: some View {
        Image(systemName: row.iconName)
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(tint)
            .frame(width: 34, height: 34)
            .background(Circle().fill(tint.opacity(0.12)))
            .accessibilityHidden(true)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(HelpeFont.headline)
                .foregroundColor(HelpeColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if !row.subtitle.isEmpty {
                Text(row.subtitle)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
        }
    }

    private var amountText: some View {
        Text(row.amountText)
            .font(HelpeFont.monoNumber)
            .foregroundColor(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var accessibilityText: String {
        let direction = row.amountIsSpend ? "支出" : "收入"
        let subtitlePart = row.subtitle.isEmpty ? "" : "，\(row.subtitle)"
        return "\(row.title)\(subtitlePart)，\(direction) \(row.amountText)"
    }
}

// MARK: - Preview

struct LedgerRowView_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 0) {
            LedgerRowView(row: LedgerRowViewData(
                id: "1",
                iconName: "shoeprints.fill",
                title: "步数兑换",
                subtitle: "今天 07:20 · 8,000 步",
                amountText: "+8 分",
                amountIsSpend: false,
                tone: .earn
            ))
            Rectangle().fill(HelpeColor.border).frame(height: 1)
            LedgerRowView(row: LedgerRowViewData(
                id: "2",
                iconName: "hourglass",
                title: "立约预支",
                subtitle: "今天 20:14 · 看朋友动态",
                amountText: "−15 分",
                amountIsSpend: true,
                tone: .spend
            ))
            Rectangle().fill(HelpeColor.border).frame(height: 1)
            LedgerRowView(row: LedgerRowViewData(
                id: "3",
                iconName: "scissors",
                title: "结转超额作废",
                subtitle: "今天 03:00 · 超过 120 分钟的部分",
                amountText: "−32 分",
                amountIsSpend: true,
                tone: .warn
            ))
        }
        .padding(.horizontal, HelpeSpacing.s5)
        .background(HelpeColor.surface)
        .previewLayout(.sizeThatFits)
        .previewDisplayName("常规")
    }
}
