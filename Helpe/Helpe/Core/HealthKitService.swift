//
//  HealthKitService.swift
//  Helpe/Core（**仅主 App target 编译**）
//
//  `HealthDataProviding` 的真实实现：按逻辑日聚合 步数 / 运动分钟 / 正念分钟。
//
//  ## 三条设计约束（每条都对应一个线上事故的形状）
//
//  1. **查询必须在后台**：`HKStatisticsQuery` 是 IO + 跨进程调用，放在主线程会卡住首帧。
//     本文件是全项目**唯一**允许出现 `Task.detached` 的地方（架构豁免，见
//     `Shared/Domain/RuntimeState.swift` 文件头的第 2 条纪律）——因为这里**不碰任何非 Sendable 领域类型**：
//     进来的是 `Date`，出去的是 `Double?` 与一个纯值结构体。
//
//  2. **分钟上限截断在服务层做完，不把原始值丢给上层**。
//     `HKStatistics` 拿到的是"HealthKit 里有什么"，那可能是第三方 App 写坏的 999 分钟，
//     也可能是用户忘了关的运动记录累计 14 小时。业务层（`EarnConversionService`）
//     只该处理"正常人一天的量"，异常值必须在进入业务层之前就地收敛。
//
//  3. **「授权失败 / 无数据 / 真的 0」三者必须可区分**。
//     这是本文件最容易写错的一处，也是用户最容易被误导的一处：
//     如果三者都返回 0，用户看到的是"今天没走路"，于是以为计步坏了、以为 App 坏了。
//
//     区分手段（`DailyActivitySummary.state`）：
//       · `.notRequested`  —— 还没问过用户 → **不查询**（HealthKit 对未授权读会静默返回空，
//                             那个空一模一样长着"没数据"的脸，绝不能让它冒充 0 步）
//       · `.noData`        —— 问过了、也查了，但三类样本全是 nil（`sumQuantity() == nil`）
//       · `.ok`            —— 至少一类有样本；`steps == 0` 在这里的含义是**真的 0 步**
//       · `.unavailable` / `.denied` / `.failed` —— 能力不可用 / 被拒 / 查询报错
//
//     ⚠️ 诚实说明：HealthKit **对读权限刻意不可探测**（Apple 的隐私设计），
//     所以"用户明确拒绝了读"与"用户给了但今天没数据"在系统层面**无法区分**。
//     我们把后者报成 `.noData`，并在文案里说"没有读到今天的活动数据"，不说"你拒绝了"。
//
//  ## 为什么不用 `HKStatisticsCollectionQuery`
//
//  我们只要"某一天的累计值"，单次 `HKStatisticsQuery` + `cumulativeSum` 就够；
//  分桶查询会返回整段时间序列（多 30 倍数据量、多一次遍历），而这里没有任何"逐小时走势"需求。
//

import Foundation
import HealthKit

// MARK: - 三态（+ 两种失败）

/// 一次健康查询的结局。**UI 只读这个，不读 Bool 拼出来的猜测**。
enum HealthQueryState: Equatable {
    /// 拿到数据（`steps == 0` 也是正常值：真的没走）
    case ok
    /// 查到了，但今天没有任何样本（可能没戴设备 / 数据源没写）
    case noData
    /// 还没问过用户 —— 我们**没有**发起查询
    case notRequested
    /// 设备不支持 HealthKit
    case unavailable
    /// 已知的授权拒绝（例如请求弹窗失败）
    case denied
    /// 查询报错（底层 HKError 的短描述，不含用户数据）
    case failed(String)
}

// MARK: - 聚合结果

/// 某一天的聚合值 + 结局。上层拿它就能说人话：
/// "今天 3,214 步"（`.ok`）/ "没有读到今天的活动数据"（`.noData`）/ "还没授权"（`.notRequested`）。
struct DailyActivitySummary: Equatable {

    let steps: Int
    let exerciseMinutes: Double
    let mindfulMinutes: Double
    let state: HealthQueryState
    let queriedAt: Date

    static func empty(_ state: HealthQueryState, at date: Date) -> DailyActivitySummary {
        DailyActivitySummary(
            steps: 0,
            exerciseMinutes: 0,
            mindfulMinutes: 0,
            state: state,
            queriedAt: date
        )
    }

