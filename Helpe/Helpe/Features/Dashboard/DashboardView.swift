//
//  DashboardView.swift
//  Helpe
//
//  今日首页骨架实现 —— 用 DesignSystem + Components 组装，验证设计可落地。
//
//  说明：
//  · 本文件里的 `DashboardSnapshot` / `RunningPactSnapshot` 是**临时展示模型**，
//    接线时替换为 `DashboardViewModel`（@MainActor ObservableObject，从 LedgerService + RuntimeState 拉取）。
//    组件层不依赖领域模型，所以替换只改 ViewModel 与一层映射，不动视觉代码。
//  · 所有时间展示都允许用 `Date()`（仅表现层）；账务与状态判定必须走 `ClockProviding`（架构 §8 规则 1）。
//

import SwiftUI

// MARK: - 临时展示模型

struct RunningPactSnapshot: Identifiable, Equatable {
    let id: UUID
    var purpose: String
    var plannedMinutes: Int
    var startAt: Date
    var endAt: Date

    var elapsedFraction: Double {
        let total = endAt.timeIntervalSince(startAt)
        guard total > 0 else { return 0 }
        let used = Date().timeIntervalSince(startAt)
        return min(max(used / total, 0), 1)
    }
}

struct DashboardSnapshot {
    var balanceMinutes: Int
    var earnedTodayMinutes: Int
    var spentTodayMinutes: Int
    var rejectedTodayCount: Int
    var runningPact: RunningPactSnapshot?
    /// 架构 §5.3：调度降级必须可见，不允许静默吞错
    var schedulingDegraded: Bool
    var recentEntries: [LedgerRowModel]

    /// 今日已用比例（用于余额右侧细环）。余额 + 已用 = 今日可用总量。
    var usedFraction: Double {
        let total = balanceMinutes + spentTodayMinutes
        guard total > 0 else { return 0 }
        return Double(spentTodayMinutes) / Double(total)
    }
}

// MARK: - View

struct DashboardView: View {

    @ObservedObject var vm: DashboardViewModel
    @State private var showEndEarlyDialog = false
    @State private var showWizard = false

    /// AX 字号下统计胶囊改纵向（见文档 §3.3）
    @Environment(\.dynamicTypeSize) private var typeSize

    init(vm: DashboardViewModel) {
        _vm = ObservedObject(wrappedValue: vm)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
                header
                balanceHero
                if vm.vm.snapshot.schedulingDegraded {
                    SeverityBanner(
                        level: .warning,
                        title: "到期回收可能延迟",
                        message: "本次立约的系统评估窗未能精确排定，Helpe 会在前台精确结束；若 App 被关闭，最迟 15 分钟内回收。",
                        actionTitle: "了解原因",
                        action: {}
                    )
                }
                primaryActionArea
                statsRow
                recentSection
                footerNote
            }
            .padding(.horizontal, HelpeSpacing.pageHorizontal)
            .padding(.top, HelpeSpacing.s6)
            .padding(.bottom, HelpeSpacing.s9)
            .frame(maxWidth: HelpeLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(HelpeColor.background.ignoresSafeArea())
        .sheet(isPresented: $showWizard) {
            PactWizardHost(env: vm.env, balanceMinutes: vm.snapshot.balanceMinutes) {
                vm.refresh()
            }
            .presentationDetents([.large])
        }
        .confirmationDialog(
            "提前结束这次约定？",
            isPresented: $showEndEarlyDialog,
            titleVisibility: .visible
        ) {
            Button("结束并退回未用额度", role: .destructive) { vm.endPactEarly() }
            Button("继续使用", role: .cancel) {}
        } message: {
            Text("未用完的额度会立即回到额度银行。")
        }
    }

