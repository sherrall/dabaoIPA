//
//  PactHistoryGuardTests.swift
//  HelpeTests
//
//  RC-13（删 pacts.json 白拿额度）与 C4 混合态回填 的故障注入用例。
//  判据纪律与 `FailureInjectionTests` 相同：**把修复回退后必须变红**。
//
//  RC-13（`repairOrphanSpends` 的总数守卫）：
//      旧实现判据是「ledger 有 `pact-spend:<id>` 但 pacts 里没有该 id」→ 全额退款。
//      把 pacts.json 清空就能让每一笔历史扣款都退回来（verify 还全绿）。
//      修法：meta.json 哨兵 `lastKnownPactCount`（单调 max）+ 总数缩水 → 冻结退款。
//      回退判据：删掉守卫 → `testWipingPactsFileDoesNotRefundHistoricalSpend` 变红；
//      把守卫改成「一律不退」→ `testGenuineSingleOrphanStillRefundedWhenHistoryCountIsIntact`
//      变红（正当补偿被冻死）。两条必须同时绿，缺一不可。
//
//  C4（append 侧混合态回填）：
//      老流水（`sequence == nil`）与有序号新条目共存时，`LedgerOrder` 把 nil 排最后，
//      而增量链里老条目排最前 → 两条路径顺序相反 → chainHash 永久误报。
//      修法：appendCore 首次检测到混合态时全局补号（`backfillLegacySequencesIfNeeded`）。
//      回退判据：删掉 appendCore 里的那次调用 → `testLegacyEntriesWithoutSequenceAreBackfilledOnAppend`
//      变红（rebuildIndex 的迁移救不了 append-only 场景：余额一致 → verifyWallet 不会触发重建）。
//

import XCTest
@testable import Helpe

final class PactHistoryGuardTests: XCTestCase {

