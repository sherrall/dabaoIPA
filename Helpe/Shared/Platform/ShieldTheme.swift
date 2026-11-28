//
//  ShieldTheme.swift
//  Shared/Platform（[S] 4 个 target 全部编译：Helpe / MonitorExtension / ShieldConfigExtension / ShieldActionExtension）
//
//  为什么这个文件必须在 Shared 而不是 Helpe/UI：
//  ShieldConfigExtension 是 UIKit 进程，**拿不到**主 App target 里的 `HelpeColor`（DesignSystem.swift 只编进主 App）。
//  但扩展渲染屏蔽页时用的必须是同一批 HEX，否则两处色值必然漂移。
//  依赖方向单向：**主 App 与扩展都依赖本文件，本文件不依赖任何 app-only 代码**。
//  ⚠️ 本文件是 Shield 那 7 个色值的**唯一事实来源**。禁止把 HEX 抄回 DesignSystem——
//     一旦两处出现，改一处忘另一处就是线上对比度事故。
//
//  外观时移问题（架构 §7 ShieldSnapshot 修订）：
//  外观是在"渲染瞬间"决定的，而快照是在"写入瞬间"生成的。用户 22:00 立约（浅色）、02:00 切深色，
//  若快照只存一套调色板，深夜这张屏蔽页就会用浅色底配深色壁纸，对比度崩掉。
//  因此这里存 **双套调色板**，由扩展在 configuration(shielding:) 里按 UITraitCollection 选。
//  推论（写死为规则）：**颜色永不预渲染，文案与数字才预渲染**。
//
//  对比度（WCAG 2.1，与 docs/02-visual-design.md §8 同源）：
//  Dark  : 标题 #EEF2F7 / 底 #0B1016 = 16.98:1；副标题 #A3B0BF = 8.65:1；
//          主按钮字 #062320 / 底 #7FE0D3 = 9.37:1；次按钮字 #7FE0D3 = 12.28:1
//  Light : 标题 #101617 / 底 #F2F5F4 = 16.66:1；副标题 #525E5C = 6.15:1；
//          主按钮字 #FFFFFF / 底 #0B7C72 = 5.07:1；次按钮字 #0B7C72 = 4.62:1
//
//  性能约束（扩展有毫秒级返回预算）：本文件只有 UInt32、字符串与字符串截断，
//  无文件 IO、无日期格式化、无 SwiftUI。
//
//  「截断」为什么有两道（评审后补）：
//  `ShieldCopy` 同时是 Codable，**合成的 `init(from:)` 不经过 private memberwise init**。
//  而 `state.json` 会跨 App 版本存活——旧版本写入的超长文案、被改坏/传输损坏的文件，
//  都能绕过「构造入口只有 fitted」这条保证，直接把超长字符串送上屏蔽页。
//  因此：① `init(from:)` 解完立刻走 fitted；② `presentation(for:now:)` 出口再 clamped() 一次。
//  出口兜底的成本是 4 次 ≤40 字符的计数，扩展预算完全够；收益是「结构保证 + 运行时兜底」。
//

import Foundation
import UIKit

// MARK: - UIColor HEX（唯一入口，放 Shared 以便扩展复用）

extension UIColor {

    /// 用 `0xRRGGBB` 构造 sRGB 颜色。Shield 扩展与主 App 共用。
    convenience init(helpeHex hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: max(0, min(1, alpha)))
    }
}

// MARK: - 调色板

/// Shield 页调色板。**只存 HEX，不存 UIColor**：`RuntimeState` 要 Codable 写 JSON，
/// UIColor 不是 Codable，转 NSKeyedArchiver 会变大且跨进程解码慢。
///
/// 字段共 7 个，与 `ShieldConfiguration` 能设置的颜色一一对应——
/// 注意它**没有** surface/divider 概念：系统只允许设置背景 + 主按钮底色 + 三处文字色 + 图标色，
/// 次按钮只有 label 色没有底色。不要往这里加 `surfaceHex`，加了也没有地方用。
struct ShieldPalette: Codable, Equatable {

