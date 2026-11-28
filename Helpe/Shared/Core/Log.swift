//
//  Log.swift
//  Shared/Core
//
//  1. `Log`：os_log 分级日志（4 个进程共用同一 subsystem，方便 Console.app 过滤）；
//  2. `EventLogWriter`：`data/events.json` 的环形审计写入器（保留最近 200 条）。
//
//  纪律：
//  - `events.json` **不进账本**、不参与任何额度计算；`detail` 不允许含健康原始数据；
//  - `append` 内部拿 `.state` 大锁，**离环上限 200 条**是为了让每次追写的代价可控：
//    2000 条时每次 append 要 decode+encode+原子写 ≈ 300 KB（外加一次 `.bak` 写），
//    而这条路径跑在 ShieldAction（2 s 预算）与 Monitor（每次唤醒）的热路径上。
//  - 若已在 `mutate` 的临界区内，**只能**用 `appendWithoutLock`，否则必抛 `lockReentrancy`。
//

import Foundation
import os

// MARK: - 分级日志

enum Log {

    private static let subsystem = "local.helpe"

    /// 存储层（锁、原子写、.bak 回退）
    static let storage = Logger(subsystem: subsystem, category: "storage")
    /// 账本（append / index / verify）
    static let ledger = Logger(subsystem: subsystem, category: "ledger")
    /// 立约状态机
    static let pact = Logger(subsystem: subsystem, category: "pact")
    /// 屏蔽下发与不变量纠正
    static let shield = Logger(subsystem: subsystem, category: "shield")
    /// DeviceActivity 排定与降级
    static let scheduling = Logger(subsystem: subsystem, category: "scheduling")
    /// 日切
    static let dayCycle = Logger(subsystem: subsystem, category: "dayCycle")
    /// 自愈
    static let reconciler = Logger(subsystem: subsystem, category: "reconciler")
    /// 引导 / 授权 / UI 生命周期
    static let app = Logger(subsystem: subsystem, category: "app")
}

// MARK: - 事件环形写入器

/// `events.json` 的唯一读写入口。
/// `append` 叠加了 `.state` 大锁（与其它写事务同一把），因此**不得在已持有 state 锁的临界区内调用**；
/// 临界区内请用 `appendWithoutLock`。
final class EventLogWriter {

    /// 环形上限（架构 §2.2 原文 2000；按第 1 批审阅建议 4 降到 200：
    /// 这些事件本来就是「给人看的最近记录」，而 2000 条会让每次追写都重写整份文件）
    static let maxCount = 200

    private let storage: FileStoring

    init(storage: FileStoring) {
        self.storage = storage
    }

    func append(_ event: HelpeEvent, maxCount: Int = EventLogWriter.maxCount) throws {
        try storage.withLock(.state) {
            try appendCore(event, maxCount: maxCount)
        }
    }

    /// ⚠️ 仅供 `RuntimeStateRepository.mutate` 临界区内使用（与 `upsertWithoutLock` 对称）。
    /// 事件与状态变更因此是同一次原子写盘，不会出现「改了状态但没留痕」。
    func appendWithoutLock(_ event: HelpeEvent, maxCount: Int = EventLogWriter.maxCount) throws {
        try appendCore(event, maxCount: maxCount)
    }

    func all() throws -> [HelpeEvent] {
        (try storage.read([HelpeEvent].self, Paths.eventsFile)) ?? []
    }

    func replaceAll(_ events: [HelpeEvent], maxCount: Int = EventLogWriter.maxCount) throws {
        try storage.withLock(.state) {
            let trimmed = events.count > maxCount ? Array(events.suffix(maxCount)) : events
            try storage.write(trimmed, to: Paths.eventsFile)
        }
    }

    func count(ofKind kind: HelpeEvent.Kind, logicalDay: String) throws -> Int {
        let events = try all()
        return events.filter { $0.kind == kind && $0.logicalDay == logicalDay }.count
    }

    // MARK: 私有

    private func appendCore(_ event: HelpeEvent, maxCount: Int) throws {
        var events = (try storage.read([HelpeEvent].self, Paths.eventsFile)) ?? []
        events.append(event)
        if events.count > maxCount {
            events.removeFirst(events.count - maxCount)
        }
        try storage.write(events, to: Paths.eventsFile)
    }
}
