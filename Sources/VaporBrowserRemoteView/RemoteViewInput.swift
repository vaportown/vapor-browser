// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

#if VAPOR_REMOTE_VIEW_LAB
import CoreGraphics
import Foundation

// Input a remote viewer sends, before it is injected into a web view.
// Nothing here touches AppKit, so the mapping and filtering rules are unit tested
// without a window.

/// Modifier keys, named as UI Events names them.
public struct RemoteViewModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
}

public enum RemoteViewPointerPhase: String, Sendable { case move, down, up }

public enum RemoteViewScrollPhase: String, Sendable { case none, began, changed, ended, cancelled, mayBegin }

/// One input message, stamped with the geometry epoch of the frame the person saw.
public enum RemoteViewInputMessage: Equatable, Sendable {
    /// `button` 0 is the primary button, 2 the secondary.
    case pointer(x: Double, y: Double, button: Int, modifiers: RemoteViewModifiers,
                 phase: RemoteViewPointerPhase, clickCount: Int, epoch: UInt64)
    case scroll(x: Double, y: Double, dx: Double, dy: Double, precise: Bool,
                phase: RemoteViewScrollPhase, momentum: RemoteViewScrollPhase, epoch: UInt64)
    /// `code` is a UI Events `code` value; `key` the viewer's key value. Only keys that are not text.
    case key(code: String, key: String, modifiers: RemoteViewModifiers, down: Bool)
    case text(String)
    /// Marked text from the viewer's input method. `selected` is relative to `text`.
    case compose(text: String, selected: NSRange, replacement: NSRange?)
    /// Commit the current composition.
    case commitComposition
    case releaseAll
}

/// The view's size, counted by an epoch that rises on every resize. It is the view's own
/// counter, separate from the tab epoch that agent snapshots bump for element refs.
public struct RemoteViewGeometry: Equatable, Sendable {
    public var epoch: UInt64
    public var size: CGSize
    public init(epoch: UInt64, size: CGSize) {
        self.epoch = epoch
        self.size = size
    }
}

public enum RemoteViewGeometryDecision: Equatable, Sendable {
    case deliver(CGPoint)
    case drop
}

/// Decides what to do with a pointer or scroll message by the epoch of the frame it was
/// aimed at. A press or a scroll aimed at an older frame lands on content that has moved,
/// so it is dropped. A release is mapped through the frame's own geometry and clamped,
/// so a button pressed before a resize is never left held.
public struct RemoteViewGeometryMap: Sendable {
    public private(set) var current: RemoteViewGeometry
    private var previous: [RemoteViewGeometry] = []
    private let remembered = 8

    public init(_ geometry: RemoteViewGeometry) { current = geometry }

    public mutating func resize(to size: CGSize) {
        previous.append(current)
        if previous.count > remembered { previous.removeFirst(previous.count - remembered) }
        current = RemoteViewGeometry(epoch: current.epoch + 1, size: size)
    }

    public func decide(point: CGPoint, epoch: UInt64, isRelease: Bool) -> RemoteViewGeometryDecision {
        if epoch == current.epoch { return inside(point, current.size) ? .deliver(point) : .drop }
        guard isRelease, let old = previous.last(where: { $0.epoch == epoch }),
              old.size.width > 0, old.size.height > 0 else { return .drop }
        let mapped = CGPoint(x: point.x / old.size.width * current.size.width,
                             y: point.y / old.size.height * current.size.height)
        return .deliver(CGPoint(x: min(max(mapped.x, 0), current.size.width - 1),
                                y: min(max(mapped.y, 0), current.size.height - 1)))
    }

    private func inside(_ point: CGPoint, _ size: CGSize) -> Bool {
        point.x >= 0 && point.y >= 0 && point.x < size.width && point.y < size.height
    }
}

/// A key that the host injects as a key event, with its macOS virtual key code and the
/// characters AppKit attaches to it.
public struct RemoteViewKey: Equatable, Sendable {
    public let virtualKeyCode: UInt16
    public let characters: String
}

public enum RemoteViewKeyDecision: Equatable, Sendable {
    case inject(RemoteViewKey)
    /// Cut, copy, and paste would read or write the host's general pasteboard.
    case dropClipboard
    /// A printable key without Command or Control is text and must arrive as `text`.
    case dropText
    case dropUnknown
}

