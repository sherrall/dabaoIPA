//
//  MonitorExtension.swift
//  MonitorExtension（DeviceActivityMonitor）
//
//  回调对应关系（架构 §2.5，活动名常量在 `HelpeActivityName`）：
//    helpe.daily.settle          → DayCycleService.ensureSettled()
//    helpe.pact.end.<id>         → PactService.expireIfDue()（内部首动作关门，INV-4）
//    helpe.heartbeat.<id>.<slot> → Reconciler.runIfNeeded()（本进程自动降级为 Light，见下）
//    helpe.usage.<id>            → PactService.markRunningIfNeeded()
//
//  🚨 档位纪律（审阅 C6 / N3）：Monitor 里只经 `runIfNeeded()` 触发自愈——
//  它在扩展进程里自动选档为 `runLight()`；`runFull()` 入口自带 appex 守卫会二次拦截。
//  Light 档不触碰全量流水（按月 decode 12 个分片，扩展唤醒预算扛不住，进去就被杀进程，
//  且无崩溃日志、无错误码）。验收命令（0 命中）：
//    grep -n "allEntries" MonitorExtension/*.swift
//    grep -n "rebuildIndex" MonitorExtension/*.swift
//
//  纪律：
//  1. 所有入口读状态一律走「永不抛错」的入口（`runtime.snapshot()` / Service 的兜底版本），
//     直接读文件抛错 = 这次系统唤醒什么都没做；
//  2. 禁止 async / await：扩展进程随时可能被杀，异步链一旦开头就回不来；
//  3. 每个回调整体 try? 吞错：Monitor 的职责是「尽力做一件事」，不是「报告失败」——
//     失败的重试由下一次心跳窗兜底（M4 心跳的唯一职责就是重跑自愈）。
//  4. 依赖装配用 `AppEnvironment.extensionContext()`（扩展专用最小路径，
//     无 HealthKit、无通知授权），不复用主 App 的 `.live()` 全量装配。
//

import Foundation
import DeviceActivity

final class HelpeDeviceActivityMonitor: DeviceActivityMonitor {

    /// 冷启动进程，装配一次即可。`extensionContext()` 是扩展专用最小装配（架构 §8）。
    private let env = AppEnvironment.extensionContext()

    // MARK: - intervalDidStart

    override func intervalDidStart(for activity: DeviceActivityName) {
        let raw = activity.rawValue
        switch true {
        case raw == HelpeActivityName.dailySettle:
            try? env.dayCycle.ensureSettled()

        case raw.hasPrefix(HelpeActivityName.endPrefix):
            // end 窗开始即尝试到期结算（幂等；exactTail 窗极短，start/end 几乎同时到达）
            try? env.pacts.expireIfDue()

        case raw.hasPrefix(HelpeActivityName.usagePrefix):
            try? env.pacts.markRunningIfNeeded()

        case raw.hasPrefix(HelpeActivityName.heartbeatPrefix):
            selfheal()

        default:
            break
        }
    }

    // MARK: - intervalDidEnd

    override func intervalDidEnd(for activity: DeviceActivityName) {
        let raw = activity.rawValue
        switch true {
        case raw.hasPrefix(HelpeActivityName.endPrefix):
            // ⚠️ INV-4：到期回收的第一动作必须是关门。`expireIfDue` 内部已按
            // 「上盾 → 退款 → 写 pacts → 清 state」实现，这里不得再插入任何前置逻辑。
            try? env.pacts.expireIfDue()

        case raw == HelpeActivityName.dailySettle:
            // start 未触发（进程被杀/设备关机）时的兜底：日切在 end 窗也要跑一次（幂等）
            try? env.dayCycle.ensureSettled()

        case raw.hasPrefix(HelpeActivityName.heartbeatPrefix):
            selfheal()

        default:
            break
        }
    }

    // MARK: - eventDidReachThreshold

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name,
                                         activity: DeviceActivityName) {
        // 使用量事件 → active 约定进入 running（幂等）
        try? env.pacts.markRunningIfNeeded()
    }

    // MARK: - 警告回调（故意空实现，架构 §2.6 定稿）

    /// 系统在警告期开始时回调。Helpe 不使用「即将结束」警告：提前上盾会造成
    /// 「门提前关、约定还在跑」的反直觉体验，而延迟上盾由心跳窗兜底。
    /// **保留空实现 + 注释，不要在这里加逻辑**——否则等于绕过了排窗设计。
    override func intervalWillStartWarning(for activity: DeviceActivityName) {
        // 故意为空
    }

    /// 同上：结束前的警告窗同样不使用。
    override func intervalWillEndWarning(for activity: DeviceActivityName) {
        // 故意为空
    }

    // MARK: - 私有

    /// 心跳窗的自愈入口：`runIfNeeded()` 在扩展进程里自动选档为 Light
    /// （只做门不变量纠正 + 孤儿 pact 结转，读 state/pacts 两个小文件）。
    /// 失败不报错——下一次心跳窗会再跑（幂等设计，重试是调度器的职责）。
    private func selfheal() {
        _ = try? env.reconciler.runIfNeeded()
    }
}
