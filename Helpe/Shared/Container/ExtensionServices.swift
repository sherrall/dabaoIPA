//
//  ExtensionServices.swift
//  Shared/Container
//
//  扩展侧的**最小**装配容器：只构造「扩展真的需要」的那一两个对象。
//
//  ## 为什么要有这个文件（不是为了好看）
//
//  架构 §2.6 D 给 ShieldConfig 定了一条**可数的**判据：
//
//      grep -c "storage" ShieldConfigExtension/*.swift   # 必须为 0
//
//  这条判据的意义是「扩展文件里不许出现任何直接 IO 通道」。但只要扩展自己写
//
//      JSONRuntimeStateRepository(storage: AtomicJSONStore(groupID: Paths.appGroupID), clock: …)
//
//  那个 `storage:` 标签就会命中判据 —— 于是判据只能被放宽成"差不多就行"，
//  而"差不多"的判据在三个月后一定会退化。所以装配挪到这里：
//  **扩展文件里只剩 `ExtensionServices.runtime.snapshot()` 一行**，判据重新变成 0/1 可数。
//
//  ## 为什么不复用 `AppEnvironment.extensionContext()`
//
//  那个入口会顺手把 `DeviceActivityCenter`、ManagedSettings store、通知中心的壳全部建出来。
//  在 ShieldConfig 进程里建 `DeviceActivityCenter` 是没必要的行为（该扩展没有相应 entitlement），
//  而扩展的时间预算是"毫秒级返回"，多建的每个对象都是无条件开销。
//  这里走"要用什么建什么"。
//
//  ## 线程 / 生命周期
//
//  `static let` 在 Swift 里是懒加载 + 一次性，天然线程安全；进程内只建一次，
//  所以 ShieldConfig 的每次 `configuration(shielding:)` 复用同一个 Repository 实例
//  （它自己不缓存 state，每次 `snapshot()` 都是真实读取 —— 这是有意的：
//   屏蔽页必须反映最新写入，缓存会导致「刚立完约打开应用还是旧文案」）。
//

import Foundation

enum ExtensionServices {

    /// `state.json` 的只读入口。**只用于 `snapshot()`**（它永不抛错）。
    ///
    /// ⚠️ 谁在扩展里调 `mutate` 谁就要回答一个问题：这笔写值不值得冒「等锁被杀进程」的风险。
    /// ShieldConfig 的答案是「不值得」（0 次写）；ShieldAction 的答案是「意图走信箱，不进 state」。
    static let runtime: RuntimeStateRepository = JSONRuntimeStateRepository(
        storage: AtomicJSONStore(groupID: Paths.appGroupID),
        clock: SystemClock()
    )

    /// 正念意图信箱（无锁、单条覆盖写）。ShieldAction 唯一允许碰的写入通道。
    static let gateIntent: GateIntentStoring = JSONGateIntentMailbox(
        storage: AtomicJSONStore(groupID: Paths.appGroupID)
    )
}
