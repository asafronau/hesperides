import CryptoKit
import Foundation

/// Key derivation for local-network sync and pairing (DESIGN.md §10).
public enum SyncCrypto {
    /// PSK for syncing devices that hold the same vault: HKDF-SHA256(vault key, salt = vault ID, info).
    static func syncKey(vaultKey: SymmetricKey, vaultID: UUID) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: vaultKey,
            salt: Data(vaultID.uuidString.utf8),
            info: Data("hesperides:sync:v1".utf8),
            outputByteCount: VaultFile.keyLength
        )
    }

    // MARK: Pairing codes

    /// Crockford base32 (no I, L, O, U), so codes are easy to read and type.
    static let codeAlphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// 12 symbols × 5 bits = 60 bits. TLS-PSK is not a PAKE: whoever completes a handshake
    /// against a fake peer can test codes offline, so the code must be long enough that this
    /// is infeasible within a pairing window (DESIGN.md §10).
    public static let pairingCodeLength = 12

    /// A random pairing code, grouped for display: "ABCD-EFGH-JKMN".
    public static func makePairingCode(random: some RandomSource = SystemRandomSource()) -> String {
        // 32 symbols divide 256 evenly, so `byte % 32` is unbiased.
        let symbols = random.bytes(count: pairingCodeLength).map { codeAlphabet[Int($0) % codeAlphabet.count] }
        return stride(from: 0, to: symbols.count, by: 4)
            .map { String(symbols[$0..<min($0 + 4, symbols.count)]) }
            .joined(separator: "-")
    }

    /// Canonical form of a typed code (uppercase, separators removed, look-alikes mapped),
    /// or nil if it is not a complete code.
    public static func normalizePairingCode(_ input: String) -> String? {
        var out = ""
        for c in input.uppercased() {
            switch c {
            case "-", " ": continue
            case "O": out.append("0")
            case "I", "L": out.append("1")
            default:
                guard codeAlphabet.contains(c) else { return nil }
                out.append(c)
            }
        }
        return out.count == pairingCodeLength ? out : nil
    }

    /// PSK for first-time pairing, derived from the code shown on the existing device.
    public static func pairingKey(code: String) -> SymmetricKey? {
        guard let canonical = normalizePairingCode(code) else { return nil }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(canonical.utf8)),
            salt: Data("hesperides:pair:v1".utf8),
            info: Data(),
            outputByteCount: VaultFile.keyLength
        )
    }
}

/// What a device publishes in its Bonjour TXT record (DESIGN.md §10).
public struct SyncAdvertisement: Equatable, Sendable {
    public enum Mode: String, Sendable { case sync, pair }

    public let mode: Mode
    /// Random per sync or pairing session (so a device can't be followed across sessions);
    /// lets a device ignore its own advertisement.
    public let instance: String
    /// Generic device kind ("Mac", "iPhone"), shown before connecting. The real device name
    /// is only exchanged inside the encrypted connection.
    public let kind: String
    /// Sync mode: random per advertisement, and `tag` = HMAC(sync key, nonce). Peers with the
    /// same vault can check the tag; to everyone else both look random and change every time.
    public let nonce: String?
    public let tag: String?

    static let nonceLength = 8
    static let tagLength = 8

    public static func pairing(instance: String, kind: String) -> SyncAdvertisement {
        SyncAdvertisement(mode: .pair, instance: instance, kind: kind, nonce: nil, tag: nil)
    }

    public static func sync(syncKey: SymmetricKey, instance: String, kind: String, random: some RandomSource = SystemRandomSource()) -> SyncAdvertisement {
        let nonce = random.bytes(count: nonceLength).hexString
        return SyncAdvertisement(mode: .sync, instance: instance, kind: kind, nonce: nonce, tag: tag(syncKey: syncKey, nonce: nonce))
    }

    /// True if this advertisement comes from a device holding the vault with `syncKey`.
    public func belongs(toVaultWith syncKey: SymmetricKey) -> Bool {
        guard mode == .sync, let nonce, let tag else { return false }
        return Self.constantTimeEqual(Data(Self.tag(syncKey: syncKey, nonce: nonce).utf8), Data(tag.utf8))
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func tag(syncKey: SymmetricKey, nonce: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("hesperides:advert:v1:\(nonce)".utf8), using: syncKey)
        return Data(mac).prefix(tagLength).hexString
    }

    /// Bonjour service name: generic, so the user's device name is not broadcast.
    public var serviceName: String { "Hesperides \(kind) \(displayCode)" }

    /// Short code shown next to the device kind, so the user can match devices.
    public var displayCode: String { String(instance.prefix(4)).uppercased() }

    /// e.g. "Mac · 3F9A"
    public var displayName: String { "\(kind) · \(displayCode)" }

    /// How a device with `instance` and `kind` appears to others.
    public static func displayName(instance: String, kind: String) -> String {
        pairing(instance: instance, kind: kind).displayName
    }

    public var txtRecord: [String: String] {
        var txt = ["mode": mode.rawValue, "id": instance, "kind": kind]
        if let nonce { txt["nonce"] = nonce }
        if let tag { txt["tag"] = tag }
        return txt
    }

    /// Parses a TXT record from the network. Anyone can publish one, so every value is
    /// checked: lowercase hex of the expected length, and a short plain device kind.
    public init?(txt: [String: String]) {
        guard let mode = txt["mode"].flatMap(Mode.init(rawValue:)),
              let instance = txt["id"], Self.isHex(instance, length: Self.instanceLength)
        else { return nil }
        let kind = txt["kind"].flatMap { Self.knownKinds.contains($0) ? $0 : nil } ?? "Device"
        var nonce: String?
        var tag: String?
        if mode == .sync {
            guard let n = txt["nonce"], Self.isHex(n, length: Self.nonceLength * 2),
                  let t = txt["tag"], Self.isHex(t, length: Self.tagLength * 2)
            else { return nil }
            (nonce, tag) = (n, t)
        }
        self.init(mode: mode, instance: instance, kind: kind, nonce: nonce, tag: tag)
    }

    /// Length of `instance`: 12 lowercase hex characters.
    public static let instanceLength = 12
    /// Device kinds shown as they are; anything else is shown as "Device".
    static let knownKinds: Set<String> = ["Mac", "iPhone", "iPad"]

    /// A new random instance ID.
    public static func makeInstanceID(random: some RandomSource = SystemRandomSource()) -> String {
        random.bytes(count: instanceLength / 2).hexString
    }

    private static func isHex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    init(mode: Mode, instance: String, kind: String, nonce: String?, tag: String?) {
        self.mode = mode
        self.instance = instance
        self.kind = kind
        self.nonce = nonce
        self.tag = tag
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
