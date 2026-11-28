//
//  NotificationScheduling.swift
//  Shared/Platform
//
//  本地通知（M5：前台/通知触达的秒级兜底）。**唯一允许出现 `UserNotifications` 的文件**。
//
//  注意：通知只是「提醒」，不改 shield 状态（架构 §5.2 M5 一栏），
//  所以通知被拒也不影响核心功能，不抛错、只在事件里记一笔。
//

import Foundation
import UserNotifications

// MARK: - 授权状态（展示用，**不用** UNAuthorizationStatus）

/// 为什么再包一层：`UNAuthorizationStatus` 有 `.provisional` / `.ephemeral` 这些
/// 与「用户到底点过什么」无关的系统细分，直接漏到 ViewData 里，UI 必然要写 `switch` 的
/// `default` 分支去猜；而这个枚举的语义只有一件事——**用户现在能不能收到提醒**。
enum NotificationAuthorizationState: Equatable {
    case notRequested
    case granted
    case denied
}

protocol NotificationScheduling: AnyObject {
    func requestAuthorizationIfNeeded() async
    func schedulePactEndNotice(pactID: UUID, at date: Date, purpose: String)
    func scheduleWarningNotice(pactID: UUID, at date: Date, minutesLeft: Int)
    func cancel(ids: [String])
    /// 当前通知授权状态（`AuthorizationService` 的唯一数据来源）。
    ///
    /// ⚠️ 这条方法的**唯一存在理由**是守住「`import UserNotifications` 只能出现在本文件」这条纪律：
    /// 授权页需要读系统状态，如果它在 `Helpe/Core/AuthorizationService.swift` 里自己 import
    /// `UserNotifications`，那条纪律就退化成注释了。默认实现（`.notRequested`）让
    /// 测试 / 预览实现不必跟着改。
    func authorizationState() async -> NotificationAuthorizationState
}

extension NotificationScheduling {
    /// 默认实现：不知道就当"还没问过"。**不要**默认成 `.granted`——
    /// 那会让授权页把「没问过」显示成「已授权」，用户会以为提醒已经生效。
    func authorizationState() async -> NotificationAuthorizationState { .notRequested }
}

// MARK: - 标识符

enum NotificationID {
    static func pactEnd(pactID: UUID) -> String { "helpe.notice.end.\(pactID.uuidString)" }
    static func pactWarning(pactID: UUID) -> String { "helpe.notice.warning.\(pactID.uuidString)" }
}

// MARK: - 实现

final class LocalNotificationScheduler: NotificationScheduling {

    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func requestAuthorizationIfNeeded() async {
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            Log.app.error("通知授权失败：\(String(describing: error), privacy: .public)")
        }
    }

    func authorizationState() async -> NotificationAuthorizationState {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .granted
        case .denied:
            return .denied
        case .notDetermined:
            return .notRequested
        @unknown default:
            // 未知状态按"没问过"处理：这样授权页会给用户一个重新授权的入口，
            // 而不是显示一个既不能点也不能解释的"已拒绝"
            return .notRequested
        }
    }

    func schedulePactEndNotice(pactID: UUID, at date: Date, purpose: String) {
        let content = UNMutableNotificationContent()
        content.title = "约定结束"
        content.body = purpose.isEmpty
            ? "时间到了，门会在你回到 Helpe 时关闭。"
            : "「\(purpose)」的时间到了。"
        content.sound = .default

        schedule(
            identifier: NotificationID.pactEnd(pactID: pactID),
            content: content,
            at: date
        )
    }

    func scheduleWarningNotice(pactID: UUID, at date: Date, minutesLeft: Int) {
        let content = UNMutableNotificationContent()
        content.title = "还剩 \(minutesLeft) 分钟"
        content.body = "把要做的事做完，或者提前结束把额度退回来。"
        content.sound = .default

        schedule(
            identifier: NotificationID.pactWarning(pactID: pactID),
            content: content,
            at: date
        )
    }

    func cancel(ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    // MARK: 私有

    private func schedule(identifier: String, content: UNNotificationContent, at date: Date) {
        let interval = date.timeIntervalSinceNow
        guard interval > 1 else { return }

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        center.add(request) { error in
            if let error = error {
                Log.app.error("通知排定失败：\(String(describing: error), privacy: .public)")
            }
        }
    }
}

// MARK: - 测试 / 预览实现

final class RecordingNotificationScheduler: NotificationScheduling {

    struct Scheduled: Equatable {
        let identifier: String
        let date: Date
        let title: String
    }

    private(set) var scheduled: [Scheduled] = []
    private(set) var cancelled: [String] = []
    private(set) var authorizationRequested = false
    /// 测试可预设的授权状态（默认 `.notRequested`）
    var state: NotificationAuthorizationState = .notRequested

    func requestAuthorizationIfNeeded() async {
        authorizationRequested = true
    }

    func authorizationState() async -> NotificationAuthorizationState { state }

    func schedulePactEndNotice(pactID: UUID, at date: Date, purpose: String) {
        scheduled.append(Scheduled(identifier: NotificationID.pactEnd(pactID: pactID), date: date, title: "约定结束"))
    }

    func scheduleWarningNotice(pactID: UUID, at date: Date, minutesLeft: Int) {
        scheduled.append(Scheduled(identifier: NotificationID.pactWarning(pactID: pactID), date: date, title: "还剩 \(minutesLeft) 分钟"))
    }

    func cancel(ids: [String]) {
        cancelled.append(contentsOf: ids)
        scheduled.removeAll { ids.contains($0.identifier) }
    }
}
