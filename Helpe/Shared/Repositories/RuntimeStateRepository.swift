//
//  RuntimeStateRepository.swift
//  Shared/Repositories
//
//  `state.json` 的唯一读写入口。**`mutate(_:)` 是全项目唯一的写入原语**（架构 §2.4）。
//
//  ⚠️ 锁策略（本项目的统一决定，架构 §2.4 的「禁止嵌套」推论）：
//  所有**写事务**统一只拿 `state` 这一把大锁。因此：
//  - `mutate` 内部持有 state 锁时，调用方只能用 `appendWithoutLock` / `upsertWithoutLock`
//    这类「不加锁」变体，**绝不能**再调普通 `append`（会被重入检测直接抛错）；
//  - 这样「扣款 + 写 pacts + 写 state」天然原子，不需要三把锁排序。
//
//  ⚠️ 两条「不许堵死通道」的降级契约（第 1 批审阅必修 2）：
//  1. 无论主文件还是 .bak 坏，`mutate` 都**必须**能继续写（降级为 `.initial` 并记 event）。
//     否则「state 双坏 → 永远抛错 → 用户再也无法立约」，而盾是 fail-closed 的，
//     App 的表现就是「永久锁死」，只能手动清容器。
//  2. `snapshot()` 永不抛错（同理，扩展拿不到状态就上不了盾）。
//
//  ⚠️ 时钟基线（架构 §10.2 第 6 条 / v1.4）：每次写入取 `max(旧值, now)`，
//  这样「用户把时间往回拨」在下一次写盘时立刻可见（判定在 `PactService.settleClockJumpIfNeeded`）。
//

import Foundation

protocol RuntimeStateRepository: AnyObject {

    /// 无锁快路径读（只读、不修改，供 ShieldConfig / ShieldAction 用）。**永不抛错**。
    func snapshot() -> RuntimeState

    /// 唯一写入原语：加锁 → 读（坏则降级）→ 校验 → 改 → 原子写 → revision+1
    /// - Parameter timeout: 等锁超时。扩展进程传 `FileStoringDefaults.extensionLockTimeout`。
    func mutate<T>(timeout: TimeInterval, _ body: (inout RuntimeState) throws -> T) throws -> T

    func resetToDefault() throws
}

extension RuntimeStateRepository {

    /// 主 App / Monitor 用：默认 2 s 等锁
    @discardableResult
    func mutate<T>(_ body: (inout RuntimeState) throws -> T) throws -> T {
        try mutate(timeout: FileStoringDefaults.lockTimeout, body)
    }

    /// 扩展用：150 ms 短超时（ShieldAction 全程只有 ~2 s 预算）
    @discardableResult
    func mutateAsExtension<T>(_ body: (inout RuntimeState) throws -> T) throws -> T {
        try mutate(timeout: FileStoringDefaults.extensionLockTimeout, body)
    }
}

final class JSONRuntimeStateRepository: RuntimeStateRepository {

    private let storage: FileStoring
    private let clock: ClockProviding
    private let events: EventLogWriter

    init(storage: FileStoring, clock: ClockProviding) {
        self.storage = storage
        self.clock = clock
        self.events = EventLogWriter(storage: storage)
    }

    /// 扩展专用便捷构造（架构 §2.6 D）：
    /// 扩展文件里**不许出现任何存储层标识符**（否认词表判据：`! grep -n "storage" ShieldConfigExtension/*.swift`），
    /// 所以扩展侧用这个入口自建 App Group 存储，`storage:` 参数标签不外泄到扩展代码里。
    /// 只给「只读 + 短超时」场景用——主 App 装配仍走 `AppEnvironment.assemble` 显式注入。
    convenience init(groupID: String, clock: ClockProviding) {
        self.init(storage: AtomicJSONStore(groupID: groupID), clock: clock)
    }

    // MARK: 读（永不抛错）

    func snapshot() -> RuntimeState {
        // 读失败（主文件 + .bak 都坏）时返回 fail-closed 的初始状态：门闭、无约定。
        do {
            return try storage.read(RuntimeState.self, Paths.stateFile) ?? .initial
        } catch {
            Log.storage.error("state.json 读取失败，回退初始状态：\(String(describing: error), privacy: .public)")
            return .initial
        }
    }

    // MARK: 写（唯一原语）

    func mutate<T>(timeout: TimeInterval, _ body: (inout RuntimeState) throws -> T) throws -> T {
        let now = clock.now
        // 降级标记在锁外消费（记事件要再拿一次 state 锁，放进临界区必抛 lockReentrancy）
        var degradedDetail: String?

        let result = try storage.withLock(.state, timeout: timeout) {
            var state: RuntimeState
            do {
                state = try storage.read(RuntimeState.self, Paths.stateFile) ?? .initial
            } catch {
                // 🚨 不允许因为状态文件坏了就让用户不可用。
                // 降级为 fail-closed 初始态继续写；activePact 由 Reconciler 从 pacts.json 重建。
                degradedDetail = shortDescription(error)
                Log.storage.fault("state.json 双坏，降级重建：\(self.shortDescription(error), privacy: .public)")
                state = .initial
            }

            // 时钟基线：始终推进到「迄今观测到的最大墙钟」（只增不减）
            let highest = state.clockBaseline?.highestObservedWallClock ?? .distantPast
            if now > highest {
                state.clockBaseline = ClockBaseline(highestObservedWallClock: now)
            }

            let value = try body(&state)
            state.revision += 1
            state.schemaVersion = RuntimeState.currentSchemaVersion
            try storage.write(state, to: Paths.stateFile)
            return value
        }

        if let detail = degradedDetail {
            recordCorruption(detail: detail, now: now)
        }
        return result
    }

    func resetToDefault() throws {
        let now = clock.now
        try storage.withLock(.state) {
            var fresh = RuntimeState.initial
            fresh.revision += 1
            fresh.clockBaseline = ClockBaseline(highestObservedWallClock: now)
            try storage.write(fresh, to: Paths.stateFile)
        }
    }

    // MARK: 私有

    /// 锁外记事件（`EventLogWriter.append` 自己拿 state 锁）
    private func recordCorruption(detail: String, now: Date) {
        do {
            try events.append(
                HelpeEvent(
                    kind: .stateCorrupted,
                    logicalDay: LogicalDay.dateKey(for: now, calendar: clock.calendar),
                    createdAt: now,
                    detail: String("state.json 降级重建：\(detail)".prefix(140))
                )
            )
        } catch {
            Log.storage.fault("降级事件写入失败：\(String(describing: error), privacy: .public)")
        }
    }

    private func shortDescription(_ error: Error) -> String {
        String("\(error)".prefix(90))
    }
}