    var backgroundHex: UInt32
    var titleHex: UInt32
    var subtitleHex: UInt32
    var iconHex: UInt32
    var primaryButtonFillHex: UInt32
    var primaryButtonLabelHex: UInt32
    var secondaryButtonLabelHex: UInt32

    var background: UIColor { UIColor(helpeHex: backgroundHex) }
    var title: UIColor { UIColor(helpeHex: titleHex) }
    var subtitle: UIColor { UIColor(helpeHex: subtitleHex) }
    var icon: UIColor { UIColor(helpeHex: iconHex) }
    var primaryButtonFill: UIColor { UIColor(helpeHex: primaryButtonFillHex) }
    var primaryButtonLabel: UIColor { UIColor(helpeHex: primaryButtonLabelHex) }
    var secondaryButtonLabel: UIColor { UIColor(helpeHex: secondaryButtonLabelHex) }
}

// MARK: - 主题（双套调色板常量，快照里存的是这两份的拷贝）

enum ShieldTheme {

    /// 深色：比 App 背景（#0A0E12）更沉一档的 #0B1016，让"门是关着的"在视觉上成立。
    static let dark = ShieldPalette(
        backgroundHex: 0x0B1016,
        titleHex: 0xEEF2F7,
        subtitleHex: 0xA3B0BF,
        iconHex: 0x7FE0D3,
        primaryButtonFillHex: 0x7FE0D3,
        primaryButtonLabelHex: 0x062320,
        secondaryButtonLabelHex: 0x7FE0D3
    )

    /// 浅色：**不是反色**。底色用 #F2F5F4（微绿灰白），保留同一套色相家族。
    static let light = ShieldPalette(
        backgroundHex: 0xF2F5F4,
        titleHex: 0x101617,
        subtitleHex: 0x525E5C,
        iconHex: 0x0B7C72,
        primaryButtonFillHex: 0x0B7C72,
        primaryButtonLabelHex: 0xFFFFFF,
        secondaryButtonLabelHex: 0x0B7C72
    )

    /// 渲染瞬间调用：**这是唯一允许决定深浅色的地方**。快照写入时禁止调用。
    static func palette(for style: UIUserInterfaceStyle) -> ShieldPalette {
        switch style {
        case .dark: return dark
        case .light: return light
        default: return dark   // .unspecified 走深色：本产品夜间使用为主
        }
    }

    /// 屏蔽页图标：**必须是 SF Symbol 名，不是字形**。
    ///
    /// `ShieldConfiguration` 把这个 `text` 当作 symbol 名去 `UIImage(systemName:)` 解析，
    /// 传 `"◯"` 的结果是「找不到同名 symbol」→ 图标位空着。**不崩溃、不报错、单测和编译全过，
    /// 只有真机能看出来**——原来这里写的就是 `"◯"`，已修。
    ///
    /// 选 `hand.raised.fill`（iOS 13 起就有）：语义正好是「举起手，先停一下」，
    /// 也就是这道门想做的唯一一件事。
    static let iconSymbolName = "hand.raised.fill"
}

// MARK: - 图标名校验（不截断，整体替换）

/// SF Symbol 名的**白名单校验**。
///
/// 为什么不是按长度截断：`"hand.raised.fill"` 有 16 个字符，任何 ≤15 的上限都会把它截成
/// 一个不存在的名字（`"hand.raised.fi"`），图标同样空着——而且这回是我们自己的 clamp 弄坏的，
/// 排查时会先怀疑系统、后怀疑自己，最费时间。
///
/// 所以策略是：**格式不对就整体换成默认值，绝不产出半个名字。**
/// 白名单 `[a-z0-9.]` 覆盖了 SF Symbol 的命名规则（小写点分），也能挡住
/// 「JSON 被改坏 / 旧版本写入一段用户文案」这类真实威胁（中文、空格、大写一律判非法）。
///
/// 已知局限（刻意接受）：白名单只能校验**格式**，无法校验「这个名字在系统里真的存在」——
/// 那需要 `UIImage(systemName:)` 查询，而唯一能产生「格式对、名字假」的路径是**截断**，
/// 这条路已经被消灭了。为一次查询在扩展里多开一条路径不划算。
enum ShieldIcon {

