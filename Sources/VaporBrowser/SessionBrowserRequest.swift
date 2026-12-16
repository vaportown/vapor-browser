// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

import VaporBrowserCore

/// A session ID can accompany local CLI and stdio requests. It must not
/// travel to a remote daemon, a website, or a redirect destination.
final class SessionBrowserRequest: NSObject, URLSessionTaskDelegate {
    static func attach(to request: inout URLRequest) -> SessionBrowserRequest? {
        guard let url = request.url,
              let value = SessionBrowserClient.headerValue(for: url, environment: ProcessInfo.processInfo.environment)
        else { return nil }
        request.setValue(value, forHTTPHeaderField: SessionBrowserClient.header)
        return SessionBrowserRequest()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
