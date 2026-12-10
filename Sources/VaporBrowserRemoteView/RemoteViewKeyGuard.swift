// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit

/// Keeps injected key events inside the web view.
///
/// WebKit sends every key-down the page did not handle back through `NSApp.sendEvent`, so
/// the window and the main menu can act on it as on a key typed at the host. For an
/// injected key that would reach the app's menu key equivalents, the Services shortcuts,
/// the find pasteboard, and the host's real key window. The injector registers each event
/// it builds here, and `RemoteViewApplication.sendEvent` drops a registered event before
/// AppKit routes it. The injector refuses keys until the guard is installed.
@MainActor
public enum RemoteViewKeyResendGuard {
    /// Compared by pointer: WebKit hands back the same `NSEvent` object it was given.
    private static let injected = NSHashTable<NSEvent>(options: [.weakMemory, .objectPointerPersonality])
    /// Injected events that came back through `sendEvent` and were dropped.
    public private(set) static var swallowed = 0

    public static var isInstalled: Bool { NSApp is RemoteViewApplication }

    /// Make the shared application a `RemoteViewApplication`. A process that creates its
    /// application as `RemoteViewApplication.shared` needs nothing more; one that already
    /// has a plain `NSApplication` gets its class swapped to the subclass, which adds no
    /// stored state. Returns false for any other application class.
    @discardableResult
    public static func install() -> Bool {
        let app = NSApplication.shared
        if app is RemoteViewApplication { return true }
        guard type(of: app) == NSApplication.self else { return false }
        object_setClass(app, RemoteViewApplication.self)
        return true
    }

    static func register(_ event: NSEvent) { injected.add(event) }

    static func swallow(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp, injected.contains(event) else { return false }
        swallowed += 1
        return true
    }
}

/// The application class a process uses while it can inject keys.
public final class RemoteViewApplication: NSApplication {
    public override func sendEvent(_ event: NSEvent) {
        if RemoteViewKeyResendGuard.swallow(event) { return }
        super.sendEvent(event)
    }
}
#endif
