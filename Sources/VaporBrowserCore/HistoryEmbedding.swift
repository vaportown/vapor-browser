// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation
import NaturalLanguage

struct HistoryVector: Sendable {
    let model: String
    let bytes: Data

    init?(model: String, values: [Double]) {
        guard (1...4096).contains(values.count), values.allSatisfy(\.isFinite),
            let scale = values.lazy.map({ abs($0) }).max(), scale > 0
        else { return nil }
        self.model = model
        bytes = Data(values.map { UInt8(bitPattern: Int8(($0 / scale * 127).rounded())) })
    }

    func cosine(_ other: Data) -> Double {
        guard bytes.count == other.count else { return 0 }
        // Traversing two Data iterators dominates the work for hundreds
        // of candidates. Borrow the bytes, including the offset of a slice.
        return bytes.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
            other.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                var dot: Int32 = 0
                var left: Int32 = 0
                var right: Int32 = 0
                // The initializer caps dimensions at 4096. Even 4096 * 128²
                // fits in Int32, so the compiler can vectorize these sums.
                for i in a.indices {
                    let x = Int32(Int8(bitPattern: a[i]))
                    let y = Int32(Int8(bitPattern: b[i]))
                    dot &+= x &* y
                    left &+= x &* x
                    right &+= y &* y
                }
                guard left > 0, right > 0 else { return 0 }
                return Double(dot) / sqrt(Double(left) * Double(right))
            }
        }
    }

    /// Four 8-bit locality-sensitive hash bands, from deterministic sparse random projections.
    /// For each band search its bucket and the eight one-bit neighbors, then rank by actual cosine.
    var bands: [Int64] {
        var random: UInt32 = 0x714f_39a5
        var result = [Int64](repeating: 0, count: 4)
        for bit in 0..<32 {
            var projection = 0
            for _ in 0..<32 {
                random = random &* 1_664_525 &+ 1_013_904_223
                let index = Int(random >> 8) % bytes.count
                let value = Int(Int8(bitPattern: bytes[index]))
                projection += random & 0x8000_0000 == 0 ? value : -value
            }
            if projection >= 0 { result[bit / 8] |= 1 << (bit % 8) }
        }
        return result
    }
}

actor LocalHistoryEmbedding {
    static let shared = LocalHistoryEmbedding()
    private var models: [NLLanguage: NLEmbedding] = [:]
    func vector(_ text: String) -> HistoryVector? {
        let language = NLLanguageRecognizer.dominantLanguage(for: text) ?? .english
        guard let embedding = models[language] ?? NLEmbedding.sentenceEmbedding(for: language) else { return nil }
        models[language] = embedding
        guard let values = embedding.vector(for: text) else { return nil }
        return HistoryVector(
            model: "apple-sentence/\(language.rawValue)/\(embedding.revision)/\(values.count)", values: values)
    }
}
