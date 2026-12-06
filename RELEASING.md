# Releasing Ampere for Mac

Releases are built, signed, notarized, and published on a Mac using the shared `macos-release-tools` and [release.conf](release.conf) (which holds all repo names and settings, with no secrets).

## One-time Mac setup

1. Clone the shared release tools:

   ```bash
   git clone git@github.com:ghostmodel-core/macos-release-tools.git ~/.macos-release-tools
   git -C ~/.macos-release-tools pull --ff-only    # to update later
   ```

2. Ensure **Xcode 27+** and **`gh`** (`/opt/homebrew/bin/gh`, logged in with write access to `app-dist/ampere-releases` and `app-dist/homebrew-tap`) are installed.

3. Configure signing & notarization:
   - A **Developer ID Application** certificate (with private key) in the login keychain (auto-detected if unique, otherwise `export CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)"`).
   - Notary credentials in your shell environment: `export NOTARY_PROFILE=<name>` (created with `xcrun notarytool store-credentials <name>`), or `NOTARY_KEY_ID`, `NOTARY_ISSUER`, and `NOTARY_KEY_PATH`.

## Local builds

```bash
T=~/.macos-release-tools
$T/build-macos-app.sh --host --debug                      # quick local debug build
$T/build-macos-app.sh --release --universal --dmg --zip   # dist/Ampere-<release id>.dmg and .zip
open dist/Ampere.app
```

## Public release (GitHub Releases + Homebrew tap)

Commit and push `main` to `origin` first (`release-public-macos.sh` fast-forward pulls `main` and tags that commit — no version commit is created):

```bash
zsh -lc '~/.macos-release-tools/release-public-macos.sh --dry-run'   # plan only
zsh -lc '~/.macos-release-tools/release-public-macos.sh --yes'       # build, sign, notarize, publish, update cask, prune
```

### Release notes & tips

- **Non-interactive publish**: pass `--yes` (or `-y`) to skip the `"publish publicly?"` confirmation prompt after notarization.
- **Login shell / PATH**: run via `zsh -lc '...'` (or ensure `/opt/homebrew/bin` is on `PATH`) so `gh` and `NOTARY_*` / `CODESIGN_*` exports from `~/.zprofile` / `~/.zshrc` are loaded.
- **What happens & timing**:
  - Stamps UTC calver version (`YYYY.MM.DD`) and build/release ID (`YYYY.MMDD.HHMMSS`).
  - Builds universal (`arm64` + `x86_64`) Release binaries via SwiftPM and embeds `AmpereWidget.appex` via [Tools/embed-widget.sh](Tools/embed-widget.sh).
  - Signs and notarizes both `Ampere.app` and `Ampere-<release id>.dmg`.
  - Tags `mac-v<release id>` on `origin`, publishes the DMG to [app-dist/ampere-releases](https://github.com/app-dist/ampere-releases) (never marked `latest`), updates `Casks/ampere.rb` in [app-dist/homebrew-tap](https://github.com/app-dist/homebrew-tap), and prunes older `mac-v*` releases down to the 2 newest.
  - Expect ~2–3 minutes end to end (mostly waiting on Apple notarization).
