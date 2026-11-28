//
//  AuthorizationService.swift
//  Helpe/Core（**仅主 App target 编译**）
//
//  三类权限的唯一状态来源：屏幕使用时间（FamilyControls，必需）、健康数据（可选）、通知（可选）。
//
//  ## 这一层要解决的三件事
//
//  1. **展示枚举与系统枚举绝缘**。UI 只看到 `AuthorizationDisplayState`，
//     永远不需要 `switch` 一个 `@unknown default` 去猜 `UNAuthorizationStatus.provisional` 该怎么显示。
//     （`AuthorizationDisplayState` 与 `AuthorizationRowID` 已定义在
//      `Helpe/Features/Onboarding/AuthorizationStepViewData.swift`，本文件**不重复定义**；
//      重复定义会直接编译失败 —— 同 target 内同名类型。）
//
//  2. **`refresh()` 是必须的，不是可选的**。
//     真机上的真实路径是：用户在授权页被拒 → 点「去系统设置」→ 改完 → 切回 App。
//     `scenePhase → .active` 时如果没人重查，页面还停在「已拒绝」，用户会以为没生效，
//     然后反复点、反复进设置。这个 bug **只在真机出现**（模拟器上你总是从 .task 重新进页面）。
//
//  3. **可选项被拒不许冒泡成「功能坏了」**。
//     健康 / 通知被拒 → 只是少一种赚法或少一句提醒，记账、立约、拦截照常。
//     所以 `request(_:)` **永不抛错**：失败只记一条 `degradationNote`，UI 拿它当一句话说明。
//
//  ## HealthKit 的一条硬事实（不要试图"修"它）
//
//  HealthKit 对**读权限**是刻意不可探测的：`authorizationStatus(for:)` 对读类型返回
//  `.notDetermined` / `.sharingDenied`，无法区分"用户拒绝了读"和"还没问过"。
//  唯一可用的信号是 `getRequestStatusForAuthorization` 的「问过 / 没问过」。
//  所以本文件里的 `granted` 对健康数据的真实含义是**「已经问过了」**，
//  不是「用户一定给了」。真正的判定只能等查询返回空数据（见 `HealthKitService`）。
//  对此我们选择：宁可显示得乐观一点（用户点过授权），也不要显示一个永远变不成"已授权"的拒绝态。
//

import Foundation
import FamilyControls

// MARK: - 服务接口（架构 §7）

/// ⚠️ 只有主 App 持有；三个扩展不实现、不引用。
protocol AuthorizationServicing: AnyObject {

    /// 同步返回**上一次刷新**的结果（不阻塞 UI）。
    /// 需要在 `task` / `onAppear` / `scenePhase == .active` 时先 `refresh()` 一次。
    func status(for id: String) -> AuthorizationDisplayState

    /// 发起一次系统授权请求。**永不抛错**（见文件头第 3 条）。
    func request(_ id: String) async

    /// 重查全部三类权限并写入本地缓存。
    func refreshStatuses() async

    /// 必需项是否还没拿到。
    /// 判据**必须**来自 `AuthorizationRowID` 白名单，不得遍历"所有行"——
    /// 否则将来把通知挪进必需组（或把屏幕使用时间挪出去）时，这里会静默跟着变。
    func isBlockingIncomplete() -> Bool
}

extension AuthorizationServicing {
    /// 回前台专用别名：`scenePhase == .active` 时调它。
    ///
    /// 保留两个名字是刻意的：`refresh()` 读起来是"刷新一下"（调用点就在 scenePhase 旁边），
    /// 而 `refreshStatuses()` 是架构 §7 定的协议名。实现只有一份。
    func refresh() async {
        await refreshStatuses()
    }
}

