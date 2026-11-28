//
//  Phase3LedgerAndRenderTests.swift
//  HelpeTests
//
//  Phase 3 另外四类高危缺陷的可判定用例：
//   D. 链式哈希：增量按 **append 顺序**、重放按 `(createdAt, id)` 排序 →
//      同一时间戳的多条流水会让 `verify()` 天天误报（"自检天天误报"）。
//   E. 账本自检的其它三个物理前提：`.bak` 不是第二个分片、并发 append 不丢更新、
//      扩展/Monitor 路径不得全量 decode 流水（V6 的时间预算）。
//   F. 日切的两个崩溃点：裁剪成功但标记未落盘、裁剪中途被杀。
//   G. Shield 渲染：`state.json` 里被旧版本/被改坏的超长文案**绕过** `fitted(...)` 后，
//      经 `presentation` 上屏前仍必须被压回上限（Codable 绕过 + 出口 clamped 双保险）。
//
//  替身：本文件新增 `CountingStore`（读路径计数，用于「调用次数断言」这种耗时代理的等价物）。
//

import XCTest
import FamilyControls
@testable import Helpe

// MARK: - 跨线程传值（AppEnvironment 不是 Sendable）

private final class EnvBox: @unchecked Sendable {
    let env: AppEnvironment
    init(_ env: AppEnvironment) { self.env = env }
}

// MARK: - 替身：读路径计数（等价于「耗时代理」，但确定性强、无 flakiness）

private final class CountingStore: FileStoring {

    let base: InMemoryFileStore
    private(set) var readLog: [String] = []

    init(_ base: InMemoryFileStore = InMemoryFileStore()) {
        self.base = base
    }

    var rootURL: URL { base.rootURL }

    func ensureDirectories() throws { try base.ensureDirectories() }
    func url(_ relativePath: String) -> URL { base.url(relativePath) }
    func exists(_ relativePath: String) -> Bool { base.exists(relativePath) }

    func read<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T? {
        readLog.append(relativePath)
        return try base.read(type, relativePath)
    }

    func write<T: Encodable>(_ value: T, to relativePath: String) throws {
        try base.write(value, to: relativePath)
    }

    func readData(_ relativePath: String) throws -> Data? {
        readLog.append(relativePath)
        return try base.readData(relativePath)
    }

    func writeData(_ data: Data, to relativePath: String) throws { try base.writeData(data, to: relativePath) }
    func remove(_ relativePath: String) throws { try base.remove(relativePath) }
    func childFileNames(_ relativeDirectory: String) throws -> [String] { try base.childFileNames(relativeDirectory) }

    func withLock<T>(_ name: LockName, timeout: TimeInterval, _ body: () throws -> T) throws -> T {
        try base.withLock(name, timeout: timeout, body)
    }

    /// 命中账本分片的读次数（`data/ledger-YYYY-MM.json`）
    var ledgerShardReads: Int {
        readLog.filter { $0.hasPrefix("data/ledger-") && $0.hasSuffix(".json") }.count
    }

    func resetLog() { readLog.removeAll() }
}

// MARK: - 用例

final class Phase3LedgerAndRenderTests: XCTestCase {

    private var clock = FakeClock("2026-11-28T10:00:00+08:00")

    override func setUpWithError() throws {
        try super.setUpWithError()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
    }

    private func makeEnv(storage: FileStoring) throws -> AppEnvironment {
        try storage.ensureDirectories()
        return AppEnvironment.testing(
            storage: storage,
            clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(),
            health: FakeHealth()
        )
    }

    // MARK: - D. 链式哈希：同一 createdAt 三条流水，增量链必须等于重放链