    private var store = InMemoryFileStore()
    private var clock = FakeClock("2026-11-28T10:00:00+08:00")
    private var shield = RecordingShield(initiallyActive: true)
    private var scheduler = RecordingScheduler()
    private var env: AppEnvironment = .preview()

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = InMemoryFileStore()
        try store.ensureDirectories()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
        shield = RecordingShield(initiallyActive: true)
        scheduler = RecordingScheduler()
        env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: shield,
            scheduling: scheduler,
            health: FakeHealth()
        )
        _ = try env.dayCycle.ensureSettled()          // 余额 30
    }

    // MARK: - RC-13：清空 pacts.json 不得白拿退款

    /// 攻击复现：立约扣款后把 pacts.json 覆写成空数组（模拟「删历史」）。
    /// 旧实现会把这笔扣款判成孤儿 → 全额退款，且 verify 全绿（钱白拿）。
    /// 回退判据：把 `repairOrphanSpends` 里的总数守卫删掉 → 这条立刻红。
    func testWipingPactsFileDoesNotRefundHistoricalSpend() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertEqual(try env.ledger.balance(), 20)

        // 立约时哨兵已经立起来（upsert 成功后推进）
        let metaRepo = JSONMetaRepository(storage: store, clock: clock)
        XCTAssertGreaterThanOrEqual(try metaRepo.lastKnownPactCount(), 1, "哨兵必须随 pact 写入推进")

        // ⚠️ 绕过 PactRepository 直接覆写 pacts.json = 模拟历史丢失（不走 bump 路径）
        try store.write([Pact](), to: Paths.pactsFile)
        XCTAssertEqual(try env.pactsRepo.all().count, 0)

        let report = try env.reconciler.runIfNeeded()

        XCTAssertTrue(report.pactHistorySuspected, "pacts 总数缩水必须被判定为历史丢失")
        XCTAssertTrue(report.orphanSpendRefunded.isEmpty, "历史丢失时绝不能发退款（fail-closed：不退钱）")
        XCTAssertEqual(try env.ledger.balance(), 20, "余额不得变化")
        XCTAssertFalse(report.isClean, "冻结退款不是一次干净的自愈，必须被上报")
    }

    /// 判据唯一性的另一半：总数正常、只缺单条（真实崩溃残留）时守卫**必须放行**。
    /// 没有这一条，把守卫改成「一律不退」也能让上一条绿 —— 那会把正当补偿一起冻死。
    /// 前提：pacts.json 从未有过这条 pact，但总数（0）从未缩水 → 不是历史丢失。
    func testGenuineSingleOrphanStillRefundedWhenHistoryCountIsIntact() throws {
        let orphanID = UUID()
        _ = try env.ledgerRepo.append([
            LedgerEntry.expense(
                minutes: 5,
                reason: .pact,
                dateKey: clock.dateKey(for: clock.now),
                createdAt: clock.now,
                key: IdempotencyKey.pactSpend(pactID: orphanID),
                pactID: orphanID
            )
        ])

        let report = try env.reconciler.runIfNeeded()

        XCTAssertEqual(report.orphanSpendRefunded, [orphanID.uuidString], "真实孤儿必须照常补偿")
        XCTAssertFalse(report.pactHistorySuspected, "总数未缩水 → 守卫不得误报")
    }

    /// 正常生命周期（pacts 只增不减、upsert 复用同一 id）守卫必须完全沉默 —— 防误伤。
    func testNormalPactLifecycleNeverTriggersHistoryLostGuard() throws {
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        try env.pacts.endEarly()

        let report = try env.reconciler.runIfNeeded()

        XCTAssertFalse(report.pactHistorySuspected)
        XCTAssertTrue(report.orphanSpendRefunded.isEmpty, "正常退款走 pact-refund，不走孤儿补偿")
        XCTAssertEqual(try env.pactsRepo.all().count, 1, "pacts 历史必须保留（架构 §3.1）")
    }

    // MARK: - C4：append 侧混合态回填（老流水无序号 + 新写入 → verify 依旧绿）

    /// 旧实现红的原因：老条目 `sequence == nil` 在重放里排到最后（`LedgerOrder` 对 nil 的兑底序），
    /// 而增量链里它们排在最前（先写入先入链）→ 两条路径顺序相反 → chainHash 永久不符。
    /// `rebuildIndex` 的迁移救不了这个场景：余额一致 → `verifyWallet` 不触发重建。
    /// 回退判据：删掉 `appendCore` 里的 `backfillLegacySequencesIfNeeded` 调用 → 这条立刻红。
    func testLegacyEntriesWithoutSequenceAreBackfilledOnAppend() throws {
        let now = clock.now
        let day = clock.dateKey(for: now)

        // setUp 已 ensureSettled：分片里有 1 条 base 流水。把它降级成「老数据」（抹掉 sequence），
        // 同时把索引降级成旧版格式（无 sequencesBackfilled 标记，容错解码为 false）
        let month = Paths.month(ofLogicalDay: day)
        let legacy = try env.ledgerRepo.entries(inLogicalDay: day).map { entry -> LedgerEntry in
            var stripped = entry
            stripped.sequence = nil
            return stripped
        }
        XCTAssertFalse(legacy.isEmpty)
        // readShard 兼容裸数组格式（备份导入 / 早期格式），正好用来模拟旧版分片
        try store.write(legacy, to: Paths.ledgerShard(month: month))
        var legacyIndex = try env.ledgerRepo.index()
        legacyIndex.sequencesBackfilled = false
        try store.write(legacyIndex, to: Paths.ledgerIndexFile)

        // 同一 createdAt 再追加两条（混合态触发点；同刻多条正是 C4 的真实场景）
        let batch = [
            LedgerEntry(type: .earn, amount: 1, reason: .step, createdAt: now, dateKey: day,
                        idempotencyKey: "test-c4-a:\(UUID().uuidString)"),
            LedgerEntry(type: .earn, amount: 2, reason: .step, createdAt: now, dateKey: day,
                        idempotencyKey: "test-c4-b:\(UUID().uuidString)")
        ]
        let outcome = try env.ledgerRepo.append(batch)
        XCTAssertEqual(outcome.appended.count, 2)

        // 补号必须发生且不留残留
        let migrated = try env.ledgerRepo.allEntries()
        XCTAssertTrue(migrated.allSatisfy { $0.sequence != nil }, "混合态回填后不允许残留 nil")
        XCTAssertEqual(migrated.count, legacy.count + 2)

        let report = try env.ledgerRepo.verify()

        XCTAssertTrue(report.chainHashMatches, "补号后增量链与重放链必须一致（余额一致 → 只有这里能抓到混合态）")
        XCTAssertTrue(report.isConsistent)

        // ④ 标记必须推进（LG-18 第④断言，测试计划 §LG-18 :242 的缺口）：否则「标记被删但补号仍在」
        // 的回归抓不到，append 每次都全量扫描 12 个分片，V6 时间预算失效。
        XCTAssertTrue(try env.ledgerRepo.index().sequencesBackfilled,
                      "append 热路径补号后必须推进 sequencesBackfilled 标记")
    }
}
