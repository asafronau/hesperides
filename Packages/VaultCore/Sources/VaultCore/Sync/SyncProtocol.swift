import Foundation

/// Application protocol on top of a `SyncConnection` (DESIGN.md §10).
///
/// Sync (both sides hold the vault; TLS key derived from the vault key):
///   initiator → `vault` (its sealed file)
///   responder merges, saves, → `vault` (its merged sealed file); initiator merges that.
///   Both now hold the same records.
///
/// Pairing (new device has no vault; TLS key derived from the pairing code):
///   joiner → `pairRequest`; existing device → `vault` (its sealed file).
///
/// Every vault file is still encrypted and authenticated with the vault key, so TLS adds
/// peer authentication and keeps ciphertext away from strangers on the network.
public enum SyncProtocol {
    public static let version = 1

    struct Message: Codable {
        enum Kind: String, Codable { case vault, pairRequest, error }
        var v = SyncProtocol.version
        var kind: Kind
        var device: String?
        var file: Data?
        var error: String?
    }

    static func send(_ message: Message, on connection: SyncConnection) async throws {
        try await connection.send(try JSONEncoder().encode(message))
    }

    static func receive(on connection: SyncConnection) async throws -> Message {
        let data = try await connection.receive()
        guard let message = try? JSONDecoder().decode(Message.self, from: data) else {
            throw SyncError.protocolViolation("malformed message")
        }
        guard message.v == version else { throw SyncError.protocolViolation("version \(message.v)") }
        if message.kind == .error {
            throw SyncError.remote(sanitized(message.error) ?? "The other device reported an error.")
        }
        var cleaned = message
        cleaned.device = sanitized(message.device)
        return cleaned
    }

    /// Text from the other device, made safe to show: no control or bidirectional-override
    /// characters (which could disguise it), at most 80 characters.
    static func sanitized(_ text: String?) -> String? {
        guard let text else { return nil }
        let scalars = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: false
            default: true
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(80))
    }

    /// Sends our vault and returns the responder's merged vault file.
    public static func initiateSync(on connection: SyncConnection, file: Data, device: String) async throws -> (file: Data, device: String?) {
        try await send(Message(kind: .vault, device: device, file: file), on: connection)
        let reply = try await receive(on: connection)
        guard reply.kind == .vault, let theirs = reply.file else { throw SyncError.protocolViolation("expected vault") }
        return (theirs, reply.device)
    }

    /// Handles one sync request. `merge` merges the received file into the local vault, saves,
    /// and returns the local vault's new sealed file.
    public static func respondToSync(
        on connection: SyncConnection,
        device: String,
        merge: @Sendable (_ file: Data, _ peer: String?) async throws -> Data
    ) async throws {
        let request = try await receive(on: connection)
        guard request.kind == .vault, let theirs = request.file else { throw SyncError.protocolViolation("expected vault") }
        do {
            let merged = try await merge(theirs, request.device)
            try await send(Message(kind: .vault, device: device, file: merged), on: connection)
        } catch {
            try? await send(Message(kind: .error, error: error.localizedDescription), on: connection)
            throw error
        }
    }

    /// Joiner side of pairing: asks for the vault file.
    public static func requestPairing(on connection: SyncConnection, device: String) async throws -> Data {
        try await send(Message(kind: .pairRequest, device: device), on: connection)
        let reply = try await receive(on: connection)
        guard reply.kind == .vault, let file = reply.file else { throw SyncError.protocolViolation("expected vault") }
        _ = try VaultFile.parse(file)  // must at least be a vault
        return file
    }

    /// Existing-device side of pairing: answers one pairing request with the vault file.
    /// Returns the joiner's device name.
    public static func answerPairing(on connection: SyncConnection, device: String, file: Data) async throws -> String? {
        let request = try await receive(on: connection)
        guard request.kind == .pairRequest else { throw SyncError.protocolViolation("expected pairing request") }
        try await send(Message(kind: .vault, device: device, file: file), on: connection)
        return request.device
    }
}
