//
//  ChainHash.swift
//  Shared/Core
//
//  链式哈希（架构 §3.2）：`chainHash_n = SHA256(chainHash_{n-1} ‖ canonical(entry_n))`。
//
//  作用：
//  1. 完整性校验的 **O(1) 版本**（追加剧增，不需要重算历史）；
//  2. 与「余额 == 流水求和」一起构成账本自检双保险；
//  3. 备份导入后可以断言「导入的内容与导出时一致」。
//
//  已知限制（诚实记录，下一轮可选增强）：模型未存 per-entry hash，
//  所以 `verify()` 只能报「链不一致」，无法定位到具体条目（`brokenEntryID` 恒为 nil）。
//

import Foundation
import CryptoKit

enum ChainHash {

    /// 创世哈希（64 个 '0'，与 SHA256 hex 长度一致）
    static let genesis = String(repeating: "0", count: 64)

    /// 字段分隔符（U+001F，不可能出现在我们的字段值里）
    private static let separator = "\u{1F}"

    /// 增量：给定上一条的链尾，算出这一条之后的链尾。
    static func next(previous: String, entry: LedgerEntry) -> String {
        var payload = Data(previous.utf8)
        payload.append(Data(separator.utf8))
        payload.append(canonicalPayload(for: entry))
        return sha256Hex(payload)
    }

    /// 全量重放：把一组流水按给定顺序重放，返回最终链尾。
    static func replay(entries: [LedgerEntry]) -> String {
        var hash = genesis
        for entry in entries {
            hash = next(previous: hash, entry: entry)
        }
        return hash
    }

    /// 逐条重放并返回每一步的链尾（诊断用，代价 O(n)）。
    static func replayTrace(entries: [LedgerEntry]) -> [String] {
        var hash = genesis
        var trace: [String] = []
        trace.reserveCapacity(entries.count)
        for entry in entries {
            hash = next(previous: hash, entry: entry)
            trace.append(hash)
        }
        return trace
    }

    /// 条目的规范化字节。
    /// 用**显式字段拼接**而不是 JSON 编码：字段顺序、浮点格式、键名都不会因模型改动而漂移，
    /// 从而保证「历史条目的哈希永远可复算」。
    static func canonicalPayload(for entry: LedgerEntry) -> Data {
        let fields: [String] = [
            entry.id.uuidString.lowercased(),
            entry.type.rawValue,
            String(entry.amount),
            entry.reason.rawValue,
            JSONCoding.iso8601.string(from: entry.createdAt),
            entry.dateKey,
            entry.idempotencyKey,
            entry.pactID?.uuidString.lowercased() ?? "-"
        ]
        return Data(fields.joined(separator: separator).utf8)
    }

    /// SHA256 hex（小写）
    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 字符串的 SHA256 hex（备份 manifest 的 checksum 用）
    static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }
}
