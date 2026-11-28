//
//  ShieldCopyClampTests.swift
//  HelpeTests
//
//  用途：锁住「超长文案不得上屏」这条不变量。
//
//  为什么必须有一条针对 **解码路径** 的用例：
//  `ShieldCopy` 的 memberwise init 是 private，正常构造只能走 `fitted(...)`（自带截断）。
//  但它是 `Codable`——合成的 `init(from:)` 不经过 private init。而 `state.json` 会跨 App 版本存活，
//  「旧版本写入的超长文案」是真实升级路径。若没有这条用例，回归会以
//  「某次升级后少数用户屏蔽页文字溢出」的形式出现在线上，本地极难复现。
//
//  测试数据刻意用中文与超长串：`ShieldText.clamp` 按**字素簇**计数，
//  用 ASCII 测不出「截断会不会劈开 emoji / 组合字符」。
//

import XCTest
@testable import Helpe

final class ShieldCopyClampTests: XCTestCase {

    // MARK: 解码路径 + 渲染出口

    /// 核心用例（team-lead 指定）：
    /// 手工构造 title 60 字的 JSON → `JSONDecoder` 解出 `ShieldCopy` → 过 `presentation(for:now:)`
    /// → 最终 `title.count <= 18`。
    func testDecodedOverlongCopyIsClampedBeforeRendering() throws {

        let longTitle = String(repeating: "字", count: 60)
        let longSubtitle = String(repeating: "副", count: 80)
        let longPrimary = String(repeating: "去赚额度", count: 6)
        let longSecondary = String(repeating: "现在不用", count: 6)

        // 用字典造 JSON 而不是多行字符串字面量：
        // ① 不怕源码里出现 `"""` 打断逐行引号校验；② 不必手工转义中文引号与换行。
        let payload: [String: Any] = [
            "title": longTitle,
            "subtitle": longSubtitle,
            "primaryButtonLabel": longPrimary,
            "secondaryButtonLabel": longSecondary,
            "icon": "◯"
        ]

        let data = try JSONSerialization.data(withJSONObject: payload)
        let copy = try JSONDecoder().decode(ShieldCopy.self, from: data)

        // ① 解码这一层就已经收敛（自定义 init(from:)）
        XCTAssertLessThanOrEqual(copy.title.count, ShieldTextLimit.title)
        XCTAssertLessThanOrEqual(copy.subtitle.count, ShieldTextLimit.subtitle)
        XCTAssertLessThanOrEqual(copy.primaryButtonLabel.count, ShieldTextLimit.button)
        XCTAssertLessThanOrEqual(copy.secondaryButtonLabel.count, ShieldTextLimit.button)

        // ② 出口这一层再兜一次（唯一上屏路径）
        let presentation = makeSnapshot(copy: copy).presentation(for: .dark, now: Date())

        XCTAssertLessThanOrEqual(presentation.title.count, 18, "屏蔽页标题不得超 18 字")
        XCTAssertLessThanOrEqual(presentation.subtitle.count, 40, "屏蔽页副标题不得超 40 字")
        XCTAssertLessThanOrEqual(presentation.primaryButtonLabel.count, 8, "主按钮文案不得超 8 字")
        XCTAssertLessThanOrEqual(presentation.secondaryButtonLabel.count, 8, "次按钮文案不得超 8 字")
        // 图标位传的是字符「◯」，不是 SF Symbol 名 —— 必须回退成真实 symbol，否则真机上图标空着
        XCTAssertEqual(presentation.icon, ShieldTheme.iconSymbolName)
        XCTAssertEqual(presentation.source, .snapshot)
        XCTAssertFalse(presentation.isStale)
    }

    // MARK: 图标名（必须是真实 SF Symbol 名）

    /// 「◯」不是 symbol 名，`ShieldConfiguration` 会找不到同名 symbol → 图标位空着，
    /// 而且不崩溃、不报错。这条用例锁住「回退到默认 symbol」这个行为。
    func testGlyphCharacterFallsBackToDefaultSymbol() {
        let copy = ShieldCopy.fitted(
            title: "Helpe · 已为你拦截",
            subtitle: "先想清楚你要做什么",
            primaryButtonLabel: "去赚额度",
            secondaryButtonLabel: "现在不用",
            icon: "◯"
        )
        XCTAssertEqual(copy.icon, ShieldTheme.iconSymbolName)
    }

