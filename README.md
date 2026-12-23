# Glide

Dictation for the Mac that runs on the Mac and learns from your corrections. v2.0 is a ground-up Swift rebuild; the previous implementation lives on the [`v1.0`](https://github.com/GhentiLabs/glide/tree/v1.0) branch.

## Build

Needs macOS 26, Apple silicon, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate && open Glide.xcodeproj   # develop
cd Packages/GlideKit && swift test          # module tests
./scripts/release.sh                        # notarized DMG + appcast, uploaded to a draft GitHub release
```

## Tern cleanup

Glide cleans dictations with one of the Tern v1.0 models, picked in Settings. `TernModel.swift` pins a revision and every file's hash.

| Model | Download | Notes |
| --- | --- | --- |
| [Tern E2B Compact](https://huggingface.co/Stelath/tern-e2b-compact-coreml) | 3.90 GB | The default |
| [Tern E2B](https://huggingface.co/Stelath/tern-e2b-coreml) | 6.14 GB | The fp16 export Compact is made from |
| [Tern 0.8B](https://huggingface.co/Stelath/tern-0.8b-coreml) | 1.55 GB | The default on Macs with 8 GB of memory, and the only one that trains on corrections |

Each downloads over Wi-Fi only, into its own directory under Application Support. A model that's already there cleans until the picked
one has loaded. The model from before Tern, with anything it learned, is left in place.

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
