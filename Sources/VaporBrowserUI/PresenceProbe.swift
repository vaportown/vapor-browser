// Copyright 2026 Hraness
// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: MIT
//
// Adapted from vaportown/presence (commit c04010476b9828655ef2486a81a72693bec801ea),
// Sources/PresenceSystem/SystemProbe.swift, Devices.swift, Processes.swift and Timed.swift.
//
// MIT License
//
// Copyright (c) 2026 Hraness
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import CoreAudio
import CoreGraphics
import CoreMediaIO
import Darwin
import Foundation
import IOKit.pwr_mgt
import VaporBrowserCore

/// Reads this Mac's presence signals. Every probe runs off the calling thread with a deadline, and
/// none needs a privacy prompt or a TCC grant. Keep one instance so a stuck system service costs
/// at most one waiting thread per probe.
public final class SystemPresenceProbe: @unchecked Sendable {
    private struct Session { var locked: Bool; var onConsole: Bool? }
    private struct Idle { var key: Double; var input: Double }
    private struct Displays { var online: Int; var awake: Int }

    private let session = TimedProbe<Session?>("session") {
        // Nil outside a GUI (Aqua) session, such as over ssh.
        guard let dictionary = CGSessionCopyCurrentDictionary() as? [String: Any] else { return .some(nil) }
        return Session(locked: (dictionary["CGSSessionScreenIsLocked"] as? Bool) ?? false,
                       onConsole: dictionary[kCGSessionOnConsoleKey] as? Bool)
    }

    private let idle = TimedProbe<Idle>("idle") {
        // The HID system state counts hardware input only and needs no Input Monitoring grant.
        let source = CGEventSourceStateID.hidSystemState
        let key = min(
            CGEventSource.secondsSinceLastEventType(source, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(source, eventType: .flagsChanged)
        )
        // kCGAnyInputEventType is ~0.
        let any = CGEventType(rawValue: ~0) ?? .null
        return Idle(key: key, input: CGEventSource.secondsSinceLastEventType(source, eventType: any))
    }

    private let displays = TimedProbe<Displays>("displays") {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
        let online = ids.prefix(Int(count))
        return Displays(online: online.count, awake: online.filter { CGDisplayIsAsleep($0) == 0 }.count)
    }

    private let assertions = TimedProbe<[PresencePowerAssertion]>("assertions") { readAssertions() }
    private let sharing = TimedProbe<Bool>("sharing") { processRunning("screensharingd") }
    private let microphone = TimedProbe<Bool>("microphone") { microphoneInUse(ignoring: getpid()) }
    private let camera = TimedProbe<Bool>("camera") { cameraInUse() }

    public init() {}

    /// Every probe starts at once, so a sample takes as long as its slowest reading, at most
    /// `deviceTimeoutMs`. Blocks the calling thread: call it off the main thread.
    /// - Parameters:
    ///   - probeTimeoutMs: How long to wait for each fast reading before reporting it unknown.
    ///   - deviceTimeoutMs: How long to wait for the microphone and camera flags.
    public func sample(probeTimeoutMs: Int = 300, deviceTimeoutMs: Int = 600) -> PresenceFacts {
        let group = DispatchGroup()
        let readings = Readings()
        func start(_ body: @escaping @Sendable () -> Void) {
            DispatchQueue.global(qos: .userInitiated).async(group: group, execute: body)
        }
        start { [microphone] in readings.update { $0.microphone = microphone.read(timeoutMs: deviceTimeoutMs) } }
        start { [camera] in readings.update { $0.camera = camera.read(timeoutMs: deviceTimeoutMs) } }
        start { [session] in readings.update { $0.session = session.read(timeoutMs: probeTimeoutMs) } }
        start { [idle] in readings.update { $0.idle = idle.read(timeoutMs: probeTimeoutMs) } }
        start { [displays] in readings.update { $0.displays = displays.read(timeoutMs: probeTimeoutMs) } }
        start { [sharing] in readings.update { $0.sharing = sharing.read(timeoutMs: probeTimeoutMs) } }
        start { [assertions] in readings.update { $0.assertions = assertions.read(timeoutMs: probeTimeoutMs) } }
        group.wait()
        let read = readings.value

        var facts = PresenceFacts()
        switch read.session {
        case .none:
            facts.locked = nil
            facts.onConsole = nil
        case .some(.none):
            facts.available = false
            facts.unavailableReason = "no GUI session (over ssh, or no one logged in at the console)"
        case .some(.some(let value)):
            facts.locked = value.locked
            facts.onConsole = value.onConsole
        }
        facts.keyIdleSeconds = read.idle?.key
        facts.inputIdleSeconds = read.idle?.input
        facts.displaysOnline = read.displays?.online
        facts.displaysAwake = read.displays?.awake
        facts.screenSharing = read.sharing
        if let raw = read.assertions {
            // This process's own tabs, and the WebKit helpers it is responsible for, are the agent's video.
            facts.video = PresenceVideoFilter.video(raw, ignoring: [getpid()], processInfo: processInfo)
        } else {
            facts.video = nil
        }
        facts.microphone = read.microphone
        facts.camera = read.camera
        return facts
    }

    private struct Values {
        var session: Session??
        var idle: Idle?
        var displays: Displays?
        var sharing: Bool?
        var assertions: [PresencePowerAssertion]?
        var microphone: Bool?
        var camera: Bool?
    }

    private final class Readings: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = Values()
        func update(_ change: (inout Values) -> Void) { lock.lock(); change(&stored); lock.unlock() }
        var value: Values { lock.lock(); defer { lock.unlock() }; return stored }
    }

