import CArgon2
import Foundation

/// Argon2id parameters as stored in the vault header (VAULT_FORMAT.md §2–3).
public struct KDFParameters: Codable, Equatable, Sendable {
    public let alg: String
    public let version: UInt32
    public let memoryKiB: UInt32
    public let iterations: UInt32
    public let parallelism: UInt32
    public let salt: Data

    public static let algorithm = "argon2id"
    public static let argon2Version: UInt32 = 0x13

    /// Defaults used when creating a vault or changing the master password.
    public static let defaultMemoryKiB: UInt32 = 262_144  // 256 MiB
    public static let defaultIterations: UInt32 = 5
    public static let defaultParallelism: UInt32 = 4

    /// Minimums enforced on open, so an attacker cannot silently weaken a vault.
    public static let minimumMemoryKiB: UInt32 = 65_536
    public static let minimumIterations: UInt32 = 2
    /// Maximums enforced on open, so a hostile file cannot hang or exhaust the device.
    public static let maximumMemoryKiB: UInt32 = 1_048_576
    public static let maximumIterations: UInt32 = 16
    public static let maximumParallelism: UInt32 = 16

    /// The largest memory cost this device runs. A hostile file could otherwise make an
    /// iPhone run out of memory; vaults made with the defaults (256 MiB) open everywhere.
    public static var deviceMaximumMemoryKiB: UInt32 {
        #if os(iOS)
        524_288  // 512 MiB
        #else
        maximumMemoryKiB
        #endif
    }
    public static let minimumSaltLength = 16
    public static let defaultSaltLength = 16

    public init(memoryKiB: UInt32, iterations: UInt32, parallelism: UInt32, salt: Data) {
        self.alg = Self.algorithm
        self.version = Self.argon2Version
        self.memoryKiB = memoryKiB
        self.iterations = iterations
        self.parallelism = parallelism
        self.salt = salt
    }

    /// Fresh default parameters with a new random salt.
    public static func makeDefault(random: some RandomSource = SystemRandomSource()) -> KDFParameters {
        KDFParameters(
            memoryKiB: defaultMemoryKiB,
            iterations: defaultIterations,
            parallelism: defaultParallelism,
            salt: random.bytes(count: defaultSaltLength)
        )
    }

    func validate() throws(VaultError) {
        guard alg == Self.algorithm, version == Self.argon2Version else {
            throw .unsupportedKDF
        }
        guard memoryKiB >= Self.minimumMemoryKiB,
              iterations >= Self.minimumIterations,
              parallelism >= 1,
              salt.count >= Self.minimumSaltLength
        else { throw .kdfParametersTooWeak }
        guard memoryKiB <= min(Self.maximumMemoryKiB, Self.deviceMaximumMemoryKiB),
              iterations <= Self.maximumIterations,
              parallelism <= Self.maximumParallelism
        else {
            throw .kdfParametersTooLarge
        }
    }
}

enum Argon2 {
    /// Derives a 32-byte key with Argon2id. Expensive by design; call off the main thread.
    static func deriveKey(password: Data, parameters p: KDFParameters, length: Int = 32) throws(VaultError) -> Data {
        var output = Data(count: length)
        let status: Int32 = output.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pwd in
                p.salt.withUnsafeBytes { salt in
                    argon2id_hash_raw(
                        p.iterations, p.memoryKiB, p.parallelism,
                        pwd.baseAddress, pwd.count,
                        salt.baseAddress, salt.count,
                        out.baseAddress, length
                    )
                }
            }
        }
        guard status == ARGON2_OK.rawValue else {
            throw .keyDerivationFailed(Int(status))
        }
        return output
    }
}
