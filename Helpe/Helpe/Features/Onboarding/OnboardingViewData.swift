//
//  OnboardingViewData.swift
//  Helpe/Features/Onboarding
//
//  引导三页的展示模型。
//
//  约定（与其它屏一致）：
//  · 值类型 + `Equatable`，只放已格式化好的展示值；
//  · 命令走闭包，全部给默认空实现，保证 `OnboardingView(data: .preview)` 能跑；
//  · **不引位图**：主视觉是几何图形（`OnboardingGlyph` 枚举），由 View 用 `Circle` / `Path` 画。
//    位图在深色/浅色两套背景上必须两套资源，且会随屏幕尺寸糊掉——几何图形没有这些问题。
//
//  为什么 glyph 是枚举而不是 `String`（SF Symbol 名）：
//  SF Symbol 在系统版本之间会改名、会缺失，缺失时 SwiftUI 静默渲染空白——引导页会变成一屏白。
//  几何图形是我们自己画的，永远不会「找不到符号」。
//

import Foundation

// MARK: - 主视觉

/// 三页各自的几何母题（对应文档 §5.1：一枚圆 + 向下的弧 / 两个同心圆 / 水平线 + 缺口的圆）。
enum OnboardingGlyph: String, Equatable, CaseIterable {
    /// p1：一枚圆 + 一条向下的弧（代价可视化）
    case coinAndArc
    /// p2：两个同心圆（中断）
    case concentricRings
    /// p3：一条水平线 + 缺口的圆（系统兜底）
    case gatedCircle
}

// MARK: - 单页

struct OnboardingPageData: Identifiable, Equatable {

    let id: String
    /// 页眉，例：「01 · 记录」
    var eyebrow: String
    /// 主标题，例：「你的时间不是免费的」
    var title: String
    /// 正文，例：「刷 10 分钟，要先走 1000 步。」
    var body: String
    var glyph: OnboardingGlyph

    init(id: String, eyebrow: String, title: String, body: String, glyph: OnboardingGlyph) {
        self.id = id
        self.eyebrow = eyebrow
        self.title = title
        self.body = body
        self.glyph = glyph
    }
}

// MARK: - 屏级数据

struct OnboardingFlowData: Equatable {

    var pages: [OnboardingPageData]
    /// 当前页（0 基）。**它是「跳转指令」而不是手势的实时值**——
    /// 手指滑动过程中的瞬时页由 View 自己的 `@State` 承担（见 OnboardingView 头注），
    /// VM 只在「上一页/下一页/回到首页」这类指令里改它。
    var currentIndex: Int
    /// 底部主按钮文案，例：「继续」/「开始」
    var primaryTitle: String
    /// 是否显示右上角「跳过」
    var showsSkip: Bool
    /// 「跳过」文案（默认「跳过」，留出改文案的余地）
    var skipTitle: String

    init(
        pages: [OnboardingPageData] = [],
        currentIndex: Int = 0,
        primaryTitle: String = "继续",
        showsSkip: Bool = true,
        skipTitle: String = "跳过"
    ) {
        self.pages = pages
        self.currentIndex = currentIndex
        self.primaryTitle = primaryTitle
        self.showsSkip = showsSkip
        self.skipTitle = skipTitle
    }

    /// 夹到合法范围（防御：VM 传了越界值时不至于让 TabView 空白）
    var safeIndex: Int {
        guard !pages.isEmpty else { return 0 }
        return min(max(currentIndex, 0), pages.count - 1)
    }

    var isEmpty: Bool { pages.isEmpty }
}

// MARK: - 预览数据（接线时删除）

extension OnboardingFlowData {

    static let preview = OnboardingFlowData(
        pages: [
            OnboardingPageData(
                id: "page.record",
                eyebrow: "01 · 记录",
                title: "你的时间不是免费的",
                body: "刷 10 分钟，要先走 1000 步。走多少、换多少，都记在账本里。",
                glyph: .coinAndArc
            ),
            OnboardingPageData(
                id: "page.pause",
                eyebrow: "02 · 中断",
                title: "打开之前，先停一下",
                body: "深呼吸六秒，写下你要做什么。这一步不阻止你，只是让你想清楚。",
                glyph: .concentricRings
            ),
            OnboardingPageData(
                id: "page.shield",
                eyebrow: "03 · 兜底",
                title: "关掉 App 也一样有效",
                body: "约定期间，系统会替你关上那几个应用。你不需要靠自制力。",
                glyph: .gatedCircle
            )
        ],
        currentIndex: 0,
        primaryTitle: "继续",
        showsSkip: true
    )

    /// 最后一页（按钮文案应是「开始」）
    static let previewLast: OnboardingFlowData = {
        var data = OnboardingFlowData.preview
        data.currentIndex = 2
        data.primaryTitle = "开始"
        return data
    }()

    /// 空态（防御：数据没加载出来）
    static let previewEmpty = OnboardingFlowData(pages: [], primaryTitle: "继续", showsSkip: false)
}
