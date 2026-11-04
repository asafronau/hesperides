# Hesperides: Design

Status: draft v1. This document is the source of truth for decisions. Change it before you change behavior.

## 1. Goals and non-goals

**Goals**
- A personal password manager that works fully offline, on macOS first, then iOS, and eventually Android.
- If someone steals the vault file, it is useless to them without the master password. Nothing leaks: no titles, no URLs, no record types, no record counts.
- Crypto and file format simple enough that a reviewer can audit them in an afternoon.
- Anyone can migrate away. The format is documented and has test vectors.

**Non-goals**
- Autofill, browser extensions, cloud sync, accounts, servers.
- Biometric unlock. The master password is the only way in.
- Protection against malware running on an unlocked device. See §3.

## 2. Platforms and stack

| Layer | Choice |
|---|---|
| Apps | SwiftUI, one codebase for macOS and iOS (iOS 26+ / macOS 26+). Xcode project generated from `project.yml` by XcodeGen, so the generated `.xcodeproj` is gitignored and can't leak a Team ID |
| Core | Local Swift package `VaultCore`: crypto, file format, model, templates, generator, mSecure import. No UI. Fully unit-tested |
| Crypto | CryptoKit for AES-256-GCM, HKDF and SHA-256. Argon2id from the vendored reference implementation (`phc-winner-argon2`, CC0) as a C target inside the package. That is the only third-party code |
| Android (later) | Kotlin. Compatibility comes from implementing [VAULT_FORMAT.md](VAULT_FORMAT.md) and passing its test vectors. No code is shared |

Planned repo layout:
```
project.yml                  XcodeGen spec (macOS + iOS app targets)
Config/                      Shared.xcconfig (committed), Local.xcconfig (gitignored)
Apps/Shared/                 SwiftUI views and view models used by both apps
Apps/macOS/, Apps/iOS/       Platform entry points and platform-specific UI
Packages/VaultCore/          Sources/VaultCore, Sources/CArgon2, Tests (+ Fixtures with FAKE data)
docs/
```

## 3. Threat model

| Threat | Handled? | How |
|---|---|---|
| Vault file stolen (lost laptop, backup leak, Time Machine disk, cloud copy) | ✅ | Argon2id plus AES-256-GCM. Everything except a small header is encrypted. Guessing cost is set by the Argon2id settings and the strength of the master password |
| File tampered with or corrupted | ✅ | GCM authentication covers the whole file, header included. Tampering makes unlocking fail; the app never silently accepts a modified file |
| Attacker weakens the stored Argon2 settings | ✅ | The app refuses to open a file whose settings are below a minimum, and always saves with the current defaults |
| Device left unlocked | ✅ (partial) | Inactivity auto-lock. On macOS, also locks on screen lock or sleep. Content is hidden in the app switcher |
| Clipboard snooping | ✅ (partial) | Copied values are cleared after 30 s. On iOS they're local-only (no Universal Clipboard). On macOS they're marked concealed/transient so clipboard managers skip them; macOS has no public API to keep them off Universal Clipboard |
| Malware or a debugger on the unlocked device | ❌ | Out of scope. Swift can't reliably wipe strings from memory. On lock we discard everything and wipe key bytes where we can, but that is best effort |
| Weak master password | ⚠️ | A strength meter at setup and when changing the password. The app warns but doesn't block |

## 4. Cryptography (summary; normative details in VAULT_FORMAT.md)

```
master password ──Argon2id(salt, m, t, p)──► KEK (32 B)
KEK ──AES-256-GCM wrap──► wrapped vault key   (vault key = 32 random bytes, generated once)
vault key ──AES-256-GCM(AAD = header bytes)──► encrypted payload (all records + settings)
```

