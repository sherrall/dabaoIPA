//
//  BreathingRingView.swift
//  Helpe
//
//  正念门槛的呼吸圆（TimelineView 驱动 + Canvas 绘制，iOS 16 可用）
//
//  为什么用 Canvas 而不是叠加多层 Circle + scaleEffect：
//  1. 呼吸圆需要「径向渐变填充 + 描边 + 静态外环 + 可选进度弧」四层同帧绘制，
//     用 SwiftUI 形状叠加会产生 4 棵视图树、每帧触发 4 次布局；Canvas 只有一次绘制。
//  2. 缩放范围 0.72→1.0 的连续插值必须由我们自己控制缓动曲线（弹性过冲）；
//     `.scaleEffect` + `repeatForever` 在 iOS 16 上没有可读的相位，无法同步「吸气/呼气」文案。
//  3. Canvas 里的颜色用 UIColor 动态色，Dark/Light 自动正确解析，无需环境注入。
//
//  参数（全部可在调用处覆盖，默认值即设计定稿值）：
//    · 周期 6.0s = 吸 2.4 + 停 0.6 + 呼 2.4 + 停 0.6（10 次/分，接近 HRV 共振频率）
//    · 缩放 0.72 → 1.00，吸气用 easeInOutSine + 2% 正弦过冲（弹性），呼气纯 easeInOutSine
//    · 透明度：描边 0.35→0.75、填充 0.04→0.20，均随缩放线性映射（不做二次缓动，避免「闪」）
//

import SwiftUI

// MARK: - 1. 相位

/// 呼吸相位。`holdFull` = 吸气末停留，`holdEmpty` = 呼气末停留。
enum BreathingPhase: String, CaseIterable {
    case inhale
    case holdFull
    case exhale
    case holdEmpty

    /// 圆内提示文案（中文，2 字，不换行）。
    var title: String {
        switch self {
        case .inhale: return "吸气"
        case .holdFull: return "停留"
        case .exhale: return "呼气"
        case .holdEmpty: return "停留"
        }
    }

    /// VoiceOver 播报文案（比视觉文案更完整）。
    var accessibilityTitle: String {
        switch self {
        case .inhale: return "吸气"
        case .holdFull: return "屏住呼吸"
        case .exhale: return "呼气"
        case .holdEmpty: return "放松"
        }
    }
}

// MARK: - 2. 相位几何（纯函数，可单测）

/// 呼吸圆的相位与进度解算。纯值类型 + 静态函数，不依赖 SwiftUI，便于 XCTest 直接断言。
struct BreathingRingGeometry: Equatable {

    /// 归一化缩放（0.72 ... 1.00，含 ≤2% 过冲）
    let scale: Double
    /// 归一化呼吸强度 0...1（用于透明度映射）
    let intensity: Double
    let phase: BreathingPhase
    /// 周期内进度 0...<1
    let cycleProgress: Double

    /// 分段占比：吸 40% / 停 10% / 呼 40% / 停 10%。
    static let inhaleFraction: Double = 0.40
    static let holdFullFraction: Double = 0.10
    static let exhaleFraction: Double = 0.40
    static let holdEmptyFraction: Double = 0.10

    /// 过冲幅度：吸气末多撑 2%，肉眼看得出「圆在呼吸」，但不夸张。
    static let overshoot: Double = HelpeMotion.breathOvershoot

    static func easeInOutSine(_ t: Double) -> Double {
        let c = min(max(t, 0), 1)
        return 0.5 - 0.5 * cos(.pi * c)
    }

    /// 由「已流逝秒数」解算当前相位与缩放。`elapsed` 任意大（内部取模），不会溢出。
    static func at(
        elapsed: Double,
        cycleSeconds: Double = HelpeMotion.breathCycle,
        minScale: Double = HelpeMotion.breathMinScale,
        maxScale: Double = HelpeMotion.breathMaxScale
    ) -> BreathingRingGeometry {
        let cycle = max(0.5, cycleSeconds)
        let phaseProgress = elapsed.truncatingRemainder(dividingBy: cycle) / cycle
        let span = maxScale - minScale

        let inhaleEnd = inhaleFraction
        let holdFullEnd = inhaleEnd + holdFullFraction
        let exhaleEnd = holdFullEnd + exhaleFraction

        if phaseProgress < inhaleEnd {
            let local = phaseProgress / inhaleFraction
            let eased = easeInOutSine(local)
            // 正弦过冲：在 local=0 与 local=1 都归零，因此与「停留」段无跳变
            let elastic = overshoot * sin(.pi * local)
            let value = minScale + span * (eased + elastic)
            return self.init(scale: value, intensity: normalized(value, min: minScale, max: maxScale),
                             phase: .inhale, cycleProgress: phaseProgress)
        }

        if phaseProgress < holdFullEnd {
            let local = (phaseProgress - inhaleEnd) / holdFullFraction
            // 停留段：从 maxScale 极轻地回收 0.4%，避免「定格」的塑料感
            let value = maxScale * (1 - 0.004 * easeInOutSine(local))
            return self.init(scale: value, intensity: normalized(value, min: minScale, max: maxScale),
                             phase: .holdFull, cycleProgress: phaseProgress)
        }

        if phaseProgress < exhaleEnd {
            let local = (phaseProgress - holdFullEnd) / exhaleFraction
            let eased = easeInOutSine(local)
            let value = maxScale - span * eased
            return self.init(scale: value, intensity: normalized(value, min: minScale, max: maxScale),
                             phase: .exhale, cycleProgress: phaseProgress)
        }

        let local = (phaseProgress - exhaleEnd) / holdEmptyFraction
        let value = minScale * (1 + 0.004 * easeInOutSine(local))
        return self.init(scale: value, intensity: normalized(value, min: minScale, max: maxScale),
                         phase: .holdEmpty, cycleProgress: phaseProgress)
    }

