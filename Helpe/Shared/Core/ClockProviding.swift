//
//  ClockProviding.swift
//  Shared/Core
//
//  时间必须可注入（架构 §8 可测试性第 1 条）：
//  Service / Repository 里出现 `Date()` / `Calendar.current` / `DateFormatter()`
//  一律视为缺陷（`SystemClock` 与 `FakeClock` 除外）。
//
//  逻辑日边界 = **03:00**（不是 00:00）：`dateKey(for: 2026-11-28 02:30) = "2026-11-27"`。
//

import Foundation

protocol ClockProviding {
    var now: Date { get }
    /// `.current` 固化时区，测试可换成固定时区
    var calendar: Calendar { get }
    /// 逻辑日 key：以 03:00 为界（02:59 属于前一天），"yyyy-MM-dd"，en_US_POSIX
    func dateKey(for date: Date) -> String
    func startOfLogicalDay(containing date: Date) -> Date
    func secondsBetween(_ a: Date, _ b: Date) -> Double

    /// **只判回拨，不判前跳**（架构 §10.2 第 6 条，v1.4 定稿）。
    ///
    /// - Parameter highestObserved: 迄今观测到的最大墙钟（持久化在 `state.json`）
    /// - Parameter tolerance: 容差（默认 60 s，NTP 校准远小于它）
    /// - Returns: 回拨的秒数（正数）；在容差内返回 nil
    ///
    /// 为什么不判前跳：往前跳只会让 `endAt` 更早到达 → 更早屏蔽，方向本身就是 fail-closed；
    /// 而把它当篡改，会在「用户一整天没开过 App」时误报。
    /// 为什么不依赖 `systemUptime`：它在设备休眠期间是否推进无法确证，
    /// 若它不随休眠推进，用户锁屏睡 8 小时就会被判定为改时间 → 每天早上第一件事是被锁。
    func backwardJump(highestObserved: Date, tolerance: TimeInterval) -> TimeInterval?
}

extension ClockProviding {
    func backwardJump(highestObserved: Date) -> TimeInterval? {
        backwardJump(highestObserved: highestObserved, tolerance: ClockTolerance.backward)
    }
}

enum ClockTolerance {
    /// 回拨容差（秒）
    static let backward: TimeInterval = 60
}

// MARK: - 逻辑日算法（SystemClock 与 FakeClock 共用同一实现，保证测试与线上一致）

enum LogicalDay {

    /// 逻辑日边界小时（03:00）
    static let boundaryHour = 3

    /// `"yyyy-MM-dd"`（固定 en_US_POSIX + 固定时区，绝不随用户区域变化）
    static func dateKey(for date: Date, calendar: Calendar) -> String {
        let start = startOfLogicalDay(containing: date, calendar: calendar)
        let formatter = LogicalDayFormatter.shared.formatter(timeZone: calendar.timeZone)
        return formatter.string(from: start)
    }

    /// 含该时刻的逻辑日起点（03:00）。02:59 归属于前一天 03:00 起的那一天。
    static func startOfLogicalDay(containing date: Date, calendar: Calendar) -> Date {
        var cal = calendar
        cal.timeZone = calendar.timeZone

        guard let todayBoundary = cal.date(
            bySettingHour: boundaryHour,
            minute: 0,
            second: 0,
            of: date
        ) else {
            // 极端情况下退化为自然日（不崩、不猜）
            return cal.startOfDay(for: date)
        }

        if date >= todayBoundary {
            return todayBoundary
        }
        let previousDay = cal.date(byAdding: .day, value: -1, to: date) ?? date
        return cal.date(bySettingHour: boundaryHour, minute: 0, second: 0, of: previousDay) ?? cal.startOfDay(for: previousDay)
    }

    /// 月份 key `yyyy-MM`（账本分片名用）
    static func monthKey(for date: Date, calendar: Calendar) -> String {
        let start = startOfLogicalDay(containing: date, calendar: calendar)
        let formatter = LogicalDayFormatter.shared.monthFormatter(timeZone: calendar.timeZone)
        return formatter.string(from: start)
    }
}

// MARK: - DateFormatter 缓存（不每次新建；加锁保护）

/// `DateFormatter` 不是线程安全的，所以按「时区」缓存实例并串行访问。
/// 4 个进程各自持有一份，无跨进程问题。
final class LogicalDayFormatter {

    static let shared = LogicalDayFormatter()

    private let lock = NSLock()

    private var dayCache: [String: DateFormatter] = [:]
    private var monthCache: [String: DateFormatter] = [:]

    private init() {}

    func formatter(timeZone: TimeZone) -> DateFormatter {
        lock.lock()
        defer { lock.unlock() }
        let key = timeZone.identifier
        if let cached = dayCache[key] { return cached }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = timeZone
        dayCache[key] = f
        return f
    }

    func monthFormatter(timeZone: TimeZone) -> DateFormatter {
        lock.lock()
        defer { lock.unlock() }
        let key = timeZone.identifier
        if let cached = monthCache[key] { return cached }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM"
        f.timeZone = timeZone
        monthCache[key] = f
        return f
    }
}
