//
//  Components.swift
//  Helpe
//
//  基础组件层：卡片 / 按钮 / 大数字 / 胶囊 / 空态 / 提示条 / 流水行 / 倒计时
//  约束：只依赖 DesignSystem.swift，不依赖任何 Service / Repository / 领域模型。
//        组件内部不写死颜色、字号、间距、圆角（全部从令牌取）。
//

import SwiftUI

// MARK: - 1. 小标签

/// 全大写小标签（字距 0.8）。`Text.tracking` 是 iOS 13 API，安全。
struct OverlineText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(HelpeFont.overline)
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundColor(HelpeColor.textTertiary)
    }
}

// MARK: - 2. 卡片

/// 标准卡片。默认 `e1` 高度：Light 用极浅阴影，Dark 用 1px 描边 + 顶部高光。
struct HelpeCard<Content: View>: View {

    private let content: Content
    private let padding: CGFloat
    private let elevation: HelpeElevation
    private let radius: CGFloat

    init(
        padding: CGFloat = HelpeSpacing.s5,
        elevation: HelpeElevation = .e1,
        radius: CGFloat = HelpeRadius.lg,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.elevation = elevation
        self.radius = radius
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(HelpeColor.surface)
            )
            .helpeElevation(elevation, radius: radius)
    }
}

// MARK: - 3. 按钮

/// 主按钮样式。三个状态都必须在视觉上可区分：
/// normal = accent 填充；pressed = accentDeep 填充 + 0.985 缩放；disabled = surfaceElevated 填充 + 灰字 + 描边。
struct HelpePrimaryButtonStyle: ButtonStyle {

    var enabled: Bool = true
    var fullWidth: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(HelpeFont.headline)
            .foregroundColor(enabled ? HelpeColor.onAccent : HelpeColor.textTertiary)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: HelpeLayout.buttonHeight)
            .padding(.horizontal, fullWidth ? 0 : HelpeSpacing.s6)
            .background(
                Capsule(style: .continuous)
                    .fill(background(pressed: configuration.isPressed))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(enabled ? Color.clear : HelpeColor.border, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed && enabled ? 0.985 : 1)
            .animation(HelpeMotion.press, value: configuration.isPressed)
            .contentShape(Capsule(style: .continuous))
    }

    private func background(pressed: Bool) -> Color {
        guard enabled else { return HelpeColor.surfaceElevated }
        return pressed ? HelpeColor.accentDeep : HelpeColor.accent
    }
}

/// 次按钮样式。透明底 + 1px 描边，pressed 时填充 accentSubtle（比改描边颜色更安静）。
struct HelpeSecondaryButtonStyle: ButtonStyle {

    var enabled: Bool = true
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(HelpeFont.headline)
            .foregroundColor(enabled ? HelpeColor.textPrimary : HelpeColor.textTertiary)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: HelpeLayout.buttonSecondaryHeight)
            .padding(.horizontal, fullWidth ? 0 : HelpeSpacing.s5)
            .background(
                Capsule(style: .continuous)
                    .fill(configuration.isPressed && enabled ? HelpeColor.accentSubtle : Color.clear)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(enabled ? HelpeColor.borderStrong : HelpeColor.border, lineWidth: 1)
            )
            .animation(HelpeMotion.press, value: configuration.isPressed)
            .contentShape(Capsule(style: .continuous))
    }
}

/// 主按钮。`isEnabled` 从环境读取（在 View 层读，不在 ButtonStyle 里读，避免样式读到失效的环境值）。
struct PrimaryButton: View {

    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = true
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: HelpeSpacing.s2) {
                if let icon = systemImage {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                }
                Text(title)
            }
        }
        .buttonStyle(HelpePrimaryButtonStyle(enabled: isEnabled, fullWidth: fullWidth))
        .accessibilityAddTraits(.isButton)
    }
}