/// 健康授权探测的窄接口。
///
/// 为什么不让 `AuthorizationService` 直接依赖 `HealthDataProviding`：后者是"取数据"的接口，
/// 没有"你是问了还是没问"这个概念。加在这里而不是加进 `Shared/Platform/HealthDataProviding.swift`，
/// 是因为扩展也要编译那个文件，而"授权状态"只在主 App 有意义。
protocol HealthAuthorizationProbing: AnyObject {
    var isAvailable: Bool { get }
    /// 永不抛错：拿不到就返回 `.notRequested`。
    func healthAuthorizationDisplayState() async -> AuthorizationDisplayState
    /// 发起系统授权面板。**永不抛错**：拒绝/中断都只体现在随后读到的状态里。
    ///
    /// 为什么放在这里而不是让 `AuthorizationService` 也依赖 `HealthDataProviding`：
    /// 那个协议的语义是"取数据"，它没有"请把面板弹出来"这件事。
    func requestHealthAuthorization() async
    /// 最近一次授权失败的短描述（nil = 没有失败记录）。
    /// v1.0.2：伪签名环境下 HealthKit 可能因缺 entitlement 而失败，
    /// 用户必须能看到真实原因，而不是一句泛泛的"没能完成"。
    var lastAuthorizationErrorText: String? { get }
}

extension HealthAuthorizationProbing {
    /// 默认实现：没有错误记录（测试替身不必逐个补齐）。
    var lastAuthorizationErrorText: String? { nil }
}

// MARK: - 实现

final class AuthorizationService: AuthorizationServicing {

    /// 只依赖窄接口（不依赖 `HealthKitService` 具体类型，便于测试替换）
    private let notifications: NotificationScheduling?
    private let health: HealthAuthorizationProbing?

    private let lock = NSLock()
    private var statuses: [String: AuthorizationDisplayState]
    /// 每一项最近一次失败的短描述（**只在 UI 里当一句话说明用**，不参与任何判定）
    private var notes: [String: String]

    /// 必需项白名单：屏幕使用时间为空 = 屏蔽能力归零（架构 §5.4 / F5）
    private let requiredIDs: [String] = [AuthorizationRowID.screenTime]

    init(
        notifications: NotificationScheduling? = nil,
        health: HealthAuthorizationProbing? = nil
    ) {
        self.notifications = notifications
        self.health = health
        // 初始一律「还没问过」。**不要**在这里同步读系统状态：
        // 构造函数会被 UI 在 `init` 阶段调用，而通知状态查询是 async 的；
        // 用一个"猜"的初值（比如 .denied）会让首帧闪一下"已拒绝"。
        self.statuses = [
            AuthorizationRowID.screenTime: .notRequested,
            AuthorizationRowID.health: .notRequested,
            AuthorizationRowID.notifications: .notRequested
        ]
        self.notes = [:]
    }

    // MARK: 同步读

    func status(for id: String) -> AuthorizationDisplayState {
        lock.lock()
        defer { lock.unlock() }
        return statuses[id] ?? .notRequested
    }

    func isBlockingIncomplete() -> Bool {
        requiredIDs.contains { status(for: $0) != .granted }
    }

    /// 这一项"能不能用"的一句话说明；nil 表示没有需要说明的降级。
    ///
    /// 只有**可选项**会返回文案：必需项被拒由授权页的 `SeverityBanner(.critical)` 承担，
    /// 那是另一套视觉（`AuthorizationStepViewData.deniedNoteText`），不要在这里重复。
    func degradationNote(for id: String) -> String? {
        lock.lock()
        let note = notes[id]
        let state = statuses[id] ?? .notRequested
        lock.unlock()

        guard state == .denied || note != nil else { return nil }
        switch id {
        case AuthorizationRowID.health:
            return "健康数据没开启，少一种赚法，其他照常。"
        case AuthorizationRowID.notifications:
            return "不会提醒你，其他功能照常。"
        default:
            return nil
        }
    }

    // MARK: 请求

    func request(_ id: String) async {
        switch id {
        case AuthorizationRowID.screenTime:
            await requestScreenTimeAuthorization()
        case AuthorizationRowID.health:
            await requestHealthAuthorization()
        case AuthorizationRowID.notifications:
            await requestNotificationAuthorization()
        default:
            // 未知 id：不猜测、不请求，也不抛错（调用方传错了不该让用户看到报错）
            Log.app.error("未知的授权项 id：\(id, privacy: .public)")
        }
        // 请求之后一律重查：FamilyControls 的弹窗结果在 completion 里不一定可靠，
        // 以"再问一次系统"为唯一真相来源。
        await refreshStatuses()
    }