    /// 是否可以展示成"今天的活动量"（而不是一句降级说明）
    var hasUsableNumbers: Bool { state == .ok || state == .noData }
}

// MARK: - 指标定义（把 identifier / 单位 / 上限收在一处）

enum HealthMetric: CaseIterable {

    case stepCount
    case appleExerciseTime
    case mindfulSession

    /// 数量型标识（mindfulSession 是**类别型**，返回 nil —— 二者查询 API 不同）
    var quantityTypeIdentifier: HKQuantityTypeIdentifier? {
        switch self {
        case .stepCount: return .stepCount
        case .appleExerciseTime: return .appleExerciseTime
        case .mindfulSession: return nil
        }
    }

    /// 类别型标识（正念）；其余指标返回 nil
    var categoryTypeIdentifier: HKCategoryTypeIdentifier? {
        switch self {
        case .stepCount, .appleExerciseTime: return nil
        case .mindfulSession: return .mindfulSession
        }
    }

    var unit: HKUnit {
        switch self {
        case .stepCount: return .count()
        case .appleExerciseTime, .mindfulSession: return .minute()
        }
    }

    /// 单日上限（服务层截断）。
    ///
    /// 取值依据：Apple Exercise Time 每天 240 分钟已经是不可能达到的上限
    /// （WHO 建议每周 150 分钟中等强度）；正念 180 分钟同理。
    /// 这两个数**不是为了限制用户**——正常人的值远小于它们，
    /// 它们只负责把"第三方 App 写坏的异常值"挡在兑换层之外
    /// （兑换层还有 `dailyCap`，那是产品口径，这里是数据卫生）。
    var maximumPerDay: Double {
        switch self {
        case .stepCount: return 200_000
        case .appleExerciseTime: return 240
        case .mindfulSession: return 180
        }
    }
}

// MARK: - 实现

final class HealthKitService: HealthDataProviding, HealthAuthorizationProbing {

    /// 聚合缓存有效期。
    ///
    /// `LedgerService.syncHealthToLedger()` 会连续问三次（步数 / 运动 / 正念），
    /// 没有缓存就是 9 次 HealthKit 往返。而"同步"按钮连点两次也不该触发 18 次。
    /// 15 秒足够挡住连点，又短到用户走一圈回来再点就能看到新数字。
    private static let cacheTTL: TimeInterval = 15

    /// 全局唯一的 HKHealthStore。
    ///
    /// v1.0.2 修复：之前每次授权/查询都 `HKHealthStore()` 造一个临时实例。
    /// Apple 文档明确要求复用单个 store——临时实例在 async 调用期间被释放时，
    /// 挂在它上面的授权面板/未完成查询会被静默取消，外在表现恰好就是
    /// 「授权面板闪都不闪、状态永远停在没问过」。
    private static let shared = HKHealthStore()

    private let clock: ClockProviding
    private let readTypes: Set<HKObjectType>

    private let cacheLock = NSLock()
    private var cachedSummary: DailyActivitySummary?

    /// 最近一次授权失败的短描述（nil = 没有失败记录）。
    /// v1.0.2：之前错误被 `try?` 全吞，用户看到的是一句泛泛的"没能完成"，
    /// 没法判断是缺 entitlement、被拒绝还是环境不支持——现在把真实原因透给授权页。
    private let authErrorLock = NSLock()
    private var lastAuthorizationError: String?

    init(clock: ClockProviding) {
        self.clock = clock
        var types = Set<HKObjectType>()
        for metric in HealthMetric.allCases {
            if let qid = metric.quantityTypeIdentifier,
               let type = HKObjectType.quantityType(forIdentifier: qid) {
                types.insert(type)
            }
            if let cid = metric.categoryTypeIdentifier,
               let type = HKObjectType.categoryType(forIdentifier: cid) {
                types.insert(type)
            }
        }
        self.readTypes = types
    }

    // MARK: HealthDataProviding