- **Argon2id defaults:** 256 MiB memory, 5 iterations, 4 lanes, 16-byte salt. Measured at 0.29 s on an Apple Silicon Mac (`Argon2Tests.defaultParametersTiming`); iPhone timing still to be measured, target under 1 s. The settings are stored in the header so they can be raised later. Minimum accepted on open: 64 MiB and 2 iterations.
- **The whole vault is re-encrypted on every save** with a fresh random nonce, then written atomically (temp file, then replace). A personal vault is well under 1 MB, so this is cheap, and it means no per-record metadata ever leaks.
- **Changing the master password:**
  - The user enters the current password and the new one twice.
  - New salt, new key-encryption key (KEK), and the existing vault key is re-wrapped. The local automatic backups are re-wrapped the same way, so none of them still opens with the old password.
  - Exported files elsewhere keep whatever password they were exported with. The UI says so.
- **"Rotate encryption key"** is a separate advanced action. It creates a new vault key and re-encrypts the vault and its backups. It will break Wi-Fi sync pairing once that exists.
- **iOS file protection:** the vault file uses `NSFileProtectionComplete`, an extra layer from iOS itself.
- **No Keychain, no Secure Enclave.** Deliberately: nothing is tied to one device, so the vault can move to a new phone.

## 5. Data model

The decrypted payload is JSON (see VAULT_FORMAT.md §5). The core types:

```swift
struct Record {
  let id: UUID
  var templateID: String        // "card", "login", "password", "note", later custom
  var templateVersion: Int
  var title: String             // every record has one ("Chase Visa", "GitHub")
  var favorite: Bool
  var fields: [String: String]  // keyed by template field ID; unknown keys are preserved
  var customFields: [CustomField]
  var createdAt, modifiedAt: Date
  var trashedAt: Date?          // in Recently Deleted, still restorable
  var deletedAt: Date?          // tombstone: contents wiped, kept for sync
}
struct CustomField { let id: UUID; var label: String; var kind: FieldKind; var value: String }
```

Every record carries `id`, `modifiedAt` and `deletedAt` from day one. That is what makes Wi-Fi sync a per-record merge later instead of a format change.

### Templates

Templates are **data, not code**. A template has an ID, a version, a display name, an SF Symbol icon, and an ordered list of fields. Each field has an ID, a label, a kind and flags. The built-in templates ship inside `VaultCore`. Later, user-defined templates will be stored in the payload's `templates` array using the same structure.

| Field kind | Behavior |
|---|---|
| `text` | Plain single line, copyable |
| `multiline` | Notes; not hidden |
| `password` | Hidden; reveal and copy buttons; generator button when editing |
| `pin` | Hidden, numeric keypad |
| `cardNumber` | Hidden except the last 4 digits; grouped display; Luhn check shown as a hint |
| `monthYear` | MM/YY |
| `url` | Copy and open-in-browser buttons |
| `email` | Email keyboard |

| Template | Icon | Fields |
|---|---|---|
| Credit Card | `creditcard` | number (cardNumber), expiration (monthYear), securityCode (pin), pin (pin), cardholderName (text), notes (multiline) |
| Login | `person.badge.key` | username (text), password (password), website (url), notes (multiline) |
| Password | `key` | password (password), notes (multiline) |
| Note | `note.text` | notes (multiline) |

The record's `title` plays the role of "name" for every template. Fields that don't fit go in custom fields, which any record can have (e.g. a security question on a Login).

**Versioning rule:** a newer template version may add fields, but must never remove or rename existing field IDs. Values whose field ID the app doesn't recognize are still kept and shown, labeled with the ID. Nothing is ever dropped silently.

## 6. App behavior

