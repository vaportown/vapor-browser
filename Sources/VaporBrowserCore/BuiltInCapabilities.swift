// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Starter site capability packages shipped with Vapor Browser for builder operations.
/// Loaded from bundled 3-file packages (`manifest.json`, `project.js`, `fixtures.json`)
/// indexed by `BuiltInCapabilities/catalog.json`.
public enum BuiltInCapabilities {
    #if canImport(Darwin)
    private final class BundleMarker: NSObject {}
    #endif

    private struct CatalogIndex: Decodable {
        let schemaVersion: Int
        let capabilities: [String]
    }

    private struct LoadedCatalog: Sendable {
        let ordered: [CapabilityPackage]
        let byId: [String: CapabilityPackage]
    }

    /// A named starter needs just one package. Keep its validated directory
    /// and decoded contents together even if another caller is loading all.
    private final class Starter: @unchecked Sendable {
        private let id: CapabilityId
        private let directory: URL
        private let lock = NSLock()
        private var cached: CapabilityPackage?

        init(_ id: CapabilityId, root: URL) {
            self.id = id
            self.directory = root
                .appendingPathComponent(id.domain, isDirectory: true)
                .appendingPathComponent(id.rawValue, isDirectory: true)
        }

        func load() -> CapabilityPackage {
            lock.withLock {
                if let cached { return cached }
                do {
                    let package = try CapabilityPackage.loadFromDirectory(directory, source: .builtIn)
                    guard package.manifest.id == id else {
                        preconditionFailure("Built-in capability directory '\(id.rawValue)' contains manifest id '\(package.manifest.id.rawValue)'.")
                    }
                    cached = package
                    return package
                } catch {
                    preconditionFailure("Failed loading built-in capability '\(id.rawValue)': \(error)")
                }
            }
        }
    }

    private static let starters = loadIndex()
    // Both the store and the CLI still validate every package on first use.
    // Load independent entries concurrently, then return them in index order.
    private static let catalog: LoadedCatalog = {
        let entries = starters.ordered
        DispatchQueue.concurrentPerform(iterations: entries.count) { _ = entries[$0].load() }
        let ordered = entries.map { $0.load() }
        let byId = Dictionary(uniqueKeysWithValues: ordered.map { ($0.manifest.id.rawValue, $0) })
        return LoadedCatalog(ordered: ordered, byId: byId)
    }()

    public static var all: [CapabilityPackage] {
        catalog.ordered
    }

    public static func package(id: String) -> CapabilityPackage? {
        catalog.byId[id]
    }

    // MARK: - Named Starter Accessors

    public static var xTimelineReadV1: CapabilityPackage { requirePackage("x.timeline.read@1") }
    public static var xThreadReadV1: CapabilityPackage { requirePackage("x.thread.read@1") }
    public static var xBookmarksReadV1: CapabilityPackage { requirePackage("x.bookmarks.read@1") }
    public static var xSearchReadV1: CapabilityPackage { requirePackage("x.search.read@1") }
    public static var xProfileReadV1: CapabilityPackage { requirePackage("x.profile.read@1") }
    public static var xNotificationsReadV1: CapabilityPackage { requirePackage("x.notifications.read@1") }
    public static var xPostCreateV1: CapabilityPackage { requirePackage("x.post.create@1") }
    public static var xReplyCreateV1: CapabilityPackage { requirePackage("x.reply.create@1") }
    public static var xPostQuoteV1: CapabilityPackage { requirePackage("x.post.quote@1") }
    public static var xPostEngageV1: CapabilityPackage { requirePackage("x.post.engage@1") }
    public static var xPostDeleteV1: CapabilityPackage { requirePackage("x.post.delete@1") }
    public static var xDmInboxReadV1: CapabilityPackage { requirePackage("x.dm.inbox.read@1") }
    public static var xDmThreadReadV1: CapabilityPackage { requirePackage("x.dm.thread.read@1") }
    public static var xDmSendV1: CapabilityPackage { requirePackage("x.dm.send@1") }
    public static var xProfileRelationsReadV1: CapabilityPackage { requirePackage("x.profile.relations.read@1") }
    public static var xUserFollowV1: CapabilityPackage { requirePackage("x.user.follow@1") }
    public static var xUserModerateV1: CapabilityPackage { requirePackage("x.user.moderate@1") }
    public static var xThreadCreateV1: CapabilityPackage { requirePackage("x.thread.create@1") }
    public static var xAnalyticsReadV1: CapabilityPackage { requirePackage("x.analytics.read@1") }
    public static var xListsReadV1: CapabilityPackage { requirePackage("x.lists.read@1") }
    public static var xListTimelineReadV1: CapabilityPackage { requirePackage("x.list.timeline.read@1") }
    public static var xDmRequestRespondV1: CapabilityPackage { requirePackage("x.dm.request.respond@1") }

