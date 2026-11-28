//
//  DeepLink.swift
//  Shared/Platform
//
//  `helpe://` 路由常量与解析。Shield 上点「去赚额度」后，ShieldAction 扩展无法直接打开宿主 App，
//  只能让系统把用户带回 Helpe（下一轮实现），回到 App 后由这里解析意图。
//
//  ⚠️ 只做纯字符串解析，不涉及 UI 与状态；`UIApplication.open` 只在主 App 侧调用。
//

import Foundation

enum DeepLinkRoute: Equatable, Sendable {
    /// `helpe://gate` —— 消费 pendingGate，进入正念门槛
    case gate
    /// `helpe://pact` —— 立约向导
    case pact
    /// `helpe://bank` —— 额度银行
    case bank
    /// `helpe://settings`
    case settings
    /// 未知路由（记录但不崩）
    case unknown(String)
}

enum DeepLink {

    static let scheme = "helpe"

    // MARK: 模板

    static let gateURLString = "\(scheme)://gate"
    static let pactURLString = "\(scheme)://pact"
    static let bankURLString = "\(scheme)://bank"
    static let settingsURLString = "\(scheme)://settings"

    static func url(for route: DeepLinkRoute) -> URL? {
        switch route {
        case .gate: return URL(string: gateURLString)
        case .pact: return URL(string: pactURLString)
        case .bank: return URL(string: bankURLString)
        case .settings: return URL(string: settingsURLString)
        case .unknown(let raw):
            return raw.isEmpty ? nil : URL(string: "\(scheme)://\(raw)")
        }
    }

    // MARK: 解析

    static func parse(_ url: URL) -> DeepLinkRoute? {
        guard url.scheme?.lowercased() == scheme else { return nil }

        // `helpe://gate` → host = "gate"；`helpe:gate` → path = "gate"
        let raw = [url.host, url.path]
            .compactMap { $0 }
            .joined(separator: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()

        switch raw {
        case "", "/": return .unknown("")
        case "gate": return .gate
        case "pact": return .pact
        case "bank": return .bank
        case "settings": return .settings
        default: return .unknown(raw)
        }
    }
}
