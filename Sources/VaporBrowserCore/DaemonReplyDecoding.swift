// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

private let replyArrays = CodingUserInfoKey(rawValue: "VaporBrowser.DaemonResult.replyArrays")!

extension DaemonResult {
    /// Only predict types on the CLI's own JSON decoder. Other decoders can
    /// convert keys or accept the same scalar as more than one Swift type.
    package static func decodeReply(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.userInfo[replyArrays] = true
        return try decoder.decode(Self.self, from: data)
    }
}

extension JSONValue {
    static func decodeArray(
        from decoder: Decoder, container: SingleValueDecodingContainer
    ) throws -> [Self]? {
        guard decoder.userInfo[replyArrays] != nil else {
            return try? container.decode([Self].self)
        }
        guard var input = try? decoder.unkeyedContainer() else { return nil }
        if let count = input.count, count < 3 {
            return try? container.decode([Self].self)
        }
        var values: [Self] = []
        if let count = input.count { values.reserveCapacity(count) }

        if !input.isAtEnd { values.append(try input.decode(Self.self)) }

        // A page has many elements with the same fields. Guess the next
        // scalar type from just the preceding item to avoid repeated failed
        // decodes. A miss leaves JSONDecoder at the same array index.
        while !input.isAtEnd {
            let next: Self?
            switch values.last {
            case .string:
                next = (try? input.decode(String.self)).map(Self.string)
            case .bool:
                next = (try? input.decode(Bool.self)).map(Self.bool)
            case .int, .double:
                if let i = try? input.decode(Int64.self) {
                    next = .int(i)
                } else {
                    next = (try? input.decode(Double.self)).map(Self.double)
                }
            case .object(let previous):
                if let object = try? input.nestedContainer(keyedBy: Field.self) {
                    next = try decodeRecord(object, following: previous)
                } else {
                    next = nil
                }
            default:
                next = nil
            }
            guard let next else { break }
            values.append(next)
        }
        // Mixed lists can cost more to predict than to read normally.
        while !input.isAtEnd {
            values.append(try input.decode(Self.self))
        }
        return values
    }

    private struct Field: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private static func decodeRecord(
        _ record: KeyedDecodingContainer<Field>, following previous: [String: Self]
    ) throws -> Self {
        // Always enumerate the current keys, including unknown fields.
        // Never reuse values. Decode integers first even after a fraction.
        let keys = record.allKeys
        var fields = [String: Self](minimumCapacity: keys.count)
        for key in keys {
            let name = key.stringValue
            let field: Self?
            switch previous[name] {
            case .string:
                field = (try? record.decode(String.self, forKey: key)).map(Self.string)
            case .bool:
                field = (try? record.decode(Bool.self, forKey: key)).map(Self.bool)
            case .int, .double:
                if let i = try? record.decode(Int64.self, forKey: key) {
                    field = .int(i)
                } else {
                    field = (try? record.decode(Double.self, forKey: key)).map(Self.double)
                }
            default:
                field = nil
            }
            fields[name] = try field ?? record.decode(Self.self, forKey: key)
        }
        return .object(fields)
    }
}
