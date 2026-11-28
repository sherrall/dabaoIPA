//
//  LedgerIndex.swift
//  Shared/Domain
//
//  账本索引（`data/ledger-index.json`，2–8 KB）。**所有进程读余额只读它**（架构 §3.2），
//  绝不为了拿余额去 decode 全量流水 —— 那是扩展被系统 kill 的头号原因。
//
//  字段责任：
//  - balance / lifetimeEarned / lifetimeSpent：余额与累计（O(1) 查询）
//  - byLogicalDay：复盘统计的唯一数据源（F6 不碰原始流水）
//  - earnedByReasonOnDay：**每日上限判定的唯一依据**（按日分桶，日切自然归零）
//  - chainHash：完整性校验的 O(1) 版本（链式 SHA256）
//  - recentIdempotencyKeys：跨月边界的去重快路径（有界 1024 条）
//

import Foundation

struct LedgerIndex: Codable, Equatable, Sendable {

    var schemaVersion: Int
    var revision: Int
    var balance: Int
    var lifetimeEarned: Int
    var lifetimeSpent: Int
    var byLogicalDay: [String: DayAggregate]
    /// `[dateKey: [reasonRawValue: minutes]]`
    var earnedByReasonOnDay: [String: [String: Int]]
    var lastEntryID: UUID?
    var lastEntryAt: Date?
    var chainHash: String
    var entriesCount: Int
    var lastVerifyAt: Date?
    var needsVerify: Bool
    var recentIdempotencyKeys: [String]
    /// 下一条流水的序号（`LedgerEntry.sequence` 的分配器，架构 §3.2 / 审阅 C4）
    var nextSequence: Int
    /// C4：是否已确认「全量流水都带序号」（老数据一次性补号已完成）。
    /// 缺省 false（老索引容错解码）：append 热路径只在它为 false 时做一次全量检测/回填，
    /// 补号完成后永久置 true —— 混合态（nil 老条目 + 有序号新条目共存）只出现一次，
    /// 没有这个标记的话每次 append 都得 decode 全部分片来做检测，不可接受。
    var sequencesBackfilled: Bool

    /// 去重快路径的上限（只影响「跨月重复写」的兜底，不影响正确性）
    static let recentKeysLimit = 1024
    /// byLogicalDay 保留天数（更早的折叠进 archive/，架构 §3.2）
    static let dayRetentionLimit = 400

    init(
        schemaVersion: Int = 1,
        revision: Int = 0,
        balance: Int = 0,
        lifetimeEarned: Int = 0,
        lifetimeSpent: Int = 0,
        byLogicalDay: [String: DayAggregate] = [:],
        earnedByReasonOnDay: [String: [String: Int]] = [:],
        lastEntryID: UUID? = nil,
        lastEntryAt: Date? = nil,
        chainHash: String = ChainHash.genesis,
        entriesCount: Int = 0,
        lastVerifyAt: Date? = nil,
        needsVerify: Bool = false,
        recentIdempotencyKeys: [String] = [],
        nextSequence: Int = 0,
        sequencesBackfilled: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.balance = balance
        self.lifetimeEarned = lifetimeEarned
        self.lifetimeSpent = lifetimeSpent
        self.byLogicalDay = byLogicalDay
        self.earnedByReasonOnDay = earnedByReasonOnDay
        self.lastEntryID = lastEntryID
        self.lastEntryAt = lastEntryAt
        self.chainHash = chainHash
        self.entriesCount = entriesCount
        self.lastVerifyAt = lastVerifyAt
        self.needsVerify = needsVerify
        self.recentIdempotencyKeys = recentIdempotencyKeys
        self.nextSequence = nextSequence
        self.sequencesBackfilled = sequencesBackfilled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        self.balance = try c.decodeIfPresent(Int.self, forKey: .balance) ?? 0
        self.lifetimeEarned = try c.decodeIfPresent(Int.self, forKey: .lifetimeEarned) ?? 0
        self.lifetimeSpent = try c.decodeIfPresent(Int.self, forKey: .lifetimeSpent) ?? 0
        self.byLogicalDay = try c.decodeIfPresent([String: DayAggregate].self, forKey: .byLogicalDay) ?? [:]
        self.earnedByReasonOnDay = try c.decodeIfPresent([String: [String: Int]].self, forKey: .earnedByReasonOnDay) ?? [:]
        self.lastEntryID = try c.decodeIfPresent(UUID.self, forKey: .lastEntryID)
        self.lastEntryAt = try c.decodeIfPresent(Date.self, forKey: .lastEntryAt)
        self.chainHash = try c.decodeIfPresent(String.self, forKey: .chainHash) ?? ChainHash.genesis
        self.entriesCount = try c.decodeIfPresent(Int.self, forKey: .entriesCount) ?? 0
        self.lastVerifyAt = try c.decodeIfPresent(Date.self, forKey: .lastVerifyAt)
        self.needsVerify = try c.decodeIfPresent(Bool.self, forKey: .needsVerify) ?? false
        self.recentIdempotencyKeys = try c.decodeIfPresent([String].self, forKey: .recentIdempotencyKeys) ?? []
        // 老索引没有 nextSequence：用 entriesCount 兜底（最多让老数据重排一次，不会撞号）
        self.nextSequence = try c.decodeIfPresent(Int.self, forKey: .nextSequence) ?? self.entriesCount
        // 老索引没有这个标记 → 视为「尚未确认补号」，append 侧会补做一次检测（一次性）
        self.sequencesBackfilled = try c.decodeIfPresent(Bool.self, forKey: .sequencesBackfilled) ?? false
    }

    static let empty = LedgerIndex()

