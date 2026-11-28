//
//  BackupService.swift
//  Shared/Services
//
//  备份协议 + 占位实现（完整导出/导入在下一轮：`ThirdParty/ZipStore.swift` + `HelpeBackupService`）。
//
//  本轮只做两件事：
//  1. 把架构 §7 的 `BackupServicing` 契约定下来，让 `AppEnvironment` 能装配（编译闭环）；
//  2. `UnavailableBackupService` 明确抛出 `.backup(.notImplemented)`，不假装成功 ——
//     设置页因此可以诚实地显示「备份功能尚未启用」。
//

import Foundation

// MARK: - 数据契约（架构 §7）

struct BackupManifest: Codable, Equatable, Sendable {
    /// "helpe-backup"
    let format: String
    /// 1
    let formatVersion: Int
    let appVersion: String
    let createdAt: Date
    /// "sha256:<hex>"，对除 manifest 外全部条目按文件名排序拼接后求值
    let checksum: String
    /// ledger / pacts / events 条数
    let counts: [String: Int]

    static let currentFormat = "helpe-backup"
    static let currentVersion = 1
}

struct ImportReport: Equatable, Sendable {
    let ledgerCount: Int
    let pactCount: Int
    let overwrittenAt: Date
}

protocol BackupServicing: AnyObject {
    /// 写到 outbox/，交给系统分享面板
    func export() throws -> URL
    /// 只读校验，不动现有数据
    func validate(_ url: URL) throws -> BackupManifest
    /// 覆盖前由调用方二次确认
    func importBackup(from url: URL) throws -> ImportReport
    var lastBackupAt: Date? { get }
}

// MARK: - 占位实现

final class UnavailableBackupService: BackupServicing {

    var lastBackupAt: Date? { nil }

    func export() throws -> URL {
        throw AppError.backup(.notImplemented)
    }

    func validate(_ url: URL) throws -> BackupManifest {
        throw AppError.backup(.notImplemented)
    }

    func importBackup(from url: URL) throws -> ImportReport {
        throw AppError.backup(.notImplemented)
    }
}
