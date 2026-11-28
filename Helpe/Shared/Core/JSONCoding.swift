//
//  JSONCoding.swift
//  Shared/Core
//
//  编解码器工厂（架构 §2.3 (a) 的配套）。
//
//  为什么是「工厂方法」而不是 `static let encoder`：
//  `JSONEncoder` / `JSONDecoder` 实例**不是线程安全的**，而我们的调用来自 4 个进程、多条队列，
//  共享单例会埋下随机崩溃。每次新建（微秒级）比共享加锁更安全、更可读。
//
//  关键设置：
//  - `outputFormatting = [.sortedKeys, .withoutEscapingSlashes]` → 字节级稳定，链式哈希依赖它；
//  - 日期用 ISO8601 **带毫秒**（默认 .iso8601 会丢毫秒，导致 round-trip 后 Date 不相等）；
//  - 解码容错策略在类型侧实现（各模型自定义 init(from:)），这里只做统一。
//

import Foundation

enum JSONCoding {

    // MARK: 编码器

    static func encoder(sortedKeys: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = sortedKeys ? [.sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(JSONCoding.iso8601.string(from: date))
        }
        return encoder
    }

    // MARK: 解码器

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = JSONCoding.iso8601.date(from: raw) {
                return date
            }
            if let date = JSONCoding.iso8601NoFraction.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析 ISO8601 日期：\(raw)"
            )
        }
        return decoder
    }

    // MARK: 日期格式（ISO8601DateFormatter 官方声明线程安全）

    static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    static let iso8601NoFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    // MARK: 便捷

    /// 编码并排序键（链式哈希、备份校验都用它，保证同一值 → 同一字节）
    static func canonicalData<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try encoder(sortedKeys: true).encode(value)
        } catch {
            throw AppError.decode(T.self, path: "canonical")
        }
    }

    static func data<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try encoder().encode(value)
        } catch {
            throw AppError.decode(T.self, path: "encode")
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder().decode(T.self, from: data)
        } catch {
            throw AppError.decode(T.self, path: "decode")
        }
    }

    /// 容错解码：失败返回 nil（用于读侧 `.bak` 回退与 selection 降级）
    static func decodeIfPossible<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? decoder().decode(T.self, from: data)
    }

    /// 人类可读的时间串（日志与审计用；不参与任何业务判定）
    static func timestamp(_ date: Date) -> String {
        iso8601.string(from: date)
    }
}
