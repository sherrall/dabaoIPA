//
//  LedgerRepository.swift
//  Shared/Repositories
//
//  分片账本（架构 §3.2）。三层结构：
//
//    data/ledger-YYYY-MM.json   不可变流水（按月分片，append-only）
//              │ 追加时增量更新（O(1)）
//              ▼
//    data/ledger-index.json     余额 + 每日聚合 + 每 reason 当日已赚 + chainHash
//              │ 只在「自检 / 导出 / 迁移」时重算
//              ▼
//    verify(): 重放所有分片 → Σamount 与 chainHash → 与 index 比对
//
//  ⚠️ 铁律：
//  1. 余额查询只读 index（8 KB），**绝不**为了拿余额去 decode 全量流水；
//  2. 所有金额变化只能走 `append`（存在 idempotencyKey 去重），不存在 setBalance；
//  3. `appendWithoutLock` 只允许在已持有 state 锁的临界区内调用。
//

import Foundation

// MARK: - 协议（架构 §7 + 本轮实现所需的补充）

/// ⚠️ 锁归属（每个方法都必须明确属于下列之一，不允许「靠读实现猜」）：
///
/// | 方法 | 自带 `.state` 锁？ |
/// |---|---|
/// | `index` / `balance` / `earned` / `entries` / `allEntries` / `recentEntries` | ❌ 只读，不加锁 |
/// | `append` / `replaceAll` / `archiveDays` | ✅ 全程自带锁 |
/// | `rebuildIndex` | ⚠️ **锁外算、锁内 CAS 发布**（并发时返回 nil，不是错误） |
/// | `verify` | ⚠️ 重放在锁外，**只有写回两个字段时短暂持锁**（见实现注释 ③） |
/// | `appendWithoutLock` | ❌ **要求调用方已持锁**（只允许在 `mutate` 临界区内用） |
protocol LedgerRepository: AnyObject {

    /// O(1)，读 8 KB
    func index() throws -> LedgerIndex
    func entries(inLogicalDay dayKey: String) throws -> [LedgerEntry]
    func entries(from: Date, to: Date) throws -> [LedgerEntry]
    /// 仅导出 / 自检 / 重放使用（扩展路径禁止调用）
    func allEntries() throws -> [LedgerEntry]
    func recentEntries(limit: Int) throws -> [LedgerEntry]

    /// 原子批量追加：同锁内完成「去重 → 写分片 → 增量更新 index」
    @discardableResult
    func append(_ entries: [LedgerEntry]) throws -> AppendOutcome

    /// ⚠️ 已持有 state 锁时的无锁变体（协议要求，保证动态派发）
    @discardableResult
    func appendWithoutLock(_ entries: [LedgerEntry]) throws -> AppendOutcome

    func balance() throws -> Int
    func earned(onLogicalDay dayKey: String, reason: LedgerReason) throws -> Int

    func verify() throws -> VerifyReport
    /// 迁移 / 自愈。**放弃时返回 nil**（期间有新流水），调用方按「下一轮再来」处理，不是错误。
    @discardableResult
    func rebuildIndex() throws -> LedgerIndex?
    /// 仅备份导入
    func replaceAll(with entries: [LedgerEntry]) throws
    /// 归档：摘掉早于 `dayKey` 的日聚合，写到 archive/stats-YYYY.json
    @discardableResult
    func archiveDays(olderThan dayKey: String) throws -> [String: DayAggregate]
}

// MARK: - 分片信封

private struct LedgerShard: Codable {
    var schemaVersion: Int
    var month: String
    var entries: [LedgerEntry]

    init(month: String, entries: [LedgerEntry]) {
        self.schemaVersion = 1
        self.month = month
        self.entries = entries
    }
}

// MARK: - 实现

final class ShardedLedgerRepository: LedgerRepository {

    private let storage: FileStoring
    private let clock: ClockProviding

