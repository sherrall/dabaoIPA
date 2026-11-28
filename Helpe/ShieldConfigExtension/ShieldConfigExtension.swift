//
//  ShieldConfigExtension.swift
//  ShieldConfigExtension（ShieldConfigurationDataSource）
//
//  预算（架构 §2.6 A）：**1 次逻辑读 / 最多 2 次物理 open / 0 次写。**
//  这条预算的真正用途是把 state.json 反向锁死在 16 KB 以内：
//  任何「往 state 里塞历史列表」的改动都会让预算失效，且不会有任何测试变红，
//  只在真机上表现为「shield 上屏慢半拍」。
//
//  验收（否认词表，命中即错——docs/01-architecture.md §2.6 D）：
//    ! grep -n "storage" ShieldConfigExtension/*.swift
//    ! grep -nE "withLock|writeData|\bremove\(|allEntries|rebuildIndex|verify\(|import SwiftUI" ShieldConfigExtension/*.swift
//    test "$(grep -c 'snapshot()' ShieldConfigExtension/*.swift)" -le 1
//  核心理由：文件里不许出现存储层标识符，等价于「只能经 Repository 的兜底读」——
//  `RuntimeStateRepository.snapshot()` 是 Shared 里唯一「永不抛错」的读入口。
//  仓库构造走 `JSONRuntimeStateRepository(groupID:clock:)`（§2.6 D 扩展专用构造），
//  存储层的参数标签因此不外泄到本文件。
//

import Foundation
import ManagedSettings
import ManagedSettingsUI
import UIKit

final class HelpeShieldConfigurationDataSource: ShieldConfigurationDataSource {

    /// 唯一的读入口。`snapshot()` 永不抛错：主文件坏读 .bak，双坏返回 `.initial`
    /// （其 shield 快照是 `ShieldSnapshot.inactive()`，即通用文案 + 门闭语义）。
    private let runtime = JSONRuntimeStateRepository(
        groupID: Paths.appGroupID,
        clock: SystemClock()
    )

    // MARK: - 四个 override 共用同一个 helper（snapshot() 只出现一次）

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding application: Application,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding webDomain: WebDomain,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration()
    }

    // MARK: - 唯一的实现路径

    /// ① 读快照（永不抛错）→ ② 一次纯函数解析 → ③ 立刻返回。
    /// `presentation(for:now:)` 之外不允许任何计算；
    /// 外观判断只有这一处，且由 Shared 的纯函数完成（深浅两套都能做 XCTest）。
    private func makeConfiguration() -> ShieldConfiguration {
        let snapshot = runtime.snapshot().shield
        let presentation = snapshot.presentation(
            for: UITraitCollection.current.userInterfaceStyle,
            now: Date()
        )
        let palette = presentation.palette

        return ShieldConfiguration(
            backgroundBlurStyle: .systemThinMaterial,
            backgroundColor: palette.background,
            // 系统 API 的 icon 是 UIImage?（title/subtitle/按钮才是 Label）：
            // copy.icon 写入时已过 ShieldIcon.sanitize 白名单，systemName 解析失败兜底默认图标
            icon: UIImage(systemName: presentation.copy.icon)
                ?? UIImage(systemName: ShieldTheme.iconSymbolName),
            title: ShieldConfiguration.Label(text: presentation.title, color: palette.title),
            subtitle: ShieldConfiguration.Label(text: presentation.subtitle, color: palette.subtitle),
            primaryButtonLabel: ShieldConfiguration.Label(
                text: presentation.primaryButtonLabel,
                color: palette.primaryButtonLabel
            ),
            primaryButtonBackgroundColor: palette.primaryButtonFill,
            secondaryButtonLabel: ShieldConfiguration.Label(
                text: presentation.secondaryButtonLabel,
                color: palette.secondaryButtonLabel
            )
        )
    }
}
