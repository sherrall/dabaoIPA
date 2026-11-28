//
//  SettingsViewModel.swift
//  Helpe（主 App target）
//
//  设置的 ViewModel（架构 §8）。职责：
//  · 组装 `SettingsViewData`（5 组 18 行，行 id 用 `SettingsRowID` 常量，View 不做分支判断）；
//  · 提供全部可写操作：开关（心跳 / 健康同步 / 屏蔽页显示目的）、每日基础额度、
//    结转上限、兑换规则（比例 / 上限 / 启用）、中断强度——统一走 `settingsRepo.save()`
//    并在保存后 `refresh()`（保存失败 → 文案进 `data.errorText`，不 crash）；
//  · 给三个子页（别名 / 兑换规则 / 中断强度）提供 ViewData 组装与写回入口；
//  · 提供行 id → 路由枚举的映射，View 层用 `onTapRow` 回传 id 后由接线层取路由。
//
//  边界（都是设置策略，不是 UI 常量，按 EarnRuleSettingsViewData 的注释约定收在 VM）：
//  · 每日基础额度 0–480 分钟（一档 15）；结转上限 0–600 分钟（一档 30）；
//  · 兑换上限 0–120 分钟（一档 5）；
//  · 步数兑换 100–5000 步/分钟（一档 200）；运动 / 正念比例 0.1–3.0（一档 0.1）；
//  · 学习一次 1–30 分钟（一档 1）。
//
//  ⚠️ `refresh()` 幂等且**永不抛错**：`SettingsRepository.load()` 本身无抛出路径
//  （损坏回退默认值），所以本类的读取路径天然安全；只有 `save()` 可能失败，只表现为文案。
//

import Foundation
import Combine

// MARK: - 路由（行 id → 去向）

/// 设置主屏的行点击去向。接线层（RootView 的 SettingsTab wrapper）持有 NavigationStack，
/// 用 `vm.route(forRowID:)` 把 id 翻译成这里再 push / 弹层。
// Hashable：navigationDestination(for:) 的类型化导航要求（iOS 16）
enum SettingsRoute: Equatable, Hashable {
    case manageApps
    case aliases
    case baseDailyMinutes
    case earnRule(EarnSource)
    case carryOverCap
    case gateStrength
    case privacyNote
    case exportBackup
    case importBackup
    case eraseAll
}

@MainActor
final class SettingsViewModel: ObservableObject {

    // MARK: 状态

    @Published var data: SettingsViewData

    private let env: AppEnvironment
    /// 最近一次保存失败的文案（读取路径无失败，见文件头）
    private var saveErrorText: String?

    // MARK: 生命周期

    init(env: AppEnvironment) {
        self.env = env
        self.data = SettingsViewData(isLoading: true)
        refresh()
    }

    /// Preview / 测试专用
    static func preview() -> SettingsViewModel {
        SettingsViewModel(env: .preview())
    }

    // MARK: 刷新

    func refresh() {
        let settings = env.settingsRepo.load()

        var groups: [SettingsGroupViewData] = [
            appsGroup(settings: settings),
            earnGroup(settings: settings),
            experienceGroup(settings: settings),
            privacyGroup(settings: settings),
            dataGroup()
        ]

        // 「管理的应用」数量：FamilyActivitySelection 不对外暴露 token 计数（只有 isEmpty），
        // 所以这里只能诚实地说「已选择 / 未选择」，不能伪造「N 个」。
        let selectionIsEmpty = env.selectionRepo.isEmpty
        for index in groups.indices where groups[index].id == "apps" {
            groups[index].rows[0].valueText = selectionIsEmpty ? "未选择" : "已选择"
        }

        data = SettingsViewData(
            groups: groups,
            isLoading: false,
            errorText: saveErrorText,
            isEmpty: false,
            appVersionText: Self.appVersionText(),
            footnote: "所有数据只保存在这台设备上，不上传服务器。"
        )
    }

    /// 错误态重试
    func retry() {
        saveErrorText = nil
        refresh()
    }

    // MARK: 路由

