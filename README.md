# Glide

Dictation for the Mac that runs on the Mac and learns from your corrections. v2.0 is a ground-up Swift rebuild; the previous implementation lives on the [`v1.0`](https://github.com/GhentiLabs/glide/tree/v1.0) branch.

## Build

Needs macOS 26, Apple silicon, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate && open Glide.xcodeproj   # develop
cd Packages/GlideKit && swift test          # module tests
./scripts/release.sh                        # notarized DMG + appcast, uploaded to a draft GitHub release
```

## Source map

- `Glide/AppModel.swift` wires the app together. `Glide/Dictation` owns the hotkey, capture, active models, insertion and history.
  `Glide/Personalization` owns the dictionary, correction review, training schedule and run history.
  `Glide/Meetings` handles calls, imports and sharing. `Glide/Ghenti` owns the account. Common views live in `Glide/Shared`.
- `Packages/GlideKit` contains the Swift libraries, tests and `glide-bench`. `Learning` chooses the examples, `Recognizer`
  handles speech and `Cleaner` runs Tern and the shared LoRA trainer.
- `training/` contains the development datasets, recipes, evaluation fixtures and Core ML exporters. See its [guide](training/README.md).
- `services/api/` is the [Go service](services/api/README.md) for encrypted sync, sharing and opt-in uploads.
  On-device training runs without the service. Release and CI scripts live in `scripts/` and `.github/workflows/`.

## Tern cleanup

Glide cleans dictations with one of the Tern v1.0 models, picked in Settings. `TernModel.swift` pins a revision and every file's hash.

| Model | Download | Notes |
| --- | --- | --- |
| [Tern E2B Compact](https://huggingface.co/Stelath/tern-e2b-compact-coreml) | 3.90 GB | The default |
| [Tern E2B](https://huggingface.co/Stelath/tern-e2b-coreml) | 6.14 GB | The fp16 export Compact is made from |
| [Tern 0.8B](https://huggingface.co/Stelath/tern-0.8b-coreml) | 1.55 GB | The default on Macs with 8 GB of memory |

Each downloads over Wi-Fi only, into its own directory under Application Support. A model that's already there cleans until the picked
one has loaded. The model from before Tern, with anything it learned, is left in place.

In **Settings → Dictation → Writing style**, pick a running or previously used app and choose Formal or Casual. Choose Natural to
remove its override. Tern receives the style the model trained with, without surrounding screen text. Styled dictations stay out
of general cleanup training.

## Personal training

**Training → Train Now** evaluates speech and the selected cleanup model independently, including on battery. Automatic runs
check for idle time on external power and wait three days after that model's last completed run. Speech needs five recorded
corrections. Cleanup needs 32 corrections, at least eight reserved for testing. Automatic runs also need five new speech
corrections or ten new cleanup corrections, respectively. Learning from edits must be on.

Both tasks reserve corrections and untouched dictations by transcript. Glide keeps a candidate only if it reduces word edits
on reserved corrections without increasing errors on any untouched test dictation. Cleanup also checks 24 fixed safety cases.

- Speech replays saved dictation recordings against verbatim references. A local classifier compares the speech encoder's
  features for reviewed or repeated mishearings. The trainer also tests small changes to playback speed and learns when a
  more confident second pass helps. The speaker model used for meetings identifies the majority voice in the training
  dictations. Other voices and clips under a second keep the usual recognizer. Meeting recordings never enter training.
  The speech profile is encrypted with the recording key.
- All three Tern models train rank-8 LoRA adapters with the same MLX optimizer. Gemma E2B and Compact adapt the last five
  transformer layers. Qwen 0.8B uses the adapter slots throughout its two Core ML bodies. The downloaded weights stay intact.
  **Settings → Privacy → Delete Learning Data** also removes these personal adapters.

## Core ML exports

For a local integration test, set `GLIDE_TERN_DIRECTORY` to a complete model directory in the test scheme and run
`TernEngineTests`. The training test works on a temporary copy. To reproduce the export, use the pinned MLX base and the adapter folder from the model card,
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
