"""Compares dictation speed and text quality with the commit this branch left origin/main at.

    python3 scripts/benchmark/compare.py [--base REVISION]     # needs Python 3.11 and Xcode, nothing else

Exits with 1 if any clip gains a word error or a cleanup case stops passing. Every text that changed is printed; times are for
you to judge. Speech is from LibriSpeech dev-clean (https://www.openslr.org/12, CC BY 4.0), a 338 MB download the first time.
It is read aloud, with few fillers, so cleanup is also judged on training/cleanup/testset.jsonl. Everything is kept in build/benchmark.
"""

import argparse
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import wave
from pathlib import Path
from statistics import mean, median

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "training/cleanup"))
from score import TESTSET, distance, judge, words

WORK = ROOT / "build/benchmark"
CLIPS = WORK / "clips"
ARCHIVE = WORK / "dev-clean.tar.gz"
ARCHIVE_URL = "https://www.openslr.org/resources/12/dev-clean.tar.gz"
ARCHIVE_MD5 = "42e2234ba48799c1f50f24a7926300a1"
MODELS = "Library/Application Support/Glide/Models"
# LibriSpeech chapters by the most seconds to take of each. The speech model reads 15 s at a time.
CHAPTERS = {
    3: ["6313-66125", "777-126732", "84-121123"],
    6: ["1272-141231", "1993-147965", "6319-275224"],
    14: ["1272-135031", "2086-149214", "6241-61943"],
    30: ["2803-154328", "3081-166546"],
    60: ["5895-34615"],
    180: ["84-121550"],
}
CLIP_NAMES = {limit: [f"{limit:03}s-{chapter}" for chapter in chapters] for limit, chapters in CHAPTERS.items()}
# With two, the same code often looks a few percent faster or slower than itself.
ROUNDS = 4


def git(*args: str) -> str:
    return subprocess.check_output(["git", "-C", ROOT, *args], text=True).strip()


def fetch_archive() -> None:
    if ARCHIVE.exists():
        return
    print("Downloading LibriSpeech dev-clean, 338 MB", file=sys.stderr)
    partial = ARCHIVE.with_suffix(".partial")
    urllib.request.urlretrieve(ARCHIVE_URL, partial)
    with open(partial, "rb") as f:
        if hashlib.file_digest(f, "md5").hexdigest() != ARCHIVE_MD5:
            sys.exit(f"{ARCHIVE_URL} didn't match its checksum. Run this again.")
    partial.rename(ARCHIVE)


def make_clips() -> None:
    """Joins the first sentences of each chapter, as many as fit, into one clip with a .txt of what was said."""
    if {f.stem for f in CLIPS.glob("*.wav")} == {name for names in CLIP_NAMES.values() for name in names}:
        return
    fetch_archive()
    shutil.rmtree(CLIPS, ignore_errors=True)
    with tempfile.TemporaryDirectory(dir=WORK) as temporary, tarfile.open(ARCHIVE) as tar:
        wanted = {chapter for chapters in CHAPTERS.values() for chapter in chapters}
        # LibriSpeech/dev-clean/1272/135031/1272-135031-0000.flac
        tar.extractall(temporary, (m for m in tar if "-".join(m.name.split("/")[2:4]) in wanted), filter="data")
        out = Path(temporary, "clips")
        out.mkdir()
        for limit, chapters in CHAPTERS.items():
            for name, chapter in zip(CLIP_NAMES[limit], chapters):
                folder = Path(temporary, "LibriSpeech/dev-clean", *chapter.split("-"))
                said = []
                with wave.open(str(out / f"{name}.wav"), "wb") as clip:
                    clip.setparams((1, 2, 16_000, 0, "NONE", None))
                    for line in (folder / f"{chapter}.trans.txt").read_text().splitlines():
                        utterance, text = line.split(" ", 1)
                        wav = folder / f"{utterance}.wav"
                        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", wav.with_suffix(".flac"), wav], check=True)
                        with wave.open(str(wav)) as sentence:
                            if clip.tell() + sentence.getnframes() > limit * 16_000:
                                break
                            clip.writeframes(sentence.readframes(sentence.getnframes()))
                        said.append(text)
                (out / f"{name}.txt").write_text(" ".join(said))
        out.rename(CLIPS)


def copy_models(home: Path) -> None:
    """Loading a model can change its files, so each build gets copies. On APFS they take no space until they change."""
    copies = home / MODELS
    copies.mkdir(parents=True, exist_ok=True)
    for model in (Path.home() / MODELS).glob("*"):
        if model.is_dir() and not (copies / model.name).exists():
            with tempfile.TemporaryDirectory(dir=home) as temporary:
                subprocess.run(["cp", "-cRH", model, temporary], check=True)
                Path(temporary, model.name).rename(copies / model.name)


def check_out(revision: str) -> Path:
    checkout = WORK / "base"
    # Without its .git, commands run there would change the developer's own checkout.
    if (checkout / ".git").exists():
        git("-C", str(checkout), "checkout", "--quiet", "--force", "--detach", revision)
    else:
        git("worktree", "add", "--quiet", "--force", "--detach", str(checkout), revision)
    return checkout