    /// 行 id → 路由。没有对应去向的 id 返回 nil（接线层原地不动）。
    func route(forRowID id: String) -> SettingsRoute? {
        switch id {
        case SettingsRowID.manageApps: return .manageApps
        case SettingsRowID.aliases: return .aliases
        case SettingsRowID.baseDailyMinutes: return .baseDailyMinutes
        case SettingsRowID.carryOverCap: return .carryOverCap
        case SettingsRowID.gateStrength: return .gateStrength
        case SettingsRowID.privacyNote: return .privacyNote
        case SettingsRowID.exportBackup: return .exportBackup
        case SettingsRowID.importBackup: return .importBackup
        case SettingsRowID.eraseAll: return .eraseAll
        default:
            if let source = Self.earnSource(forRuleRowID: id) {
                return .earnRule(source)
            }
            return nil
        }
    }

    // MARK: 开关（SettingsView.onToggleRow 直连）

    /// 心跳 / 健康同步 / 屏蔽页显示目的。未知 id 不猜测、不写盘。
    func toggle(rowID: String, isOn: Bool) {
        switch rowID {
        case SettingsRowID.heartbeat:
            update { $0.heartbeatEnabled = isOn }
        case SettingsRowID.healthSync:
            update { $0.healthSyncEnabled = isOn }
        case SettingsRowID.showPurposeOnShield:
            update { $0.showPurposeOnShield = isOn }
        default:
            Log.app.error("未知的开关行 id：\(rowID, privacy: .public)")
        }
    }

    // MARK: 额度与结转

    func setBaseDailyMinutes(_ minutes: Int) {
        update { $0.baseDailyMinutes = Self.clamp(minutes, 0, 480) }
    }

    /// 一档 15 分钟（Stepper / +/- 控件用）
    func adjustBaseDailyMinutes(_ delta: Int) {
        update { settings in
            settings.baseDailyMinutes = Self.clamp(settings.baseDailyMinutes + delta * 15, 0, 480)
        }
    }

    func setCarryOverCap(_ minutes: Int) {
        update { $0.carryOverCap = Self.clamp(minutes, 0, 600) }
    }

    /// 一档 30 分钟
    func adjustCarryOverCap(_ delta: Int) {
        update { settings in
            settings.carryOverCap = Self.clamp(settings.carryOverCap + delta * 30, 0, 600)
        }
    }

    // MARK: 兑换规则（EarnRuleSettingsView 的三个命令）

    /// 开关某种赚法。ruleID 即 `EarnSource.rawValue`（EarnRule.id 的约定）。
    func setRuleEnabled(_ ruleID: String, enabled: Bool) {
        guard let source = EarnSource(rawValue: ruleID) else { return }
        update { settings in
            Self.replacingRule(of: source, in: &settings) { $0.enabled = enabled }
        }
    }

    /// 调比例。delta = ±1（一档）；一档换算见文件头的边界表。
    func adjustRuleRate(_ ruleID: String, delta: Int) {
        guard let source = EarnSource(rawValue: ruleID) else { return }
        update { settings in
            Self.replacingRule(of: source, in: &settings) { rule in
                switch source {
                case .step:
                    // rate 是「分钟 / 步」，用户语义是「多少步换 1 分钟」：一档 ±200 步
                    let currentSteps = rule.rate > 0 ? Int((1.0 / rule.rate).rounded()) : 1000
                    let next = Self.clamp(currentSteps + delta * 200, 100, 5000)
                    rule.rate = 1.0 / Double(next)
                case .exercise, .mindful:
                    rule.rate = Self.clampDouble(rule.rate + Double(delta) * 0.1, 0.1, 3.0)
                case .study:
                    rule.rate = Double(Self.clamp(Int(rule.rate.rounded()) + delta, 1, 30))
                }
            }
        }
    }

    /// 调每日上限。delta = ±1（一档 5 分钟）。
    func adjustRuleCap(_ ruleID: String, delta: Int) {
        guard let source = EarnSource(rawValue: ruleID) else { return }
        update { settings in
            Self.replacingRule(of: source, in: &settings) { rule in
                rule.dailyCap = Self.clamp(rule.dailyCap + delta * 5, 0, 120)
            }
        }
    }

    // MARK: 中断强度

    func selectGateStrength(id: String) {
        guard let strength = GateStrength(rawValue: id) else { return }
        update { $0.gateStrength = strength }
    }

    // MARK: 备份（本轮 BackupServicing 是占位实现，导出/导入会拿到明确文案）

