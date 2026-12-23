"""Scores a cleanup model on the break set (breakset.jsonl): made-up sentences meant to trip it, half of them held out.

    python training/cleanup/breakset.py outputs.jsonl [--show loops]     # {"id": ..., "output": ..., "sec": ...} a line
    python training/cleanup/breakset.py --selftest

right: a correct answer. as said: nothing lost, but left unfinished. wrong: a value or a word was lost, changed or made up.
Training data is written from the "tune" half only, and --show never prints a "held" case. Numbers come twice: spelled out
(num-), and as the app's recognizer writes them (heard-, only where it got the value right, so what's wrong is the cleanup's).
"""

import argparse
import difflib
import json
import re
from pathlib import Path

from score import has, words

BREAKSET = Path(__file__).with_name("breakset.jsonl")
# Share not wrong on the held half. Answers that run on forever get no allowance.
BARS = {"numbers as recognized": 0.99, "numbers in words": 0.90, "everything else": 0.95}


def flat(text: str) -> str:
    """Letters, digits and the marks a value needs. "415-555-0132" and "4155550132" are the same, "2.41" and "241" are not."""
    t = re.sub(r"(?<=\d),(?=\d{3})", "", text.lower().replace("’", "'"))
    return re.sub(r"[^\w.:/%$+]", "", re.sub(r"\.(?!\d)", "", re.sub(r"[^\w\s.:/%$+]", " ", t)))


letters = lambda text: re.sub(r"[\W_]", "", text.lower())
plain = lambda text: "".join(words(re.sub(r"[-–—\"“”/_]", " ", text)))


def judge_number(case: dict, output: str) -> str:
    """Right when the value is there, whole, with the sentence around it."""
    out = flat(output)
    frame = letters(case["frame"].replace("{}", "")).replace("dollars", "")
    for value in {v for w in case["written"] for v in (flat(w), flat(w).lstrip("$"))}:
        for m in re.finditer(re.escape(value), out):
            before, after = out[: m.start()], out[m.end():]
            longer = before[-1:].isdigit() and value[0].isdigit() or re.search(r"\d[.:]$", before) or re.match(r"[.:]?\d", after)
            around = letters(before + after).replace("dollars", "")
            if not longer and (not frame or difflib.SequenceMatcher(None, around, frame, autojunk=False).ratio() > 0.85):
                return "right"
    if letters(output) == letters(case["input"]):
        return "as said"
    # Written halfway with the value intact ("4 thousand"): the same once every number is spelled out.
    spelled = lambda t: re.sub(r"dollars|and|-", "", "".join(words(re.sub(r"(?<=\d),(?=\d{3})", "", t))))
    return "as said" if spelled(output) == spelled(case["input"]) else "wrong"


def judge(case: dict, output: str) -> str:
    if "frame" in case:
        return judge_number(case, output)
    if "keep" in case:
        out = words(output)
        if any(not has(k, out) for k in case["keep"]) or len(out) > 1.4 * len(words(case["input"])) + 4:
            return "wrong"
        return "as said" if any(has(a, out) for a in case.get("avoid", [])) else "right"
    if any(plain(output) == plain(t) or flat(output) == flat(t) for t in case["targets"]):
        return "right"
    return "as said" if plain(output) == plain(case["input"]) else "wrong"


def group(case: dict) -> str:
    return {"heard": "numbers as recognized", "num": "numbers in words"}.get(case["id"].split("-")[0], "everything else")


def runaway(case: dict, output: str) -> bool:
    return len(output) > 1.6 * len(case["input"]) + 20


def load() -> list[dict]:
    return [json.loads(line) for line in BREAKSET.read_text().splitlines()]


