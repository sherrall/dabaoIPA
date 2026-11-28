//
//  OnboardingView.swift
//  Helpe/Features/Onboarding
//
//  引导三页（纯视图）。`TabView` 横滑 + 自绘页脚（圆点指示器 + 主按钮 + 右上「跳过」）。
//
//  设计要点（文档 §5.1）：
//  · 顶部 `s8` 留白；主视觉占屏高约一半，用 `Circle` / `Path` 画的几何图形，**不引位图**；
//  · 页码是 4pt 圆点，当前页拉成 16×4 胶囊（accent）——拉长而不是放大，
//    因为「变宽」比「变大」更安静，不会把视线从标题上拽走；
//  · 引导页**无自动播放、无定时切换**（文档 §6.2 第 6 条）：用户不动，画面就不动；
//  · 无位置指示以外的动效，只有页码胶囊的宽高过渡（`easeInOut 0.32`）。
//
//  关于 `index` 的双份状态（这是一个刻意的例外，必须理解再改）：
//  `TabView(selection:)` 的翻页由**手势**驱动，手势过程中的瞬时页只有 View 自己知道。
//  如果把它塞进 VM，每次滑动都要往返一次、手指推进会卡顿。因此：
//  · **View 拥有 `@State index`**：手势的实时真相；
//  · **VM 的 `currentIndex` 是跳转指令**：`onChange` 时同步下来（用户点「跳过」「上一步」或流程重置）；
//  · 两者通过 `onIndexChange` 单向回传，不会互相追着改（回传值等于 VM 现值时 `onChange` 不触发）。
//  这跟 `PactRunningView` 的 `endAt` 锚点是同一个思路：**连续量放在 View，离散指令放在 VM**。
//

import SwiftUI

struct OnboardingView: View {

    let data: OnboardingFlowData

    // 命令
    var onNext: () -> Void = {}
    var onSkip: () -> Void = {}
    var onFinish: () -> Void = {}
    /// 已翻到第几页（手势驱动）。VM 只要实现 `onNext` 或 `onIndexChange` 之一即可。
    var onIndexChange: (Int) -> Void = { _ in }

    @State private var index: Int = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isLastPage: Bool {
        !data.pages.isEmpty && index >= data.pages.count - 1
    }

