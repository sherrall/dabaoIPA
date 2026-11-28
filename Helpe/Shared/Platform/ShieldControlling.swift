//
//  ShieldControlling.swift
//  Shared/Platform
//
//  屏蔽下发（ManagedSettings）。**这是全项目唯一允许出现 `ManagedSettings` 的文件之一**
//  （另一个是 ShieldOrchestrator 的调用方，不直接 import）。
//
//  两条铁律（架构 §2.1）：
//  1. `isShieldActive` **直接读系统** `store.shield.applications`，绝不读本地缓存 ——
//     ManagedSettingsStore 是系统级持久化的跨进程真相；
//  2. 命名 store（`"helpe"`）而不是默认 store，避免与其它 App 的设置互相污染，
//     也让「清除全部设置」的作用域只覆盖我们自己。
//

import Foundation
import ManagedSettings
import FamilyControls

// MARK: - 协议（架构 §7）

protocol ShieldControlling: AnyObject {
    /// 直接问系统（跨进程真相），不读本地缓存
    var isShieldActive: Bool { get }
    func applyShield(selection: FamilyActivitySelection) throws
    func removeShield() throws
    func clearAllSettings() throws
}

// MARK: - 实现

final class ManagedSettingsShieldController: ShieldControlling {

    /// 命名 store：本 App 独有
    static let storeName = ManagedSettingsStore.Name("helpe")

    private let store: ManagedSettingsStore

    init(storeName: String = ManagedSettingsShieldController.storeName.rawValue) {
        self.store = ManagedSettingsStore(named: ManagedSettingsStore.Name(storeName))
    }

    var isShieldActive: Bool {
        if let applications = store.shield.applications, !applications.isEmpty {
            return true
        }
        if let categories = store.shield.applicationCategories {
            switch categories {
            case .all:
                return true
            case .specific(let included, let excluded):
                return !included.isEmpty || !excluded.isEmpty
            @unknown default:
                // 未知策略一律当作「未屏蔽」：这样会再下发一次（幂等），不会漏屏蔽
                return false
            }
        }
        if let webDomains = store.shield.webDomains, !webDomains.isEmpty {
            return true
        }
        return false
    }

    func applyShield(selection: FamilyActivitySelection) throws {
        guard !selection.applicationTokens.isEmpty
            || !selection.categoryTokens.isEmpty
            || !selection.webDomainTokens.isEmpty else {
            throw AppError.pact(.emptySelection)
        }

        store.shield.applications = selection.applicationTokens
        if selection.categoryTokens.isEmpty {
            store.shield.applicationCategories = nil
        } else {
            store.shield.applicationCategories = .specific(selection.categoryTokens, except: [])
        }
        store.shield.webDomains = selection.webDomainTokens
        Log.shield.notice("已上盾：应用 \(selection.applicationTokens.count, privacy: .public) 个 / 分类 \(selection.categoryTokens.count, privacy: .public) 个")
    }

    func removeShield() throws {
        store.shield.applications = nil
        store.shield.applicationCategories = nil
        store.shield.webDomains = nil
        Log.shield.notice("已清盾（门已开）")
    }

    func clearAllSettings() throws {
        store.clearAllSettings()
        Log.shield.notice("已清除 Helpe 的全部 ManagedSettings 设置")
    }
}

// MARK: - 预览 / 测试用（内存态）

final class InMemoryShieldController: ShieldControlling {

    private(set) var applyCount = 0
    private(set) var removeCount = 0
    private(set) var clearCount = 0
    private var active = false

    var isShieldActive: Bool { active }

    func applyShield(selection: FamilyActivitySelection) throws {
        applyCount += 1
        active = true
    }

    func removeShield() throws {
        removeCount += 1
        active = false
    }

    func clearAllSettings() throws {
        clearCount += 1
        active = false
    }

    /// 测试用：模拟「系统侧已屏蔽但本地不知道」
    func forceActive(_ value: Bool) {
        active = value
    }
}
