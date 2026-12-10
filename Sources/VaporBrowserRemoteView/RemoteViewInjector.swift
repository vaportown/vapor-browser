// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import AppKit
import WebKit

/// Injects a viewer's input into one web view. Events go to the web view's own responder
/// methods, never through `NSWindow.sendEvent` or the system event stream, so AppKit's
/// click-to-activate handling never runs and the host's key window and active app stay
/// as they are. Text goes through the text input client as characters. WebKit sends a
/// key-down the page did not handle back through `NSApp.sendEvent`; the key resend guard
/// drops it there, and keys are refused while the guard is not installed.
@MainActor
public final class RemoteViewInjector {
    public enum Outcome: Equatable, Sendable {
        case injected
        case dropped(String)
    }

    public let webView: WKWebView
    public private(set) var geometry: RemoteViewGeometryMap
    private var heldButtons: Set<Int> = []
    private var heldKeys: [String: (RemoteViewKey, RemoteViewModifiers)] = [:]
    private var lastPoint = CGPoint.zero
    private var eventNumber = 0
    private var pointerInside = false
    /// The focused field's kind, from the view script's `focus` message.
    public var focusKind: String?

    public init(webView: WKWebView) {
        self.webView = webView
        geometry = RemoteViewGeometryMap(RemoteViewGeometry(epoch: 1, size: webView.bounds.size))
    }

    /// Resize the web view and start a new geometry epoch.
    public func resize(to size: CGSize) {
        webView.setFrameSize(size)
        geometry.resize(to: size)
    }

