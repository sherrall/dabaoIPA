//
//  PactScheduling.swift
//  Shared/Platform
//
//  评估窗排定（DeviceActivity）。**唯一允许出现 `DeviceActivity` 的文件**。
//
//  平台事实（架构 §5.1，决定了整个方案形状）：
//  - `intervalStart/End` 只接受 hour+minute（无秒）→ 最小对齐单位 1 分钟；
//  - schedule 的 interval 有系统下限（约 15 分钟）→ **1–14 分钟的精确到期无法用单个窗表达**；
//  - `DeviceActivityEvent` 阈值粒度粗 → 只能当「使用量耗尽」兜底，不能当时钟；
//  - 没有「App 被打开」的通知 API → 正念门槛必须寄生在 Shield 上。
//
//  降级链（明确写死，不留选择）：M1 精确分钟 → M2 15 分钟桶 → 只靠 M4 心跳 + M5 前台。
//  失败必须写 `events.json` 并返回 `degraded`/抛错，**绝不静默吞掉**（这是「到点没屏蔽」投诉的头号成因）。
//

import Foundation
import DeviceActivity
import FamilyControls

// MARK: - 活动命名（每个 Pact 独立命名，才能精确取消）

enum HelpeActivityName {

    static let dailySettle = "helpe.daily.settle"

    static func end(pactID: UUID) -> String { "helpe.pact.end.\(pactID.uuidString)" }
    static func usage(pactID: UUID) -> String { "helpe.usage.\(pactID.uuidString)" }
    static func heartbeat(pactID: UUID, slot: Int) -> String { "helpe.heartbeat.\(pactID.uuidString).\(slot)" }

    static let heartbeatPrefix = "helpe.heartbeat."
    static let usagePrefix = "helpe.usage."
    static let endPrefix = "helpe.pact.end."
}

// MARK: - 协议（架构 §7）

protocol PactScheduling: AnyObject {

    /// 注册 M1→M2→M3 全链，返回实际生效的精度档位（供 UI 提示）
    @discardableResult
    func scheduleEnd(for pact: Pact) throws -> SchedulingPrecision

    func cancelEnd(pactID: UUID) throws
    func startHeartbeat(pactID: UUID, everyMinutes: Int) throws
    func stopHeartbeat(pactID: UUID) throws
    func scheduleDailySettlement() throws
    func cancelAll() throws

    var monitoredActivities: [String] { get }
}

// MARK: - 实现

final class DeviceActivityPactScheduler: PactScheduling {

    /// 心跳窗一次注册几个（覆盖 1 小时，靠每次唤醒/前台滚动续期）
    static let heartbeatSlotCount = 4
    /// 心跳最小间隔（平台下限）
    static let minimumIntervalMinutes = 15
    /// 立约期评估窗的尾部对齐长度（M1）
    static let tailAlignmentMinutes = 15

    private let clock: ClockProviding
    private let selection: SelectionRepository?
    private let events: EventsRepository?
    private let center: DeviceActivityCenter

    init(clock: ClockProviding, selection: SelectionRepository? = nil, events: EventsRepository? = nil) {
        self.clock = clock
        self.selection = selection
        self.events = events
        self.center = DeviceActivityCenter()
    }

    var monitoredActivities: [String] {
        center.activities.map { $0.rawValue }.sorted()
    }

    // MARK: M1 → M2 降级链

    @discardableResult
    func scheduleEnd(for pact: Pact) throws -> SchedulingPrecision {
        let now = clock.now
        let calendar = clock.calendar

        // 重排前先清掉旧窗，避免上一个 Pact 的窗残留 / 同一 Pact 重复注册
        try cancelEnd(pactID: pact.id)

        let usageEvents = makeUsageEvents(pact: pact)

        // ── M1：尾部对齐（intervalStart = endAt - 15min，intervalEnd = endAt）
        if let schedule = Self.exactTailSchedule(now: now, endAt: pact.endAt, calendar: calendar) {
            do {
                try center.startMonitoring(
                    DeviceActivityName(HelpeActivityName.end(pactID: pact.id)),
                    during: schedule,
                    events: usageEvents
                )
                Log.scheduling.notice("M1 精确窗已排定：\(HelpeActivityName.end(pactID: pact.id), privacy: .public)")
                return .exactMinute
            } catch {
                recordDegraded("M1 失败：\(error)")
            }
        }

        // ── M2：15 分钟桶兜底
        if let schedule = Self.bucketedSchedule(now: now, startAt: pact.startAt, endAt: pact.endAt, calendar: calendar) {
            do {
                try center.startMonitoring(
                    DeviceActivityName(HelpeActivityName.end(pactID: pact.id)),
                    during: schedule,
                    events: usageEvents
                )
                Log.scheduling.notice("M2 15 分钟桶窗已排定：\(HelpeActivityName.end(pactID: pact.id), privacy: .public)")
                return .bucketed15
            } catch {
                recordDegraded("M2 失败：\(error)")
            }
        }

        // ── 只剩 M4 心跳 + M5 前台：明确告知 UI（degraded）
        recordDegraded("M1/M2 均失败，仅剩心跳与前台回收")
        return .degraded
    }

