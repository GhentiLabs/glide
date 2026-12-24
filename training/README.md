# Glide training

This folder covers model development and export. The [on-device training pipeline](../README.md#personal-training)
runs in Swift in GlideKit. It adapts speech recognition only. The app uses Gemma and Qwen for cleanup inference.
The earlier experiments below include the models that preceded Tern.

Only public or synthetic data is used here. The user's own dictations never leave the Mac.

## Data (runs on the Mac)

| Script | Output | Private HF repo |
| --- | --- | --- |
| `build_dataset.py` | ~3,000 h English speech, 16 kHz Opus, from `sources.py` | `Stelath/glide-asr-en` |
| `build_cleanup.py` | spoken → written text pairs, rule-made and teacher-made (see Cleanup recipe) | `Stelath/tern-pairs` (the last two passes, synthetic addendum and benchmark) |

`build_dataset.py` resumes where it stopped. Both have `--selftest`.

### Tern Pairs revisions

[The original dataset](https://huggingface.co/datasets/Stelath/tern-pairs/tree/v1.0.0) has 132,322 training pairs and a 425-case benchmark.
[Version 1.1.0](https://huggingface.co/datasets/Stelath/tern-pairs/tree/v1.1.0) adds 1,600 synthetic examples to the training split and 17 benchmark cases.
The held-out split is unchanged at 4,000 pairs. The published benchmark scores refer to the original 425 cases.

Pin the revision for the next training run. To use the local Parquet layout expected by the training scripts,
run this with the Hugging Face `datasets` library and access to the private repository.

```python
from pathlib import Path
from datasets import load_dataset

data = load_dataset("Stelath/tern-pairs", "pairs", revision="v1.1.0")
out = Path("build/tern-pairs-v1.1.0")
out.mkdir(parents=True, exist_ok=False)
for split in ("train", "test"):
    data[split].to_parquet(out / f"{split}.parquet")
```

The full builder already includes the same synthetic examples. To regenerate only the addendum, run
`uv run training/build_cleanup.py --out build/tern-pairs addendum` from the repository root.
Use either the tagged dataset or a fresh full build to avoid counting the examples twice.
The RunPod script reuses an existing `data/train.parquet`, so use a fresh data directory for an updated build.

## RunPod

```bash
pip install "nemo_toolkit[asr]" trl vllm flash-linear-attention causal-conv1d
hf download Stelath/glide-asr-en --repo-type dataset --local-dir /workspace/glide-asr-en
python asr/prepare_manifests.py /workspace/glide-asr-en /workspace/asr
```

1. **Teacher labels**: serve each teacher with vLLM in turn (Nemotron 3.5 Transcribe needs the NeMo Speech
   setup from its model card; Qwen3-ASR-1.7B needs `pip install qwen-asr`), then
   `python asr/teacher_labels.py transcribe /workspace/asr/train.jsonl nemotron.jsonl --model nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B`,
   the same with `qwen.jsonl --model Qwen/Qwen3-ASR-1.7B`, and
   `python asr/teacher_labels.py merge /workspace/asr/train.jsonl nemotron.jsonl qwen.jsonl /workspace/asr`.
   Where the teachers agree, their text replaces the source label. Where only one agrees with the source label,
   that teacher's text is used. Clips with no agreement are dropped. Some YODAS labels cover only part of their clip;
   relabelling replaces those with the full text.
2. **ASR RL loop, no fine-tune**: `bash asr/rl_loop.sh FluidVoice-Labs/fluid-speech-pro /workspace/asr 5`. Fluid
   Speech Pro loads through the pinned `asr/fluid_speech.py`, since it adds one block a plain NeMo load rejects.
   Each round, `mine_hard.py` transcribes 200k training clips with the newest model and keeps the ones it gets
   wrong (skipping clips where it agrees with a teacher, since their label is in doubt), `grpo_tdt.py` trains on
   them with a second voice mixed into 30% of clips, and the round is kept only if test WER drops. The loop stops
   at the first round that doesn't help. The recognizer stays verbatim: fillers are the cleanup model's job.
   `asr/finetune.py` (supervised fine-tune on the teacher labels) is kept but not part of this plan: on imperfect
   labels it makes the model copy their errors, which RL scored against the same labels mostly avoids.
3. **Cleanup**: `bash cleanup/runpod_cleanup.sh` runs everything in Cleanup recipe below on one GPU.

## Cleanup recipe

**Test set.** `cleanup/testset.jsonl` has 442 made-up dictations with the text they should become: fillers, repeats, restarts without
a cue ("we should, the meeting is on Friday"), a wrong word right before the right one ("a carpet a carpenter"), words broken off and
said again ("on the t on the table"), sentences cut in two by a pause, spoken corrections, names the recognizer got wrong and ordinary words that only sound like one, good text to leave alone (real
"like", deliberate repeats, questions and requests, either/or questions, "never mind" and "the problem is" that are meant), the casual, formal and prompt styles, and dictations
with nearby on-screen text that must not leak in.
`cleanup/score.py outputs.jsonl` reports how often each defect was fixed and how often good text came through intact, separately, since
one number hides a model that fixes more by breaking more. A defect counts as fixed only if nothing else was lost.
`coreml/run_testset.py` runs a converted model over it with latencies, and `cleanup/eval.py` a checkpoint. A model ships at
80% of restarts and 90% of fillers fixed, 98% of good text intact, and a typical dictation under 0.35 s.

**Break set.** `cleanup/breakset.jsonl` has 555 made-up sentences meant to trip the model: words repeated on purpose ("Walla Walla"),
"not Tuesday, not Wednesday", cue words that are meant ("scratch that itch"), lists, quotes, other languages, and numbers of fourteen
kinds, both spelled out and as the app's recognizer writes them. `cleanup/breakset.py outputs.jsonl` scores them. Half are held out:
training data is written from the "tune" half only, and the bar is read on the held half. On 22 Dec 2026 Tern lost or changed nothing
in the recognizer's own numbers there, but 30% of numbers in words and 16% of everything else came out wrong, and 7 answers in the whole
set ran on without end (the model Glide ships: 22%, 11% and 4). In the fourth pass's pairs a word said twice in a row is almost always a
mistake to delete (kept in 535 of 13,785), so the model learned to delete it.

The model Glide ships and the best of this recipe (21 and 22 Dec 2026), all 0.8B in 8-bit, **scored on the Neural Engine, where the app
runs them**. Each pass is a short fine-tune of the model before it on fresh pairs. The first blend averages the full run (0.4) and the
third pass (0.6); the fourth pass starts from it, and the second blend is half of each. The shipped model was never taught styles, nearby
text or known words:

| | Shipped | First blend | Fourth pass | Second blend | Bar |
| --- | --- | --- | --- | --- | --- |
| Restarts without a cue, fixed | 0% | 73% | 73% | **73%** | 80% |
| Fillers | 33% | 95% | 95% | 95% | 90% |
| Good text left intact | **96.4%** | **96.4%** | 98.2% | 98.2% | 98% |
| Repeats | 40% | 92% | 88% | 92% | |
| Spoken corrections | 22% | 93% | 85% | 93% | |
| Broken-off words | 0% | 100% | 100% | 100% | |
| Sentences cut by a pause | 0% | 90% | 70% | 90% | |
| Misheard names, given the right one | 0% | 35% | 25% | 30% | |
| Casual / formal / prompt style | 20 / 5 / 5% | 100 / 95 / 65% | 100 / 90 / 50% | 100 / 95 / 50% | |
| Meant openings kept ("the problem is") | 100% | 100% | 100% | 100% | |
| Nearby text kept out | 0% | 100% | 100% | 100% | |

**The second blend is the best and is published as [Tern 0.8B](https://huggingface.co/Stelath/tern-0.8b-coreml). It still misses the bar on restarts** by four of 51. The fourteen it misses are left as they were said,
so they cost a fix but lose nothing. The prompt style isn't ready in any of them: it can add a requirement nobody gave.

**Score on the Neural Engine, not in MLX.** The first blend passed in MLX (80% of restarts, 98.2% of good text) and not on the Neural Engine.
The conversion is exact: the same packages on the GPU give the MLX answers for all 164 restarts and good sentences. The Neural Engine's own
fp16 arithmetic changes 7 of them, 8-bit or not, where the model was nearly undecided. A plain dictation takes 0.15 s at the median and
0.20 s at p95 on an M1 Pro. A kind has 10 to 52 cases, so a few points between two runs are noise, and both blends were chosen with this
same test in view.

What each run got wrong traced back to the data:

- *Small run* (120k pairs; in MLX, 80% of restarts and 82% of fillers). An abandoned opening that still reads as part of the sentence ("we should
  start with...") taught it to drop openings that were meant; rule-made ones are now only used where the join is audibly broken. The teacher
  filter took a bullet's capital for an added name and dropped two thirds of the prompt lists.
- *Full run.* A wrong word was always given up on at once. People often notice a word or two later ("the bus leaves the train leaves at
  ten"), stop inside the wrong word ("to Sa to Tom") or say "no" before "never".
- *Second pass* (in MLX, 80% of restarts and 93.8% of good text). "And" counted as a word people back up to, so "and wash and dry the towels" was taught
  as "and dry the towels". `lookalike` in `noise.py` now also makes good text that sounds taken back.
- *Third pass.* "The piano up the stairs" still lost its piano, since "up", "of" and "into" didn't count as words that join. Lists said without
  commas ("the tent the stove and two lamps") were 0.6% of the pairs and "Tuesday, not Thursday" 0.1%. The fourth pass had all
  three fixed, and good text on the Neural Engine went from 96.4% to 98.2%.

**Tried and dropped: corrections by a second model.** The full run's model drafted texts it had never seen, Muse Glimmer 1.5 (30B, Apache
2.0) put right what was wrong with them, and the model trained briefly on that. Restarts stayed at 69% and the prompt style fell from 70% to
55%, though Glimmer itself fixes 86% of restarts. The code is in the history before this change.

**Data.** `build_cleanup.py` keeps the exact targets of the first run, written text made spoken by rules (`cleanup/noise.py`), and adds what
that run lacked: restarts without a cue, broken-off words, false sentence breaks, fillers without commas, and "like" and repeats that are
meant. Where our recognizer got one name wrong on labelled public speech (about one clip in four with a rare name in it), the pair puts it
right if the name is among the known words or on screen, and keeps what was heard if it is not. `cleanup/teacher.py` has a large open
model (Qwen3.5-35B-A3B, Apache 2.0) clean up public speech transcribed by our own recognizer (YODAS), and write the formal and prompt
versions. A rewrite is dropped if a name, number or negation went missing or anything was added. Some pairs of every kind carry
nearby text the target ignores.

**Prompt.** The system prompt is unchanged. A style, known words that sound like something in the transcript, and nearby text go at the front of the user's message (`user_turn` in
`cleanup/common.py`), after the part the app caches, so a plain cleanup costs what it did.

**Spoken edits.** `build_cleanup.py` includes paired synthetic paragraphs with a restart across a pause and
an example that should survive intact. The addendum includes 560 examples that keep an apology or literal
mention, 140 that preserve an apology while correcting a separate detail, 520 restarts and 380 unchanged
paragraphs. Formal and casual examples each account for 140 rows. Evaluate `apology` and `apology_repair`
alongside `spoken_restart` and `spoken_literal`. A formal rewrite may rephrase an apology but must keep it.
Check the exact-match column for quote punctuation. The optional conversion of spoken quotation marks
runs in the app before inference and is tested in `CleanerTests`.

**Training.** `cleanup/sft.py`, one epoch, with an extra penalty on the words of the message that the answer leaves out
([Mind the Pause](https://arxiv.org/abs/2605.12242)). There is no RL step: it added nothing (below), and its script is in the history before
this change. Qwen3.5 0.8B and 2B train on the same pairs, and the 0.8B ships unless the 2B is clearly better at the styles. A later pass is
66k pairs, 45k of them fresh, at a lower learning rate (about $1.60 on one RTX PRO 6000). The 2B has not been trained yet.

## Gemma 4 E2B cleanup experiment on Apple silicon

Use the public and synthetic Parquet files from a previous `build_cleanup.py` run. The data builder needs PyArrow and
num2words. The adapter and evaluation scripts use mlx-lm 0.32.2 with a local copy of
[Gemma 4 E2B IT 4-bit](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit). Run from the repository root, using
fresh output directories.

```sh
python training/cleanup/harden.py "$PREVIOUS_DATA" build/pairs
python training/cleanup/contrast.py build/pairs build/contrast
python training/cleanup/gemma_fit.py "$GEMMA" build/pairs build/adapter --steps 500
python training/cleanup/gemma_eval.py "$GEMMA" build/base-results
python training/cleanup/gemma_eval.py "$GEMMA" build/tuned-results --adapter build/adapter
python training/coreml/run_testset.py "$TERN" build/tern-challenge.jsonl --challenge
```

The builder filters overlapping inputs and conflicting labels, replaces the older teacher's prompt rewrites and adds
controlled examples of numbers, names, restarts, deliberate repeats, unrelated screen text and other failures. Keep
`testset.jsonl`, `breakset.jsonl` and `challenge.jsonl` out of training. Only the tune split of the break set is for
failure analysis. The challenge score requires the reference wording after ignoring case and sentence punctuation.
The separate corrective pass mixes replay examples with short requests under conflicting screens, deliberate
repeats and dictated prompts whose constraints are present in the input. Keep using the original validation set.

The local pilot updates rank-8 adapters in the last 16 layers on four pairs per step. It skips examples longer than
256 tokens instead of cutting answers short. It uses the same non-thinking system prompt at training and evaluation,
without the eight examples used for the earlier baseline. The MLX scores measure generation quality on the GPU.
Check a converted model on the actual Neural Engine before making a release decision.

## First RunPod run (25 Nov 2026)

One RTX PRO 6000 for about 6.5 h, $18. Teachers labelled 366k clips (885 h, a third of the training shards);
both agreed on 83%, and 7% were dropped. Five RL rounds from Fluid Speech Pro, each kept:

| | Fluid Speech Pro | Round 5 |
| --- | --- | --- |
| Dev (teacher labels) | 3.47% | 3.20% |
| Dev, YODAS only, fillers removed | 3.95% | 3.67% |
| Test (original labels: Common Voice, LibriSpeech-PC, VoxPopuli) | 6.98% | 7.01% |

The gain is on spontaneous speech (YODAS), which the test set doesn't contain; read speech is unchanged and
VoxPopuli test got slightly worse. Dev clips come from the same videos as training clips, so dev overstates it.
Round 5 is `round-5.nemo` on the `glide-training` network volume and `~/glide-data/models/` on the Mac.

**Decision: Glide keeps Fluid Speech Pro.** A local check found no real gain. It used 1,500 held-out YODAS clips
from shards the run never downloaded and 1,700 of the user's own dictations, with Qwen3-ASR-1.7B (MLX, on the
Mac) as the reference. Dictations scored 7.12% for the base and 7.06% for round 5, fillers ignored, a difference
inside the 95% interval. On YODAS, round 5 scored better against Qwen and worse against the Granary labels by
the same amount. It changed about 10% of clips, and mostly in transcription style: keeping "uh", "gonna" and
spelled-out numbers, and splitting some tech terms. The base already agrees with the teachers on most clips, so
GRPO on public data has little left to learn. The user's own audio, through the on-device loop, is the better
place to look for gains.

## Cleanup run (26 Nov 2026)

One H100 for about 6 h, $26. Each model got SFT on 500k pairs, then 60 GRPO steps (512 prompts × 8), and was scored
on 2,000 test pairs:

| | Reward | Exact | Adds a word |
| --- | --- | --- | --- |
| Qwen3.5-0.8B, base | 0.433 | 18.2% | 49.7% |
| Qwen3.5-0.8B, SFT | 0.978 | 85.2% | 2.1% |
| Qwen3.5-0.8B, SFT + GRPO | 0.977 | 85.1% | 2.4% |
| MiniCPM5-1B, base | 0.033 | 10.5% | 67.2% |
| MiniCPM5-1B, SFT | 0.977 | 84.9% | 2.1% |
| MiniCPM5-1B, SFT + GRPO | 0.977 | 84.8% | 2.2% |

SFT does all the work and GRPO adds nothing. After SFT, 65–76% of GRPO groups gave all eight samples the same
reward, so there was little signal. The two models tie, so Qwen ships: it is smaller. The test pairs come from
the same rule-made pipeline as training, so these scores are an upper bound for real dictation. The SFT and GRPO
models are in `cleanup/` on the `glide-training` network volume.

On the user's 1,707 dictations (Fluid Speech Pro transcripts, Qwen SFT in MLX bf16 on the M1 Pro, run locally),
the model is safe but under-cleans. Among the 1,686 non-empty transcripts, one output added a word, none came out
longer than its input, and none answered a request. But it kept "um" or "uh" in 36 of the 58 transcripts that had
one, removed only 44 of 81 repeated words, and resolved only 1 of 21 spoken corrections ("no wait", "I mean").
On the 21 empty transcripts it invents a sentence, so the app must skip cleanup when the transcript is empty. Its
latency had a median of 0.34 s and a p95 of 1.0 s, at 74 tokens/s. Real fillers and corrections are what the
rule-made pairs miss. The next data source should be teacher rewrites of real Parakeet output.

The app ran the SFT model in MLX, 8-bit (830 MB): it scored the same as bf16 on the dictations, at a 0.24 s median
and 0.73 s p95. It now runs the Core ML split model on the Neural Engine (see Energy, and Swift runtime below).

## Core ML probe (27 Nov 2026)

`coreml/` holds the cleanup model rewritten for Core ML (`qwen35.py`), the converter, a greedy harness with copy
speculation (the transcript's own tokens are the guess, checked K at a time) and `patch_lora.py`. It was measured on the
M1 Pro, with made-up sentences only.

- **Exact on the GPU in fp16.** Greedy output matched Hugging Face on all test sentences, plain and speculative. The
  rewrite has fixed shapes, takes K=16 tokens a call, keeps the KV cache and the linear-attention state as Core ML
  state, and uses the chunked gated delta rule with the triangular inverse as 4 matmuls.
- **GPU only: slower than MLX.** 18.7 ms per generated token (K=1) against about 9.5 ms in MLX 8-bit, and 34 ms per
  16-token call. A cleanup took a 358 ms median with speculation (520 ms without), before the prompt cache.
- **8-bit, linear weights only.** Quantizing the embedding, conv or gains as well broke greedy output: it never
  emitted the end token. On the GPU, 8-bit is correct but slower (57 ms per call).
- **On the Neural Engine, after three rewrites.** Each one was needed for the compiler to accept the model, found by
  bisecting with the compiler's log (`ANECompilerService` code 22, MIL→EIR `bad_cast`):
  - no matmul of a tensor with itself (`X @ X`): the inverse's powers are computed as X·(I+X) − X;
  - one Core ML state per layer: two layers updating slices of one stacked state fail;
  - at most 12 layers per model, so the body is two models; the 248k-row embedding and head stay off it. The embedding
    is a row read by the caller, and the head is its own model in vocabulary slices of 15,520 rows.
- **Neural Engine numbers.** Both 12-layer halves run all their ops there. Output matched Hugging Face on every test
  sentence. One 16-token call takes 27.6 ms: 10.9 + 10.2 ms for the 8-bit body halves on the Neural Engine and 6.5 ms
  for the fp16 head on the GPU. 8-bit helps there (fp16 halves take about 13.5 ms each), but not for the head on the
  GPU (10.7 ms). A call costs about the same at K=1 (30.8 ms), so the Neural Engine wants few, full calls.
- **Cleanup latency.** With the shared prompt prefix (68 tokens) cached and copy speculation matched without case or
  punctuation, a cleanup took a 157 ms median and 290 ms at most on five made-up sentences (MLX's 240 ms median was on
  the user's dictations, so these don't compare; see Energy). Python drove these
  runs and copied state through it, so Swift should be a little faster. Power wasn't measured.
- **Load.** The first load compiles for the Neural Engine, about 19 s per half; after that a load takes 0.1 s. A patched
  add-on means one recompile, about 40 s, at night.
- **Patching the add-on works.** LoRA A/B consts stay fp16 under their own names (const deduplication is turned off).
  Overwriting their bytes in `weight.bin` and recompiling (0.75 s) gives the same predictions as torch with the same
  add-on on 281 of 285 positions, the rest being fp16 rounding, while the add-on changed 64 of them. This was checked
  on the single GPU model; the split Neural Engine packages hold the same consts but haven't been patched yet.

## Training probe (27 Nov 2026)

`coreml/train_probe.py` times the nightly LoRA (rank 16, scale 10) on the 8-bit model in MLX, over 64 made-up pairs
on the M1 Pro. MLX Python runs the same kernels as MLX Swift; the model code is still mlx-lm's, with the gated delta
rule swapped for ours.

- **Our chunked gated delta rule makes every layer trainable.** MLX's own linear-attention kernel has no gradient, and
  its reference steps one token at a time. Ours is the chunked form the Core ML model uses, in plain MLX ops: the
  same loss as the reference and gradients within 0.01%, at 276 ms a pair against 856 ms. Chunks of 16 tokens;
  32 and 64 lose fp32 precision on heads with strong decay (layers 5 and 8).
- **The shared prompt runs once per batch.** 68 of a pair's ~105 tokens are the system prompt, the same in every pair.
  Running it once, copying its keys/values and recurrent state to every row and then running only each row's own
  tokens gives the same loss and cuts the work by about 60%.
- **Cap MLX's buffer cache.** Uncapped, batched runs slow down 1.5–2× after the first epoch; at 512 MB they hold steady.
- **Result.** Adapters in all 24 layers, batch 8, shared prompt: **90 ms a pair**, steady over 12 epochs, 4.9 GB peak.
  Today's app trains only the top layer at 104 ms a pair. Caching the frozen lower half (adapters in the top 12 only)
  gave 175 ms at batch 4, and computing the head only on answer tokens saved nothing, so neither is kept.
- **Learning rate.** The app's 1e-3, and 1e-4, make the loss climb with adapters in every layer; 2e-5 is stable.
- **Energy.** One 12-epoch run over 64 pairs (768 pair-steps, 76 s) drew about 16 W above idle, almost all GPU:
  about 1.6 J a pair per epoch. A night of 100 pairs × 5 epochs would be about 0.8 kJ, 0.2 Wh, in under a minute.
- **Not measured yet.** Whether all-layer adapters fix more real edits than the top layer alone; that needs the
  held-out check on the Mac.

## Energy (27 Nov 2026)

`coreml/power.sh` runs each engine for 45 s over made-up sentences under `powermetrics` (sudo; this macOS keeps the
IOReport energy counters frozen for unprivileged processes, and the battery's telemetry updates about once a minute).

| | CPU | GPU | ANE | total | cleanups/s | energy per cleanup above idle |
| --- | --- | --- | --- | --- | --- | --- |
| idle | 2.6 W | 0.2 W | 0 | 2.8 W | | |
| Neural Engine path (Python) | 3.1 W | 1.3 W | 1.4 W | 5.9 W | 3.8 | 0.8 J |
| MLX 8-bit (Python) | 5.5 W | 12.7 W | 0 | 18.2 W | 5.5 | 2.8 J |

- **The whole chip uses about 3.5× less energy per cleanup on the Neural Engine path**, and draws 3.1 W above idle
  while working against 15.4 W for MLX. The GPU's 1.3 W is the head, which runs there.
- A first run showed 9.8 W of CPU during the Neural Engine phase; the benchmark itself used 0.2 of a core, and the
  rerun (with `top` recording the busiest processes) read 3.1 W, so that was other load on the Mac.
- **MLX is faster on the same sentences:** 0.18 s a cleanup on average against 0.26 s. The 157 ms against 240 ms in
  the Core ML probe compared different sets (made-up sentences against the user's dictations), so the Neural Engine
  has no latency win yet; its case is power and leaving the GPU free.

## Swift runtime (28 Nov 2026)

`Cleaner/NeuralEngine.swift` is `harness.py` in Swift: the two 8-bit halves on the Neural Engine, the fp16 head on the
GPU, the embedding read from `embed.bin`, the shared prompt opening run once at load, and copy speculation with the
linear-attention state saved and restored around each guess. It downloads the `.mlpackage`s (1.5 GB with the
embedding) and compiles them on the Mac. On the made-up test sentences it gives the Python runner's output exactly, with
and without guesses. Dictations whose prompt and longest allowed reply pass 512 positions (about 95 words) are cleaned
a few whole sentences at a time. A conversion with MAX 2048 handled
them whole, gave the same output and trained the same, but doubled every cleanup's latency on the M1 Pro (median 245 →
512 ms, p90 0.78 → 1.6 s, Dec 2026), so it isn't shipped.

## On-device personalization

`Learning/ContextualSpellings.swift` looks for the same edit in at least two distinct dictations, or three if
all the evidence comes from automatic rewrite or formatting labels. Human choices of **My change** and **Cleanup**
stay out. The matcher checks the original recognition against the edited span. It uses phonetic matches and
dictionary aliases for phrases, plus equivalent word boundaries and spoken decimals for technical formatting.
An untouched transcript can contain a miss, so the rule is withheld when it would change more untouched
dictations than there are distinct supporting corrections. This is a heuristic. Untouched text supplies no
positive examples. The app applies these spellings before Tern, independently of **Train Now**.

`Learning/SpeechPairs.swift` projects misheard spans onto the raw transcript. Reviewed fixes can teach directly.
Automatic labels require an active dictionary term and support from another training recording. A stable hash of
the raw transcript reserves about one quarter of corrected transcripts for testing and keeps repeats together.
Untouched recordings are controls only. The sample includes recent dictations and older uses of ambiguous words.

`Recognizer/SpeechProfile.swift` uses the majority speaker's corrected recordings to fit acoustic examples and
a confidence threshold for speed changes. Common words need matching context before a learned name can replace them.
The encoder stays frozen. Speech LoRA in `asr/mlx_probe.py` remains a development experiment.

The current and candidate profiles use the same dictionary and audio. Only fewer missed words in the corrected
spans can earn an update. An increase in total word edits or loss of a previously matched reference word on any
test recording vetoes the candidate. Run diagnostics store recording IDs and counts. Formatting changes are separate.

### Testing speaker adaptation

The profile above cannot measure the effect of updating encoder weights. The MLX probe uses a stand-in reward
to check gradients. Neither produces an accuracy estimate for encoder LoRA.

- [Joseph and Baby, Interspeech 2024, Tables 1 and 3](https://www.isca-archive.org/interspeech_2024/joseph24_interspeech.pdf#page=3)
  compared encoder adapters for four speakers with 31–50 training utterances each. Rank and speaker both mattered.
- [Diwan et al., LibriContinual, Tables 3 and 4](https://arxiv.org/pdf/2212.01393#page=5) measured performance on
  each target speaker and on general speech. Full fine-tuning improved the former and degraded the latter.
- [LocalFlow, §§3–4](https://www.alphaxiv.org/abs/2612.localflow-personal-dictation) studied personal dictation.
  The same speaker's development clips influenced checkpoint selection, limiting conclusions about future sessions.

For a Glide experiment, reserve whole later sessions before choosing parameters. Use human-verified verbatim
references, including ordinary speech outside the user's usual vocabulary. Compare the frozen encoder and a
per-speaker adapter with identical decoding and dictionary settings. Measure raw word error rate before contextual
spelling and Tern, then measure the final text separately. Report name, number and negation errors, changed clips
and latency alongside aggregate error rates. Test other speakers separately and retain the frozen recognizer.

## Offline rewriter tests

The shared LoRA trainer lives in `Packages/GlideKit/Tests/CleanerTests/Training`. The app neither links it nor loads
personal rewriter adapters. The integration tests use temporary copies of the requested models.

`Trainer.swift` initializes rank-8 A/B factors, computes answer-only cross entropy, differentiates the factors with
MLX, updates them with Adam and writes scaled factors. Both model families start from the shipped base on every run.

- `QwenWeights.swift` reads the per-row int8 matrices and trainable slots from `train.json` and the small tensors from
  `train.safetensors`. The recurrent forward pass covers both bodies. Its learning rate is 2e-5 and scale is 10.
- `GemmaWeights.swift` runs the frozen prefix in Core ML once per example. The final five layers reuse the earlier
  keys and values. MLX trains their query, output and MLP down projections with a learning rate of 2e-4 and scale 2.
  Compact decodes its grouped palettes for training. Both formats use the matching full-vocabulary output weights.
  The exported graph adds separate fp16 LoRA slots in body6, preserving the frozen matrices and compact palettes.

When changing the pinned Gemma exports, regenerate the graphs and weight maps from the matching packages and commit
them with the new pins. The files include tensor locations and the model graph. They do not include the large weights.

```sh
python training/coreml/export_gemma_train.py "$OUTPUT" "$COMPACT" Packages/GlideKit/Tests/CleanerTests/Training/Gemma
```

Run `TernEngineTests` with `GLIDE_TERN_DIRECTORY` set to each complete export. For Gemma, check the zero-update
next-token predictions against Core ML. For all three exports, test learning, acceptance, persistence and reload.
The test helper `Training/Learning.swift` evaluates the staged Core ML candidate against the current decoder. A tie, a regression on
any untouched control or a worsened safety sentence rejects it. Only accepted packages replace the test copy's
`personal/` folder. Cleanup checks safety by words, allowing changes in punctuation and case.

## Earlier development checks

What has been checked on the Mac:

- `mine_hard.py` transcribes Opus clips with Fluid Speech Pro (and earlier Parakeet v2), reports WER and writes misses.
- `teacher_labels.py` sends, resumes and merges correctly against a stub server. The real teachers are untested.
- `grpo_tdt.py` samples, scores and updates, on Fluid Speech Pro with its extra block; the second-voice mixing has its own selftest.
  The sampler keeps every tensor on the GPU with fixed shapes and replays its steps as a CUDA graph, and all visited points go
  through the joint in one batch. On the RTX PRO 6000 (shared with a vLLM server) it matches the old code (greedy output
  identical, path log-probs within 3e-7) and takes a GRPO step on 8 clips × 8 samples in 0.23 s instead of 0.78 s; sampling
  alone went from 0.58 s to 0.06 s. Audio for the next batch decodes in a thread while the GPU works. One step raises the log-probability of high-advantage paths (correlation 0.95).
- `finetune.py` reaches the loss. NeMo's TDT loss is CUDA-only.
- `sft.py` trains and `eval.py` runs on a tiny random model, and the data steps hand over to each other with a stand-in teacher. `runpod_cleanup.sh` itself is untested.
- `mlx_probe.py` takes one GRPO step on Fluid Speech Pro in MLX with LoRA; gradients are finite and move the right way.

Credit for the recognizer base: "Fluid Speech Pro by FluidVoice. Built on NVIDIA Parakeet TDT 0.6B v3 and Moondream
Parakeet Ultra." (CC BY 4.0).
