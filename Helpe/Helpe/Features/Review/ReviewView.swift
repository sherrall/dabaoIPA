//
//  ReviewView.swift
//  Helpe/Features/Review
//
//  复盘（纯视图）：日/周切换 + 2×2 统计 + 净消耗折线 + 徽章。
//
//  设计要点（文档 §5.7）：
//  · 分段控件自绘（Capsule 轨道 + 42pt 高），**选中态用 accentSubtle 底 + accent 字**，
//    而不是"抬升阴影"——Dark 下阴影不可见（见 elevation 规则），靠底色才分得清选中。
//  · 折线 2pt accent + 面积渐变 18%→0，Y 轴隐藏（数值靠上方统计卡表达），
//    X 轴只留 3 个标签，零线用 1px 虚线（净值可能为负）。
//  · 图表内容全部来自 ViewData 的**已格式化标签**，不出现应用明文名。
//

import SwiftUI
import Charts

struct ReviewView: View {

    let data: ReviewViewData

    var onModeChange: (ReviewMode) -> Void = { _ in }
    var onRetry: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header
                modePicker

                if let errorText = data.errorText {
                    SeverityBanner(
                        level: .critical,
                        title: "复盘数据未能读取",
                        message: errorText,
                        actionTitle: "重试",
                        action: onRetry
                    )
                }

                summaryGrid
                chartSection
                badgesSection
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
            Text("复盘")
                .font(HelpeFont.title1)
                .foregroundColor(HelpeColor.textPrimary)
            Text(data.rangeTitle)
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(ReviewMode.allCases, id: \.self) { mode in
                modeButton(mode)
            }
        }
        .padding(3)
        .background(
            Capsule(style: .continuous).fill(HelpeColor.surface)
        )
        .overlay(
            Capsule(style: .continuous).strokeBorder(HelpeColor.border, lineWidth: 1)
        )
    }

    private func modeButton(_ mode: ReviewMode) -> some View {
        let isSelected = mode == data.mode

        return Button {
            onModeChange(mode)
        } label: {
            Text(mode.title)
                .font(HelpeFont.headline)
                .foregroundColor(isSelected ? HelpeColor.accent : HelpeColor.textTertiary)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? HelpeColor.accentSubtle : Color.clear)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.accessibilityTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: 统计（默认 2×2，AX 字号降为单列）

    /// AX 字号下 2 列会把「拒绝 12 次」这类值挤成两三行，改单列（文档 §9 布局切换）。
    private var summaryColumns: [GridItem] {
        let count = typeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: HelpeSpacing.s3), count: count)
    }

    /// 骨架格子数：单列时只需 2 个就够填满一屏，4 个会拖成长条
    private var skeletonCellCount: Int {
        typeSize.isAccessibilitySize ? 2 : 4
    }

    @ViewBuilder
    private var summaryGrid: some View {
        if data.isLoading && data.summary.isEmpty {
            LazyVGrid(columns: summaryColumns, spacing: HelpeSpacing.s3) {
                ForEach(0..<skeletonCellCount, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: HelpeRadius.md, style: .continuous)
                        .fill(HelpeColor.surface)
                        .frame(height: 64)
                }
            }
            .accessibilityHidden(true)
        } else if data.summary.isEmpty {
            EmptyStateView(
                systemImage: "chart.line.uptrend.xyaxis",
                title: "还没有可复盘的数据",
                message: "用一天的时间之后，这里会出现你的净消耗与拒绝次数。"
            )
        } else {
            LazyVGrid(columns: summaryColumns, spacing: HelpeSpacing.s3) {
                ForEach(data.summary) { item in
                    StatPill(
                        value: item.valueText,
                        label: item.label,
                        systemImage: item.iconName,
                        tone: statTone(item.tone)
                    )
                }
            }
        }
    }

    /// 把展示语调映射到 `StatPill.Tone`（组件层的枚举，避免反向依赖）
    private func statTone(_ tone: HelpeTone) -> StatPill.Tone {
        switch tone {
        case .earn: return .earn
        case .spend, .danger: return .spend
        case .warn: return .reject
        case .neutral: return .neutral
        }
    }

    // MARK: 折线

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            HStack(alignment: .firstTextBaseline) {
                OverlineText(text: "净额度消耗")
                Spacer(minLength: HelpeSpacing.s2)
                Text("分钟")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }

            if data.points.isEmpty {
                EmptyStateView(
                    systemImage: "chart.xyaxis.line",
                    title: "这段时间没有消耗",
                    message: "没有支出也是一种结果——说明额度留在了你手里。"
                )
            } else {
                chart
                    .padding(.top, HelpeSpacing.s2)
                    .padding(.bottom, HelpeSpacing.s1)
                    .background(
                        RoundedRectangle(cornerRadius: HelpeRadius.lg, style: .continuous)
                            .fill(HelpeColor.surface)
                    )
                    .helpeElevation(.e1, radius: HelpeRadius.lg)
            }
        }
    }

    private var chart: some View {
        Chart {
            // 零线：净消耗可能为负（盈余天），没有基线就分不清正负
            RuleMark(y: .value("零", 0.0))
                .foregroundStyle(HelpeColor.border)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

            ForEach(data.points) { point in
                AreaMark(
                    x: .value("时间", point.label),
                    y: .value("净消耗", point.minutes)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(
                    LinearGradient(
                        colors: [HelpeColor.accent.opacity(0.18), HelpeColor.accent.opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("时间", point.label),
                    y: .value("净消耗", point.minutes)
                )
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(HelpeColor.accent)
            }
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisValueLabel()
            }
        }
        .frame(height: 200)
        .padding(.horizontal, HelpeSpacing.s4)
        .padding(.vertical, HelpeSpacing.s3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chartAccessibilityText)
    }

    private var chartAccessibilityText: String {
        let total = Int(data.totalMinutes.rounded())
        let peak = Int(data.peakMinutes.rounded())
        return "净额度消耗折线，共 \(data.points.count) 个点，合计 \(total) 分钟，最高 \(peak) 分钟"
    }

    // MARK: 徽章

    @ViewBuilder
    private var badgesSection: some View {
        if !data.badges.isEmpty {
            VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
                OverlineText(text: "徽章")

                // 负边距让横向滚动出血到屏幕两侧，标题仍与页面边距对齐
                AchievementBadgesView(badges: data.badges)
                    .padding(.horizontal, -HelpeSpacing.pageHorizontal)
            }
        }
    }
}

