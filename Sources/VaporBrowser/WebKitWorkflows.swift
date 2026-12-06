import AppKit
import Foundation
import VaporBrowserCore
import VaporBrowserUI

extension WebKitEngine {
    public func listWorkflows(tabId: String) async throws -> JSONValue {
        let tab = try workflowTab(tabId)
        let origin = try LearnedWorkflow.origin(of: tab.webView.url)
        let current = LearnedWorkflow.digest(tab.webView.url?.absoluteString ?? "")
        let workflows = try workflowLibrary.list(profile: tab.profile, origin: origin)
        return .array(workflows.map { workflow in
            .object(["name": .string(workflow.name), "origin": .string(origin), "profile": .string(tab.profile),
                     "steps": .int(Int64(workflow.steps.count)), "inputs": .array(workflow.parameters.map(JSONValue.string)),
                     "matchesPage": .bool(workflow.documentDigest == current)])
        })
    }

    public func teachWorkflow(tabId: String, name: String) async throws -> JSONValue {
        try await withWorkflow(tabId: tabId) { tab, url, origin in
            let path = try self.workflowLibrary.directory(profile: tab.profile, origin: origin, name: name)
            guard !FileManager.default.fileExists(atPath: path.path) else {
                throw WorkflowProblem("This workflow name is already in use on this origin.")
            }
            let scope = "\(name) · \(tab.profile) · \(origin)"
            self.presentWindow(for: tab, message: "Demonstrate the workflow, then choose Return to agent to save it.", resetDefaultIfNil: true)
            defer { tab.handoffSession.returnToAgent() }
            let allowed = await tab.workflowPrompt.ask(in: tab.window, title: "Teach a workflow", detail:
                "\(scope)\n\nDemonstrate button clicks and text fields on this page. Field contents are omitted. Your actions on the website take effect while you teach. Cancel the handoff to discard the demonstration.", accept: "Start teaching")
            guard allowed, !tab.workflowCancelled else { return Self.workflowStatus("cancelled", completed: 0) }
            try self.invalidateWorkflowRefs(tab)
            let document = WorkflowDocument(tab.webView)
            return try await self.inDocument(document, url: url, recording: true) {
                let outcome = await tab.waitForHandoff()
                guard outcome.status == "done", !tab.workflowCancelled else { return Self.workflowStatus("cancelled", completed: 0) }
                let steps = try await document.finishRecording()
                let record = try LearnedWorkflow(name: name, profile: tab.profile, origin: origin,
                                                 documentDigest: LearnedWorkflow.digest(url.absoluteString), steps: steps)
                guard tab.webView.url == url, !tab.workflowCancelled else { throw WorkflowProblem("The teaching page changed.") }
                let dir = try self.workflowLibrary.install(record)
                return .object(["status": .string("learned"), "name": .string(name), "steps": .int(Int64(steps.count)),
                                "inputs": .array(record.parameters.map(JSONValue.string)),
                                "module": .string(dir.appendingPathComponent("transform.js").path)])
            }
        }
    }

