//
//  Paths.swift
//  Shared/Core
//
//  容器路径常量（架构 §2.2）。全部是**相对路径字符串**，不碰 FileManager ——
//  真正的目录创建在 `AtomicJSONStore.ensureDirectories()` 里（唯一允许用 FileManager 的地方之一）。
//
//  布局：
//  <GroupContainer>/
//  ├── data/       state.json meta.json ledger-index.json ledger-YYYY-MM.json pacts.json settings.json selection.json events.json
//  │               gate-intent.json（信箱，不加锁、单条覆盖写）
//  │               以及各自同目录的 `*.json.bak`（`replaceItemAt(backupItemName:)` 的产物）
//  ├── locks/      *.lock
//  ├── archive/    归档统计 stats-YYYY.json（**不含 .bak**）
//  └── outbox/     备份导出临时目录
//
//  ⚠️ 枚举账本分片只能用 `month(fromLedgerShardFileName:)`：
//  `replaceItemAt` 产生的 `.bak` 与主文件**同目录且不带点前缀**（`ledger-2026-11.json.bak`），
//  任何裸 `hasPrefix("ledger-")` 的匹配都会把它当成第二个分片读入 → 该月流水算两遍 → 余额翻倍。
//

import Foundation

enum Paths {

    // MARK: App Group

    /// ⚠️ 四处必须一致：主 App + 3 个扩展的 entitlements、本常量、project.yml。
    static let appGroupID = "group.local.helpe.shared"

    // MARK: 目录

    static let dataDirectory = "data"
    static let locksDirectory = "locks"
    static let archiveDirectory = "archive"
    static let outboxDirectory = "outbox"

    // MARK: 文件

    /// 运行时唯一权威状态
    static let stateFile = "data/state.json"
    /// 安装 ID / schemaVersion / lastBackupAt
    static let metaFile = "data/meta.json"
    /// 余额 + 每日聚合 + chainHash（所有进程读余额只读它）
    static let ledgerIndexFile = "data/ledger-index.json"
    /// 立约历史
    static let pactsFile = "data/pacts.json"
    /// 设置与赚取规则
    static let settingsFile = "data/settings.json"
    /// FamilyActivitySelection（屏蔽范围唯一来源）
    static let selectionFile = "data/selection.json"
    /// 应用别名表（Token 指纹 → 用户起的名字）。
    ///
    /// ⚠️ 只有主 App 读写：扩展不需要它（屏蔽页只显示目的与余额，不显示应用名）。
    /// 之所以仍然登记在 `Paths` 而不是写在 `AliasRepository` 里：路径常量集中一处，
    /// 备份 / 抹除 / 排查时才不会漏掉一份文件。
    static let aliasFile = "data/aliases.json"
    /// 非账本事件（环形 200 条，见 `EventLogWriter.maxCount`）
    static let eventsFile = "data/events.json"
    /// ShieldAction 的正念意图信箱（架构 §2.6 / 审阅 C6 补充 2）
    ///
    /// ⚠️ **它不是日志，是信箱**：单次覆盖写，**完全不加锁**，最多一条。
    /// 为什么从 `state.json` 搬出来：让用户「按一下按钮」去排队等 Monitor 的日切事务是设计错误，
    /// 不是超时参数调得不对 —— 搬出来之后 150 ms 在正常路径上不可能触发。
    static let gateIntentFile = "data/gate-intent.json"

    // MARK: 分片

    static let ledgerShardPrefix = "ledger-"
    static let ledgerShardSuffix = ".json"

    /// `data/ledger-2026-11.json`
    static func ledgerShard(month: String) -> String {
        "\(dataDirectory)/\(ledgerShardPrefix)\(month)\(ledgerShardSuffix)"
    }

    /// `2026-11-28` → `2026-11`（分片月份）
    static func month(ofLogicalDay dayKey: String) -> String {
        guard dayKey.count >= 7 else { return dayKey }
        return String(dayKey.prefix(7))
    }

    /// 从分片文件名（`ledger-2026-11.json`）取回月份；非法名返回 nil。
    /// ✅ **这是枚举账本分片的唯一安全写法**：同时校验前缀与 `.json` 后缀，
    /// 所以 `ledger-2026-11.json.bak`（`replaceItemAt` 的备份）会正确返回 nil。
    static func month(fromLedgerShardFileName name: String) -> String? {
        guard name.hasPrefix(ledgerShardPrefix), name.hasSuffix(ledgerShardSuffix) else { return nil }
        let start = name.index(name.startIndex, offsetBy: ledgerShardPrefix.count)
        let end = name.index(name.endIndex, offsetBy: -ledgerShardSuffix.count)
        guard start < end else { return nil }
        return String(name[start..<end])
    }

    /// 归档统计：`archive/stats-2026.json`
    static func archiveStats(year: String) -> String {
        "\(archiveDirectory)/stats-\(year).json"
    }

    // MARK: 锁

    static func lockFile(_ name: LockName) -> String {
        "\(locksDirectory)/\(name.rawValue)"
    }

    // MARK: 备份

    static func outboxBackup(fileName: String) -> String {
        "\(outboxDirectory)/\(fileName)"
    }
}
