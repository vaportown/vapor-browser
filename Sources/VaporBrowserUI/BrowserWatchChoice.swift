// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if DEBUG || (VAPOR_PRIVATE_TAB_CONTROL && VAPOR_BROWSER_PRIVATE_WATCH && canImport(VaporWatchTransport))
import AppKit

/// Presentation only. Neither choice creates a connection or promotes a running visit.
// spec[ref view.remote.biometric-presence+2] spec[ref view.remote.input-confined]
enum BrowserWatchChoice: Equatable, Sendable {
    case watch
    case tapAndScroll

    @MainActor
    static func review(_ origin: String, in window: NSWindow, using prompt: WorkflowPrompt) async -> Self? {
        let choice = await prompt.choose(in: window, title: "What can Vapor do with this tab?",
            detail: "On this Mac, Vapor can watch \(origin) for up to two minutes. "
                + "If allowed, taps and scrolling last up to 30 seconds. Buttons and links can change your account. "
                + "Typing and file access stay off. Switch to Vapor within a minute and verify it’s you. "
                + "Choose Stop sharing to end access.",
            options: ["Allow watching only", "Allow taps and scrolling"], armAfter: .milliseconds(500))
        switch choice {
        case 0: return .watch
        case 1: return .tapAndScroll
        default: return nil
        }
    }
}
#endif
