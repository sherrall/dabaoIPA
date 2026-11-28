//
//  OnboardingHost.swift
//  Helpe（主 App target）
//
//  引导流程的接线壳（三阶段）：
//  ① intro   —— OnboardingView 三页产品叙事；
//  ② authorize —— AuthorizationStepView：**这里发起系统授权面板**
//     （屏幕使用时间 = AuthorizationCenter.requestAuthorization；
//      健康 = HKHealthStore.requestAuthorization）。用户反馈的
//      「打开没有授权过程 / 健康 App 里没有入口」根因就是这一步没接线；
//  ③ pickTargets —— TargetPickerView + FamilyActivityPickerSheet 选目标应用，
//     选择落 App Group（selectionRepo）。
//
//  全部复用既有 View（纯 ViewData + 命令闭包），Host 只做阶段流转与真实状态组装。
//

import SwiftUI
import FamilyControls

struct OnboardingHost: View {

    let authorization: AuthorizationService
    let selectionRepo: SelectionRepository
    /// 完成引导（写 onboardingCompleted 标记）
    let onComplete: () -> Void

    // MARK: 阶段

    private enum Step { case intro, authorize, pickTargets }
    @State private var step: Step = .intro

    // MARK: 授权阶段状态

    @State private var busyRowID: String?
    /// 授权页是否已自动发起过可选项授权（一次会话只自动弹一次，避免反复骚扰）
    @State private var didAutoRequestOptional = false

    // MARK: 选目标阶段状态

    @State private var isPicking = false
    @State private var selection = FamilyActivitySelection()

    // MARK: intro 数据（文案取自产品规格的叙事主线）

    @State private var flowData: OnboardingFlowData = OnboardingFlowData(
        pages: [
            OnboardingPageData(
                id: "page.record",
                eyebrow: "Helpe",
                title: "你的时间不是免费的",
                body: "刷 10 分钟，要先走 1000 步。额度只来自今天的身体与专注，不会凭空增加。",
                glyph: .coinAndArc
            ),
            OnboardingPageData(
                id: "page.pact",
                eyebrow: "立约",
                title: "先写清目的，再打开",
                body: "打开易沉迷的 App 之前，Helpe 会先请你呼吸几次、写下这次要做什么。",
                glyph: .concentricRings
            ),
            OnboardingPageData(
                id: "page.shield",
                eyebrow: "上盾",
                title: "额度用完，自动关门",
                body: "约定到期或额度耗尽，系统级的屏蔽会替你守住这条线。",
                glyph: .gatedCircle
            )
        ],
        currentIndex: 0,
        primaryTitle: "继续"
    )

    var body: some View {
        Group {
            switch step {
            case .intro:
                intro
            case .authorize:
                authorize
            case .pickTargets:
                pickTargets
            }
        }
        .background(HelpeColor.background.ignoresSafeArea())
        .onAppear {
            selection = (try? selectionRepo.load()) ?? FamilyActivitySelection()
        }
    }

    // MARK: ① 产品叙事

    private var intro: some View {
        OnboardingView(
            data: flowData,
            onNext: { advanceIntro() },
            onSkip: { step = .authorize },
            onFinish: { step = .authorize },
            onIndexChange: { flowData.currentIndex = $0 }
        )
    }

    private func advanceIntro() {
        if flowData.currentIndex < flowData.pages.count - 1 {
            flowData.currentIndex += 1
        } else {
            step = .authorize
        }
    }

    // MARK: ② 授权（关键：真正发起系统弹窗）

    private var authorize: some View {
        AuthorizationStepView(
            data: makeAuthData(),
            onRowTap: { id in
                guard busyRowID == nil else { return }
                busyRowID = id
                Task {
                    await authorization.request(id)
                    busyRowID = nil
                }
            },
            onOpenSystemSettings: { openSystemSettings() },
            onContinue: { step = .pickTargets },
            onRetry: {}
        )
        // v1.0.2：进授权页**自动发起**健康与通知授权（用户点过屏幕时间后，
        // 不该再要求他手动逐行点「稍后」旁边的按钮——对标其它屏幕时间 App
        // 「打开就有授权过程」的体验）。屏幕时间保持手动：它是必需项，
        // 弹窗前用户应该先读到那一行的解释。
        // 复用 busyRowID 触发重绘：AuthorizationService 不是 Observable，
        // 状态变化必须靠 @State 变化带动 body 重新读取。
        .onAppear {
            guard !didAutoRequestOptional else { return }
            didAutoRequestOptional = true
            busyRowID = AuthorizationRowID.health
            Task {
                await authorization.request(AuthorizationRowID.health)
                busyRowID = AuthorizationRowID.notifications
                await authorization.request(AuthorizationRowID.notifications)
                busyRowID = nil
            }
        }
    }

