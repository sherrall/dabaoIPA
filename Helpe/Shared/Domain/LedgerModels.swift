//
//  LedgerModels.swift
//  Shared/Domain
//
//  账本领域模型：LedgerType / LedgerReason / LedgerEntry / DayAggregate / IdempotencyKey。
//
//  设计要点（架构 §3.1 / §3.3）：
//  1. 全部值类型 + Codable + Equatable + Sendable，跨 4 个进程共用同一份定义；
//  2. `LedgerReason` 容错解码：未知值降级为 `.unknown` 而不是抛错 ——
//     否则一次备份导入就能让 4 个进程全崩；
//  3. 余额唯一真相是 `Σ LedgerEntry.amount`，本文件**不提供**任何 `setBalance` 概念。
//

import Foundation

// MARK: - 收支类型

enum LedgerType: String, Codable, CaseIterable, Sendable {
    case earn
    case spend

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.lowercased() ?? ""
        switch raw {
        case "earn", "income", "credit":
            self = .earn
        case "spend", "expense", "debit":
            self = .spend
        default:
            // 未知值：按「收入」处理即可，真正的语义由 amount 的正负决定（见 LedgerIndex.apply）
            self = .earn
        }
    }
}

// MARK: - 收支原因

/// 收支原因。`unknown` 是前向兼容兜底；`carryoverForfeit` 是结转超额作废（显式负向流水）。
enum LedgerReason: String, Codable, CaseIterable, Sendable {
    case base
    case step
    case exercise
    case mindful
    case study
    case pact
    case refund
    case carryoverForfeit = "carryover_forfeit"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        if let known = LedgerReason(rawValue: raw) {
            self = known
            return
        }
        // 兼容历史/异构写法
        switch raw.lowercased() {
        case "carryoverforfeit", "carryover", "forfeit":
            self = .carryoverForfeit
        case "stepcount", "steps":
            self = .step
        case "mindfulminutes", "mindfulness":
            self = .mindful
        case "exercise_minutes", "exerciseminutes":
            self = .exercise
        default:
            self = .unknown
        }
    }

    /// 该原因在语义上是否「增加额度」。
    var isIncome: Bool {
        switch self {
        case .pact, .carryoverForfeit:
            return false
        case .base, .step, .exercise, .mindful, .study, .refund, .unknown:
            return true
        }
    }

    /// 中文展示名（视觉方案 §7.3 的映射表，供 ViewModel 组装 `LedgerRowModel`）。
    var displayName: String {
        switch self {
        case .base: return "每日基础额度"
        case .step: return "步数兑换"
        case .exercise: return "运动兑换"
        case .mindful: return "正念兑换"
        case .study: return "学习兑换"
        case .pact: return "立约预支"
        case .refund: return "提前结束退回"
        case .carryoverForfeit: return "结转超额作废"
        case .unknown: return "其他变动"
        }
    }

    /// 对应的赚取来源（支出/兜底原因为 nil）。
    var earnSource: EarnSource? {
        switch self {
        case .step: return .step
        case .exercise: return .exercise
        case .mindful: return .mindful
        case .study: return .study
        case .base, .pact, .refund, .carryoverForfeit, .unknown: return nil
        }
    }
}

// MARK: - 账本条目

/// 一条不可变流水。`amount > 0` 收入，`amount < 0` 支出，单位分钟。
struct LedgerEntry: Codable, Identifiable, Equatable, Sendable {

    let id: UUID
    let type: LedgerType
    let amount: Int
    let reason: LedgerReason
    let createdAt: Date
    /// 逻辑日（03:00 边界）"yyyy-MM-dd"
    let dateKey: String
    /// 唯一索引，append 时按键去重（保留先到的）
    let idempotencyKey: String
    /// 关联的 Pact（仅 pact 相关流水有值，便于 Reconciler 找孤儿扣款）
    let pactID: UUID?
    /// 单调递增的全账本序号（**唯一的重放顺序依据**，架构 §3.2 / 审阅 C4）。
    ///
    /// 为什么必须有它：`createdAt` 会重复（`syncHealthToLedger` 一次写 step/exercise/mindful
    /// 三条流水，用的是同一个 `now`）。只按 `(createdAt, id)` 排序，重放顺序与增量顺序
    /// 在同一时刻的多条流水上不一致 → chainHash 2/3 概率对不上 → 自检天天误报。
    /// `nil` 表示「老数据，尚未分配」（解码兼容），由 `rebuildIndex` 一次性补写。
    /// ⚠️ 它**不参与** chainHash 的载荷（`ChainHash.canonicalPayload` 不含它），
    /// 所以给老数据补序号不会让历史哈希失效。
    var sequence: Int?

    init(
        id: UUID = UUID(),
        type: LedgerType,
        amount: Int,
        reason: LedgerReason,
        createdAt: Date,
        dateKey: String,
        idempotencyKey: String,
        pactID: UUID? = nil,
        sequence: Int? = nil
    ) {
        self.id = id
        self.type = type
        self.amount = amount
        self.reason = reason
        self.createdAt = createdAt
        self.dateKey = dateKey
        self.idempotencyKey = idempotencyKey
        self.pactID = pactID
        self.sequence = sequence
    }

    // 容错解码：缺 id / dateKey / idempotencyKey 都能活下来（备份导入的鲁棒性）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let amount = try c.decodeIfPresent(Int.self, forKey: .amount) ?? 0
        let createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        let reason = try c.decodeIfPresent(LedgerReason.self, forKey: .reason) ?? .unknown
        let type = try c.decodeIfPresent(LedgerType.self, forKey: .type)
            ?? (amount < 0 ? .spend : .earn)
        let dateKey = try c.decodeIfPresent(String.self, forKey: .dateKey) ?? "1970-01-01"
        let key = try c.decodeIfPresent(String.self, forKey: .idempotencyKey) ?? "legacy:\(id.uuidString)"
        let pactID = try c.decodeIfPresent(UUID.self, forKey: .pactID)

