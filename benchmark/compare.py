"""Compares how fast this checkout dictates, and how good its text is, with main. Prints a Markdown table for the pull request.

    python3 benchmark/compare.py [--base REVISION] [--rounds N]     # needs Python 3.11 and Xcode, nothing else

Exits with 1 if any clip has more word errors or a passing cleanup case fails. Times are advisory.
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
    3: ["6313-66125", "777-126732", "84-121123"],
    6: ["1272-141231", "1993-147965", "6319-275224"],
    14: ["1272-135031", "2086-149214", "6241-61943"],
    30: ["2803-154328", "3081-166546"],
    60: ["5895-34615"],
    180: ["84-121550"],
}
CLIP_SPECS = {f"{limit:03}s-{chapter}": (limit, chapter) for limit, chapters in CHAPTERS.items() for chapter in chapters}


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
        if model.name != "fluid-speech-pro-coreml" and not model.name.startswith("tern-e2b-compact-"):
            continue
        if model.is_dir() and not model.is_symlink() and not model.suffix and not (copies / model.name).exists():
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


def run(bench: Path, cases: dict) -> tuple[dict[str, dict], dict[str, dict]]:
    """What glide-bench measured for each clip, and for each cleanup case."""
    # Core Foundation takes the home folder from this variable, so the app's own model paths lead to the copies.
    args = [bench, "dictation", CLIPS] + ([TESTSET] if cases else [])
    result = subprocess.run(args, env=os.environ | {"CFFIXED_USER_HOME": str(HOME)},
                            stdout=subprocess.PIPE, text=True, check=False)
    if result.returncode:
        sys.exit(f"{bench} failed:\n{result.stdout[-1000:]}")
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    clips = {r["clip"]: r for r in rows if "clip" in r}
    cleaned = {r["id"]: r for r in rows if "id" in r}
    if len(rows) != len(clips) + len(cleaned):
        sys.exit(f"{bench} returned duplicate or unrecognized rows.")
    if clips.keys() != CLIP_SPECS.keys():
        sys.exit(f"{bench} returned an unexpected set of clips. Check {CLIPS}.")
    if cleaned.keys() != cases.keys():
        sys.exit(f"Cleanup outputs do not match the cases in {TESTSET}.")
    for name, clip in clips.items():
        if clip["words"] <= 0:
            sys.exit(f"Empty reference for {name}. Check {CLIPS}.")
        if "raw" not in clip:
            sys.exit(f"{bench} lacks raw transcripts. Choose a base with this benchmark.")
    return clips, cleaned


def is_right(case: dict, output: str) -> bool:
    verdict = judge(case, output)
    return not verdict["broken"] and verdict["fixed"] is not False


def time_rows(base: list[dict], branch: list[dict]) -> list[str]:
    """The middle run, with the fastest and slowest. Where the two ranges overlap, the difference may be noise."""
    rows = []
    for limit, chapters in CHAPTERS.items():
        names = [f"{limit:03}s-{chapter}" for chapter in chapters]
        for step in ("speech", "cleanup"):
            sides = []
            for runs in (base, branch):
                sides.append([sum(clips[name][step] for name in names) / len(names) for clips in runs])
            before, after = sides
            overlap = max(min(before), min(after)) <= min(max(before), max(after))
            change = "inconclusive"
            if len(before) > 1 and not overlap and median(before) > 0:
                change = f"{median(after) / median(before) - 1:+.1%}"
            cells = [f"{median(s):.0f} ms ({min(s):.0f}-{max(s):.0f})" for s in sides]
            rows.append(f"| {step.capitalize()}, up to {limit} s of audio | {cells[0]} | {cells[1]} | {change} |")
    return rows


def report(revisions: list[str], runs: list[list[dict]], outputs: list[dict], cases: dict) -> list[str]:
    """Report totals but judge regressions per example so improvements cannot hide losses."""
    print(f"| | Base {revisions[0]} | Branch {revisions[1]} | Change |\n| --- | --- | --- | --- |")
    print(*time_rows(*runs), sep="\n")
    base, branch = (side[0] for side in runs)
    words = sum(c["words"] for c in base.values())
    worse = []
    for stage, errors, text in (("Speech", "speechErrors", "raw"), ("After cleanup", "finalErrors", "text")):
        a, b = (100 * sum(c[errors] for c in side.values()) / words for side in (base, branch))
        print(f"| {stage} word error rate, {words} words | {a:.2f}% | {b:.2f}% | {b - a:+.2f} points |")
        lost = [name for name in base if branch[name][errors] > base[name][errors]]
        if lost:
            worse.append(f"{stage.lower()} errors increased")
            print(f"{stage} errors increased on {', '.join(lost)}", file=sys.stderr)
        changes(stage, text, base, branch)

    before, after = ({key for key, case in cases.items() if is_right(case, side[key]["output"])} for side in outputs)
    print(f"| Cleanup cases right, of {len(cases)} | {len(before)} | {len(after)} | {len(after) - len(before):+} |")
    if before - after:
        worse.append("cleanup cases regressed")
        print(f"Newly failing cases: {', '.join(sorted(before - after))}", file=sys.stderr)
    changes("Cleanup", "output", *outputs)
    return worse


def changes(stage: str, field: str, base: dict, branch: dict) -> None:
    changed = [name for name in base if base[name][field] != branch[name][field]]
    print(f"| {stage} texts that differ, of {len(base)} | | | {len(changed)} |")
    for name in changed:
        print(f"\n{stage} {name}\n  base    {base[name][field]}\n  branch  {branch[name][field]}", file=sys.stderr)


def main() -> None:
    parser = argparse.ArgumentParser(description="Compares dictation speed and text quality with main.")
    parser.add_argument("--base", help="what to compare with (default: where this branch left origin/main)")
    parser.add_argument("--rounds", type=int, default=4, help="timed runs of each side (default: 4); an even number lets each side go first equally often")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be at least 1")

    examples = [json.loads(line) for line in TESTSET.read_text().splitlines()]
    cases = {c["id"]: c for c in examples if isinstance(c.get("id"), str) and c["id"].strip()}
    if not cases or len(cases) != len(examples):
        sys.exit(f"Expected unique, nonempty case IDs in {TESTSET}.")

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
            clips, cleaned = run(benches[side], cases if n == 0 else {})
            for name, clip in clips.items():
                if runs[0] and clip["words"] != runs[0][0][name]["words"]:
                    sys.exit(f"Reference word count changed for {name}.")
                if n and any(clip[k] != runs[side][0][name][k] for k in ("raw", "text", "speechErrors", "finalErrors")):
                    sys.exit(f"Inconsistent results for {name} on {benches[side]} in round {n + 1}.")
            runs[side].append(clips)
            if n == 0:
                outputs[side] = cleaned

    chip = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    macos = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    timing = f"Median of {args.rounds} alternating runs (min-max)." if args.rounds > 1 else "One run per side."
    print(f"{chip}, macOS {macos}. {timing}\n")
    print("Timing is advisory. A single run or overlapping ranges are inconclusive.\n")
    worse = report([base, branch], runs, outputs, cases)
    print(f"\nQuality: {'WORSE, ' + ' and '.join(worse) if worse else 'no measured regressions'}")
    sys.exit(1 if worse else 0)


if __name__ == "__main__":
    main()
