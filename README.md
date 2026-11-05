# Hesperides

An offline password manager for macOS and iOS (Android later).

In Greek myth, the Hesperides were nymphs who kept the golden apples, together with a dragon that never slept. This app keeps your secrets the same way, in an encrypted file that stays on your devices.

- **No servers, no accounts, no cloud.** The vault is one encrypted file on your device.
- **Unlocked by your master password only.** Without it, the file shows nothing: not your records, not their titles, not their URLs.
- **Simple, documented crypto.** Argon2id and AES-256-GCM. The file format is specified in [docs/VAULT_FORMAT.md](docs/VAULT_FORMAT.md) and comes with test vectors.

> Status: early development. The macOS and iOS apps work, including local-network sync between them. See [docs/DESIGN.md](docs/DESIGN.md).

## Developing

```bash
git config core.hooksPath .githooks   # once per clone: enables the secret guard
brew install gitleaks xcodegen
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then fill in your Team ID
```

Then generate the Xcode project (it is gitignored; `project.yml` is the source of truth) and build:

```bash
xcodegen generate
open Hesperides.xcodeproj        # schemes: Hesperides-macOS, Hesperides-iOS
scripts/test.sh                  # unit tests, then the iOS UI tests (--no-ui skips them)
```

Debug builds have a scripted walkthrough that uses a throwaway vault with fake data and saves PNGs of each screen to `~/Library/Containers/<bundle id>/Data/tmp/ui-demo/`:

```bash
open build/DerivedData/Build/Products/Debug/Hesperides.app --args -uiDemo
```

`Config/Local.xcconfig` is gitignored, so your Team ID and bundle ID prefix never reach the repo. The pre-commit hook refuses to commit any of the following:
- vault files
- plaintext CSV exports
- signing material
- a hard-coded Team ID
- anything gitleaks flags as a secret

## License

[GPL-3.0](LICENSE)
