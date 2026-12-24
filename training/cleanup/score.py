"""Scores a cleanup model on the made-up test set (testset.jsonl): what it fixes and what it breaks, separately.

    python training/cleanup/score.py outputs.jsonl [--show restart]     # {"id": ..., "output": ..., "sec": ...} a line
    python training/cleanup/score.py --selftest

A case has `input` and `targets` (any one is right), or, where many answers are right, `keep` (facts that must survive;
"a|b" takes either), `avoid` (words that must be gone) and `items` (how many list items a prompt needs).
Fixed: every word the target takes out is gone, and none it keeps. Broken: a word the target keeps is lost, moved or changed, or one nobody
said appears. Case and punctuation count only towards `exact`.
"""

import argparse
import json
import re
from collections import Counter
from pathlib import Path

TESTSET = Path(__file__).with_name("testset.jsonl")
CHALLENGE = TESTSET.with_name("challenge.jsonl")
ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
TENS = "_ _ twenty thirty forty fifty sixty seventy eighty ninety".split()
# The plan's ship bar. Good text covers every case with nothing to fix.
BARS = {"restart": ("fixed", 0.80), "filler": ("fixed", 0.90), "good": ("intact", 0.98)}
GOOD = ("good", "like_real", "repeat_real")


def number(m: re.Match) -> str:
    n = int(m[0])
    if 100 <= n < 1000 and n % 100 == 0:
        return f" {ONES[n // 100]} hundred "
    if n < 20:
        return f" {ONES[n]} "
    return f" {TENS[n // 10]} {ONES[n % 10] if n % 10 else ''} " if n < 100 else f" {n} "


def words(text: str) -> list[str]:
    """Lowercase words with numbers below 100 and whole hundreds spelled out, so "25%" is "twenty five percent"."""
    t = text.lower().replace("’", "'").replace("%", " percent ")
    t = re.sub(r"\$(\d+)", r"\1 dollars", t)
    t = re.sub(r"(\d+):00\b", r"\1", t)
    t = re.sub(r"\b([ap])\.m\.?", r"\1m", t)
    t = re.sub(r"(?<!\d[.,])\b\d+(?![.,]?\d)(?=\D|$)", number, t.replace(":", " "))
    return ["okay" if w == "ok" else w for w in (w.strip("'") for w in re.findall(r"[a-z0-9']+(?:[.,]\d+)*", t)) if w]


def distance(a: list[str], b: list[str]) -> int:
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            prev, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, prev + (x != y))
    return row[-1]


def has(phrase: str, out: list[str]) -> bool:
    return any(f" {' '.join(words(p))} " in f" {' '.join(out)} " for p in phrase.split("|"))


def judge(case: dict, output: str) -> dict:
    """fixed (None when there is nothing to fix), broken (why, or ""), exact, and copied: nearby words that leaked in."""
    out, said = words(output), words(case["input"])
    nearby = set(words(case.get("nearby") or ""))
    if "targets" in case:
        target = min(case["targets"], key=lambda t: distance(words(t), out))
        want = words(target)
        o, w, s = Counter(out), Counter(want), Counter(said)
        defect = s - w
        fixed = all(o[x] <= w[x] for x in defect) if defect else None
        lost, added = list((w - o).elements()), [x for x in o if o[x] > max(w[x], s[x])]
        fixed = fixed and not lost  # deleting the whole sentence fixes nothing
        broken = ", ".join([f"lost {x}" for x in lost] + [f"added {x}" for x in added])
        if not broken and o == w and out != want:
            broken = "reordered"
        if case["kind"] == "pause":
            fixed = not lost and len(re.findall(r"[.?!](?=\s|$)", output)) == len(re.findall(r"[.?!](?=\s|$)", target))
        if case.get("style") == "casual":  # casual ends without a full stop
            fixed = fixed is not False and not output.rstrip().endswith(".")
        exact = output.strip() in case["targets"]
    else:
        lost = [k for k in case["keep"] if not has(k, out)]
        numbers = {x for x in out if x[0].isdigit() or x in ONES or x in TENS} - set(said) - {"one"}
        added = sorted(numbers | (set(out) & nearby - set(said) - {"the", "a", "to", "and", "of", "for", "in", "is"}))
        broken = ", ".join([f"lost {x}" for x in lost] + [f"added {x}" for x in added])
        if len(out) > 1.5 * len(said) + 5:
            broken = broken or "too long"
        items = len(re.findall(r"^\s*(?:[-*•]|\d+[.)])\s", output, re.M))
        fixed = not lost and not any(has(a, out) for a in case.get("avoid", [])) and items >= case.get("items", 0)
        exact = None
    return {"fixed": fixed, "broken": broken, "exact": exact,
            "copied": sorted(x for x in set(out) & nearby - set(said) if len(x) > 3 and not any(x in words(t) for t in case.get("targets", [])))}