    private static func normalized(_ value: Double, min minScale: Double, max maxScale: Double) -> Double {
        guard maxScale > minScale else { return 0 }
        let raw = (value - minScale) / (maxScale - minScale)
        return min(max(raw, 0), 1)
    }
}

// MARK: - 3. 呼吸圆

/// 呼吸圆。**纯展示**：`phase` / `progress` 由外部给定，自身不持有时钟
/// （自驱动版本见 `BreathingGuide`，这样纯渲染部分可被截图测试与 Preview 固定）。
struct BreathingRingView: View {

    /// 当前相位：只影响外晕权重（停留段安静 20%），不参与缩放计算，保证「缩放」与「相位」可独立替换
    var phase: BreathingPhase = .inhale
    /// 周期内进度 0...1（相位语义用；缩放优先取 `scaleOverride`）
    var progress: Double = 0
    /// 归一化缩放 0...1，**单一真相源**：由 `BreathingRingGeometry.at(elapsed:)` 算出后传入。
    /// 为 `nil` 时退化为 `minScale + (maxScale-minScale) × easeInOutSine(progress)`，
    /// 仅用于「不需要精确相位」的静态预览——生产路径必须传值，否则停留段与呼气段会与几何解算不一致。
    var scaleOverride: Double? = nil
    var minScale: Double = HelpeMotion.breathMinScale
    var maxScale: Double = HelpeMotion.breathMaxScale
    /// 静态外环线宽（1pt 的「容器」感）
    var trackLineWidth: CGFloat = 1
    /// 呼吸圆描边线宽
    var ringLineWidth: CGFloat = 1.5
    /// 门内总进度 0...1（深度档 10 秒倒计时用）；nil 不画
    var gateProgress: Double? = nil

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            guard side > 4 else { return }

            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outerRadius = side / 2 - trackLineWidth / 2

            let clampedProgress = min(max(progress, 0), 1)
            let eased = BreathingRingGeometry.easeInOutSine(clampedProgress)
            let span = max(maxScale - minScale, 0.0001)
            let fallbackScale = minScale + span * eased
            let rawScale = scaleOverride.map { min(max($0, 0), 1) } ?? fallbackScale
            // 允许 5% 的过冲余量：吸气末的弹性（+2%）必须能画出来，不能被夹掉
            let lowerBound = min(minScale, maxScale)
            let upperBound = max(minScale, maxScale) * 1.05
            let scale = min(max(rawScale, lowerBound), upperBound)
            let intensity = min(max((scale - minScale) / span, 0), 1)
            // 停留段把外晕降 20%：呼吸「屏住」时空气最安静（视觉上极轻微，但让节律可读）
            let holdQuiet: Double = (phase == .holdFull || phase == .holdEmpty) ? 0.8 : 1.0

            // ① 静态外环：呼吸的「边界」，不随呼吸变化（克制：容器不动，内容动）
            let trackRect = CGRect(
                x: center.x - outerRadius, y: center.y - outerRadius,
                width: outerRadius * 2, height: outerRadius * 2
            )
            context.stroke(
                Path(ellipseIn: trackRect),
                with: .color(HelpeColor.border),
                lineWidth: trackLineWidth
            )

            // ② 可选的门内进度弧（顺时针，从 12 点开始）
            if let gate = gateProgress {
                let clampedGate = min(max(gate, 0), 1)
                if clampedGate > 0.001 {
                    var arc = Path()
                    arc.addArc(
                        center: center,
                        radius: outerRadius,
                        startAngle: .degrees(-90),
                        endAngle: .degrees(-90 + 360 * clampedGate),
                        clockwise: false
                    )
                    context.stroke(
                        arc,
                        with: .color(HelpeColor.accent.opacity(0.30)),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    )
                }
            }