**Unlock and lock**
- First launch: create a vault (master password twice, with a strength meter and a warning that a lost password can't be recovered). Alternatively, import an encrypted export or an mSecure CSV.
- A wrong password shows a generic error. Argon2id's cost is the real throttle; the UI adds no fake delays.
- Locking drops the decrypted payload and the vault key and returns to the lock screen. Triggers:
  - Inactivity, 5 minutes by default. Options: 1, 2, 5, 10, 15, 30 or 60 minutes.
  - Manual ⌘L / Lock button.
  - On macOS: screen lock, sleep, or the app quitting.
  - On iOS: the timer keeps running in the background. The time we were backgrounded is recorded, and returning after the timeout locks before any content is shown.
- Inactivity means time since the last keyboard, mouse or touch event inside the app.
- When the app isn't active, a privacy cover hides content in the app switcher and screenshots.

**Main UI**
- macOS: `NavigationSplitView` with three columns:
  - Sidebar: All, Favorites, one entry per template, Recently Deleted.
  - Searchable list.
  - Detail view.
- iOS: `NavigationStack` with the same content.
- Search matches titles and non-secret fields.
- Detail view: each field has copy and reveal buttons. Edit mode supports adding and removing custom fields and opening the generator for password fields.
- Delete moves a record to Recently Deleted, which can be restored for 30 days. After that it becomes a tombstone that keeps only its ID and timestamps.

**Clipboard**
- On iOS: `UIPasteboard` with `.localOnly` and `.expirationDate` set to now + 30 s.
- On macOS: `NSPasteboard` marked with `org.nspasteboard.ConcealedType` and `org.nspasteboard.TransientType`. It is cleared after 30 s, but only if the clipboard still holds our value (checked with `changeCount`).
- The clear delay is a setting, 30 s by default.

**Automatic local backups**
- On each save, the previous vault file is kept as a rolling encrypted backup in the app's Application Support folder. We keep the last 10 plus one per day for 7 days.
- They are re-wrapped when the master password changes (see §4).
- "Restore from backup" is available from the lock screen.

## 7. Password generator

- **Length:** a slider from 4 to 32, default 16.
- **Character sets** (checkboxes):
  - letters `a–z A–Z`
  - numbers `0–9`
  - special characters, from an editable allowlist. Default: `` !@#$%^&*()-_=+[]{};:,.<>?/~ ``
- At least one set must be enabled. The allowlist may not be empty while special characters are on.
- **Randomness:** characters are picked with `SystemRandomNumberGenerator`, which is cryptographically secure, using `Int.random(in:using:)`, so there's no modulo bias.
- When the length allows, the result contains at least one character from each enabled set. This is done by placing one guaranteed character per set, filling the rest from the combined pool, then shuffling everything with the same secure generator.
- The strength estimate is shown as `length × log2(pool size)` bits.
- The generator settings are saved in the vault payload.

## 8. Import and export

- **Encrypted export/import (MVP):**
  - Export writes a copy of the vault file, protected by the current master password, through the share sheet, AirDrop, or Files/Finder.
  - Import either replaces the current vault or merges into it, using the same per-record merge that sync will use.
- **mSecure CSV import (MVP):**
  - Maps mSecure record types to our templates. Unknown types become a Note with custom fields, so nothing is lost.
  - The exact column mapping will be finalized from a **fake-data** mSecure export, which becomes a test fixture.
  - The UI warns that the CSV is plaintext and offers to move it to the Trash after a successful import.
- **Plaintext CSV export (later phase):** so you can always leave. Comes with heavy warnings.

## 9. Moving to a new device

- **Keep the vault in backups.** The vault lives in the app's container and is **not** marked `isExcludedFromBackup`. Developer reports say that flag also drops files from Quick Start device-to-device transfer and from Finder backups, which would defeat the purpose.
- **Keep it out of iCloud by user setting.** The user turns off iCloud Backup for Hesperides under Settings → [name] → iCloud → iCloud Backup. The app explains this during setup. Even if it were left on, iCloud would only ever hold ciphertext.
- **Fallbacks:** encrypted export via AirDrop (MVP), and Wi-Fi sync with the Mac (phase 2).
- **To verify on real hardware in phase 2:** Quick Start transfer with iCloud Backup for the app turned off, and restore from an encrypted Finder backup.

## 10. Wi-Fi sync

Implemented in `VaultCore/Sync` and `Apps/Shared/SyncCoordinator.swift`. Nothing listens on the network unless the Sync sheet, or the "Set Up from Another Device" screen, is open.

- **Discovery:** Bonjour service `_hesperides._tcp` via Network.framework. The TXT record holds:
  - `mode`: `sync` or `pair`
  - `id`: a random per-launch instance ID, so a device can ignore its own advertisement
  - in sync mode only, `tag`: the first 8 bytes of HMAC-SHA256(sync key, "hesperides:advert:v1"), so peers recognise the same vault without the vault ID being revealed
- **Transport:**
  - TLS 1.2 with a pre-shared key, cipher suite `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256`, which gives forward secrecy.
  - The listener accepts local-network connections only.
  - Messages are length-prefixed JSON, capped at 64 MiB.
- **Sync key:** HKDF-SHA256(vault key, salt = vault ID string, info = "hesperides:sync:v1"). Only devices holding the same vault can complete the handshake.
- **Pairing a new device:**
  1. The existing device (Sync → Add a Device) shows a random 6-digit code and listens with PSK = HKDF-SHA256(code, salt = "hesperides:pair:v1").
  2. The new device sends `pairRequest` and receives the encrypted vault file.
  3. The user types the master password on the new device. The master password never crosses the network.
  4. The code works once. Pairing stops after 3 failed handshakes.
- **Sync:**
  1. The initiator sends its sealed vault file.
  2. The responder opens it with its own copy of the vault key (`openSibling`), merges, saves, and replies with its merged file.
  3. The initiator merges that reply. Both now hold identical records.
- **Merge rules:**
  - Records are compared one by one by `id`, and the newer `modifiedAt` wins.
  - A tombstone beats edits made before its `deletedAt`.
  - Equal timestamps with different content are resolved deterministically, by comparing the records' JSON bytes, so all devices converge.
  - Not yet implemented: keeping both versions as a conflict copy when both sides edited the same record since the last sync.
- **Master password changes propagate:**
  - Changing the password records `masterPasswordChangedAt` in the payload.
  - On sync, the header from the most recent change is adopted, along with its salt and wrapped key, and local backups are re-wrapped.
  - The other device then unlocks with the new password.
- **Settings stay local.** Only records and the header are merged.
- **Entitlements:**
  - The macOS app needs `network.client` and `network.server`. They are used only for this.
  - iOS asks for Local Network permission (`NSLocalNetworkUsageDescription`, `NSBonjourServices`).
- **Verified:**
  - Unit tests run real TLS-PSK over loopback: full sync, a different vault rejected, a wrong pairing code rejected.
  - A manual end-to-end test between the macOS app and the iOS simulator: pairing, then two-way sync.

## 11. Phases

1. **MVP, macOS first:**
   - VaultCore (format, crypto, model, templates, generator) with tests and test vectors.
   - The macOS app: create/unlock, CRUD, search, favorites, Recently Deleted, auto-lock, clipboard, changing the master password, automatic backups, encrypted export/import, mSecure CSV import.
   - Then the iOS app on the same core.
2. ~~Wi-Fi sync~~ (done); verify the new-iPhone transfer on real hardware; conflict copies.
3. Custom templates, password history per field, weak/reused password audit, plaintext CSV export, maybe TOTP.
4. Android.

## 12. Open-source hygiene

- Signing config lives in `Config/Local.xcconfig` (gitignored). `project.yml` reads `DEVELOPMENT_TEAM` and `BUNDLE_ID_PREFIX` from it.
- The `.githooks/pre-commit` guard blocks:
  - vault files, including renamed ones (detected by their HSPD magic bytes)
  - CSVs outside the test fixtures
  - signing material
  - hard-coded Team IDs
  - anything gitleaks flags as a secret
- Test fixtures use only made-up data, e.g. card 4111 1111 1111 1111 and `user@example.com`.
- Before making the repo public, run `gitleaks git -v` over the full history.