    public static var linkedInFeedReadV1: CapabilityPackage { requirePackage("linkedin.feed.read@1") }
    public static var linkedInPostReadV1: CapabilityPackage { requirePackage("linkedin.post.read@1") }
    public static var linkedInProfileReadV1: CapabilityPackage { requirePackage("linkedin.profile.read@1") }
    public static var linkedInSearchReadV1: CapabilityPackage { requirePackage("linkedin.search.read@1") }
    public static var linkedInNotificationsReadV1: CapabilityPackage { requirePackage("linkedin.notifications.read@1") }
    public static var linkedInPostCreateV1: CapabilityPackage { requirePackage("linkedin.post.create@1") }
    public static var linkedInCommentCreateV1: CapabilityPackage { requirePackage("linkedin.comment.create@1") }
    public static var linkedInPostRepostV1: CapabilityPackage { requirePackage("linkedin.post.repost@1") }
    public static var linkedInPostEngageV1: CapabilityPackage { requirePackage("linkedin.post.engage@1") }
    public static var linkedInPostDeleteV1: CapabilityPackage { requirePackage("linkedin.post.delete@1") }
    public static var linkedInDmInboxReadV1: CapabilityPackage { requirePackage("linkedin.dm.inbox.read@1") }
    public static var linkedInDmThreadReadV1: CapabilityPackage { requirePackage("linkedin.dm.thread.read@1") }
    public static var linkedInDmSendV1: CapabilityPackage { requirePackage("linkedin.dm.send@1") }
    public static var linkedInCompanyListV1: CapabilityPackage { requirePackage("linkedin.company.list@1") }
    public static var linkedInCompanyFollowersReadV1: CapabilityPackage { requirePackage("linkedin.company.followers.read@1") }
    public static var linkedInCompanyInvitableReadV1: CapabilityPackage { requirePackage("linkedin.company.invitable.read@1") }
    public static var linkedInCompanyInviteFollowersV1: CapabilityPackage { requirePackage("linkedin.company.invite_followers@1") }
    public static var linkedInCompanyPostCreateV1: CapabilityPackage { requirePackage("linkedin.company.post.create@1") }
    public static var linkedInNetworkConnectionsReadV1: CapabilityPackage { requirePackage("linkedin.network.connections.read@1") }
    public static var linkedInNetworkInvitationsReadV1: CapabilityPackage { requirePackage("linkedin.network.invitations.read@1") }
    public static var linkedInNetworkConnectV1: CapabilityPackage { requirePackage("linkedin.network.connect@1") }
    public static var linkedInNetworkInvitationRespondV1: CapabilityPackage { requirePackage("linkedin.network.invitation.respond@1") }
    public static var linkedInAnalyticsReadV1: CapabilityPackage { requirePackage("linkedin.analytics.read@1") }
    public static var linkedInCompanyPostsReadV1: CapabilityPackage { requirePackage("linkedin.company.posts.read@1") }
    public static var linkedInSavedReadV1: CapabilityPackage { requirePackage("linkedin.saved.read@1") }

    public static var blueskyFeedReadV1: CapabilityPackage { requirePackage("bluesky.feed.read@1") }
    public static var blueskyPostReadV1: CapabilityPackage { requirePackage("bluesky.post.read@1") }
    public static var blueskyProfileReadV1: CapabilityPackage { requirePackage("bluesky.profile.read@1") }
    public static var blueskySearchReadV1: CapabilityPackage { requirePackage("bluesky.search.read@1") }
    public static var blueskyNotificationsReadV1: CapabilityPackage { requirePackage("bluesky.notifications.read@1") }
    public static var blueskyPostCreateV1: CapabilityPackage { requirePackage("bluesky.post.create@1") }
    public static var blueskyThreadCreateV1: CapabilityPackage { requirePackage("bluesky.thread.create@1") }
    public static var blueskyPostEngageV1: CapabilityPackage { requirePackage("bluesky.post.engage@1") }
    public static var blueskyUserFollowV1: CapabilityPackage { requirePackage("bluesky.user.follow@1") }
    public static var blueskyPostDeleteV1: CapabilityPackage { requirePackage("bluesky.post.delete@1") }
    public static var blueskyDmInboxReadV1: CapabilityPackage { requirePackage("bluesky.dm.inbox.read@1") }
    public static var blueskyDmThreadReadV1: CapabilityPackage { requirePackage("bluesky.dm.thread.read@1") }
    public static var blueskyDmSendV1: CapabilityPackage { requirePackage("bluesky.dm.send@1") }

