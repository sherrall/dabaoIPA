//
//  AppBootstrap.swift
//  Helpe（主 App target）
//
//  启动 / 回前台编排（架构 §2.5 的最后一行）。**顺序不可换**：
//
//    ⓪ PactService.settleClockJumpIfNeeded()  用户回拨系统时间 → 先关门 + 收敛 endAt
//      （必须排在最前：它是唯一「用户正在作弊」的判定，晚一步都可能在开着门的状态下多跑）
//    ① Reconciler.runIfNeeded()      幂等自愈（本进程是主 App → 内部走 runFull 档：
//                                    孤儿扣款、孤儿 Pact、state 不一致、索引重建，末尾自己闭合 INV-3）
//    ② DayCycle.ensureSettled()      日切（结转裁剪 → 发基础额度 → 归档）
//    ③ 状态机兜底（expireIfDue / activateIfDue）  前台 tick，补 Monitor 可能漏掉的转移
//    ④ assertShieldInvariant()       INV-3：门该闭必须闭（① 已内含一次，这里再跑一遍是幂等的：
//                                    ③ 的状态机转移可能刚把门打开/关上）
//    ⑤ consumePendingGate()          消费 ShieldAction 投进信箱的意图，交给正念门槛
//
//  每一步失败都**不阻断**后续步骤（fail-closed 优先），错误汇总进 report。
//

import Foundation

struct BootstrapReport {

    var reconciliation: ReconciliationReport?
    var settlement: DaySettlementReport?
    var shieldCorrected = false
    var pendingGate: PendingGate?
    var errors: [String] = []

    var hasWork: Bool {
        pendingGate != nil
            || shieldCorrected
            || (settlement != nil)
            || (reconciliation?.isClean == false)
    }
}

struct AppBootstrap {

    private let env: AppEnvironment

    init(env: AppEnvironment) {
        self.env = env
    }

    @discardableResult
    func run() -> BootstrapReport {
        var report = BootstrapReport()

        // ⓪ 时钟回拨：先关门（INV-4），再走常规流程
        do {
            try env.pacts.settleClockJumpIfNeeded()
        } catch {
            report.errors.append("时钟回拨处理失败：\(short(error))")
            Log.pact.error("Bootstrap 回拨处理失败：\(String(describing: error), privacy: .public)")
        }

        // ① 自愈
        do {
            report.reconciliation = try env.reconciler.runIfNeeded()
        } catch {
            report.errors.append("自愈失败：\(short(error))")
            Log.reconciler.error("Bootstrap 自愈失败：\(String(describing: error), privacy: .public)")
        }

        // ② 日切
        do {
            report.settlement = try env.dayCycle.ensureSettled()
        } catch {
            report.errors.append("日切失败：\(short(error))")
            Log.dayCycle.error("Bootstrap 日切失败：\(String(describing: error), privacy: .public)")
        }

        // ③ 状态机兜底（前台 tick）：先结算到期的，再激活该开始的
        do {
            try env.pacts.expireIfDue()
        } catch {
            report.errors.append("到期结算失败：\(short(error))")
        }
        do {
            try env.pacts.activateIfDue()
        } catch {
            report.errors.append("激活立约失败：\(short(error))")
        }
        do {
            try env.pacts.markRunningIfNeeded()
        } catch {
            report.errors.append("标记运行态失败：\(short(error))")
        }
        do {
            try env.pacts.settleToIdleIfNeeded()
        } catch {
            report.errors.append("回归 idle 失败：\(short(error))")
        }

        // ④ INV-3：门该闭必须闭（放在状态机之后，避免刚开就被关）
        do {
            report.shieldCorrected = try env.shieldOrchestrator.assertShieldInvariant()
        } catch {
            report.errors.append("屏蔽不变量纠正失败：\(short(error))")
            Log.shield.error("Bootstrap INV-3 失败：\(String(describing: error), privacy: .public)")
        }

        // ④b noPact 常闭门：选了受管应用、当前无约定、盾不在位 → 挂门（幂等：
        //     盾已在位或 phase 非 idle 时不动，INV-3 负责其余方向的一致性）。
        //     这是「打开受管 App 毫无反应」的根因修复——之前没有任何链路把盾挂上去。
        do {
            let state = env.runtime.snapshot()
            if !env.selectionRepo.isEmpty, state.phase == .idle, !state.shield.isActive {
                try env.shieldOrchestrator.applyShield(reason: .noPact, pact: nil, detail: "bootstrap.noPact")
                Log.shield.notice("noPact 门已挂上（受管应用非空、无进行中约定）")
            }
        } catch {
            report.errors.append("noPact 门挂载失败：\(short(error))")
            Log.shield.error("noPact 门挂载失败：\(String(describing: error), privacy: .public)")
        }

        // ⑤ 消费门控意图（10 分钟过期）
        report.pendingGate = env.pacts.consumePendingGate()

        if !report.errors.isEmpty {
            Log.app.error("Bootstrap 完成但有 \(report.errors.count, privacy: .public) 个错误")
        }
        return report
    }

    private func short(_ error: Error) -> String {
        String("\(error)".prefix(80))
    }
}
