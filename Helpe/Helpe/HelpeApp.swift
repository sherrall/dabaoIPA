//
//  HelpeApp.swift
//  Helpe（主 App target）
//
//  @main + 依赖容器注入（架构 §8 的 iOS 16 写法）。
//  ⚠️ 这里**不用** `@Environment(AppEnvironment.self)`（iOS 17 API），
//     而是 `@StateObject AppContainer: ObservableObject` + `.environmentObject`。
//  ⚠️ `onChange(of:)` 用 **iOS 16 单参数闭包**，不要写 iOS 17 的 `{ old, new in }`。
//

import SwiftUI
import Combine

// MARK: - 容器（唯一 ObservableObject 壳）

@MainActor
final class AppContainer: ObservableObject {

    let env: AppEnvironment
    /// 授权态（F1）。`scenePhase == .active` 时随 bootstrap 一起刷新——
    /// 用户去系统设置授权完切回来，这里不主动查，页面就永远停在旧状态。
    /// ⚠️ 必须注入 health / notifications 真实实现：不传的话授权页的健康行
    ///     会永远停在「设备不可用」，健康授权面板永远弹不出来。
    let authorization: AuthorizationService

    /// 深链接（下一轮：helpe://gate 进入正念门槛）
    @Published var pendingDeepLink: URL?
    /// 引导是否完成（RootView 据此决定走哪条路）
    @Published var isOnboardingCompleted: Bool
    /// ShieldAction 写的意图（下一轮接 MindfulGateView）
    @Published var pendingGate: PendingGate?
    /// 上一次 Bootstrap 的错误（仅用于设置页的「诊断」入口，不弹窗打扰）
    @Published var lastBootstrapErrors: [String] = []
    /// 最近一次自愈报告（诊断用）
    @Published var lastReconciliation: ReconciliationReport?

    /// 生产装配走 `liveWithHealthKit()`（HealthKitService 只编进主 App，见 Helpe/Core/HealthKitService.swift）
    init(env: AppEnvironment = .liveWithHealthKit()) {
        self.env = env
        self.authorization = AuthorizationService(
            notifications: env.notifications,
            health: env.health as? HealthAuthorizationProbing
        )
        self.isOnboardingCompleted = env.runtime.snapshot().onboardingCompleted
    }

    // MARK: 启动 / 回前台

    /// 幂等：`scenePhase == .active` 每次都跑（Monitor 改了文件，主 App 必须主动重读）
    func bootstrap() {
        // 文件 IO 只在启动/回前台各一次，量级 < 50 KB，直接在主线程跑以保证顺序确定；
        // TODO(下一轮)：若启动耗时超过 50 ms，改为 detached 任务 + 主线程回投。
        let report = AppBootstrap(env: env).run()
        pendingGate = report.pendingGate
        lastBootstrapErrors = report.errors
        lastReconciliation = report.reconciliation
        refreshFromDisk()
        // 授权查询是 async（HealthKit 往返），不阻塞 bootstrap 的同步路径
        Task { await authorization.refresh() }
        Log.app.notice("Bootstrap 完成（errors=\(report.errors.count, privacy: .public)）")
    }

    /// 从磁盘重读所有展示用状态（JSON 方案没有响应式数据流，必须主动刷新）
    func refreshFromDisk() {
        isOnboardingCompleted = env.runtime.snapshot().onboardingCompleted
    }

    // MARK: 正念门槛

    /// 用户通过门槛：清意图信箱（幂等收尾）+ 关门口
    func passGate() {
        env.gateIntent.clear()
        pendingGate = nil
    }

    /// 用户放弃进入：记事件 + 清意图信箱 + 关门口（不扣任何额度）
    func abandonGate() {
        try? env.eventsRepo.record(kind: .gateAbandoned, detail: "gate.abandon")
        env.gateIntent.clear()
        pendingGate = nil
    }

    // MARK: 引导

    func completeOnboarding() {
        do {
            try env.runtime.mutate { state in
                state.onboardingCompleted = true
            }
        } catch {
            Log.app.error("写引导完成标记失败：\(String(describing: error), privacy: .public)")
        }
        isOnboardingCompleted = true
        // v1.0.2 修复：引导完成**立即**跑一次 bootstrap——用户刚选好的目标应用
        // 马上就要挂上 noPact 门。之前不调用的话，门要等下一次冷启动才挂上，
        // 表现为「引导一结束，打开被选中的 App 毫无反应」。
        bootstrap()
    }

    // MARK: 深链接

    func handle(url: URL) {
        pendingDeepLink = url
        guard let route = DeepLink.parse(url) else { return }
        switch route {
        case .gate, .pact, .bank, .settings, .unknown:
            // 下一轮：切 Tab / 弹门口。本轮只记录。
            Log.app.notice("收到深链接：\(url.absoluteString, privacy: .public)")
        }
    }
}

// MARK: - App

@main
struct HelpeApp: App {

    @StateObject private var container = AppContainer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(container)
                .tint(HelpeColor.accent)
                .onAppear {
                    // 首次进入也要跑一次（onChange 在某些冷启动路径下不触发）
                    container.bootstrap()
                }
                .onOpenURL { url in
                    container.handle(url: url)
                }
                // ⚠️ iOS 16 单参数版本；iOS 17 的双参数写法会编译失败（本项目最低 16.0）
                .onChange(of: scenePhase) { phase in
                    guard phase == .active else { return }
                    container.bootstrap()
                }
        }
    }
}