    private func requestScreenTimeAuthorization() async {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            clearNote(for: AuthorizationRowID.screenTime)
        } catch {
            // 常见原因：弹窗被系统中断、App 在弹窗期间被切走。
            // 这不是「功能坏了」，只是「这一次没问成」，所以只留一句可重试的说明。
            recordNote(for: AuthorizationRowID.screenTime, "授权没有完成，可以再试一次。")
            Log.app.error("屏幕使用时间授权失败：\(String(describing: error), privacy: .public)")
        }
    }

    private func requestHealthAuthorization() async {
        guard let health = health, health.isAvailable else {
            // 设备不支持 HealthKit（部分 iPad / 未带健康数据）：
            // 静默降级 —— 用户没有任何操作可以让它变好，弹说明只会制造无力感。
            recordNote(for: AuthorizationRowID.health, "这台设备上健康数据不可用。")
            return
        }
        // 真正的弹窗在 `HealthKitService` 里（它持有全局唯一的 HKHealthStore）。
        // 它自己不抛错，但会把失败原因写到 lastAuthorizationErrorText。
        await health.requestHealthAuthorization()
        // 请求后以状态为准：弹窗没弹出来（伪签名环境 HealthKit entitlement
        // 可能不生效）也要给用户一句**带真实原因**的话，而不是让行永远停在「稍后」。
        if await health.healthAuthorizationDisplayState() == .granted {
            clearNote(for: AuthorizationRowID.health)
        } else if let errorText = health.lastAuthorizationErrorText {
            recordNote(for: AuthorizationRowID.health, "健康授权失败：\(errorText)。其它功能照常。")
        } else {
            recordNote(for: AuthorizationRowID.health, "健康授权没能完成——当前安装方式可能不支持健康数据。其它功能照常。")
        }
    }

    private func requestNotificationAuthorization() async {
        guard let notifications = notifications else {
            recordNote(for: AuthorizationRowID.notifications, "通知功能不可用。")
            return
        }
        await notifications.requestAuthorizationIfNeeded()
        clearNote(for: AuthorizationRowID.notifications)
    }

    // MARK: 刷新

    func refreshStatuses() async {
        var fresh: [String: AuthorizationDisplayState] = [:]
        fresh[AuthorizationRowID.screenTime] = screenTimeState()

        if let health = health {
            fresh[AuthorizationRowID.health] = await health.healthAuthorizationDisplayState()
        } else {
            fresh[AuthorizationRowID.health] = .notRequested
        }

        if let notifications = notifications {
            fresh[AuthorizationRowID.notifications] = Self.displayState(for: await notifications.authorizationState())
        } else {
            fresh[AuthorizationRowID.notifications] = .notRequested
        }

        lock.lock()
        statuses.merge(fresh) { _, new in new }
        lock.unlock()
    }

    // MARK: 系统枚举 → 展示枚举（唯一的映射点）

    private func screenTimeState() -> AuthorizationDisplayState {
        switch AuthorizationCenter.shared.authorizationStatus {
        case .approved:
            return .granted
        case .denied:
            return .denied
        case .notDetermined:
            return .notRequested
        @unknown default:
            // 未知状态按「还没问过」：这样按钮仍然可点，用户有路可走
            return .notRequested
        }
    }

    private static func displayState(for state: NotificationAuthorizationState) -> AuthorizationDisplayState {
        switch state {
        case .granted: return .granted
        case .denied: return .denied
        case .notRequested: return .notRequested
        }
    }

    // MARK: 说明文案

    private func recordNote(for id: String, _ text: String) {
        lock.lock()
        notes[id] = text
        lock.unlock()
    }

    private func clearNote(for id: String) {
        lock.lock()
        notes.removeValue(forKey: id)
        lock.unlock()
    }
}
