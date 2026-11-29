# Glide

Dictation for the Mac that runs on the Mac and learns from your corrections. v2.0 is a ground-up Swift rebuild; the previous implementation lives on the [`v1.0`](https://github.com/GhentiLabs/glide/tree/v1.0) branch.

## Build

Needs macOS 26, Apple silicon, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate && open Glide.xcodeproj   # develop
cd Packages/GlideKit && swift test          # module tests
./scripts/release.sh                        # notarized DMG + appcast, uploaded to a draft GitHub release
```

## Releasing

Installed copies update through [Sparkle](https://sparkle-project.org): they read `appcast.xml` from the latest published GitHub release, download the update in the background, and show a Restart button at the bottom left of the main window.

One-time setup: accept any pending agreement at developer.apple.com, save notary credentials with `xcrun notarytool store-credentials glide --apple-id <Apple ID> --team-id KSH6P6Y39N` (it asks for an app-specific password from account.apple.com), and run `./scripts/sparkle-key.sh` to put the update signing key in OpenBao and print the public key for `SUPublicEDKey` in `project.yml`.

Per release: bump `MARKETING_VERSION` in `project.yml`, commit, run `./scripts/release.sh` (one Touch ID tap for the key), check the draft, then publish it with `gh release edit v<version> --draft=false --latest`. Publishing is what the website and the updater pick up.

`swift run -c release glide-bench <folder>` (in `Packages/GlideKit`) scores the speech model on a folder of clips, each with a same-named `.txt` reference.