def build(checkout: Path) -> Path:
    package = checkout / "Packages/GlideKit"
    subprocess.run(["swift", "build", "-c", "release", "--product", "glide-bench", "--disable-automatic-resolution"],
                   cwd=package, check=True, stdout=sys.stderr)
    return package / ".build/release/glide-bench"


def run(bench: Path, home: Path, *inputs: Path) -> dict[str, dict]:
    """What glide-bench printed for each clip and cleanup case, by id."""
    # Core Foundation takes the home folder from this variable, so the app's own model paths lead to the copies.
    result = subprocess.run([bench, "dictation", *inputs], env=os.environ | {"CFFIXED_USER_HOME": str(home)},
                            stdout=subprocess.PIPE, text=True)
    if result.stdout.startswith("usage:"):
        sys.exit("The base is from before this benchmark. Pick a later one with --base.")
    result.check_returncode()
    return {row["id"]: row for row in map(json.loads, result.stdout.splitlines())}


def report_times(base: list[dict], branch: list[dict]) -> None:
    print("| Median (range) | Base | Branch | Change |\n| --- | --- | --- | --- |")
    for limit, names in CLIP_NAMES.items():
        for step in ("speech", "cleanup"):
            before, after = ([mean(rows[name][step] for name in names) for rows in side] for side in (base, branch))
            overlap = min(before) <= max(after) and min(after) <= max(before)
            change = "within noise" if overlap else f"{median(after) / median(before) - 1:+.1%}"
            cells = [f"{median(ms):.0f} ms ({min(ms):.0f}-{max(ms):.0f})" for ms in (before, after)]
            print(f"| {step.capitalize()}, up to {limit} s of audio | {' | '.join(cells)} | {change} |")


def wrong_words(said: list[str], output: str) -> int:
    return distance(said, words(output))


def is_wrong(case: dict, output: str) -> bool:
    verdict = judge(case, output)
    return bool(verdict["broken"]) or verdict["fixed"] is False


def report_mistakes(base: dict[str, dict], branch: dict[str, dict]) -> bool:
    """Prints totals and every changed text. True if any one text got worse, even when others make up for it."""
    said = {name: words((CLIPS / f"{name}.txt").read_text()) for names in CLIP_NAMES.values() for name in names}
    cases = {case["id"]: case for case in map(json.loads, TESTSET.read_text().splitlines())}
    spoken = sum(map(len, said.values()))
    checks = [
        (f"Speech, wrong words of {spoken}", "raw", said, wrong_words),
        (f"Speech then cleanup, wrong words of {spoken}", "text", said, wrong_words),
        (f"Cleanup, failed cases of {len(cases)}", "text", cases, is_wrong),
    ]
    details, any_worse = [], False
    print("\n| Mistakes | Base | Branch | Texts changed | Texts worse |\n| --- | --- | --- | --- | --- |")
    for what, field, expected, mistakes in checks:
        totals, changed, worse = [0, 0], 0, 0
        for name, want in expected.items():
            texts = [side[name][field] for side in (base, branch)]
            before, after = (mistakes(want, text) for text in texts)
            totals = [totals[0] + before, totals[1] + after]
            worse += after > before
            if texts[0] != texts[1]:
                changed += 1
                details.append(f"{what.split(',')[0]}, {name}{' (WORSE)' if after > before else ''}\n  base    {texts[0]}\n  branch  {texts[1]}")
        print(f"| {what} | {totals[0]} | {totals[1]} | {changed} | {worse} |")
        any_worse |= worse > 0
    print("", *details, sep="\n")
    return any_worse


def main() -> None:
    parser = argparse.ArgumentParser(description="Compares dictation speed and text quality with main.")
    parser.add_argument("--base", help="what to compare with (default: where this branch left origin/main)")
    args = parser.parse_args()

    base = git("rev-parse", "--short", args.base or git("merge-base", "origin/main", "HEAD"))
    branch = git("rev-parse", "--short", "HEAD") + (" + uncommitted" if git("status", "--porcelain") else "")
    WORK.mkdir(parents=True, exist_ok=True)
    make_clips()
    benches = [build(check_out(base)), build(ROOT)]
    homes = [WORK / "home-base", WORK / "home-branch"]
    for home in homes:
        copy_models(home)

    runs: list[list[dict]] = [[], []]
    for n in range(ROUNDS):
        for side in (0, 1) if n % 2 == 0 else (1, 0):  # whichever runs first tends to be slower
            print(f"Round {n + 1} of {ROUNDS}, {('base', 'branch')[side]}", file=sys.stderr)
            rows = run(benches[side], homes[side], CLIPS, *([TESTSET] if n == 0 else []))
            runs[side].append(rows)
            unstable = [name for name, row in rows.items() if any(row.get(k) != runs[side][0][name].get(k) for k in ("raw", "text"))]
            if unstable:
                sys.exit(f"{benches[side]} gave different text for the same audio: {', '.join(unstable)}")

    chip = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    print(f"{chip}, macOS {platform.mac_ver()[0]}. Base {base}, branch {branch}, {ROUNDS} runs each.\n")
    report_times(*runs)

    if report_mistakes(runs[0][0], runs[1][0]):
        sys.exit("Text quality got worse.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(str(error))