// MARK: - 预览数据（接线时删除）

extension ReviewViewData {

    static let previewDay = ReviewViewData(
        mode: .day,
        rangeTitle: "今天 · 11 月 28 日",
        points: [
            ReviewPoint(id: "d1", label: "08:00", minutes: 0),
            ReviewPoint(id: "d2", label: "11:00", minutes: 5),
            ReviewPoint(id: "d3", label: "14:00", minutes: 5),
            ReviewPoint(id: "d4", label: "18:00", minutes: 20),
            ReviewPoint(id: "d5", label: "21:00", minutes: 15)
        ],
        summary: [
            StatItem(id: "s1", label: "立约次数", valueText: "3", iconName: "hand.raised.fill", tone: .neutral),
            StatItem(id: "s2", label: "完成率", valueText: "100%", iconName: "checkmark.circle.fill", tone: .earn),
            StatItem(id: "s3", label: "成功拒绝", valueText: "2", iconName: "hand.raised.slash.fill", tone: .warn),
            StatItem(id: "s4", label: "净消耗", valueText: "15 分", iconName: "hourglass", tone: .spend)
        ],
        badges: [
            BadgeItem(id: "b1", title: "清醒一周", caption: "连续 7 天", iconName: "moon.stars.fill", isEarned: true),
            BadgeItem(id: "b2", title: "拒绝十次", caption: "10 次", iconName: "hand.raised.fill", isEarned: true),
            BadgeItem(id: "b3", title: "额度盈余", caption: "3 天", iconName: "leaf.fill", isEarned: false),
            BadgeItem(id: "b4", title: "早起的人", caption: "7 点前", iconName: "sunrise.fill", isEarned: false)
        ],
        rejectCount: 2
    )

    static let previewWeek = ReviewViewData(
        mode: .week,
        rangeTitle: "11 月 18 日 – 11 月 24 日",
        points: [
            ReviewPoint(id: "w1", label: "周一", minutes: 35),
            ReviewPoint(id: "w2", label: "周二", minutes: 22),
            ReviewPoint(id: "w3", label: "周三", minutes: 40),
            ReviewPoint(id: "w4", label: "周四", minutes: 12),
            ReviewPoint(id: "w5", label: "周五", minutes: 28),
            ReviewPoint(id: "w6", label: "周六", minutes: -4),
            ReviewPoint(id: "w7", label: "周日", minutes: 8)
        ],
        summary: [
            StatItem(id: "s1", label: "立约次数", valueText: "14", iconName: "hand.raised.fill", tone: .neutral),
            StatItem(id: "s2", label: "完成率", valueText: "93%", iconName: "checkmark.circle.fill", tone: .earn),
            StatItem(id: "s3", label: "成功拒绝", valueText: "11", iconName: "hand.raised.slash.fill", tone: .warn),
            StatItem(id: "s4", label: "净消耗", valueText: "141 分", iconName: "hourglass", tone: .spend)
        ],
        badges: previewDay.badges,
        rejectCount: 11
    )

    static let previewEmpty = ReviewViewData(
        mode: .day,
        rangeTitle: "今天 · 11 月 28 日",
        points: [],
        summary: [],
        badges: [],
        rejectCount: 0,
        isEmpty: true
    )

    static let previewLoading = ReviewViewData(
        mode: .day,
        rangeTitle: "今天 · 11 月 28 日",
        isLoading: true
    )
}

// MARK: - Preview

struct ReviewView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            ReviewView(data: .previewDay)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 日")

            ReviewView(data: .previewWeek)
                .preferredColorScheme(.light)
                .previewDisplayName("Light · 周")

            ReviewView(data: .previewEmpty)
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · 空态")

            ReviewView(data: .previewWeek)
                .environment(\.dynamicTypeSize, .accessibility3)
                .preferredColorScheme(.light)
                .previewDisplayName("AX3 · 周")
        }
    }
}
