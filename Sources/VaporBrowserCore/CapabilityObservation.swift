// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

extension CapabilityOutcome {
    private static func refusal(_ reason: String?) -> Self? {
        switch reason {
        case "rate_limited": .rateLimited
        case "service_error": .serviceError
        case "signed_out": .signIn
        case "subject_mismatch", "origin_mismatch": .wrongViewer
        case "all_eligible_rungs_failed": .drift
        default: nil
        }
    }

    static func classify(_ receipt: CapabilityReceipt) -> Self {
        if let outcome = refusal(receipt.reason) { return outcome }
        switch receipt.state {
        case .ok:
            switch receipt.output?["availability"]?.stringValue {
            case "needs_sign_in": return .signIn
            case "unavailable": return .unavailable
            default: return .success
            }
        case .confirmRequired: return .prepared
        case .handoffRequired: return .signIn
        case .cancelled: return .cancelled
        case .unknown, .running: return .unknown
        case .failed, .missing: return .failed
        }
    }

    static func classify(_ error: any Error) -> Self {
        if let problem = error as? SiteCapabilityProblem { return problem.outcome }
        if error is CancellationError || error is CapabilityDeferral { return .cancelled }
        if let refusal = error as? CapabilityHTTPStop { return self.refusal(refusal.reason) ?? .failed }
        return .failed
    }
}