public enum RemoteViewKeyTable {
    // Function-key characters from NSEvent's function-key range (NSUpArrowFunctionKey and the rest).
    private static func function(_ scalar: UInt32) -> String { String(UnicodeScalar(scalar)!) }

    /// Keys that are not text, by UI Events `code`.
    public static let nonText: [String: RemoteViewKey] = {
        var keys: [String: RemoteViewKey] = [
            "Enter": .init(virtualKeyCode: 0x24, characters: "\r"),
            "NumpadEnter": .init(virtualKeyCode: 0x4C, characters: "\u{3}"),
            "Tab": .init(virtualKeyCode: 0x30, characters: "\t"),
            "Escape": .init(virtualKeyCode: 0x35, characters: "\u{1B}"),
            "Backspace": .init(virtualKeyCode: 0x33, characters: "\u{7F}"),
            "Delete": .init(virtualKeyCode: 0x75, characters: function(0xF728)),
            "ArrowUp": .init(virtualKeyCode: 0x7E, characters: function(0xF700)),
            "ArrowDown": .init(virtualKeyCode: 0x7D, characters: function(0xF701)),
            "ArrowLeft": .init(virtualKeyCode: 0x7B, characters: function(0xF702)),
            "ArrowRight": .init(virtualKeyCode: 0x7C, characters: function(0xF703)),
            "Home": .init(virtualKeyCode: 0x73, characters: function(0xF729)),
            "End": .init(virtualKeyCode: 0x77, characters: function(0xF72B)),
            "PageUp": .init(virtualKeyCode: 0x74, characters: function(0xF72C)),
            "PageDown": .init(virtualKeyCode: 0x79, characters: function(0xF72D)),
        ]
        let functionCodes: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]
        for (index, code) in functionCodes.enumerated() {
            keys["F\(index + 1)"] = .init(virtualKeyCode: code, characters: function(0xF704 + UInt32(index)))
        }
        return keys
    }()

    /// Letter and digit keys by UI Events `code`, for shortcuts with Command or Control.
    public static let printable: [String: RemoteViewKey] = {
        let letters: [(Character, UInt16)] = [
            ("a", 0x00), ("s", 0x01), ("d", 0x02), ("f", 0x03), ("h", 0x04), ("g", 0x05), ("z", 0x06),
            ("x", 0x07), ("c", 0x08), ("v", 0x09), ("b", 0x0B), ("q", 0x0C), ("w", 0x0D), ("e", 0x0E),
            ("r", 0x0F), ("y", 0x10), ("t", 0x11), ("o", 0x1F), ("u", 0x20), ("i", 0x22), ("p", 0x23),
            ("l", 0x25), ("j", 0x26), ("k", 0x28), ("n", 0x2D), ("m", 0x2E),
        ]
        let digits: [UInt16] = [0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
        var keys: [String: RemoteViewKey] = [:]
        for (letter, code) in letters { keys["Key\(letter.uppercased())"] = .init(virtualKeyCode: code, characters: String(letter)) }
        for (digit, code) in digits.enumerated() { keys["Digit\(digit)"] = .init(virtualKeyCode: code, characters: String(digit)) }
        return keys
    }()

    private static let clipboardLetters: Set<String> = ["x", "c", "v"]

    /// Decide whether a key message is injected. The clipboard rule checks both the
    /// physical key and the viewer's key value, so a viewer on another layout cannot
    /// reach cut, copy, or paste through either one.
    public static func decide(code: String, key: String, modifiers: RemoteViewModifiers) -> RemoteViewKeyDecision {
        if modifiers.contains(.command) {
            let letter = key.lowercased()
            if clipboardLetters.contains(letter) || ["KeyX", "KeyC", "KeyV"].contains(code) { return .dropClipboard }
        }
        if let known = nonText[code] { return .inject(known) }
        guard let known = printable[code] else { return .dropUnknown }
        guard modifiers.contains(.command) || modifiers.contains(.control) else { return .dropText }
        // The viewer's key value names the shortcut, so its layout decides, as it does for text.
        let viewerKey = key.lowercased()
        guard viewerKey.count == 1, let scalar = viewerKey.unicodeScalars.first, scalar.isASCII,
              scalar.properties.isAlphabetic || ("0"..."9").contains(viewerKey) else { return .inject(known) }
        return .inject(RemoteViewKey(virtualKeyCode: known.virtualKeyCode, characters: viewerKey))
    }
}

