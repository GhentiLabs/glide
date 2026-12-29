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
  `Glide/Personalization` owns the dictionary, correction review, voice profile and run history.
  `Glide/Meetings` handles calls, imports and sharing. `Glide/Ghenti` owns the account.
  Settings live in `Glide/Settings`, and common views live in `Glide/Shared`.
- `Packages/GlideKit` contains the Swift libraries, tests and `glide-bench`. `Learning` chooses the examples, `Recognizer`
  handles speech and `Cleaner` runs Tern for inference.
- `training/` contains the development datasets, recipes, evaluation fixtures and Core ML exporters. See its [guide](training/README.md).
- `services/api/` is the [Go service](services/api/README.md) for encrypted sync, sharing and opt-in uploads.
  On-device training runs without the service. Release and CI scripts live in `scripts/` and `.github/workflows/`.

## Inspecting a dictation

In History or an open correction, choose **Compare transcript stages** to see what changed. Search matches
every saved stage, so you can find a misheard name by its original spelling.

- `recognizerTranscript` is exactly what the speech recognizer returned, including vocabulary and voice-profile
  adjustments. Older records and secure-field attempts have no separate recognizer snapshot.
- `rawTranscript` is the input to cleanup, after trimming and contextual spelling. The comparison shows the
  spelling stage when it changed the text. Existing correction labels and training references use this field.
- `refinedText` is Glide’s output after cleanup and cursor formatting. `finalText` holds a subsequent edit, if any.

The recognizer snapshot travels with encrypted history when sync is on. Optional training uploads omit the new field.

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
remove its override. Tern receives the style in the prompt, without surrounding screen text.

Tern decides whether a speaker is apologizing or correcting a mistake from the surrounding words.
Glide passes both to the model without removing either.

**Settings → Dictation → Text and sound → Spoken quotation marks** is off by default. Enable it to put a short
sentence-final phrase in quotes when you say “quote unquote” just before it. For example, “They called it quote
unquote ready for review” becomes “They called it ‘ready for review’.” If Tern drops words or the new quotes,
Glide keeps the wording from before model cleanup.

## Contextual spellings

With **Learn from my edits** enabled, Glide looks for repeated word and phrase corrections in separate dictations.
It matches up to five words on each side of an edit. Nearby words, version numbers and comparisons help distinguish
“Quinn 3.5” from “Ask Quinn about the model.” A repeated correction can also join a name like “Alpha XIV” into
“AlphaXIV” or format a spoken decimal like “point eight B” as “0.8B.”

Glide checks proposed rules against untouched dictations before enabling them. The longest matching phrase wins,
and replacements run once before Tern cleanup. No recordings or model training are required.
Pause a spelling under **Dictionary → Contextual spellings**. Removing the supporting corrections removes the
rule once there is too little evidence.

## Personal training

Voice profile training runs only when you select **Training → Train Now**. It requires **Learn from my edits**,
at least five recorded speech corrections, a held-out correction and untouched audio.

- Only reviewed mishearings or corroborated dictionary corrections teach the profile. Glide aligns the corrected words
  with the raw transcript and leaves writing edits out. A stable split reserves about one transcript in four for testing.
- Fluid Speech Pro's weights stay fixed. The profile compares acoustic features of misheard words, checks nearby words
  for ambiguous names and can retry uncertain speech at a slightly different speed. Only the majority speaker in the
  training recordings gets these changes. Meetings never enter training.
- Glide replays both profiles with the same dictionary. A candidate must miss fewer corrected words on held-out audio.
  A regression on any tested recording vetoes the update. Untouched dictations only check for regressions.
  Case and punctuation changes count separately. The Training page can replay regressions while recordings are retained.
- Glide encrypts the speech profile with the recording key. The app uses the shipped Tern models for cleanup and ignores
  old personal rewriter adapters. **Settings → Privacy → Delete Learning Data** also removes those adapters.

## Core ML exports

For a local integration test, set `GLIDE_TERN_DIRECTORY` to a complete model directory in the test scheme and run
`TernEngineTests`. The offline LoRA test works on a temporary copy. To reproduce the export, use the pinned MLX base and the adapter folder from the model card,
PyTorch 2.9 and coremltools 9.0. Run each part separately to limit conversion memory. The compact packer can
also start from the [original fp16 export](https://huggingface.co/Stelath/tern-e2b-coreml/tree/8acece6db26dfa31f7fab49afddcc170fced50d5)
as `$OUTPUT`. It processes one matrix at a time and keeps the embedding files packed at 4 bits.

```sh
for part in tables project body{0..6} head{0..1}; do
  python training/coreml/gemma.py "$BASE" "$ADAPTER" "$OUTPUT" "$part" || exit 1
done
python training/coreml/compact.py "$OUTPUT" "$COMPACT"
```

## Benchmarking a change

`swift run -c release glide-bench <folder>` (in `Packages/GlideKit`) scores the speech model on a folder of clips, each with a same-named `.txt` reference.

For speech or cleanup changes, commit your work, run `python3 benchmark/compare.py` (Python 3.11+ and Xcode) on a quiet,
plugged-in Mac and paste the table into the pull request. The script alternates your checkout with its common ancestor
with `origin/main`. Use `--base HEAD` to measure timing noise. Both revisions need this benchmark.

The first run downloads [LibriSpeech dev-clean](https://www.openslr.org/12) (338 MB, CC BY 4.0) and copies or downloads
the speech and Tern Compact models. It fails if any of the seven clips gains even one word error before or after cleanup,
or if any of the 442 cleanup cases that previously passed now fails. Review changes to raw transcripts and cleaned text
on stderr, even when error counts match. The 20 prompt cases use natural style because Glide has no prompt style.

Timing is advisory. Treat overlapping ranges or a single run as inconclusive and repeat any apparent speedup. Each
clip arrives whole, so the times cover warm inference after release and exclude work during recording.

## Releasing

Installed copies update through [Sparkle](https://sparkle-project.org): they read `appcast.xml` from the latest published GitHub release, download the update in the background, and show a Restart button at the bottom left of the main window.

One-time setup: accept any pending agreement at developer.apple.com, save notary credentials with `xcrun notarytool store-credentials glide --apple-id <Apple ID> --team-id KSH6P6Y39N` (it asks for an app-specific password from account.apple.com), and run `./scripts/sparkle-key.sh` to put the update signing key in Google Secret Manager and print the public key for `SUPublicEDKey` in `project.yml`.

Per release: bump `MARKETING_VERSION` in `project.yml`, commit, run `./scripts/release.sh`, check the draft, then publish it with `gh release edit v<version> --draft=false --latest`. Publishing is what the website and the updater pick up.