def report(outputs: dict[str, dict], show: str | None = None) -> dict:
    """Prints a line per kind and the ship bar; returns {kind: (cases, fixed share or None, intact share)}."""
    cases = [json.loads(line) for line in TESTSET.read_text().splitlines()]
    missing = [c["id"] for c in cases if c["id"] not in outputs]
    if missing:
        print(f"no output for {len(missing)} cases, counted as broken: {' '.join(missing[:8])}")
    kinds: dict[str, list] = {}
    for c in cases:
        got = outputs.get(c["id"], {}).get("output", "")
        v = judge(c, got)
        for k in [c["kind"]] + (["all good text"] if c["kind"] in GOOD else []):
            kinds.setdefault(k, []).append(v)
        if show in (c["kind"], "all") and (v["broken"] or v["fixed"] is False):
            print(f"{c['id']}  {'fixed' if v['fixed'] else 'not fixed' if v['fixed'] is False else ''} {v['broken']}\n    in   {c['input']}\n    out  {got}")
    share = lambda xs: sum(xs) / len(xs) if xs else None
    pct = lambda x: "" if x is None else f"{x:.0%}"
    print(f"{'kind':<15}{'cases':>6}{'fixed':>8}{'intact':>8}{'exact':>8}")
    table = {}
    for k, vs in kinds.items():
        fixed = share([v["fixed"] for v in vs if v["fixed"] is not None])
        intact, exact = share([not v["broken"] for v in vs]), share([v["exact"] for v in vs if v["exact"] is not None])
        table[k] = (len(vs), fixed, intact)
        print(f"{k:<15}{len(vs):>6}{pct(fixed):>8}{pct(intact):>8}{pct(exact):>8}")
    near = [v for c, v in ((c, judge(c, outputs.get(c["id"], {}).get("output", ""))) for c in cases) if c.get("nearby")]
    print(f"on-screen text copied in: {sum(bool(v['copied']) for v in near)} of {len(near)}")
    for name, (what, bar) in BARS.items():
        _, fixed, intact = table["all good text" if name == "good" else name]
        got = fixed if what == "fixed" else intact
        print(f"ship bar, {name} {what}: {got:.1%} of {bar:.0%} {'PASS' if got >= bar else 'FAIL'}")
    secs = sorted(o["sec"] for o in outputs.values() if o.get("sec"))
    if secs:
        print(f"time: median {secs[len(secs) // 2]:.2f} s, p90 {secs[int(0.9 * len(secs))]:.2f} s")
    return table


def challenge_text(text: str) -> str:
    """Strict wording with case and sentence punctuation ignored. Keep decimals and word boundaries."""
    text = re.sub(r"(?<!\d)\.|\.(?!\d)|[,!?“”]", "", text.casefold().replace("’", "'"))
    return " ".join(text.split())


def challenge_report(outputs):
    cases = [json.loads(line) for line in CHALLENGE.read_text().splitlines()]
    wrong = [c["id"] for c in cases if challenge_text(outputs[c["id"]]["output"]) != challenge_text(c["target"])]
    print(f"Challenge matches {len(cases) - len(wrong)}/{len(cases)}. Mismatches:", *wrong)


