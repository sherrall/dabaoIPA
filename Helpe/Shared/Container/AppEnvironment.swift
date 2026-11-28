//
//  AppEnvironment.swift
//  Shared/Container
//
//  依赖容器（架构 §8）。核心手法：**协议 + 值类型容器 + 单一装配点**，不用任何第三方 DI。
//
//  为什么是 struct：值语义便于测试整体替换；Services 在装配时创建一次，
//  保证同一进程内所有调用共享同一批 Repository 实例。
//
//  ⚠️ iOS 16 注入方式（不要用 iOS 17 的 `@Environment(AppEnvironment.self)`）：
//      `@StateObject AppContainer: ObservableObject` 持 env + `.environmentObject(container)`
//

import Foundation

struct AppEnvironment {

    // MARK: Repository / Platform（L3 / L4）
    let clock: ClockProviding
    let storage: FileStoring
    let runtime: RuntimeStateRepository
    let ledgerRepo: LedgerRepository
    let pactsRepo: PactRepository
    let settingsRepo: SettingsRepository
    let selectionRepo: SelectionRepository
    let eventsRepo: EventsRepository
    /// ShieldAction 的正念意图信箱（不加锁、单条覆盖写，架构 §2.6）
    let gateIntent: GateIntentStoring
    let shield: ShieldControlling
    let scheduling: PactScheduling
    let health: HealthDataProviding
    let notifications: NotificationScheduling
    let backup: BackupServicing

    // MARK: Services（L2，装配时创建一次）
    let ledger: LedgerServiceProtocol
    let pacts: PactServiceProtocol
    let dayCycle: DayCycleService
    /// 自愈（AppBootstrap / Monitor / 日切后调用）
    let reconciler: Reconciler
    /// 上盾/清盾 + 文案预渲染（INV-2 的唯一实现点）
    let shieldOrchestrator: ShieldOrchestrator

    // MARK: - 装配：生产

    /// 主 App + 扩展共用的装配（所有实现由调用方注入，便于 Preview / 测试替换）。
    static func assemble(storage: FileStoring,
                         clock: ClockProviding,
                         shield: ShieldControlling,
                         scheduling: PactScheduling,
                         health: HealthDataProviding,
                         notifications: NotificationScheduling,
                         backup: BackupServicing = UnavailableBackupService()) -> AppEnvironment {

        let runtime = JSONRuntimeStateRepository(storage: storage, clock: clock)
        let ledgerRepo = ShardedLedgerRepository(storage: storage, clock: clock)
        // RC-13 哨兵（meta.json）——pacts 写路径与 Reconciler 共享同一持有者
        let metaRepo = JSONMetaRepository(storage: storage, clock: clock)
        let pactsRepo = JSONPactRepository(storage: storage, meta: metaRepo)
        let settingsRepo = JSONSettingsRepository(storage: storage)
        let selectionRepo = JSONSelectionRepository(storage: storage)
        let eventsRepo = JSONEventsRepository(storage: storage, clock: clock)
        let gateIntent = JSONGateIntentMailbox(storage: storage)

        let ledgerService = LedgerService(
            storage: storage,
            repo: ledgerRepo,
            settings: settingsRepo,
            events: eventsRepo,
            clock: clock,
            health: health
        )

        let orchestrator = ShieldOrchestrator(
            storage: storage,
            runtime: runtime,
            shield: shield,
            scheduling: scheduling,
            selection: selectionRepo,
            settings: settingsRepo,
            events: eventsRepo,
            clock: clock
        )

        let pactService = PactService(
            runtime: runtime,
            pacts: pactsRepo,
            ledgerRepo: ledgerRepo,
            ledger: ledgerService,
            settings: settingsRepo,
            scheduler: scheduling,
            notifications: notifications,
            orchestrator: orchestrator,
            events: eventsRepo,
            clock: clock,
            gateIntent: gateIntent
        )

        let dayCycle = DayCycleService(
            storage: storage,
            runtime: runtime,
            ledger: ledgerService,
            ledgerRepo: ledgerRepo,
            settings: settingsRepo,
            clock: clock,
            events: eventsRepo
        )

        let reconciler = Reconciler(
            storage: storage,
            runtime: runtime,
            ledgerRepo: ledgerRepo,
            pactsRepo: pactsRepo,
            metaRepo: metaRepo,
            ledger: ledgerService,
            orchestrator: orchestrator,
            scheduling: scheduling,
            selection: selectionRepo,
            events: eventsRepo,
            clock: clock
        )

        return AppEnvironment(
            clock: clock,
            storage: storage,
            runtime: runtime,
            ledgerRepo: ledgerRepo,
            pactsRepo: pactsRepo,
            settingsRepo: settingsRepo,
            selectionRepo: selectionRepo,
            eventsRepo: eventsRepo,
            gateIntent: gateIntent,
            shield: shield,
            scheduling: scheduling,
            health: health,
            notifications: notifications,
            backup: backup,
            ledger: ledgerService,
            pacts: pactService,
            dayCycle: dayCycle,
            reconciler: reconciler,
            shieldOrchestrator: orchestrator
        )
    }

