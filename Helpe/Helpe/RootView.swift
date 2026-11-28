//
//  RootView.swift
//  Helpe（主 App target）
//
//  职责只有两件：
//  1. 决定走「引导」还是「主 Tab」（依据 state.json 的 onboardingCompleted）；
//  2. 把四个功能屏装进 TabView，并承载正念门槛 sheet（pendingGate）。
//
//  接线状态：
//  - 今日：真数据（DashboardTab 持有 DashboardViewModel，onAppear 刷新）；
//  - 额度 / 复盘 / 设置：VM 接线完成后替换（各 View 已是纯 ViewData 契约）；
//  - 门槛：bootstrap 消费 ShieldAction 意图 → sheet(item:) 呈现三档流程；
//  - 引导：完整三页流程在下一轮，当前是占位页。
//
//  视觉纪律（02-visual-design.md）：只用令牌色与令牌间距，不写裸色值/裸字号。
//

import SwiftUI

// MARK: - sheet(item:) 支持

/// `PendingGate` 用 `requestedAt` 作身份（信箱是单条覆盖写，同一时刻至多一封）
extension PendingGate: Identifiable {
    var id: Date { requestedAt }
}

// MARK: - 根视图

struct RootView: View {

    @EnvironmentObject private var container: AppContainer

    var body: some View {
        ZStack {
            HelpeColor.background.ignoresSafeArea()

            if container.isOnboardingCompleted {
                MainTabView()
            } else {
                OnboardingPlaceholderView()
            }
        }
    }
}

// MARK: - 主 Tab

private struct MainTabView: View {

    @EnvironmentObject private var container: AppContainer

    var body: some View {
        TabView {
            DashboardTab(env: container.env)
                .tabItem { Label("今日", systemImage: "sun.horizon") }

            BankTab(env: container.env)
                .tabItem { Label("额度", systemImage: "circle.grid.2x2") }

            ReviewTab(env: container.env)
                .tabItem { Label("复盘", systemImage: "chart.xyaxis.line") }

            SettingsTab(env: container.env)
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
        .tint(HelpeColor.accent)
        // 正念门槛：ShieldAction 写入的意图在 bootstrap 时消费，这里呈现三档流程
        .sheet(item: $container.pendingGate) { gate in
            MindfulGateView(
                data: .make(
                    strength: container.env.settingsRepo.load().gateStrength,
                    targetAppName: Self.appName(from: gate.tokenData)
                ),
                onPass: { container.passGate() },
                onAbandon: { container.abandonGate() }
            )
            .presentationDetents([.large])
        }
    }

    /// 令牌是不透明数据（架构 §10.3），主 App 不解身份；拿不到名字就给通用文案
    private static func appName(from tokenData: Data?) -> String? {
        tokenData == nil ? nil : "目标应用"
    }
}

// MARK: - 今日 Tab（持有 DashboardViewModel；env 由父级传入，StateObject 只取首次值——
//        AppEnvironment 是不可变的装配产物，这一约束安全）

private struct DashboardTab: View {

    @StateObject private var vm: DashboardViewModel

    init(env: AppEnvironment) {
        _vm = StateObject(wrappedValue: DashboardViewModel(env: env, initial: .mock))
    }

    var body: some View {
        DashboardView(vm: vm)
            .onAppear { vm.refresh() }
    }
}

// MARK: - 额度 / 复盘 / 设置 Tab（接线由 ios-coder-vm 交付，签名已现场核对）

private struct BankTab: View {

    @StateObject private var vm: BankViewModel

    init(env: AppEnvironment) {
        _vm = StateObject(wrappedValue: BankViewModel(env: env))
    }

    var body: some View {
        BankView(data: vm.data, onSync: { vm.sync() }, onRetry: { vm.retry() }, onRowTap: { _ in })
            .onAppear { vm.refresh() }
    }
}

private struct ReviewTab: View {

    @StateObject private var vm: ReviewViewModel

    init(env: AppEnvironment) {
        _vm = StateObject(wrappedValue: ReviewViewModel(env: env))
    }

    var body: some View {
        ReviewView(data: vm.data, onModeChange: { vm.setMode($0) }, onRetry: { vm.retry() })
            .onAppear { vm.refresh() }
    }
}

private struct SettingsTab: View {

    @StateObject private var vm: SettingsViewModel
    @State private var route: SettingsRoute?

    init(env: AppEnvironment) {
        _vm = StateObject(wrappedValue: SettingsViewModel(env: env))
    }

    var body: some View {
        NavigationStack {
            SettingsView(
                data: vm.data,
                onTapRow: { route = vm.route(forRowID: $0) },
                onToggleRow: { vm.toggle(rowID: $0, isOn: $1) },
                onRetry: { vm.retry() }
            )
            .navigationDestination(isPresented: Binding(
                get: { route != nil },
                set: { if !$0 { route = nil } }
            )) {
                settingsDestination
            }
        }
        .onAppear { vm.refresh() }
    }

    @ViewBuilder
    private var settingsDestination: some View {
        switch route {
        case .gateStrength:
            GateStrengthSettingsView(
                data: vm.gateStrengthViewData(),
                onSelect: { vm.selectGateStrength(id: $0) },
                onRetry: { vm.retry() }
            )
        case .earnRule:
            EarnRuleSettingsView(
                data: vm.earnRuleViewData(),
                onAdjustRate: vm.adjustRuleRate,
                onAdjustCap: vm.adjustRuleCap,
                onToggleRule: vm.setRuleEnabled,
                onRetry: { vm.retry() }
            )
        case .aliases:
            AliasSettingsView(data: vm.aliasViewData())
        default:
            EmptyStateView(systemImage: "gearshape", title: "尚未实现", message: "这一页在后续轮次接入。")
        }
    }
}

// MARK: - 引导占位（下一轮换成 OnboardingView 三页 + AuthorizationStepView + TargetPickerView）

private struct OnboardingPlaceholderView: View {

    @EnvironmentObject private var container: AppContainer

    var body: some View {
        VStack(alignment: .leading, spacing: HelpeSpacing.s6) {
            Spacer(minLength: HelpeSpacing.s10)

            // 主视觉：一枚圆（母题「静水与呼吸的圆」）
            ZStack {
                Circle()
                    .strokeBorder(HelpeColor.border, lineWidth: 1)
                    .frame(width: 180, height: 180)
                Circle()
                    .fill(HelpeColor.accent.opacity(0.10))
                    .frame(width: 120, height: 120)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: HelpeSpacing.s3) {
                OverlineText(text: "Helpe")
                Text("你的时间不是免费的")
                    .font(HelpeFont.title1)
                    .foregroundColor(HelpeColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("刷 10 分钟，要先走 1000 步。额度只来自今天的身体与专注，不会凭空增加。")
                    .font(HelpeFont.callout)
                    .foregroundColor(HelpeColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: HelpeSpacing.s6)

            VStack(spacing: HelpeSpacing.s3) {
                PrimaryButton(title: "开始使用") {
                    container.completeOnboarding()
                }
                TextButton(title: "先看看（跳过引导）") {
                    container.completeOnboarding()
                }
                .frame(maxWidth: .infinity)
            }

            Text("完整引导与授权流程在下一轮实现；现在进入的是可运行的空壳。")
                .font(HelpeFont.caption)
                .foregroundColor(HelpeColor.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, HelpeSpacing.pageHorizontal)
        .padding(.bottom, HelpeSpacing.s6)
    }
}

// MARK: - Preview

struct RootView_Previews: PreviewProvider {
    static var previews: some View {
        RootView()
            .environmentObject(AppContainer(env: .preview()))
    }
}
