//
//  AppError.swift
//  Shared/Domain
//
//  统一错误类型。约定（架构 §7 / 团队约束）：
//  1. 全项目只抛 `AppError`，禁止 `try!`、禁止 `!` 强制解包；
//  2. 每个 case 都带「用户可读文案」，UI 层直接展示 `userMessage`，不再二次翻译；
//  3. 不吞错：能力降级必须写 `events.json`（见 `SchedulingDegraded`），错误必须向上抛。
//

import Foundation

// MARK: - 分类子错误

/// 存储层错误：锁、文件、编解码。
enum StorageError: Equatable, Sendable {
    /// App Group 容器不可用（真机 Phase 0 V2 的否决点）
    case containerUnavailable(groupID: String)
    /// 等锁超时
    case lockTimeout(lock: String, timeout: TimeInterval)
    /// 同进程内重复获取同名锁（自死锁，属于编码缺陷）
    case lockReentrancy(lock: String)
    /// 锁文件打不开
    case lockOpenFailed(path: String, errnoValue: Int32)
    /// 文件不存在（需要存在时）
    case fileMissing(path: String)
    /// 读写失败
    case ioFailed(path: String, underlying: String)
    /// 主文件与 .bak 都无法解码
    case decodeFailed(type: String, path: String)
}

/// 立约状态机错误。
enum PactError: Equatable, Sendable {
    case alreadyActive(existingID: UUID)
    case noActivePact
    case notFound(UUID)
    case invalidPurpose
    case invalidDuration(minutes: Int)
    case insufficientBalance(required: Int, available: Int)
    /// 当前 phase 不允许该操作
    case invalidPhase(current: PactPhase, action: String)
    /// 系统评估窗排定失败（已降级到 M4 仍失败）
    case schedulingUnavailable
    /// 目标应用范围为空（selection 为空 → 上盾无意义）
    case emptySelection
}

/// 账本错误。
enum LedgerError: Equatable, Sendable {
    case negativeAmount(Int)
    case indexCorrupted(String)
    case shardCorrupted(path: String)
    /// 余额不足
    case insufficient(required: Int, available: Int)
    /// 违反「余额 == 流水求和」
    case balanceInvariantBroken(indexBalance: Int, replayedBalance: Int)
    case emptyBackup
}

/// 备份错误（下一轮 BackupService 使用）。
enum BackupError: Equatable, Sendable {
    case formatUnsupported(String)
    case versionUnsupported(Int)
    case checksumMismatch
    case notImplemented
}

/// 平台能力错误：仅描述「系统框架没给或拒了」，不含业务判定。
enum PlatformError: Equatable, Sendable {
    case familyControlsUnavailable
    case healthUnavailable
    case notificationsDenied
    case schedulingFailed(underlying: String)
    case shieldApplyFailed(underlying: String)
    case authorizationDenied
}

// MARK: - 统一错误

enum AppError: Error, Equatable, Sendable {
    case storage(StorageError)
    case pact(PactError)
    case ledger(LedgerError)
    case backup(BackupError)
    case platform(PlatformError)

    /// 面向用户的短句。语气遵循视觉方案 §1：陈述、不命令、不用感叹号。
    var userMessage: String {
        switch self {
        case .storage(let e):
            switch e {
            case .containerUnavailable:
                return "无法访问 Helpe 的数据目录，请重启 App 再试。"
            case .lockTimeout:
                return "数据正被其他进程占用，请稍后再试。"
            case .lockReentrancy:
                return "内部状态冲突，请重启 App。"
            case .lockOpenFailed:
                return "无法创建数据锁文件，请检查存储空间。"
            case .fileMissing:
                return "数据文件缺失，可能已被清理。"
            case .ioFailed:
                return "读写数据失败，请检查存储空间。"
            case .decodeFailed:
                return "数据文件已损坏，Helpe 已尝试从上一版恢复。"
            }
        case .pact(let e):
            switch e {
            case .alreadyActive:
                return "已经有一个进行中的约定了。"
            case .noActivePact:
                return "当前没有进行中的约定。"
            case .notFound:
                return "找不到这条约定记录。"
            case .invalidPurpose:
                return "请填写 1–60 字的目的。"
            case .invalidDuration:
                return "约定时长需要在 1–60 分钟之间。"
            case .insufficientBalance(let required, let available):
                return "余额不足：需要 \(required) 分钟，当前 \(available) 分钟。"
            case .invalidPhase:
                return "当前状态不允许这个操作。"
            case .schedulingUnavailable:
                return "系统暂时无法排定到期检查，约定仍会保留，请稍后在 Helpe 内查看。"
            case .emptySelection:
                return "还没有选择要管理的应用。"
            }
        case .ledger(let e):
            switch e {
            case .negativeAmount:
                return "金额方向不正确。"
            case .indexCorrupted:
                return "账本索引损坏，正在重建。"
            case .shardCorrupted:
                return "账本流水文件损坏，Helpe 已尝试从上一版恢复。"
            case .insufficient:
                return "额度不足。"
            case .balanceInvariantBroken:
                return "账本余额与流水不一致，Helpe 已自动重建索引。"
            case .emptyBackup:
                return "备份文件为空。"
            }
        case .backup(let e):
            switch e {
            case .formatUnsupported:
                return "这不是 Helpe 的备份文件。"
            case .versionUnsupported:
                return "备份文件版本不受支持。"
            case .checksumMismatch:
                return "备份文件校验失败，未做任何修改。"
            case .notImplemented:
                return "备份功能尚未启用。"
            }
        case .platform(let e):
            switch e {
            case .familyControlsUnavailable:
                return "屏幕使用时间权限不可用，请先在系统设置中授权。"
            case .healthUnavailable:
                return "健康数据不可用。"
            case .notificationsDenied:
                return "通知权限未开启。"
            case .schedulingFailed:
                return "系统定时检查排定失败，Helpe 会在你打开 App 时补上。"
            case .shieldApplyFailed:
                return "屏蔽未能下发，请稍后重试。"
            case .authorizationDenied:
                return "授权被拒绝。"
            }
        }
    }

    /// 是否属于「可以静默重试」的错误（网络类没有，这里只有锁冲突）。
    var isRetryable: Bool {
        if case .storage(.lockTimeout) = self { return true }
        return false
    }
}

// MARK: - 便利构造

extension AppError {
    static func storageIO(_ path: String, _ underlying: Error) -> AppError {
        .storage(.ioFailed(path: path, underlying: "\(underlying)"))
    }

    static func decode<T>(_ type: T.Type, path: String) -> AppError {
        .storage(.decodeFailed(type: String(describing: type), path: path))
    }

    static func scheduling(_ underlying: Error) -> AppError {
        .platform(.schedulingFailed(underlying: "\(underlying)"))
    }
}

// MARK: - 本地化（App 内不用 LocalizedError，避免 NSLocalizedString 的查找成本）

extension AppError: CustomStringConvertible {
    var description: String {
        switch self {
        case .storage(let e): return "AppError.storage(\(e))"
        case .pact(let e): return "AppError.pact(\(e))"
        case .ledger(let e): return "AppError.ledger(\(e))"
        case .backup(let e): return "AppError.backup(\(e))"
        case .platform(let e): return "AppError.platform(\(e))"
        }
    }
}