    var body: some View {
        Group {
            if data.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .background(HelpeColor.background.ignoresSafeArea())
        .onAppear {
            index = data.safeIndex
        }
        .onChange(of: data.currentIndex) { newValue in
            guard newValue != index, newValue >= 0, newValue < data.pages.count else { return }
            index = newValue
        }
    }

    // MARK: 主体

    private var content: some View {
        VStack(spacing: 0) {
            topBar

            TabView(selection: pageSelection) {
                ForEach(Array(data.pages.enumerated()), id: \.element.id) { offset, page in
                    pageBody(page)
                        .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            indicator
            footer
        }
    }

    private var pageSelection: Binding<Int> {
        Binding(
            get: { index },
            set: { newValue in
                guard newValue != index else { return }
                index = newValue
                onIndexChange(newValue)
            }
        )
    }

    // MARK: 顶部（跳过）

    private var topBar: some View {
        HStack {
            Spacer(minLength: 0)

            if data.showsSkip {
                TextButton(title: data.skipTitle, action: onSkip)
                    .accessibilityLabel("跳过引导")
            }
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .padding(.top, HelpeSpacing.s3)
        // 即使不显示「跳过」也占住高度：翻页时标题不能上下跳
        .frame(height: 44)
    }

    // MARK: 单页

    /// AX 字号下正文可能吃掉主视觉的空间，此时让整页可滚动；常规字号保持文档的固定 55% 构图。
    @ViewBuilder
    private func pageBody(_ page: OnboardingPageData) -> some View {
        if typeSize.isAccessibilitySize {
            ScrollView(.vertical, showsIndicators: false) {
                pageView(page)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        } else {
            pageView(page)
        }
    }

    private func pageView(_ page: OnboardingPageData) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: HelpeSpacing.s6)

            glyphView(page.glyph)
                .frame(maxWidth: .infinity)
                .layoutPriority(1)

            Spacer(minLength: HelpeSpacing.s7)

            textBlock(page)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: HelpeSpacing.s6)
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .frame(maxWidth: .infinity, maxHeight: pageMaxHeight)
    }

    /// 常规字号下撑满（文档的固定构图）；AX 字号交给外层 `ScrollView` 自然生长
    private var pageMaxHeight: CGFloat? {
        typeSize.isAccessibilitySize ? nil : .infinity
    }

    private func textBlock(_ page: OnboardingPageData) -> some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            OverlineText(text: page.eyebrow)

            Text(page.title)
                .font(HelpeFont.title1)
                .foregroundColor(HelpeColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(page.body)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .lineSpacing(HelpeSpacing.s1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 页码

    private var indicator: some View {
        HStack(spacing: HelpeSpacing.s2) {
            ForEach(data.pages.indices, id: \.self) { pageIndex in
                Capsule(style: .continuous)
                    .fill(pageIndex == index ? HelpeColor.accent : HelpeColor.border)
                    .frame(width: pageIndex == index ? 16 : 4, height: 4)
                    .animation(HelpeMotion.easeBoth, value: index)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, HelpeSpacing.s5)
        .padding(.bottom, HelpeSpacing.s2)
        .accessibilityHidden(true)
    }

    // MARK: 底部主按钮

    private var footer: some View {
        PrimaryButton(title: data.primaryTitle) {
            advance()
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .padding(.top, HelpeSpacing.s3)
        .padding(.bottom, HelpeSpacing.s6)
    }

    private func advance() {
        guard !isLastPage else {
            onFinish()
            return
        }
        let next = min(index + 1, data.pages.count - 1)
        if next != index {
            index = next
            onIndexChange(next)
        }
        onNext()
    }

    // MARK: 空态（防御：pages 为空）

    private var emptyState: some View {
        VStack {
            Spacer(minLength: HelpeSpacing.s10)

            EmptyStateView(
                systemImage: "circle.dashed",
                title: "引导内容没能加载",
                message: "重新打开 Helpe 试试。你也可以直接跳过，之后再从设置里看说明。",
                actionTitle: data.showsSkip ? data.skipTitle : nil,
                action: { onSkip() }
            )

            Spacer(minLength: HelpeSpacing.s10)
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
    }

    // MARK: 主视觉（几何图形，无位图）

    private func glyphView(_ glyph: OnboardingGlyph) -> some View {
        ZStack {
            switch glyph {
            case .coinAndArc:
                coinAndArc
            case .concentricRings:
                concentricRings
            case .gatedCircle:
                gatedCircle
            }
        }
        .frame(width: 220, height: 220)
        .accessibilityHidden(true)
    }

    /// p1：一枚圆（时间）+ 一条向下的弧（代价）
    private var coinAndArc: some View {
        ZStack {
            Circle()
                .fill(HelpeColor.accent.opacity(0.10))
                .frame(width: 116, height: 116)

            Circle()
                .stroke(HelpeColor.border, lineWidth: 1)
                .frame(width: 116, height: 116)

            Circle()
                .fill(HelpeColor.accent)
                .frame(width: 12, height: 12)

            // 向下的弧：从右侧起、落到下方，画「付出去的那一段」
            Circle()
                .trim(from: 0.58, to: 0.92)
                .stroke(
                    HelpeColor.borderStrong,
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(180))
                .frame(width: 188, height: 188)
        }
    }

    /// p2：两个同心圆（向外扩的中断）
    private var concentricRings: some View {
        ZStack {
            Circle()
                .stroke(HelpeColor.border, lineWidth: 1)
                .frame(width: 176, height: 176)

            Circle()
                .stroke(HelpeColor.accent, lineWidth: 1.5)
                .frame(width: 104, height: 104)

            Circle()
                .fill(HelpeColor.accent)
                .frame(width: 8, height: 8)
        }
    }

    /// p3：缺口的圆 + 一条水平线（系统替你合上了一段）
    private var gatedCircle: some View {
        ZStack {
            Circle()
                .trim(from: 0.06, to: 0.94)
                .stroke(
                    HelpeColor.accent,
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(90))
                .frame(width: 148, height: 148)

            Rectangle()
                .fill(HelpeColor.borderStrong)
                .frame(width: 168, height: 1)

            Circle()
                .fill(HelpeColor.accent)
                .frame(width: 8, height: 8)
                .offset(x: 84, y: 0)
        }
    }
}

// MARK: - Preview

struct OnboardingView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            OnboardingView(data: .preview)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 第 1 页")

            OnboardingView(data: .preview)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 第 1 页")

            OnboardingView(data: .previewLast)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 第 3 页（开始）")

            OnboardingView(data: .preview)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.dark)
                .previewDisplayName("AX3 · 第 1 页")

            OnboardingView(data: .previewEmpty)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 空态")
        }
    }
}