    public static var redditFeedReadV1: CapabilityPackage { requirePackage("reddit.feed.read@1") }
    public static var redditPostReadV1: CapabilityPackage { requirePackage("reddit.post.read@1") }
    public static var redditProfileReadV1: CapabilityPackage { requirePackage("reddit.profile.read@1") }
    public static var redditSearchReadV1: CapabilityPackage { requirePackage("reddit.search.read@1") }
    public static var redditNotificationsReadV1: CapabilityPackage { requirePackage("reddit.notifications.read@1") }
    public static var redditSavedReadV1: CapabilityPackage { requirePackage("reddit.saved.read@1") }
    public static var redditPostCreateV1: CapabilityPackage { requirePackage("reddit.post.create@1") }
    public static var redditCommentCreateV1: CapabilityPackage { requirePackage("reddit.comment.create@1") }
    public static var redditPostEngageV1: CapabilityPackage { requirePackage("reddit.post.engage@1") }
    public static var redditUserFollowV1: CapabilityPackage { requirePackage("reddit.user.follow@1") }
    public static var redditDmInboxReadV1: CapabilityPackage { requirePackage("reddit.dm.inbox.read@1") }
    public static var redditDmThreadReadV1: CapabilityPackage { requirePackage("reddit.dm.thread.read@1") }
    public static var redditDmSendV1: CapabilityPackage { requirePackage("reddit.dm.send@1") }

    public static var substackFeedReadV1: CapabilityPackage { requirePackage("substack.feed.read@1") }
    public static var substackSavedReadV1: CapabilityPackage { requirePackage("substack.saved.read@1") }
    public static var substackPostReadV1: CapabilityPackage { requirePackage("substack.post.read@1") }
    public static var substackProfileReadV1: CapabilityPackage { requirePackage("substack.profile.read@1") }
    public static var substackSearchReadV1: CapabilityPackage { requirePackage("substack.search.read@1") }
    public static var substackNotificationsReadV1: CapabilityPackage { requirePackage("substack.notifications.read@1") }
    public static var substackNotificationsUnreadV1: CapabilityPackage { requirePackage("substack.notifications.unread@1") }
    public static var substackSubscriptionsReadV1: CapabilityPackage { requirePackage("substack.subscriptions.read@1") }
    public static var substackNoteCreateV1: CapabilityPackage { requirePackage("substack.note.create@1") }
    public static var substackNoteEngageV1: CapabilityPackage { requirePackage("substack.note.engage@1") }

    public static var instagramFeedReadV1: CapabilityPackage { requirePackage("instagram.feed.read@1") }
    public static var instagramPostReadV1: CapabilityPackage { requirePackage("instagram.post.read@1") }
    public static var instagramProfileReadV1: CapabilityPackage { requirePackage("instagram.profile.read@1") }
    public static var instagramDmInboxReadV1: CapabilityPackage { requirePackage("instagram.dm.inbox.read@1") }
    public static var instagramDmThreadReadV1: CapabilityPackage { requirePackage("instagram.dm.thread.read@1") }
    public static var instagramDmSendV1: CapabilityPackage { requirePackage("instagram.dm.send@1") }
    public static var instagramPostEngageV1: CapabilityPackage { requirePackage("instagram.post.engage@1") }
    public static var instagramCommentCreateV1: CapabilityPackage { requirePackage("instagram.comment.create@1") }
    public static var instagramUserFollowV1: CapabilityPackage { requirePackage("instagram.user.follow@1") }
    public static var instagramNotificationsReadV1: CapabilityPackage { requirePackage("instagram.notifications.read@1") }
    public static var instagramSavedReadV1: CapabilityPackage { requirePackage("instagram.saved.read@1") }
    public static var instagramSearchReadV1: CapabilityPackage { requirePackage("instagram.search.read@1") }