    init(storage: FileStoring, clock: ClockProviding) {
        self.storage = storage
        self.clock = clock
    }

    // MARK: 读

    func index() throws -> LedgerIndex {
        try storage.read(LedgerIndex.self, Paths.ledgerIndexFile) ?? .empty
    }

    func balance() throws -> Int {
        try index().balance
    }

    func earned(onLogicalDay dayKey: String, reason: LedgerReason) throws -> Int {
        try index().earned(onLogicalDay: dayKey, reason: reason)
    }

    func entries(inLogicalDay dayKey: String) throws -> [LedgerEntry] {
        let month = Paths.month(ofLogicalDay: dayKey)
        return try readShard(month: month).entries
            .filter { $0.dateKey == dayKey }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func entries(from: Date, to: Date) throws -> [LedgerEntry] {
        guard from <= to else { return [] }
        let startKey = clock.dateKey(for: from)
        let endKey = clock.dateKey(for: to)
        var result: [LedgerEntry] = []
        for month in monthRange(from: startKey, to: endKey) {
            let shard = try readShard(month: month)
            result.append(contentsOf: shard.entries.filter { $0.createdAt >= from && $0.createdAt <= to })
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }

    func allEntries() throws -> [LedgerEntry] {
        var result: [LedgerEntry] = []
        for month in try existingMonths() {
            result.append(contentsOf: try readShard(month: month).entries)
        }
        // 重放顺序只认 `LedgerOrder`（sequence → createdAt → id），绝不在这里自己写比较器
        return LedgerOrder.sorted(result)
    }

    func recentEntries(limit: Int) throws -> [LedgerEntry] {
        guard limit > 0 else { return [] }
        var collected: [LedgerEntry] = []
        var cursor = clock.startOfLogicalDay(containing: clock.now)

        // 最多回溯 12 个月：超过这个量级说明用户在界面上要看「很久以前」，那是导出功能的事
        for _ in 0..<12 {
            let month = LogicalDay.monthKey(for: cursor, calendar: clock.calendar)
            let shardEntries = try readShard(month: month).entries
            if !shardEntries.isEmpty {
                collected.append(contentsOf: shardEntries)
                if collected.count >= limit { break }
            }
            guard let previous = clock.calendar.date(byAdding: .month, value: -1, to: cursor) else { break }
            cursor = previous
        }

        return Array(collected.sorted { $0.createdAt > $1.createdAt }.prefix(limit))
    }

    // MARK: 写

    @discardableResult
    func append(_ entries: [LedgerEntry]) throws -> AppendOutcome {
        try storage.withLock(.state) {
            try appendCore(entries)
        }
    }

    @discardableResult
    func appendWithoutLock(_ entries: [LedgerEntry]) throws -> AppendOutcome {
        try appendCore(entries)
    }

    /// 🔑 通用模式「**锁外算、锁内 CAS 发布**」（架构 §10.0 原则 7 / 审阅 C5 止损）。
    ///
    /// 判据：**看到锁内出现 IO 密集或 O(n) 计算，就问「这段计算需要锁吗，还是只有最后那次写需要锁」。**
    /// - 计算（贵、幂等、可重算）→ 锁外做，锁内校验版本号（CAS）；
    /// - 副作用（便宜、幂等）→ 锁内重新判定一次（比 CAS 更强，见 `Reconciler.repairDoorMismatch`）。
    ///
    /// 收益：持锁时长从「decode 全年分片 + replay」（**估算，未实测**：最坏 12 个分片解码）
    /// 降到「一次读 index + 一次原子写」，扩展那边 150 ms 等锁的超时风险从根上消失。
    ///
    /// 旧实现（整段进锁）的正确性没问题，问题只在持锁时长；旧旧实现（锁外读 → 锁内整份写回）
    /// 会漏掉窗口内的 append → 余额凭空少掉。**两个坑都不能踩。**
    @discardableResult
    func rebuildIndex() throws -> LedgerIndex? {
        // ── 锁外：读 + 计算（最贵的一段，绝不能进锁）
        let base = try index()
        var entries = try allEntries()

        // 一次性迁移：老流水没有 `sequence` → 必须先补号（C4：同 createdAt 的重放顺序）
        if LedgerOrder.needsSequenceMigration(entries) {
            entries = try backfillSequences()
        }
        var rebuilt = LedgerIndex.replay(entries: entries)
        // C4：走到这里 entries 已经全部带序号（老数据在上面被 backfillSequences 补过），
        // 混合态永久消失 → 发布的索引带上标记，append 热路径不必再全量扫描检测。
        rebuilt.sequencesBackfilled = true

        // ── 锁内：只做发布
        return try storage.withLock(.state) {
            let current = try self.index()
            guard current.revision == base.revision else {
                Log.ledger.notice(
                    "索引重建放弃：期间有新流水（revision \(base.revision, privacy: .public) → \(current.revision, privacy: .public)），下一轮再来"
                )
                return nil
            }
            rebuilt.revision = current.revision + 1
            rebuilt.lastVerifyAt = clock.now
            rebuilt.needsVerify = false
            try writeIndex(rebuilt)
            Log.ledger.notice("索引已重建：\(entries.count, privacy: .public) 条流水，余额 \(rebuilt.balance, privacy: .public)")
            return rebuilt
        }
    }

    /// 一次性迁移：老流水缺 `sequence` → 按 `LedgerOrder` 排好后补号并**回写分片**。
    /// ⚠️ 它要写分片，所以必须整体在 `.state` 锁内（否则并发 append 会丢流水）。
    /// 只在老数据首次遇到时执行一次，不进热路径。
    private func backfillSequences() throws -> [LedgerEntry] {
        try storage.withLock(.state) {
            let entries = LedgerOrder.renumbered(try allEntries())
            var byMonth: [String: [LedgerEntry]] = [:]
            for entry in entries {
                byMonth[Paths.month(ofLogicalDay: entry.dateKey), default: []].append(entry)
            }
            for (month, monthEntries) in byMonth {
                try writeShard(month: month, entries: monthEntries)
            }
            Log.ledger.notice("已为 \(entries.count, privacy: .public) 条老流水补写序号（一次性迁移）")
            return entries
        }
    }

    /// C4 混合态回填（一次性）：append 时发现「无序号老条目（`sequence == nil`）」尚存 →
    /// 先全局补号并回写分片，再继续 append。
    ///
    /// 📌 钉子（判据唯一性，请勿删）：**必须全局补号，不能只补「本次触碰的分片」** ——
    /// `LedgerOrder` 把 nil 排在最后，未触碰月份的老条目在重放里仍会排到新条目之后，
    /// 而增量链里它们排在最前（先写入先入链）→ 两条路径顺序相反 → chainHash 永久误报。
    /// 混合态只出现一次（老数据首次遇到新写入），回填后永久消失；
    /// 为了不让 append 热路径每次都 decode 全部 12 个分片做检测，
    /// 「已确认无残留」持久化在 `LedgerIndex.sequencesBackfilled`（补号完成 → 置 true）。
    ///
    /// ⚠️ 本方法**不取锁**：只在已持有 `.state` 锁的 `appendCore` 里调用
    /// （照 `appendWithoutLock` 的既有模式）。生产实现 `AtomicJSONStore` 的锁不可重入，
    /// 在锁内再 `withLock(.state)` 会直接死锁 —— 这也是它与 `backfillSequences()`
    /// （rebuildIndex 专用，自带锁）不能合并的原因。
    private func backfillLegacySequencesIfNeeded(index: inout LedgerIndex) throws {
        guard !index.sequencesBackfilled else { return }
        let all = try allEntries()
        if LedgerOrder.needsSequenceMigration(all) {
            let renumbered = LedgerOrder.renumbered(all)
            var byMonth: [String: [LedgerEntry]] = [:]
            for entry in renumbered {
                byMonth[Paths.month(ofLogicalDay: entry.dateKey), default: []].append(entry)
            }
            for (month, monthEntries) in byMonth {
                try writeShard(month: month, entries: monthEntries)
            }
            // chainHash 是顺序敏感的：补号改变了重放顺序 → 必须按新顺序重算链。
            // 聚合字段（balance / byLogicalDay）与顺序无关，但用重放结果整体替换最不易漂移；
            // 校验元数据（revision / lastVerifyAt / needsVerify）不属于本次计算，原样保留。
            var replayed = LedgerIndex.replay(entries: renumbered)
            replayed.revision = index.revision
            replayed.lastVerifyAt = index.lastVerifyAt
            replayed.needsVerify = index.needsVerify
            replayed.sequencesBackfilled = true
            Log.ledger.notice("append 前为 \(renumbered.count, privacy: .public) 条老流水补写序号（一次性迁移）")
            index = replayed
        } else {
            // 没有老数据：只推进标记，以后每次 append 不必再全量扫描
            index.sequencesBackfilled = true
        }
    }

    func replaceAll(with entries: [LedgerEntry]) throws {
        try storage.withLock(.state) {
            // ⚠️ 审阅 C4：备份里的原始顺序不可信（可能来自别的安装 / 旧版本），
            // 统一按 LedgerOrder 排序后重新编号，保证导入后 verify() 立刻一致。
            let ordered = LedgerOrder.renumbered(entries)

            // 1. 按月分组写入（先清掉旧分片，避免「删掉的历史被 .bak 复活」）
            var grouped: [String: [LedgerEntry]] = [:]
            for entry in ordered {
                let month = Paths.month(ofLogicalDay: entry.dateKey)
                grouped[month, default: []].append(entry)
            }
            let existing = try existingShardFileNames()
            for fileName in existing {
                guard let month = Paths.month(fromLedgerShardFileName: fileName) else { continue }
                if grouped[month] == nil {
                    try storage.remove(Paths.ledgerShard(month: month))
                }
            }
            for (month, monthEntries) in grouped {
                try writeShard(month: month, entries: monthEntries)
            }
            // 2. 全量重算索引
            let rebuilt = LedgerIndex.replay(entries: ordered)
            var index = rebuilt
            // C4：ordered 已重新编号（无 nil）→ 混合态消失，标记置 true（同 rebuildIndex）
            index.sequencesBackfilled = true
            index.revision += 1
            index.lastVerifyAt = clock.now
            index.needsVerify = false
            try writeIndex(index)
        }
    }

    @discardableResult
    func archiveDays(olderThan dayKey: String) throws -> [String: DayAggregate] {
        try storage.withLock(.state) {
            var index = try self.index()
            let removed = index.archiveDays(olderThan: dayKey)
            guard !removed.isEmpty else { return [:] }
            try mergeIntoArchive(removed)
            index.revision += 1
            try writeIndex(index)
            return removed
        }
    }

    // MARK: 自检

    func verify() throws -> VerifyReport {
        // ⚠️ 审阅 C5 + R4：**重活（重放全量分片）在锁外做，锁内只改自己那两个字段**。
        //
        // 演进史（别退回任何一步）：
        //   ① 最初：锁外读 index → 锁内整份写回 → 窗口内的 append 成果被旧快照覆盖 = 余额回退；
        //   ② 一度改成「读-算-写全在锁内」→ 正确，但把「decode 最多 12 个分片 + 链式哈希」
        //      塞进 `.state` 临界区，扩展那边 150 ms 等锁会直接超时（**估算，未实测**：
        //      依据是 `allEntries()` 逐月 `readShard` 解码）；
        //   ③ 现在：锁外重放 → 锁内**重读 index**，只改 `lastVerifyAt` / `needsVerify` 两个字段。
        //      这里**不需要 CAS**：改的是两个「校验元数据」字段，谁写谁赢都不影响账目；
        //      重读保证并发 append 的 balance 不会被冲掉（T2 用例守这一条）。
        let snapshot = try index()
        let entries = try allEntries()
        let replayedBalance = entries.reduce(0) { $0 + $1.amount }
        let replayedHash = ChainHash.replay(entries: entries)
        let hashMatches = (replayedHash == snapshot.chainHash)
        let consistent = (replayedBalance == snapshot.balance)

        let report = VerifyReport(
            isConsistent: consistent,
            indexBalance: snapshot.balance,
            replayedBalance: replayedBalance,
            chainHashMatches: hashMatches,
            entryCount: entries.count,
            brokenEntryID: nil
        )

        let now = clock.now
        try? storage.withLock(.state) {
            // ⚠️ **必须锁内重读**，绝不能 `var updated = index; writeIndex(updated)`（整结构回写）：
            // 那会把窗口内并发 append 的 balance 一起冲掉 → 表现是「余额凭空减少」，
            // 下次自检又重建回来，看起来像「自己好了」。
            // 这里只改本方法拥有的两个字段，其余字段一律以锁内读到的最新索引为准。
            guard var fresh = try? self.index() else { return }
            fresh.lastVerifyAt = now
            fresh.needsVerify = !(consistent && hashMatches)
            try? writeIndex(fresh)
        }

        return report
    }

    // MARK: - 追加核心

    private func appendCore(_ entries: [LedgerEntry]) throws -> AppendOutcome {
        var index = try index()
        guard !entries.isEmpty else { return .empty(index) }

        // ── 混合态回填（C4）：分片里还残留无序号老条目时先全局补号，见方法注释。
        try backfillLegacySequencesIfNeeded(index: &index)

        var shardCache: [String: [LedgerEntry]] = [:]
        var keySets: [String: Set<String>] = [:]
        var touchedMonths: Set<String> = []
        var appended: [LedgerEntry] = []
        var skipped: [String] = []
        var nextSequence = index.nextSequence

        // 输入顺序即序号顺序：调用方按业务发生顺序传入（同一次 syncHealth 的三条就是同一时刻）
        for entry in entries {
            let month = Paths.month(ofLogicalDay: entry.dateKey)

            if keySets[month] == nil {
                let existing = try readShard(month: month).entries
                shardCache[month] = existing
                keySets[month] = Set(existing.map { $0.idempotencyKey })
            }

            let existsInShard = keySets[month]?.contains(entry.idempotencyKey) ?? false
            let existsInRecent = index.recentIdempotencyKeys.contains(entry.idempotencyKey)
            if existsInShard || existsInRecent {
                skipped.append(entry.idempotencyKey)
                continue
            }

            // ⚠️ 审阅 C4：写入前分配单调递增序号，让「增量顺序」与「重放顺序」是同一个事实
            var sequenced = entry
            sequenced.sequence = nextSequence
            nextSequence += 1

            keySets[month, default: []].insert(entry.idempotencyKey)
            shardCache[month, default: []].append(sequenced)
            index.apply(sequenced)
            appended.append(sequenced)
            touchedMonths.insert(month)
        }

        guard !appended.isEmpty else {
            return AppendOutcome(appended: [], skippedDuplicates: skipped, index: index)
        }

        // 先写分片、再写索引：这样即使进程在中间被杀，索引仍指向**较旧**的一致快照，
        // Reconciler 的「重放求和」能发现差异并重建（反向顺序会丢流水）。
        for month in touchedMonths.sorted() {
            try writeShard(month: month, entries: shardCache[month] ?? [])
        }
        index.revision += 1
        try writeIndex(index)

        return AppendOutcome(appended: appended, skippedDuplicates: skipped, index: index)
    }

    // MARK: - 分片 IO

    private func readShard(month: String) throws -> LedgerShard {
        let path = Paths.ledgerShard(month: month)
        guard let data = try storage.readData(path) else {
            return LedgerShard(month: month, entries: [])
        }
        if let shard = JSONCoding.decodeIfPossible(LedgerShard.self, from: data) {
            return shard
        }
        // 兼容裸数组（备份导入 / 早期格式）
        if let entries = JSONCoding.decodeIfPossible([LedgerEntry].self, from: data) {
            return LedgerShard(month: month, entries: entries)
        }
        // 主文件坏了 → 试 .bak（AtomicJSONStore.read 的等价逻辑，这里要拿到原始字节所以自己走一遍）
        if let backup = try storage.readData(path + ".bak"),
           let shard = JSONCoding.decodeIfPossible(LedgerShard.self, from: backup) {
            Log.ledger.error("分片解码失败，已从 .bak 恢复：\(path, privacy: .public)")
            return shard
        }
        if let backup = try storage.readData(path + ".bak"),
           let entries = JSONCoding.decodeIfPossible([LedgerEntry].self, from: backup) {
            Log.ledger.error("分片解码失败，已从 .bak 恢复（裸数组）：\(path, privacy: .public)")
            return LedgerShard(month: month, entries: entries)
        }
        throw AppError.ledger(.shardCorrupted(path: path))
    }

    private func writeShard(month: String, entries: [LedgerEntry]) throws {
        let shard = LedgerShard(month: month, entries: entries)
        try storage.write(shard, to: Paths.ledgerShard(month: month))
    }

    private func writeIndex(_ index: LedgerIndex) throws {
        try storage.write(index, to: Paths.ledgerIndexFile)
    }

    private func existingShardFileNames() throws -> [String] {
        try storage.childFileNames(Paths.dataDirectory)
            .filter { Paths.month(fromLedgerShardFileName: $0) != nil }
    }

    private func existingMonths() throws -> [String] {
        try existingShardFileNames()
            .compactMap { Paths.month(fromLedgerShardFileName: $0) }
            .sorted()
    }

    /// `2026-10` → `2026-12`（闭区间，用于按时间跨月查询）
    private func monthRange(from startDayKey: String, to endDayKey: String) -> [String] {
        var months: [String] = []
        let startMonth = Paths.month(ofLogicalDay: startDayKey)
        let endMonth = Paths.month(ofLogicalDay: endDayKey)
        guard startMonth <= endMonth else { return [endMonth] }

        var cursor = startMonth
        var guardCounter = 0
        while cursor <= endMonth, guardCounter < 240 {
            months.append(cursor)
            guard let next = nextMonth(cursor) else { break }
            cursor = next
            guardCounter += 1
        }
        return months
    }

    private func nextMonth(_ month: String) -> String? {
        let components = month.split(separator: "-")
        guard components.count == 2,
              let year = Int(components[0]),
              let monthValue = Int(components[1]) else { return nil }
        if monthValue >= 12 {
            return "\(year + 1)-01"
        }
        let nextMonth = monthValue + 1
        let padded = nextMonth < 10 ? "0\(nextMonth)" : "\(nextMonth)"
        return "\(year)-\(padded)"
    }

    // MARK: - 归档

    /// 合并写 `archive/stats-YYYY.json`（只影响复盘，不影响余额）
    private func mergeIntoArchive(_ removed: [String: DayAggregate]) throws {
        var byYear: [String: [String: DayAggregate]] = [:]
        for (dayKey, aggregate) in removed {
            let year = String(dayKey.prefix(4))
            byYear[year, default: [:]][dayKey] = aggregate
        }
        for (year, days) in byYear {
            let path = Paths.archiveStats(year: year)
            var existing = (try? storage.read([String: DayAggregate].self, path)) ?? [:]
            for (dayKey, aggregate) in days {
                existing[dayKey] = aggregate
            }
            try storage.write(existing, to: path)
        }
    }
}
