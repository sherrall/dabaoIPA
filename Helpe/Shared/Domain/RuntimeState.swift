//
//  RuntimeState.swift
//  Shared/Domain
//
//  state.json 的模型 —— **跨进程唯一权威状态**（架构 §2.4）。
//
//  三条铁律（写进注释，评审逐条看）：
//  1. 不能用 `UserDefaults(suiteName:)` 存需要一致性的状态（cfprefsd 无比较交换语义，必丢更新）；
//  2. 唯一写入原语是 `RuntimeStateRepository.mutate(_:)`，其他代码不得直接写 state.json；
//  3. `shield` 快照只用于**渲染文案**；「是否已屏蔽」永远直接问系统（`store.shield.applications`）。
//
//  ⚠️ `RuntimeState` / `ShieldSnapshot` / `FamilyActivitySelection` **都不是 `Sendable`**
//  （`ShieldSnapshot` 由 `ShieldTheme.swift` 拥有，带 UIKit 颜色，天然不能跨线程）。
//  这条「去 Sendable」的补偿纪律（可 grep 验收）：
//    1. 这三个类型的值**只允许在持锁临界区内使用**，不得存入 `actor`、不得被 `Task` 捕获；
//    2. 全仓 `grep -rn "Task.detached"` 只允许出现在 `HealthKitService` 里（那里不碰上述类型）；
//    3. 跨线程传递一律走值类型快照（`Date` / `Int` / `String`），传完即弃。
//

import Foundation

// MARK: - 屏蔽快照（定义在 Shared/Platform/ShieldTheme.swift）

//  为什么这里没有 ShieldReason / ShieldSnapshot：
//  视觉方案与 Shield 渲染细节（双套调色板、文案截断、陈旧判定）由 `Shared/Platform/ShieldTheme.swift`
//  单一拥有 —— 那份文件是 4 个 target 共享的「Shield 唯一事实来源」。
//  本文件只声明「state.json 里有一个 shield 字段」，不重复定义模型（重复定义 = 编译失败）。

// MARK: - 时钟基线（防用户回拨系统时间，架构 §10.2 第 6 条 / v1.4 定稿）

/// 只记「迄今观测到的最大墙钟」。**没有单调钟字段**：
/// `systemUptime` 在设备休眠期间是否推进无法确证，用它做 fail-closed 判定会造成
/// 「锁屏睡 8 小时 → 判定为改时间 → 早上被锁」的灾难性误报。
/// 每次 `mutate` 写入时取 `max(旧值, now)`，`now < highest - 60s` 即判定回拨。
struct ClockBaseline: Codable, Equatable, Sendable {

    /// 迄今观测到的最大墙钟
    var highestObservedWallClock: Date

    init(highestObservedWallClock: Date) {
        self.highestObservedWallClock = highestObservedWallClock
    }

    init(from decoder: Decoder) throws {
        // 独立命名，避免与同文件其它 Codable 类型的 CodingKeys 混淆（评审脚本按名字 grep）
        let c = try decoder.container(keyedBy: ClockBaselineKeys.self)
        // 老版本字段（wallClock）做一次性迁移；都没有则退化为「未观测过」
        if let highest = try c.decodeIfPresent(Date.self, forKey: .highestObservedWallClock) {
            self.highestObservedWallClock = highest
        } else if let legacy = try c.decodeIfPresent(Date.self, forKey: .wallClock) {
            self.highestObservedWallClock = legacy
        } else {
            self.highestObservedWallClock = Date(timeIntervalSince1970: 0)
        }
    }

    private enum ClockBaselineKeys: String, CodingKey {
        case highestObservedWallClock
        /// 老版本字段，仅用于解码迁移（不再写出）
        case wallClock
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: ClockBaselineKeys.self)
        try c.encode(highestObservedWallClock, forKey: .highestObservedWallClock)
    }
}

// MARK: - 日切审计

struct LastSettleAudit: Codable, Equatable, Sendable {
    var dateKey: String
    var forfeitedMinutes: Int
    var baseGrantedMinutes: Int
    var archivedDayCount: Int
    var settledAt: Date

    init(dateKey: String, forfeitedMinutes: Int, baseGrantedMinutes: Int, archivedDayCount: Int, settledAt: Date) {
        self.dateKey = dateKey
        self.forfeitedMinutes = forfeitedMinutes
        self.baseGrantedMinutes = baseGrantedMinutes
        self.archivedDayCount = archivedDayCount
        self.settledAt = settledAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dateKey = try c.decodeIfPresent(String.self, forKey: .dateKey) ?? ""
        self.forfeitedMinutes = try c.decodeIfPresent(Int.self, forKey: .forfeitedMinutes) ?? 0
        self.baseGrantedMinutes = try c.decodeIfPresent(Int.self, forKey: .baseGrantedMinutes) ?? 0
        self.archivedDayCount = try c.decodeIfPresent(Int.self, forKey: .archivedDayCount) ?? 0
        self.settledAt = try c.decodeIfPresent(Date.self, forKey: .settledAt) ?? Date(timeIntervalSince1970: 0)
    }
}