    /// 导出备份。成功返回分享面板用的 URL；未实现 / 失败返回 nil 并给文案。
    @discardableResult
    func exportBackup() -> URL? {
        do {
            return try env.backup.export()
        } catch {
            saveErrorText = Self.errorText(for: error)
            refresh()
            return nil
        }
    }

    /// 导入备份（覆盖前由调用方二次确认）
    @discardableResult
    func importBackup(from url: URL) -> Bool {
        do {
            _ = try env.backup.importBackup(from: url)
            refresh()
            return true
        } catch {
            saveErrorText = Self.errorText(for: error)
            refresh()
            return false
        }
    }

    // MARK: - 子页 ViewData

    /// 中断强度子页。三档的「实际会发生什么」在这里给全（事实表见
    /// GateStrengthSettingsViewData.swift 文件头），View 只负责排版。
    func gateStrengthViewData() -> GateStrengthSettingsViewData {
        let settings = env.settingsRepo.load()
        let options = GateStrength.allCases.map { strength -> GateOptionViewData in
            switch strength {
            case .gentle:
                return GateOptionViewData(
                    id: strength.rawValue,
                    title: "轻柔",
                    subtitle: "只问一句",
                    durationText: "约 5 秒",
                    details: [
                        "写一句你要做什么",
                        "不呼吸、不倒计时",
                        "适合已经很稳的时候"
                    ]
                )
            case .standard:
                return GateOptionViewData(
                    id: strength.rawValue,
                    title: "标准",
                    subtitle: "呼吸 + 提问",
                    durationText: "约 20 秒",
                    details: [
                        "6 秒呼吸引导，跟着圆放大缩小",
                        "写一句你要做什么",
                        "写完就能开始，不额外等待"
                    ]
                )
            case .deep:
                return GateOptionViewData(
                    id: strength.rawValue,
                    title: "深度",
                    subtitle: "呼吸 + 提问 + 倒计时",
                    durationText: "约 40 秒",
                    details: [
                        "6 秒呼吸引导",
                        "必须写目的，空着不能继续",
                        "最后 10 秒倒计时，中途不能跳过"
                    ]
                )
            }
        }
        return GateStrengthSettingsViewData(
            options: options,
            selectedID: settings.gateStrength.rawValue
        )
    }

    /// 兑换规则子页。今日进度读 `ledgerRepo.index()`（O(1)，架构 §3.2 口径）。
    func earnRuleViewData() -> EarnRuleSettingsViewData {
        let settings = env.settingsRepo.load()
        let todayKey = env.clock.dateKey(for: env.clock.now)
        let earnedByReason = (try? env.ledgerRepo.index())?.earnedByReasonOnDay[todayKey] ?? [:]
        let earnedTotal = earnedByReason.values.reduce(0, +)

        let rows = EarnSource.allCases.map { source -> EarnRuleRowViewData in
            let rule = settings.rule(for: source)
            let earned = earnedByReason[source.ledgerReason.rawValue] ?? 0
            let isCapped = earned >= rule.dailyCap

            return EarnRuleRowViewData(
                id: source.rawValue,
                title: source.displayName,
                iconName: Self.ruleIcon(source),
                isEnabled: rule.enabled,
                rateTitle: source == .study ? "每完成一次" : "兑换比例",
                rateText: Self.rateText(for: rule),
                rateHintText: Self.rateHintText(for: rule),
                capTitle: "每日上限",
                capText: "\(rule.dailyCap) 分钟",
                capHintText: Self.capHintText(for: rule),
                todayText: rule.enabled ? "今日 \(earned) / \(rule.dailyCap) 分钟" : "已关闭",
                isCapReached: isCapped
            )
        }

        return EarnRuleSettingsViewData(
            rows: rows,
            todaySummaryText: "今天已赚 \(earnedTotal) 分钟额度"
        )
    }

    /// 别名子页。⚠️ `Paths.aliasFile` 的存储层（AliasRepository）本轮尚未实现，
    /// 这里如实给空态；子页的读写命令接上之前不会有任何写入发生（见回传说明）。
    func aliasViewData() -> AliasSettingsViewData {
        AliasSettingsViewData(isEmpty: true)
    }

    // MARK: - 私有：组装主屏分组

