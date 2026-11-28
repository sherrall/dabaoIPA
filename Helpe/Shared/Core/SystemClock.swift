//
//  SystemClock.swift
//  Shared/Core
//
//  `ClockProviding` 的唯一生产实现。**这是全项目唯一允许调用 `Date()` 的文件**
//  （加上 ShieldAction/Monitor 等入口在需要基线时会通过它取时间）。
//
//  改时间检测（架构 §10.2 第 6 条，v1.4 定稿）：**只判「往回拨」，完全不依赖单调钟**。
//  `state.json` 持久化 `highestObservedWallClock`（每次写 state 取 max(旧值, now)），
//  `now < highest - 60s` 即判定回拨 → 若在立约中，把 `endAt` 收敛到 `highest` 并立即上盾。
//

import Foundation

final class SystemClock: ClockProviding {

    /// 逻辑日边界小时（唯一入口，架构 §3.4）
    let boundaryHour: Int

    init(boundaryHour: Int = LogicalDay.boundaryHour) {
        self.boundaryHour = boundaryHour
    }

    var now: Date { Date() }

    /// `.current` 固化时区（用户切换时区时日历会跟着变，但同一次运算内保持一致）
    var calendar: Calendar { Calendar.current }

    func dateKey(for date: Date) -> String {
        LogicalDay.dateKey(for: date, calendar: calendar)
    }

    func startOfLogicalDay(containing date: Date) -> Date {
        LogicalDay.startOfLogicalDay(containing: date, calendar: calendar)
    }

    func secondsBetween(_ a: Date, _ b: Date) -> Double {
        b.timeIntervalSince(a)
    }

    /// - Returns: 回拨秒数（正数）；容差内返回 nil。**不判前跳**，理由见协议注释。
    func backwardJump(highestObserved: Date, tolerance: TimeInterval) -> TimeInterval? {
        let back = highestObserved.timeIntervalSince(now)
        return back > tolerance ? back : nil
    }
}
