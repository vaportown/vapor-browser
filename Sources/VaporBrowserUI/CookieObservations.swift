// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import WebKit

@MainActor
public final class CookieObservations {
    public static let shared = CookieObservations(directory: ProfileIndexStore.defaultFileURL()
        .deletingLastPathComponent().appendingPathComponent("cookie-observations", isDirectory: true))

    private let archive: CookieOriginArchive
    private var inventories: [CookieScope: ObservedCookies] = [:]
    public init(directory: URL) { archive = CookieOriginArchive(directory: directory) }

    /// Attach before the first navigation. Ephemeral tabs are never part of a persistent inventory.
    public func track(store: WKWebsiteDataStore, profile: String?) {
        guard store.isPersistent,
              store.identifier == profile.map(StoreId.uuid(for:)),
              profile == nil || (try? StoreId.normalizeProfile(profile)) == profile else { return }
        _ = inventory(scope: CookieScope(profile), store: store)
    }

    public func visit(profile: String?, tabID: String, sessionID: String, url: URL) {
        let inventory = inventories[CookieScope(profile)]
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), !sessionID.isEmpty else {
            inventory?.visits.removeValue(forKey: tabID)
            return
        }
        inventory?.visits[tabID] = CookieVisit(sessionID: sessionID, host: host)
    }

    public func leave(profile: String?, tabID: String) {
        inventories[CookieScope(profile)]?.visits.removeValue(forKey: tabID)
    }

    func availableScopes() -> [CookieScope] {
        let names = Set(ProfileIndexStore(fileURL: ProfileIndexStore.defaultFileURL()).load().map(\.name))
            .union(inventories.keys.compactMap { if case .profile(let name) = $0 { return name }; return nil })
            .union([StoreId.defaultProfile])
        return [.desktop] + names.filter { (try? StoreId.normalizeProfile($0)) == $0 }.sorted().map(CookieScope.profile)
    }

    func inventory(scope: CookieScope, store supplied: WKWebsiteDataStore? = nil) -> ObservedCookies {
        if let cached = inventories[scope] { return cached }
        let store: WKWebsiteDataStore
        if let supplied { store = supplied }
        else {
            switch scope {
            case .desktop: store = .default()
            case .profile(let name): store = WKWebsiteDataStore(forIdentifier: StoreId.uuid(for: name))
            }
        }
        let inventory = ObservedCookies(scope: scope, store: store, archive: archive)
        inventories[scope] = inventory
        return inventory
    }
}

@MainActor
private final class CookieChangeObserver: NSObject, WKHTTPCookieStoreObserver {
    var changed: (() -> Void)?
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { changed?() }
}

@MainActor
final class ObservedCookies {
    let scope: CookieScope
    let store: WKWebsiteDataStore
    let archive: CookieOriginArchive
    var visits: [String: CookieVisit] = [:]
    private(set) var items: [CookieItem] = []
    private(set) var ready = false
    private(set) var saved = true
    var changed: (() -> Void)?
    private var refreshing: Task<Void, Never>?
    private var dirty = false
    private let observer = CookieChangeObserver()
    private let cookieStore: WKHTTPCookieStore

    init(scope: CookieScope, store: WKWebsiteDataStore, archive: CookieOriginArchive) {
        self.scope = scope
        self.store = store
        self.archive = archive
        self.cookieStore = store.httpCookieStore
        observer.changed = { [weak self] in self?.scheduleRefresh() }
        cookieStore.add(observer)
        scheduleRefresh()
    }

    deinit {
        let observer = observer, cookieStore = cookieStore
        Task { @MainActor in cookieStore.remove(observer) }
    }

    func refresh() async {
        scheduleRefresh()
        await refreshing?.value
    }

    private func scheduleRefresh() {
        dirty = true
        guard refreshing == nil else { return }
        refreshing = Task { @MainActor in
            repeat {
                dirty = false
                await collect()
            } while dirty
            refreshing = nil
        }
    }

    private func collect() async {
        let wasSaved = saved
        let started = Date()
        let priorVisits = visits
        var snapshot = CookieItem.group(await store.httpCookieStore.allCookies())
        let known = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.origin.map { (item.observationID, $0) } })
        let ambiguous = Set(items.filter { $0.count > 1 }.map(\.key))
        var candidates: [String: CookieOrigin] = [:]
        for item in snapshot {
            let baseline = !ready || ambiguous.contains(item.key)
            let match = !baseline && priorVisits == visits && item.count == 1 ? Self.relatedVisit(key: item.key, visits: visits) : nil
            candidates[item.observationID] = known[item.observationID] ?? CookieOrigin(firstSeen: started, inBaseline: baseline, visit: match)
        }
        let persisted: [String: CookieOrigin]
        do {
            persisted = try await archive.reconcile(scope: scope, candidates: candidates, observedAt: started)
            saved = true
        } catch {
            persisted = candidates
            saved = false
        }
        for index in snapshot.indices {
            // A newer observation from another process can supersede this WebKit reply.
            if let origin = persisted[snapshot[index].observationID], origin.firstSeen <= started {
                snapshot[index].origin = origin
            }
        }
        let shouldNotify = !ready || items != snapshot || wasSaved != saved
        items = snapshot
        ready = true
        if shouldNotify { changed?() }
    }

    static func relatedVisit(key: CookieKey, visits: [String: CookieVisit]) -> CookieVisit? {
        let matches = visits.values.filter { $0.host == key.host || (key.domain.hasPrefix(".") && $0.host.hasSuffix("." + key.host)) }
        return matches.count == 1 ? matches.first : nil
    }

    /// Only called by the owner-facing view after its native sheet resolves affirmatively.
    /// Resolve identity again at mutation time. WebKit does not expose a portable partition key.
    func delete(_ key: CookieKey) async -> String {
        let matches = await store.httpCookieStore.allCookies().filter { CookieKey($0) == key }
        guard matches.count == 1, let match = matches.first else {
            await refresh()
            return matches.isEmpty ? "This cookie has already been removed." : "WebKit returned multiple matching cookies. Individual removal is unavailable."
        }
        await store.httpCookieStore.deleteCookie(match)
        await refresh()
        return items.contains { $0.key == key } ? "The site still has a matching cookie. It may have been set again." : "Cookie removed."
    }

    func clear() async -> String {
        await store.removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast)
        await refresh()
        return items.isEmpty ? "Cookies cleared from " + scope.title + "." : "Cookies remain in this store. An open site may have set them again."
    }
}
