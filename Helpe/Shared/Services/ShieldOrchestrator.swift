//
//  ShieldOrchestrator.swift
//  Shared/Services
//
//  屏蔽的「开关」与文案预渲染的**唯一入口**。所有上盾/清盾都必须走这里，
//  因为它承担了两件别处不该承担的职责：
//
//  1. **INV-2 先闭后开**：清盾之前必须先确认「已有会自动重新上盾的机制存在」
//     （评估窗 M1/M2 或心跳窗 M4）。顺序颠倒 = 永久漏屏蔽。
//  2. **文案预渲染**：ShieldConfig 扩展只读 `state.shield`，不 decode 账本、不做计算，
//     所以 4 态文案必须在主 App / Monitor 侧写进 state.json（视觉方案 §8）。
//

import Foundation
import FamilyControls

final class ShieldOrchestrator {

    private let storage: FileStoring
    private let runtime: RuntimeStateRepository
    private let shield: ShieldControlling
    private let scheduling: PactScheduling
    private let selection: SelectionRepository
    private let settings: SettingsRepository
    private let events: EventsRepository
    private let clock: ClockProviding

    init(
        storage: FileStoring,
        runtime: RuntimeStateRepository,
        shield: ShieldControlling,
        scheduling: PactScheduling,
        selection: SelectionRepository,
        settings: SettingsRepository,
        events: EventsRepository,
        clock: ClockProviding
    ) {
        self.storage = storage
        self.runtime = runtime
        self.shield = shield
        self.scheduling = scheduling
        self.selection = selection
        self.settings = settings
        self.events = events
        self.clock = clock
    }

    // MARK: - 上盾（fail-closed）

    /// ⚠️ INV-4：**第一个动作必须是关门**。
    /// 先 `shield.applyShield` 把门关上，再写 `state.shield` 快照。
    /// 顺序颠倒的话，写快照失败（锁超时 / 磁盘满 / 进程被杀）就会留下「门开着且没人知道」——
    /// 而快照写失败只是文案旧一版，下一轮 `applyShield` 会重写。
    @discardableResult
    func applyShield(reason: ShieldReason, pact: ActivePactSnapshot?, detail: String = "") throws -> ShieldSnapshot {
        let snapshot = makeSnapshot(
            reason: reason,
            purpose: pact?.purpose,
            remainingText: pact.flatMap { Self.remainingText(for: $0, now: clock.now) },
            isActive: true,
            now: clock.now
        )

        // 1. 先关门
        let scope = (try? selection.load()) ?? FamilyActivitySelection()
        do {
            try shield.applyShield(selection: scope)
        } catch let error as AppError {
            // 空 selection 是「配置还没做完」，不是系统错误：记事件但不把它当致命错误
            if case .pact(.emptySelection) = error {
                record(.shieldInvariantCorrected, detail: "上盾失败：selection 为空")
                throw error
            }
            record(.shieldInvariantCorrected, detail: "上盾失败：\(detail)")
            throw AppError.platform(.shieldApplyFailed(underlying: "\(error)"))
        } catch {
            record(.shieldInvariantCorrected, detail: "上盾失败：\(dataMask(error))")
            throw AppError.platform(.shieldApplyFailed(underlying: "\(error)"))
        }

        // 2. 再写文案快照（失败只影响文案新旧，不影响「门是否关着」）
        do {
            try runtime.mutate { state in
                state.shield = snapshot
            }
        } catch {
            record(.shieldInvariantCorrected, detail: "门已关但快照写入失败：\(dataMask(error))")
        }
        return snapshot
    }

    // MARK: - 开门（INV-2 的唯一实现点）

    /// ⚠️ 顺序不可换：**排窗 → 心跳 → 清盾**。
    /// 任一步在清盾之前失败，都保持门关闭并抛错（宁可提前关门，不可开门后无回收机制）。
    @discardableResult
    func openGate(pact: ActivePactSnapshot) throws -> SchedulingPrecision {
        // 1. 先确保「自动重新上盾」的机制（M1→M2 评估窗）。失败即抛，盾保持不动。
        let precision: SchedulingPrecision
        do {
            precision = try scheduling.scheduleEnd(for: pact.asPact)
        } catch let error as AppError {
            record(.schedulingDegraded, detail: "开门前排窗失败：\(dataMask(error))")
            throw error
        } catch {
            record(.schedulingDegraded, detail: "开门前排窗失败：\(dataMask(error))")
            throw AppError.scheduling(error)
        }

        // 2. 心跳窗（M4）失败不致命：已有评估窗兜底，但必须记事件（不静默）
        let settingsValue = settings.load()
        if settingsValue.heartbeatEnabled {
            do {
                try scheduling.startHeartbeat(pactID: pact.id, everyMinutes: 15)
            } catch {
                record(.schedulingDegraded, detail: "心跳窗注册失败：\(dataMask(error))")
            }
        }

        // 3. 预渲染「约定结束」文案，供到期/提前结束后 ShieldConfig 立刻可读
        // 门已开 → 快照标记为「未屏蔽」，只保留下次关闭时可复用的文案
        let snapshot = makeSnapshot(
            reason: .pactEnded,
            purpose: pact.purpose,
            remainingText: nil,
            isActive: false,
            now: clock.now
        )
        try runtime.mutate { state in
            state.shield = snapshot
        }

        // 4. 最后才清盾
        do {
            try shield.removeShield()
        } catch {
            record(.shieldInvariantCorrected, detail: "清盾失败：\(dataMask(error))")
            throw AppError.platform(.shieldApplyFailed(underlying: "\(error)"))
        }

        return precision
    }

