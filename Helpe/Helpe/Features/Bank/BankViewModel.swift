//
//  BankViewModel.swift
//  Helpe（主 App target）
//
//  额度银行的 ViewModel（架构 §8：JSON 方案没有响应式数据流，页面在
//  onAppear / 回前台时主动 refresh()）。组装规则：
//  · 余额 / 今日收支：只读 `ledgerRepo.index()`（架构 §3.2，绝不 decode 全量流水）；
//  · 流水：`ledgerRepo.recentEntries(limit:)`（实现保证按 createdAt 倒序）→
//    `LedgerRowViewData` 映射，`dayGroupText` 按逻辑日（03:00 边界）分组；
//  · 「同步今日活动」：`ledger.syncHealthToLedger()`（async，VM 内 Task 派发）；
//    `canSync` = 健康可用 + 设置开关打开 + 任一启用来源今日未封顶。
//
//  ⚠️ `refresh()` 幂等且**永不抛错**：任何读失败都降级为空态 / 0 值 / 错误文案，不 crash。
//

import Foundation
import Combine

@MainActor
final class BankViewModel: ObservableObject {

    // MARK: 状态

    @Published var data: BankViewData

    private let env: AppEnvironment
    /// 最近一次健康同步成功的时间（仅用于「HH:mm 已同步」，内存态即可，不需要持久化）
    private var lastSyncedAt: Date?
    /// 最近一次同步失败的文案。refresh() 会把它带进 `data.errorText`，
    /// 下一次同步成功或账本读取正常时清掉。
    private var syncErrorText: String?

    // MARK: 生命周期

    init(env: AppEnvironment) {
        self.env = env
        self.data = BankViewData(
            balanceText: "0",
            todayEarnText: "0",
            todaySpendText: "0",
            isLoading: true
        )
        refresh()
    }

    /// Preview / 测试专用：用 preview 环境装一个 VM
    static func preview() -> BankViewModel {
        BankViewModel(env: .preview())
    }

    // MARK: 刷新

    /// 幂等、永不抛错。读失败 → 0 值 + 错误文案（不覆盖同步错误以外的提示逻辑见下）。
    func refresh() {
        let now = env.clock.now
        let todayKey = env.clock.dateKey(for: now)
        let settings = env.settingsRepo.load()

        var balanceMinutes = 0
        var earnedToday = 0
        var spentToday = 0
        var rows: [LedgerRowViewData] = []
        var index: LedgerIndex?
        var readFailed = false

        do {
            let loaded = try env.ledgerRepo.index()
            index = loaded
            balanceMinutes = loaded.balance
            let aggregate = loaded.byLogicalDay[todayKey] ?? .zero
            earnedToday = aggregate.earn
            spentToday = aggregate.spend

            let entries = (try? env.ledgerRepo.recentEntries(limit: 50)) ?? []
            let todayStart = env.clock.startOfLogicalDay(containing: now)
            let yesterdayKey = env.clock.dateKey(
                for: env.clock.calendar.date(byAdding: .day, value: -1, to: todayStart) ?? now
            )
            rows = entries.map {
                Self.row(for: $0, todayKey: todayKey, yesterdayKey: yesterdayKey)
            }
        } catch {
            // index() 读失败（分片损坏等）：整屏降级为 0 值 + 文案，不 crash
            readFailed = true
            Log.app.error("额度银行读取账本失败：\(String(describing: error), privacy: .public)")
        }

        data = BankViewData(
            balanceText: "\(balanceMinutes)",
            todayEarnText: "\(earnedToday)",
            todaySpendText: "\(spentToday)",
            rows: rows,
            isEmpty: rows.isEmpty,
            isLoading: false,
            errorText: readFailed
                ? "账本数据未能读取，余额与流水暂时看不到。可以重试一次。"
                : syncErrorText,
            canSync: Self.canSync(
                settings: settings,
                index: index,
                todayKey: todayKey,
                healthIsAvailable: env.health.isAvailable
            ),
            updatedAtText: Self.updatedAtText(lastSyncedAt)
        )
    }

    /// 错误态重试（账本读取失败后由 View 的 onRetry 调用）
    func retry() {
        syncErrorText = nil
        refresh()
    }

    // MARK: 同步今日活动

