// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore

/// One screen's local results. The table creates views only for visible rows.
struct BrowserHistoryFeed: Sendable {
    enum Screen: Hashable, Sendable {
        case timeline
        case results(String)
        case session(String)
    }

    enum Entry: Sendable, Identifiable {
        case session(HistorySessionSummary)
        case visit(HistoryVisit)

        var id: String {
            switch self {
            case .session(let summary): summary.id
            case .visit(let visit): visit.id
            }
        }
        var sessionID: String {
            switch self {
            case .session(let summary): summary.id
            case .visit(let visit): visit.sessionID
            }
        }
        var page: HistoryVisit? {
            switch self {
            case .session(let summary): summary.lastVisit
            case .visit(let visit): visit
            }
        }
    }

    static let batchSize = 48
    static let rebuildChunkSize = 192 // Includes room for a lookahead under the store's 200-row limit.
    var entries: [Entry] = []
    var pending: [HistoryHandoff] = []
    var context: [String: HistorySessionContext] = [:]
    var icons: [HistoryIcon.Scope: HistoryIcon] = [:]
    var revision: Int64?
    var more = false

    mutating func append(_ batch: Self) {
        entries.append(contentsOf: batch.entries)
        context.merge(batch.context) { _, new in new }
        icons.merge(batch.icons) { _, new in new }
        more = batch.more
    }
}

extension BrowserHistoryStore {
    /// Read on the history actor. With no intervening writes a scroll reads
    /// exactly one page. Rebuild a changed snapshot in bounded chunks so a
    /// new visit can't shift a ranked search past a result.
    func readFeed(_ screen: BrowserHistoryFeed.Screen, source: HistorySource?, depth: Int,
                  continuation: BrowserHistoryFeed.Entry?, revision previous: Int64?,
                  through visibleID: String? = nil) async throws -> BrowserHistoryFeed {
        typealias Feed = BrowserHistoryFeed
        let current = try revision()
        var batch = Feed(revision: current)
        if screen == .timeline { batch.pending = try pendingHandoffs() }
        let extending = continuation != nil && current == previous
        var cursor = extending ? continuation : nil
        let target = extending ? Feed.batchSize : max(Feed.batchSize, depth + (continuation == nil ? 0 : Feed.batchSize))
        let chunk = Feed.rebuildChunkSize
        // A ranked query sorts the entire matching history before applying
        // its offset. Avoid repeating that sort for each screenful on Back.
        // A missing anchor still gets just one ordinary lookahead chunk.
        let window = if case .results = screen { Self.localResultWindow } else { chunk }
        var seen = Set<String>()
        var search: LocalSearch?
        repeat {
            try Task.checkCancellation()
            // New visits may have pushed the saved viewport past the old
            // prefix. Look one chunk farther, even if the result disappeared.
            let extra = batch.entries.count >= target
            if extra {
                guard !extending, let visibleID, !seen.contains(visibleID) else { break }
            }
            let size = extra ? chunk : min(window, target - batch.entries.count)
            let list: [Feed.Entry]
            switch screen {
            case .timeline:
                var after: HistorySessionSummary?
                if case .session(let item) = cursor { after = item }
                list = try timeline(limit: size + 1, source: source, after: after).map(Feed.Entry.session)
            case .results(let query):
                let ranking = search ?? LocalSearch(query: query, source: source)
                search = ranking
                list = try await localResults(ranking, limit: size + 1,
                                              offset: extending ? depth : batch.entries.count).map(Feed.Entry.visit)
            case .session(let id):
                var after: HistoryVisit?
                if case .visit(let item) = cursor { after = item }
                list = try visits(sessionID: id, profile: nil, limit: size + 1, after: after).map(Feed.Entry.visit)
            }
            let additions = list.prefix(size).filter { seen.insert($0.id).inserted }
            batch.entries += additions
            batch.more = list.count > size && !additions.isEmpty
            cursor = additions.last
            if extra { break }
        } while batch.more
        try Task.checkCancellation()
        // Ranking can yield to an index update or a new visit. An offset
        // from the previous revision cannot be appended to the old list.
        // Rebuild once from zero, even when writes are continuous.
        if extending, try revision() != current {
            return try await readFeed(screen, source: source, depth: depth + Feed.batchSize,
                                      continuation: nil, revision: nil, through: visibleID)
        }
        batch.context = (try? localContext(sessionIDs: batch.entries.map(\.sessionID))) ?? [:]
        batch.icons = (try? localIcons(for: batch.entries.compactMap(\.page))) ?? [:]
        try Task.checkCancellation()
        return batch
    }
}
