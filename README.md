# Glide

Dictation for the Mac that runs on the Mac and learns from your corrections. v2.0 is a ground-up Swift rebuild; the previous implementation lives on the [`v1.0`](https://github.com/GhentiLabs/glide/tree/v1.0) branch.

## Build

Needs macOS 26, Apple silicon, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate && open Glide.xcodeproj   # develop
cd Packages/GlideKit && swift test          # module tests
./scripts/release.sh                        # notarized DMG + appcast, uploaded to a draft GitHub release
```

## Tern E2B cleanup

Glide uses [Tern E2B Compact](https://huggingface.co/Stelath/tern-e2b-compact-coreml) via `Cleaner.tern()`.
The first download is 3.90 GB, over Wi-Fi only. The pinned revision has a separate directory under Application Support. An existing
Qwen model and its personal adapter are left in place, and clean until Tern has loaded. Macs with 8 GB of memory stay on Qwen.
Dictionary learning continues, but the Qwen-only nightly weight trainer is disabled on the Tern path. Use `Cleaner()` in AppModel
to return to the previous model and trainer.

For a local integration test, set `GLIDE_TERN_DIRECTORY` to the downloaded model directory and run
`TernEngineTests`. To reproduce the export, use the pinned MLX base and the adapter folder from the model card,
PyTorch 2.9 and coremltools 9.0. Run each part separately to limit conversion memory. The compact packer can
also start from the [original fp16 export](https://huggingface.co/Stelath/tern-e2b-coreml/tree/8acece6db26dfa31f7fab49afddcc170fced50d5)
as `$OUTPUT`. It processes one matrix at a time and keeps the embedding files packed at 4 bits.

```sh
for part in tables project body{0..6} head{0..1}; do
  python training/coreml/gemma.py "$BASE" "$ADAPTER" "$OUTPUT" "$part" || exit 1
done
python training/coreml/compact.py "$OUTPUT" "$COMPACT"
```

## Releasing

Installed copies update through [Sparkle](https://sparkle-project.org): they read `appcast.xml` from the latest published GitHub release, download the update in the background, and show a Restart button at the bottom left of the main window.

One-time setup: accept any pending agreement at developer.apple.com, save notary credentials with `xcrun notarytool store-credentials glide --apple-id <Apple ID> --team-id KSH6P6Y39N` (it asks for an app-specific password from account.apple.com), and run `./scripts/sparkle-key.sh` to put the update signing key in Google Secret Manager and print the public key for `SUPublicEDKey` in `project.yml`.

Per release: bump `MARKETING_VERSION` in `project.yml`, commit, run `./scripts/release.sh`, check the draft, then publish it with `gh release edit v<version> --draft=false --latest`. Publishing is what the website and the updater pick up.

`swift run -c release glide-bench <folder>` (in `Packages/GlideKit`) scores the speech model on a folder of clips, each with a same-named `.txt` reference.