    private func appsGroup(settings: Settings) -> SettingsGroupViewData {
        SettingsGroupViewData(
            id: "apps",
            title: "目标应用",
            rows: [
                SettingsRowViewData(
                    id: SettingsRowID.manageApps,
                    title: "管理的应用",
                    valueText: "未选择"
                ),
                SettingsRowViewData(
                    id: SettingsRowID.aliases,
                    title: "应用别名",
                    subtitle: "只在这台设备上使用，不同步"
                )
            ]
        )
    }

    private func earnGroup(settings: Settings) -> SettingsGroupViewData {
        let ruleRows = EarnSource.allCases.map { source -> SettingsRowViewData in
            let rule = settings.rule(for: source)
            let rowID: String
            switch source {
            case .step: rowID = SettingsRowID.ruleStep
            case .exercise: rowID = SettingsRowID.ruleExercise
            case .mindful: rowID = SettingsRowID.ruleMindful
            case .study: rowID = SettingsRowID.ruleStudy
            }
            return SettingsRowViewData(
                id: rowID,
                title: "\(source.displayName)兑换",
                valueText: Self.rateText(for: rule)
            )
        }

        var rows: [SettingsRowViewData] = [
            SettingsRowViewData(
                id: SettingsRowID.baseDailyMinutes,
                title: "每日基础额度",
                valueText: "\(settings.baseDailyMinutes) 分钟"
            )
        ]
        rows.append(contentsOf: ruleRows)
        rows.append(
            SettingsRowViewData(
                id: SettingsRowID.carryOverCap,
                title: "结转上限",
                valueText: "\(settings.carryOverCap) 分钟"
            )
        )

        return SettingsGroupViewData(
            id: "earn",
            title: "赚取规则",
            footerText: "兑换按当天累计计算，跨天不累计。",
            rows: rows
        )
    }

    private func experienceGroup(settings: Settings) -> SettingsGroupViewData {
        // 健康同步开关：设备不支持 HealthKit 时整行禁用（可选项被拒不许冒泡成「功能坏了」，
        // 但连可点都不该点——点了也永远同步不到数据）。
        let healthAvailable = env.health.isAvailable
        return SettingsGroupViewData(
            id: "experience",
            title: "体验",
            footerText: "定时检查能让屏蔽更准，但会增加耗电。",
            rows: [
                SettingsRowViewData(
                    id: SettingsRowID.gateStrength,
                    title: "中断强度",
                    valueText: settings.gateStrength.displayName
                ),
                SettingsRowViewData(
                    id: SettingsRowID.heartbeat,
                    title: "立约期间定时检查",
                    subtitle: "每 15 分钟确认一次屏蔽仍然生效",
                    style: .toggle,
                    isOn: settings.heartbeatEnabled
                ),
                SettingsRowViewData(
                    id: SettingsRowID.healthSync,
                    title: "用健康数据赚额度",
                    subtitle: healthAvailable
                        ? "步数、运动与正念来自「健康」"
                        : "这台设备上健康数据不可用",
                    style: .toggle,
                    isOn: settings.healthSyncEnabled,
                    isEnabled: healthAvailable
                )
            ]
        )
    }

    private func privacyGroup(settings: Settings) -> SettingsGroupViewData {
        SettingsGroupViewData(
            id: "privacy",
            title: "隐私",
            footerText: "关闭后，屏蔽页只说明拦截原因，不显示你写下的目的。",
            rows: [
                SettingsRowViewData(
                    id: SettingsRowID.showPurposeOnShield,
                    title: "屏蔽页显示我的目的",
                    subtitle: "默认开启：让你看见自己为什么来这里",
                    style: .toggle,
                    isOn: settings.showPurposeOnShield
                ),
                SettingsRowViewData(
                    id: SettingsRowID.privacyNote,
                    title: "隐私说明"
                )
            ]
        )
    }

    private func dataGroup() -> SettingsGroupViewData {
        SettingsGroupViewData(
            id: "data",
            title: "数据",
            rows: [
                SettingsRowViewData(
                    id: SettingsRowID.exportBackup,
                    title: "导出备份",
                    style: .action
                ),
                SettingsRowViewData(
                    id: SettingsRowID.importBackup,
                    title: "导入备份",
                    style: .action
                ),
                SettingsRowViewData(
                    id: SettingsRowID.eraseAll,
                    title: "抹除全部数据",
                    style: .destructive,
                    confirmationText: "账本、立约记录与设置都会被清除，且无法恢复。健康数据不受影响。"
                )
            ]
        )
    }