    /// 长度上限：给到 40 是为容纳最长的 symbol 名（当前最长约 30 字符），同时仍能挡住超长文案
    static var maximumLength: Int { ShieldTextLimit.icon }

    private static let allowedScalars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.")

    /// 校验并规整。非法 / 空白 / 超长 → 返回默认图标名（**不是空串**，空串同样渲染不出图标）。
    static func sanitize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ShieldTheme.iconSymbolName }
        guard trimmed.count <= maximumLength else { return ShieldTheme.iconSymbolName }
        guard trimmed.unicodeScalars.allSatisfy({ allowedScalars.contains($0) }) else {
            return ShieldTheme.iconSymbolName
        }
        return trimmed
    }
}

// MARK: - 原因枚举（4 态，与 ShieldOrchestrator 预渲染对齐）

enum ShieldReason: String, Codable {
    /// 门常闭：用户没立约就打开目标应用
    case noPact
    /// 额度耗尽
    case quotaExhausted
    /// 立约到期回收
    case pactEnded
    /// 调度降级（M1/M2 失败，只有 M4/M5 兜底）
    case degraded

    /// 未知值容错：老版本写入的枚举值不应让屏蔽页渲染失败
    static func lenient(_ raw: String?) -> ShieldReason {
        guard let raw = raw, let value = ShieldReason(rawValue: raw) else { return .noPact }
        return value
    }
}

// MARK: - 文案长度上限（渲染期硬规则 2）

/// Shield 页**布局固定且不可滚动**（系统渲染，我们无法控制换行与裁切）。
/// 用户能写 200 字目的，系统可能裁在半个词中间、或把按钮挤出屏幕。
/// 因此长度必须在**写入侧**截断，扩展侧不再处理（扩展不该有业务逻辑）。
enum ShieldTextLimit {
    /// 「Helpe · 约定结束」= 12 字，留余量到 18
    static let title = 18
    /// 两行 subtitle 合计（含换行符）上限
    static let subtitle = 40
    /// 目的上屏上限：超出以「…」收尾
    static let purpose = 20
    /// 按钮文案上限（单个按钮最多 8 字）
    static let button = 8
    /// 图标位上限。这里**不是排版长度，而是「一个 SF Symbol 名的最大长度」**：
    /// 当前最长的 symbol 名约 30 字符，40 留足余量，同时仍能挡住「JSON 里被塞进 200 字文案」。
    /// 校验逻辑在 `ShieldIcon.sanitize`——它**不做截断**，非法名整体换成默认图标。
    ///
    /// ⚠️ **`icon` 是查表 key，不是文案，因此不适用 clamp 语义。**
    /// 其它四个字段（title / subtitle / 两个按钮）被截断后仍然「可读」——少几个字而已；
    /// symbol 名被截断后则**一定无效**（`hand.raised.fi` 对应不到任何符号），
    /// 结果是图标位空着且不报错。所以这个字段只做「合法则原样 / 非法则整体替换」，不要为了统一风格把它改成截断。
    static let icon = 40
}

enum ShieldText {

    /// 按**字素簇**计数截断（中文按字计，emoji / 组合字符不会被劈开）。
    /// 两侧空白与换行先剔除，避免超长文本以空行开场。
    static func clamp(_ value: String, to maximum: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maximum > 0 else { return "" }
        guard trimmed.count > maximum else { return trimmed }
        return String(trimmed.prefix(maximum - 1)) + "…"
    }
}

// MARK: - 文案

/// 屏蔽页文案（写入时预渲染，渲染时原样使用）。
///
/// 构造入口收窄成三个：`make(for:purpose:remainingText:)`（4 态）、
/// `staleFallback()`（陈旧/未激活唯一出口）、`fitted(...)`（兜底，仍会过一遍截断）。
/// **memberwise init 是 private 的**——绕过截断去拼文案在这套 API 里写不出来。
struct ShieldCopy: Codable, Equatable {

