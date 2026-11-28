//
//  DesignSystem.swift
//  Helpe
//
//  视觉设计令牌（Phase 1.5）—— 颜色 / 字体 / 间距 / 圆角 / 阴影 / 动效
//  设计母题：静水与呼吸的圆（Still Water & The Breathing Circle）
//
//  硬约束：iOS 16.0+，不使用任何 iOS 17+ API，无强制解包。
//  唯一真相源：本文件是唯一允许出现 HEX 字面量的地方。视图与组件禁止写死颜色/字号/间距。
//

import SwiftUI
import UIKit

// MARK: - 0. HEX 构造扩展

extension Color {

    /// 用 `0xRRGGBB` 构造 sRGB 颜色。默认不透明。
    /// - Parameters:
    ///   - hex: 例如 `0x0A0E12`
    ///   - opacity: 0...1
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: max(0, min(1, opacity)))
    }

    /// 用 `"#0A0E12"` / `"0A0E12"` 构造颜色；格式非法返回 `nil`（不崩溃、不兜底成黑色）。
    init?(hexString: String, opacity: Double = 1) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        self.init(hex: value, opacity: opacity)
    }
}

// 注意：`UIColor(helpeHex:)` **不在本文件**，在 `Shared/Platform/ShieldTheme.swift`。
// 原因：ShieldConfigExtension 拿不到本文件（app-only），但必须用同一批 HEX。
// 依赖方向单向：本文件 → Shared，禁止 Shared → 本文件。

// MARK: - 1. 颜色令牌

/// 语义色分层。全部为**动态色**（Light / Dark 双套），通过 `UIColor(dynamicProvider:)` 解析。
///
/// 为什么选 `UIColor(dynamicProvider:)` 而不是 `@Environment(\.colorScheme)` 分支：
/// 1. `Canvas` / `TimelineView` 的绘制闭包拿不到 `@Environment`，呼吸圆必须靠 UIColor 在绘制时按 trait 解析；
/// 2. `ShieldConfiguration` 扩展是 UIKit，直接吃 `UIColor`，两处共用同一份 HEX，切换外观不需要两套常量；
/// 3. 视图层不需要为每个色值单独注入环境，`Color` 与 `UIColor` 都能用，少一层出错点。
enum HelpeColor {