    public static var threadsFeedReadV1: CapabilityPackage { requirePackage("threads.feed.read@1") }
    public static var threadsPostReadV1: CapabilityPackage { requirePackage("threads.post.read@1") }
    public static var threadsProfileReadV1: CapabilityPackage { requirePackage("threads.profile.read@1") }
    public static var threadsPostCreateV1: CapabilityPackage { requirePackage("threads.post.create@1") }
    public static var threadsCommentCreateV1: CapabilityPackage { requirePackage("threads.comment.create@1") }
    public static var threadsPostEngageV1: CapabilityPackage { requirePackage("threads.post.engage@1") }
    public static var threadsUserFollowV1: CapabilityPackage { requirePackage("threads.user.follow@1") }
    public static var threadsSearchReadV1: CapabilityPackage { requirePackage("threads.search.read@1") }
    public static var threadsNotificationsReadV1: CapabilityPackage { requirePackage("threads.notifications.read@1") }

    public static var ahrefsKeywordsOverviewV1: CapabilityPackage { requirePackage("ahrefs.keywords.overview@1") }
    public static var ahrefsSiteOverviewV1: CapabilityPackage { requirePackage("ahrefs.site.overview@1") }
    public static var ahrefsSiteBacklinksV1: CapabilityPackage { requirePackage("ahrefs.site.backlinks@1") }
    public static var ahrefsSiteRefdomainsV1: CapabilityPackage { requirePackage("ahrefs.site.refdomains@1") }
    public static var ahrefsSiteOrganicKeywordsV1: CapabilityPackage { requirePackage("ahrefs.site.organic_keywords@1") }
    public static var ahrefsSiteTopPagesV1: CapabilityPackage { requirePackage("ahrefs.site.top_pages@1") }
    public static var ahrefsSiteCompetitorsV1: CapabilityPackage { requirePackage("ahrefs.site.competitors@1") }
    public static var ahrefsKeywordsIdeasV1: CapabilityPackage { requirePackage("ahrefs.keywords.ideas@1") }
    public static var ahrefsKeywordsSerpV1: CapabilityPackage { requirePackage("ahrefs.keywords.serp@1") }
    public static var ahrefsRankTrackerReadV1: CapabilityPackage { requirePackage("ahrefs.rank_tracker.read@1") }
    public static var ahrefsSiteAuditIssuesV1: CapabilityPackage { requirePackage("ahrefs.site_audit.issues@1") }
    public static var gscPerformanceQueriesV1: CapabilityPackage { requirePackage("gsc.performance.queries@1") }

    public static var hnFeedReadV1: CapabilityPackage { requirePackage("hn.feed.read@1") }
    public static var hnPostReadV1: CapabilityPackage { requirePackage("hn.post.read@1") }
    public static var hnProfileReadV1: CapabilityPackage { requirePackage("hn.profile.read@1") }
    public static var hnSearchReadV1: CapabilityPackage { requirePackage("hn.search.read@1") }
    public static var hnNotificationsReadV1: CapabilityPackage { requirePackage("hn.notifications.read@1") }
    public static var hnSavedReadV1: CapabilityPackage { requirePackage("hn.saved.read@1") }
    public static var hnCommentCreateV1: CapabilityPackage { requirePackage("hn.comment.create@1") }
    public static var hnPostEngageV1: CapabilityPackage { requirePackage("hn.post.engage@1") }
    public static var hnPostCreateV1: CapabilityPackage { requirePackage("hn.post.create@1") }

    public static var telegramDmInboxReadV1: CapabilityPackage { requirePackage("telegram.dm.inbox.read@1") }
    public static var telegramDmThreadReadV1: CapabilityPackage { requirePackage("telegram.dm.thread.read@1") }
    public static var telegramDmSendV1: CapabilityPackage { requirePackage("telegram.dm.send@1") }

    public static var whatsappDmInboxReadV1: CapabilityPackage { requirePackage("whatsapp.dm.inbox.read@1") }
    public static var whatsappDmThreadReadV1: CapabilityPackage { requirePackage("whatsapp.dm.thread.read@1") }
    public static var whatsappDmSendV1: CapabilityPackage { requirePackage("whatsapp.dm.send@1") }