/// 次按钮。
struct SecondaryButton: View {

    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: HelpeSpacing.s2) {
                if let icon = systemImage {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .medium))
                }
                Text(title)
            }
        }
        .buttonStyle(HelpeSecondaryButtonStyle(enabled: isEnabled, fullWidth: fullWidth))
    }
}

/// 纯文字按钮（三级动作：跳过、了解更多）。命中区域仍满足 44pt。
struct TextButton: View {

    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .frame(minHeight: HelpeLayout.buttonSecondaryHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 4. 大数字（余额）

/// 余额大数字。
///
/// 视觉手法（为什么它不像记账 App）：
/// 1. **不装箱**：没有卡片、没有边框、没有币种符号，数字直接落在背景上；
/// 2. **超大字重轻**：`light` + `.rounded` + 等宽数字，字号 96pt（AX 封顶 129.6pt）；
/// 3. **单位降级**：单位用 `textTertiary` + `title3`，与主数字形成强对比而非并列；
/// 4. **一层光晕**：径向渐变（accent 6%）替代阴影，制造「光从数字后面透出来」；
/// 5. **旁边一枚环**：今日已用比例用细环表达，把「时间在减少」变成可感知的量，而不是一个数字的加减。
struct BalanceDisplay: View {

    let minutes: Int
    /// 单位文案，默认「分钟」。
    var unit: String = "分钟"
    /// 顶部小标签。
    var overline: String = "剩余额度"
    /// 今日已用比例 0...1；为 `nil` 时不显示右环（用于「无数据」态）。
    var usedFraction: Double? = nil
    /// 环下方的两行说明（已用 / 赚取）。
    var ringCaption: String? = nil

    @ScaledMetric(relativeTo: .largeTitle) private var scaledSize: CGFloat = 96
    @Environment(\.dynamicTypeSize) private var typeSize

    private var displaySize: CGFloat {
        min(scaledSize, 96 * HelpeLayout.displayMaxScaleFactor)
    }

    private var ringSize: CGFloat {
        typeSize.isAccessibilitySize ? 0 : 88
    }

    var body: some View {
        HStack(alignment: .center, spacing: HelpeSpacing.s5) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s2) {
                OverlineText(text: overline)

                HStack(alignment: .firstTextBaseline, spacing: HelpeSpacing.s2) {
                    Text("\(minutes)")
                        .font(HelpeFont.display(size: displaySize))
                        .foregroundColor(HelpeColor.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(HelpeLayout.displayMinimumScale)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(unit)
                        .font(HelpeFont.title3)
                        .foregroundColor(HelpeColor.textTertiary)
                        .lineLimit(1)
                }

                if let captionText = ringCaption {
                    Text(captionText)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            if ringSize > 0, let fraction = usedFraction {
                UsageRing(fraction: fraction, diameter: ringSize)
                    .accessibilityHidden(true)
            }
        }
        .background(alignment: .leading) {
            // 仅 Dark 明显；Light 下是同色 6%，几乎不可见，但能让数字不「贴死」在底色上。
            RadialGradient(
                colors: [HelpeColor.balanceGlow(), Color.clear],
                center: .leading,
                startRadius: 0,
                endRadius: displaySize * 2.2
            )
            .frame(width: displaySize * 2.6, height: displaySize * 1.9)
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(overline) \(minutes) \(unit)")
    }
}

/// 细环（今日已用比例）。整圆 `trim` 从 -90°（12 点）顺时针增长，符合「从满到空」的直觉。
struct UsageRing: View {

    let fraction: Double
    var diameter: CGFloat = 88

    private var clamped: Double { max(0, min(1, fraction)) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(HelpeColor.border, lineWidth: 3)

            Circle()
                .trim(from: 0, to: max(0.001, clamped))
                .stroke(
                    HelpeColor.accent,
                    style: StrokeStyle(lineWidth: 3, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(HelpeMotion.numeric, value: clamped)

            VStack(spacing: 0) {
                Text("\(Int((clamped * 100).rounded()))")
                    .font(HelpeFont.monoNumberSmall)
                    .foregroundColor(HelpeColor.textSecondary)
                Text("%")
                    .font(HelpeFont.overline)
                    .foregroundColor(HelpeColor.textTertiary)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

// MARK: - 5. 统计胶囊

/// 统计胶囊（今日赚取 / 今日消耗 / 成功拒绝）。一行最多三个，超出换行。
struct StatPill: View {

    enum Tone {
        case neutral, earn, spend, reject

        var foreground: Color {
            switch self {
            case .neutral: return HelpeColor.accent
            case .earn: return HelpeColor.success
            case .spend: return HelpeColor.danger
            case .reject: return HelpeColor.warning
            }
        }
    }

    let value: String
    let label: String
    var systemImage: String? = nil
    var tone: Tone = .neutral

    var body: some View {
        HStack(spacing: HelpeSpacing.s2) {
            if let icon = systemImage {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tone.foreground)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle().fill(tone.foreground.opacity(0.12))
                    )
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(HelpeFont.monoNumber)
                    .foregroundColor(HelpeColor.textPrimary)
                    .lineLimit(1)
                Text(label)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, HelpeSpacing.s2)
        .padding(.horizontal, HelpeSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                .fill(HelpeColor.surface)
        )
        .helpeElevation(.e1, radius: HelpeRadius.md)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
    }
}

// MARK: - 6. 空态（替代 iOS 17 的 ContentUnavailableView）

/// 空态。iOS 16 没有 `ContentUnavailableView`，这是替代品：
/// 图标（56pt，accentSubtle 圆底）+ 标题 + 说明 + 可选动作，全部垂直居中，最大宽度 320。
struct EmptyStateView: View {

    let systemImage: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: HelpeSpacing.s4) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .regular))
                .foregroundColor(HelpeColor.accent)
                .frame(width: 56, height: 56)
                .background(
                    Circle().fill(HelpeColor.accentSubtle)
                )

            VStack(spacing: HelpeSpacing.s2) {
                Text(title)
                    .font(HelpeFont.title3)
                    .foregroundColor(HelpeColor.textPrimary)
                    .multilineTextAlignment(.center)

                if let detail = message {
                    Text(detail)
                        .font(HelpeFont.callout)
                        .foregroundColor(HelpeColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let buttonTitle = actionTitle, let handler = action {
                PrimaryButton(title: buttonTitle, fullWidth: false, action: handler)
                    .padding(.top, HelpeSpacing.s2)
            }
        }
        .frame(maxWidth: 320)
        .padding(.vertical, HelpeSpacing.s9)
        .padding(.horizontal, HelpeSpacing.s6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 7. 提示条（调度降级 / 粒度说明 / 危险操作）

/// 提示条。用于架构 §5.3 要求的「调度降级」可见告警：不允许静默吞错。
/// 视觉：左侧 3pt 竖条 + 12% 同色底 + 图标；不使用整块高饱和底色（会制造焦虑，违背产品基调）。
struct SeverityBanner: View {

    enum Level {
        case info, warning, critical

        var tint: Color {
            switch self {
            case .info: return HelpeColor.accent
            case .warning: return HelpeColor.warning
            case .critical: return HelpeColor.danger
            }
        }

        var icon: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .critical: return "exclamationmark.octagon.fill"
            }
        }
    }

    let level: Level
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: HelpeSpacing.s3) {
            Rectangle()
                .fill(level.tint)
                .frame(width: 3)
                .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                HStack(spacing: HelpeSpacing.s2) {
                    Image(systemName: level.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(level.tint)
                    Text(title)
                        .font(HelpeFont.headline)
                        .foregroundColor(HelpeColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let detail = message {
                    Text(detail)
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let buttonTitle = actionTitle, let handler = action {
                    Button(action: handler) {
                        Text(buttonTitle)
                            .font(HelpeFont.caption)
                            .foregroundColor(level.tint)
                            .frame(minHeight: 32, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, HelpeSpacing.s3)

            Spacer(minLength: 0)
        }
        .padding(.trailing, HelpeSpacing.s3)
        .background(
            RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                .fill(level.tint.opacity(0.10))
        )
        .clipShape(RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title). \(message ?? "")")
    }
}

// MARK: - 8. 流水行

/// 流水行展示模型。**故意不依赖 `LedgerEntry`**：把「来源枚举 → 图标/颜色/文案」的映射
/// 留在 ViewModel 里做（见文档 §9 映射表），组件只负责排版。
struct LedgerRowModel: Identifiable {
    let id: UUID
    /// 主文案：「步数兑换」「立约预支」「提前结束退款」
    let title: String
    /// 副文案：时间 + 备注（如「今天 18:42 · 8000 步」）
    let subtitle: String
    /// 分钟数，正=收入、负=支出
    let deltaMinutes: Int
    /// SF Symbol 名
    let systemImage: String
    /// 图标与金额的语义色
    let isIncome: Bool

    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        deltaMinutes: Int,
        systemImage: String,
        isIncome: Bool
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.deltaMinutes = deltaMinutes
        self.systemImage = systemImage
        self.isIncome = isIncome
    }
}

/// 流水行。高度 ≥56pt，金额右对齐且等宽（列表纵向滚动时数字不跳）。
struct LedgerRow: View {

    let model: LedgerRowModel

    private var tint: Color {
        model.isIncome ? HelpeColor.success : HelpeColor.danger
    }

    private var sign: String {
        model.deltaMinutes >= 0 ? "+" : "−"
    }

    var body: some View {
        HStack(spacing: HelpeSpacing.s3) {
            Image(systemName: model.systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(tint.opacity(0.12)))

            VStack(alignment: .leading, spacing: 2) {
                Text(model.title)
                    .font(HelpeFont.headline)
                    .foregroundColor(HelpeColor.textPrimary)
                    .lineLimit(1)
                Text(model.subtitle)
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: HelpeSpacing.s2)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(sign + "\(abs(model.deltaMinutes))")
                    .font(HelpeFont.monoNumber)
                    .foregroundColor(tint)
                Text("分")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }
            .lineLimit(1)
        }
        .frame(minHeight: HelpeLayout.rowMinHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.title)，\(model.subtitle)，\(model.isIncome ? "收入" : "支出") \(abs(model.deltaMinutes)) 分钟")
    }
}

// MARK: - 9. 倒计时

/// 前台精确倒计时（架构 §5.2 M5：仅前台有效，后台靠 shield）。
/// 用 `TimelineView(.periodic)` 而不是 `Timer`：不持有 Timer，视图消失自动停，无泄漏。
struct CountdownText: View {

    let endAt: Date
    var showsHours: Bool = false
    /// 字号（由调用方决定：Dashboard 44pt、PactRunning 64pt）。`@ScaledMetric` 由调用方传入的已缩放值。
    var size: CGFloat = 44

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1.0)) { context in
            Text(Self.format(remaining: Self.remaining(endAt: endAt, now: context.date), showsHours: showsHours))
                .font(HelpeFont.display(size: size))
                .foregroundColor(HelpeColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityLabel("剩余时间")
        .accessibilityValue(Self.accessibilityValue(remaining: Self.remaining(endAt: endAt, now: Date())))
    }

    static func remaining(endAt: Date, now: Date) -> Int {
        max(0, Int(endAt.timeIntervalSince(now).rounded(.up)))
    }

    static func format(remaining seconds: Int, showsHours: Bool) -> String {
        if showsHours {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            let s = seconds % 60
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    static func accessibilityValue(remaining seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return "\(m) 分 \(s) 秒"
    }
}