    @discardableResult
    public func send(_ message: RemoteViewInputMessage) -> Outcome {
        switch message {
        case let .pointer(x, y, button, modifiers, phase, clickCount, epoch):
            switch geometry.decide(point: CGPoint(x: x, y: y), epoch: epoch, isRelease: phase == .up) {
            case .drop: return .dropped("stale geometry")
            case let .deliver(point): return pointer(point, button: button, modifiers: modifiers, phase: phase, clickCount: clickCount)
            }
        case let .scroll(x, y, dx, dy, precise, phase, momentum, epoch):
            guard case let .deliver(point) = geometry.decide(point: CGPoint(x: x, y: y), epoch: epoch, isRelease: false) else {
                return .dropped("stale geometry")
            }
            return scroll(point, dx: dx, dy: dy, precise: precise, phase: phase, momentum: momentum)
        case let .key(code, key, modifiers, down):
            switch RemoteViewKeyTable.decide(code: code, key: key, modifiers: modifiers) {
            case .dropClipboard: return .dropped("clipboard shortcut")
            case .dropText: return .dropped("text key")
            case .dropUnknown: return .dropped("unknown key")
            case let .inject(known):
                if down { heldKeys[code] = (known, modifiers) } else { heldKeys[code] = nil }
                return keyEvent(known, modifiers: modifiers, down: down)
            }
        case let .text(text):
            textClient.insertText?(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            return .injected
        case let .compose(text, selected, replacement):
            if let reason = RemoteViewTextPolicy.refusal(for: message, focusKind: focusKind) { return .dropped(reason) }
            textClient.setMarkedText?(text, selectedRange: selected,
                                      replacementRange: replacement ?? NSRange(location: NSNotFound, length: 0))
            return .injected
        case .commitComposition:
            if let reason = RemoteViewTextPolicy.refusal(for: message, focusKind: focusKind) { return .dropped(reason) }
            textClient.unmarkText?()
            return .injected
        case .releaseAll:
            for button in heldButtons.sorted() {
                _ = pointer(lastPoint, button: button, modifiers: [], phase: .up, clickCount: 1)
            }
            for (_, held) in heldKeys { _ = keyEvent(held.0, modifiers: held.1, down: false) }
            heldKeys.removeAll()
            return .injected
        }
    }

    /// The web view's `NSTextInputClient` methods, which WKWebView implements without
    /// declaring the conformance in its public header.
    private var textClient: AnyObject { webView }

    private func windowPoint(_ point: CGPoint) -> NSPoint {
        // View points have their origin at the top left, as the page does.
        let flipped = webView.isFlipped ? point : NSPoint(x: point.x, y: webView.bounds.height - point.y)
        return webView.convert(flipped, to: nil)
    }

    private func appKitModifiers(_ modifiers: RemoteViewModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    private func pointer(_ point: CGPoint, button: Int, modifiers: RemoteViewModifiers,
                         phase: RemoteViewPointerPhase, clickCount: Int) -> Outcome {
        guard let window = webView.window else { return .dropped("no window") }
        let type: NSEvent.EventType
        switch (phase, button) {
        case (.move, _): type = heldButtons.contains(0) ? .leftMouseDragged : .mouseMoved
        case (.down, 0): type = .leftMouseDown
        case (.up, 0): type = .leftMouseUp
        case (.down, 2): type = .rightMouseDown
        case (.up, 2): type = .rightMouseUp
        case (.down, _): type = .otherMouseDown
        case (.up, _): type = .otherMouseUp
        }
        eventNumber += 1
        guard let event = NSEvent.mouseEvent(with: type, location: windowPoint(point),
                                             modifierFlags: appKitModifiers(modifiers),
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil,
                                             eventNumber: eventNumber, clickCount: phase == .move ? 0 : clickCount,
                                             pressure: phase == .down ? 1 : 0) else { return .dropped("event") }
        lastPoint = point
        switch type {
        case .mouseMoved: moved(event)
        case .leftMouseDragged: webView.mouseDragged(with: event)
        case .leftMouseDown: heldButtons.insert(0); webView.mouseDown(with: event)
        case .leftMouseUp: heldButtons.remove(0); webView.mouseUp(with: event)
        case .rightMouseDown: heldButtons.insert(2); webView.rightMouseDown(with: event)
        case .rightMouseUp: heldButtons.remove(2); webView.rightMouseUp(with: event)
        case .otherMouseDown: heldButtons.insert(button); webView.otherMouseDown(with: event)
        default: heldButtons.remove(button); webView.otherMouseUp(with: event)
        }
        return .injected
    }

    /// WebKit takes mouse moves from the owner of its tracking area, not from the view's own
    /// responder method, so hover follows only a move sent there. The owner is reached
    /// through `NSTrackingArea.owner`; no system event is posted.
    private func moved(_ event: NSEvent) {
        guard let owner = webView.trackingAreas.first(where: { $0.options.contains(.mouseMoved) })?.owner as AnyObject? else {
            webView.mouseMoved(with: event)
            return
        }
        let inside = webView.bounds.contains(webView.convert(event.locationInWindow, from: nil))
        if pointerInside, !inside, let exited = NSEvent.enterExitEvent(with: .mouseExited, location: event.locationInWindow,
                                                                      modifierFlags: [], timestamp: event.timestamp,
                                                                      windowNumber: event.windowNumber, context: nil,
                                                                      eventNumber: eventNumber, trackingNumber: 0, userData: nil) {
            owner.mouseExited?(with: exited)
            pointerInside = false
            return
        }
        if !pointerInside, inside, let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: event.locationInWindow,
                                                                 modifierFlags: [], timestamp: event.timestamp,
                                                                 windowNumber: event.windowNumber, context: nil,
                                                                 eventNumber: eventNumber, trackingNumber: 0, userData: nil) {
            owner.mouseEntered?(with: entered)
            pointerInside = true
        }
        owner.mouseMoved?(with: event)
    }

    private func scroll(_ point: CGPoint, dx: Double, dy: Double, precise: Bool,
                        phase: RemoteViewScrollPhase, momentum: RemoteViewScrollPhase) -> Outcome {
        guard webView.window != nil,
              let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                               wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
        else { return .dropped("event") }
        // An NSEvent made from a CGEvent has no window, so AppKit reports its screen
        // location as its window location. Place it so that location is the target point.
        let target = windowPoint(point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: target.x, y: primaryHeight - target.y)
        if precise {
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        }
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Self.phaseValue(phase))
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Self.momentumValue(momentum))
        guard let event = NSEvent(cgEvent: cg) else { return .dropped("event") }
        webView.scrollWheel(with: event)
        return .injected
    }

    // kCGScrollPhase values: began 1, changed 2, ended 4, cancelled 8, may begin 128.
    private static func phaseValue(_ phase: RemoteViewScrollPhase) -> Int64 {
        switch phase {
        case .none: 0
        case .began: 1
        case .changed: 2
        case .ended: 4
        case .cancelled: 8
        case .mayBegin: 128
        }
    }

    // kCGMomentumScrollPhase values: begin 1, continue 2, end 3.
    private static func momentumValue(_ phase: RemoteViewScrollPhase) -> Int64 {
        switch phase {
        case .began: 1
        case .changed: 2
        case .ended, .cancelled: 3
        case .none, .mayBegin: 0
        }
    }

    private func keyEvent(_ key: RemoteViewKey, modifiers: RemoteViewModifiers, down: Bool) -> Outcome {
        guard let window = webView.window else { return .dropped("no window") }
        guard RemoteViewKeyResendGuard.isInstalled else { return .dropped("key resend guard not installed") }
        let flags = appKitModifiers(modifiers)
        let characters = flags.contains(.control) ? Self.controlCharacters(key.characters) : key.characters
        guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: key.characters,
                                           isARepeat: false, keyCode: key.virtualKeyCode) else { return .dropped("event") }
        RemoteViewKeyResendGuard.register(event)
        if down { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
        return .injected
    }

    /// Control with a letter produces the ASCII control character, as a keyboard does.
    private static func controlCharacters(_ characters: String) -> String {
        guard characters.count == 1, let scalar = characters.unicodeScalars.first,
              ("a"..."z").contains(Character(scalar)) else { return characters }
        return String(UnicodeScalar(UInt8(scalar.value - 96)))
    }
}
#endif
