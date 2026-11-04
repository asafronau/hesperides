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

/// Replays fixed byte strings in order. For tests only.
public final class FixedRandomSource: RandomSource, @unchecked Sendable {
    private var chunks: [Data]
    private let lock = NSLock()

    public init(_ chunks: [Data]) { self.chunks = chunks }

    public func bytes(count: Int) -> Data {
        lock.lock(); defer { lock.unlock() }
        precondition(!chunks.isEmpty, "FixedRandomSource exhausted")
        let next = chunks.removeFirst()
        precondition(next.count == count, "FixedRandomSource: expected \(count) bytes, have \(next.count)")
        return next
    }
}

extension Data {
    /// Best-effort overwrite of the bytes held by this value.
    mutating func wipe() {
        resetBytes(in: startIndex..<endIndex)
    }
}
