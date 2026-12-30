import Foundation
import Synchronization
import Testing

/// `#expect` for conditions inside loops that run thousands of times: it costs nothing while they
/// hold, says what went wrong in words, and stops after a few so one fault can't bury the log.
nonisolated func require(
    _ condition: Bool, _ message: @autoclosure () -> String = "", sourceLocation: SourceLocation = #_sourceLocation
) {
    guard !condition else { return }
    let test = Test.current.map { "\($0.id)" } ?? ""
    let count = failures.withLock { counts in
        counts[test, default: 0] += 1
        return counts[test]!
    }
    guard count <= 10 else { return }
    Issue.record(Comment(rawValue: message()), sourceLocation: sourceLocation)
}

private nonisolated let failures = Mutex<[String: Int]>([:])

nonisolated func requireClose(
    _ value: Double, _ expected: Double, _ tolerance: Double, _ name: String,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    require(abs(value - expected) <= tolerance, "\(name): got \(value), expected \(expected) ± \(tolerance)",
            sourceLocation: sourceLocation)
}

/// The same sequence on every run, so a failure can be looked into.
nonisolated struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