// MARK: - 运行时状态

struct RuntimeState: Codable, Equatable {

    var schemaVersion: Int
    /// 每次写入 +1，用于诊断与乐观校验
    var revision: Int
    var phase: PactPhase
    /// 内联快照：扩展不需要 decode pacts.json
    var activePact: ActivePactSnapshot?
    var shield: ShieldSnapshot
    /// ShieldAction 写入的用户意图
    var pendingGate: PendingGate?
    /// 日切幂等标记
    var lastSettlementDateKey: String?
    var lastGrantedBaseDateKey: String?
    var clockBaseline: ClockBaseline?
    /// 引导是否完成（RootView 用它决定走 Onboarding 还是主 Tab）
    var onboardingCompleted: Bool
    var lastSettleAudit: LastSettleAudit?

    init(
        schemaVersion: Int = RuntimeState.currentSchemaVersion,
        revision: Int = 0,
        phase: PactPhase = .idle,
        activePact: ActivePactSnapshot? = nil,
        shield: ShieldSnapshot = ShieldSnapshot.inactive(),
        pendingGate: PendingGate? = nil,
        lastSettlementDateKey: String? = nil,
        lastGrantedBaseDateKey: String? = nil,
        clockBaseline: ClockBaseline? = nil,
        onboardingCompleted: Bool = false,
        lastSettleAudit: LastSettleAudit? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.phase = phase
        self.activePact = activePact
        self.shield = shield
        self.pendingGate = pendingGate
        self.lastSettlementDateKey = lastSettlementDateKey
        self.lastGrantedBaseDateKey = lastGrantedBaseDateKey
        self.clockBaseline = clockBaseline
        self.onboardingCompleted = onboardingCompleted
        self.lastSettleAudit = lastSettleAudit
    }

    static let currentSchemaVersion = 1

    /// 初始状态（门闭、无约定）—— fail-closed 的默认值
    static let initial = RuntimeState()

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? RuntimeState.currentSchemaVersion
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        self.phase = try c.decodeIfPresent(PactPhase.self, forKey: .phase) ?? .idle
        self.activePact = try c.decodeIfPresent(ActivePactSnapshot.self, forKey: .activePact)
        self.shield = try c.decodeIfPresent(ShieldSnapshot.self, forKey: .shield) ?? .inactive()
        self.pendingGate = try c.decodeIfPresent(PendingGate.self, forKey: .pendingGate)
        self.lastSettlementDateKey = try c.decodeIfPresent(String.self, forKey: .lastSettlementDateKey)
        self.lastGrantedBaseDateKey = try c.decodeIfPresent(String.self, forKey: .lastGrantedBaseDateKey)
        self.clockBaseline = try c.decodeIfPresent(ClockBaseline.self, forKey: .clockBaseline)
        self.onboardingCompleted = try c.decodeIfPresent(Bool.self, forKey: .onboardingCompleted) ?? false
        self.lastSettleAudit = try c.decodeIfPresent(LastSettleAudit.self, forKey: .lastSettleAudit)
    }
}

// MARK: - Meta（安装 ID / schemaVersion / 上次备份时间）

struct Meta: Codable, Equatable, Sendable {

    var installID: UUID
    var schemaVersion: Int
    var createdAt: Date
    var lastBackupAt: Date?
    var lastVerifyAt: Date?
    /// RC-13 哨兵：迄今见过的**最大** pacts.json 条数（见 `MetaRepository` 的单调推进规则）。
    /// 缺省 0（老 meta.json 容错解码）：为 0 时 Reconciler 的历史丢失守卫天然放行 ——
    /// 此时要么还没有任何 pact（无可丢历史，风险窗口为零），要么第一次 upsert 就会把哨兵立起来。
    var lastKnownPactCount: Int

    init(
        installID: UUID = UUID(),
        schemaVersion: Int = RuntimeState.currentSchemaVersion,
        createdAt: Date,
        lastBackupAt: Date? = nil,
        lastVerifyAt: Date? = nil,
        lastKnownPactCount: Int = 0
    ) {
        self.installID = installID
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.lastBackupAt = lastBackupAt
        self.lastVerifyAt = lastVerifyAt
        self.lastKnownPactCount = lastKnownPactCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.installID = try c.decodeIfPresent(UUID.self, forKey: .installID) ?? UUID()
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? RuntimeState.currentSchemaVersion
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        self.lastBackupAt = try c.decodeIfPresent(Date.self, forKey: .lastBackupAt)
        self.lastVerifyAt = try c.decodeIfPresent(Date.self, forKey: .lastVerifyAt)
        self.lastKnownPactCount = try c.decodeIfPresent(Int.self, forKey: .lastKnownPactCount) ?? 0
    }
}