    public func report() -> PresenceReport {
        PresenceClassifier.classify(sample())
    }
}

/// Runs one blocking read on its own serial queue and waits for it with a deadline.
///
/// A read that misses its deadline is abandoned, not cancelled: the next call waits for that same
/// read instead of stacking another one behind it, and the caller never waits past the deadline.
private final class TimedProbe<Value>: @unchecked Sendable {
    private final class Pending: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var value: Value?
    }

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Pending?
    private let body: () -> Value?

    init(_ label: String, body: @escaping () -> Value?) {
        queue = DispatchQueue(label: "town.vapor.browser.presence.\(label)", qos: .userInitiated)
        self.body = body
    }

    func read(timeoutMs: Int) -> Value? {
        lock.lock()
        let current: Pending
        if let inFlight = pending {
            current = inFlight
        } else {
            current = Pending()
            pending = current
            queue.async { [self] in
                let value = body()
                lock.lock()
                current.value = value
                if pending === current { pending = nil }
                lock.unlock()
                current.done.signal()
            }
        }
        lock.unlock()
        guard current.done.wait(timeout: .now() + .milliseconds(max(1, timeoutMs))) == .success else { return nil }
        // Let any other waiter on the same read through too.
        current.done.signal()
        lock.lock()
        defer { lock.unlock() }
        return current.value
    }
}

/// User-space power assertions by owning process, as `pmset -g assertions` lists them.
private func readAssertions() -> [PresencePowerAssertion]? {
    var unmanaged: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
          let byPid = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
        return nil
    }
    var found: [PresencePowerAssertion] = []
    for (pid, list) in byPid {
        for entry in list {
            guard let type = entry["AssertType"] as? String else { continue }
            let trueType = entry["AssertionTrueType"] as? String
            found.append(PresencePowerAssertion(
                pid: (entry["AssertPID"] as? NSNumber)?.int32Value ?? pid.int32Value,
                process: entry["Process Name"] as? String,
                type: type,
                trueType: trueType == type ? nil : trueType,
                onBehalfOf: (entry["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value,
                name: entry["AssertName"] as? String
            ))
        }
    }
    return found
}

/// Name, parent, and responsible process of a process, or nil when it is gone or not readable.
private func processInfo(_ pid: Int32) -> PresenceProcess? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    let longName = cString(&info.pbi_name)
    let name = longName.isEmpty ? cString(&info.pbi_comm) : longName
    return PresenceProcess(name: name, ppid: Int32(bitPattern: info.pbi_ppid), responsible: responsiblePID(pid))
}