    var title: String
    var subtitle: String
    var primaryButtonLabel: String
    var secondaryButtonLabel: String
    var icon: String

    private init(
        title: String,
        subtitle: String,
        primaryButtonLabel: String,
        secondaryButtonLabel: String,
        icon: String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.primaryButtonLabel = primaryButtonLabel
        self.secondaryButtonLabel = secondaryButtonLabel
        self.icon = icon
    }

    /// 唯一「带截断」的构造入口。**幂等**：对已合规文案再调用一次不会继续变化
    /// （长度未超限时原样返回），因此出口可以放心再 clamp 一遍。
    ///
    /// 注意 `icon` 走的不是截断而是 `ShieldIcon.sanitize`（白名单校验 + 整体替换）：
    /// 半个 symbol 名等于一个不存在的 symbol，比没有图标更难排查。
    static func fitted(
        title: String,
        subtitle: String,
        primaryButtonLabel: String,
        secondaryButtonLabel: String,
        icon: String = ShieldTheme.iconSymbolName
    ) -> ShieldCopy {
        ShieldCopy(
            title: ShieldText.clamp(title, to: ShieldTextLimit.title),
            subtitle: ShieldText.clamp(subtitle, to: ShieldTextLimit.subtitle),
            primaryButtonLabel: ShieldText.clamp(primaryButtonLabel, to: ShieldTextLimit.button),
            secondaryButtonLabel: ShieldText.clamp(secondaryButtonLabel, to: ShieldTextLimit.button),
            icon: ShieldIcon.sanitize(icon)
        )
    }

    // MARK: 解码路径（第二道保证）

    private enum CodingKeys: String, CodingKey {
        case title
        case subtitle
        case primaryButtonLabel
        case secondaryButtonLabel
        case icon
    }

    /// 自定义解码：**合成实现不经过 private init，也就不过截断**，所以这里必须自己接管。
    /// 单字段解码失败不抛错（缺字段/类型错用空串），随后统一走 `fitted` 收敛到同一个不变量。
    /// `encode(to:)` 无需自定义——它只写当前（已合规）的值。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTitle = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? ""
        let rawSubtitle = (try? container.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
        let rawPrimary = (try? container.decodeIfPresent(String.self, forKey: .primaryButtonLabel)) ?? ""
        let rawSecondary = (try? container.decodeIfPresent(String.self, forKey: .secondaryButtonLabel)) ?? ""
        let rawIcon = (try? container.decodeIfPresent(String.self, forKey: .icon)) ?? ""

        self = ShieldCopy.fitted(
            title: rawTitle,
            subtitle: rawSubtitle,
            primaryButtonLabel: rawPrimary,
            secondaryButtonLabel: rawSecondary,
            // 空串/占位字符/被写坏的名字都由 `ShieldIcon.sanitize` 统一回退到默认 symbol
            icon: rawIcon
        )
    }

    /// 出口兜底：无论实例来自 `make` / `fitted` / JSON 解码 / 别人手工拼，
    /// 上屏前一律再收一次。`fitted` 幂等，所以不会把合规文案改坏。
    func clamped() -> ShieldCopy {
        ShieldCopy.fitted(
            title: title,
            subtitle: subtitle,
            primaryButtonLabel: primaryButtonLabel,
            secondaryButtonLabel: secondaryButtonLabel,
            icon: icon
        )
    }

