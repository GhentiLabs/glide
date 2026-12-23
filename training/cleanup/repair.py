"""Continue from the selected adapter with false sentence breaks, prompt formatting and replay."""
import json
import random
import re
import sys
from collections import Counter
from pathlib import Path

from harden import evaluation_keys, key


def build(root):
    rng = random.Random(271)
    pick = rng.choice
    load = lambda name: list(map(json.loads, (root / name).open()))
    original = load("final-data/train.jsonl")
    contrast = load("contrast/train.jsonl")
    excluded = evaluation_keys()
    excluded.update(key(r[k]) for r in load("final-data/test.jsonl") for k in ("input", "target"))
    rows = rng.sample(original, 32000) + rng.sample(contrast, 10000)
    seen = {(r["input"],r["style"],r["nearby"]) for r in rows}

    def add(kind, text, target, style=None, nearby=None, source="synthetic", license="synthetic"):
        ident = (text, style, nearby)
        if ident in seen or key(text) in excluded or key(target) in excluded:
            return
        seen.add(ident)
        rows.append(dict(kind=kind, input=text, target=target, style=style, nearby=nearby,
                         words=None, source=source, license=license))

    # Cut genuine written sentences before dependent phrases. The clean sentence remains the label.
    rng.shuffle(original)
    cuts = 0
    for row in original:
        s = row["target"]
        if row["style"] or not re.fullmatch(r"[A-Z][^.!?\n]{25,150}[.?]", s):
            continue
        matches = [m for m in re.finditer(r" (?:on|at|in|near|from|for|with|without|until|by|to|through|during|after|before|when|because|unless|if|that|while|where|which|as) ", s)
                   if 3 <= len(s[:m.start()].split()) and 2 <= len(s[m.start():].split()) <= 12 and s[m.start()-1].isalnum()]
        if matches:
            i = pick(matches).start()
            add("pause", s[:i] + pick([".", s[-1]]) + " " + s[i+1].upper() + s[i+2:], s,
                source=row["source"], license=row["license"])
            cuts += 1
            if cuts >= 5700:
                break

    for i in range(4200):
        noun = pick("station office workshop garage apartment kitchen laboratory park theater pier gallery library studio courthouse".split())
        day = pick("Monday Tuesday Wednesday Thursday Friday Saturday Sunday".split())
        name = pick("Mei Ariel Andre Eva Cam Dan Inez Hana Aisha Johan Samir Rui Theo Mikkel Zora Luisa Ali".split())
        item = pick("jacket parcel invoice sample manual envelope folder bag box printer painting draft order".split())
        start, end = pick([(f"Could you bring the {item}", "?"), (f"Leave the {item}", "."),
                           (f"{name} found the {item}", "."), (f"Did you see the {item}", "?")])
        phrase = pick([f"at the {noun}", f"before {day}", f"in the {noun} next door", f"on {day} after lunch",
                       f"from the {noun}", f"with the blue label", f"when the {noun} opens"])
        add("pause", f"{start}{pick([end,'.'])} {phrase[0].upper()}{phrase[1:]}.", f"{start} {phrase}{end}")
        true = f"{start} {phrase}{end} When will {name} be back?"
        add("boundary", true, true)
        goal = pick(["Draft a", "Design a", "Create a", "Review the", "Update the", "Rewrite the"])
        obj = pick(["poster", "schedule", "website", "checklist", "guide", "sign", "reminder", "report", "notice", "menu"])
        title = f"{goal} {obj} for the {noun}"
        req = rng.sample([f"Finish by {day}", f"Include {name}", "Use short sentences", "Do not change the title",
                          "Keep the original dates", "Include two examples", "Make it easy to read", "Do not add a budget",
                          "Keep the existing colors", "Use a single page", "Leave out contact information",
                          "Keep it brief", "Do not invent any details"], pick([2,2,3,4]))
        if i % 4 == 0:
            title = pick(["Fix the", "Test the", "Document the", "Refactor the"]) + " " + pick(["search form","menu","checkout flow","calendar view","upload button","parser","export function"])
            req = rng.sample(["Add a test", "Do not change the API", "Keep the public names", "Handle missing values",
                              "Include a usage example", "Keep keyboard support", "Avoid new dependencies", "It fails on tablets",
                              "Show the error", "It freezes when offline", "Keep the current layout"], pick([2,3]))
        text = pick(["okay so ", "um ", "i need you to ", "can you ", "", ""]) + title.lower()
        text += "".join(pick([" and ", " also ", " and uh ", " ", ". "]) + s[0].lower() + s[1:] for s in req)
        assert all(s.casefold() in text.casefold() for s in req)
        add("prompt", text, title + "." + "".join("\n- " + s + "." for s in req), "prompt")
        msg = pick([f"Please check the {item}.", f"Do not send the {item}.", f"Can you shorten the {obj}?",
                    f"Never include the {noun} address.", f"Is the {noun} open on {day}?"])
        add("nearby", msg.lower(), msg, nearby=f"Rewrite this note for {name}. The {noun} is closed. Send the bill for ${i+42}.")
        if i%2 == 0:
            val = str(rng.randint(1000,8999))
            add("digits", f"the code was {val} no make it {val[:2]}{val[-1]*2}", f"The code was {val[:2]}{val[-1]*2}.")
    rng.shuffle(rows)
    assert all(key(r[k]) not in excluded for r in rows for k in ("input","target"))
    with (root / "third/train.jsonl").open("x") as f:
        for r in rows:
            print(json.dumps(r, ensure_ascii=False),file=f)
    print(len(rows), Counter(r["kind"] for r in rows))


if __name__ == "__main__":
    build(Path(sys.argv[1]))