    /// 动态色构造器。
    private static func dyn(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(helpeHex: dark, alpha: alpha)
                : UIColor(helpeHex: light, alpha: alpha)
        })
    }

    // ── 背景层 ──────────────────────────────────────────────
    /// 页面底色。Light 为微绿灰白（晨雾），Dark 为深墨蓝黑（夜水）。
    static let background = dyn(0xF6F8F7, 0x0A0E12)
    /// 卡片 / 分组底色。
    static let surface = dyn(0xFFFFFF, 0x121821)
    /// 抬升面（Sheet、浮层、选中项、按钮底）。
    static let surfaceElevated = dyn(0xFFFFFF, 0x1A222D)
    /// 装饰性分隔线 / 卡片描边（对比度 1.25~1.42，仅用于视觉分层，不承担信息）。
    static let border = dyn(0xE2E7E5, 0x2A3442)
    /// 需要被看见的描边（输入框、可交互控件边界）：对比度 ≥3:1。
    static let borderStrong = dyn(0x7E8A87, 0x5E6A77)

    // ── 文本层 ──────────────────────────────────────────────
    /// 正文 / 主数字。Light 18.27:1 于 surface；Dark 15.85:1 于 surface。
    static let textPrimary = dyn(0x101617, 0xEEF2F7)
    /// 次要说明。Light 6.74:1；Dark 8.08:1。
    static let textSecondary = dyn(0x525E5C, 0xA3B0BF)
    /// 第三层：时间戳、单位、辅助标签。Light 4.97:1；Dark 4.87:1（均 ≥4.5:1，可承载小字）。
    static let textTertiary = dyn(0x68726F, 0x848F9B)

    // ── 品牌强调 ────────────────────────────────────────────
    /// 主强调色「湖水青」。Light 5.07:1 于白；Dark 10.09:1 于 surface。
    static let accent = dyn(0x0B7C72, 0x5AD6C8)
    /// 强调色深阶（渐变第二停靠点）。Light 7.54:1；Dark 5.66:1。两停靠点均独立达标。
    static let accentDeep = dyn(0x095F57, 0x2E9A8F)
    /// 强调色填充之上的文字。Light 白 5.07:1；Dark 墨青 9.37:1。
    static let onAccent = dyn(0xFFFFFF, 0x062320)
    /// 强调色的极淡底（图标底、选中行底）。
    static let accentSubtle = dyn(0xE2F1EF, 0x16302D)

    // ── 语义状态 ────────────────────────────────────────────
    /// 收入 / 达成。Light 5.35:1；Dark 8.85:1。
    static let success = dyn(0x177A4B, 0x57CC8E)
    /// 降级提示 / 粒度警告。Light 5.97:1；Dark 9.38:1。
    static let warning = dyn(0x8A5910, 0xE6B45E)
    /// 超额 / 失败 / 危险操作。Light 5.93:1；Dark 6.57:1。
    static let danger = dyn(0xB23A2F, 0xF2796F)

    // ── 屏蔽（Shield 扩展专用）──────────────────────────────
    // 值来自 `Shared/Platform/ShieldTheme.swift` 的双套调色板，**不在这里重复写 HEX**。
    /// Shield 页面底色：比 App 背景更沉一档，让「门是关着的」这件事在视觉上成立。
    static let shieldBackground = dyn(ShieldTheme.light.backgroundHex, ShieldTheme.dark.backgroundHex)
    /// Shield 页标题与主按钮底色。Light 4.62:1 于 shield 底；Dark 12.28:1。
    static let shieldTint = dyn(ShieldTheme.light.primaryButtonFillHex, ShieldTheme.dark.primaryButtonFillHex)

    // ── 特殊用途 ────────────────────────────────────────────
    /// 大数字背后的径向光晕（透明—淡青），仅 Dark 需要；Light 使用更淡的同色。
    static func balanceGlow(_ opacity: Double = 1) -> Color {
        dyn(0x0B7C72, 0x5AD6C8, alpha: CGFloat(0.06 * opacity))
    }
    /// 模态遮罩。
    static let scrim = Color(hex: 0x000000, opacity: 0.45)
}

// MARK: - 2. 字体层级

/// 字体层级。
///
/// 设计决定：
/// - **正文与标题使用系统默认字形（SF Pro）**，不用 `.serif`。理由：serif 在中文里没有对应字重家族，
///   中英混排会跳字；本产品需要「安静」而不是「文艺」。
/// - **所有数字使用 `.rounded` 字形 + `monospacedDigit()`**。理由：圆体数字去掉「财务报表」的锐利感，
///   等宽数字保证倒计时/余额变化时不抖动（iOS 16 无 `.contentTransition(.numericText())`，抖动是必然的，只能从字形根治）。
/// - 全部走 `Font.TextStyle` 或 `@ScaledMetric`，保证 Dynamic Type 与 AX 字号可放大。
enum HelpeFont {

    // display 不在此定义为固定值：余额数字需要 @ScaledMetric + 上限裁剪，
    // 由 `BalanceDisplay` 内部用 `HelpeFont.display(size:)` 计算，见 Components.swift。
    /// 大数字（余额 / 倒计时）。weight `.light` 在 ≥64pt 时笔画仍清晰，且比 `.bold` 更「呼吸」。
    static func display(size: CGFloat) -> Font {
        Font.system(size: size, weight: .light, design: .rounded).monospacedDigit()
    }

    /// 34pt semibold —— 页面大标题（复盘页月份、引导页主标题）。
    static let title1 = Font.system(.largeTitle, design: .default, weight: .semibold)
    /// 22pt semibold —— 分区标题、Sheet 标题。
    static let title2 = Font.system(.title2, design: .default, weight: .semibold)
    /// 20pt medium —— 卡片内标题、立约目的文本。
    static let title3 = Font.system(.title3, design: .default, weight: .medium)
    /// 17pt semibold —— 列表行主文本、按钮文字。
    static let headline = Font.system(.headline, design: .default, weight: .semibold)
    /// 17pt regular —— 长文、说明段落、输入框。
    static let body = Font.system(.body, design: .default, weight: .regular)
    /// 16pt regular —— 次级说明、卡片副文案。
    static let callout = Font.system(.callout, design: .default, weight: .regular)
    /// 12pt medium —— 元信息（时间戳、单位、图标旁小字）。
    static let caption = Font.system(.caption, design: .default, weight: .medium)
    /// 11pt semibold + 字距 0.8 + 全大写 —— 分区小标签（「剩余额度」「今日收支」）。
    static let overline = Font.system(.caption2, design: .default, weight: .semibold)
    /// 行内数字（列表金额、统计值）：rounded + 等宽。
    static let monoNumber = Font.system(.callout, design: .rounded, weight: .medium).monospacedDigit()
    /// 徽章 / 胶囊内数字。
    static let monoNumberSmall = Font.system(.footnote, design: .rounded, weight: .semibold).monospacedDigit()
}