/// libsystem's `responsibility_get_pid_responsible_for_pid`, looked up at run time because no SDK
/// header declares it. WebKit's media and content processes are launchd children whose responsible
/// process is the app that owns the web view. Nil when the symbol is missing.
private let responsibleLookup: (@convention(c) (pid_t) -> pid_t)? = {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
}()

private func responsiblePID(_ pid: Int32) -> Int32? {
    guard let lookup = responsibleLookup else { return nil }
    let responsible = lookup(pid)
    return responsible > 0 ? responsible : nil
}

/// Whether a process with this short name (`p_comm`) is running: one sysctl over the process table.
private func processRunning(_ name: String) -> Bool? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
    var length = 0
    guard sysctl(&mib, 3, nil, &length, nil, 0) == 0 else { return nil }
    let stride = MemoryLayout<kinfo_proc>.stride
    // The table can grow between the two calls.
    var table = [kinfo_proc](repeating: kinfo_proc(), count: length / stride + 64)
    length = table.count * stride
    guard sysctl(&mib, 3, &table, &length, nil, 0) == 0 else { return nil }
    let wanted = String(name.prefix(Int(MAXCOMLEN)))
    for index in 0..<(length / stride) where cString(&table[index].kp_proc.p_comm) == wanted {
        return true
    }
    return false
}

private func cString<T>(_ tuple: inout T) -> String {
    withUnsafeBytes(of: &tuple) { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        return String(decoding: bytes[..<end], as: UTF8.self)
    }
}

/// Whether another process is recording from a microphone. Reads each CoreAudio client process's
/// `kAudioProcessPropertyIsRunningInput`, which needs no microphone permission and ignores devices
/// that only play sound, such as a headset playing music. This process and the WebKit helpers it is
/// responsible for are skipped. Falls back to the device-wide reading where the process list is missing.
private func microphoneInUse(ignoring ownPID: Int32) -> Bool? {
    if let perProcess = processRecordingInput(ignoring: ownPID) { return perProcess }
    return anyInputDeviceRunning()
}

private func processRecordingInput(ignoring ownPID: Int32) -> Bool? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
    var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    if processes.isEmpty { return false }
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return nil }
    for process in processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
        var input = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var runningSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(process, &input, 0, nil, &runningSize, &running) == noErr, running != 0 else { continue }
        var pidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var pidSize = UInt32(MemoryLayout<pid_t>.size)
        if AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr, pid > 0 {
            if pid == ownPID || responsiblePID(pid) == ownPID { continue }
        }
        return true
    }
    return false
}

/// Whether any audio input device is running in any process. Reads
/// `kAudioDevicePropertyDeviceIsRunningSomewhere`, which says a device is open, not what it hears,
/// and needs no microphone permission. Nil when CoreAudio fails.
private func anyInputDeviceRunning() -> Bool? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
    let count = Int(size) / MemoryLayout<AudioObjectID>.size
    if count == 0 { return false }
    var devices = [AudioObjectID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
    for device in devices.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
        var streams = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamBytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamBytes) == noErr, streamBytes > 0 else { continue }
        var running = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var valueSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(device, &running, 0, nil, &valueSize, &value) == noErr, value != 0 {
            return true
        }
    }
    return false
}

/// Whether any camera is running in any process. Reads `kCMIODevicePropertyDeviceIsRunningSomewhere`,
/// which needs no camera permission. Nil when CoreMediaIO fails.
private func cameraInUse() -> Bool? {
    var address = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
    )
    let system = CMIOObjectID(kCMIOObjectSystemObject)
    var size: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0 else { return nil }
    let count = Int(size) / MemoryLayout<CMIOObjectID>.size
    if count == 0 { return false }
    var devices = [CMIOObjectID](repeating: 0, count: count)
    var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return nil }
    for device in devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size) {
        var running = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var value: UInt32 = 0
        var valueUsed: UInt32 = 0
        if CMIOObjectGetPropertyData(device, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &valueUsed, &value) == 0, value != 0 {
            return true
        }
    }
    return false
}
