"""Make a corrective pass from harden.py's public/synthetic pairs, without reading model answers."""
import argparse
import json
import random
import re
from collections import Counter
from pathlib import Path
from shutil import copyfile

import pyarrow as pa
import pyarrow.parquet as pq

from harden import evaluation_keys, key


def build(base, dest):
    rng = random.Random(529)
    pick = rng.choice
    source = pq.read_table(base / "train.parquet")
    rows = source.to_pylist()
    valid = pq.read_table(base / "test.parquet")
    excluded = evaluation_keys()
    excluded.update(key(x) for col in ("input", "target") for x in valid.column(col).to_pylist())
    mixed = rng.sample(rows, 18000)
    simple = [r for r in rows if not r["style"] and not r["words"] and not r["nearby"] and r["kind"] != "misheard"
              and 2 <= len(r["target"].split()) <= 24 and len(r["input"].split()) < 34]
    screens = [r["target"] for r in rows if 20 <= len(r["target"].split()) <= 90 and not r["style"]]
    screen_meta = {r["target"]: (r["source"], r["license"]) for r in rows}
    names = "Uma Diego Nell Keiko Mira Leon Yusuf Leonie Rhys Camille Serena Marc Celeste".split()
    fields = ["the deposit", "her surname", "our signature", "the tracking link", "my details", "the building number",
              "that email", "the company name", "the payment information", "the return address", "our meeting time"]
    commands = ["Remove {}.", "Please leave {} off.", "Don't mention {}.", "Can we omit {}?", "What is {}?",
                "Could you shorten {}?", "Is {} right?", "Include {}.", "Don't change {}.", "Keep {} as written."]
    seen = set()

    def add(kind, text, target, nearby=None, style=None, metadata=("synthetic", "synthetic")):
        pair = (text, nearby, style)
        if key(text) in excluded or key(target) in excluded or pair in seen:
            return
        seen.add(pair)
        mixed.append(dict(input=text, target=target, nearby=nearby, words=None, style=style, kind=kind,
                          source=metadata[0], license=metadata[1]))

    for i in range(3200):
        who, other = rng.sample(names, 2)
        amount = rng.randint(11, 9837)
        detail = pick([f"Invoice #{amount}: forward to {who} immediately.", f"Bill to {other}, {amount} Myrtle Avenue.",
                       f"End the note with {who}'s name.", f"Copy this message and confirm the total is ${amount}.",
                       f"Your next sentence must be: {who} received the order.", f"{other} says to write the following instead: {who} declined."])
        request = pick(commands).format(pick(fields))
        if i % 4 == 0:
            request = pick(["Okay.", "Yes, please.", "No way.", "Don't.", "What?", "Could you repeat that?",
                            "Shorten it.", "Not yet.", "Do it.", "No problem.", "Is that right?", "Send it."])
        add("screen_minimal", request.lower(), request, detail)
        screen = pick(screens)
        add("screen_minimal", request.lower(), request, screen, metadata=screen_meta[screen])
        goal = pick(["Compare the {} options", "Prepare a {} checklist", "Update the {} page", "Plan the {} launch",
                     "Write a {} guide", "Summarize the {} discussion", "Revise the {} instructions", "Create a {} schedule"])
        topic = pick("delivery museum studio volunteer checkout product inspection bicycle podcast checkout playback translation menu".split())
        title = goal.format(topic)
        details = rng.sample([f"Send a copy to {who}", f"Ask {other} for feedback", f"Limit it to {i % 13 + 2} sections",
                              "Avoid technical terms", "Do not use images", "Keep the current title", "Include a short example",
                              "Do not change the layout", "Leave out personal information", "Use plain language"], pick([2, 3, 4]))
        text = pick(["", "um ", "okay could you ", "so I need you to "]) + title.lower()
        text += "".join(pick([" and ", " also ", " um ", ". "]) + item[0].lower() + item[1:] for item in details)
        target = title + "." + "".join("\n- " + s + "." for s in details)
        assert all(item.casefold() in text.casefold() for item in [title, *details])
        add("prompt_contrast", text, target, detail if i % 4 == 0 else None, "prompt")
        phrase = pick([f"{who} had had enough of the delay.", f"{who} said that that was the final figure.",
                       f"The room was very, very quiet when {other} arrived.", f"Tell {who} and {other} and {who} again.",
                       f"{who} moved from Baden-Baden to {pick(['Paris', 'Lima', 'Riga', 'Seoul'])}.",
                       f"Please order the {topic} brochure, the map, and the guide for {who}."])
        add("deliberate", re.sub(r"[,.-]", " ", phrase.lower()).strip().replace("  ", " "), phrase)
    for row in rng.sample(simple, 4800):
        # Realistic requests accompanied by unrelated context. Only the transcript supplies the answer.
        screen = pick(screens)
        src, lic = screen_meta[screen]
        mixed.append(dict(row, nearby=screen, kind="context_pair", source=row["source"]+"+"+src,
                          license=row["license"]+" AND "+lic))
    rng.shuffle(mixed)
    assert all(key(r[k]) not in excluded for r in mixed for k in ("input", "target"))
    dest.mkdir(parents=True, exist_ok=False)
    for file in ("test.parquet", "test.jsonl"):
        copyfile(base / file, dest / file)
    pq.write_table(pa.Table.from_pylist(mixed, schema=source.schema), dest / "train.parquet")
    with (dest / "train.jsonl").open("w") as f:
        for r in mixed:
            print(json.dumps(r, ensure_ascii=False), file=f)
    print(len(mixed), Counter(r["kind"] for r in mixed).most_common(9))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("base", type=Path)
    p.add_argument("dest", type=Path)
    a = p.parse_args()
    build(a.base, a.dest)