    public static var tiktokFeedReadV1: CapabilityPackage { requirePackage("tiktok.feed.read@1") }
    public static var tiktokPostReadV1: CapabilityPackage { requirePackage("tiktok.post.read@1") }
    public static var tiktokProfileReadV1: CapabilityPackage { requirePackage("tiktok.profile.read@1") }
    public static var tiktokSearchReadV1: CapabilityPackage { requirePackage("tiktok.search.read@1") }
    public static var tiktokNotificationsReadV1: CapabilityPackage { requirePackage("tiktok.notifications.read@1") }

    static func starter(id: String) -> CapabilityPackage? {
        starters.byId[id]?.load()
    }

    private static func requirePackage(_ id: String) -> CapabilityPackage {
        guard let pkg = starter(id: id) else {
            preconditionFailure("Missing bundled built-in site capability '\(id)'.")
        }
        return pkg
    }

    // MARK: - Bundled 3-File Resource Loader

    /// Resolves the bundled `BuiltInCapabilities` root directory across app bundles, standalone SwiftPM binaries, and XCTest runs.
    public static func bundledRootURL() -> URL? {
        let fm = FileManager.default
        let bundleNames = [
            "vapor-browser_VaporBrowserCore.bundle",
            "vapor-browser_VaporBrowserCore.resources",
        ]

        func candidates(in baseDir: URL) -> [URL] {
            var urls: [URL] = [
                baseDir.appendingPathComponent("BuiltInCapabilities", isDirectory: true),
            ]
            for name in bundleNames {
                let bundleDir = baseDir.appendingPathComponent(name, isDirectory: true)
                urls.append(
                    bundleDir
                        .appendingPathComponent("Contents", isDirectory: true)
                        .appendingPathComponent("Resources", isDirectory: true)
                        .appendingPathComponent("BuiltInCapabilities", isDirectory: true)
                )
                urls.append(bundleDir.appendingPathComponent("BuiltInCapabilities", isDirectory: true))
            }
            return urls
        }

        var searchCandidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            searchCandidates.append(contentsOf: candidates(in: resourceURL))
        }
        if let execDir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            searchCandidates.append(contentsOf: candidates(in: execDir))
            let parentResources = execDir
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
            searchCandidates.append(contentsOf: candidates(in: parentResources))
        }
        #if canImport(Darwin)
        let markerBundle = Bundle(for: BundleMarker.self)
        if let markerResourceURL = markerBundle.resourceURL {
            searchCandidates.append(contentsOf: candidates(in: markerResourceURL))
        }
        let markerBundleDir = markerBundle.bundleURL.deletingLastPathComponent()
        searchCandidates.append(contentsOf: candidates(in: markerBundleDir))
        #endif

        for candidate in searchCandidates {
            let catalogFile = candidate.appendingPathComponent("catalog.json", isDirectory: false)
            if fm.fileExists(atPath: catalogFile.path) {
                return candidate
            }
        }

        if let moduleURL = Bundle.module.url(forResource: "BuiltInCapabilities", withExtension: nil) {
            let catalogFile = moduleURL.appendingPathComponent("catalog.json", isDirectory: false)
            if fm.fileExists(atPath: catalogFile.path) {
                return moduleURL
            }
        }
        return nil
    }

    private static func loadIndex() -> (ordered: [Starter], byId: [String: Starter]) {
        guard let rootURL = bundledRootURL() else {
            preconditionFailure("Unable to locate bundled BuiltInCapabilities resources.")
        }
        let catalogURL = rootURL.appendingPathComponent("catalog.json", isDirectory: false)
        let index: CatalogIndex
        do {
            let data = try Data(contentsOf: catalogURL)
            index = try JSONDecoder().decode(CatalogIndex.self, from: data)
        } catch {
            preconditionFailure("Failed reading BuiltInCapabilities/catalog.json: \(error)")
        }
        guard index.schemaVersion == 1, !index.capabilities.isEmpty else {
            preconditionFailure("Invalid BuiltInCapabilities/catalog.json schemaVersion or empty catalog.")
        }

        var ordered = [Starter]()
        var byId = [String: Starter]()
        for rawId in index.capabilities {
            do {
                let id = try CapabilityId(validating: rawId)
                guard byId[id.rawValue] == nil else {
                    preconditionFailure("Duplicate built-in capability '\(id.rawValue)' in catalog.json.")
                }
                let entry = Starter(id, root: rootURL)
                ordered.append(entry)
                byId[id.rawValue] = entry
            } catch {
                preconditionFailure("Invalid built-in capability id '\(rawId)': \(error)")
            }
        }
        return (ordered, byId)
    }
}
