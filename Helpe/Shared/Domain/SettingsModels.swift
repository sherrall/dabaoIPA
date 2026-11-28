//
//  SettingsModels.swift
//  Shared/Domain
//
//  设置与赚取规则。硬约束（架构 §9 第 2 步）：
//  **Settings 每个字段都有默认值，缺字段解码不失败**（decodeIfPresent + ??）。
//  否则用户从旧版本升级、或备份来自旧 schema，App 会直接白屏。
//

import Foundation

// MARK: - 门槛强度

/// 三档中断强度（架构 §5.4：只影响 **App 内**流程，Shield 文案随强度变一句）。
enum GateStrength: String, Codable, CaseIterable, Sendable {
    /// 轻柔：仅提问
    case gentle
    /// 标准：呼吸 + 提问
    case standard
    /// 深度：呼吸 + 提问 + 10 秒倒计时 + 必须输入目的
    case deep

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        switch raw {
        case "gentle", "light", "0": self = .gentle
        case "standard", "normal", "1": self = .standard
        case "deep", "strict", "2": self = .deep
        default: self = .standard          // 未知值降级为标准档，不抛错
        }
    }

    var displayName: String {
        switch self {
        case .gentle: return "轻柔（仅提问）"
        case .standard: return "标准（呼吸 + 提问）"
        case .deep: return "深度（呼吸 + 提问 + 倒计时）"
        }
    }

    /// 是否需要呼吸引导（视觉方案 §5.6）
    var requiresBreathing: Bool { self != .gentle }
    /// 是否需要 10 秒倒计时 + 目的输入
    var requiresReflectionInput: Bool { self == .deep }
}

// MARK: - 赚取来源

/// 赚取来源（架构 §3.1 修正：与 `LedgerReason` 分离，避免「支出原因当收入规则」的非法状态）。
enum EarnSource: String, Codable, CaseIterable, Sendable {
    case step
    case exercise
    case mindful
    case study

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        switch raw {
        case "step", "steps": self = .step
        case "exercise": self = .exercise
        case "mindful", "mindfulness": self = .mindful
        case "study": self = .study
        default: self = .step             // 未知来源降级为步数（每条规则都独立，降级不扩散）
        }
    }

    var displayName: String {
        switch self {
        case .step: return "步数"
        case .exercise: return "运动"
        case .mindful: return "正念"
        case .study: return "学习"
        }
    }

    /// 对应的账本原因
    var ledgerReason: LedgerReason {
        switch self {
        case .step: return .step
        case .exercise: return .exercise
        case .mindful: return .mindful
        case .study: return .study
        }
    }
}

// MARK: - 赚取规则

/// 一条赚取规则。
///
/// `rate` 的语义**按来源不同**（这是规格 F2 的原义，写在类型上避免误用）：
/// - `.step`     ：分钟 / 步          —— 默认 `1/1000`（1000 步 = 1 分钟）
/// - `.exercise` ：分钟 / 原始分钟    —— 默认 `0.5`（中等强度 2 分钟 = 1 分钟额度）
/// - `.mindful`  ：分钟 / 原始分钟    —— 默认 `1.0`
/// - `.study`    ：分钟 / **一次会话** —— 默认 `5.0`（完成一次学习计时 = 5 分钟）
///
/// `dailyCap` 是该来源的**每日上限**，判定只看 `LedgerIndex.earnedByReasonOnDay[dateKey][reason]`（O(1)）。
struct EarnRule: Codable, Identifiable, Equatable, Sendable {

    var source: EarnSource
    var rate: Double
    var dailyCap: Int
    var enabled: Bool

    /// `Identifiable` 需要，用来源即可（一个来源只有一条规则）
    var id: String { source.rawValue }