    /// 派发一次健康同步。成功 → 记录同步时间并刷新；失败 → 文案进 `data.errorText`。
    /// 重复点击由 `data.isLoading` 拦截（同步期间按钮已被 View 换成进度态）。
    func sync() {
        guard !data.isLoading, data.canSync else { return }
        data.isLoading = true
        data.errorText = nil
        syncErrorText = nil

        let env = self.env
        Task { @MainActor in
            do {
                _ = try await env.ledger.syncHealthToLedger()
                self.lastSyncedAt = env.clock.now
            } catch {
                self.syncErrorText = Self.errorText(for: error)
                Log.app.error("同步今日活动失败：\(String(describing: error), privacy: .public)")
            }
            self.refresh()
        }
    }

    // MARK: - 私有

    /// canSync = 健康可用 + 设置开关打开 + 任一启用来源今日未封顶。
    /// 静态方法：避免在映射过程中误触 @Published 造成多余的 objectWillChange。
    private static func canSync(
        settings: Settings,
        index: LedgerIndex?,
        todayKey: String,
        healthIsAvailable: Bool
    ) -> Bool {
        guard let index = index else { return false }
        guard healthIsAvailable, settings.healthSyncEnabled else { return false }
        for source in EarnSource.allCases where source != .study {
            let rule = settings.rule(for: source)
            guard rule.enabled else { continue }
            let earned = index.earned(onLogicalDay: todayKey, reason: source.ledgerReason)
            if earned < rule.dailyCap { return true }
        }
        return false
    }

    private static func updatedAtText(_ date: Date?) -> String? {
        guard let date = date else { return nil }
        return "\(timeFormatter.string(from: date)) 已同步"
    }

    private static func errorText(for error: Error) -> String {
        if case AppError.platform(.healthUnavailable) = error {
            return "健康数据不可用（当前安装方式可能不支持 HealthKit）。今日基础额度已在日切发放，立约不受影响。"
        }
        if let appError = error as? AppError {
            return appError.userMessage
        }
        return "同步未完成，请稍后再试。"
    }

    // MARK: 映射：LedgerEntry → LedgerRowViewData

    /// 金额符号沿用视觉方案的约定：收入 `+`、支出 `−`（U+2212 数学负号，等宽更稳）。
    /// tone：结转作废是「被裁剪」→ warn；退款是好事 → earn；其余按收支方向。
    private static func row(
        for entry: LedgerEntry,
        todayKey: String,
        yesterdayKey: String
    ) -> LedgerRowViewData {
        let isSpend = entry.amount < 0
        let sign = isSpend ? "−" : "+"

        let tone: HelpeTone
        switch entry.reason {
        case .carryoverForfeit:
            tone = .warn
        case .refund:
            tone = .earn
        case .unknown:
            tone = .neutral
        default:
            tone = isSpend ? .spend : .earn
        }

        return LedgerRowViewData(
            id: entry.id.uuidString,
            iconName: iconName(for: entry.reason),
            title: entry.reason.displayName,
            subtitle: timeFormatter.string(from: entry.createdAt),
            amountText: "\(sign)\(abs(entry.amount)) 分",
            amountIsSpend: isSpend,
            tone: tone,
            dayGroupText: dayGroupLabel(
                for: entry.dateKey,
                todayKey: todayKey,
                yesterdayKey: yesterdayKey
            )
        )
    }

    private static func iconName(for reason: LedgerReason) -> String {
        switch reason {
        case .base: return "gift"
        case .step: return "shoeprints.fill"
        case .exercise: return "figure.run"
        case .mindful: return "circle.dashed"
        case .study: return "book"
        case .pact: return "hourglass"
        case .refund: return "arrow.uturn.backward"
        case .carryoverForfeit: return "scissors"
        case .unknown: return "questionmark.circle"
        }
    }

    /// 分组标题：今天 / 昨天 / 「11 月 22 日」。行已按时间倒序，View 只按值变化切段。
    private static func dayGroupLabel(
        for dateKey: String,
        todayKey: String,
        yesterdayKey: String
    ) -> String? {
        if dateKey == todayKey { return "今天" }
        if dateKey == yesterdayKey { return "昨天" }
        let parts = dateKey.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return "\(month) 月 \(day) 日"
    }

    // MARK: 格式化

    /// 与 DashboardViewModel 同款：HH:mm，设备时区（展示用途，不参与任何业务判定）。
    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
