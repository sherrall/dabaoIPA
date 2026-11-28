//
//  EventsRepository.swift
//  Shared/Repositories
//
//  `events.json` 的门面：所有「非账本事件」都从这里进（架构 §7）。
//  底层是 `EventLogWriter`（环形 200 条），本层只做过滤与判定。
//
//  ⚠️ `appendWithoutLock` 只允许在 `RuntimeStateRepository.mutate` 的临界区内调用：
//  普通 `append` 内部会拿 `.state` 大锁，临界区内再拿同一把锁必抛 `lockReentrancy`。
//

import Foundation

protocol EventsRepository: AnyObject {
    /// 加锁追加（锁外使用）
    func append(_ event: HelpeEvent) throws
    /// 无锁追加（**仅限** `mutate` 临界区内使用，保证事件与状态变更是同一次原子写盘）
    func appendWithoutLock(_ event: HelpeEvent) throws
    /// 便捷：自动补 logicalDay 与 createdAt
    func record(kind: HelpeEvent.Kind, detail: String) throws
    func events(ofKind kind: HelpeEvent.Kind, since: Date) throws -> [HelpeEvent]
    func count(ofKind kind: HelpeEvent.Kind, logicalDay: String) throws -> Int
    /// 供复盘 / 调试取最近事件
    func recent(limit: Int) throws -> [HelpeEvent]
}

extension EventsRepository {
    func record(kind: HelpeEvent.Kind) throws {
        try record(kind: kind, detail: "")
    }
}

final class JSONEventsRepository: EventsRepository {

    private let writer: EventLogWriter
    private let clock: ClockProviding

    init(storage: FileStoring, clock: ClockProviding) {
        self.writer = EventLogWriter(storage: storage)
        self.clock = clock
    }

    func append(_ event: HelpeEvent) throws {
        try writer.append(event)
    }

    func appendWithoutLock(_ event: HelpeEvent) throws {
        try writer.appendWithoutLock(event)
    }

    /// 便捷：自动补 logicalDay 与 createdAt（业务层不需要自己算日期）
    func record(kind: HelpeEvent.Kind, detail: String) throws {
        let now = clock.now
        try writer.append(
            HelpeEvent(
                kind: kind,
                logicalDay: clock.dateKey(for: now),
                createdAt: now,
                detail: detail
            )
        )
    }

    func events(ofKind kind: HelpeEvent.Kind, since: Date) throws -> [HelpeEvent] {
        try writer.all()
            .filter { $0.kind == kind && $0.createdAt >= since }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func count(ofKind kind: HelpeEvent.Kind, logicalDay: String) throws -> Int {
        try writer.count(ofKind: kind, logicalDay: logicalDay)
    }

    func recent(limit: Int) throws -> [HelpeEvent] {
        guard limit > 0 else { return [] }
        return Array(try writer.all().suffix(limit).reversed())
    }
}

// MARK: - 空实现（预览 / 单元测试可选）

final class NoopEventsRepository: EventsRepository {

    private var storage: [HelpeEvent] = []
    private let clock: ClockProviding

    init(clock: ClockProviding) {
        self.clock = clock
    }

    func append(_ event: HelpeEvent) throws {
        storage.append(event)
        if storage.count > EventLogWriter.maxCount {
            storage.removeFirst(storage.count - EventLogWriter.maxCount)
        }
    }

    func appendWithoutLock(_ event: HelpeEvent) throws {
        try append(event)
    }

    func record(kind: HelpeEvent.Kind, detail: String) throws {
        let now = clock.now
        try append(HelpeEvent(kind: kind, logicalDay: clock.dateKey(for: now), createdAt: now, detail: detail))
    }

    func events(ofKind kind: HelpeEvent.Kind, since: Date) throws -> [HelpeEvent] {
        storage.filter { $0.kind == kind && $0.createdAt >= since }
    }

    func count(ofKind kind: HelpeEvent.Kind, logicalDay: String) throws -> Int {
        storage.filter { $0.kind == kind && $0.logicalDay == logicalDay }.count
    }

    func recent(limit: Int) throws -> [HelpeEvent] {
        guard limit > 0 else { return [] }
        return Array(storage.suffix(limit).reversed())
    }
}