    /// 真实授权状态 → 授权页 ViewData（每次渲染现组，状态源在 AuthorizationService）
    private func makeAuthData() -> AuthorizationStepViewData {
        func row(
            _ id: String, title: String, reason: String, icon: String,
            required: Bool
        ) -> AuthorizationRowViewData {
            let state = authorization.status(for: id)
            let statusText: String
            let deniedNote: String?
            if state.isGranted {
                statusText = "已开启"
                deniedNote = nil
            } else if state.isDenied {
                if required {
                    statusText = "去系统设置"
                    deniedNote = nil
                } else {
                    statusText = "已拒绝"
                    deniedNote = authorization.degradationNote(for: id)
                }
            } else {
                // notRequested：必需项催「去授权」，可选项给退路
                statusText = required ? "去授权" : "稍后"
                deniedNote = nil
            }
            return AuthorizationRowViewData(
                id: id,
                title: title,
                reason: reason,
                iconName: icon,
                state: state,
                statusText: statusText,
                isRequired: required,
                isBusy: busyRowID == id,
                deniedNote: deniedNote
            )
        }

        // 必需项被拒 → 底部横幅给补救路径
        let screenTimeState = authorization.status(for: AuthorizationRowID.screenTime)

        return AuthorizationStepViewData(
            title: "两项授权",
            body: "屏幕使用时间让 Helpe 能守住门；健康数据决定你今天能赚多少额度。",
            requiredRows: [
                row(
                    AuthorizationRowID.screenTime,
                    title: "屏幕使用时间",
                    reason: "只有它能替你关上那几个 App",
                    icon: "hourglass",
                    required: true
                )
            ],
            requiredNoteText: "授权数据只留在你的设备上，Helpe 不联网。",
            deniedTitle: "屏幕使用时间没有开启",
            deniedNoteText: screenTimeState.isDenied
                ? "没有它，屏蔽完全失效。可以到「系统设置 → 屏幕 使用时间 → App 与网站活动」重新打开，然后回到这里。"
                : nil,
            optionalRows: [
                row(
                    AuthorizationRowID.health,
                    title: "健康",
                    reason: "步数、运动与正念兑换额度",
                    icon: "heart.fill",
                    required: false
                ),
                row(
                    AuthorizationRowID.notifications,
                    title: "通知",
                    reason: "约定到期时提醒你",
                    icon: "bell.fill",
                    required: false
                )
            ],
            primaryTitle: screenTimeState.isDenied ? "仍要继续（屏蔽会失效）" : "继续",
            canContinue: true
        )
    }

    // MARK: ③ 选目标应用

    private var pickTargets: some View {
        TargetPickerView(
            data: makePickData(),
            onPickTapped: { isPicking = true },
            onGoAuthorize: { step = .authorize },
            onNext: { finish() },
            onRetry: {}
        )
        .sheet(isPresented: $isPicking) {
            FamilyActivityPickerSheet(
                selection: $selection,
                onComplete: { picked in
                    selection = picked
                    try? selectionRepo.save(picked)
                },
                onCancel: {}
            )
        }
    }

    private func makePickData() -> TargetPickerViewData {
        let count = selection.applicationTokens.count
            + selection.categoryTokens.count
            + selection.webDomainTokens.count
        let isEmpty = selection.applicationTokens.isEmpty
            && selection.categoryTokens.isEmpty
            && selection.webDomainTokens.isEmpty
        return TargetPickerViewData(
            title: "要守住哪些 App？",
            body: "选好的应用会进入「立约 + 正念门槛」的管辖。之后随时可以在设置里改。",
            // 种类与 App 都算「一项」——用户只勾了应用种类时之前显示 0 个（v1.0.2 修复）
            selectionCountText: isEmpty ? "还没选择" : "已选 \(count) 项",
            badges: [],
            isSelectionEmpty: isEmpty,
            pickButtonTitle: isEmpty ? "选择应用" : "重新选择"
        )
    }

    private func finish() {
        onComplete()
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Preview

struct OnboardingHost_Previews: PreviewProvider {
    static var previews: some View {
        OnboardingHost(
            authorization: AuthorizationService(),
            selectionRepo: AppEnvironment.preview().selectionRepo,
            onComplete: {}
        )
    }
}