    /// 生产装配：App Group 容器 + ManagedSettings + DeviceActivity。
    ///
    /// - Parameter health: **主 App 必须传真实实现**（`HealthKitService`），扩展不传。
    ///
    /// ⚠️ 为什么是参数而不是在这里直接 `HealthKitService()`：那个类型在 `Helpe/` 里，
    /// 而本文件被 4 个 target 共同编译。写死在这里 = `import HealthKit` 跟着 `Shared/`
    /// 进三个扩展（架构 §2.6「Shared 的未来风险」那条判据会当场变红）。
    /// 参数化之后，"扩展拿不到 HealthKit" 由**编译单元**保证，不靠纪律。
    static func live(health: HealthDataProviding? = nil) -> AppEnvironment {
        let storage = AtomicJSONStore(groupID: Paths.appGroupID)
        try? storage.ensureDirectories()
        let clock = SystemClock()
        return assemble(
            storage: storage,
            clock: clock,
            shield: ManagedSettingsShieldController(),
            scheduling: DeviceActivityPactScheduler(
                clock: clock,
                selection: JSONSelectionRepository(storage: storage),
                events: JSONEventsRepository(storage: storage, clock: clock)
            ),
            health: health ?? UnavailableHealthProvider(),
            notifications: LocalNotificationScheduler(),
            backup: UnavailableBackupService()
        )
    }

    /// 扩展装配：没有 HealthKit、没有通知授权、没有 UI。
    static func extensionContext() -> AppEnvironment {
        let storage = AtomicJSONStore(groupID: Paths.appGroupID)
        try? storage.ensureDirectories()
        let clock = SystemClock()
        let selectionRepo = JSONSelectionRepository(storage: storage)
        let eventsRepo = JSONEventsRepository(storage: storage, clock: clock)
        return assemble(
            storage: storage,
            clock: clock,
            shield: ManagedSettingsShieldController(),
            scheduling: DeviceActivityPactScheduler(
                clock: clock,
                selection: selectionRepo,
                events: eventsRepo
            ),
            health: UnavailableHealthProvider(),
            notifications: RecordingNotificationScheduler(),
            backup: UnavailableBackupService()
        )
    }

    /// SwiftUI Preview：内存存储，不污染真实容器，不上盾不改系统设置。
    static func preview() -> AppEnvironment {
        let storage = InMemoryFileStore()
        try? storage.ensureDirectories()
        let clock = SystemClock()
        return assemble(
            storage: storage,
            clock: clock,
            shield: InMemoryShieldController(),
            scheduling: InMemoryPactScheduler(),
            health: UnavailableHealthProvider(),
            notifications: RecordingNotificationScheduler(),
            backup: UnavailableBackupService()
        )
    }

    /// 单元测试装配的默认实现放在 `HelpeTests/Fakes.swift`：
    /// `AppEnvironment.testing(...)` 需要 `FakeClock` / `RecordingShield` 等测试类型做默认参数，
    /// 那些类型不能进入 App target（否则会把测试代码打进 IPA）。
}
