"""Compares how fast this checkout dictates, and how good its text is, with main. Prints a Markdown table for the pull request.

    python3 benchmark/compare.py [--base REVISION] [--rounds N]     # needs Python 3.11 and Xcode, nothing else

Exits with 1 when the text got clearly worse. Times are only reported: a busy or hot Mac moves them by more than most changes do.
Speech comes from LibriSpeech dev-clean (https://www.openslr.org/12, CC BY 4.0), downloaded once (338 MB). It has few fillers, so
cleanup is judged on training/cleanup/testset.jsonl. Clips, model copies and the base checkout live in build/benchmark.
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import wave
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parent.parent
sys.path.append(str(ROOT / "training/cleanup"))
from score import TESTSET, judge

WORK = ROOT / "build/benchmark"
CLIPS = WORK / "clips"
HOME = WORK / "home"
ARCHIVE = WORK / "dev-clean.tar.gz"
ARCHIVE_URL = "https://www.openslr.org/resources/12/dev-clean.tar.gz"
ARCHIVE_MD5 = "42e2234ba48799c1f50f24a7926300a1"
MODELS = "Library/Application Support/Glide/Models"
# LibriSpeech chapters by the longest clip to make of each. The speech model reads 15 s at a time.
CHAPTERS = {
    14: ["1272-135031", "2086-149214", "6241-61943"],
    30: ["2803-154328", "3081-166546"],
    60: ["5895-34615"],
    180: ["84-121550"],
}
CLIP_SPECS = {f"{limit:03}s-{chapter}": (limit, chapter) for limit, chapters in CHAPTERS.items() for chapter in chapters}
# How much worse is clearly worse. Regrouping the model's calls can flip a near-tie either way, so a few changes are allowed.
MAX_ADDED_WER = 0.5  # percentage points
MAX_LOST_CASES = 4


def git(*args: str) -> str:
    return subprocess.run(["git", "-C", ROOT, *args], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def fetch_archive() -> None:
    if ARCHIVE.exists():
        return
    print("Downloading LibriSpeech dev-clean, 338 MB", file=sys.stderr)
    partial, _ = urllib.request.urlretrieve(ARCHIVE_URL, ARCHIVE.with_suffix(".partial"))
    with open(partial, "rb") as f:
        if hashlib.file_digest(f, "md5").hexdigest() != ARCHIVE_MD5:
            sys.exit(f"{ARCHIVE_URL} didn't match its checksum. Run this again.")
    Path(partial).rename(ARCHIVE)


def make_clips() -> None:
    """Joins the first sentences of each chapter, as many as fit, into one clip with a .txt of what was said."""
    if all({f.stem for f in CLIPS.glob(pattern)} == CLIP_SPECS.keys() for pattern in ("*.wav", "*.txt")):
        return
    fetch_archive()
    shutil.rmtree(CLIPS, ignore_errors=True)
    with tempfile.TemporaryDirectory(dir=WORK) as temporary, tarfile.open(ARCHIVE) as tar:
        out = Path(temporary, "clips")
        out.mkdir()
        chapters = {chapter for _, chapter in CLIP_SPECS.values()}
        files = {Path(m.name).name: tar.extractfile(m).read() for m in tar
                 if m.isfile() and "-".join(Path(m.name).parts[2:4]) in chapters}  # LibriSpeech/dev-clean/1272/135031/...
        for name, (limit, chapter) in CLIP_SPECS.items():
            lines = files[f"{chapter}.trans.txt"].decode().splitlines()
            said = []
            with wave.open(str(out / f"{name}.wav"), "wb") as clip:
                clip.setparams((1, 2, 16_000, 0, "NONE", None))
                for line in lines:
                    utterance, text = line.split(" ", 1)
                    flac, wav = Path(temporary, "one.flac"), Path(temporary, "one.wav")
                    flac.write_bytes(files[f"{utterance}.flac"])
                    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", flac, wav], check=True)
                    with wave.open(str(wav)) as w:
                        if clip.tell() + w.getnframes() > limit * 16_000:
                            break
                        clip.writeframes(w.readframes(w.getnframes()))
                    said.append(text)
            (out / f"{name}.txt").write_text(" ".join(said))
        out.rename(CLIPS)


def copy_models() -> None:
    """Loading a model can change its files, so the benchmark gets copies. On APFS they take no space until they change."""
    copies = HOME / MODELS
    copies.mkdir(parents=True, exist_ok=True)
    for model in (Path.home() / MODELS).glob("*"):
        if model.is_dir() and model.suffix != ".partial" and not (copies / model.name).exists():
            unfinished = copies / f"{model.name}.copying"
            shutil.rmtree(unfinished, ignore_errors=True)
            subprocess.run(["cp", "-cR", model, unfinished], check=True)
            unfinished.rename(copies / model.name)


def build(checkout: Path) -> Path:
    package = checkout / "Packages/GlideKit"
    subprocess.run(["swift", "build", "-c", "release", "--product", "glide-bench", "--disable-automatic-resolution"],
                   cwd=package, check=True, stdout=sys.stderr)
    return package / ".build/release/glide-bench"


def build_base(revision: str) -> Path:
    checkout = WORK / "base"
    if not checkout.exists():
        git("worktree", "add", "--quiet", "--force", "--detach", str(checkout), revision)
    else:
        # Git would otherwise walk up to the developer's checkout if the cache were incomplete.
        if git("-C", str(checkout), "rev-parse", "--show-toplevel") != str(checkout) or git("-C", str(checkout), "status", "--porcelain"):
            sys.exit(f"Expected a clean Git worktree at {checkout}. Check its contents before retrying.")
        git("-C", str(checkout), "checkout", "--quiet", "--detach", revision)
    if not (checkout / "benchmark/compare.py").is_file():
        sys.exit(f"{revision} predates the dictation benchmark. Use --base HEAD for a self-comparison.")
    return build(checkout)


def run(bench: Path, *cases: Path) -> tuple[dict[str, dict], dict[str, dict]]:
    """What glide-bench measured for each clip, and for each cleanup case."""
    # Core Foundation takes the home folder from this variable, so the app's own model paths lead to the copies.
    result = subprocess.run([bench, "dictation", CLIPS, *cases], env=os.environ | {"CFFIXED_USER_HOME": str(HOME)},
                            stdout=subprocess.PIPE, text=True)
    if result.returncode:
        sys.exit(f"{bench} failed:\n{result.stdout[-1000:]}")
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    clips = {r["clip"]: r for r in rows if "clip" in r}
    if clips.keys() != CLIP_SPECS.keys():
        sys.exit(f"{bench} returned an unexpected set of clips. Check {CLIPS}.")
    return clips, {r["id"]: r for r in rows if "id" in r}


def is_right(case: dict, output: str) -> bool:
    verdict = judge(case, output)
    return not verdict["broken"] and verdict["fixed"] is not False


def time_rows(base: list[dict], branch: list[dict]) -> list[str]:
    """The middle run, with the fastest and slowest. Where the two ranges overlap, the difference may be noise."""
    rows = []
    for limit in CHAPTERS:
        for step in ("speech", "cleanup"):
            sides = []
            for runs in (base, branch):
                sides.append([sum(c[step] for name, c in clips.items() if name.startswith(f"{limit:03}s-")) / len(CHAPTERS[limit])
                              for clips in runs])
            cells = [f"{median(s):.0f} ms ({min(s):.0f}-{max(s):.0f})" for s in sides]
            rows.append(f"| {step.capitalize()}, up to {limit} s of audio | {cells[0]} | {cells[1]} | {median(sides[1]) / median(sides[0]) - 1:+.1%} |")
    return rows


def report(revisions: list[str], runs: list[list[dict]], outputs: list[dict]) -> list[str]:
    """Prints the table, and each text that differs to stderr. Returns what got clearly worse. Every list is base, then branch."""
    cases = [json.loads(line) for line in TESTSET.read_text().splitlines()]
    if any(side.keys() != {case["id"] for case in cases} for side in outputs):
        sys.exit(f"Cleanup outputs do not match the cases in {TESTSET}.")
    right = [{c["id"] for c in cases if is_right(c, side[c["id"]]["output"])} for side in outputs]
    clips = [side[0] for side in runs]
    words = sum(c["words"] for c in clips[0].values())
    wer = {step: [100 * sum(c[f"{step}Errors"] for c in side.values()) / words for side in clips] for step in ("speech", "final")}
    texts = [{name: c["text"] for name, c in clips[i].items()} | {id: c["output"] for id, c in outputs[i].items()} for i in (0, 1)]
    changed = [name for name in texts[0] if texts[0][name] != texts[1][name]]
    typical = [median(c["sec"] for c in side.values()) * 1000 for side in outputs]

    print(f"| | Base {revisions[0]} | Branch {revisions[1]} | Change |\n| --- | --- | --- | --- |")
    print(*time_rows(*runs), sep="\n")
    print(f"| Cleanup, short texts, run once | {typical[0]:.0f} ms | {typical[1]:.0f} ms | {typical[1] / typical[0] - 1:+.1%} |")
    for step, label in (("speech", "after speech"), ("final", "after cleanup")):
        print(f"| Word error rate {label}, {words} words | {wer[step][0]:.2f}% | {wer[step][1]:.2f}% | {wer[step][1] - wer[step][0]:+.2f} points |")
    print(f"| Cleanup cases right, of {len(cases)} | {len(right[0])} | {len(right[1])} | {len(right[1]) - len(right[0]):+} |")
    print(f"| Final texts that differ, of {len(texts[0])} | | | {len(changed)} |")

    for name in changed:
        verdict = " (now right)" if name in right[1] - right[0] else " (now wrong)" if name in right[0] - right[1] else ""
        print(f"\n{name}{verdict}\n  base    {texts[0][name]}\n  branch  {texts[1][name]}", file=sys.stderr)
    worse = [f"word error rate {label}" for step, label in (("speech", "after speech"), ("final", "after cleanup"))
             if wer[step][1] - wer[step][0] > MAX_ADDED_WER]
    return worse + (["cleanup cases"] if len(right[0]) - len(right[1]) > MAX_LOST_CASES else [])


def main() -> None:
    parser = argparse.ArgumentParser(description="Compares dictation speed and text quality with main.")
    parser.add_argument("--base", help="what to compare with (default: where this branch left origin/main)")
    parser.add_argument("--rounds", type=int, default=4, help="timed runs of each side (default: 4); an even number lets each side go first equally often")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be at least 1")

    base = git("rev-parse", "--short", args.base or git("merge-base", "origin/main", "HEAD"))
    branch = git("rev-parse", "--short", "HEAD") + (" + uncommitted" if git("status", "--porcelain") else "")
    WORK.mkdir(parents=True, exist_ok=True)
    benches = [build_base(base), build(ROOT)]
    make_clips()
    copy_models()

    runs: list[list[dict]] = [[], []]
    outputs: list[dict] = [{}, {}]
    for n in range(args.rounds):
        for side in (0, 1) if n % 2 == 0 else (1, 0):  # whichever runs first tends to be slower
            print(f"Round {n + 1} of {args.rounds}, {('base', 'branch')[side]}", file=sys.stderr)
            clips, cleaned = run(benches[side], *([TESTSET] if n == 0 else []))
            if n:
                for name, clip in clips.items():
                    first = runs[side][0][name]
                    if any(clip[key] != first[key] for key in ("text", "speechErrors", "finalErrors")):
                        sys.exit(f"Inconsistent results for {name} on {benches[side]} in round {n + 1}.")
            runs[side].append(clips)
            outputs[side] |= cleaned

    chip = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    macos = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    timing = f"Median of {args.rounds} alternating runs (min-max)." if args.rounds > 1 else "One run per side."
    print(f"{chip}, macOS {macos}. {timing}\n")
    worse = report([base, branch], runs, outputs)
    print(f"\nQuality: {'WORSE, ' + ' and '.join(worse) if worse else 'no clear regression'}")
    sys.exit(1 if worse else 0)


if __name__ == "__main__":
    main()