extension View {

    /// 分区小标签：全大写 + 第三层色。用于 `overline` 字体。
    ///
    /// 注意：字距 0.8 用 `Text.tracking(_:)`（iOS 13+）在 `OverlineText` 里设置，
    /// 不用 `View.tracking`（iOS 16.0 边界上存在可用性风险，宁可不碰）。
    func helpeOverline() -> some View {
        self
            .font(HelpeFont.overline)
            .textCase(.uppercase)
            .foregroundColor(HelpeColor.textTertiary)
    }
}

// MARK: - 3. 间距（4pt 网格）

/// 4pt 基准网格，12 级。所有 padding / spacing 只能从这 12 个值里取。
enum HelpeSpacing {
    /// 4 —— 图标与文字的最小缝
    static let s1: CGFloat = 4
    /// 8 —— 行内元素间距
    static let s2: CGFloat = 8
    /// 12 —— 紧凑行间、胶囊内边距
    static let s3: CGFloat = 12
    /// 16 —— **页面左右安全边距（手机竖屏标准）**
    static let s4: CGFloat = 16
    /// 20 —— 卡片内边距
    static let s5: CGFloat = 20
    /// 24 —— 卡片之间、区块之间
    static let s6: CGFloat = 24
    /// 32 —— 大区块之间
    static let s7: CGFloat = 32
    /// 40 —— 页面顶部留白
    static let s8: CGFloat = 40
    /// 48 —— 呼吸留白（大数字上下）
    static let s9: CGFloat = 48
    /// 64 —— 首屏主视觉留白
    static let s10: CGFloat = 64
    /// 80 —— 引导页
    static let s11: CGFloat = 80
    /// 96 —— 引导页主视觉
    static let s12: CGFloat = 96

    /// 页面水平边距（唯一入口，别在视图里写 16）。
    static let pageHorizontal = s4
    /// 页面顶部边距。
    static let pageTop = s8
}

// MARK: - 4. 圆角

/// 圆角令牌。全部使用 `.continuous`（超椭圆），iOS 原生观感；`.circular` 会显得「方」。
enum HelpeRadius {
    /// 8 —— 小控件、标签
    static let sm: CGFloat = 8
    /// 14 —— 输入框、行内卡片
    static let md: CGFloat = 14
    /// 20 —— 标准卡片
    static let lg: CGFloat = 20
    /// 28 —— 大卡片 / Sheet 顶部
    static let xl: CGFloat = 28
    /// 999 —— 胶囊（按钮、StatPill、Badge）
    static let pill: CGFloat = 999
}

// MARK: - 5. 高度（elevation）

/// 层级阴影。**Dark 下阴影几乎无效（背景 L≈0.008，黑影叠加不可见）**，
/// 因此 Dark 改用「1px 描边 + 顶部白色高光渐变」表达层级，Light 才用真实阴影。
enum HelpeElevation: Int, CaseIterable {
    /// 贴底：无阴影。用于全屏背景、列表行。
    case e0 = 0
    /// 微浮：卡片默认。
    case e1 = 1
    /// 浮起：悬浮按钮、选中卡片。
    case e2 = 2
    /// 覆盖：Sheet、模态卡片、Toast。
    case e3 = 3
}

private struct HelpeEdgeOverlay: View {
    let radius: CGFloat
    let highlightOpacity: Double

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(HelpeColor.border, lineWidth: 1)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(highlightOpacity), Color.white.opacity(0)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
            )
            .allowsHitTesting(false)
    }
}

