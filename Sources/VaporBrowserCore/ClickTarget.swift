// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// A ref always carries its epoch. Coordinates never replace an element check.
public enum ClickTarget: Codable, Equatable, Sendable {
    case element(ref: String, epoch: UInt64)
    case point(x: Double, y: Double)

    init?(ref: String?, epoch: UInt64?, x: Double?, y: Double?) {
        switch (ref, epoch, x, y) {
        case let (ref?, epoch?, nil, nil) where !ref.isEmpty:
            self = .element(ref: ref, epoch: epoch)
        case let (nil, nil, x?, y?) where x.isFinite && y.isFinite:
            self = .point(x: x, y: y)
        default:
            return nil
        }
    }

    init?(arguments: [String: JSONValue]) {
        // Reject extra fields before conversion. A malformed epoch next to a
        // point must not become nil and disappear from the target.
        guard arguments.count == 3, arguments["tabId"] != nil else { return nil }
        self.init(ref: arguments["ref"]?.stringValue, epoch: arguments["epoch"]?.uint64Value,
                  x: arguments["x"]?.doubleValue, y: arguments["y"]?.doubleValue)
    }
}

extension DaemonCommand {
    public static func parseClickCLI(_ args: [String]) -> DaemonCommand? {
        var positionals: [String] = []
        var epoch: UInt64?
        var point: (Double, Double)?
        var hasURL = false
        var pointer = false
        var tokens = args.makeIterator()
        while let token = tokens.next() {
            guard token.hasPrefix("--") else {
                positionals.append(token)
                continue
            }
            if token == "--pointer" {
                guard !pointer else { return nil }
                pointer = true
                continue
            }
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let value = parts.count == 2 ? String(parts[1]) : tokens.next(),
                  !value.isEmpty, !value.hasPrefix("--") else { return nil }
            switch parts[0] {
            case "--url" where !hasURL:
                hasURL = true
            case "--epoch" where epoch == nil:
                guard let number = UInt64(value) else { return nil }
                epoch = number
            case "--xy" where point == nil:
                let pair = value.split(separator: ",", omittingEmptySubsequences: false)
                if pair.count == 2, let x = Double(pair[0].trimmingCharacters(in: .whitespaces)),
                   let y = Double(pair[1].trimmingCharacters(in: .whitespaces)) {
                    point = (x, y)
                } else if parts.count == 1, let x = Double(value), let next = tokens.next(), let y = Double(next) {
                    point = (x, y)
                } else { return nil }
            default:
                return nil
            }
        }
        guard let tab = positionals.first, !tab.isEmpty, positionals.count <= 3 else { return nil }
        if positionals.count == 3 {
            guard epoch == nil, let number = UInt64(positionals[2]) else { return nil }
            epoch = number
        }
        guard let target = ClickTarget(ref: positionals.dropFirst().first, epoch: epoch, x: point?.0, y: point?.1)
        else { return nil }
        if pointer { return .pointerClick(tabId: tab, target: target) }
        switch target {
        case let .element(ref, epoch): return .click(tabId: tab, ref: ref, epoch: epoch)
        case let .point(x, y): return .clickXY(tabId: tab, x: x, y: y)
        }
    }
}