    /// 扩展里不实现本类（`HealthKitService` 只编进主 App），因此这里只看设备能力。
    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorizationIfNeeded() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw AppError.platform(.healthUnavailable)
        }
        guard !readTypes.isEmpty else {
            throw AppError.platform(.healthUnavailable)
        }
        do {
            try await Self.requestReadAuthorization(readTypes)
        } catch {
            // 授权失败是"少一种赚法"，但调用点（引导页）需要知道，所以这里仍然抛；
            // 抛的是 `authorizationDenied` 而不是底层 HKError —— 用户读到的是"授权被拒绝"，
            // 不是一段 NSError 天书。
            throw AppError.platform(.authorizationDenied)
        }
        invalidateCache()
    }

    func dailySteps(on date: Date) async throws -> Int {
        let summary = await dailySummary(on: date)
        try Self.assertUsable(summary)
        return summary.steps
    }

    func dailyExerciseMinutes(on date: Date) async throws -> Double {
        let summary = await dailySummary(on: date)
        try Self.assertUsable(summary)
        return summary.exerciseMinutes
    }

    func dailyMindfulMinutes(on date: Date) async throws -> Double {
        let summary = await dailySummary(on: date)
        try Self.assertUsable(summary)
        return summary.mindfulMinutes
    }

    // MARK: HealthAuthorizationProbing

    /// ⚠️ 这里的 `.granted` 含义是**「已经问过了」**，不是「一定给了读权限」——
    /// HealthKit 不提供后者（见文件头第 3 条）。
    func healthAuthorizationDisplayState() async -> AuthorizationDisplayState {
        guard HKHealthStore.isHealthDataAvailable() else { return .denied }
        let status = await Self.requestStatus(readTypes)
        switch status {
        case .unnecessary:
            return .granted
        case .shouldRequest, .unknown:
            // `.unknown` 是系统拿不准（极少数机型/被 MDM 管控）：按"还没问过"给用户一条路
            return .notRequested
        @unknown default:
            return .notRequested
        }
    }

    func requestHealthAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable(), !readTypes.isEmpty else {
            setAuthorizationError(nil)
            return
        }
        do {
            try await Self.requestReadAuthorization(readTypes)
            setAuthorizationError(nil)
        } catch {
            // 依然不让授权失败冒泡成异常（架构 §7），但要把**真实原因**记下来——
            // 伪签名环境下最常见的失败是 missingEntitlement，这个必须让用户看到。
            setAuthorizationError(Self.describeAuthorizationError(error))
        }
        invalidateCache()
    }

    // MARK: HealthAuthorizationProbing · 错误透出

    var lastAuthorizationErrorText: String? {
        authErrorLock.lock()
        defer { authErrorLock.unlock() }
        return lastAuthorizationError
    }

    private func setAuthorizationError(_ text: String?) {
        authErrorLock.lock()
        lastAuthorizationError = text
        authErrorLock.unlock()
    }

    /// HKError → 一句人话 + 保留错误码（诊断伪签名环境问题必需）。
    /// ⚠️ 不在编译期匹配 `HKError.Code` 的 case 名：同一枚举在不同 SDK 上的
    /// Swift case 命名不一致（v1.0.2 CI 实测报错），改为运行时打印 case 名再匹配。
    private static func describeAuthorizationError(_ error: Error) -> String {
        let nsError = error as NSError
        guard nsError.domain == HKError.errorDomain else {
            return "系统错误（\(nsError.domain) \(nsError.code)）"
        }
        let caseName = HKError.Code(rawValue: nsError.code)
            .map { String(describing: $0).lowercased() } ?? ""
        if caseName.contains("missingentitlement") {
            return "缺少 HealthKit 权限声明（missingEntitlement）——当前安装方式不支持"
        }
        if caseName.contains("authorizationdenied") {
            return "授权被拒绝（authorizationDenied）"
        }
        if caseName.contains("unavailable") {
            return "健康数据在此设备不可用"
        }
        return "健康框架错误（code \(nsError.code)）"
    }

    // MARK: 聚合（唯一读入口，带 15 s 缓存）

    /// **永不抛错**：三种"没有数字"的结局都编码在 `state` 里。
    func dailySummary(on date: Date) async -> DailyActivitySummary {
        let now = clock.now
        let dayKey = clock.dateKey(for: date)

        if let cached = cachedSummary(for: dayKey, now: now) {
            return cached
        }

        guard HKHealthStore.isHealthDataAvailable() else {
            let summary = DailyActivitySummary.empty(.unavailable, at: now)
            store(summary, dayKey: dayKey)
            return summary
        }

        // ① 没问过就不查。这一步是"无数据"与"没授权"不混淆的关键。
        let status = await Self.requestStatus(readTypes)
        if status == .shouldRequest {
            let summary = DailyActivitySummary.empty(.notRequested, at: now)
            store(summary, dayKey: dayKey)
            return summary
        }

        // ② 三个指标并行查（各自在后台）
        do {
            async let stepsValue = Self.sum(.stepCount, on: date, clock: clock)
            async let exerciseValue = Self.sum(.appleExerciseTime, on: date, clock: clock)
            async let mindfulValue = Self.sum(.mindfulSession, on: date, clock: clock)

            let steps = try await stepsValue
            let exercise = try await exerciseValue
            let mindful = try await mindfulValue

            let hasAnySample = steps != nil || exercise != nil || mindful != nil
            let summary = DailyActivitySummary(
                steps: Self.truncateToInt(steps ?? 0, metric: .stepCount),
                exerciseMinutes: Self.truncate(exercise ?? 0, metric: .appleExerciseTime),
                mindfulMinutes: Self.truncate(mindful ?? 0, metric: .mindfulSession),
                // 三个都 nil 才是"查到了但没有数据"；只要有一类有样本就是 `.ok`
                //（例：用户戴表走路但没做过正念 → `.ok` + mindful = 0，这是对的）
                state: hasAnySample ? .ok : .noData,
                queriedAt: now
            )
            store(summary, dayKey: dayKey)
            return summary
        } catch {
            let summary = DailyActivitySummary.empty(
                .failed(String("\(error)".prefix(80))),
                at: now
            )
            store(summary, dayKey: dayKey)
            return summary
        }
    }

    // MARK: 查询（`Task.detached` 的全项目唯一豁免点）

    /// 某指标在 `date` 当天的累计值。
    /// - Returns: `nil` 表示**当天没有任何样本**；`0` 表示有样本但合计为 0（例如手动改过的体重步数）。
    ///
    /// ⚠️ `Task.detached` 只允许出现在本文件（架构豁免）。
    /// 这里的闭包不捕获任何非 Sendable 类型：只带 `Date` / `String` / `HKUnit`。
    private static func sum(_ metric: HealthMetric, on date: Date, clock: ClockProviding) async throws -> Double? {
        let bounds = dayBounds(containing: date, clock: clock)
        let quantityID = metric.quantityTypeIdentifier
        let categoryID = metric.categoryTypeIdentifier
        let unit = metric.unit

        return try await Task.detached(priority: .utility) { () -> Double? in
            // 在后台线程里重建类型对象：`HKQuantityType` 不是 Sendable，
            // 传进 detached 闭包这件事本身就该避免（哪怕 minimal 并发检查不会报错）
            if let cid = categoryID {
                // 类别型（正念）：没有"数值"可累计，分钟数 = 样本时长之和
                guard let type = HKObjectType.categoryType(forIdentifier: cid) else { return nil }
                return try await runCategoryMinutes(type: type, start: bounds.start, end: bounds.end)
            }
            guard let qid = quantityID,
                  let type = HKObjectType.quantityType(
                      forIdentifier: HKQuantityTypeIdentifier(rawValue: qid.rawValue)
                  ) else {
                return nil
            }
            return try await runStatisticsSum(type: type, unit: unit, start: bounds.start, end: bounds.end)
        }.value
    }

    /// 类别型（正念）当天累计分钟：HKSampleQuery 逐样本累加时长。
    private static func runCategoryMinutes(
        type: HKCategoryType,
        start: Date,
        end: Date
    ) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate])
        let store = shared

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double?, Error>) in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                let total = (samples ?? []).reduce(0.0) { $0 + $1.endDate.timeIntervalSince($1.startDate) }
                // 无样本 → nil（与数量型路径语义一致）；有样本 → 分钟
                continuation.resume(returning: samples?.isEmpty == false ? total / 60.0 : nil)
            }
            store.execute(query)
        }
    }

    private static func runStatisticsSum(
        type: HKQuantityType,
        unit: HKUnit,
        start: Date,
        end: Date
    ) async throws -> Double? {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate])
        let store = shared

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double?, Error>) in
            let query = HKStatisticsQuery(
                quantityType: type,
                quantitySamplePredicate: predicate,
                options: [.cumulativeSum]
            ) { _, statistics, error in
                // 系统保证这个回调只被调用一次，所以不需要"防重复 resume"的额外状态机
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let sum = statistics?.sumQuantity() else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: sum.doubleValue(for: unit))
            }
            store.execute(query)
        }
    }

    // MARK: 授权（async 包装）

    private static func requestReadAuthorization(_ readTypes: Set<HKObjectType>) async throws {
        guard !readTypes.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            shared.requestAuthorization(toShare: [], read: readTypes) { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: AppError.platform(.authorizationDenied))
                }
            }
        }
    }

    private static func requestStatus(_ readTypes: Set<HKObjectType>) async -> HKAuthorizationRequestStatus {
        guard !readTypes.isEmpty else { return .shouldRequest }
        return await withCheckedContinuation { (continuation: CheckedContinuation<HKAuthorizationRequestStatus, Never>) in
            shared.getRequestStatusForAuthorization(toShare: [], read: readTypes) { status, _ in
                // error 一律当 `.unknown`：拿不到状态时不给用户看"已拒绝"
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: 截断（服务层的唯一职责）

    private static func truncate(_ raw: Double, metric: HealthMetric) -> Double {
        guard raw.isFinite else { return 0 }
        return min(max(0, raw), metric.maximumPerDay)
    }

    private static func truncateToInt(_ raw: Double, metric: HealthMetric) -> Int {
        Int(truncate(raw, metric: metric).rounded())
    }

    // MARK: 可用性判定（协议方法共用）

    private static func assertUsable(_ summary: DailyActivitySummary) throws {
        switch summary.state {
        case .ok, .noData:
            // `.noData` **不抛错**：0 是合法值，写不写流水由幂等 key 决定，不是错误
            return
        case .notRequested, .denied:
            throw AppError.platform(.authorizationDenied)
        case .unavailable, .failed:
            throw AppError.platform(.healthUnavailable)
        }
    }

    // MARK: 日边界

    /// 自然日边界（不是逻辑日 03:00）。
    ///
    /// 为什么这里不用 `LogicalDay`：HealthKit 的数据是按自然日存的，
    /// 拿 03:00–03:00 的窗口去查会漏掉 00:00–03:00 那一段，且和「健康」App 里看到的不一致。
    /// 逻辑日只属于账本口径，不属于数据采集口径。
    private static func dayBounds(containing date: Date, clock: ClockProviding) -> (start: Date, end: Date) {
        let calendar = clock.calendar
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }

    // MARK: 缓存

    private func cachedSummary(for dayKey: String, now: Date) -> DailyActivitySummary? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let cached = cachedSummary else { return nil }
        guard clock.dateKey(for: cached.queriedAt) == dayKey else { return nil }
        guard now.timeIntervalSince(cached.queriedAt) <= Self.cacheTTL else { return nil }
        // 失败态不进缓存（下一次调用应该重试，不该被一次网络/IO 抖动钉住 15 秒）
        guard cached.state != .failed("") else { return nil }
        if case .failed = cached.state { return nil }
        return cached
    }

    private func store(_ summary: DailyActivitySummary, dayKey: String) {
        cacheLock.lock()
        cachedSummary = summary
        cacheLock.unlock()
    }

    private func invalidateCache() {
        cacheLock.lock()
        cachedSummary = nil
        cacheLock.unlock()
    }
}

// MARK: - 主 App 装配（HealthKit 只在这里进依赖图）

extension AppEnvironment {

    /// 主 App 的生产装配：在 `live()` 的基础上把健康数据换成真实实现。
    ///
    /// 为什么这个工厂放在 `Helpe/`（而不是直接写进 `Shared/Container/AppEnvironment.swift`）：
    /// `import HealthKit` 一旦进 `Shared/`，三个扩展也会跟着编进 HealthKit
    /// （架构 §2.6 那条 CI 判据 `grep -rn "import HealthKit" Shared/` 会当场变红）。
    static func liveWithHealthKit() -> AppEnvironment {
        let clock = SystemClock()
        return live(health: HealthKitService(clock: clock))
    }
}