    // MARK: - 私有：写路径

    /// 唯一的写入口：读 → 改 → save() → refresh()。save 失败只留文案，不 crash。
    private func update(_ mutate: (inout Settings) -> Void) {
        var settings = env.settingsRepo.load()
        mutate(&settings)
        do {
            try env.settingsRepo.save(settings)
            saveErrorText = nil
        } catch {
            saveErrorText = Self.errorText(for: error)
            Log.app.error("设置保存失败：\(String(describing: error), privacy: .public)")
        }
        refresh()
    }

    /// 在 `settings.rules` 里替换某来源的规则；缺失时补一条再改（Settings.normalize 的口径是每来源恰好一条）。
    private static func replacingRule(
        of source: EarnSource,
        in settings: inout Settings,
        _ mutate: (inout EarnRule) -> Void
    ) {
        let fallback = Settings.defaultRule(for: source)
        if let index = settings.rules.firstIndex(where: { $0.source == source }) {
            var rule = settings.rules[index]
            mutate(&rule)
            settings.rules[index] = rule
        } else {
            var rule = fallback
            mutate(&rule)
            settings.rules.append(rule)
        }
    }

    private static func earnSource(forRuleRowID id: String) -> EarnSource? {
        switch id {
        case SettingsRowID.ruleStep: return .step
        case SettingsRowID.ruleExercise: return .exercise
        case SettingsRowID.ruleMindful: return .mindful
        case SettingsRowID.ruleStudy: return .study
        default: return nil
        }
    }

    private static func errorText(for error: Error) -> String {
        if let appError = error as? AppError {
            return appError.userMessage
        }
        return "操作没有完成，请稍后再试。"
    }

    // MARK: 文案与边界

    /// 与 EarnRule.summary 同口径，但主屏行只要比例半句（上限另有一行 / 子页里另有 capText）。
    private static func rateText(for rule: EarnRule) -> String {
        switch rule.source {
        case .step:
            let stepsPerMinute = rule.rate > 0 ? Int((1.0 / rule.rate).rounded()) : 0
            return "\(stepsPerMinute) 步 / 分钟"
        case .exercise, .mindful:
            return "1 分钟 = \(formatRate(rule.rate)) 分钟"
        case .study:
            return "一次 = \(formatRate(rule.rate)) 分钟"
        }
    }

    private static func rateHintText(for rule: EarnRule) -> String? {
        switch rule.source {
        case .step:
            let stepsPerMinute = rule.rate > 0 ? Int((1.0 / rule.rate).rounded()) : 0
            if stepsPerMinute <= 100 { return "已到最低" }
            if stepsPerMinute >= 5000 { return "已达最高" }
            return nil
        case .exercise, .mindful:
            if rule.rate <= 0.101 { return "已到最低" }
            if rule.rate >= 2.999 { return "已达最高" }
            return nil
        case .study:
            if Int(rule.rate.rounded()) <= 1 { return "已到最低" }
            if Int(rule.rate.rounded()) >= 30 { return "已达最高" }
            return nil
        }
    }

    private static func capHintText(for rule: EarnRule) -> String? {
        if rule.dailyCap <= 0 { return "已到最低" }
        if rule.dailyCap >= 120 { return "已达最高" }
        return nil
    }

    /// 与 EarnRule.formatRate 相同的显示规则（整数不带小数点，其余保留一位小数）
    private static func formatRate(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.1f", value)
    }

    private static func ruleIcon(_ source: EarnSource) -> String {
        switch source {
        case .step: return "figure.walk"
        case .exercise: return "figure.run"
        case .mindful: return "circle.dashed"
        case .study: return "book"
        }
    }

    /// 版本号 "Helpe 0.1.0 (1)"；取不到时给占位（Info.plist 缺字段不应让页面空着）
    private static func appVersionText() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Helpe \(short) (\(build))"
    }

    private static func clamp(_ value: Int, _ lower: Int, _ upper: Int) -> Int {
        min(max(value, lower), upper)
    }

    private static func clampDouble(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}