        self.id = id
        self.type = type
        self.amount = amount
        self.reason = reason
        self.createdAt = createdAt
        self.dateKey = dateKey
        self.idempotencyKey = key
        self.pactID = pactID
        self.sequence = try c.decodeIfPresent(Int.self, forKey: .sequence)
    }

    /// 语义方向以 `amount` 为准（`type` 只用于展示与聚合分类）。
    var isIncome: Bool { amount >= 0 }
}

// MARK: - 工厂

extension LedgerEntry {

    static func income(
        minutes: Int,
        reason: LedgerReason,
        dateKey: String,
        createdAt: Date,
        key: String,
        pactID: UUID? = nil
    ) -> LedgerEntry {
        LedgerEntry(
            type: .earn,
            amount: max(0, minutes),
            reason: reason,
            createdAt: createdAt,
            dateKey: dateKey,
            idempotencyKey: key,
            pactID: pactID
        )
    }

    static func expense(
        minutes: Int,
        reason: LedgerReason,
        dateKey: String,
        createdAt: Date,
        key: String,
        pactID: UUID? = nil
    ) -> LedgerEntry {
        LedgerEntry(
            type: .spend,
            amount: -abs(minutes),
            reason: reason,
            createdAt: createdAt,
            dateKey: dateKey,
            idempotencyKey: key,
            pactID: pactID
        )
    }
}

// MARK: - 每日聚合

struct DayAggregate: Codable, Equatable, Sendable {

    var earn: Int
    var spend: Int
    var pactCount: Int
    var rejectCount: Int

    init(earn: Int = 0, spend: Int = 0, pactCount: Int = 0, rejectCount: Int = 0) {
        self.earn = earn
        self.spend = spend
        self.pactCount = pactCount
        self.rejectCount = rejectCount
    }

    static let zero = DayAggregate()

    /// 净消耗 = 支出 − 收入（复盘折线用，架构 §3.2）
    var net: Int { spend - earn }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.earn = try c.decodeIfPresent(Int.self, forKey: .earn) ?? 0
        self.spend = try c.decodeIfPresent(Int.self, forKey: .spend) ?? 0
        self.pactCount = try c.decodeIfPresent(Int.self, forKey: .pactCount) ?? 0
        self.rejectCount = try c.decodeIfPresent(Int.self, forKey: .rejectCount) ?? 0
    }
}

// MARK: - idempotencyKey 生成规则（架构 §3.3，唯一性即幂等）

/// ⚠️ 这些字符串是**幂等的物理载体**，改动等于破坏历史去重，任何修改都要带迁移。
enum IdempotencyKey {

    /// `base:<dateKey>`
    static func base(dateKey: String) -> String { "base:\(dateKey)" }

    /// `step:<dateKey>:t<n>` / `exercise:...` / `mindful:...`
    /// n = 当日该来源的**累计换算总分钟数**（不是增量），所以从 1000→2400 步只会追加 `t2`。
    static func bucket(source: EarnSource, dateKey: String, totalMinutes: Int) -> String {
        "\(source.rawValue):\(dateKey):t\(totalMinutes)"
    }

    /// `study:<dateKey>:s:<sessionUUID>`
    static func study(dateKey: String, sessionID: UUID) -> String {
        "study:\(dateKey):s:\(sessionID.uuidString)"
    }

    /// `pact-spend:<pactID>`
    static func pactSpend(pactID: UUID) -> String { "pact-spend:\(pactID.uuidString)" }

    /// `pact-extend:<pactID>:<seq>`
    static func pactExtend(pactID: UUID, seq: Int) -> String {
        "pact-extend:\(pactID.uuidString):\(seq)"
    }

    /// `pact-refund:<pactID>`
    static func pactRefund(pactID: UUID) -> String { "pact-refund:\(pactID.uuidString)" }

    /// `pact-refund-orphan:<pactID>`（Reconciler 专用，不覆盖正常退款）
    static func pactRefundOrphan(pactID: UUID) -> String {
        "pact-refund-orphan:\(pactID.uuidString)"
    }

    /// `carryover:<dateKey>`
    static func carryover(dateKey: String) -> String { "carryover:\(dateKey)" }

    /// `gate-reject:<ISO8601>`（非账本，写 events.json）
    static func gateReject(timestamp: String) -> String { "gate-reject:\(timestamp)" }

    // MARK: 解析

    private static func uuidPart(after prefix: String, in key: String) -> UUID? {
        guard key.hasPrefix(prefix) else { return nil }
        let rest = String(key.dropFirst(prefix.count))
        return UUID(uuidString: rest)
    }

    /// 从 `pact-spend:<id>` / `pact-refund:<id>` / `pact-extend:<id>:<seq>` 里取 Pact ID。
    static func pactID(from key: String) -> UUID? {
        if let id = uuidPart(after: "pact-spend:", in: key) { return id }
        if let id = uuidPart(after: "pact-refund:", in: key) { return id }
        if let id = uuidPart(after: "pact-refund-orphan:", in: key) { return id }
        if key.hasPrefix("pact-extend:") {
            let rest = key.dropFirst("pact-extend:".count)
            let comps = rest.split(separator: ":")
            if let first = comps.first { return UUID(uuidString: String(first)) }
        }
        return nil
    }
}