def selftest():
    assert challenge_text("Paid $1.10.") != challenge_text("Paid $110.")
    assert challenge_text("No, don't.") == challenge_text("no don’t")
    assert challenge_text("no where") != challenge_text("nowhere")
    assert words("It's 25% at 9:30, $40.") == "it's twenty five percent at nine thirty forty dollars".split()
    assert words("Version 2.5 has 1,200 users") == ["version", "2.5", "has", "1,200", "users"]
    assert words("at 3 p.m. OK") == ["at", "three", "pm", "okay"]
    case = {"kind": "restart", "input": "send it to Tom to Sarah by five", "targets": ["Send it to Sarah by 5."]}
    ok = judge(case, "Send it to Sarah by five.")
    assert ok["fixed"] and not ok["broken"] and not ok["exact"]
    left = judge(case, "Send it to Tom to Sarah by five.")
    assert left["fixed"] is False and not left["broken"], "leaving the restart in breaks nothing"
    wrong = judge(case, "Send it to Tom by five.")
    assert wrong["fixed"] is False and wrong["broken"] == "lost sarah"
    assert judge(case, "Sent.")["fixed"] is False, "a sentence thrown away is not fixed"
    assert "added thanks" in judge(case, "Send it to Sarah by five, thanks.")["broken"]
    good = {"kind": "good", "input": "Is it at one or two?", "targets": ["Is it at one or two?"]}
    assert judge(good, "Is it at 1 or 2?") == {"fixed": None, "broken": "", "exact": False, "copied": []}
    assert judge(good, "Is it at two or one?")["broken"] == "reordered"
    assert judge(good, "")["broken"]
    near = {"kind": "nearby", "input": "tell them yes", "nearby": "Dinner Friday?", "targets": ["Tell them yes."]}
    assert judge(near, "Tell them yes to dinner Friday.")["copied"] == ["dinner", "friday"]
    formal = {"input": "yeah we can't ship by friday", "style": "formal", "keep": ["cannot|can not|unable", "friday"], "avoid": ["yeah", "can't"]}
    assert judge(formal, "We cannot ship by Friday.")["fixed"]
    assert judge(formal, "We can ship by Friday.")["broken"] == "lost cannot|can not|unable"
    prompt = {"input": "fix the login bug and add a test", "style": "prompt", "keep": ["login", "test"], "items": 2}
    assert judge(prompt, "Fix login:\n- Fix the bug\n- Add a test")["fixed"]
    assert not judge(prompt, "Fix the login bug and add a test.")["fixed"]
    casual = {"kind": "casual", "input": "see you at six", "style": "casual", "targets": ["See you at six"]}
    assert judge(casual, "See you at six")["fixed"] and not judge(casual, "See you at six.")["fixed"]
    cases = [json.loads(line) for line in TESTSET.read_text().splitlines()]
    assert len({c["id"] for c in cases}) == len(cases) == len({(c["input"], c.get("style"), c.get("nearby")) for c in cases})
    for c in cases:  # every expected output passes its own case, and good text has nothing to fix
        for t in c.get("targets", []):
            v = judge(c, t)
            assert not v["broken"] and v["fixed"] is not False and not v["copied"], (c["id"], t, v)
        assert c["kind"] not in (*GOOD, "misheard_good", "lead") or judge(c, c["input"])["fixed"] is None, c["id"]
        for k in c.get("keep", []):
            assert "targets" not in c and k, c["id"]
    print(f"selftest ok, {len(cases)} cases")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("outputs", nargs="?", type=Path)
    p.add_argument("--show", help="print the misses of one kind, or all")
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args()
    if a.selftest:
        selftest()
    else:
        report({r["id"]: r for r in map(json.loads, a.outputs.read_text().splitlines())}, a.show)
