import Foundation

/// Deterministic 64-bit generator (SplitMix64) so property tests replay exactly.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func double(in range: ClosedRange<Double>) -> Double {
        Double.random(in: range, using: &self)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func chance(_ p: Double) -> Bool {
        Double.random(in: 0..<1, using: &self) < p
    }

    mutating func uuid() -> UUID {
        UUID.from(next(), next())
    }
}

extension UUID {
    /// A UUID built from two words, for deterministic ids in tests.
    static func from(_ hi: UInt64, _ lo: UInt64) -> UUID {
        let h = withUnsafeBytes(of: hi.bigEndian) { Array($0) }
        let l = withUnsafeBytes(of: lo.bigEndian) { Array($0) }
        return UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7],
                           l[0], l[1], l[2], l[3], l[4], l[5], l[6], l[7]))
    }

    /// Small sequential ids: UUID.seq(1), UUID.seq(2), ...
    static func seq(_ n: Int) -> UUID { from(0, UInt64(n)) }
}