    func cancelEnd(pactID: UUID) throws {
        let names = center.activities.filter {
            $0.rawValue == HelpeActivityName.end(pactID: pactID)
                || $0.rawValue == HelpeActivityName.usage(pactID: pactID)
        }
        if !names.isEmpty {
            center.stopMonitoring(Array(names))
        }
    }

    // MARK: M4 心跳（滚动注册，覆盖未来 1 小时）

    func startHeartbeat(pactID: UUID, everyMinutes: Int) throws {
        let interval = max(Self.minimumIntervalMinutes, everyMinutes)
        let calendar = clock.calendar
        let now = clock.now

        try stopHeartbeat(pactID: pactID)

        var successCount = 0
        for slot in 0..<Self.heartbeatSlotCount {
            let offset = Double((slot + 1) * interval) * 60
            let start = now.addingTimeInterval(offset)
            let end = start.addingTimeInterval(Double(interval) * 60)
            guard let schedule = Self.windowSchedule(from: start, to: end, calendar: calendar) else { continue }
            do {
                try center.startMonitoring(
                    DeviceActivityName(HelpeActivityName.heartbeat(pactID: pactID, slot: slot)),
                    during: schedule,
                    events: [:]
                )
                successCount += 1
            } catch {
                recordDegraded("心跳窗 slot \(slot) 失败：\(error)")
            }
        }

        guard successCount > 0 else {
            throw AppError.platform(.schedulingFailed(underlying: "心跳窗全部注册失败"))
        }
        Log.scheduling.notice("心跳窗已注册 \(successCount, privacy: .public) 个（每 \(interval, privacy: .public) 分钟）")
    }

    func stopHeartbeat(pactID: UUID) throws {
        let prefix = "\(HelpeActivityName.heartbeatPrefix)\(pactID.uuidString)."
        let names = center.activities.filter { $0.rawValue.hasPrefix(prefix) }
        if !names.isEmpty {
            center.stopMonitoring(Array(names))
        }
    }

    // MARK: 日切窗

    func scheduleDailySettlement() throws {
        cancelDailySettlement()
        var start = DateComponents()
        start.hour = 3
        start.minute = 0
        var end = DateComponents()
        end.hour = 3
        end.minute = 5

        let schedule = DeviceActivitySchedule(
            intervalStart: start,
            intervalEnd: end,
            repeats: true
        )
        do {
            try center.startMonitoring(DeviceActivityName(HelpeActivityName.dailySettle), during: schedule, events: [:])
        } catch {
            recordDegraded("日切窗注册失败：\(error)")
            throw AppError.platform(.schedulingFailed(underlying: "日切窗注册失败"))
        }
    }

    func cancelAll() throws {
        let names = center.activities
        if !names.isEmpty {
            center.stopMonitoring(Array(names))
        }
    }

    // MARK: 私有

    private func cancelDailySettlement() {
        let names = center.activities.filter { $0.rawValue == HelpeActivityName.dailySettle }
        if !names.isEmpty {
            center.stopMonitoring(Array(names))
        }
    }

    /// M3：目标应用的「使用达 1 分钟」阈值事件（语义最优，与真实使用挂钩）
    private func makeUsageEvents(pact: Pact) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
        guard let selection = selection,
              let loaded = try? selection.load() else { return [:] }

        guard !loaded.applicationTokens.isEmpty
            || !loaded.categoryTokens.isEmpty
            || !loaded.webDomainTokens.isEmpty else { return [:] }

        var threshold = DateComponents()
        threshold.minute = 1