    // MARK: - INV-3 断言与纠正

    /// 门该闭就必须闭（fail-closed）。返回 true 表示本次做了纠正。
    @discardableResult
    func assertShieldInvariant() throws -> Bool {
        let state = runtime.snapshot()
        let shouldBeOpen = state.phase.gateShouldBeOpen && state.activePact != nil
        let isActive = shield.isShieldActive

        if !shouldBeOpen && !isActive {
            // 该闭却开着 → 立即上盾（这是「漏屏蔽」的唯一补救入口，App 每次前台都跑）
            let reason: ShieldReason
            switch state.phase {
            case .settled, .ended, .expired:
                reason = .pactEnded
            case .idle, .gatePending, .scheduled, .active, .running:
                reason = .noPact
            }
            do {
                _ = try applyShield(reason: reason, pact: state.activePact, detail: "invariant")
            } catch let error as AppError {
                if case .pact(.emptySelection) = error {
                    Log.shield.error("INV-3 纠正失败：尚未选择目标应用")
                    return false
                }
                throw error
            }
            record(.shieldInvariantCorrected, detail: "phase=\(state.phase.rawValue) 但门是开的 → 已闭")
            Log.shield.notice("INV-3 纠正：门已关闭（phase=\(state.phase.rawValue, privacy: .public)）")
            return true
        }

        if shouldBeOpen && isActive, let active = state.activePact {
            // 不该开却关着：用户已付费（扣款）却进不去 → 走一次完整的 openGate（内部保证先排窗）
            do {
                _ = try openGate(pact: active)
                record(.shieldInvariantCorrected, detail: "phase=\(state.phase.rawValue) 门却关着 → 已开")
                return true
            } catch {
                // 排窗失败 → 保持关闭（fail-closed），只记日志
                Log.shield.error("INV-3 纠正（开门）失败：\(self.dataMask(error), privacy: .public)")
                return false
            }
        }

        return false
    }

    // MARK: - 预渲染（不值门，只更新文案）

    @discardableResult
    func refreshSnapshot(
        reason: ShieldReason,
        purpose: String?,
        remainingText: String? = nil,
        isActive: Bool = true
    ) throws -> ShieldSnapshot {
        let snapshot = makeSnapshot(
            reason: reason,
            purpose: purpose,
            remainingText: remainingText,
            isActive: isActive,
            now: clock.now
        )
        try runtime.mutate { state in
            state.shield = snapshot
        }
        return snapshot
    }

    // MARK: - T10 抹除

    /// ⚠️ 顺序不可换：先停监控 → 再清盾 → 数据由调用方最后删。
    func clearAll() throws {
        try? scheduling.cancelAll()
        try shield.clearAllSettings()
    }

    // MARK: 私有

    /// 预渲染入口（唯一把 `ShieldCopy` + 双套调色板组装成快照的地方）。
    /// 颜色**不**在这里决定外观：双套调色板都写进快照，由扩展在渲染瞬间按 trait 选（ShieldTheme 的设计）。
    private func makeSnapshot(
        reason: ShieldReason,
        purpose: String?,
        remainingText: String?,
        isActive: Bool,
        now: Date
    ) -> ShieldSnapshot {
        let showsPurpose = settings.load().showPurposeOnShield
        let copy = ShieldCopy.make(
            for: reason,
            purpose: purpose,
            remainingText: remainingText,
            showsPurpose: showsPurpose
        )
        return ShieldSnapshot(
            isActive: isActive,
            reason: reason,
            dark: ShieldTheme.dark,
            light: ShieldTheme.light,
            copy: copy,
            remainingText: remainingText,
            renderedAt: now
        )
    }

    /// 剩余时间文本（扩展侧永不做时间计算，架构 §2.5）
    static func remainingText(for pact: ActivePactSnapshot, now: Date) -> String? {
        let seconds = pact.remainingSeconds(now: now)
        guard seconds > 0 else { return nil }
        let minutes = Int((Double(seconds) / 60.0).rounded(.up))
        return "\(minutes) 分钟"
    }

    private func record(_ kind: HelpeEvent.Kind, detail: String) {
        do {
            try events.append(
                HelpeEvent(
                    kind: kind,
                    logicalDay: clock.dateKey(for: clock.now),
                    createdAt: clock.now,
                    detail: String(detail.prefix(140))
                )
            )
        } catch {
            Log.shield.fault("事件写入失败：\(String(describing: error), privacy: .public)")
        }
    }

    /// 只用于事件 detail，避免把 NSError 的长串写进审计日志
    private func dataMask(_ error: Error) -> String {
        let text = "\(error)"
        return String(text.prefix(100))
    }
}

// MARK: - 快照 → Pact 的轻量转换（排窗需要完整 Pact）

extension ActivePactSnapshot {
    /// 用快照重建 Pact（排窗只需要几个时间/标识字段；其余保持默认，不参与判定）
    var asPact: Pact {
        Pact(
            id: id,
            purpose: purpose,
            plannedMinutes: plannedMinutes,
            startAt: startAt,
            endAt: endAt,
            status: status,
            createdAt: startAt,
            usedSeconds: usedSecondsAtSettle
        )
    }
}