    /// 复现路径：`LedgerIndex.apply` 是**追加顺序**的增量，`allEntries()` 走 `LedgerOrder.sorted`
    /// （`sequence` → `createdAt` → `id`）。只要同一毫秒写进两条（真实场景：日切里「裁剪 + 发基础额度」、
    /// 健康同步一次写三条），而重放顺序与追加顺序不一致，`verify().chainHashMatches` 就是 false。
    ///
    /// ✅ **C4 已修（`LedgerEntry.sequence`）**：`appendCore` 按追加顺序分配序号，两条路径同序 → 绿。
    /// 回退判据：把 `allEntries()` 的排序改回 `(createdAt, id)`，或让 `appendCore` 不分配 sequence → 立刻红。
    /// 这条用例同时是「**同一个字段被两条路径读**」的看门狗：以后任何人给 `allEntries()` 换排序都要先过它。
    func testChainHashIncrementalMatchesReplayWhenTimestampsCollide() throws {
        let env = try makeEnv(storage: InMemoryFileStore())
        _ = try env.dayCycle.ensureSettled()                     // 余额 30
        let now = clock.now
        let day = clock.dateKey(for: now)

        // 三个确定顺序的 id：故意按 3 → 2 → 1 追加（与 (createdAt, id) 排序相反）
        func makeID(_ n: Int) throws -> UUID {
            try XCTUnwrap(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n)))
        }
        let id3 = try makeID(3)
        let id2 = try makeID(2)
        let id1 = try makeID(1)

        let batch = [
            LedgerEntry(id: id3, type: .earn, amount: 1, reason: .mindful,
                        createdAt: now, dateKey: day, idempotencyKey: "mindful:\(day):t1"),
            LedgerEntry(id: id2, type: .earn, amount: 2, reason: .mindful,
                        createdAt: now, dateKey: day, idempotencyKey: "mindful:\(day):t3"),
            LedgerEntry(id: id1, type: .earn, amount: 3, reason: .step,
                        createdAt: now, dateKey: day, idempotencyKey: "step:\(day):t3")
        ]
        let outcome = try env.ledgerRepo.append(batch)
        XCTAssertEqual(outcome.appended.count, 3)
        XCTAssertEqual(try env.ledger.balance(), 36, "30 + 1 + 2 + 3")

        let report = try env.ledgerRepo.verify()

        // 余额永远对得上（这正是「余额凭空变多 / 链不一致」互相掩护的原因）
        XCTAssertTrue(report.isConsistent)
        XCTAssertEqual(report.replayedBalance, 36)

        // ── 缺陷判据：增量链 ≠ 重放链
        XCTAssertTrue(
            report.chainHashMatches,
            "同一 createdAt 的多条流水重放顺序不确定：verify() 必须与 append 顺序一致（需给 LedgerEntry 加 sequence）"
        )

        // 佐证：按 (createdAt, id) 排序重放得到的链尾，与「按追加顺序」重放得到的不相等
        let byID = batch.sorted { $0.id.uuidString < $1.id.uuidString }
        let sortedChain = ChainHash.replay(entries: byID)
        let appendChain = ChainHash.replay(entries: batch)
        XCTAssertNotEqual(sortedChain, appendChain,
                          "此用例依赖「两种顺序产生不同链尾」这一前提；若相等说明构造失效")
    }

    /// C4 的**迁移面**：老版本写下的流水没有 `sequence`（`sequence == nil`）。
    /// 这种分片一旦被 `verify()` 直接重放，顺序只能退回 `(createdAt, id)` —— 又是随机的。
    /// 所以 `rebuildIndex()` 必须先补号并**回写分片**，之后 `verify()` 才可能一致。
    ///
    /// 构造手法：直接写一份「裸数组」分片（`readShard` 的兼容分支，等价于 1.0 的数据格式）。
    func testLegacyEntriesWithoutSequenceAreBackfilledAndChainStaysConsistent() throws {
        let store = InMemoryFileStore()
        try store.ensureDirectories()
        let env = AppEnvironment.testing(
            storage: store, clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )

        let now = clock.now
        let day = clock.dateKey(for: now)
        func makeID(_ n: Int) throws -> UUID {
            try XCTUnwrap(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n)))
        }
        // 三条同 createdAt、无 sequence、id 顺序与「业务发生顺序」相反（老数据就是这样烂的）
        let legacy = [
            LedgerEntry(id: try makeID(1), type: .earn, amount: 3, reason: .step,
                        createdAt: now, dateKey: day, idempotencyKey: "step:\(day):t3", sequence: nil),
            LedgerEntry(id: try makeID(2), type: .earn, amount: 2, reason: .exercise,
                        createdAt: now, dateKey: day, idempotencyKey: "exercise:\(day):t2", sequence: nil),
            LedgerEntry(id: try makeID(3), type: .earn, amount: 1, reason: .mindful,
                        createdAt: now, dateKey: day, idempotencyKey: "mindful:\(day):t1", sequence: nil)
        ]
        try store.writeData(try JSONCoding.data(legacy), to: Paths.ledgerShard(month: "2026-11"))

        let rebuilt = try env.ledgerRepo.rebuildIndex()
        let index = try XCTUnwrap(rebuilt, "无并发写入时必须成功发布")

        XCTAssertEqual(index.balance, 6)
        XCTAssertEqual(index.entriesCount, 3)

        let migrated = try env.ledgerRepo.allEntries()
        XCTAssertEqual(migrated.compactMap { $0.sequence }, [0, 1, 2], "补号必须连续且从 0 开始")
        XCTAssertTrue(migrated.allSatisfy { $0.sequence != nil }, "迁移后不允许残留 nil")

        // 迁移之后自检必须立刻一致（余额 + 链）
        let report = try env.ledgerRepo.verify()
        XCTAssertTrue(report.isConsistent)
        XCTAssertTrue(report.chainHashMatches, "补号不得让历史哈希失效（canonicalPayload 不含 sequence）")

        // 幂等：再跑一次不产生新的补号
        _ = try env.ledgerRepo.rebuildIndex()
        XCTAssertEqual(try env.ledgerRepo.allEntries().compactMap { $0.sequence }, [0, 1, 2])
    }

    /// `rebuildIndex()` 的 **CAS 放弃分支**：锁内发现 `revision` 已被别人推进 → 返回 `nil`。
    ///
    /// 判据不是「成功」，而是「**放弃 ≠ 数据损坏**」：
    /// 余额仍等于流水求和、`verify()` 仍一致，下一轮再跑就能成功。
    /// 用 `injectAfterUnlockedRead(of: Paths.ledgerIndexFile)` 确定性地制造那个窗口（不需要多线程）。
    func testRebuildIndexReturnsNilWhenAnotherWriterBumpsRevision() throws {
        let store = InMemoryFileStore()
        try store.ensureDirectories()
        let env = AppEnvironment.testing(
            storage: store, clock: clock,
            shield: RecordingShield(initiallyActive: true),
            scheduling: RecordingScheduler(), health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()                     // 30

        let now = clock.now
        let day = clock.dateKey(for: now)
        var injected = false
        store.injectAfterUnlockedRead(of: Paths.ledgerIndexFile) {
            injected = true
            // 锁外读之后、CAS 之前插一次真实写入（revision +1）
            _ = try? env.ledgerRepo.append([
                LedgerEntry.income(minutes: 1, reason: .mindful, dateKey: day,
                                   createdAt: now, key: "mindful:\(day):t1")
            ])
        }

        let result = try env.ledgerRepo.rebuildIndex()

        XCTAssertTrue(injected, "前提：注入必须触发（否则这条用例什么都没测到）")
        XCTAssertNil(result, "并发写入时 rebuildIndex 必须主动放弃（返回 nil，不是抛错）")

        // 放弃之后账本仍然自洽
        let entries = try env.ledgerRepo.allEntries()
        XCTAssertEqual(try env.ledger.balance(), entries.reduce(0) { $0 + $1.amount })
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent)

        // 下一轮（无并发）能成功
        XCTAssertNotNil(try env.ledgerRepo.rebuildIndex())
    }

    // MARK: - E1. `.bak` 不是第二个分片

    /// `replaceItemAt(backupItemName:)` 会在**同目录**留下 `ledger-2026-11.json.bak`。
    /// 任何 `hasPrefix("ledger-")` 的枚举都会把它当第二个分片 → 该月流水算两遍 → 余额翻倍。
    func testBackupShardIsNotCountedAsASecondShard() throws {
        let store = InMemoryFileStore()
        let env = try makeEnv(storage: store)
        _ = try env.dayCycle.ensureSettled()
        let now = clock.now
        let day = clock.dateKey(for: now)

        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 5, reason: .mindful, dateKey: day, createdAt: now, key: "mindful:\(day):t5")
        ])
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 4, reason: .step, dateKey: day, createdAt: now.addingTimeInterval(1), key: "step:\(day):t4")
        ])

        // 两次写同一分片 → 一定存在 .bak
        XCTAssertTrue(store.exists(Paths.ledgerShard(month: "2026-11") + ".bak"), "前提：.bak 必须已生成")

        let all = try env.ledgerRepo.allEntries()
        XCTAssertEqual(all.count, 3, "30 的 base + 5 + 4，不得把 .bak 里的旧版流水再算一遍")
        XCTAssertEqual(try env.ledger.balance(), 39)
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent)

        // 分片枚举也必须跳过 .bak
        let months = try store.childFileNames(Paths.dataDirectory)
            .compactMap { Paths.month(fromLedgerShardFileName: $0) }
        XCTAssertEqual(months, ["2026-11"])
    }

    // MARK: - E2. 并发 append 不丢更新（两个进程同时记账）

    func testConcurrentAppendsFromTwoProcessesKeepBalanceEqualSumOfEntries() throws {
        let store = InMemoryFileStore()
        let env = try makeEnv(storage: store)
        _ = try env.dayCycle.ensureSettled()                     // 30

        let now = clock.now
        let day = clock.dateKey(for: now)
        let group = DispatchGroup()
        let box = EnvBox(env)

        for index in 0..<20 {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                let entry = LedgerEntry.income(
                    minutes: 1,
                    reason: .mindful,
                    dateKey: day,
                    createdAt: now.addingTimeInterval(Double(index)),
                    key: "mindful:\(day):t\(index + 1)"
                )
                _ = try? box.env.ledgerRepo.append([entry])
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20), .success)

        let entries = try env.ledgerRepo.allEntries()
        let sum = entries.reduce(0) { $0 + $1.amount }
        XCTAssertEqual(try env.ledger.balance(), sum, "余额必须等于流水求和（并发下最容易被破坏）")
        XCTAssertEqual(sum, 50, "30 + 20")
        XCTAssertEqual(Set(entries.map { $0.idempotencyKey }).count, entries.count, "idempotencyKey 必须唯一")
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent)
    }

    // MARK: - E3. 11 种 idempotencyKey 的形状与去重语义

    func testAllElevenIdempotencyKeyShapesAndDedup() throws {
        let pactID = UUID()
        let sessionID = UUID()
        let day = "2026-11-28"

        // ① base ② step ③ exercise ④ mindful ⑤ study
        XCTAssertEqual(IdempotencyKey.base(dateKey: day), "base:2026-11-28")
        XCTAssertEqual(IdempotencyKey.bucket(source: .step, dateKey: day, totalMinutes: 7), "step:2026-11-28:t7")
        XCTAssertEqual(IdempotencyKey.bucket(source: .exercise, dateKey: day, totalMinutes: 15), "exercise:2026-11-28:t15")
        XCTAssertEqual(IdempotencyKey.bucket(source: .mindful, dateKey: day, totalMinutes: 5), "mindful:2026-11-28:t5")
        XCTAssertEqual(IdempotencyKey.study(dateKey: day, sessionID: sessionID),
                       "study:2026-11-28:s:\(sessionID.uuidString)")
        // ⑥ pact-spend ⑦ pact-extend ⑧ pact-refund ⑨ pact-refund-orphan ⑩ carryover
        XCTAssertEqual(IdempotencyKey.pactSpend(pactID: pactID), "pact-spend:\(pactID.uuidString)")
        XCTAssertEqual(IdempotencyKey.pactExtend(pactID: pactID, seq: 1), "pact-extend:\(pactID.uuidString):1")
        XCTAssertEqual(IdempotencyKey.pactRefund(pactID: pactID), "pact-refund:\(pactID.uuidString)")
        XCTAssertEqual(IdempotencyKey.pactRefundOrphan(pactID: pactID), "pact-refund-orphan:\(pactID.uuidString)")
        XCTAssertEqual(IdempotencyKey.carryover(dateKey: day), "carryover:2026-11-28")
        // ⑪ gate-reject（非账本，写 events）
        XCTAssertEqual(IdempotencyKey.gateReject(timestamp: "2026-11-28T10:00:00Z"),
                       "gate-reject:2026-11-28T10:00:00Z")

        // 解析必须能从四种 pact key 里取回同一个 id，且 orphan 不被误判为正常退款
        XCTAssertEqual(IdempotencyKey.pactID(from: IdempotencyKey.pactSpend(pactID: pactID)), pactID)
        XCTAssertEqual(IdempotencyKey.pactID(from: IdempotencyKey.pactRefund(pactID: pactID)), pactID)
        XCTAssertEqual(IdempotencyKey.pactID(from: IdempotencyKey.pactRefundOrphan(pactID: pactID)), pactID)
        XCTAssertEqual(IdempotencyKey.pactID(from: IdempotencyKey.pactExtend(pactID: pactID, seq: 3)), pactID)
        XCTAssertNotEqual(IdempotencyKey.pactRefund(pactID: pactID),
                          IdempotencyKey.pactRefundOrphan(pactID: pactID),
                          "两个 key 必须不同（不同才有审计区分度）；也正因此**不能**靠 key 去重防止双重退款，"
                          + "必须靠「同锁读中间态」+ 退款总额 ≤ 扣款额")

        // 去重：重复 append 同一批 → 全部进 skippedDuplicates，余额不变
        let env = try makeEnv(storage: InMemoryFileStore())
        _ = try env.dayCycle.ensureSettled()
        let now = clock.now
        let entry = LedgerEntry.income(minutes: 5, reason: .mindful, dateKey: env.clock.dateKey(for: now),
                                       createdAt: now, key: "mindful:\(env.clock.dateKey(for: now)):t5")
        let first = try env.ledgerRepo.append([entry])
        XCTAssertEqual(first.appended.count, 1)
        let second = try env.ledgerRepo.append([entry])
        XCTAssertTrue(second.appended.isEmpty)
        XCTAssertEqual(second.skippedDuplicates, [entry.idempotencyKey])
        XCTAssertEqual(try env.ledger.balance(), 35)
    }

    // MARK: - E4. 扩展/Monitor 路径不得全量 decode 流水（V6 时间预算）

    /// 用「调用次数断言」替代耗时代理：`DeviceActivity` 扩展只有毫秒级预算，
    /// 一次 `readShard` 在 2000 条量级设备上就是「按钮点了没反应」。
    /// 判据：到期回收路径读完 `state.json` / `pacts.json` 即可，**零次**账本分片读。
    func testExpirePathNeverDecodesLedgerShards() throws {
        let store = CountingStore()
        let env = try makeEnv(storage: store)
        _ = try env.dayCycle.ensureSettled()
        _ = try env.pacts.create(purpose: "查资料", minutes: 10, tokenData: nil)
        clock.advance(minutes: 11)                                  // 越过 endAt

        store.resetLog()
        try env.pacts.expireIfDue()
        _ = try env.shieldOrchestrator.assertShieldInvariant()

        XCTAssertEqual(store.ledgerShardReads, 0, "到期回收 + INV-3 都不得读账本分片（扩展时间预算）")
        XCTAssertEqual(env.runtime.snapshot().phase, .expired)
    }

    // MARK: - F1. 日切：裁剪成功但标记未落盘（崩溃点 1）

    /// 崩溃点：`carryoverTrim` 与 `base` 都已落盘，`state.lastSettlementDateKey` 还没写 → 进程被杀。
    /// 重跑必须**完全幂等**：不得二次裁剪、不得二次发额度、余额不变。
    func testSettlementIsIdempotentWhenMarkerWasLost() throws {
        let env = try makeEnv(storage: InMemoryFileStore())
        let now = clock.now
        let day = env.clock.dateKey(for: now)

        // 造 300 分钟余额
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 300, reason: .base, dateKey: day, createdAt: now, key: "seed:300")
        ])

        let first = try XCTUnwrap(try env.dayCycle.ensureSettled())
        XCTAssertEqual(first.forfeitedMinutes, 180)
        XCTAssertEqual(try env.ledger.balance(), 150, "裁到 120 再发 30")

        // 模拟「标记没落盘」：把幂等标记抹掉（等价于进程在写 state 之前被杀）
        try env.runtime.mutate { $0.lastSettlementDateKey = nil }

        let second = try XCTUnwrap(try env.dayCycle.ensureSettled())
        XCTAssertEqual(second.forfeitedMinutes, 0, "`carryover:<昨天>` 已存在 → 不得二次裁剪")
        XCTAssertEqual(second.baseGrantedMinutes, 0, "`base:<今天>` 已存在 → 不得二次发放")
        XCTAssertEqual(try env.ledger.balance(), 150)

        let all = try env.ledgerRepo.allEntries()
        XCTAssertEqual(all.filter { $0.reason == .carryoverForfeit }.count, 1)
        XCTAssertEqual(all.filter { $0.reason == .base }.count, 2, "seed:300 + base:<今天>")
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent, "重跑之后余额 == 流水求和")
    }

    // MARK: - F2. 日切：裁剪落盘、发额度未落盘（崩溃点 2）

    /// 崩溃点：裁剪写完了，基础额度还没写 → 进程被杀。重跑必须补发且只补一次。
    func testSettlementResumesAfterCrashBetweenTrimAndBaseGrant() throws {
        let env = try makeEnv(storage: InMemoryFileStore())
        let now = clock.now
        let day = env.clock.dateKey(for: now)

        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 300, reason: .base, dateKey: day, createdAt: now, key: "seed:300")
        ])
        // 手工复刻「第 1 步已落盘、第 3 步未落盘」
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(minutes: 180, reason: .carryoverForfeit, dateKey: day,
                                createdAt: now, key: "carryover:2026-11-27")
        ])
        XCTAssertEqual(try env.ledger.balance(), 120)
        XCTAssertNil(env.runtime.snapshot().lastSettlementDateKey)

        let report = try XCTUnwrap(try env.dayCycle.ensureSettled())

        XCTAssertEqual(report.forfeitedMinutes, 0, "裁剪 key 已存在 → 跳过")
        XCTAssertEqual(report.baseGrantedMinutes, 30, "补发当日基础额度")
        XCTAssertEqual(try env.ledger.balance(), 150)
        XCTAssertEqual(env.runtime.snapshot().lastSettlementDateKey, "2026-11-28")
        XCTAssertTrue(try env.ledgerRepo.verify().isConsistent)
    }

    // MARK: - F3. 跨 3 天 + 跨月：只裁一次，且分片月份跟随 dateKey

    func testMultiDayGapTrimsOnceEvenAcrossMonthBoundary() throws {
        let env = try makeEnv(storage: InMemoryFileStore())
        // 11-29 的 23:00 → 跨过 3 天到 12-02（跨月）
        clock = FakeClock("2026-11-29T23:00:00+08:00")
        let env2 = try makeEnv(storage: env.storage)
        let day = env2.clock.dateKey(for: env2.clock.now)
        _ = try env2.ledgerRepo.append([
            LedgerEntry.income(minutes: 500, reason: .base, dateKey: day,
                               createdAt: env2.clock.now, key: "seed:500")
        ])

        clock.advance(days: 3)
        XCTAssertEqual(env2.clock.dateKey(for: env2.clock.now), "2026-12-02")

        let report = try XCTUnwrap(try env2.dayCycle.ensureSettled())
        XCTAssertEqual(report.forfeitedMinutes, 380, "只裁一次：500 - 120")
        XCTAssertEqual(try env2.ledger.balance(), 150)

        let all = try env2.ledgerRepo.allEntries()
        XCTAssertEqual(all.filter { $0.reason == .carryoverForfeit }.count, 1)
        XCTAssertEqual(all.filter { $0.reason == .carryoverForfeit }.first?.idempotencyKey,
                       "carryover:2026-12-01", "key 用「昨天」，跨月也要跟着变")
        // 裁剪流水写在 12 月的分片里（dateKey = 今天），11 月分片不允许被写脏
        XCTAssertTrue(env2.storage.exists(Paths.ledgerShard(month: "2026-12")))
        XCTAssertTrue(try env2.ledgerRepo.verify().isConsistent)
    }

    // MARK: - G. Shield 渲染：Codable 绕过 + 出口 clamped 双保险

    /// 威胁模型：`state.json` 会跨 App 版本存活。旧版本写入的 60 字目的、
    /// 或被改坏/传输损坏的文件，**不经过** `ShieldCopy.fitted(...)`（合成解码走 private init 之外），
    /// 直接把超长文案送上屏蔽页 —— 系统布局固定不可滚动，会裁在半个词中间或把按钮挤出屏幕。
    func testOversizedCopyDecodedFromStateJSONIsClampedBeforeRendering() throws {
        let purpose60 = "本想看一会儿朋友动态然后就早点睡觉但是一直刷到凌晨三点还没停下来"
        XCTAssertGreaterThan(purpose60.count, 40)

        // 手写一段「旧版本 / 被改坏」的 state.json 片段
        let json = """
        {
          "isActive": true,
          "reason": "pactEnded",
          "dark": {"backgroundHex": 723990, "titleHex": 15659767, "subtitleHex": 10727615,
                   "iconHex": 8380659, "primaryButtonFillHex": 8380659,
                   "primaryButtonLabelHex": 402208, "secondaryButtonLabelHex": 8380659},
          "light": {"backgroundHex": 15922676, "titleHex": 1054231, "subtitleHex": 5398126,
                    "iconHex": 752498, "primaryButtonFillHex": 752498,
                    "primaryButtonLabelHex": 16777215, "secondaryButtonLabelHex": 752498},
          "copy": {
            "title": "Helpe · 约定结束——这是我手写进去的超长标题，用来绕过截断入口的",
            "subtitle": "\(purpose60)\n这次没有超时，很好，但副标题也被写得特别长特别长特别长",
            "primaryButtonLabel": "再来一次顺便多赚点额度吧",
            "secondaryButtonLabel": "现在不用了谢谢",
            "icon": "◯"
          },
          "remainingText": "12 分钟",
          "renderedAt": "2026-11-28T02:00:00.000Z"
        }
        """
        let snapshot = try JSONCoding.decode(ShieldSnapshot.self, from: Data(json.utf8))

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-28T02:05:00Z"))
        let presentation = snapshot.presentation(for: .dark, now: now)

        XCTAssertEqual(presentation.source, .snapshot, "快照新鲜 → 应走正常分支（拦的是长度，不是陈旧）")
        XCTAssertLessThanOrEqual(presentation.title.count, ShieldTextLimit.title, "title ≤ 18 字素簇")
        XCTAssertLessThanOrEqual(presentation.subtitle.count, ShieldTextLimit.subtitle, "subtitle ≤ 40")
        XCTAssertLessThanOrEqual(presentation.primaryButtonLabel.count, ShieldTextLimit.button, "按钮 ≤ 8")
        XCTAssertLessThanOrEqual(presentation.secondaryButtonLabel.count, ShieldTextLimit.button)
        XCTAssertTrue(presentation.title.hasSuffix("…"), "截断必须以「…」收尾，而不是硬切")
        XCTAssertEqual(presentation.icon, ShieldTheme.iconSymbolName,
                       "非法图标名（字形 / 中文 / 超长）必须整体回退到默认 SF Symbol，绝不产出一半名字")
        XCTAssertFalse(presentation.subtitle.contains(purpose60), "不可能原样上屏")
    }

    /// 陈旧 > 1h：一律脱敏（不显示目的与余额），且与「快照 isActive == false」可区分。
    func testStaleAndInactiveSnapshotsBothDropUserContent() throws {
        let copy = ShieldCopy.make(for: .pactEnded, purpose: "本想看前任朋友圈", remainingText: "12 分钟")
        let renderedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-28T02:00:00Z"))
        let snapshot = ShieldSnapshot(
            isActive: true,
            reason: .pactEnded,
            dark: ShieldTheme.dark,
            light: ShieldTheme.light,
            copy: copy,
            remainingText: "12 分钟",
            renderedAt: renderedAt
        )

        // 新鲜：显示目的
        let fresh = snapshot.presentation(for: .dark, now: snapshot.renderedAt.addingTimeInterval(60))
        XCTAssertEqual(fresh.source, .snapshot)
        XCTAssertTrue(fresh.subtitle.contains("本想"), "新鲜态应显示目的")

        // 陈旧 61 分钟：脱敏
        let stale = snapshot.presentation(for: .dark, now: snapshot.renderedAt.addingTimeInterval(61 * 60))
        XCTAssertEqual(stale.source, .staleSnapshot)
        XCTAssertFalse(stale.subtitle.contains("朋友"), "陈旧态必须隐去目的（屏蔽页会被旁人看到）")
        XCTAssertFalse(stale.subtitle.contains("12 分钟"), "陈旧态必须隐去余额")
        XCTAssertEqual(stale.copy, ShieldCopy.staleFallback())

        // isActive == false 却仍在渲染 = INV-3 被破坏，日志必须能区分
        var inactive = snapshot
        inactive.isActive = false
        let inactivePresentation = inactive.presentation(for: .light, now: snapshot.renderedAt)
        XCTAssertEqual(inactivePresentation.source, .inactiveSnapshot)
        XCTAssertEqual(inactivePresentation.copy, ShieldCopy.staleFallback())
    }

    /// `showPurposeOnShield = false` 时，连**新鲜**态也不能上屏目的（余额不受影响）。
    func testPurposeIsHiddenWhenUserTurnsTheSwitchOff() throws {
        let on = ShieldCopy.make(for: .pactEnded, purpose: "看朋友动态", remainingText: "12 分钟", showsPurpose: true)
        XCTAssertTrue(on.subtitle.contains("本想看朋友动态"))

        let off = ShieldCopy.make(for: .pactEnded, purpose: "看朋友动态", remainingText: "12 分钟", showsPurpose: false)
        XCTAssertFalse(off.subtitle.contains("朋友"), "关掉开关后一个字都不能带")
        XCTAssertEqual(off.subtitle, "这次时间到了\n要不要再立一次约？")

        // degraded（技术异常态）不显示任何用户内容
        let degraded = ShieldCopy.make(for: .degraded, purpose: "看朋友动态", remainingText: "12 分钟", showsPurpose: true)
        XCTAssertFalse(degraded.subtitle.contains("朋友"))
        XCTAssertFalse(degraded.subtitle.contains("12 分钟"))
    }
}
