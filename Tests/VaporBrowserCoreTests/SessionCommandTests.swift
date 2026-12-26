// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import XCTest
@testable import VaporBrowserCore

final class SessionCommandTests: XCTestCase {
    func testSessionListAlwaysNamesAnAgentProfile() throws {
        let id = UUID().uuidString
        let expected = DaemonCommand.sessions(profile: "work", session: id, limit: 5, offset: 2)
        XCTAssertEqual(try SessionCommand.parseCLI(group: "history", args: [
            "sessions", "--profile", "work", "--session", id, "--limit=5", "--offset", "2",
        ]), expected)
        XCTAssertEqual(try SessionCommand.sessions.command([
            "profile": .string("work"), "session": .string(id), "limit": .int(5), "offset": .int(2),
        ]), expected)
        for invalid in [[], ["--profile", " "], ["--profile", "work", "--session", "unknown"],
                        ["--profile", "work", "--desktop"], ["--profile", "work", "--offset", "-1"],
                        ["--profile", "work", "--limit", "101"], ["--profile", "work", "extra"]] {
            XCTAssertThrowsError(try SessionCommand.parseCLI(group: "history", args: ["sessions"] + invalid))
        }
    }

    func testExplicitHistoryScopeAndPagination() throws {
        let expected = DaemonCommand.searchHistory(query: "garden plans", profile: "work", desktop: false, limit: 5, offset: 2)
        XCTAssertEqual(try SessionCommand.parseCLI(group: "history", args: ["search", "--limit=5", "garden plans", "--profile", "work", "--offset", "2"]), expected)
        XCTAssertEqual(try SessionCommand.search.command(["query": .string("garden plans"), "profile": .string("work"), "limit": .int(5), "offset": .int(2)]), expected)
        for options in [[], ["--desktop", "--profile", "work"], ["--limit", "0", "--desktop"], ["--desktop", "--offset", "-1"], ["--desktop", "--unknown", "x"]] {
            XCTAssertThrowsError(try SessionCommand.parseCLI(group: "history", args: ["search", "garden"] + options))
        }
        XCTAssertEqual(try SessionCommand.parseCLI(group: "history", args: ["search", "plants", "--desktop"]), .searchHistory(query: "plants", profile: nil, desktop: true, limit: 30, offset: 0))
    }

    func testHandoffReceiptArguments() throws {
        let id = UUID().uuidString
        XCTAssertEqual(try SessionCommand.parseCLI(group: "handoff", args: ["request", "tab_1", "--message", "Verify the account"]), .requestHandoff(tabId: "tab_1", message: "Verify the account"))
        XCTAssertEqual(try SessionCommand.status.command(["id": .string(id)]), .handoffStatus(id: id))
        XCTAssertThrowsError(try SessionCommand.status.command(["id": .string("tab_1")]))
        XCTAssertThrowsError(try SessionCommand.parseCLI(group: "handoff", args: ["request", "tab_1"]))
    }
}