    /// 关键：**绝不产出半个 symbol 名**。
    /// 按长度截断会把 `hand.raised.fill` 截成 `hand.raised.fi`（不存在的符号），
    /// 用户看到的是空图标，而排查时会先怀疑系统、后怀疑自己。
    func testIconSanitizeNeverProducesAHalfSymbolName() {
        // 合法名透传（含首尾空白）
        XCTAssertEqual(ShieldIcon.sanitize("hand.raised.fill"), "hand.raised.fill")
        XCTAssertEqual(ShieldIcon.sanitize("  heart.fill  "), "heart.fill")

        // 任何可能被「截断」出来的结果都不该出现：sanitize 要么原样、要么整体替换
        XCTAssertEqual(ShieldIcon.sanitize("hand.raised.fi"), "hand.raised.fi")
        XCTAssertNotEqual(ShieldIcon.sanitize("hand.raised.fill"), "hand")

        // 非法格式 → 默认值
        XCTAssertEqual(ShieldIcon.sanitize(""), ShieldTheme.iconSymbolName)
        XCTAssertEqual(ShieldIcon.sanitize("   "), ShieldTheme.iconSymbolName)
        XCTAssertEqual(ShieldIcon.sanitize("Hand.Raised"), ShieldTheme.iconSymbolName)
        XCTAssertEqual(ShieldIcon.sanitize("本想看前任朋友圈"), ShieldTheme.iconSymbolName)
        XCTAssertEqual(ShieldIcon.sanitize("hand raised"), ShieldTheme.iconSymbolName)
        XCTAssertEqual(
            ShieldIcon.sanitize(String(repeating: "a", count: ShieldTextLimit.icon + 1)),
            ShieldTheme.iconSymbolName
        )

        // 上限本身必须够放最长的 symbol 名（原值 4 会把 hand.raised.fill 截坏）
        XCTAssertGreaterThanOrEqual(ShieldTextLimit.icon, 30)
    }

    /// 超长文案被截断后必须仍然可读：以「…」收尾且不含换行（换行会把按钮挤出屏幕）。
    func testClampedTitleKeepsEllipsisAndSingleLine() throws {
        let longTitle = String(repeating: "很长的标题", count: 20)
        let payload: [String: Any] = [
            "title": longTitle,
            "subtitle": "一行副标题",
            "primaryButtonLabel": "去赚额度",
            "secondaryButtonLabel": "现在不用",
            "icon": "◯"
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let copy = try JSONDecoder().decode(ShieldCopy.self, from: data)

        XCTAssertTrue(copy.title.hasSuffix("…"))
        XCTAssertFalse(copy.title.contains("\n"))
        XCTAssertEqual(copy.title.count, ShieldTextLimit.title)
    }

    // MARK: 陈旧 / 未激活（隐私）

    /// 陈旧快照必须丢掉全部用户内容（目的、余额都不许出现）。
    func testStaleSnapshotDropsUserContent() {
        let copy = ShieldCopy.make(for: .pactEnded, purpose: "看前任朋友圈", remainingText: "12 分钟")
        let snapshot = makeSnapshot(copy: copy, renderedAt: Date(timeIntervalSinceNow: -3700))

        let presentation = snapshot.presentation(for: .light, now: Date())

        XCTAssertEqual(presentation.source, .staleSnapshot)
        XCTAssertTrue(presentation.isStale)
        XCTAssertFalse(presentation.subtitle.contains("前任"), "陈旧快照不得泄露目的")
        XCTAssertFalse(presentation.subtitle.contains("12 分钟"), "陈旧快照不得显示余额")
    }

    /// `isActive == false` 却仍在渲染 → 必须与「陈旧」区分开（INV-3 被破坏的信号）。
    func testInactiveSnapshotIsDistinguishableFromStale() {
        var snapshot = makeSnapshot(copy: ShieldCopy.make(for: .pactEnded, purpose: "看视频", remainingText: "5 分钟"))
        snapshot.isActive = false

        let presentation = snapshot.presentation(for: .dark, now: Date())

        XCTAssertEqual(presentation.source, .inactiveSnapshot)
        XCTAssertTrue(presentation.isStale)
        XCTAssertFalse(presentation.subtitle.contains("看视频"))
    }

    // MARK: 目的上屏开关（settings.showPurposeOnShield）

    /// 用户关掉「屏蔽页显示我的目的」后，即便快照新鲜也不得出现目的；
    /// 余额不受该开关影响（余额是数字、不是文本，隐私风险不同级）。
    func testPurposeIsHiddenWhenTheUserTurnsTheSwitchOff() {
        let on = ShieldCopy.make(
            for: .pactEnded,
            purpose: "看前任朋友圈",
            remainingText: nil,
            showsPurpose: true
        )
        XCTAssertTrue(on.subtitle.contains("前任"), "开启时应当上屏目的")

        let off = ShieldCopy.make(
            for: .pactEnded,
            purpose: "看前任朋友圈",
            remainingText: nil,
            showsPurpose: false
        )
        XCTAssertFalse(off.subtitle.contains("前任"), "关闭时不得上屏目的")

        let quotaOff = ShieldCopy.make(
            for: .quotaExhausted,
            purpose: "看视频",
            remainingText: "12 分钟",
            showsPurpose: false
        )
        XCTAssertTrue(quotaOff.subtitle.contains("12 分钟"), "余额不受目的开关影响")
    }

    // MARK: 幂等

    /// `fitted` 必须幂等：出口兜底不会把已合规文案越改越短。
    func testFittedIsIdempotent() {
        let once = ShieldCopy.fitted(
            title: "Helpe · 已为你拦截",
            subtitle: "先想清楚你要做什么\n再决定要不要打开",
            primaryButtonLabel: "去赚额度",
            secondaryButtonLabel: "现在不用"
        )
        XCTAssertEqual(once, once.clamped())
    }

    // MARK: 辅助

    private func makeSnapshot(copy: ShieldCopy, renderedAt: Date = Date()) -> ShieldSnapshot {
        ShieldSnapshot(
            isActive: true,
            reason: .noPact,
            dark: ShieldTheme.dark,
            light: ShieldTheme.light,
            copy: copy,
            remainingText: nil,
            renderedAt: renderedAt
        )
    }
}
