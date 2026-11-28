//
//  GateIntentMailbox.swift
//  Shared/Repositories
//
//  ShieldAction 的正念意图信箱（架构 §2.6 / 审阅 C6 补充 2）。
//
//  📌 为什么这里**没有任何锁**：
//  ShieldAction 的整个回调预算只有 ~2 秒，超时系统直接杀进程。而 `state.json` 那把大锁
//  可能正被主 App 的日切 / 重建索引持有 —— 让用户「按一下按钮」去排队等别人的事务完成，
//  是设计错误，不是超时参数调得不对。
//
//  所以意图走一条**完全独立、单条覆盖写**的路径：
//    - 不加锁（`writeData` 本身就是原子替换：临时文件 → fsync → rename）；
//    - 只有一个槽位（后写覆盖先写，符合「用户最后一次点击有效」的语义）；
//    - 读失败 / 解码失败一律当作「没有意图」，**绝不抛错给扩展**。
//
//  ⚠️ 它是信箱，不是日志：不要往这里追加，也不要指望保留历史。
//  历史去 `events.json`（那是事件，有环形上限）。
//

import Foundation

// MARK: - 持久化模型

/// 信箱里的那封信。字段与 `PendingGate` 保持同构，便于主 App 直接转成 UI 需要的类型。
struct GateIntent: Codable, Equatable, Sendable {

    var tokenData: Data?
    var at: Date
    var expiresAt: Date

    /// 10 分钟后过期（架构 §4.2 T1）
    static let timeToLive: TimeInterval = PendingGate.timeToLive

    init(tokenData: Data?, at: Date, expiresAt: Date? = nil) {
        self.tokenData = tokenData
        self.at = at
        self.expiresAt = expiresAt ?? at.addingTimeInterval(GateIntent.timeToLive)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tokenData = try c.decodeIfPresent(Data.self, forKey: .tokenData)
        let at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date(timeIntervalSince1970: 0)
        self.at = at
        self.expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
            ?? at.addingTimeInterval(GateIntent.timeToLive)
    }

    func isExpired(now: Date) -> Bool { now >= expiresAt }

    /// 转成主 App 侧沿用的类型（AppBootstrap / HelpeApp 已经在用它）
    var pendingGate: PendingGate {
        PendingGate(tokenData: tokenData, requestedAt: at, expiresAt: expiresAt)
    }
}

// MARK: - 协议

/// ⚠️ 锁归属：**全部方法都不加锁**（见文件头）。任何实现都不许在里面调 `withLock`。
protocol GateIntentStoring: AnyObject {

    /// 覆盖写（扩展调用）。**永不抛错**：写失败最多是「用户进 App 后手动立约」。
    func post(tokenData: Data?, at: Date)

    /// 只读最近一封（不删除），过期视为不存在。**永不抛错**。
    func peek(now: Date) -> GateIntent?

    /// 取走并清空（主 App 消费）。**永不抛错**。
    func consume(now: Date) -> GateIntent?

    /// 清空（不读）
    func clear()
}

// MARK: - 实现

final class JSONGateIntentMailbox: GateIntentStoring {

    private let storage: FileStoring

    init(storage: FileStoring) {
        self.storage = storage
    }

    func post(tokenData: Data?, at: Date) {
        let intent = GateIntent(tokenData: tokenData, at: at)
        do {
            // 单条覆盖写：不是 append，不碰锁，不留历史
            try storage.write(intent, to: Paths.gateIntentFile)
        } catch {
            // 扩展侧：放弃写入意图，绝不抛错（抛错 = 用户点了没反应）
            Log.storage.error("门控意图写入失败：\(String(describing: error), privacy: .public)")
        }
    }

    func peek(now: Date) -> GateIntent? {
        guard let intent = readIntent() else { return nil }
        guard !intent.isExpired(now: now) else {
            Log.pact.notice("门控意图已过期（\(Int(now.timeIntervalSince(intent.at)), privacy: .public) 秒前）")
            return nil
        }
        return intent
    }

    func consume(now: Date) -> GateIntent? {
        guard let intent = readIntent() else { return nil }
        // 先删再判过期：过期的信也不该继续躺在信箱里
        clear()
        guard !intent.isExpired(now: now) else {
            Log.pact.notice("门控意图已过期，丢弃")
            return nil
        }
        return intent
    }

    func clear() {
        do {
            try storage.remove(Paths.gateIntentFile)
        } catch {
            Log.storage.error("门控意图清理失败：\(String(describing: error), privacy: .public)")
        }
    }

    // MARK: 私有

    /// 读失败 / 解码失败 → nil（信箱里没有信，等价于「没有意图」）
    private func readIntent() -> GateIntent? {
        do {
            return try storage.read(GateIntent.self, Paths.gateIntentFile)
        } catch {
            Log.storage.error("门控意图解码失败，按「没有意图」处理：\(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