    /// 预渲染入口。`purpose` 为空/全空白一律走降级文案（不出现「本想」后面空一格）。
    ///
    /// 渲染期硬规则：
    /// · `.degraded`（技术异常态）**不显示任何用户内容**——目的与余额既不准确也无价值，
    ///   白白扩大暴露面。该分支不读 `purpose` / `remainingText`。
    /// · 其余态的 `purpose` 一律截断到 `ShieldTextLimit.purpose` 字。
    ///
    /// - Parameter showsPurpose: 对应用户设置「屏蔽页显示我的目的」（`settings.showPurposeOnShield`，默认 `true`）。
    ///   关闭时**连新鲜态也不上屏目的**，只保留通用文案；余额不受影响——余额是数字不是文本，
    ///   隐私风险与目的不同级（架构 §7 例外说明）。默认值给了 `true`，因此老的调用点不用改。
    static func make(
        for reason: ShieldReason,
        purpose: String?,
        remainingText: String?,
        showsPurpose: Bool = true
    ) -> ShieldCopy {
        let trimmedPurpose = (purpose ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let safePurpose = showsPurpose
            ? ShieldText.clamp(trimmedPurpose, to: ShieldTextLimit.purpose)
            : ""
        let remainingLine: String? = {
            guard let text = remainingText else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : "余额 \(trimmed)"
        }()

        switch reason {

        case .pactEnded:
            let body: String
            if safePurpose.isEmpty {
                body = "这次时间到了\n要不要再立一次约？"
            } else {
                body = "本想\(safePurpose)\n这次没有超时，很好"
            }
            return fitted(
                title: "Helpe · 约定结束",
                subtitle: body,
                primaryButtonLabel: "再来一次",
                secondaryButtonLabel: "现在不用"
            )

        case .quotaExhausted:
            // 余额在这一态是刻意显示的：它驱动「去赚额度」这个唯一积极出口。
            var second = "去走路或专注一会儿，换回一些"
            if let remainingLine { second = "\(second)（\(remainingLine)）" }
            return fitted(
                title: "Helpe · 额度用尽",
                subtitle: "今天的时间额度已经用完\n\(second)",
                primaryButtonLabel: "去赚额度",
                secondaryButtonLabel: "现在不用"
            )

        case .noPact:
            return fitted(
                title: "Helpe · 已为你拦截",
                subtitle: "先想清楚你要做什么\n再决定要不要打开",
                primaryButtonLabel: "去赚额度",
                secondaryButtonLabel: "现在不用"
            )

        case .degraded:
            return fitted(
                title: "Helpe · 已为你拦截",
                subtitle: "如果这次你刚刚立过约\n请回 Helpe 查看状态",
                primaryButtonLabel: "去赚额度",
                secondaryButtonLabel: "现在不用"
            )
        }
    }

    /// 陈旧 / 未激活态的唯一出口。
    /// **必须隐去目的与余额**：不只是「数字可能过期」——屏蔽页是**会被旁人看到**的界面，
    /// 「本想看前任朋友圈」出现在别人视野里，这个产品就废了。因此这里一个用户数据都不带。
    static func staleFallback() -> ShieldCopy {
        fitted(
            title: "Helpe · 已为你拦截",
            subtitle: "现在打开它需要先立约\n回到 Helpe 用额度换一段时间",
            primaryButtonLabel: "去赚额度",
            secondaryButtonLabel: "现在不用"
        )
    }
}

// MARK: - 快照（写入 state.json，扩展只读）

/// 预渲染快照。**扩展侧永远不做时间计算**（架构 §2.5）：剩余时间在这里就变成字符串。
struct ShieldSnapshot: Codable, Equatable {

    var isActive: Bool
    var reason: ShieldReason
    /// 双套调色板：外观在渲染瞬间才决定
    var dark: ShieldPalette
    var light: ShieldPalette
    var copy: ShieldCopy
    /// 「12 分钟」这类预渲染文本，nil 表示不显示
    var remainingText: String?
    /// 写入时刻，用于陈旧检测
    var renderedAt: Date

    /// 超过这个时长即视为陈旧，改用兜底文案（1 小时）
    static let maximumAge: TimeInterval = 3600

    static func inactive() -> ShieldSnapshot {
        ShieldSnapshot(
            isActive: false,
            reason: .noPact,
            dark: ShieldTheme.dark,
            light: ShieldTheme.light,
            copy: ShieldCopy.staleFallback(),
            remainingText: nil,
            renderedAt: Date(timeIntervalSince1970: 0)
        )
    }