    // MARK: 顶部：问候 + 日期

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s1) {
                Text(Self.greeting())
                    .font(HelpeFont.title2)
                    .foregroundColor(HelpeColor.textPrimary)
                Text(Self.dayFormatter.string(from: Date()))
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textTertiary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 余额主视觉（不装箱的大数字 + 细环）

    private var balanceHero: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
            BalanceDisplay(
                minutes: vm.snapshot.balanceMinutes,
                unit: "分钟",
                overline: "剩余额度",
                usedFraction: vm.snapshot.usedFraction,
                ringCaption: vm.snapshot.balanceMinutes == 0 ? "额度已用尽，去赚一点回来" : nil
            )
            .accessibilityIdentifier(AccessibilityID.dashboardBalance)

            HStack(spacing: HelpeSpacing.s3) {
                Text("今日已用 \(vm.snapshot.spentTodayMinutes) 分")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.textSecondary)
                Circle()
                    .fill(HelpeColor.borderStrong)
                    .frame(width: 3, height: 3)
                    .accessibilityHidden(true)
                Text("赚取 \(vm.snapshot.earnedTodayMinutes) 分")
                    .font(HelpeFont.caption)
                    .foregroundColor(HelpeColor.success)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.top, HelpeSpacing.s2)
    }

    // MARK: 主操作区（按 state.phase 切换）

    @ViewBuilder
    private var primaryActionArea: some View {
        if let pact = vm.snapshot.runningPact {
            runningPactCard(pact)
        } else {
            VStack(spacing: HelpeSpacing.s3) {
                PrimaryButton(title: "开始立约", systemImage: "plus") {
                    showWizard = true
                }
                .disabled(vm.snapshot.balanceMinutes <= 0)

                if vm.snapshot.balanceMinutes <= 0 {
                    Text("额度为 0，先同步今天的步数或做一次正念")
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .frame(maxWidth: .infinity)
                } else {
                    Text("每次使用前，先写清楚你要做什么")
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func runningPactCard(_ pact: RunningPactSnapshot) -> some View {
        HelpeCard(padding: HelpeSpacing.s5, elevation: .e2) {
            VStack(alignment: .leading, spacing: HelpeSpacing.s4) {
                HStack {
                    OverlineText(text: "正在进行")
                    Spacer(minLength: HelpeSpacing.s2)
                    Text("\(pact.plannedMinutes) 分钟约定")
                        .font(HelpeFont.caption)
                        .foregroundColor(HelpeColor.textTertiary)
                }

                CountdownText(endAt: pact.endAt)

                Text("目的：\(pact.purpose)")
                    .font(HelpeFont.callout)
                    .foregroundColor(HelpeColor.textSecondary)
                    .lineLimit(2)

                ThinProgressBar(value: pact.elapsedFraction)

                HStack(spacing: HelpeSpacing.s3) {
                    SecondaryButton(title: "提前结束", fullWidth: true) {
                        showEndEarlyDialog = true
                    }
                    SecondaryButton(title: "加时 5 分钟", fullWidth: true) {
                        // 接线：PactService.extend(minutes: 5) → 余额不足时拒绝并提示
                    }
                }
            }
        }
    }

    // MARK: 统计胶囊

    private var statsRow: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: HelpeSpacing.s3) { statPills }
            } else {
                HStack(spacing: HelpeSpacing.s3) { statPills }
            }
        }
    }

    @ViewBuilder
    private var statPills: some View {
        StatPill(
            value: "\(vm.snapshot.earnedTodayMinutes)",
            label: "今日赚取",
            systemImage: "arrow.down.circle.fill",
            tone: .earn
        )
        StatPill(
            value: "\(vm.snapshot.spentTodayMinutes)",
            label: "今日消耗",
            systemImage: "arrow.up.circle.fill",
            tone: .spend
        )
        StatPill(
            value: "\(vm.snapshot.rejectedTodayCount)",
            label: "成功拒绝",
            systemImage: "hand.raised.fill",
            tone: .reject
        )
    }

    // MARK: 最近流水

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
            HStack(alignment: .firstTextBaseline) {
                OverlineText(text: "最近收支")
                Spacer(minLength: HelpeSpacing.s2)
                TextButton(title: "全部") {
                    // 接线：切到额度银行 Tab
                }
            }

            if vm.snapshot.recentEntries.isEmpty {
                EmptyStateView(
                    systemImage: "leaf",
                    title: "今天还没有记录",
                    message: "同步活动或立一次约定后，这里会出现每一笔收支。"
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(vm.snapshot.recentEntries.enumerated()), id: \.element.id) { index, entry in
                        LedgerRow(model: entry)
                        if index < vm.snapshot.recentEntries.count - 1 {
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
        }
    }

    private var footerNote: some View {
        Text("额度只来自今天的身体与专注，不会凭空增加。")
            .font(HelpeFont.caption)
            .foregroundColor(HelpeColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, HelpeSpacing.s2)
    }

    // MARK: 动作

    private func endPactEarly() {
        vm.endPactEarly()
    }

    // MARK: 工具

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M 月 d 日 EEEE"
        return formatter
    }()

    static func greeting(now: Date = Date()) -> String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }
}

