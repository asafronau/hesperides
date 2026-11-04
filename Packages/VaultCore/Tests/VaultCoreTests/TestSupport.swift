import CryptoKit
import Foundation
@testable import VaultCore

/// Minimum allowed Argon2 settings: keeps tests fast while still passing validation.
func fastKDF(salt: Data = Data(repeating: 0x5A, count: 16)) -> KDFParameters {
    KDFParameters(memoryKiB: KDFParameters.minimumMemoryKiB, iterations: KDFParameters.minimumIterations, parallelism: 1, salt: salt)
}

func makeVault(password: String = "test password") throws -> UnlockedVault {
    try UnlockedVault.create(password: password, kdf: fastKDF())
}

func sampleLogin(title: String = "Example") -> Record {
    Record(
        template: Templates.login,
        title: title,
        fields: ["username": "user@example.com", "password": "fake-P4ss!", "website": "https://example.com", "notes": "fake notes"]
    )
}

func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "VaultCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

extension Data {
    init(hex: String) {
        let chars = Array(hex.filter { !$0.isWhitespace })
        precondition(chars.count % 2 == 0)
        self.init(stride(from: 0, to: chars.count, by: 2).map { UInt8(String(chars[$0...$0 + 1]), radix: 16)! })
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

/// Deterministic RNG for generator tests (SplitMix64). NOT for real use.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
