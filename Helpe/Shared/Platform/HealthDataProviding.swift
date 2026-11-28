//
//  HealthDataProviding.swift
//  Shared/Platform
//
//  **纯协议 + 不可用实现**（架构 §6：HealthKit 实现只在主 App，扩展拿不到 entitlement）。
//
//  约定：扩展上下文里 `isAvailable == false`，调用即抛 `AppError.platform(.healthUnavailable)`，
//  这样业务层不需要判断「我在哪个进程」。
//

import Foundation

protocol HealthDataProviding: AnyObject {
    /// 扩展里恒为 false
    var isAvailable: Bool { get }
    func requestAuthorizationIfNeeded() async throws
    func dailySteps(on date: Date) async throws -> Int
    func dailyExerciseMinutes(on date: Date) async throws -> Double
    func dailyMindfulMinutes(on date: Date) async throws -> Double
}

// MARK: - 不可用实现（扩展 / 未授权 / 预览）

final class UnavailableHealthProvider: HealthDataProviding {

    var isAvailable: Bool { false }

    func requestAuthorizationIfNeeded() async throws {
        throw AppError.platform(.healthUnavailable)
    }

    func dailySteps(on date: Date) async throws -> Int {
        throw AppError.platform(.healthUnavailable)
    }

    func dailyExerciseMinutes(on date: Date) async throws -> Double {
        throw AppError.platform(.healthUnavailable)
    }

    func dailyMindfulMinutes(on date: Date) async throws -> Double {
        throw AppError.platform(.healthUnavailable)
    }
}