    init(source: EarnSource, rate: Double, dailyCap: Int, enabled: Bool = true) {
        self.source = source
        self.rate = rate
        self.dailyCap = dailyCap
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let source = try c.decodeIfPresent(EarnSource.self, forKey: .source) ?? .step
        let fallback = Settings.defaultRule(for: source)
        self.source = source
        self.rate = try c.decodeIfPresent(Double.self, forKey: .rate) ?? fallback.rate
        self.dailyCap = try c.decodeIfPresent(Int.self, forKey: .dailyCap) ?? fallback.dailyCap
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// 设置页的一行说明（视觉方案 §5.8「步数兑换 1000 步/分钟」）
    var summary: String {
        switch source {
        case .step:
            let stepsPerMinute = rate > 0 ? Int((1.0 / rate).rounded()) : 0
            return "\(stepsPerMinute) 步 / 分钟，每日上限 \(dailyCap) 分钟"
        case .exercise, .mindful:
            return "每 1 分钟 = \(Self.formatRate(rate)) 分钟，每日上限 \(dailyCap) 分钟"
        case .study:
            return "每完成一次计时 = \(Self.formatRate(rate)) 分钟，每日上限 \(dailyCap) 分钟"
        }
    }

    private static func formatRate(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - 设置

struct Settings: Codable, Equatable, Sendable {

    /// 每日基础额度（登录即入账，规格 F2 默认 30）
    var baseDailyMinutes: Int
    /// 结转上限：日切时余额超过它的部分作废（架构 §10.2 第 1 条，已按「前者」语义实现）
    var carryOverCap: Int
    var gateStrength: GateStrength
    var rules: [EarnRule]
    /// 立约期间是否开 15 分钟心跳窗（M4，有电量代价，可关）
    var heartbeatEnabled: Bool
    /// 是否用健康数据赚额度
    var healthSyncEnabled: Bool
    /// 上次备份时间（仅备忘，任何逻辑判定不得读它）
    var lastBackupAt: Date?
    /// 屏蔽页是否显示用户填写的目的（隐私开关，默认显示）
    var showPurposeOnShield: Bool

    init(
        baseDailyMinutes: Int = 30,
        carryOverCap: Int = 120,
        gateStrength: GateStrength = .standard,
        rules: [EarnRule] = Settings.defaultRules,
        heartbeatEnabled: Bool = true,
        healthSyncEnabled: Bool = true,
        lastBackupAt: Date? = nil,
        showPurposeOnShield: Bool = true
    ) {
        self.baseDailyMinutes = baseDailyMinutes
        self.carryOverCap = carryOverCap
        self.gateStrength = gateStrength
        self.rules = rules
        self.heartbeatEnabled = heartbeatEnabled
        self.healthSyncEnabled = healthSyncEnabled
        self.lastBackupAt = lastBackupAt
        self.showPurposeOnShield = showPurposeOnShield
    }

    // 全字段容错：任何字段缺失/类型错都用默认值补齐（架构 §9 第 2 步完成判据）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base: Int? = (try? c.decodeIfPresent(Int.self, forKey: .baseDailyMinutes)) ?? nil
        let cap: Int? = (try? c.decodeIfPresent(Int.self, forKey: .carryOverCap)) ?? nil
        let strength: GateStrength? = (try? c.decodeIfPresent(GateStrength.self, forKey: .gateStrength)) ?? nil
        let rules: [EarnRule]? = (try? c.decodeIfPresent([EarnRule].self, forKey: .rules)) ?? nil
        let heartbeat: Bool? = (try? c.decodeIfPresent(Bool.self, forKey: .heartbeatEnabled)) ?? nil
        let healthSync: Bool? = (try? c.decodeIfPresent(Bool.self, forKey: .healthSyncEnabled)) ?? nil
        let backupAt: Date? = (try? c.decodeIfPresent(Date.self, forKey: .lastBackupAt)) ?? nil
        let showsPurpose: Bool? = (try? c.decodeIfPresent(Bool.self, forKey: .showPurposeOnShield)) ?? nil

        self.baseDailyMinutes = max(0, base ?? Settings.defaultBaseDailyMinutes)
        self.carryOverCap = max(0, cap ?? Settings.defaultCarryOverCap)
        self.gateStrength = strength ?? .standard
        self.rules = Settings.normalize(rules: rules ?? [])
        self.heartbeatEnabled = heartbeat ?? true
        self.healthSyncEnabled = healthSync ?? true
        self.lastBackupAt = backupAt
        self.showPurposeOnShield = showsPurpose ?? true
    }

    // MARK: 默认值（来源：spec.txt 第 4 章 F2 收入来源换算规则表）

    static let defaultBaseDailyMinutes = 30
    static let defaultCarryOverCap = 120

    /// 规格 F2 默认规则：
    /// 步数 1000 步 = 1 分钟（上限 20）、运动 1 分钟 = 0.5 分钟（上限 20）、
    /// 正念 1 分钟 = 1 分钟（上限 10）、学习 一次计时 = 5 分钟（上限 15）。
    static let defaultRules: [EarnRule] = [
        EarnRule(source: .step, rate: 1.0 / 1000.0, dailyCap: 20),
        EarnRule(source: .exercise, rate: 0.5, dailyCap: 20),
        EarnRule(source: .mindful, rate: 1.0, dailyCap: 10),
        EarnRule(source: .study, rate: 5.0, dailyCap: 15)
    ]

    static let defaults = Settings()

    static func defaultRule(for source: EarnSource) -> EarnRule {
        defaultRules.first(where: { $0.source == source })
            ?? EarnRule(source: source, rate: 0, dailyCap: 0, enabled: false)
    }

    /// 补齐缺失来源的规则 + 去重（保证每个来源恰好一条）
    private static func normalize(rules: [EarnRule]) -> [EarnRule] {
        var result: [EarnRule] = []
        for source in EarnSource.allCases {
            if let found = rules.first(where: { $0.source == source }) {
                result.append(found)
            } else {
                result.append(defaultRule(for: source))
            }
        }
        return result
    }

    // MARK: 查询

    func rule(for source: EarnSource) -> EarnRule {
        rules.first(where: { $0.source == source }) ?? Settings.defaultRule(for: source)
    }

    func rule(for reason: LedgerReason) -> EarnRule? {
        guard let source = reason.earnSource else { return nil }
        let found = rule(for: source)
        return found.enabled ? found : nil
    }
}
