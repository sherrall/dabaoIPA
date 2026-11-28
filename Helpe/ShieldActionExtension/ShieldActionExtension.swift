//
//  ShieldActionExtension.swift
//  ShieldActionExtension（ShieldActionDelegate）
//
//  行为（架构 §4.2 T1 / §5.4，2 秒内必须回调）：
//    主按钮 → `.close` + 把意图写进独立信箱 `data/gate-intent.json`
//             （单条覆盖写、不加锁、不抛错）。用户切回 Helpe → AppBootstrap 消费信箱 → 正念门槛。
//             不写 state.json ——「让用户按一下按钮去等 Monitor 的日切事务」是设计错误。
//    副按钮 → `.close` + events.json 记一条 gateRejected（不进账本、不扣额度）。
//
//  三条纪律（违反会被系统杀进程 / 静默失效）：
//  1. 绝不允许抛错：`completionHandler` 一定要被调用（无论成功失败都 `.close`）。
//     **实现方式是结构性的，不是纪律**：全文件只有一个 `respond` 出口，
//     业务分支以「返回值」结束，漏写 return 编译不过（架构 §2.6 D / 复核 Q2）。
//  2. 绝不直接读 state.json / 不取锁：本文件根本不构造 RuntimeStateRepository。
//  3. 意图写入不加锁（信箱本来就是无锁单条覆盖写）。
//
//  回归护栏（防有人绕开 respond 自己调 completion）：
//    test "$(grep -c 'completion(' ShieldActionExtension/*.swift)" -eq 1
//    ! grep -n "completionHandler(" ShieldActionExtension/*.swift | grep -v "respond(completionHandler)"
//

import Foundation
import FamilyControls
import ManagedSettings

final class HelpeShieldActionDelegate: ShieldActionDelegate {

    private let clock: ClockProviding
    private let mailbox: GateIntentStoring
    private let events: EventsRepository

    override init() {
        let store = AtomicJSONStore(groupID: Paths.appGroupID)
        let clock = SystemClock()
        self.clock = clock
        self.mailbox = JSONGateIntentMailbox(storage: store)
        self.events = JSONEventsRepository(storage: store, clock: clock)
        super.init()
    }

    // MARK: - ShieldActionDelegate

    override func handle(action: ShieldAction,
                         for application: ApplicationToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        respond(completionHandler) {
            switch action {
            case .primaryButtonPressed:
                // 意图进信箱（10 分钟有效）。写失败可接受：用户进 App 后仍可手动立约；
                // 回调超时不可接受：系统会杀进程，用户看到「点了没反应」。
                self.mailbox.post(tokenData: Self.encodedToken(application), at: self.clock.now)
                return .close
            case .secondaryButtonPressed:
                // 记拒绝事件：不进账本、不扣额度，只进 events 审计流。
                self.recordRejection()
                return .close
            @unknown default:
                // 未来新增的按钮类型：一律当作「关闭」，绝不因此卡住回调。
                return .close
            }
        }
    }

    override func handle(action: ShieldAction,
                         for webDomain: WebDomainToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        respond(completionHandler) {
            switch action {
            case .primaryButtonPressed:
                // 网页域没有 ApplicationToken，信箱照写（tokenData 为 nil）。
                self.mailbox.post(tokenData: nil, at: self.clock.now)
                return .close
            case .secondaryButtonPressed:
                self.recordRejection()
                return .close
            @unknown default:
                return .close
            }
        }
    }

    // MARK: - 唯一出口（类型级保证）

    /// 全文件唯一的 `completion(` 调用点。业务分支只 `return` 一个响应值，
    /// 「completionHandler 必须被调用」由编译器保证，不靠人记得。
    private func respond(
        _ completion: @escaping (ShieldActionResponse) -> Void,
        _ body: () -> ShieldActionResponse
    ) {
        completion(body())
    }

    // MARK: - 私有

    /// `ApplicationToken` 是 Codable（CodableToken），JSON 编码落信箱；
    /// 编码失败按「拿不到令牌」处理（信箱照写、tokenData 为 nil），绝不抛错。
    private static func encodedToken(_ token: ApplicationToken?) -> Data? {
        guard let token else { return nil }
        return try? JSONEncoder().encode(token)
    }

    /// 拒绝事件永不抛错：写失败只影响审计完整性，不影响回调。
    private func recordRejection() {
        try? events.record(kind: .gateRejected, detail: "shield.reject")
    }
}
