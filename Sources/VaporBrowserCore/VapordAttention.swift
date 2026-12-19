// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// Takes a turn to interrupt the person from vapord, so Browser's windows wait behind other agents'
/// questions and follow the same presence rules. vapord keeps one line per host at
/// `POST /v2/attention` on its loopback listener and answers how to show: `front`, `no_focus`, or
/// `behind`. When vapord does not answer, Browser falls back to its own presence probe.
public struct VapordAttention: Sendable {
    /// One answer from vapord about a request.
    public struct Answer: Codable, Equatable, Sendable {
        public var id: String
        public var state: String
        public var presentation: String?
        public var ahead: Int?
        public var presence: String
        public var ended: String?

        public init(id: String, state: String, presentation: String? = nil, ahead: Int? = nil,
                    presence: String, ended: String? = nil) {
            self.id = id
            self.state = state
            self.presentation = presentation
            self.ahead = ahead
            self.presence = presence
            self.ended = ended
        }
    }

    /// The HTTP exchange, replaceable in tests. Returns the status and body, or nil when vapord
    /// cannot be reached.
    public typealias Send = @Sendable (URLRequest) -> (status: Int, body: Data)?

    public let base: URL
    let token: String
    let send: Send

    /// How long a hold lasts before Browser must renew it.
    public static let holdSeconds = 600
    /// Renew a hold this often while its window waits for the person.
    public static let renewInterval: TimeInterval = 120

    public init(base: URL, token: String, send: @escaping Send = VapordAttention.urlSession) {
        self.base = base
        self.token = token
        self.send = send
    }

    /// vapord on this Mac: `VAPOR_DAEMON_URL` when it names a loopback HTTP address, else
    /// `http://127.0.0.1:7845`, with the local token vapord writes for programs run by the same
    /// person. Nil without a token, so a Mac without Vapor keeps Browser's own presence rules.
    public static func local(environment: [String: String] = ProcessInfo.processInfo.environment,
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) -> VapordAttention? {
        var base = URL(string: "http://127.0.0.1:7845")!
        if let raw = environment["VAPOR_DAEMON_URL"], let url = URL(string: raw) {
            guard url.scheme == "http", let host = url.host, ["127.0.0.1", "localhost", "::1"].contains(host) else {
                return nil
            }
            base = url
        }
        let file = home.appendingPathComponent(".local/share/vapor/local-token")
        guard let data = try? Data(contentsOf: file),
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty, token.count <= 512 else { return nil }
        return VapordAttention(base: base, token: token)
    }

    /// Asks for a turn to show a window (`purpose` is `window`, or `approval` for a write review),
    /// or asks again about `id` to keep its place or extend its hold. Never waits on vapord's side:
    /// Browser polls. Nil when vapord cannot be reached or has no line.
    public func ask(id: String? = nil, purpose: String = "window", now: Bool = false, pid: Int32? = nil) -> Answer? {
        var body: [String: Any] = ["wait_secs": 0]
        if let id {
            body["id"] = id
            body["hold_secs"] = Self.holdSeconds
        } else {
            body["purpose"] = purpose
            body["hold_secs"] = Self.holdSeconds
            if now { body["now"] = true }
            if let pid { body["pid"] = Int(pid) }
        }
        return post("v2/attention", body: body)
    }

    /// Ends a request, waiting or held. Errors are ignored: the hold ends with Browser in any case.
    @discardableResult
    public func release(id: String) -> Answer? {
        guard id.hasPrefix("att_"), id.utf8.count <= 64,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" }) else { return nil }
        return post("v2/attention/\(id)/release", body: [:])
    }

    private func post(_ path: String, body: [String: Any]) -> Answer? {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 3
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (status, data) = send(request), (200..<300).contains(status) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: data)
    }

    /// A blocking exchange with a short timeout. Call it off the main thread.
    public static let urlSession: Send = { request in
        let box = ExchangeBox()
        let done = DispatchSemaphore(value: 0)
        let task = URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse { box.set((http.statusCode, data ?? Data())) }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + request.timeoutInterval + 1) == .timedOut { task.cancel(); return nil }
        return box.value
    }
}

private final class ExchangeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (status: Int, body: Data)?
    func set(_ value: (status: Int, body: Data)) { lock.withLock { stored = value } }
    var value: (status: Int, body: Data)? { lock.withLock { stored } }
}

extension PresentationDecision {
    /// How to show a window from vapord's answer. Nil when the request ended or the answer is not
    /// understood, so the caller falls back to Browser's own rules.
    public init?(vapord answer: VapordAttention.Answer) {
        let presence = answer.presence.replacingOccurrences(of: "_", with: " ")
        switch (answer.state, answer.presentation) {
        case ("held", "front"):
            self = .activate
        case ("held", "no_focus"):
            self = .showWithoutFocus(presence)
        case ("held", "behind"):
            self = .showBehind(presence)
        case ("waiting", _) where answer.presence == "away":
            self = .waitForReturn("away")
        case ("waiting", _) where answer.presence == "typing" && (answer.ahead ?? 0) == 0:
            self = .waitForTypingPause("typing")
        case ("waiting", _):
            let ahead = answer.ahead ?? 0
            self = .waitForTurn(ahead == 1 ? "1 request ahead" : "\(ahead) requests ahead")
        default:
            return nil
        }
    }
}
