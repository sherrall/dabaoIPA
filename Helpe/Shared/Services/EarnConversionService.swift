//
//  EarnConversionService.swift
//  Shared/Services
//
//  原始健康数值 → 分钟额度（**纯函数，无 IO、无时钟、无状态**，因此可以逐条单测）。
//
//  分桶规则（架构 §3.3）：
//    `step:<dateKey>:t<n>` / `exercise:<dateKey>:t<n>` / `mindful:<dateKey>:t<n>`
//    n = 当日该来源的**累计换算总分钟数**（不是增量）。
//
//  为什么这样分桶：步数从 1000 涨到 2400，只会新增 `t2`（总量 2 分钟），
//  重复同步同一个总量天然去重；因此「同步按钮连点两次不产生重复流水」是**结构保证**，
//  不依赖任何「上次同步时间」之类的易失状态。
//

import Foundation

// MARK: - 换算结果

struct EarnDelta: Equatable, Sendable {
    /// 本次应新增分钟（≥ 0，0 表示无需写流水）
    let minutes: Int
    /// 幂等键
    let idempotencyKey: String
    /// 当日该来源的累计已换算总量（被 dailyCap 截断后）
    let cappedTotalMinutes: Int
    /// 未截断的理论总量（用于 UI 提示「已达上限」）
    let rawTotalMinutes: Int
}

// MARK: - 换算

enum EarnConversionService {

    /// 通用换算：原始值 × 速率，向下取整，再用每日上限截断。
    /// - Parameters:
    ///   - raw: 原始数值（步数 / 原始分钟 / 会话次数）
    ///   - rule: 规则（rate / dailyCap）
    static func totalMinutes(raw: Double, rule: EarnRule) -> Int {
        guard rule.enabled, rule.rate > 0, raw > 0 else { return 0 }
        let converted = (raw * rule.rate).rounded(.down)
        guard converted.isFinite, converted > 0 else { return 0 }
        let capped = min(converted, Double(max(0, rule.dailyCap)))
        return Int(capped)
    }

    /// 计算某来源在今天的增量（幂等分桶）。
    /// - Parameters:
    ///   - source: 来源（决定 key 前缀）
    ///   - raw: 原始值
    ///   - rule: 规则
    ///   - alreadyEarned: 当日该来源已入账分钟（来自 `index.earnedByReasonOnDay`）
    ///   - dateKey: 逻辑日
    /// - Returns: 需要追加的增量；总量没有变化时返回 nil（幂等命中）
    static func delta(
        source: EarnSource,
        raw: Double,
        rule: EarnRule,
        alreadyEarned: Int,
        dateKey: String
    ) -> EarnDelta? {
        guard rule.enabled else { return nil }

        let rawTotal = rawTotalMinutes(raw: raw, rule: rule)
        let cappedTotal = totalMinutes(raw: raw, rule: rule)
        let already = max(0, alreadyEarned)
        let increment = max(0, cappedTotal - already)

        guard increment > 0 else { return nil }

        return EarnDelta(
            minutes: increment,
            idempotencyKey: IdempotencyKey.bucket(
                source: source,
                dateKey: dateKey,
                totalMinutes: cappedTotal
            ),
            cappedTotalMinutes: cappedTotal,
            rawTotalMinutes: rawTotal
        )
    }

    /// 未截断的理论总量（仅用于 UI/审计，不参与入账）
    static func rawTotalMinutes(raw: Double, rule: EarnRule) -> Int {
        guard rule.rate > 0, raw > 0 else { return 0 }
        let converted = (raw * rule.rate).rounded(.down)
        guard converted.isFinite, converted > 0 else { return 0 }
        return Int(converted)
    }

    /// 学习打卡：**按会话**换算（`rate` 是「一次会话奖励几分钟」），并受每日上限约束。
    /// - Returns: 本次可入账分钟（0 表示已到上限）
    static func studySessionMinutes(rule: EarnRule, alreadyEarned: Int) -> Int {
        guard rule.enabled else { return 0 }
        let remaining = max(0, rule.dailyCap - max(0, alreadyEarned))
        let perSession = Int(max(0, rule.rate.rounded(.down)))
        return min(perSession, remaining)
    }

    /// 该来源今天还剩多少可赚（UI 提示用）
    static func remainingCap(rule: EarnRule, alreadyEarned: Int) -> Int {
        max(0, rule.dailyCap - max(0, alreadyEarned))
    }
}