// MARK: - 细进度条（仅 Dashboard 使用，不上升为公共组件）

private struct ThinProgressBar: View {
    let value: Double

    private var clamped: Double { min(max(value, 0), 1) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(HelpeColor.border)
                Capsule(style: .continuous)
                    .fill(HelpeColor.accent)
                    .frame(width: max(0, proxy.size.width * clamped))
            }
        }
        .frame(height: 4)
        .animation(HelpeMotion.numeric, value: clamped)
        .accessibilityHidden(true)
    }
}

// MARK: - Mock 数据（接线时整段删除）

extension DashboardSnapshot {

    static let mock = DashboardSnapshot(
        balanceMinutes: 33,
        earnedTodayMinutes: 28,
        spentTodayMinutes: 15,
        rejectedTodayCount: 2,
        runningPact: nil,
        schedulingDegraded: false,
        recentEntries: [
            LedgerRowModel(
                title: "立约预支",
                subtitle: "今天 20:14 · 看朋友动态",
                deltaMinutes: -15,
                systemImage: "hourglass",
                isIncome: false
            ),
            LedgerRowModel(
                title: "运动兑换",
                subtitle: "今天 07:32 · 晨跑 30 分钟",
                deltaMinutes: 15,
                systemImage: "figure.run",
                isIncome: true
            ),
            LedgerRowModel(
                title: "步数兑换",
                subtitle: "今天 07:20 · 8,000 步",
                deltaMinutes: 8,
                systemImage: "shoeprints.fill",
                isIncome: true
            )
        ]
    )

    static let mockRunning = DashboardSnapshot(
        balanceMinutes: 33,
        earnedTodayMinutes: 28,
        spentTodayMinutes: 15,
        rejectedTodayCount: 2,
        runningPact: RunningPactSnapshot(
            id: UUID(),
            purpose: "看朋友动态",
            plannedMinutes: 15,
            startAt: Date().addingTimeInterval(-360),
            endAt: Date().addingTimeInterval(540)
        ),
        schedulingDegraded: true,
        recentEntries: DashboardSnapshot.mock.recentEntries
    )

    static let mockEmpty = DashboardSnapshot(
        balanceMinutes: 0,
        earnedTodayMinutes: 0,
        spentTodayMinutes: 0,
        rejectedTodayCount: 0,
        runningPact: nil,
        schedulingDegraded: false,
        recentEntries: []
    )
}

// MARK: - Preview

struct DashboardView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            DashboardView(vm: DashboardViewModel(env: .preview(), initial: .mock))
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · idle")

            DashboardView(vm: DashboardViewModel(env: .preview(), initial: .mock))
                .preferredColorScheme(.light)
                .previewDisplayName("Light · idle")

            DashboardView(vm: DashboardViewModel(env: .preview(), initial: .mockRunning))
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark · running")

            DashboardView(vm: DashboardViewModel(env: .preview(), initial: .mockEmpty))
                .preferredColorScheme(.light)
                .previewDisplayName("Light · empty")
        }
    }
}
