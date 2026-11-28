//
//  SettingsRepository.swift
//  Shared/Repositories
//
//  `settings.json` 读写。缺字段用默认值补齐（容错解码在 `Settings.init(from:)` 里）。
//
//  ⚠️ `load()` **没有抛出路径**（第 1 批审阅建议 2）：
//  设置是纯配置，没有「必须失败」的理由；而它被 4 个进程的每个 Service 读取，
//  一旦 `settings.json` 损坏就让所有调用点失败，代价远大于「回退默认值」。
//  去掉 `throws` 还有个副作用收益：`Settings` 不可能成为任何事务的失败原因。
//

import Foundation

protocol SettingsRepository: AnyObject {
    /// 永不抛错：损坏 / 缺失一律回退 `Settings.defaults`
    func load() -> Settings
    func save(_ settings: Settings) throws
}

final class JSONSettingsRepository: SettingsRepository {

    private let storage: FileStoring

    init(storage: FileStoring) {
        self.storage = storage
    }

    func load() -> Settings {
        do {
            if let settings = try storage.read(Settings.self, Paths.settingsFile) {
                return settings
            }
        } catch {
            // 主文件与 .bak 都解不出：回退默认值，**不覆盖**磁盘（保住 .bak 供人工/导出排查）
            Log.storage.error("settings.json 解码失败，回退默认设置：\(String(describing: error), privacy: .public)")
            return .defaults
        }
        // 首次运行：落一份默认值，避免后续每次都要走「无文件」分支
        let defaults = Settings.defaults
        try? storage.write(defaults, to: Paths.settingsFile)
        return defaults
    }

    func save(_ settings: Settings) throws {
        // 统一使用 state 大锁：设置与立约/账本写事务不会交叉覆盖（见 RuntimeStateRepository 文件头说明）
        try storage.withLock(.state) {
            try storage.write(settings, to: Paths.settingsFile)
        }
    }
}

// MARK: - 只读 / 空实现

/// 仅供单测与 Preview 覆盖设置，不写盘。
final class InMemorySettingsRepository: SettingsRepository {

    private var cached: Settings

    init(_ settings: Settings = .defaults) {
        self.cached = settings
    }

    func load() -> Settings { cached }

    func save(_ settings: Settings) throws { cached = settings }
}
