# Hesperides Vault Format, version 1

Status: draft. This is the normative spec: any implementation that follows it and passes the test vectors (§8) can read and write Hesperides vaults. The key words MUST, SHOULD and MAY are used as in RFC 2119.

File extension: `.hesp`. Integers are unsigned and big-endian. "base64" means standard base64 with padding (RFC 4648 §4).

## 1. File layout

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | Magic: ASCII `HSPD` (`48 53 50 44`) |
| 4 | 2 | Format version: `1` |
| 6 | 4 | Header length `H` in bytes |
| 10 | H | Header: UTF-8 JSON object (§2) |
| 10+H | 12 | Payload nonce |
| 22+H | n | Payload ciphertext |
| 22+H+n | 16 | Payload GCM tag |

The payload is authenticated together with **header bytes** `[0, 10+H)`: magic, version, length and header JSON exactly as stored. Readers MUST authenticate the stored bytes and MUST NOT re-serialize the header for that check.

## 2. Header

```json
{
  "vaultId": "8C1D3E3A-4B6F-4A52-9C7E-2F0B9D51A6C4",
  "kdf": {
    "alg": "argon2id",
    "version": 19,
    "memoryKiB": 262144,
    "iterations": 5,
    "parallelism": 4,
    "salt": "<base64, 16 bytes>"
  },
  "keyWrap": {
    "alg": "A256GCM",
    "nonce": "<base64, 12 bytes>",
    "ciphertext": "<base64, 48 bytes: 32-byte wrapped key || 16-byte tag>"
  }
}
```

- `vaultId` is a random UUID, uppercase, created once per vault. It never changes, including across password changes.
- Readers MUST ignore header members they don't recognize. Writers MUST NOT put anything secret or user-identifying in the header.

## 3. Key derivation and key wrapping

1. **Normalize the password.** Convert it to Unicode **NFC** and encode as UTF-8. NFC keeps passwords portable between platforms and keyboards.
2. **Derive the KEK.** `KEK = Argon2id(password, salt, t = iterations, m = memoryKiB, p = parallelism, version = 0x13, tagLength = 32)`, with no secret and no associated data.
3. **Unwrap the vault key.** `vaultKey = AES-256-GCM-Decrypt(key = KEK, nonce = keyWrap.nonce, ciphertext||tag = keyWrap.ciphertext, AAD = "hesperides:keywrap:v1:" || vaultId)`.
   - The AAD's text parts are UTF-8 and `vaultId` is its uppercase string form.
   - `vaultKey` is exactly 32 bytes.
4. If unwrapping fails, the password is wrong (or the header was altered). Readers MUST report one generic error for both cases.

**Argon2 settings:**
- Readers MUST reject files with `memoryKiB < 65536`, `iterations < 2`, `parallelism < 1`, or a salt shorter than 16 bytes. This stops an attacker from quietly weakening a vault.
- Readers MUST reject `memoryKiB > 1048576`, `iterations > 16` or `parallelism > 16`, so a hostile file cannot hang the device or exhaust its memory. A device MAY refuse less (the iOS app refuses `memoryKiB > 524288`); vaults made with the defaults open everywhere.
- Readers MAY refuse files larger than 64 MiB without reading them.
- Writers MUST generate a fresh salt and a fresh wrap nonce whenever they create a vault or change its master password.

## 4. Payload encryption

```
plaintext  = uint32(L) || payloadJSON (L bytes) || zero padding
ciphertext, tag = AES-256-GCM-Encrypt(key = vaultKey, nonce = random 12 bytes, plaintext, AAD = header bytes)
```

- The zero padding makes `len(plaintext)` a multiple of 1024. That hides the exact vault size, so record counts can't be inferred.
- Writers MUST use a fresh random nonce for every save. (Random 96-bit nonces are safe far beyond the number of saves a vault will ever see.)
- Writers MUST write atomically: write a temp file in the same directory, then replace the original.
- Readers MUST check that the padding bytes are all zero and that `L` fits within the plaintext.

## 5. Payload JSON

```json
{
  "schemaVersion": 1,
  "vaultId": "8C1D3E3A-4B6F-4A52-9C7E-2F0B9D51A6C4",
  "createdAt": 1793750400000,
  "settings": {
    "autoLockSeconds": 300,
    "clipboardClearSeconds": 30,
    "generator": { "length": 16, "letters": true, "digits": true, "special": true,
                   "specialAllowlist": "!@#$%^&*()-_=+[]{};:,.<>?/~" }
  },
  "templates": [],
  "records": [
    {
      "id": "0F8E7B8C-6D43-4F1A-9E0B-1C2D3E4F5A6B",
      "templateId": "login",
      "templateVersion": 1,
      "title": "Example",
      "favorite": false,
      "fields": { "username": "user@example.com", "password": "fake-P4ss!", "website": "https://example.com", "notes": "" },
      "customFields": [ { "id": "6A1B…", "label": "Security question", "kind": "text", "value": "fake answer" } ],
      "createdAt": 1793750400000,
      "modifiedAt": 1793750400000,
      "trashedAt": null,
      "deletedAt": null
    }
  ]
}
```