/// Text the host refuses whatever the page would do with it.
public enum RemoteViewTextPolicy {
    /// macOS forces Roman input in a password field, so an input method has nothing to
    /// compose there; a composition into one would put marked text where the person
    /// types a secret. Committed text is allowed. Until the view script has reported the
    /// focused field, the field may be a password field, so compositions are refused.
    public static func refusal(for message: RemoteViewInputMessage, focusKind: String?) -> String? {
        switch message {
        case .compose, .commitComposition:
            switch focusKind {
            case nil: "composition before the focused field is known"
            case "password": "composition into a password field"
            default: nil
            }
        default:
            nil
        }
    }
}

/// When the snapshot source takes its next frame, with no page script: the host paces
/// itself. A burst starts on each input from the controlling viewer, on each change hint,
/// and when a floor check finds a changed thumbnail; during a burst the source snapshots
/// as fast as it can, no faster than `cap`, and the burst ends `quiet` after the last of
/// them. Between bursts a floor check compares a thumbnail every `floorControlling` while
/// a viewer controls, every `floorWatching` otherwise, and sends nothing when it matches.
public struct RemoteViewSnapshotPacer: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Take a frame and send it.
        case frame
        /// Take a frame and send it only if its thumbnail changed.
        case floorCheck
    }

    public let cap: TimeInterval
    public let quiet: TimeInterval
    public let floorControlling: TimeInterval
    public let floorWatching: TimeInterval
    public var controlling: Bool
    public private(set) var burstUntil: TimeInterval?
    public private(set) var last: TimeInterval?

    public init(cap: TimeInterval = 1.0 / 30, quiet: TimeInterval = 0.3, floorControlling: TimeInterval = 0.25,
                floorWatching: TimeInterval = 0.5, controlling: Bool = true) {
        self.cap = cap
        self.quiet = quiet
        self.floorControlling = floorControlling
        self.floorWatching = floorWatching
        self.controlling = controlling
    }

    /// An input from the controlling viewer, or a change hint, at `time`.
    public mutating func poke(at time: TimeInterval) {
        burstUntil = max(burstUntil ?? 0, time + quiet)
    }

    /// When to take the next frame, and what to do with it.
    public func next(now: TimeInterval) -> (at: TimeInterval, step: Step) {
        guard let last else { return (now, .frame) }
        if let until = burstUntil, now < until { return (max(now, last + cap), .frame) }
        return (max(now, last + (controlling ? floorControlling : floorWatching)), .floorCheck)
    }

    /// Record a frame taken at `time`. A changed thumbnail starts a burst, or keeps one going,
    /// so a burst ends only after `quiet` with no input, no hint, and no change.
    public mutating func took(at time: TimeInterval, step: Step, changed: Bool) {
        last = time
        if changed { poke(at: time) }
        if let until = burstUntil, time >= until { burstUntil = nil }
    }
}

/// When the snapshot source takes its next frame. A damage hint asks for a frame at once;
/// while hints keep coming, the interval doubles up to `slowest`; a floor timer checks a
/// thumbnail at `floor` so changes the page script cannot see still show, and a still
/// page sends nothing after its last frame.
public struct RemoteViewFramePacer: Equatable, Sendable {
    public let fastest: TimeInterval
    public let slowest: TimeInterval
    public let floor: TimeInterval
    private(set) var interval: TimeInterval
    private(set) var lastFrame: TimeInterval?
    private(set) var hintPending = false

    public init(fastest: TimeInterval = 1.0 / 60, slowest: TimeInterval = 0.25, floor: TimeInterval = 0.5) {
        self.fastest = fastest
        self.slowest = slowest
        self.floor = floor
        interval = fastest
    }

    public mutating func hint() { hintPending = true }

    /// The time of the next snapshot, and whether it is a floor check that sends a frame
    /// only when the thumbnail changed.
    public func next() -> (at: TimeInterval, floorCheck: Bool) {
        guard let last = lastFrame else { return (0, false) }
        return hintPending ? (last + interval, false) : (last + floor, true)
    }

    /// Record a snapshot taken at `time`. `changed` is false when a floor check found the same thumbnail.
    public mutating func took(at time: TimeInterval, changed: Bool) {
        if hintPending {
            interval = lastFrame.map { time - $0 < interval * 1.5 ? min(interval * 2, slowest) : fastest } ?? fastest
        } else if !changed {
            interval = fastest
        }
        lastFrame = time
        hintPending = false
    }
}
#endif
