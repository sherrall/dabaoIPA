//
//  StorageRecoveryTests.swift
//  HelpeTests
//
//  第 1 批审阅 4 条必修的回归用例（这些 bug 的特征是「能编译、常规测试也过，线上才出事故」）：
//    1. `readData` 必须自带 `.bak` 回退 —— 否则 `selection.json` 损坏会静默丢掉屏蔽范围；
//    2. `state.json` 双坏必须降级继续写 —— 否则用户永久无法立约（盾 fail-closed = 永久锁死）；
//    3. 账本分片枚举必须排除 `.bak` —— 否则该月流水算两遍，余额翻倍；
//    4. 回拨时间必须「先关门再记账」（INV-4）。
//

import XCTest
import FamilyControls
@testable import Helpe

final class StorageRecoveryTests: XCTestCase {

    private var store = InMemoryFileStore()
    private var clock = FakeClock("2026-11-28T10:00:00+08:00")
    private var shield = RecordingShield(initiallyActive: true)
    private var env: AppEnvironment = .preview()

    override func setUpWithError() throws {
        try super.setUpWithError()
        store = InMemoryFileStore()
        try store.ensureDirectories()
        clock = FakeClock("2026-11-28T10:00:00+08:00")
        shield = RecordingShield(initiallyActive: true)
        env = AppEnvironment.testing(
            storage: store,
            clock: clock,
            shield: shield,
            scheduling: RecordingScheduler(),
            health: FakeHealth()
        )
    }

    // MARK: - 1. `.bak` 回退是原语的属性

    func testReadDataFallsBackToBackupWhenPrimaryIsGone() throws {
        try store.writeData(Data("v1".utf8), to: "data/probe.json")
        try store.writeData(Data("v2".utf8), to: "data/probe.json")
        XCTAssertEqual(try store.readData("data/probe.json"), Data("v2".utf8))

        // 主文件被截断/丢失，但 .bak 仍是一致快照
        store.removeRawFile("data/probe.json")
        XCTAssertEqual(
            try store.readData("data/probe.json"),
            Data("v1".utf8),
            "`.bak` 回退必须发生在 readData 这一层，不能只写在 read<T> 里"
        )
    }

    func testSelectionRepositoryRecoversFromBackupInsteadOfSilentlyLosingScope() throws {
        let selection = FamilyActivitySelection()
        try env.selectionRepo.save(selection)
        try env.selectionRepo.save(selection)      // 制造 .bak
        store.injectRaw(Data("{ not a selection".utf8), at: Paths.selectionFile)

        // 主文件坏了但 .bak 还在 → 不应判定为「屏蔽范围丢失」
        _ = try env.selectionRepo.load()
        XCTAssertFalse(env.selectionRepo.lastLoadFailed, "有 .bak 可用时不算丢失")
    }

    // MARK: - 2. state 双坏不得堵死写入通道

    func testCorruptStateDoesNotBlockWrites() throws {
        store.injectRaw(Data("{ not json".utf8), at: Paths.stateFile)
        store.injectRaw(Data("{ not json".utf8), at: Paths.stateFile + ".bak")
        XCTAssertEqual(env.runtime.snapshot().phase, .idle, "snapshot 永不抛错")

        try env.runtime.mutate { $0.onboardingCompleted = true }

        let state = env.runtime.snapshot()
        XCTAssertTrue(state.onboardingCompleted, "state 双坏也必须能继续写，否则用户永久锁死")
        XCTAssertEqual(state.revision, 1, "降级重建后从 .initial 的 revision 开始")

        let kinds = try env.eventsRepo.recent(limit: 5).map { $0.kind }
        XCTAssertTrue(kinds.contains(.stateCorrupted), "降级必须留痕（events.json）")
    }

    func testSettingsLoadNeverThrowsAndFallsBackToDefaults() throws {
        store.injectRaw(Data("not json".utf8), at: Paths.settingsFile)
        store.injectRaw(Data("not json".utf8), at: Paths.settingsFile + ".bak")

        let loaded = env.settingsRepo.load()
        XCTAssertEqual(loaded.baseDailyMinutes, Settings.defaults.baseDailyMinutes)
        XCTAssertTrue(loaded.showPurposeOnShield, "旧文件缺字段时必须降级为 true")
    }

    // MARK: - 3. 分片枚举排除 `.bak`（余额翻倍回归）

    func testLedgerShardEnumerationIgnoresBackupFile() throws {
        XCTAssertNil(Paths.month(fromLedgerShardFileName: "ledger-2026-11.json.bak"))
        XCTAssertNil(Paths.month(fromLedgerShardFileName: "ledger-2026-11.json.tmp"))
        XCTAssertEqual(Paths.month(fromLedgerShardFileName: "ledger-2026-11.json"), "2026-11")

        _ = try env.dayCycle.ensureSettled()          // 基础额度 30
        let day = clock.dateKey(for: clock.now)
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 5, reason: .study, dateKey: day, createdAt: clock.now, key: "probe:1")
        ])
        _ = try env.ledgerRepo.append([
            LedgerEntry.income(minutes: 7, reason: .study, dateKey: day, createdAt: clock.now, key: "probe:2")
        ])

        let month = Paths.month(ofLogicalDay: day)
        let names = try store.childFileNames(Paths.dataDirectory)
        XCTAssertTrue(names.contains("ledger-\(month).json.bak"), "写两次分片后必须已生成 .bak")

        let report = try env.ledgerRepo.verify()
        XCTAssertTrue(report.isConsistent, "存在 .bak 时余额不得翻倍")
        XCTAssertEqual(report.replayedBalance, try env.ledger.balance())
        XCTAssertEqual(try env.ledger.balance(), 42)
    }

    // MARK: - 4. 回拨时间：先关门，再收敛 endAt（INV-4）

    func testBackwardClockJumpClosesGateAndEndsPact() throws {
        _ = try env.dayCycle.ensureSettled()
        let pact = try env.pacts.create(purpose: "看视频", minutes: 10, tokenData: nil)
        XCTAssertFalse(shield.isShieldActive, "立约后门是开的")

        clock.advance(minutes: -120)                   // 用户把时间往回拨 2 小时
        try env.pacts.settleClockJumpIfNeeded()

        XCTAssertTrue(shield.isShieldActive, "INV-4：回拨必须先把门关上")
        XCTAssertEqual(env.runtime.snapshot().phase, .expired)
        XCTAssertNil(env.runtime.snapshot().activePact)
        XCTAssertEqual(try env.pactsRepo.pact(id: pact.id)?.status, .expired)

        // 幂等：再跑一次不会重复上盾
        let appliesAfterFirst = shield.applyCount
        try env.pacts.settleClockJumpIfNeeded()
        XCTAssertEqual(shield.applyCount, appliesAfterFirst, "回拨处理必须幂等")
    }

    func testForwardClockJumpIsNotTreatedAsTampering() throws {
        _ = try env.dayCycle.ensureSettled()
        _ = try env.pacts.create(purpose: "看视频", minutes: 30, tokenData: nil)

        // 往前跳只会让 endAt 更早到达 → 方向本身 fail-closed，不得当成篡改
        clock.advance(minutes: 60)
        try env.pacts.settleClockJumpIfNeeded()

        XCTAssertFalse(shield.isShieldActive, "前跳不应触发上盾")
        XCTAssertEqual(env.runtime.snapshot().phase, .active)
    }
}
