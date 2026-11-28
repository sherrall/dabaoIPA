//
//  PactWizardHost.swift
//  Helpe（主 App target）
//
//  立约向导的接线壳：持有本地 @State 的 PactWizardViewData，
//  把向导的四个命令回调接到 PactService（create → markRunningIfNeeded 前台兜底）。
//  视觉层 PactWizardView 保持纯展示（data + 命令闭包），不依赖任何服务。
//
//  说明：tokenData 本轮传 nil（Dashboard 入口不带目标应用令牌；
//  Shield 深链入口立约时才携带），不影响「先立约后专注」主流程。
//

import SwiftUI

struct PactWizardHost: View {

    let env: AppEnvironment
    /// 当前余额（分钟），决定向导的余额展示与可选项
    let balanceMinutes: Int
    /// 立约成功后的回调（关 sheet + 刷新 Dashboard）
    let onCreated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var data: PactWizardViewData

    init(env: AppEnvironment, balanceMinutes: Int, onCreated: @escaping () -> Void) {
        self.env = env
        self.balanceMinutes = balanceMinutes
        self.onCreated = onCreated
        _data = State(initialValue: PactWizardViewData(
            purposeText: "",
            balanceText: "\(balanceMinutes)"
        ))
    }

    var body: some View {
        PactWizardView(
            data: data,
            onPurposeChange: { data.purposeText = $0 },
            onMinutesChange: { data.selectedMinutes = $0 },
            onCustomMinutesTap: {},
            onStart: { minutes in
                createPact(minutes: minutes)
            },
            onCancel: { dismiss() }
        )
    }

    private func createPact(minutes: Int) {
        let purpose = data.purposeText
        do {
            _ = try env.pacts.create(purpose: purpose, minutes: minutes, tokenData: nil)
            // T4 前台兜底：创建后立即尝试进入 running（幂等，Monitor 仍负责后续兜底）
            try env.pacts.markRunningIfNeeded()
            dismiss()
            onCreated()
        } catch {
            // 立约失败（目的为空/额度不足/写盘失败）留在向导内，不静默吞错
            Log.app.error("立约失败：\(String(describing: error), privacy: .public)")
        }
    }
}

// MARK: - Preview

struct PactWizardHost_Previews: PreviewProvider {
    static var previews: some View {
        PactWizardHost(env: .preview(), balanceMinutes: 48, onCreated: {})
    }
}
