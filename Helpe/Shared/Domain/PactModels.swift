//
//  PactModels.swift
//  Shared/Domain
//
//  立约模型：Pact（历史记录）/ PactStatus（历史状态）/ PactPhase（运行期状态）/
//            ActivePactSnapshot（state.json 内联快照）/ PendingGate（ShieldAction 写入的意图）。
//
//  关键区分（架构 §4.1，别混用）：
//  - `PactStatus` 是**落盘的历史状态**（一条 pact 一生只有 4 种终局之一）；
//  - `PactPhase` 是**运行期唯一状态**（存在 state.json，全进程唯一真相）。
//

import Foundation

// MARK: - 历史状态

enum PactStatus: String, Codable, CaseIterable, Sendable {
    /// 已扣款、未终结（含 scheduled / active / running 三个运行期阶段）
    case active
    /// 正常用完
    case completed
    /// 用户提前结束（可能已部分退款）
    case endedEarly
    /// 挂钟到期
    case expired
    /// 建约失败已回滚（排窗失败等）—— **记录保留**（§3.1 pacts.json 永久保留全部历史），
    /// 但钱已全额退回、state 已清。Reconciler 用它做「已取消但没退款」的补偿判据。
    case cancelled

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        switch raw {
        case "active", "scheduled", "running": self = .active
        case "completed", "ended": self = .completed
        case "endedEarly", "ended_early": self = .endedEarly
        case "expired": self = .expired
        case "cancelled", "failed": self = .cancelled
        // ⚪ R8（记录，不改）：未知值降级为 `.active`，宁可多一次自愈也不丢数据。
        // 代价：**未来版本新增的状态会被旧版本读成「进行中」** → 那条 pact 会一直
        // 阻塞 INV-1（用户立不了新约），直到它到期被 Reconciler 结转。
        // 现在可以接受（schemaVersion = 1 且没有跨版本共存场景）；
        // 一旦出现「新版本写、旧版本读」的真实场景，必须改成按 schemaVersion 判定。
        default: self = .active
        }
    }

    var isTerminal: Bool { self != .active }

    var displayName: String {
        switch self {
        case .active: return "进行中"
        case .completed: return "已完成"
        case .endedEarly: return "提前结束"
        case .expired: return "已到期"
        case .cancelled: return "未开始"
        }
    }
}

// MARK: - 运行期阶段

/// 运行期阶段（架构 §4.1）。门（shield）在 `idle / gatePending / scheduled / ended / expired / settled` 时**必须关闭**。
enum PactPhase: String, Codable, CaseIterable, Sendable {
    case idle
    case gatePending
    case scheduled
    case active
    case running
    case ended
    case expired
    case settled

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = PactPhase(rawValue: raw) ?? .idle     // 未知值降级 idle（fail-closed：门闭）
    }

    /// 门应当处于「开」的阶段（只有这两个）
    var gateShouldBeOpen: Bool { self == .active || self == .running }

    /// 是否已有进行中的约定（用于 INV-1 唯一性校验）
    var blocksNewPact: Bool {
        switch self {
        case .gatePending, .scheduled, .active, .running:
            return true
        case .idle, .ended, .expired, .settled:
            return false
        }
    }

    var isTerminal: Bool {
        switch self {
        case .ended, .expired, .settled: return true
        case .idle, .gatePending, .scheduled, .active, .running: return false
        }
    }
}

// MARK: - 调度精度

/// `PactScheduling.scheduleEnd` 的实际生效档位（架构 §5.3）。必须能被 UI 看到，不允许静默降级。
enum SchedulingPrecision: String, Codable, Sendable {
    /// M1 成功：到期分钟精确
    case exactMinute
    /// M2：最迟 15 分钟内回收
    case bucketed15
    /// 仅 M4+M5：需 UI 警示
    case degraded

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = SchedulingPrecision(rawValue: raw) ?? .degraded
    }

    var isDegraded: Bool { self == .degraded }

    var userHint: String? {
        switch self {
        case .exactMinute: return nil
        case .bucketed15: return "系统最短校验粒度 15 分钟，Helpe 会在前台精确结束；若 App 被关闭，最迟 15 分钟内回收。"
        case .degraded: return "系统定时检查未能排定，Helpe 会在你打开 App 时立即回收。"
        }
    }
}

// MARK: - Pact

struct Pact: Codable, Identifiable, Equatable, Sendable {

    let id: UUID
    var purpose: String
    var plannedMinutes: Int
    var startAt: Date
    var endAt: Date
    var status: PactStatus
    var createdAt: Date
    /// 目标应用令牌编码（不透明，不解身份 —— 架构 §10.3）
    var appTokenData: Data?
    /// 结算时写入的实际使用秒数（复盘用）
    var usedSeconds: Int?
    /// 已退回分钟数（提前结束）
    var refundedMinutes: Int
    /// 已加时次数（`pact-extend:<id>:<seq>` 的 seq 来源，避免扫分片）
    var extendCount: Int
    /// 排定结果，供 UI 显示降级提示
    var precision: SchedulingPrecision
    var settledAt: Date?

