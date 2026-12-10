// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import XCTest
@testable import VaporBrowserCore

/// Every case runs against a temporary home; none reads or writes the real one.
final class AgentSetupTests: XCTestCase {
    private var home: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        home = fm.temporaryDirectory
            .appendingPathComponent("vapor-browser-agent-setup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? fm.removeItem(at: home) }
    }

    private func env(_ variables: [String: String] = [:]) -> AgentSetupEnvironment {
        AgentSetupEnvironment(homeDirectory: home, variables: variables)
    }

    private func mkdir(_ relative: String) throws {
        try fm.createDirectory(at: home.appendingPathComponent(relative), withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ text: String, to relative: String) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func outcome(_ outcomes: [AgentSetupOutcome], _ agent: AgentRuleTarget) -> AgentSetupOutcome? {
        outcomes.first(where: { $0.agent == agent })
    }

    // MARK: - Block editing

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

    // MARK: - Paths

    func testDefaultPathsWithoutHarnessVariables() {
        let e = env()
        let h = home.path
        XCTAssertEqual(AgentRuleTarget.claude.instructionsFile(e).path, "\(h)/.claude/CLAUDE.md")
        XCTAssertEqual(AgentRuleTarget.claude.skillFile(e).path, "\(h)/.claude/skills/vapor-browser/SKILL.md")
        XCTAssertEqual(AgentRuleTarget.claude.detectionDirectory(e).path, "\(h)/.claude")
        XCTAssertEqual(AgentRuleTarget.codex.instructionsFile(e).path, "\(h)/.codex/AGENTS.md")
        XCTAssertEqual(AgentRuleTarget.codex.skillFile(e).path, "\(h)/.codex/skills/vapor-browser/SKILL.md")
        XCTAssertEqual(AgentRuleTarget.codex.detectionDirectory(e).path, "\(h)/.codex")
        XCTAssertEqual(AgentRuleTarget.antigravity.instructionsFile(e).path, "\(h)/.gemini/config/rules/vapor-browser.md")
        XCTAssertEqual(AgentRuleTarget.antigravity.skillFile(e).path, "\(h)/.gemini/config/skills/vapor-browser/SKILL.md")
        XCTAssertEqual(AgentRuleTarget.antigravity.detectionDirectory(e).path, "\(h)/.gemini")
    }

    func testHarnessVariablesOverrideClaudeAndCodexDirectories() {
        let claudeDir = home.appendingPathComponent("profiles/claude-work").path
        let codexDir = home.appendingPathComponent("profiles/codex-work").path
        let e = env(["CLAUDE_CONFIG_DIR": claudeDir, "CODEX_HOME": codexDir])
        XCTAssertEqual(AgentRuleTarget.claude.instructionsFile(e).path, "\(claudeDir)/CLAUDE.md")
        XCTAssertEqual(AgentRuleTarget.claude.skillFile(e).path, "\(claudeDir)/skills/vapor-browser/SKILL.md")
        XCTAssertEqual(AgentRuleTarget.claude.detectionDirectory(e).path, claudeDir)
        XCTAssertEqual(AgentRuleTarget.codex.instructionsFile(e).path, "\(codexDir)/AGENTS.md")
        XCTAssertEqual(AgentRuleTarget.codex.skillFile(e).path, "\(codexDir)/skills/vapor-browser/SKILL.md")
        XCTAssertEqual(AgentRuleTarget.codex.detectionDirectory(e).path, codexDir)
        // Antigravity has no such variable.
        XCTAssertEqual(
            AgentRuleTarget.antigravity.instructionsFile(e).path, "\(home.path)/.gemini/config/rules/vapor-browser.md"
        )

        let tilde = env(["CLAUDE_CONFIG_DIR": "~/alt-claude", "CODEX_HOME": "  "])
        XCTAssertEqual(AgentRuleTarget.claude.detectionDirectory(tilde).path, "\(home.path)/alt-claude")
        XCTAssertEqual(AgentRuleTarget.codex.detectionDirectory(tilde).path, "\(home.path)/.codex")
    }

    func testInstallHonorsHarnessVariablesForDetectionAndWrites() throws {
        try mkdir("alt/claude")
        try mkdir("alt/codex")
        // The default directories exist too, and must stay untouched.
        try mkdir(".claude")
        try mkdir(".codex")
        let e = env([
            "CLAUDE_CONFIG_DIR": home.appendingPathComponent("alt/claude").path,
            "CODEX_HOME": home.appendingPathComponent("alt/codex").path,
        ])

        let outcomes = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(outcomes, .claude)?.status, "updated")
        XCTAssertEqual(outcome(outcomes, .codex)?.status, "updated")
        XCTAssertEqual(outcome(outcomes, .antigravity)?.status, "skipped")
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("alt/claude/CLAUDE.md").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("alt/claude/skills/vapor-browser/SKILL.md").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("alt/codex/AGENTS.md").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("alt/codex/skills/vapor-browser/SKILL.md").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: home.appendingPathComponent(".claude").path), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: home.appendingPathComponent(".codex").path), [])

        // A variable that names a missing directory means the harness is not detected.
        let missing = env(["CLAUDE_CONFIG_DIR": home.appendingPathComponent("nope").path])
        let skipped = try AgentRulesInstaller.install(environment: missing, dryRun: true)
        XCTAssertEqual(outcome(skipped, .claude)?.status, "skipped")
    }

    // MARK: - Install, idempotency, uninstall

    func testInstallAutoDetectsInstalledAgentsAndIsIdempotent() throws {
        try mkdir(".claude")
        try mkdir(".gemini")
        // Deliberately omit .codex so auto-detect skips it.
        let e = env()

        let dryOutcomes = try AgentRulesInstaller.install(environment: e, dryRun: true)
        XCTAssertEqual(outcome(dryOutcomes, .claude)?.status, "would-update")
        XCTAssertEqual(outcome(dryOutcomes, .codex)?.status, "skipped")
        XCTAssertEqual(outcome(dryOutcomes, .antigravity)?.status, "would-update")
        XCTAssertFalse(fm.fileExists(atPath: AgentRuleTarget.claude.instructionsFile(e).path))

        let first = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(first, .claude)?.status, "updated")
        XCTAssertEqual(outcome(first, .codex)?.status, "skipped")
        XCTAssertEqual(outcome(first, .antigravity)?.status, "updated")
        XCTAssertEqual(try read(AgentRuleTarget.claude.skillFile(e)), VaporSkillDocument.markdown + "\n")
        XCTAssertEqual(try read(AgentRuleTarget.antigravity.skillFile(e)), VaporSkillDocument.markdown + "\n")
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("AGENTS.md").path))

        let second = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(second, .claude)?.status, "unchanged")
        XCTAssertEqual(outcome(second, .codex)?.status, "skipped")
        XCTAssertEqual(outcome(second, .antigravity)?.status, "unchanged")
        XCTAssertTrue(second.allSatisfy { $0.migrations.isEmpty })

        // An explicit target installs even when .codex did not exist.
        let explicitCodex = try AgentRulesInstaller.install(environment: e, explicitTargets: [.codex])
        XCTAssertEqual(explicitCodex.count, 1)
        XCTAssertEqual(explicitCodex[0].status, "updated")
        XCTAssertTrue(fm.fileExists(atPath: AgentRuleTarget.codex.instructionsFile(e).path))

        let removed = try AgentRulesInstaller.uninstall(environment: e)
        XCTAssertEqual(outcome(removed, .claude)?.status, "removed")
        XCTAssertEqual(outcome(removed, .codex)?.status, "removed")
        XCTAssertEqual(outcome(removed, .antigravity)?.status, "removed")
        for target in AgentRuleTarget.allCases {
            XCTAssertFalse(fm.fileExists(atPath: target.skillFile(e).path), "\(target)")
            XCTAssertFalse(fm.fileExists(atPath: target.skillFile(e).deletingLastPathComponent().path), "\(target)")
        }
        XCTAssertFalse(fm.fileExists(atPath: AgentRuleTarget.antigravity.instructionsFile(e).path))

        let again = try AgentRulesInstaller.uninstall(environment: e)
        XCTAssertTrue(again.allSatisfy { $0.status == "unchanged" })
    }

    func testInstallPreservesPersonContentInClaudeAndCodexFiles() throws {
        let claudeFile = try write("# My rules\n\nKeep me.\n", to: ".claude/CLAUDE.md")
        let e = env()
        _ = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude])
        let installed = try read(claudeFile)
        XCTAssertTrue(installed.hasPrefix("# My rules\n\nKeep me.\n"))
        XCTAssertTrue(installed.contains(AgentRulesInstaller.managedBlock))

        _ = try AgentRulesInstaller.uninstall(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(try read(claudeFile), "# My rules\n\nKeep me.\n")
    }

    func testAntigravityRuleFileStartsWithAlwaysOnFrontmatter() throws {
        try mkdir(".gemini")
        let e = env()
        _ = try AgentRulesInstaller.install(environment: e)
        let ruleURL = AgentRuleTarget.antigravity.instructionsFile(e)
        let rule = try read(ruleURL)
        XCTAssertTrue(rule.hasPrefix("---\ntrigger: always_on\n---\n"))
        XCTAssertTrue(rule.contains(AgentRulesInstaller.managedBlock))
        XCTAssertEqual(rule, AgentRulesInstaller.antigravityRuleDocument)

        // The dedicated file is rewritten in full, even after hand edits.
        try "---\ntrigger: manual\n---\nedited\n".write(to: ruleURL, atomically: true, encoding: .utf8)
        let outcomes = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(outcomes, .antigravity)?.status, "updated")
        XCTAssertEqual(try read(ruleURL), AgentRulesInstaller.antigravityRuleDocument)
    }

    func testAutoDetectSkipsAntigravityWhenOnlyHomeAgentsFileExists() throws {
        let strayAgents = try write("# Cross-agent file\n", to: "AGENTS.md")

        let outcomes = try AgentRulesInstaller.install(environment: env())
        XCTAssertEqual(outcome(outcomes, .antigravity)?.status, "skipped")
        XCTAssertEqual(outcome(outcomes, .antigravity)?.migrations, [])
        XCTAssertEqual(try read(strayAgents), "# Cross-agent file\n")
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent(".gemini").path))
    }

    // MARK: - Migration from earlier versions

    func testMigrationRemovesLegacyHomeBlockAndKeepsOtherContent() throws {
        try mkdir(".gemini")
        let legacy = try write(
            "# Folder rules\n\nKeep this.\n\n\(AgentRulesInstaller.managedBlock)\n\n## Later\n\nAnd this.\n",
            to: "AGENTS.md"
        )
        let e = env()

        let dry = try AgentRulesInstaller.install(environment: e, dryRun: true)
        XCTAssertEqual(outcome(dry, .antigravity)?.migrations, ["would remove the Vapor Browser block from \(legacy.path)"])
        XCTAssertTrue(try read(legacy).contains(AgentRulesInstaller.startMarker))

        let outcomes = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(outcomes, .antigravity)?.migrations, ["removed the Vapor Browser block from \(legacy.path)"])
        XCTAssertEqual(try read(legacy), "# Folder rules\n\nKeep this.\n\n## Later\n\nAnd this.\n")

        let again = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(again, .antigravity)?.status, "unchanged")
        XCTAssertEqual(outcome(again, .antigravity)?.migrations, [])
    }

    func testMigrationDeletesLegacyHomeFileHoldingOnlyOurBlock() throws {
        try mkdir(".gemini")
        let e = env()
        // Bring the new locations up to date first, so the migration alone drives the status.
        _ = try AgentRulesInstaller.install(environment: e)
        let legacy = try write("\n\(AgentRulesInstaller.managedBlock)\n\n", to: "AGENTS.md")

        let dry = try AgentRulesInstaller.install(environment: e, dryRun: true)
        XCTAssertEqual(outcome(dry, .antigravity)?.status, "would-update")
        XCTAssertTrue(fm.fileExists(atPath: legacy.path))

        let outcomes = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(outcomes, .antigravity)?.status, "updated")
        XCTAssertEqual(
            outcome(outcomes, .antigravity)?.migrations,
            ["removed \(legacy.path) (it held only the Vapor Browser block)"]
        )
        XCTAssertFalse(fm.fileExists(atPath: legacy.path))
    }

    func testMigrationRemovesLegacyAntigravitySkillOnlyWhenOurs() throws {
        try mkdir(".gemini")
        let e = env()
        let legacyDir = ".gemini/antigravity-cli/skills/vapor-browser"
        let ours = try write(VaporSkillDocument.markdown + "\n", to: "\(legacyDir)/SKILL.md")

        let outcomes = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(outcomes, .antigravity)?.migrations, ["removed \(ours.path)"])
        XCTAssertFalse(fm.fileExists(atPath: ours.path))
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent(legacyDir).path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent(".gemini/antigravity-cli/skills").path))

        let foreign = try write("---\nname: someone-elses-skill\n---\n\n# Other\n", to: "\(legacyDir)/SKILL.md")
        let notOurs = try AgentRulesInstaller.install(environment: e)
        XCTAssertEqual(outcome(notOurs, .antigravity)?.migrations, [])
        XCTAssertTrue(fm.fileExists(atPath: foreign.path))

        let noFrontmatter = try write("name: vapor-browser\n", to: "\(legacyDir)/SKILL.md")
        _ = try AgentRulesInstaller.install(environment: e)
        XCTAssertTrue(fm.fileExists(atPath: noFrontmatter.path))
    }

    func testLegacyCleanupRunsWhenAntigravityIsNoLongerDetected() throws {
        let legacy = try write(AgentRulesInstaller.managedBlock + "\n", to: "AGENTS.md")
        let outcomes = try AgentRulesInstaller.install(environment: env())
        XCTAssertEqual(outcome(outcomes, .antigravity)?.status, "skipped")
        XCTAssertEqual(outcome(outcomes, .antigravity)?.migrations.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: legacy.path))
    }

    func testUninstallRemovesNewAndLegacyLocations() throws {
        try mkdir(".gemini")
        let e = env()
        _ = try AgentRulesInstaller.install(environment: e, explicitTargets: [.antigravity])
        let legacyHome = try write("# Mine\n\n\(AgentRulesInstaller.managedBlock)\n", to: "AGENTS.md")
        let legacySkill = try write(
            VaporSkillDocument.markdown + "\n", to: ".gemini/antigravity-cli/skills/vapor-browser/SKILL.md"
        )

        let dry = try AgentRulesInstaller.uninstall(environment: e, dryRun: true)
        XCTAssertEqual(outcome(dry, .antigravity)?.status, "would-remove")
        XCTAssertEqual(outcome(dry, .antigravity)?.migrations.count, 2)
        XCTAssertTrue(fm.fileExists(atPath: legacySkill.path))
        XCTAssertTrue(fm.fileExists(atPath: AgentRuleTarget.antigravity.instructionsFile(e).path))

        let removed = try AgentRulesInstaller.uninstall(environment: e)
        XCTAssertEqual(outcome(removed, .antigravity)?.status, "removed")
        XCTAssertEqual(outcome(removed, .antigravity)?.migrations.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: AgentRuleTarget.antigravity.instructionsFile(e).path))
        XCTAssertFalse(fm.fileExists(atPath: AgentRuleTarget.antigravity.skillFile(e).path))
        XCTAssertFalse(fm.fileExists(atPath: legacySkill.path))
        XCTAssertEqual(try read(legacyHome), "# Mine\n")
    }

    func testUninstallKeepsAntigravityRuleFileWithoutOurMarker() throws {
        let ruleFile = try write(
            "---\ntrigger: always_on\n---\nAnother rule\n", to: ".gemini/config/rules/vapor-browser.md"
        )
        let outcomes = try AgentRulesInstaller.uninstall(environment: env(), explicitTargets: [.antigravity])
        XCTAssertEqual(outcomes.first?.status, "unchanged")
        XCTAssertTrue(fm.fileExists(atPath: ruleFile.path))
    }

    func testIsVaporSkillDocument() {
        XCTAssertTrue(AgentRulesInstaller.isVaporSkillDocument(VaporSkillDocument.markdown))
        XCTAssertTrue(AgentRulesInstaller.isVaporSkillDocument("---\r\nname: \"vapor-browser\"\r\n---\r\n"))
        XCTAssertFalse(AgentRulesInstaller.isVaporSkillDocument("---\nname: vapor-browser-extra\n---\n"))
        XCTAssertFalse(AgentRulesInstaller.isVaporSkillDocument("---\ndescription: x\n---\nname: vapor-browser\n"))
        XCTAssertFalse(AgentRulesInstaller.isVaporSkillDocument("# vapor-browser\n"))
    }

    // MARK: - Data safety

    func testInstallSkipsInstructionsFileThatIsNotUTF8() throws {
        try mkdir(".claude")
        let claudeFile = home.appendingPathComponent(".claude/CLAUDE.md")
        let bytes = Data([0x23, 0x20, 0xFF, 0xFE, 0x00, 0xC3, 0x28, 0x0A])
        try bytes.write(to: claudeFile)
        let e = env()

        let dry = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude], dryRun: true)
        XCTAssertEqual(dry.first?.status, "skipped")
        let outcomes = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(outcomes.first?.status, "skipped")
        XCTAssertTrue(outcomes.first?.detail.contains(claudeFile.path) ?? false)
        XCTAssertTrue(outcomes.first?.detail.contains("not UTF-8") ?? false)
        XCTAssertEqual(try Data(contentsOf: claudeFile), bytes)
        XCTAssertFalse(fm.fileExists(atPath: AgentRuleTarget.claude.skillFile(e).path))

        let removed = try AgentRulesInstaller.uninstall(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(removed.first?.status, "unchanged")
        XCTAssertTrue(removed.first?.detail.contains("left unchanged") ?? false)
        XCTAssertEqual(try Data(contentsOf: claudeFile), bytes)
    }

    func testInstallSkipsInstructionsFileThatCannotBeRead() throws {
        let claudeFile = try write("# Private\n", to: ".claude/CLAUDE.md")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: claudeFile.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: claudeFile.path) }
        // Root can read anything; the case only means something for an ordinary user.
        try XCTSkipIf(fm.isReadableFile(atPath: claudeFile.path), "file stays readable for this user")

        let outcomes = try AgentRulesInstaller.install(environment: env(), explicitTargets: [.claude])
        XCTAssertEqual(outcomes.first?.status, "skipped")
        XCTAssertTrue(outcomes.first?.detail.contains("could not be read") ?? false)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: claudeFile.path)
        XCTAssertEqual(try read(claudeFile), "# Private\n")
    }

    func testInstallAndUninstallWriteThroughSymlinkedInstructionsFile() throws {
        try mkdir(".claude")
        let target = try write("# Dotfiles rules\n", to: "dotfiles/CLAUDE.md")
        let link = home.appendingPathComponent(".claude/CLAUDE.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let e = env()

        let outcomes = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(outcomes.first?.status, "updated")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertTrue(try read(target).hasPrefix("# Dotfiles rules\n"))
        XCTAssertTrue(try read(target).contains(AgentRulesInstaller.managedBlock))

        _ = try AgentRulesInstaller.uninstall(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try read(target), "# Dotfiles rules\n")
    }

    func testDanglingSymlinkIsNotReplaced() throws {
        try mkdir(".claude")
        let link = home.appendingPathComponent(".claude/CLAUDE.md")
        let missing = home.appendingPathComponent("dotfiles/missing.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: missing)

        let outcomes = try AgentRulesInstaller.install(environment: env(), explicitTargets: [.claude])
        XCTAssertEqual(outcomes.first?.status, "skipped")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), missing.path)
        XCTAssertFalse(fm.fileExists(atPath: missing.path))
    }

    func testLegacySymlinkHoldingOnlyOurBlockStaysAndTargetIsCleaned() throws {
        try mkdir(".gemini")
        let target = try write("\(AgentRulesInstaller.managedBlock)\n", to: "dotfiles/AGENTS.md")
        let link = home.appendingPathComponent("AGENTS.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let outcomes = try AgentRulesInstaller.install(environment: env())
        XCTAssertEqual(
            outcome(outcomes, .antigravity)?.migrations,
            ["removed the Vapor Browser block from \(link.path)"]
        )
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try read(target), "")
    }

    func testLegacySymlinkWithOtherContentKeepsLinkAndContent() throws {
        let target = try write("# Mine\n\n\(AgentRulesInstaller.managedBlock)\n", to: "dotfiles/AGENTS.md")
        let link = home.appendingPathComponent("AGENTS.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        _ = try AgentRulesInstaller.uninstall(environment: env())
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try read(target), "# Mine\n")
    }

    func testInstallKeepsSkillFileThatIsNotOursAndStillInstallsRules() throws {
        let e = env()
        let foreignText = "---\nname: another-skill\n---\n\n# Other\n"
        let foreign = try write(foreignText, to: ".claude/skills/vapor-browser/SKILL.md")

        let dry = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude], dryRun: true)
        XCTAssertEqual(dry.first?.status, "would-update")
        XCTAssertEqual(dry.first?.detail, "instructions; \(foreign.path) is not the vapor-browser skill; would leave it unchanged")
        XCTAssertFalse(fm.fileExists(atPath: AgentRuleTarget.claude.instructionsFile(e).path))

        let first = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(first.first?.status, "updated")
        XCTAssertEqual(first.first?.detail, "instructions; \(foreign.path) is not the vapor-browser skill; left unchanged")
        XCTAssertTrue(try read(AgentRuleTarget.claude.instructionsFile(e)).contains(AgentRulesInstaller.managedBlock))
        XCTAssertEqual(try read(foreign), foreignText)

        let second = try AgentRulesInstaller.install(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(second.first?.status, "unchanged")
        XCTAssertEqual(second.first?.detail, "Rules already up to date; \(foreign.path) is not the vapor-browser skill; left unchanged")
        XCTAssertEqual(try read(foreign), foreignText)
    }

    func testUninstallKeepsSkillFileThatIsNotOurs() throws {
        let e = env()
        let foreign = try write("---\nname: another-skill\n---\n\n# Other\n", to: ".claude/skills/vapor-browser/SKILL.md")

        let outcomes = try AgentRulesInstaller.uninstall(environment: e, explicitTargets: [.claude])
        XCTAssertEqual(outcomes.first?.status, "unchanged")
        XCTAssertTrue(outcomes.first?.detail.contains("is not the vapor-browser skill") ?? false)
        XCTAssertEqual(try read(foreign), "---\nname: another-skill\n---\n\n# Other\n")

        let ours = try write(VaporSkillDocument.markdown + "\n", to: ".codex/skills/vapor-browser/SKILL.md")
        let removed = try AgentRulesInstaller.uninstall(environment: e, explicitTargets: [.codex])
        XCTAssertEqual(removed.first?.status, "removed")
        XCTAssertFalse(fm.fileExists(atPath: ours.path))
    }

    // MARK: - Wording

    func testInstalledTextFollowsStyleRules() {
        let texts = [("managedBlock", AgentRulesInstaller.managedBlock), ("SKILL.md", VaporSkillDocument.markdown)]
        for (label, text) in texts {
            XCTAssertFalse(text.contains("\u{2014}"), "\(label) contains an em dash")
            let lower = text.lowercased()
            for phrase in ["the owner", "the user", "the human"] {
                XCTAssertFalse(lower.contains(phrase), "\(label) says \(phrase)")
            }
            let words = Set(lower.split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init))
            let banned = [
                "simply", "just", "easily", "seamless", "seamlessly", "robust", "powerful", "clear",
                "really", "genuinely", "leverage", "utilize", "existing", "still",
            ]
            for word in banned {
                XCTAssertFalse(words.contains(word), "\(label) uses banned word \(word)")
            }
        }
        XCTAssertTrue(AgentRulesInstaller.managedBlock.hasPrefix(AgentRulesInstaller.startMarker))
        XCTAssertTrue(AgentRulesInstaller.managedBlock.hasSuffix(AgentRulesInstaller.endMarker))
    }
}