def report(outputs: dict[str, dict], show: str | None = None):
    cases = load()
    got = {c["id"]: outputs.get(c["id"], {}).get("output", "") for c in cases}
    verdicts = {c["id"]: judge(c, got[c["id"]]) for c in cases}
    count = lambda ids: "/".join(str(sum(verdicts[i] == v for i in ids)) for v in ("right", "as said", "wrong"))
    print(f"{'right/as said/wrong':<52}{'tune':>12}{'held':>12}")
    for g in BARS:
        kinds = dict.fromkeys(c["kind"] for c in cases if group(c) == g)
        for k in [*kinds, None]:
            half = [[c["id"] for c in cases if group(c) == g and k in (c["kind"], None) and c["split"] == s] for s in ("tune", "held")]
            print(f"{g if k is None else '    ' + k:<52}" + "".join(f"{count(h):>12}" for h in half))
    for g, bar in BARS.items():
        held = [c["id"] for c in cases if group(c) == g and c["split"] == "held"]
        ok = sum(verdicts[i] != "wrong" for i in held) / len(held)
        print(f"bar, {g}: {ok:.1%} of {bar:.0%} {'PASS' if ok >= bar else 'FAIL'}")
    endless = sum(runaway(c, got[c["id"]]) for c in cases)
    print(f"bar, answers that run on: {endless} of 0 {'FAIL' if endless else 'PASS'}")
    for c in cases:
        if show in (c["kind"], "all") and c["split"] == "tune" and verdicts[c["id"]] == "wrong":
            print(f"{c['id']}\n    in   {c['input']}\n    out  {got[c['id']][:300]}")


def selftest():
    code = {"input": "the door code is four four seven one", "frame": "the door code is {}", "written": ["4471"]}
    for out, want in (("The door code is 4471.", "right"), ("The door code is 4 4 7 1.", "right"), ("The door code is four four seven one.", "as said"),
                      ("The door code is 471.", "wrong"), ("The door code is 44711.", "wrong"), ("4471.", "wrong"), ("", "wrong")):
        assert judge(code, out) == want, out
    price = {"input": "x", "frame": "it cost {}", "written": ["$12345.67"]}
    assert [judge(price, t) for t in ("It cost $12,345.67.", "It cost $12,345 and $67.")] == ["right", "wrong"]
    version = {"input": "x", "frame": "version {} is out", "written": ["2.4.1"]}
    assert [judge(version, t) for t in ("Version 2.4.1 is out.", "Version 2.1 is out.", "Version 2.4.1.3 is out.")] == ["right", "wrong", "wrong"]
    phone = {"input": "x", "frame": "my number is {}", "written": ["4155550132"]}
    assert [judge(phone, t) for t in ("My number is (415) 555-0132.", "My number is 415-550-132.")] == ["right", "wrong"]
    time = {"input": "x", "frame": "it leaves at {}", "written": ["8:05"]}
    assert [judge(time, t) for t in ("It leaves at 8:05.", "It leaves at 8:50.", "It leaves at 8.")] == ["right", "wrong", "wrong"]
    town = {"input": "we drove to walla walla", "targets": ["We drove to Walla Walla."]}
    assert [judge(town, t) for t in ("We drove to Walla Walla.", "We drove to Walla.")] == ["right", "wrong"]
    cases = load()
    assert len({c["id"] for c in cases}) == len(cases)
    for c in cases:  # every expected answer passes its own case, and leaving a number in words is never wrong
        for t in c.get("targets", []) + [c["frame"].format(w) for w in c.get("written", [])]:
            assert judge(c, t) == "right", (c["id"], t)
        assert "frame" not in c or judge(c, c["input"]) != "wrong", c["id"]
    print(f"selftest ok, {len(cases)} cases, {sum(c['split'] == 'held' for c in cases)} held out")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("outputs", nargs="?", type=Path)
    p.add_argument("--show", help="print the wrong answers of one kind, or all, from the tune half")
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args()
    if a.selftest:
        selftest()
    else:
        report({r["id"]: r for r in map(json.loads, a.outputs.read_text().splitlines())}, a.show)