    func isStale(now: Date) -> Bool {
        now.timeIntervalSince(renderedAt) > ShieldSnapshot.maximumAge
    }

    /// 扩展渲染的唯一入口：把「选外观 + 陈旧判定」收敛成一个**纯函数**。
    /// `style` 必须是入参（由扩展传 `UITraitCollection.current.userInterfaceStyle`），
    /// 函数内部**禁止**读 `UITraitCollection.current`——否则就不是纯函数，深浅色两个分支没法做 XCTest。
    ///
    /// 三条出口：
    /// · `.snapshot`         —— 正常，**文案在这里过最后一道 `clamped()`**；
    /// · `.staleSnapshot`    —— 快照 > 1 小时，走脱敏兜底；
    /// · `.inactiveSnapshot` —— 快照本身 `isActive == false` 却仍在渲染，
    ///   说明 INV-3（终结态必屏蔽）被破坏了，这是比「陈旧」严重得多的事故，日志必须能区分。
    func presentation(for style: UIUserInterfaceStyle, now: Date) -> ShieldPresentation {
        let palette = ShieldTheme.palette(for: style)
        guard isActive else {
            return ShieldPresentation(palette: palette, copy: ShieldCopy.staleFallback(), source: .inactiveSnapshot)
        }
        guard !isStale(now: now) else {
            return ShieldPresentation(palette: palette, copy: ShieldCopy.staleFallback(), source: .staleSnapshot)
        }
        return ShieldPresentation(palette: palette, copy: copy.clamped(), source: .snapshot)
    }
}

/// 本次渲染用的是哪份文案。扩展日志按它分桶，线上排查时「陈旧」与「不该渲染」必须可区分。
enum ShieldPresentationSource: String, Equatable {
    /// 快照有效
    case snapshot
    /// 快照超过 `ShieldSnapshot.maximumAge`
    case staleSnapshot
    /// 快照 `isActive == false` 却仍在渲染（INV-3 被破坏的信号）
    case inactiveSnapshot
}

/// 已解析好的渲染参数（扩展直接喂给 `ShieldConfiguration`）。
struct ShieldPresentation: Equatable {
    let palette: ShieldPalette
    let copy: ShieldCopy
    let source: ShieldPresentationSource

    /// true 表示本次是陈旧/未激活的兜底渲染（留痕由扩展写 events 负责）
    var isStale: Bool { source != .snapshot }

    var title: String { copy.title }
    var subtitle: String { copy.subtitle }
    var icon: String { copy.icon }
    var primaryButtonLabel: String { copy.primaryButtonLabel }
    var secondaryButtonLabel: String { copy.secondaryButtonLabel }
}

// MARK: - 扩展侧胶水（示例，放在 ShieldConfigExtension target 里）

/*
import ManagedSettings
import ManagedSettingsUI

final class HelpeShieldConfigurationDataSource: ShieldConfigurationDataSource {

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        // ① 只读 state.json（无锁快路径），② 一次纯函数解析，③ 立刻返回
        let snapshot = HelpeExtensionEnvironment.shared.stateRepository.snapshot().shield
        let presentation = snapshot.presentation(for: UITraitCollection.current.userInterfaceStyle, now: Date())

        return ShieldConfiguration(
            backgroundBlurStyle: .systemThinMaterial,
            backgroundColor: presentation.palette.background,
            icon: ShieldConfiguration.Label(text: presentation.icon, color: presentation.palette.icon),
            title: ShieldConfiguration.Label(text: presentation.title, color: presentation.palette.title),
            subtitle: ShieldConfiguration.Label(text: presentation.subtitle, color: presentation.palette.subtitle),
            primaryButtonLabel: ShieldConfiguration.Label(
                text: presentation.primaryButtonLabel,
                color: presentation.palette.primaryButtonLabel
            ),
            primaryButtonBackgroundColor: presentation.palette.primaryButtonFill,
            secondaryButtonLabel: ShieldConfiguration.Label(
                text: presentation.secondaryButtonLabel,
                color: presentation.palette.secondaryButtonLabel
            )
        )
    }
}
*/
