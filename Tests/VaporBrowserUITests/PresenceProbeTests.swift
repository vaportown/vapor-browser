// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import VaporBrowserCore
import VaporBrowserUI
import XCTest

final class PresenceProbeTests: XCTestCase {
    /// Reads this Mac without a permission prompt and within the probe deadlines. The values depend
    /// on the machine, so the test checks only that every reading is bounded and classifiable.
    func testSampleIsBoundedAndClassifiable() {
        let probe = SystemPresenceProbe()
        let started = Date()
        let facts = probe.sample(probeTimeoutMs: 300, deviceTimeoutMs: 600)
        // Five fast probes in sequence plus the device reads in parallel, with margin for a loaded runner.
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        let report = PresenceClassifier.classify(facts)
        if facts.available {
            XCTAssertNotNil(report.state)
            if let idle = facts.keyIdleSeconds { XCTAssertGreaterThanOrEqual(idle, 0) }
            if let online = facts.displaysOnline, let awake = facts.displaysAwake { XCTAssertLessThanOrEqual(awake, online) }
        } else {
            XCTAssertNil(report.state)
        }
    }
}
