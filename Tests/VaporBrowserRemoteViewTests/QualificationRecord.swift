#if VAPOR_REMOTE_VIEW_LAB
import Foundation

/// Collects the qualification results of this run into one JSON file: the path in
/// `VAPOR_VIEW_RESULTS`, or `vapor-view-qualification.json` in the temporary folder.
/// Each test writes its own section, so the file is whole whatever order the tests run in.
@MainActor
enum QualificationRecord {
    private static var sections: [String: Any] = [:]

    static var url: URL {
        if let path = ProcessInfo.processInfo.environment["VAPOR_VIEW_RESULTS"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("vapor-view-qualification.json")
    }

    static func set(_ section: String, _ value: Any) {
        sections[section] = value
        var document = sections
        document["host"] = host
        guard let data = try? JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    static var host: [String: Any] {
        func sysctl(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var buffer = [UInt8](repeating: 0, count: max(size, 1))
            sysctlbyname(name, &buffer, &size, nil, 0)
            return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return [
            "macos": "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            "build": sysctl("kern.osversion"),
            "model": sysctl("hw.model"),
            "chip": sysctl("machdep.cpu.brand_string"),
            "ci": ProcessInfo.processInfo.environment["CI"] == "true",
        ]
    }

    /// Percentile by nearest rank, in milliseconds rounded to 0.1.
    static func percentile(_ seconds: [Double], _ p: Double) -> Double {
        guard !seconds.isEmpty else { return -1 }
        let sorted = seconds.sorted()
        let rank = Int((p * Double(sorted.count)).rounded(.up)) - 1
        return (sorted[min(max(rank, 0), sorted.count - 1)] * 10_000).rounded() / 10
    }

    /// Sample counts: small enough for the required test budget, larger on request.
    static func samples(_ standard: Int) -> Int {
        let factor = Int(ProcessInfo.processInfo.environment["VAPOR_VIEW_SAMPLES_FACTOR"] ?? "") ?? 1
        return standard * max(factor, 1)
    }
}
#endif
