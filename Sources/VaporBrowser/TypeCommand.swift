// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import VaporBrowserCore

/// Parse the endpoint alongside the text so a literal after -- can never reroute the command.
func parseTypeCLI(_ args: [String]) -> (url: String?, command: DaemonCommand)? {
    var fields: [String] = []
    var epoch: UInt64?
    var url: String?
    var submit = false
    var tokens = args.makeIterator()
    while let token = tokens.next() {
        if token == "--" {
            guard fields.count == 2, let text = tokens.next(), tokens.next() == nil else { return nil }
            fields.append(text)
            break
        }
        if token == "--submit" {
            guard fields.count == 3, !submit else { return nil }
            submit = true
            continue
        }
        if token.hasPrefix("--") {
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let value = parts.count == 2 ? String(parts[1]) : tokens.next(),
                  !value.isEmpty, !value.hasPrefix("-") else { return nil }
            switch parts[0] {
            case "--url" where url == nil:
                url = value
            case "--epoch" where epoch == nil:
                guard let number = UInt64(value) else { return nil }
                epoch = number
            default:
                return nil
            }
        } else if fields.count < 3 {
            guard fields.count == 2 || (!token.isEmpty && !token.hasPrefix("-")) else { return nil }
            fields.append(token)
        } else {
            // A positional epoch must precede --submit. Never treat --submit 0 as consent.
            guard !submit, epoch == nil, let number = UInt64(token) else { return nil }
            epoch = number
        }
    }
    guard fields.count == 3, let epoch else { return nil }
    return (url, .type(tabId: fields[0], ref: fields[1], text: fields[2], epoch: epoch, submit: submit))
}