    public func runWorkflow(tabId: String, name: String, inputs: [String: String]) async throws -> JSONValue {
        try await withWorkflow(tabId: tabId) { tab, url, origin in
            let (record, module) = try self.workflowLibrary.load(profile: tab.profile, origin: origin, name: name)
            let digest = LearnedWorkflow.digest(url.absoluteString)
            let dir = try self.workflowLibrary.directory(profile: tab.profile, origin: origin, name: name)
            let journal = try WorkflowJournal(directory: dir)
            let context = "\(name) · \(tab.profile) · \(origin)"
            if let pending = try journal.pending() {
                guard pending.plan.scope.profile == tab.profile, pending.plan.scope.origin == origin,
                      pending.plan.scope.subject == record.documentDigest, pending.plan.scope.capability == name else {
                    throw WorkflowProblem("The pending intent belongs to a different workflow scope.")
                }
                self.presentWindow(for: tab, message: "Check the outcome of the previous workflow action.", resetDefaultIfNil: true)
                defer { tab.handoffSession.returnToAgent() }
                let target = record.steps.indices.contains(pending.step) ? record.steps[pending.step].key : "previously recorded control"
                let detail = "\(context)\nStep \(pending.step + 1) · \(target)\n\nInspect the visible account and the result. Verifying this action ends this invocation."
                var evidence: EngramReadback = .unknown
                if await tab.workflowPrompt.ask(in: tab.window, title: "Did the previous action take effect?", detail: detail, accept: "Verified applied") {
                    evidence = .applied
                } else if !tab.workflowCancelled && tab.window.isVisible,
                          await tab.workflowPrompt.ask(in: tab.window, title: "Keep the action pending?", detail:
                            "Choose Cancel if the outcome is uncertain. Only confirm absence after checking the account and target.", accept: "Verified absent") {
                    evidence = .definitivelyAbsent
                }
                guard evidence != .unknown, !tab.workflowCancelled, tab.webView.url == url else {
                    return Self.workflowStatus("needsReview", completed: try journal.progress()?.nextAction ?? 0, pending: pending.step)
                }
                try journal.resolve(pending, scope: pending.plan.scope, evidence: evidence)
                return Self.workflowStatus("reviewed", completed: try journal.progress()?.nextAction ?? 0)
            }
            guard digest == record.documentDigest else { throw WorkflowProblem("Open the same page used to teach this workflow.") }
            guard Set(inputs.keys) == Set(record.parameters), inputs.values.allSatisfy(LearnedWorkflow.displayableValue) else {
                throw WorkflowProblem("Supply the listed input parameters as printable strings of at most 160 UTF-8 bytes.")
            }
            let args = JSONValue.object(inputs.mapValues(JSONValue.string))
            let output = try await Task.detached { try EngramSandbox.transform(module: module, input: args) }.value
            let actions = try record.actions(from: output)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let manifest = String(decoding: try encoder.encode(record), as: UTF8.self)
            let scope = try EngramWriteScope(profile: tab.profile, origin: origin, subject: digest, capability: name,
                                            revision: LearnedWorkflow.digest(manifest + "\n" + module))
            let signatureData = try encoder.encode(JSONValue.object([
                "scope": try .fromEncodable(scope), "inputs": args, "actions": try .fromEncodable(actions),
            ]))
            let signature = LearnedWorkflow.digest(String(decoding: signatureData, as: UTF8.self))
            try self.checkWorkflowTab(tab, url: url)
            self.presentWindow(for: tab, message: "Review the workflow and its target before each action.", resetDefaultIfNil: true)
            defer { tab.handoffSession.returnToAgent() }
            let previous = try journal.progress()
            if let previous, previous.status == .running && previous.signature != signature {
                if await tab.workflowPrompt.ask(in: tab.window, title: "End the interrupted run?", detail:
                    "\(context)\n\nThe saved inputs or module changed. \(previous.nextAction) actions were verified. Ending the previous run discards its remaining steps and sends no actions.", accept: "End previous run") {
                    try journal.abandon(runID: previous.id)
                    return Self.workflowStatus("abandoned", completed: previous.nextAction)
                }
                return Self.workflowStatus("paused", completed: previous.nextAction)
            }
            var replacing: UUID?
            if let previous, previous.status != .running {
                guard await tab.workflowPrompt.ask(in: tab.window, title: "Start another run?", detail:
                    "\(context)\n\nThe previous run ended with \(previous.nextAction) verified actions. Starting again can repeat those effects.", accept: "Start new run") else {
                    return Self.workflowStatus("cancelled", completed: previous.nextAction)
                }
                replacing = previous.id
            }
            try self.checkWorkflowTab(tab, url: url)
            let progress = try journal.begin(signature: signature, actionCount: actions.count, replacing: replacing)
            let document = WorkflowDocument(tab.webView)
            return try await self.inDocument(document, url: url, recording: false) {
                for index in progress.nextAction..<actions.count {
                    let action = actions[index]
                    try self.checkWorkflowTab(tab, url: url)
                    let label = try await document.prepare(record.steps[action.step])
                    let instruction = action.value.map { "Set “\(label)” to “\($0)”" } ?? "You will click “\(label)” on the page."
                    let detail = "\(context)\nStep \(action.step + 1) · \(instruction)\n\nCheck the visible account and target before approving."
                    let request = String(decoding: try encoder.encode(action), as: UTF8.self)
                    let plan = EngramWritePlan(scope: scope, requestDigest: LearnedWorkflow.digest(request), expiresAt: Self.workflowNow + 300_000)
                    var ledger = EngramLedger()
                    try ledger.prepare(plan, now: Self.workflowNow)
                    guard await tab.workflowPrompt.ask(in: tab.window, title: "Approve workflow action", detail: detail, accept: "Approve once") else {
                        if !tab.workflowCancelled, tab.window.isVisible, await tab.workflowPrompt.ask(in: tab.window, title: "End this run?", detail:
                            "\(context)\n\n\(index) actions were verified. End this run to discard its remaining steps. Choose Cancel to keep your place.", accept: "End run") {
                            try journal.abandon(runID: progress.id)
                            return Self.workflowStatus("abandoned", completed: index)
                        }
                        return Self.workflowStatus("paused", completed: index)
                    }
                    try self.checkWorkflowTab(tab, url: url)
                    try ledger.approve(plan, now: Self.workflowNow)
                    try ledger.beginDispatch(id: plan.id, liveScope: scope, requestDigest: LearnedWorkflow.digest(request), now: Self.workflowNow)
                    try self.invalidateWorkflowRefs(tab)
                    let intent = try journal.record(plan, step: action.step, actionIndex: index, ledger: ledger)
                    // From this point a failure is an uncertain outcome. The next invocation only reconciles it.
                    do {
                        let verified: Bool
                        if let value = action.value {
                            try await document.perform(value: value)
                            verified = try await document.verifyFill(value)
                        } else {
                            try await document.armClick()
                            self.presentWindow(for: tab, message: "Click “\(label)” yourself. Check the result, then choose Return to agent.", resetDefaultIfNil: true)
                            let result = await tab.waitForHandoff()
                            if result.status == "done" {
                                verified = try await document.didClick()
                            } else {
                                verified = false
                            }
                        }
                        guard verified, !tab.workflowCancelled, (try? LearnedWorkflow.origin(of: tab.webView.url)) == origin else {
                            return Self.workflowStatus("needsReview", completed: index, pending: action.step)
                        }
                        try journal.resolve(intent, scope: scope, evidence: .applied)
                    } catch {
                        return Self.workflowStatus("needsReview", completed: index, pending: action.step)
                    }
                }
                return Self.workflowStatus("completed", completed: actions.count)
            }
        }
    }

    private func checkWorkflowTab(_ tab: TabHandle, url: URL) throws {
        guard !tab.workflowCancelled, !tab.webView.isLoading, tab.webView.url == url else {
            throw WorkflowProblem("The tab closed, was hidden or changed location. The workflow stopped.")
        }
    }

    private func inDocument<T>(_ document: WorkflowDocument, url: URL, recording: Bool,
                               _ body: @MainActor () async throws -> T) async throws -> T {
        try await document.begin(recording: recording, expectedURL: url.absoluteString)
        do {
            let result = try await body()
            await document.stop()
            return result
        } catch {
            await document.stop()
            throw error
        }
    }

    private static var workflowNow: UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }

    private static func workflowStatus(_ status: String, completed: Int, pending: Int? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["status": .string(status), "completedSteps": .int(Int64(completed))]
        if let pending { fields["pendingStep"] = .int(Int64(pending + 1)) }
        return .object(fields)
    }
}
