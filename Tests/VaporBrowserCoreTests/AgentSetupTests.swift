import Foundation
import XCTest
@testable import VaporBrowserCore

final class AgentSetupTests: XCTestCase {
    func testUpsertManagedBlockAppendsAndReplacesIdempotently() {
        let initial = "# Existing Rules\n\nKeep this.\n"
        let first = AgentRulesInstaller.upsertManagedBlock(in: initial)
        XCTAssertTrue(first.contains("# Existing Rules"))
        XCTAssertTrue(first.contains(AgentRulesInstaller.startMarker))
        XCTAssertTrue(first.contains(AgentRulesInstaller.endMarker))

        let second = AgentRulesInstaller.upsertManagedBlock(in: first)
        XCTAssertEqual(first, second)

        let replaced = AgentRulesInstaller.upsertManagedBlock(
            in: first + "\n# Trailing\n",
            block: "\(AgentRulesInstaller.startMarker)\nUPDATED\n\(AgentRulesInstaller.endMarker)"
        )
        XCTAssertTrue(replaced.contains("# Existing Rules"))
        XCTAssertTrue(replaced.contains("UPDATED"))
        XCTAssertTrue(replaced.contains("# Trailing"))
        XCTAssertEqual(replaced.components(separatedBy: AgentRulesInstaller.startMarker).count - 1, 1)
    }

    func testRemoveManagedBlockPreservesSurroundingContent() {
        let doc = "# Top\n\n\(AgentRulesInstaller.managedBlock)\n\n# Bottom\n"
        let cleaned = AgentRulesInstaller.removeManagedBlock(from: doc)
        XCTAssertFalse(cleaned.contains(AgentRulesInstaller.startMarker))
        XCTAssertTrue(cleaned.contains("# Top"))
        XCTAssertTrue(cleaned.contains("# Bottom"))
    }

    func testInstallAutoDetectsInstalledAgentsAndIsIdempotent() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-browser-agent-setup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        // Deliberately omit .codex so auto-detect skips it.

        let dryOutcomes = try AgentRulesInstaller.install(homeDirectory: tmp, dryRun: true)
        XCTAssertEqual(dryOutcomes.first(where: { $0.agent == .claude })?.status, "would-update")
        XCTAssertEqual(dryOutcomes.first(where: { $0.agent == .codex })?.status, "skipped")
        XCTAssertEqual(dryOutcomes.first(where: { $0.agent == .antigravity })?.status, "would-update")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentRuleTarget.claude.instructionsFile(homeDirectory: tmp).path))

        let first = try AgentRulesInstaller.install(homeDirectory: tmp)
        XCTAssertEqual(first.first(where: { $0.agent == .claude })?.status, "updated")
        XCTAssertEqual(first.first(where: { $0.agent == .codex })?.status, "skipped")
        XCTAssertEqual(first.first(where: { $0.agent == .antigravity })?.status, "updated")
        XCTAssertTrue(FileManager.default.fileExists(atPath: AgentRuleTarget.claude.skillFile(homeDirectory: tmp).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: AgentRuleTarget.antigravity.instructionsFile(homeDirectory: tmp).path))

        let second = try AgentRulesInstaller.install(homeDirectory: tmp)
        XCTAssertEqual(second.first(where: { $0.agent == .claude })?.status, "unchanged")
        XCTAssertEqual(second.first(where: { $0.agent == .codex })?.status, "skipped")
        XCTAssertEqual(second.first(where: { $0.agent == .antigravity })?.status, "unchanged")

        // Explicit target installs even when .codex did not previously exist.
        let explicitCodex = try AgentRulesInstaller.install(homeDirectory: tmp, explicitTargets: [.codex])
        XCTAssertEqual(explicitCodex.count, 1)
        XCTAssertEqual(explicitCodex[0].status, "updated")
        XCTAssertTrue(FileManager.default.fileExists(atPath: AgentRuleTarget.codex.instructionsFile(homeDirectory: tmp).path))

        // Uninstall removes managed blocks and SKILL.md cleanly.
        let removed = try AgentRulesInstaller.uninstall(homeDirectory: tmp)
        XCTAssertEqual(removed.first(where: { $0.agent == .claude })?.status, "removed")
        XCTAssertEqual(removed.first(where: { $0.agent == .codex })?.status, "removed")
        XCTAssertEqual(removed.first(where: { $0.agent == .antigravity })?.status, "removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentRuleTarget.claude.skillFile(homeDirectory: tmp).path))
    }

    func testAutoDetectSkipsAntigravityWhenOnlyHomeAgentsFileExists() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-browser-agent-stray-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let strayAgents = tmp.appendingPathComponent("AGENTS.md")
        try "# Cross-agent file\n".write(to: strayAgents, atomically: true, encoding: .utf8)

        let outcomes = try AgentRulesInstaller.install(homeDirectory: tmp)
        XCTAssertEqual(outcomes.first(where: { $0.agent == .antigravity })?.status, "skipped")
        XCTAssertEqual(try String(contentsOf: strayAgents, encoding: .utf8), "# Cross-agent file\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent(".gemini").path))
    }
}