            // ③ 呼吸填充：径向渐变（中心 20% → 边缘 0），亮度随 intensity 上升
            let breathingRadius = outerRadius * scale
            let fillRect = CGRect(
                x: center.x - breathingRadius, y: center.y - breathingRadius,
                width: breathingRadius * 2, height: breathingRadius * 2
            )
            let fillOpacity = 0.04 + 0.16 * intensity
            context.fill(
                Path(ellipseIn: fillRect),
                with: .radialGradient(
                    Gradient(colors: [
                        HelpeColor.accent.opacity(fillOpacity),
                        HelpeColor.accent.opacity(fillOpacity * 0.25)
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: breathingRadius
                )
            )

            // ④ 呼吸描边：0.35 → 0.75
            let strokeOpacity = 0.35 + 0.40 * intensity
            context.stroke(
                Path(ellipseIn: fillRect),
                with: .color(HelpeColor.accent.opacity(strokeOpacity)),
                lineWidth: ringLineWidth
            )

            // ⑤ 外晕：半径 ×1.06，极淡（0.03~0.08），让圆与背景之间有一层「空气」
            let glowRadius = breathingRadius * 1.06
            let glowRect = CGRect(
                x: center.x - glowRadius, y: center.y - glowRadius,
                width: glowRadius * 2, height: glowRadius * 2
            )
            context.stroke(
                Path(ellipseIn: glowRect),
                with: .color(HelpeColor.accent.opacity((0.03 + 0.05 * intensity) * holdQuiet)),
                lineWidth: 6
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 4. 自驱动呼吸引导（环 + 相位文案）

/// 呼吸引导：TimelineView 驱动 `BreathingRingView`，环心显示「吸气 / 停留 / 呼气」。
///
/// - 30fps（`minimumInterval: 1/30`）：0.28 的缩放幅度用不到 60fps，省电且肉眼无差。
/// - Reduced Motion：**不呼吸**。退化为静态环 + 「跟着呼吸」文案（见文档 §9）。
/// - VoiceOver：环本身 `accessibilityHidden`，只用文案播报相位；文案用 `.accessibilityLabel` 更新，
///   `.accessibilityAddTraits(.updatesFrequently)` 会打断朗读，所以**不加**该 trait。
struct BreathingGuide: View {

    var cycleSeconds: Double = HelpeMotion.breathCycle
    var diameter: CGFloat = 248
    /// 深度档的门内进度（nil 不画）
    var gateProgress: Double? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Reduced Motion 的静态帧：缩放到 86%（介于 72% 与 100% 之间），
    /// 让圆看起来「正停在呼吸中」，而不是最小时的「已经结束」。
    private var staticScale: Double { 0.86 }

    var body: some View {
        ZStack {
            if reduceMotion {
                BreathingRingView(
                    phase: .inhale,
                    progress: 0,
                    scaleOverride: staticScale,
                    gateProgress: gateProgress
                )
                .frame(width: diameter, height: diameter)

                VStack(spacing: HelpeSpacing.s1) {
                    Text("慢慢呼吸")
                        .font(HelpeFont.title3)
                        .foregroundColor(HelpeColor.textPrimary)
                    Text("已为你静止动画")
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("慢慢呼吸，已根据减弱动态效果设置静止动画")
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let geometry = BreathingRingGeometry.at(
                        elapsed: timeline.date.timeIntervalSinceReferenceDate,
                        cycleSeconds: cycleSeconds
                    )

                    BreathingRingView(
                        phase: geometry.phase,
                        progress: geometry.cycleProgress,
                        scaleOverride: geometry.scale,
                        gateProgress: gateProgress
                    )
                    .frame(width: diameter, height: diameter)

                    Text(geometry.phase.title)
                        .font(HelpeFont.title3)
                        .foregroundColor(HelpeColor.textSecondary)
                        .opacity(0.55 + 0.45 * geometry.intensity)
                        .animation(.easeInOut(duration: 0.4), value: geometry.phase)
                        .accessibilityLabel(geometry.phase.accessibilityTitle)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityIdentifier(AccessibilityID.gateBreathingRing)
    }
}

// MARK: - 5. Preview

struct BreathingRingView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            BreathingGuide(diameter: 248)
                .padding(HelpeSpacing.s8)
                .background(HelpeColor.background)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark")

            BreathingGuide(diameter: 248)
                .padding(HelpeSpacing.s8)
                .background(HelpeColor.background)
                .preferredColorScheme(.light)
                .previewDisplayName("Light")
        }
        .previewLayout(.sizeThatFits)
    }
}