    // MARK: - 增量聚合（O(1)，append 时调用）

    /// 把一条流水并入索引。
    /// ⚠️ 语义方向以 `amount` 正负为准（不信任可能被篡改的 `type` 字段），
    /// 这样即使备份里 `type` 写错，也不会把支出算成当日收入而突破每日上限。
    mutating func apply(_ entry: LedgerEntry) {
        balance += entry.amount

        if entry.amount >= 0 {
            lifetimeEarned += entry.amount
        } else {
            lifetimeSpent += -entry.amount
        }

        var day = byLogicalDay[entry.dateKey] ?? .zero
        if entry.amount < 0 {
            day.spend += -entry.amount
        } else {
            day.earn += entry.amount
        }
        if entry.reason == .pact {
            day.pactCount += 1
        }
        byLogicalDay[entry.dateKey] = day

        if entry.amount > 0 {
            var bucket = earnedByReasonOnDay[entry.dateKey] ?? [:]
            bucket[entry.reason.rawValue, default: 0] += entry.amount
            earnedByReasonOnDay[entry.dateKey] = bucket
        }

        chainHash = ChainHash.next(previous: chainHash, entry: entry)
        lastEntryID = entry.id
        lastEntryAt = entry.createdAt
        entriesCount += 1
        // 序号分配器跟随实际写入的序号（重放时同样成立，因为重放也按序号顺序 apply）
        if let sequence = entry.sequence, sequence >= nextSequence {
            nextSequence = sequence + 1
        }
        rememberKey(entry.idempotencyKey)
    }

    mutating func rememberKey(_ key: String) {
        recentIdempotencyKeys.append(key)
        if recentIdempotencyKeys.count > LedgerIndex.recentKeysLimit {
            recentIdempotencyKeys.removeFirst(recentIdempotencyKeys.count - LedgerIndex.recentKeysLimit)
        }
    }

    // MARK: - 查询

    func earned(onLogicalDay dayKey: String, reason: LedgerReason) -> Int {
        earnedByReasonOnDay[dayKey]?[reason.rawValue] ?? 0
    }

    func earned(onLogicalDay dayKey: String) -> Int {
        (earnedByReasonOnDay[dayKey] ?? [:]).values.reduce(0, +)
    }

    func aggregate(forLogicalDay dayKey: String) -> DayAggregate {
        byLogicalDay[dayKey] ?? .zero
    }

    // MARK: - 全量重放（仅 verify / rebuild / 导入使用）

    /// 从零重放全部流水，得到与增量路径**应当一致**的索引。
    /// ⚠️ 调用方必须传入 `LedgerOrder.sorted(_:)` 排好序的数组，否则链式哈希会与增量路径不一致
    /// （同一 `createdAt` 的多条流水顺序不确定 —— 这正是审阅 C4 的根因）。
    static func replay(entries: [LedgerEntry]) -> LedgerIndex {
        var index = LedgerIndex.empty
        for entry in entries {
            index.apply(entry)
        }
        return index
    }

    // MARK: - 归档裁剪

    /// 把早于 `cutoffDayKey` 的日聚合从索引里摘掉，返回被摘掉的部分（调用方写入 archive/stats-YYYY.json）。
    /// 只动统计字段，**绝不动 balance / chainHash / entriesCount**（余额与完整性不受归档影响）。
    mutating func archiveDays(olderThan cutoffDayKey: String) -> [String: DayAggregate] {
        var removed: [String: DayAggregate] = [:]
        for (dayKey, aggregate) in byLogicalDay where dayKey < cutoffDayKey {
            removed[dayKey] = aggregate
        }
        for dayKey in removed.keys {
            byLogicalDay.removeValue(forKey: dayKey)
        }
        // earnedByReasonOnDay 只保留最近 400 天（每日上限判定只需要当日，历史留 400 天够复盘）
        var removedReasons: [String] = []
        for dayKey in earnedByReasonOnDay.keys where dayKey < cutoffDayKey {
            removedReasons.append(dayKey)
        }
        for dayKey in removedReasons {
            earnedByReasonOnDay.removeValue(forKey: dayKey)
        }
        return removed
    }
}

// MARK: - 重放顺序（唯一事实来源）

/// 全项目**唯一**允许给流水排序的地方（审阅 C4）。
///
/// 增量写入与全量重放必须用同一个比较函数，否则 `chainHash` 会对不上：
/// `createdAt` 会重复（`syncHealthToLedger` 一次写 step / exercise / mindful 三条，共用同一个 `now`），
/// 只按时间 + UUID 排序时结果是随机的。
///
/// 顺序：`sequence` 升序 → `createdAt` 升序 → `id` 字符串升序。
/// `sequence == nil`（老数据）排到最后，由 `rebuildIndex` 一次性补号并回写。
enum LedgerOrder {

    static func sorted(_ entries: [LedgerEntry]) -> [LedgerEntry] {
        entries.sorted(by: precedes)
    }

    static func precedes(_ lhs: LedgerEntry, _ rhs: LedgerEntry) -> Bool {
        let left = lhs.sequence ?? Int.max
        let right = rhs.sequence ?? Int.max
        if left != right { return left < right }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /// 是否需要一次性补号（存在老数据）
    static func needsSequenceMigration(_ entries: [LedgerEntry]) -> Bool {
        entries.contains { $0.sequence == nil }
    }

    /// 按当前顺序重新编号（0..<n），返回新数组。只在迁移时调用。
    static func renumbered(_ entries: [LedgerEntry]) -> [LedgerEntry] {
        var result = sorted(entries)
        for index in result.indices {
            result[index].sequence = index
        }
        return result
    }
}
