//
//  Models.swift
//  Shared/Domain
//
//  领域模型统一入口 + 跨模块共享的「非账本事件」模型。
//
//  ⚠️ 与规格 8.1 的差异（架构 §6 已确认）：规格把 Models.swift 同时放在主 App 与 Shared，
//  会重复定义。本项目**只在 Shared/Domain 定义一次**，本文件不重复声明任何账本/立约模型，
//  只做两件事：① 集中导出（Swift 同模块无需再 import）；② 定义 HelpeEvent。
//

import Foundation

// MARK: - 非账本事件（events.json）

/// 非账本事件：门控拒绝、调度降级、不变量纠正、备份、时钟跳变。
/// 落 `data/events.json`，环形保留最近 200 条（架构 §2.2 原为 2000，
/// 按第 1 批审阅建议降到 200：这条路径在扩展热路径上，2000 条会让每次追写重写 ~300 KB）。
///
/// 纪律：`detail` 只允许写**不含健康原始数据**的短描述（架构 §7 注释）。
struct HelpeEvent: Codable, Identifiable, Equatable, Sendable {

    enum Kind: String, Codable, CaseIterable, Sendable {
        case gateRejected
        case gateAbandoned
        case pactSettled
        case schedulingDegraded
        case shieldInvariantCorrected
        case clockJumpDetected
        case dataWiped
        case backupExported
        case backupImported
        /// 账本不变量矫正（Reconciler 重建索引时写）
        case ledgerIndexRebuilt
        /// 链式哈希不符（只记事件，不覆盖用户数据）
        case chainHashMismatch
        /// `state.json` 主文件与 .bak 都坏 → 已降级重建（用户仍可继续使用）
        case stateCorrupted
        /// `selection.json` 双坏 → 屏蔽范围为空的含义是「什么都没被拦」，必须显式告知用户
        case shieldScopeLost
        /// RC-13：pacts.json 总数少于 meta 哨兵（lastKnownPactCount）→ 历史疑似丢失，
        /// 孤儿扣款补偿被冻结（fail-closed：不退钱），等用户从备份恢复
        case pactHistoryLost

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = (try? container.decode(String.self)) ?? ""
            self = Kind(rawValue: raw) ?? .gateAbandoned
        }
    }

    let id: UUID
    let kind: Kind
    let logicalDay: String
    let createdAt: Date
    let detail: String

    init(id: UUID = UUID(), kind: Kind, logicalDay: String, createdAt: Date, detail: String = "") {
        self.id = id
        self.kind = kind
        self.logicalDay = logicalDay
        self.createdAt = createdAt
        self.detail = detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .gateAbandoned
        self.logicalDay = try c.decodeIfPresent(String.self, forKey: .logicalDay) ?? ""
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        self.detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }
}

// MARK: - 账本追加结果

struct AppendOutcome: Equatable, Sendable {
    let appended: [LedgerEntry]
    /// 命中的 idempotencyKey（测试断言用：连调两次必须全部落在这里）
    let skippedDuplicates: [String]
    let index: LedgerIndex

    static func empty(_ index: LedgerIndex) -> AppendOutcome {
        AppendOutcome(appended: [], skippedDuplicates: [], index: index)
    }
}

// MARK: - 校验报告

struct VerifyReport: Equatable, Sendable {
    /// balance == Σ amount
    let isConsistent: Bool
    let indexBalance: Int
    let replayedBalance: Int
    let chainHashMatches: Bool
    let entryCount: Int
    /// 链式哈希首次不匹配的条目（定位篡改）
    let brokenEntryID: UUID?

    static func broken(indexBalance: Int, replayedBalance: Int, entryCount: Int) -> VerifyReport {
        VerifyReport(
            isConsistent: false,
            indexBalance: indexBalance,
            replayedBalance: replayedBalance,
            chainHashMatches: false,
            entryCount: entryCount,
            brokenEntryID: nil
        )
    }
}

// MARK: - 领域类型索引（本文件不重复定义，仅列出所在文件，便于评审 grep）

//  LedgerType / LedgerReason / LedgerEntry / DayAggregate / IdempotencyKey → LedgerModels.swift
//  Pact / PactStatus / PactPhase / ActivePactSnapshot / PendingGate / SchedulingPrecision → PactModels.swift
//  Settings / EarnRule / EarnSource / GateStrength → SettingsModels.swift
//  RuntimeState / ShieldSnapshot / ShieldReason / ClockBaseline / Meta → RuntimeState.swift
//  LedgerIndex → LedgerIndex.swift
//  AppError 及其分类子错误 → AppError.swift