struct HelpeElevationModifier: ViewModifier {
    let level: HelpeElevation
    let radius: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        switch level {
        case .e0:
            content

        case .e1:
            if colorScheme == .dark {
                content.overlay(HelpeEdgeOverlay(radius: radius, highlightOpacity: 0.05))
            } else {
                content.shadow(color: Color.black.opacity(0.06), radius: 2, x: 0, y: 1)
            }

        case .e2:
            if colorScheme == .dark {
                content.overlay(HelpeEdgeOverlay(radius: radius, highlightOpacity: 0.07))
            } else {
                content
                    .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 3)
                    .shadow(color: Color.black.opacity(0.04), radius: 2, x: 0, y: 1)
            }

        case .e3:
            if colorScheme == .dark {
                content.overlay(HelpeEdgeOverlay(radius: radius, highlightOpacity: 0.09))
            } else {
                content
                    .shadow(color: Color.black.opacity(0.10), radius: 24, x: 0, y: 10)
                    .shadow(color: Color.black.opacity(0.05), radius: 4, x: 0, y: 2)
            }
        }
    }
}

extension View {

    /// 应用层级阴影 / 描边。`radius` 必须与容器自身圆角一致，否则高光描边会「错边」。
    func helpeElevation(_ level: HelpeElevation, radius: CGFloat = HelpeRadius.lg) -> some View {
        modifier(HelpeElevationModifier(level: level, radius: radius))
    }
}

// MARK: - 6. 动效令牌

/// 动效令牌。原则：**动效只用来解释「状态变了」，不用来表演。**
/// 所有循环动画（呼吸圆）由 TimelineView 驱动，不走 `withAnimation`（见 BreathingRingView）。
enum HelpeMotion {

    /// 0.30s —— 按下反馈的 spring response（与 `press` 同源，改这里就等于改所有按钮手感）
    static let pressResponse: Double = 0.30
    /// 180ms —— 小元件出现/消失
    static let quick: Double = 0.18
    /// 240ms —— 卡片入场、提示条展开
    static let standard: Double = 0.24
    /// 320ms —— 页面切换、Sheet
    static let page: Double = 0.32
    /// 420ms —— 大区块（大数字换值后的光晕）
    static let slow: Double = 0.42

    /// 标准入场曲线：easeOut（快起慢收，感觉「轻」）。
    static let easeEnter = Animation.easeOut(duration: standard)
    /// 标准退出曲线：easeIn。
    static let easeExit = Animation.easeIn(duration: quick)
    /// 双向过渡（布局变化、颜色变化）。
    static let easeBoth = Animation.easeInOut(duration: page)
    /// 按压回弹：response 0.3 / damping 0.82，仅有 1 次轻微过冲，不弹跳。
    static let press = Animation.spring(response: pressResponse, dampingFraction: 0.82)
    /// 大数字切换：只动光晕与弧线，不动文字（iOS 16 无数字滚动过渡）。
    static let numeric = Animation.easeInOut(duration: slow)

    // ── 呼吸圆参数（唯一允许的循环动效）──────────────────
    /// 一次完整呼吸 6.0s：吸 2.4 / 停 0.6 / 呼 2.4 / 停 0.6 → 10 次/分，接近 HRV 共振频率。
    static let breathCycle: Double = 6.0
    /// 最小缩放（呼气末）
    static let breathMinScale: Double = 0.72
    /// 最大缩放（吸气末）
    static let breathMaxScale: Double = 1.0
    /// 吸气末的弹性过冲幅度（相对半径），0.02 = 2%，肉眼可感但不夸张
    static let breathOvershoot: Double = 0.02
}

// MARK: - 7. 布局常量

enum HelpeLayout {
    /// 大数字最小可压比例（AX 字号下仍不换行）
    static let displayMinimumScale: CGFloat = 0.45
    /// 大数字缩放上限（约在 AX2 封顶，避免一屏只放得下一个数字）
    static let displayMaxScaleFactor: CGFloat = 1.35
    /// 列表行最小高度（44pt 可点区域）
    static let rowMinHeight: CGFloat = 56
    /// 主按钮高度
    static let buttonHeight: CGFloat = 52
    /// 次按钮高度
    static let buttonSecondaryHeight: CGFloat = 44
    /// 内容最大宽度（iPad / 横屏时避免文字行长超过 640）
    static let contentMaxWidth: CGFloat = 560
}
