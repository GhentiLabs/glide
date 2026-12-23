"""Prompt style and pause continuation. Mix the same natural text with and without style tags."""
import json
import random
import re
import sys
from pathlib import Path

from harden import evaluation_keys, key


def build(root):
    rng = random.Random(75)
    pick = rng.choice
    samples = lambda name: list(map(json.loads, (root / name).open()))
    general = samples("final-data/train.jsonl")
    data = rng.sample(general, 20000) + rng.sample(samples("third/train.jsonl"), 9000)
    excluded = evaluation_keys()
    excluded.update(key(r[k]) for r in samples("final-data/test.jsonl") for k in ("input", "target"))
    seen = set()
    for r in general:
        target = r["target"]
        if (r["kind"] not in {"good", "rules", "human", "lookalike"} or not 6 <= len(target.split()) <= 26
                or not re.fullmatch(r"[A-Z][^.!?]+[.?]", target) or target in seen):
            continue
        seen.add(target)
        if len(seen)>6500:
            break
        constraints = rng.sample(["Keep the original order", "Preserve the names", "Do not include a deadline",
                                  "Give a brief explanation", "Include a test case", "Keep the existing layout",
                                  "Do not add new requirements", "Avoid extra dependencies", "Use only the provided text",
                                  "Start with the answer", "Add a short example", "Do not suggest a budget",
                                  "Use short sentences", "Do not change the meaning", "Leave out any personal details",
                                  "List the assumptions", "Keep the exact wording of quotations", "Avoid jargon",
                                  "Don't use a table", "Write it in English", "Keep it under a hundred words"], pick([2,3,4]))
        text = pick(["", "okay so ", "i want you to ", "um ", "so "]) + target[:-1].lower()
        text += "".join(pick([" also ", " and ", " um ", " ", ". "])+s.lower() for s in constraints)
        rendered = target + "".join("\n- "+s+"." for s in constraints)
        if key(text) in excluded or key(rendered) in excluded:
            continue
        assert all(s.lower() in text for s in constraints)
        data.append(dict(r, input=text, target=rendered, style="prompt", words=None, nearby=None, kind="prompt"))
        if len(seen)%3 == 0:
            data.append(dict(r,input=text,target=target+" "+" ".join(s+"." for s in constraints),
                             style=None,words=None,nearby=None,kind="prose"))
    rng.shuffle(data)
    assert all(key(r[k]) not in excluded for r in data for k in ("input","target"))
    with (root/"fourth/train.jsonl").open("x") as f:
        for row in data:
            print(json.dumps(row,ensure_ascii=False),file=f)
    print(len(data))


if __name__ == "__main__":
    build(Path(sys.argv[1]))
