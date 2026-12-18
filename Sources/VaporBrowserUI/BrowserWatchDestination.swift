// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if DEBUG || (VAPOR_BROWSER_PRIVATE_WATCH && VAPOR_PRIVATE_PAIRED_WATCH && canImport(VaporWatchPairedTransport) && canImport(VaporWatchTransport))
import AppKit

/// Route only. This choice cannot authorize viewing, input, or a later document.
// spec[ref view.browser.pin] spec[ref view.remote.biometric-presence+2]
enum BrowserWatchDestination: Equatable {
    case mac, phone

    @MainActor
    static func choose(_ origin: String, in window: NSWindow, using prompt: WorkflowPrompt,
                       supportsPhoneInput: Bool = false) async -> Self? {
        let limit = supportsPhoneInput ? "Choose what to allow next." : "Your paired iPhone can only watch."
        let choice = await prompt.choose(in: window, title: "Where do you want to watch?",
            detail: "Choose a device to review access to \(origin). \(limit) "
                + "Nothing is shared until you approve this tab.",
            options: ["This Mac", "Paired iPhone"], armAfter: .milliseconds(500))
        switch choice {
        case 0: return .mac
        case 1: return .phone
        default: return nil
        }
    }
}
#endif