- **Timestamps** are integer milliseconds since the Unix epoch, UTC, between 0 and 253 402 300 799 999 (year 9999). Readers MUST reject a payload with a timestamp outside that range.
- **`payload.vaultId` MUST equal `header.vaultId`.**
- **Field values** are always strings. Formatting rules per kind:
  - `monthYear`: `MM/YY`
  - `cardNumber`: digits only
  - `url`: stored exactly as entered
- **Built-in template IDs:** `card`, `login`, `password`, `note`. Field IDs are listed in DESIGN.md §5. `templates` holds user-defined templates in a later version and is empty in v1.
- **Record states:**
  - active: `trashedAt` and `deletedAt` are both null
  - in Recently Deleted: `trashedAt` is set
  - tombstone: `deletedAt` is set, `fields` is `{}`, `customFields` is `[]`, and `title` is `""`. `trashedAt` is kept if it was set.
  - expiry tombstone: one whose `deletedAt` equals `trashedAt` + 30 days (2 592 000 000 ms). It comes from Recently Deleted expiring rather than from an explicit delete. It keeps the `modifiedAt` the record had when it was trashed.
- **Record timestamps:**
  - `createdAt`: when the record was added
  - `modifiedAt`: the last change of any kind (also the merge clock, §7)
  - `passwordChangedAt` (optional, omitted when unset): the last time a value of a `password`-kind field (template or custom) changed after creation. Tombstones drop it.
  - Sync copies records whole, so all timestamps are kept as they are; a merge never stamps new ones.
- **Record IDs** MUST be unique within `records`, and custom-field IDs within a record. Readers MUST reject a payload with duplicates.
- **`schemaVersion`** MUST be at least 1.
- **Field IDs and other member names** are ASCII (so sorting them as UTF-8 bytes and as strings agree, §7).
- **Settings** outside the offered ranges are clamped when read: `autoLockSeconds` to 60…3600, `clipboardClearSeconds` to 10…120.
- **Forward compatibility:**
  - Readers MUST keep JSON members and field IDs they don't recognize, and write them back unchanged.
  - If `schemaVersion` is newer than the reader supports, it MUST open the vault read-only.

## 6. Changing the master password

Changing the master password creates a new random `vaultKey`, a new salt, a new KEK and a new wrap nonce. The payload is then re-encrypted under the new header bytes with a new nonce, and the file is written atomically.

The key is replaced, not merely re-wrapped, so that anyone who obtained the old key (old password plus an old copy) cannot decrypt files saved afterwards. Sync keys derived from the old key stop working.

Implementations SHOULD re-encrypt their own local backups with the new key, and MUST NOT keep the pre-change file as a backup that opens with the old password.

## 7. Merging (sync and import)

Two versions of the same record (same `id`) are merged by this total order, so every implementation picks the same winner:

1. The version with the greater `modifiedAt` wins.
2. On equal `modifiedAt`, a tombstone wins over a record that is not a tombstone.
3. Otherwise, the version whose canonical JSON encoding is greater byte by byte (unsigned lexicographic order) wins.

The canonical encoding:
- object keys sorted by their UTF-8 bytes
- no insignificant whitespace
- `/` not escaped
- strings in UTF-8, with only the escapes JSON requires
- numbers as integers

Explicit deletes MUST set `modifiedAt` to the deletion time. Trash expiry MUST NOT change `modifiedAt`.

A local change to a record (edit, trash, restore, delete) MUST set `modifiedAt` to the current time or, if that is not later than the record's current `modifiedAt`, to that value plus 1 ms (capped at the maximum timestamp). A change made here therefore always wins over the version it replaced, even if a device with a fast clock dated that version in the future.

## 8. Test vectors

[`Packages/VaultCore/Tests/VaultCoreTests/Fixtures/vectors/v1-vectors.json`](../Packages/VaultCore/Tests/VaultCoreTests/Fixtures/vectors/v1-vectors.json) contains fake-data vectors. Each one gives these inputs:
- a password, given exactly as typed. One vector uses an NFD-encoded password, to test normalization.
- Argon2 settings (`memoryKiB = 65536`, `iterations = 2`) and a salt
- the vault key, wrap nonce and payload nonce
- the **exact** header JSON bytes and payload JSON bytes. These are given as bytes because the header is part of the AAD and JSON serialization is not canonical.

And these expected outputs:
- `expectedKEK`
- `expectedFile`, the whole file in hex

A conforming implementation MUST reproduce `expectedKEK` and `expectedFile` exactly from those inputs, and MUST decrypt `expectedFile` back to the payload JSON.

The VaultCore test suite also covers the failure cases, each of which must be rejected:
- a wrong password
- a tampered header byte
- a tampered ciphertext byte
- Argon2 settings below the minimum
- non-zero padding
- an unsupported format version
- a payload `vaultId` that doesn't match the header

Argon2id itself is checked against the RFC 9106 test vector.
