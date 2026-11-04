# Hesperides

An offline password manager for macOS and iOS (Android later).

In Greek myth, the Hesperides were nymphs who kept the golden apples, together with a dragon that never slept. This app keeps your secrets the same way, in an encrypted file that stays on your devices.

- **No servers, no accounts, no cloud.** The vault is one encrypted file on your device.
- **Unlocked by your master password only.** Without it, the file shows nothing: not your records, not their titles, not their URLs.
- **Simple, documented crypto.** Argon2id and AES-256-GCM. The file format is specified in [docs/VAULT_FORMAT.md](docs/VAULT_FORMAT.md) and comes with test vectors.

> Status: design phase. See [docs/DESIGN.md](docs/DESIGN.md).

## Developing

```bash
git config core.hooksPath .githooks   # once per clone: enables the secret guard
brew install gitleaks xcodegen
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then fill in your Team ID
```

`Config/Local.xcconfig` is gitignored, so your Team ID and bundle ID prefix never reach the repo. The pre-commit hook refuses to commit any of the following:
- vault files
- plaintext CSV exports
- signing material
- a hard-coded Team ID
- anything gitleaks flags as a secret

## License

[GPL-3.0](LICENSE)