        let event = DeviceActivityEvent(
            applications: loaded.applicationTokens,
            categories: loaded.categoryTokens,
            webDomains: loaded.webDomainTokens,
            threshold: threshold
        )
        return [DeviceActivityEvent.Name(HelpeActivityName.usage(pactID: pact.id)): event]
    }

    private func recordDegraded(_ detail: String) {
        Log.scheduling.error("调度降级：\(detail, privacy: .public)")
        guard let events = events else { return }
        do {
            try events.append(
                HelpeEvent(
                    kind: .schedulingDegraded,
                    logicalDay: clock.dateKey(for: clock.now),
                    createdAt: clock.now,
                    detail: String(detail.prefix(120))
                )
            )
        } catch {
            // 连事件都写不进去：只留 os_log（这里再抛会掩盖真正原因）
            Log.scheduling.fault("调度降级事件写入失败：\(String(describing: error), privacy: .public)")
        }
    }

    // MARK: 时间窗构造（纯函数，便于单测）

    /// M1：`[endAt - 15min, endAt]`，两端对齐到分钟；起点若已过去则返回 nil（交回 M2）
    static func exactTailSchedule(now: Date, endAt: Date, calendar: Calendar) -> DeviceActivitySchedule? {
        let tailStart = endAt.addingTimeInterval(-Double(tailAlignmentMinutes) * 60)
        let alignedStart = ceilToMinute(tailStart)
        let alignedEnd = max(ceilToMinute(endAt), alignedStart.addingTimeInterval(60))

        guard alignedStart > now else { return nil }
        guard alignedEnd > alignedStart else { return nil }

        return windowSchedule(from: alignedStart, to: alignedEnd, calendar: calendar)
    }

    /// M2：`[floor(startAt, 15min), ceil(endAt, 15min)]`；起点已过去则从下一个 15 分钟桶开始
    static func bucketedSchedule(now: Date, startAt: Date, endAt: Date, calendar: Calendar) -> DeviceActivitySchedule? {
        let bucket: TimeInterval = 15 * 60
        var alignedStart = floorToBucket(startAt, bucket: bucket)
        if alignedStart <= now {
            alignedStart = ceilToBucket(now.addingTimeInterval(60), bucket: bucket)
        }
        var alignedEnd = ceilToBucket(max(endAt, alignedStart.addingTimeInterval(60)), bucket: bucket)
        if alignedEnd <= alignedStart {
            alignedEnd = alignedStart.addingTimeInterval(bucket)
        }
        return windowSchedule(from: alignedStart, to: alignedEnd, calendar: calendar)
    }

    /// 绝对时间窗 → `DeviceActivitySchedule`（非重复；只给到分钟）
    static func windowSchedule(from start: Date, to end: Date, calendar: Calendar) -> DeviceActivitySchedule? {
        let safeEnd = end > start ? end : start.addingTimeInterval(60)
        let startComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        let endComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: safeEnd)

        guard startComponents.hour != nil, endComponents.hour != nil else { return nil }

        return DeviceActivitySchedule(
            intervalStart: startComponents,
            intervalEnd: endComponents,
            repeats: false
        )
    }

    static func ceilToMinute(_ date: Date) -> Date {
        let seconds = date.timeIntervalSince1970
        return Date(timeIntervalSince1970: (seconds / 60).rounded(.up) * 60)
    }

    static func floorToBucket(_ date: Date, bucket: TimeInterval) -> Date {
        let seconds = date.timeIntervalSince1970
        return Date(timeIntervalSince1970: (seconds / bucket).rounded(.down) * bucket)
    }

    static func ceilToBucket(_ date: Date, bucket: TimeInterval) -> Date {
        let seconds = date.timeIntervalSince1970
        return Date(timeIntervalSince1970: (seconds / bucket).rounded(.up) * bucket)
    }
}

// MARK: - 测试 / 预览实现

final class InMemoryPactScheduler: PactScheduling {

    private(set) var scheduled: [UUID: SchedulingPrecision] = [:]
    private(set) var heartbeats: Set<UUID> = []
    private(set) var dailySettlementScheduled = false
    private(set) var cancelAllCount = 0
    private var activityNames: Set<String> = []

    /// 注入失败（验证降级链）：为 nil 表示不失败
    var endFailure: AppError?
    var heartbeatFailure: AppError?

    var monitoredActivities: [String] { activityNames.sorted() }

    func scheduleEnd(for pact: Pact) throws -> SchedulingPrecision {
        if let failure = endFailure {
            record(name: HelpeActivityName.end(pactID: pact.id))
            scheduled[pact.id] = .degraded
            throw failure
        }
        record(name: HelpeActivityName.end(pactID: pact.id))
        let precision = scheduled[pact.id] ?? .exactMinute
        scheduled[pact.id] = precision
        return precision
    }

    func cancelEnd(pactID: UUID) throws {
        activityNames.remove(HelpeActivityName.end(pactID: pactID))
    }

    func startHeartbeat(pactID: UUID, everyMinutes: Int) throws {
        if let failure = heartbeatFailure { throw failure }
        heartbeats.insert(pactID)
        record(name: HelpeActivityName.heartbeat(pactID: pactID, slot: 0))
    }

    func stopHeartbeat(pactID: UUID) throws {
        heartbeats.remove(pactID)
    }

    func scheduleDailySettlement() throws {
        dailySettlementScheduled = true
        record(name: HelpeActivityName.dailySettle)
    }

    func cancelAll() throws {
        cancelAllCount += 1
        activityNames.removeAll()
        scheduled.removeAll()
        heartbeats.removeAll()
        dailySettlementScheduled = false
    }

    /// 测试用：预设下一次排定返回的精度
    func setPrecision(_ precision: SchedulingPrecision, for pactID: UUID) {
        scheduled[pactID] = precision
    }

    private func record(name: String) {
        activityNames.insert(name)
    }
}
