//
//  FamilyActivityPickerSheet.swift
//  Helpe/UI（主 App target）
//
//  系统 `FamilyActivityPicker` 的 sheet 包装（唯一入口）。
//
//  两个硬约束（架构 §2.6 / 设计稿 Onboarding 章节）：
//  1. **未授权时不呈现选择器**：系统对未授权的 `FamilyActivityPicker` 不响应也不报错，
//     用户会以为按钮坏了。所以这个包装自己持有授权判定——未授权时显示引导，不显示选择器；
//  2. **「完成」按钮只在选择非空时可用**：空选择会把屏蔽范围清空，
//     这是一个破坏性操作，必须让用户显式确认而不是误触。
//
//  拿到的 `FamilyActivitySelection` 由调用方落库（`SelectionRepository`）并写别名映射——
//  Apple 不提供应用名与图标，别名由用户自己起（F6 复盘可读性的前提）。
//

import SwiftUI
import FamilyControls

struct FamilyActivityPickerSheet: View {

    /// 调用方持有的选择（打开时回填草稿，完成时回传）
    @Binding var selection: FamilyActivitySelection
    /// 完成回调（仅在用户点「完成」且选择非空时触发）
    var onComplete: (FamilyActivitySelection) -> Void
    var onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = FamilyActivitySelection()
    @State private var didLoadDraft = false

    var body: some View {
        NavigationStack {
            Group {
                if isAuthorized {
                    pickerContent
                } else {
                    unauthorizedFallback
                }
            }
            .navigationTitle("选择要屏蔽的应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        onCancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        selection = draft
                        onComplete(draft)
                        dismiss()
                    }
                    // 空选择（三类 token 全空）才会清空屏蔽范围，才是破坏性操作。
                    // ⚠️ 不能只看 applicationTokens：用户可能只勾了整个应用种类
                    //    （categoryTokens）——那也是合法的管辖范围（v1.0.2 修复：
                    //    之前只选种类时「完成」置灰，选择永远存不了，「继续」跟着死）。
                    .disabled(
                        draft.applicationTokens.isEmpty &&
                        draft.categoryTokens.isEmpty &&
                        draft.webDomainTokens.isEmpty
                    )
                }
            }
        }
        .onAppear {
            // 草稿只回填一次：用户在 sheet 里改主意再重开时，以最近一次确认为准
            guard !didLoadDraft else { return }
            draft = selection
            didLoadDraft = true
        }
    }

    // MARK: 选择器本体

    private var pickerContent: some View {
        FamilyActivityPicker(selection: $draft)
            .padding(.horizontal, HelpeSpacing.s4)
            .background(HelpeColor.background.ignoresSafeArea())
    }

    // MARK: 未授权兜底

    /// 未授权时**绝不呈现选择器**（系统不响应，用户会以为按钮坏了）。
    /// 这里给一条明确的出路，而不是空白页。
    private var unauthorizedFallback: some View {
        VStack(spacing: HelpeSpacing.s5) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 44, weight: .light))
                .foregroundColor(HelpeColor.textTertiary)
                .padding(.top, HelpeSpacing.s8)

            Text("需要屏幕使用时间权限")
                .font(HelpeFont.headline)
                .foregroundColor(HelpeColor.textPrimary)

            Text("在系统设置里允许 Helpe 使用「屏幕使用时间」后，回来继续选择应用。")
                .font(HelpeFont.callout)
                .foregroundColor(HelpeColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, HelpeSpacing.s6)

            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(HelpeColor.background.ignoresSafeArea())
    }

    // MARK: 授权判定

    /// `AuthorizationCenter` 的状态直接读——sheet 是临时模态，不值得为它挂一个
    /// 完整的观察者；调用方在打开 sheet 前也应已用 `AuthorizationService` 做过守卫。
    private var isAuthorized: Bool {
        AuthorizationCenter.shared.authorizationStatus == .approved
    }
}
