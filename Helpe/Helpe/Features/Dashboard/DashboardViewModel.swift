//
//  DashboardViewModel.swift
//  Helpe（主 App target）
//
//  今日页的 ViewModel（架构 §8：JSON 方案没有响应式数据流，页面在
//  onAppear / 回前台时主动 refresh()）。组装规则：
//  - 余额只读 `ledgerRepo.index()`（架构 §3.2：绝不 decode 全量流水）；
//  - 今日收支 / 拒绝次数：`index.byLogicalDay[todayKey]` 的 DayAggregate；
//  - 进行中的约定：`runtime.snapshot().activePact`，排定精度从 pactsRepo 查
//    （ActivePactSnapshot 内联快照不带 precision 字段）；
//  - 最近流水：`ledgerRepo.recentEntries(limit:)` → LedgerRowModel 映射。
//
//  ⚠️ `refresh()` 幂等且**永不抛错**：任何读失败都降级为空态/0 值，不 crash。
//

import Foundation
import Combine

@MainActor
final class DashboardViewModel: ObservableObject {

    @Published private(set) var snapshot: DashboardSnapshot

    let env: AppEnvironment

    init(env: AppEnvironment, initial: DashboardSnapshot = .mock) {
        self.env = env
        self.snapshot = initial
    }

    /// preview 专用：用 preview 环境装一个 VM
    static func preview() -> DashboardViewModel {
        DashboardViewModel(env: .preview(), initial: .mockRunning)
    }

    // MARK: 刷新

    func refresh() {
        let state = env.runtime.snapshot()
        let todayKey = env.clock.dateKey(for: env.clock.now)

        var balanceMinutes = 0
        var earnedToday = 0
        var spentToday = 0
        var rejectedToday = 0
        var recent: [LedgerRowModel] = []
        var degraded = false

        // 账本索引（余额 + 今日聚合 + 最近流水）。读失败 → 全部保持 0/空。
        if let index = try? env.ledgerRepo.index() {
            balanceMinutes = index.balance
            let agg = index.byLogicalDay[todayKey] ?? .zero
            earnedToday = agg.earn
            spentToday = agg.spend
            rejectedToday = agg.rejectCount

            let entries = (try? env.ledgerRepo.recentEntries(limit: 8)) ?? []
            recent = entries.map { Self.rowModel(for: $0, clock: env.clock) }
        }

        // 进行中的约定 + 排定精度（降级必须可见，不允许静默吞错）
        if let active = state.activePact, state.phase == .running {
            let pact = (try? env.pactsRepo.pact(id: active.id)) ?? nil
            let precision = pact?.precision ?? SchedulingPrecision.exactMinute
            degraded = precision.isDegraded
        }

        snapshot = DashboardSnapshot(
            balanceMinutes: balanceMinutes,
            earnedTodayMinutes: earnedToday,
            spentTodayMinutes: spentToday,
            rejectedTodayCount: rejectedToday,
            runningPact: Self.runningSnapshot(from: state),
            schedulingDegraded: degraded,
            recentEntries: recent
        )
    }

    // MARK: 动作

    /// 提前结束当前约定（T5：先上盾 + 再退款），成功后立即刷新
    func endPactEarly() {
        do {
            try env.pacts.endEarly()
        } catch {
            Log.app.error("提前结束失败：\(String(describing: error), privacy: .public)")
        }
        refresh()
    }

    // MARK: 映射

    private static func runningSnapshot(from state: RuntimeState) -> RunningPactSnapshot? {
        guard let active = state.activePact, state.phase == .running else { return nil }
        return RunningPactSnapshot(
            id: active.id,
            purpose: active.purpose,
            plannedMinutes: active.plannedMinutes,
            startAt: active.startAt,
            endAt: active.endAt
        )
    }

    /// LedgerEntry → 流水行展示模型（来源枚举 → 文案/图标留在 VM，组件不依赖领域模型）
    private static func rowModel(for entry: LedgerEntry, clock: ClockProviding) -> LedgerRowModel {
        let isIncome = entry.type == .earn
        let timeText = Self.timeFormatter.string(from: entry.createdAt)
        let subtitle = "\(timeText) · \(entry.reason.displayName)"
        return LedgerRowModel(
            id: entry.id,
            title: entry.reason.displayName,
            subtitle: subtitle,
            deltaMinutes: isIncome ? abs(entry.amount) : -abs(entry.amount),
            systemImage: isIncome ? "arrow.down.circle" : "arrow.up.circle",
            isIncome: isIncome
        )
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