    init(
        id: UUID = UUID(),
        purpose: String,
        plannedMinutes: Int,
        startAt: Date,
        endAt: Date,
        status: PactStatus = .active,
        createdAt: Date,
        appTokenData: Data? = nil,
        usedSeconds: Int? = nil,
        refundedMinutes: Int = 0,
        extendCount: Int = 0,
        precision: SchedulingPrecision = .exactMinute,
        settledAt: Date? = nil
    ) {
        self.id = id
        self.purpose = purpose
        self.plannedMinutes = plannedMinutes
        self.startAt = startAt
        self.endAt = endAt
        self.status = status
        self.createdAt = createdAt
        self.appTokenData = appTokenData
        self.usedSeconds = usedSeconds
        self.refundedMinutes = refundedMinutes
        self.extendCount = extendCount
        self.precision = precision
        self.settledAt = settledAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let purpose = try c.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        let planned = try c.decodeIfPresent(Int.self, forKey: .plannedMinutes) ?? 0
        let startAt = try c.decodeIfPresent(Date.self, forKey: .startAt) ?? Date(timeIntervalSince1970: 0)
        let endAt = try c.decodeIfPresent(Date.self, forKey: .endAt)
            ?? startAt.addingTimeInterval(Double(planned) * 60)
        let status = try c.decodeIfPresent(PactStatus.self, forKey: .status) ?? .active
        let createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? startAt

        self.id = id
        self.purpose = purpose
        self.plannedMinutes = planned
        self.startAt = startAt
        self.endAt = endAt
        self.status = status
        self.createdAt = createdAt
        self.appTokenData = try c.decodeIfPresent(Data.self, forKey: .appTokenData)
        self.usedSeconds = try c.decodeIfPresent(Int.self, forKey: .usedSeconds)
        self.refundedMinutes = try c.decodeIfPresent(Int.self, forKey: .refundedMinutes) ?? 0
        self.extendCount = try c.decodeIfPresent(Int.self, forKey: .extendCount) ?? 0
        self.precision = try c.decodeIfPresent(SchedulingPrecision.self, forKey: .precision) ?? .exactMinute
        self.settledAt = try c.decodeIfPresent(Date.self, forKey: .settledAt)
    }

    /// 剩余秒数（终止态返回 0）
    func remainingSeconds(now: Date) -> Int {
        guard status == .active else { return 0 }
        return max(0, Int(endAt.timeIntervalSince(now).rounded()))
    }

    /// 实际使用秒数（结算时用；不依赖 UI 的 Timer）
    func usedSeconds(now: Date) -> Int {
        let end = min(now, endAt)
        return max(0, Int(end.timeIntervalSince(startAt).rounded()))
    }

    /// 未使用分钟数（向上取整到分钟 → 退款额，规格 F3）
    func unusedMinutes(now: Date) -> Int {
        let used = Int(ceil(Double(usedSeconds(now: now)) / 60.0))
        return max(0, plannedMinutes - used)
    }
}

// MARK: - 内联快照（写进 state.json，扩展只 decode 它，不碰 pacts.json）

struct ActivePactSnapshot: Codable, Equatable, Sendable {

    var id: UUID
    var purpose: String
    var plannedMinutes: Int
    var startAt: Date
    var endAt: Date
    var status: PactStatus
    /// 结算时写入，便于复盘
    var usedSecondsAtSettle: Int?

    init(
        id: UUID,
        purpose: String,
        plannedMinutes: Int,
        startAt: Date,
        endAt: Date,
        status: PactStatus,
        usedSecondsAtSettle: Int? = nil
    ) {
        self.id = id
        self.purpose = purpose
        self.plannedMinutes = plannedMinutes
        self.startAt = startAt
        self.endAt = endAt
        self.status = status
        self.usedSecondsAtSettle = usedSecondsAtSettle
    }

    init(pact: Pact) {
        self.init(
            id: pact.id,
            purpose: pact.purpose,
            plannedMinutes: pact.plannedMinutes,
            startAt: pact.startAt,
            endAt: pact.endAt,
            status: pact.status,
            usedSecondsAtSettle: pact.usedSeconds
        )
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.purpose = try c.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        self.plannedMinutes = try c.decodeIfPresent(Int.self, forKey: .plannedMinutes) ?? 0
        self.startAt = try c.decodeIfPresent(Date.self, forKey: .startAt) ?? Date(timeIntervalSince1970: 0)
        self.endAt = try c.decodeIfPresent(Date.self, forKey: .endAt)
            ?? self.startAt.addingTimeInterval(Double(max(0, self.plannedMinutes)) * 60)
        self.status = try c.decodeIfPresent(PactStatus.self, forKey: .status) ?? .active
        self.usedSecondsAtSettle = try c.decodeIfPresent(Int.self, forKey: .usedSecondsAtSettle)
    }

    func remainingSeconds(now: Date) -> Int {
        max(0, Int(endAt.timeIntervalSince(now).rounded()))
    }

    var isStarted: Bool { status == .active }
}

// MARK: - 门控意图（ShieldAction → state.json → App 启动消费）

struct PendingGate: Codable, Equatable, Sendable {

    /// 目标应用令牌（可选：用户在 shield 上表达意图时可能拿不到令牌）
    var tokenData: Data?
    var requestedAt: Date
    /// 10 分钟后过期（架构 T1）
    var expiresAt: Date

    static let timeToLive: TimeInterval = 10 * 60

    init(tokenData: Data? = nil, requestedAt: Date) {
        self.tokenData = tokenData
        self.requestedAt = requestedAt
        self.expiresAt = requestedAt.addingTimeInterval(PendingGate.timeToLive)
    }

    init(tokenData: Data?, requestedAt: Date, expiresAt: Date) {
        self.tokenData = tokenData
        self.requestedAt = requestedAt
        self.expiresAt = expiresAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tokenData = try c.decodeIfPresent(Data.self, forKey: .tokenData)
        let requestedAt = try c.decodeIfPresent(Date.self, forKey: .requestedAt) ?? Date(timeIntervalSince1970: 0)
        self.requestedAt = requestedAt
        self.expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
            ?? requestedAt.addingTimeInterval(PendingGate.timeToLive)
    }

    func isExpired(now: Date) -> Bool { now >= expiresAt }
}
