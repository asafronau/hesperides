import Foundation
import Security

/// Source of cryptographic randomness. Injectable so test vectors are deterministic.
public protocol RandomSource: Sendable {
    func bytes(count: Int) -> Data
}

public struct SystemRandomSource: RandomSource {
    public init() {}

    public func bytes(count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return data
    }
}

extension Data {
    /// Best-effort overwrite of the bytes held by this value.
    mutating func wipe() {
        resetBytes(in: startIndex..<endIndex)
    }
}
