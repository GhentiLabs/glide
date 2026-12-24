# /// script
# requires-python = ">=3.11,<3.13"
# dependencies = ["huggingface_hub>=0.30", "pyarrow", "num2words"]
# ///
"""Build transcript-cleanup pairs for the Glide cleanup model.

Most pairs start from written English in public-domain and CC sources, made spoken by the rules in cleanup/noise.py, so the target
is exact. disfl_qa and DisfluencySpeech add disfluencies people made. A large open model (cleanup/teacher.py, on a rented GPU) adds
public spontaneous speech from our own recognizer, cleaned up, and the formal and prompt styles. Names our recognizer got wrong on
labelled public speech teach the model to spell a word the user is known to use, and to leave a similar one alone. Some of every
kind carries nearby on-screen text, which the target ignores.

Only public or made-up data goes in. The user's own dictations never do.

    uv run training/build_cleanup.py requests --speech transcripts.jsonl     # what the teacher should rewrite
    uv run training/build_cleanup.py restyle rewrites-1.jsonl                # its made-up messages, to restyle in a second pass
    uv run training/build_cleanup.py build --rewrites rewrites-1.jsonl rewrites-2.jsonl --heard transcripts.jsonl
    uv run training/build_cleanup.py --out build/tern-pairs addendum
    uv run training/build_cleanup.py --selftest
"""

import argparse
import difflib
import gzip
import json
import random
import re
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "cleanup"))
from noise import CLASSES, FUNCTION, LISTED, NAMES, bare, decapitalize, either, lookalike, opening, parallel, spoken, tricky, usable
from teacher import reject

SOURCES = [  # (name, glob under datasets/, license, max documents)
    ("stackexchange", "common-pile/stackexchange/*.stackexchange.com/documents/00000_se.jsonl.gz", "cc-by-sa-4.0", 40_000),
    ("youtube_commons", "common-pile/youtube/0000[0-3]_youtube_commons.jsonl.gz", "cc-by-4.0", 20_000),
]
OASST = "datasets/OpenAssistant/oasst2/2023-11-05_oasst2_prompts.messages.jsonl.gz"
UNSAID = re.compile(r"[{}<>=;\\|`#@()\[\]\"*_~^/]|https?:|\w+\.\w+\(|\b[A-Z]{6,}\b|\.\.|\b(?:Mr|Mrs|Ms|Dr|St|vs|etc|No|Prof)\.$")  # what nobody dictates, or a bad split
RULE_PAIRS = 200_000
COLUMNS = ("input", "target", "source", "license", "kind", "style", "nearby", "words")
NEARBY = 0.12
KNOWN = 0.10
ENOUGH = 16_000  # pairs of a kind there is little of
LONGEST = 150  # words; the app passes much longer dictations through
LEADS = ["Never mind,", "Actually,", "Sorry,", "Wait,", "No,", "Oh,", "Okay,", "Okay, so", "Yeah,", "Also,", "No wait,", "Oh wait,"]
FRAMES = ["The problem is", "The thing is", "My worry is", "The main thing is", "I think", "I guess", "What I mean is"]  # said and meant, before a statement
CHOICE = re.compile(r"(Is|Are|Was|Do|Does|Did|Can|Could|Should|Will) (?:\S+ ){2,9}\S+\?")
HEADERS = ["Subject: {}\n\n{}", "{}\n{}", "To: {}\n{}", "New message from {}\n{}", "Re: {}\n\n{}", "{}", "# {}\n{}", "Reply to {}: {}"]
DISCOURSE = {"you know", "like", "i mean", "um", "uh"}


def sentences(text: str) -> list[list[str]]:
    """Runs of consecutive sentences someone could have dictated."""
    runs: list[list[str]] = [[]]
    for para in text.split("\n"):
        for s in re.split(r"(?<=[.!?])\s+", para.strip()):
            w = s.split()
            if 2 <= len(w) <= 40 and s[0].isupper() and s[-1] in ".!?" and s.isascii() and not UNSAID.search(s) and usable(s):
                runs[-1].append(s)
            elif runs[-1]:
                runs.append([])
        if runs[-1]:
            runs.append([])
    return [r for r in runs if r]


def request_text(r: dict) -> str | None:
    """An English opening prompt from oasst2 that is plain prose of at most three sentences, else None."""
    if r["lang"] != "en" or r["parent_id"] or r["deleted"] or (r["detoxify"] or {}).get("toxicity", 0) > 0.5:
        return None
    t = r["text"].strip()
    n = len(t.split())
    ok = "\n" not in t and 4 <= n <= 60 and len(re.split(r"(?<=[.!?])\s+", t)) <= 3
    return " ".join(t.split()) if ok and t[0].isupper() and t[-1] in ".!?" and t.isascii() and not UNSAID.search(t) and usable(t) else None


def human_pair(annotated: str) -> tuple[str, str] | None:
    """(said, meant) from DisfluencySpeech's Switchboard-style marks: [ taken back + kept ], {F uh, } and {D you know, }."""
    t = re.sub(r"<[^>]*>|--|(?<= )-(?= |$)|/", " ", annotated)
    if "((" in t or not t.strip():
        return None
    said = re.sub(r"\{[A-Z]\s|[}\[\]]|(?<= )\+(?= )", " ", t)

    def meant(s: str) -> str:
        while m := re.search(r"\[([^\[\]]*)\]", s):  # innermost first
            s = s[:m.start()] + " " + m[1].rsplit(" + ", 1)[-1].removeprefix("+ ") + " " + s[m.end():]
        return re.sub(r"\{([A-Z])\s([^{}]*)\}", lambda m: " " if m[1] == "F" or bare(m[2].strip()) in DISCOURSE else f" {m[2]} ", s)

    def tidy(s: str) -> str:
        s = re.sub(r"\b(\w+)-(?=[ ,.]|$)", r"\1", " ".join(s.split()))
        s = re.sub(r"\s+([.,!?])", r"\1", s)
        s = re.sub(r"([.,!?])[.,]+", r"\1", s).strip(" ,-")
        return re.sub(r"(^|[.!?] )([a-z])", lambda m: m[1] + m[2].upper(), s)

    said, target = tidy(said), re.sub(r"[+\[\]{}]", "", tidy(meant(t)))
    target += "" if target[-1:] in tuple(".!?") else "."
    ok = 3 <= len(target.split()) <= 90 and usable(target) and not UNSAID.search(said + target) and "+" not in said
    return (said, target) if ok else None


class Texts:
    """The written sources: chunks of one to four consecutive sentences, and what the noise rules borrow from them."""

    def __init__(self, rng: random.Random, limit: int | None = None):
        from huggingface_hub import HfFileSystem

        fs = HfFileSystem()
        self.chunks: list[tuple[str, str, str]] = []  # text, source, license
        inside, plain = Counter(), Counter()
        openings: dict[str, list[str]] = {}
        for name, pattern, lic, docs in SOURCES:
            for doc in self.docs(fs, pattern, min(docs, limit or docs)):
                for run in sentences(doc):
                    for s in run:
                        inside.update(bare(w) for w in s.split()[1:] if w[:1].isupper() and bare(w).isalpha())
                        plain.update(bare(w) for w in s.split() if w[:1].islower())
                        if o := opening(s, rng):
                            openings.setdefault(bare(o.split()[0]), []).append(o)
                    while run:
                        k = rng.choice([1, 1, 2, 3, 4])
                        while k > 1 and sum(len(s.split()) for s in run[:k]) > 90:
                            k -= 1
                        self.chunks.append((" ".join(run[:k]), name, lic))
                        run = run[k:]
            print(f"{name}: {len(self.chunks)} chunks so far", flush=True)
        self.names = {w for w, n in inside.items() if n >= 3 and n > plain[w] and w != "i"} | NAMES
        self.common = {w for w, n in plain.items() if n >= 3}
        self.openings = openings
        self.alike: dict[str, list[str]] = {}  # everyday words by how they start: what a speaker says before the right one comes out
        for w, n in sorted(plain.items()):
            if n >= 20 and len(w) >= 5 and w.isalpha() and w not in FUNCTION and not any(w in c for c in CLASSES):
                self.alike.setdefault(w[:3], []).append(w)
        rng.shuffle(self.chunks)
        nouns = {m[1] for t, _, _ in self.chunks for s in re.split(r"(?<=[.!?]) ", t) if (m := LISTED.search(s))}
        things = {n.split()[-1] for n in nouns if len(n.split()) == 2} - FUNCTION  # so "the change appears" isn't one
        self.nouns = sorted(n for n in nouns if n.split()[-1] in things and not set(n.split()[1:]) & FUNCTION)
        with gzip.open(fs.open(OASST)) as f:
            self.asks = [t for t in map(request_text, map(json.loads, f)) if t]
        print(f"oasst2: {len(self.asks)} requests", flush=True)

    @staticmethod
    def docs(fs, pattern: str, limit: int):
        n = 0
        for path in sorted(fs.glob(f"datasets/{pattern}")):
            with gzip.open(fs.open(path)) as f:
                for j, line in enumerate(f):
                    if j >= 300:  # spread across files (Stack Exchange: one file per site)
                        break
                    yield json.loads(line)["text"]
                    n += 1
                    if n >= limit:
                        return

    def say(self, text: str, rng: random.Random) -> str:
        return spoken(text, rng, self.names, self.openings, self.alike)

    def nearby(self, rng: random.Random) -> str:
        """Text that could be on screen: another chunk or two, sometimes under a header made of a third."""
        body = " ".join(rng.choice(self.chunks)[0] for _ in range(rng.choice([1, 1, 2])))
        title = " ".join(rng.choice(self.chunks)[0].split()[:rng.randint(2, 6)]).strip(".,!?")
        head = rng.choice(HEADERS)
        return (head.format(title, body) if head.count("{}") == 2 else body)[:500]


def write_requests(texts: Texts, speech: Path | None, out: Path, rng: random.Random):
    rows = [{"id": f"prompt-{i}", "mode": "prompt", "text": t} for i, t in enumerate(texts.asks)]
    rows += [{"id": f"ramble-{i}-{n}", "mode": "ramble", "text": t} for i, t in enumerate(texts.asks) for n in range(8)]
    talk = [c[0] for c in texts.chunks if re.search(r"\b(I|you|we|my|your)\b", c[0]) and len(c[0].split()) >= 6]
    rows += [{"id": f"formal-{i}", "mode": "formal", "text": t} for i, t in enumerate(talk[:20_000])]
    rows += [{"id": f"message-{i}", "mode": "message", "text": t.split(". ")[0]} for i, t in enumerate(talk[20_000:45_000])]
    if speech:  # from asr/mine_hard.py --transcripts; only YODAS is people talking, the rest is read aloud
        said = [r for r in map(json.loads, speech.open()) if r["source"] == "yodas_granary"]
        said = [r for r in said if 4 <= len(r["text"].split()) <= 90 and r["text"].isascii()]
        messy = [r for r in said if not usable(r["text"])]  # what cleanup is for; the same number again of the rest
        plain = [r for r in said if usable(r["text"])]
        said = messy + rng.sample(plain, min(len(plain), len(messy)))
        rows += [{"id": f"clean-{r['id']}", "mode": "clean", "text": r["text"]} for r in said]
    out.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    print(f"{out}: {dict(Counter(r['mode'] for r in rows))}")


def write_restyle(rewrites: Path, out: Path):
    second = {"ramble": "prompt", "message": "formal"}
    rows = [r for r in map(json.loads, rewrites.open()) if r["mode"] in second and not r["why"]]
    out.write_text("".join(json.dumps({"id": f"{second[r['mode']]}-{r['id']}", "mode": second[r["mode"]], "text": r["out"]},
                                      ensure_ascii=False) + "\n" for r in rows))
    print(f"{out}: {len(rows)} to restyle")


def rule_pairs(texts: Texts, rng: random.Random):
    """(input, target, source, license, kind, style) from the written sources."""
    asks = [(t, "oasst2", "apache-2.0") for t in texts.asks for _ in range(6)]  # requests are rare in the other sources
    for text, source, lic in asks + texts.chunks[:RULE_PAIRS]:
        if tricky(text) and rng.random() < 0.5:
            yield text, text, source, lic, "good", None
        if rng.random() < 0.2 and (both := parallel(text, rng, texts.names)):
            yield texts.say(both, rng) if rng.random() < 0.5 else both, both, source, lic, "good", None
        if rng.random() < (0.9 if LISTED.search(text) else 0.3) and (pair := lookalike(text, rng, texts.names, texts.nouns)):
            heard, meant = pair
            yield texts.say(heard, rng) if rng.random() < 0.5 else heard, meant, source, lic, "lookalike", None
        short = len(text.split()) <= 30
        if rng.random() < 0.05:  # an opening with nothing before it to take back is something the speaker meant to say
            first, _, rest = text.partition(" ")
            lead = f"{rng.choice(LEADS + FRAMES * (text[-1] == '.'))} {decapitalize(first, texts.names)} {rest}"
            yield texts.say(lead, rng) if rng.random() < 0.5 else lead, lead, source, lic, "lead", None
        if short and text[-1] == "." and rng.random() < 0.08:
            yield texts.say(text, rng), text[:-1], source, lic, "casual", "casual"
        elif rng.random() < 0.2:
            yield text, text, source, lic, "good", None
        else:
            yield texts.say(text, rng), text, source, lic, "rules", None


def choice_pairs(texts: Texts, rng: random.Random):
    """Two questions joined by "or". It looks like a restart, and a model that takes it for one throws half the question away."""
    asked = [(s, name, lic) for text, name, lic in texts.chunks for s in re.split(r"(?<=[.!?]) ", text) if CHOICE.fullmatch(s)]
    for a, name, lic in asked[:ENOUGH // 4]:
        b, other, lic2 = rng.choice(asked)
        both = either(a, b, rng, texts.names)
        if a != b:
            yield (texts.say(both, rng) if rng.random() < 0.7 else both, both, "+".join(sorted({name, other})),
                   " AND ".join(sorted({lic, lic2})), "good", None)


def spoken_edit_pairs():
    """Pair a mid-paragraph restart with an apology or a literal cue. Keep the surrounding facts identical."""
    names = sorted(name.title() for name in NAMES)
    rng = random.Random(317)
    for who in names:
        for other in names:
            if who == other:
                continue
            item = rng.choice(["outline", "invoice", "schedule", "brief", "proposal", "layout", "estimate"])
            old, new = rng.sample(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"], 2)
            start = rng.choice([f"We looked over the {item} together yesterday. ",
                                f"I think the {item} is almost ready to go, but we should check one thing first. "])
            end = f" Keep both versions until {other} confirms the reference number is {rng.randrange(1000, 9999)}."
            wrong, right = rng.choice([(f"Please send it to {who}", f"Please send it to {other}"),
                                       (f"The deadline is {old}", f"The deadline is {new}"),
                                       (f"We meet on {old}", f"We meet on {new}")])
            cue = rng.choice([". Or sorry, ", ", oh sorry, ", ". Or, sorry, "])
            repeat = right[0].lower() + right[1:]
            yield start + wrong + cue + repeat + "." + end, start + right + "." + end, "synthetic", "synthetic", "restart", None
            keep = rng.choice([f"Oh sorry, {who}, I missed your call on {old}.",
                               f'{who} wrote, “Oh sorry, I forgot to attach the {item}.”',
                               f'{who} called the {item} “ready for review”.',
                               f"Did {who} say quote unquote before the title?"])
            text = start + keep + end
            yield text, text, "synthetic", "synthetic", "good", None


def apology_pairs():
    """The same cue can express regret, withdraw a fact, or do both in one message."""
    rng = random.Random(184)
    days = "Monday Tuesday Wednesday Thursday Friday Saturday Sunday".split()
    for name in sorted(n.title() for n in NAMES):
        for day in days:
            other = rng.choice([d for d in days if d != day])
            event = rng.choice(["call", "meeting", "rehearsal", "interview", "workshop", "appointment", "review"])
            item = rng.choice(["contract", "report", "drawing", "receipt", "file", "schedule", "invitation"])
            # A repeated lead-in alone is not evidence that the first thought was withdrawn.
            repeated = rng.choice([
                f"I missed the {event} on {day}, oh sorry, I missed your message too, {name}.",
                f"{name}, I was late on {day}. Oh, sorry, I was talking over you. Go ahead.",
                f"I left the {event} early on {day}. Sorry, I left you to handle everything, {name}.",
                f"I forgot the {item} on {day}, {name}. I'm sorry I forgot to tell you as well.",
            ])
            yield repeated, repeated, "synthetic", "synthetic", "apology", None
            literal = rng.choice([
                f'{name} said, “Sorry I missed the {event} on {day}.”',
                f"I am not sorry I asked {name} to move the {event} to {day}.",
                f"Please tell {name} I'm sorry about {day}. I should have checked first.",
                f"I'm sorry, {name}. I'm really sorry about what happened on {day}.",
                f"My apologies for the delay, {name}. I'll send the {item} on {day}.",
            ])
            yield literal, literal, "synthetic", "synthetic", "apology", None
            formal, written = rng.choice([
                (f"sorry i missed the {event} on {day} {name} i was sick",
                 f"I apologize for missing the {event} on {day}, {name}. I was ill."),
                (f"hey {name} i'm really sorry i didn't send the {item} on {day}",
                 f"{name}, I sincerely apologize for not sending the {item} on {day}."),
                (f"{name} we're sorry about the delay with the {item} we'll send it on {day}",
                 f"{name}, we apologize for the delay with the {item}. We will send it on {day}."),
            ])
            yield formal, written, "synthetic", "synthetic", "apology", "formal"
            casual = rng.choice([
                f"I can't make the {event} on {day}, {name}, sorry",
                f"Sorry, {name}, I forgot to bring the {item} on {day}",
                f"Hey {name}, sorry about {day}. Can we try again on {other}?",
            ])
            yield re.sub(r"[.,?]", "", casual.lower()), casual, "synthetic", "synthetic", "apology", "casual"
            apology = rng.choice([f"Sorry for the mix-up, {name}.", f"{name}, I'm sorry I kept you waiting.",
                                  f"My apologies, {name}. I should have checked the {item}."])
            cue = rng.choice([", oh sorry, ", ". Or sorry, ", ", sorry, I meant ", ", no, sorry, "])
            lead = rng.choice([f"The {event} is on", f"I can send the {item} on", "We agreed on"])
            change = f"{lead} {other}{cue}{day}."
            fixed = f"{lead} {day}."
            yield f"{apology} {change}", f"{apology} {fixed}", "synthetic", "synthetic", "apology_correction", None
            follow_up = rng.choice([f" Does that work for you, {name}?", f" Please let {name} know.", f" Can you confirm, {name}?"])
            yield change + follow_up, fixed + follow_up, "synthetic", "synthetic", "restart", None


def addendum_rows():
    for pairs in (spoken_edit_pairs(), apology_pairs()):
        for pair in pairs:
            yield dict.fromkeys(COLUMNS) | dict(zip(COLUMNS, pair))


def write_pairs(rows, path):
    import pyarrow as pa
    import pyarrow.parquet as pq

    schema = pa.schema([(k, pa.list_(pa.string()) if k == "words" else pa.string()) for k in COLUMNS])
    path.parent.mkdir(parents=True, exist_ok=True)
    pq.write_table(pa.Table.from_pylist(rows, schema), path)
    print(path.name, len(rows), dict(Counter(r["kind"] for r in rows)))


def long_pairs(rows: list[dict], rng: random.Random):
    """Several pairs said in one go. Written text rarely gives runs this long, and a model that never saw one repeats itself."""
    rows = [r for r in rows if r["kind"] in ("rules", "good")]
    for _ in range(len(rows) // 12):
        parts = rng.sample(rows, rng.choice([2, 3, 4, 6, 8]))
        while sum(len(r["target"].split()) for r in parts) > LONGEST:
            parts.pop()
        if len(parts) > 1:
            both = lambda key, by: by.join(sorted({r[key] for r in parts}))
            yield " ".join(r["input"] for r in parts), " ".join(r["target"] for r in parts), both("source", "+"), both("license", " AND "), "long", None


def human_pairs():
    import pyarrow.parquet as pq
    from huggingface_hub import HfFileSystem

    fs = HfFileSystem()
    for path in fs.glob("datasets/google-research-datasets/disfl_qa/data/*.parquet"):
        for r in pq.read_table(fs.open(path), columns=["disfluent question", "original question"]).to_pylist():
            if r["disfluent question"] and r["original question"]:
                yield r["disfluent question"], r["original question"], "disfl_qa", "cc-by-4.0", "human", None
    for path in fs.glob("datasets/amaai-lab/DisfluencySpeech/data/*.parquet"):
        for r in pq.read_table(fs.open(path), columns=["transcript_annotated"]).to_pylist():
            if pair := human_pair(r["transcript_annotated"]):
                yield *pair, "disfluencyspeech", "apache-2.0", "human", None


def misheard(heard: str, label: str, common: set[str]) -> tuple[str, str, str] | None:
    """(what came out, the name or term said, `heard` with it put right) where our recognizer got one wrong, else None."""
    a, b = heard.split(), label.split()
    changed = [o for o in difflib.SequenceMatcher(None, [bare(w) for w in a], [bare(w) for w in b], False).get_opcodes() if o[0] != "equal"]
    if len(changed) != 1 or changed[0][0] != "replace":  # more than one difference and the label is in doubt
        return None
    _, i, j, x, y = changed[0]
    wrong, term = " ".join(a[i:j]).strip(".,!?;:\"'()"), " ".join(b[x:y]).strip(".,!?;:\"'()")
    letters = lambda t: re.sub(r"[^a-z0-9]", "", t.lower())
    odd = all(bare(w) not in common for w in term.split()) and (term[:1].isupper() or any(c.isdigit() for c in term))
    alike = difflib.SequenceMatcher(None, letters(wrong), letters(term), False).ratio()
    if not odd or not term.isascii() or y - x > 3 or j - i > 4 or len(letters(term)) < 3 or not 0.45 <= alike < 1:
        return None
    end = a[j - 1][len(a[j - 1].rstrip(".,!?;:")):]
    return wrong, term, " ".join(a[:i] + [term + end] + a[j:])


def misheard_pairs(texts: Texts, heard: Path, rng: random.Random):
    """(input, target, source, license, kind, style, nearby, words): names put right from what the user is known to use."""
    licenses = {"yodas_granary": "cc-by-3.0", "librispeech_pc": "cc-by-4.0"}  # the rest is CC0
    rows = [json.loads(line) for line in heard.open()]
    found = [(r, m) for r in rows if usable(r["text"]) and (m := misheard(r["text"], r["label"], texts.common))]
    terms = sorted({m[1] for _, m in found})
    where: dict[str, list[str]] = {m[0].lower(): [] for _, m in found}  # what a term was mistaken for, and sentences that mean it
    for text, _, _ in texts.chunks:
        for w in {bare(w) for w in text.split()} & where.keys():
            if len(where[w]) < 4:
                where[w].append(text)

    def among(*known: str) -> list[str]:
        others = rng.sample(terms, min(len(terms), rng.choice([0, 1, 2, 4])))
        words = list(dict.fromkeys([*known, *others]))
        rng.shuffle(words)
        return words

    for r, (wrong, term, right) in found * max(1, min(8, ENOUGH // (5 * len(found) or 1))):  # each time among other known words
        src = (r["source"], licenses.get(r["source"], "cc0-1.0"))
        said = lambda t: texts.say(t, rng) if rng.random() < 0.3 else t
        noisy = texts.say(r["text"], rng)
        yield r["text"], right, *src, "misheard", None, None, among(term)
        if wrong in noisy:
            yield noisy, right, *src, "misheard", None, None, among(term)
        yield r["text"], right, *src, "misheard", None, f"{texts.nearby(rng)[:200]} {term} {texts.nearby(rng)[:200]}", None
        # Never a guess: without the word among the known ones, what was heard stays.
        yield r["text"], r["text"], *src, "misheard_good", None, None, [w for w in among() if w != term] or None
        for text in where.get(wrong.lower(), []):  # this time it was heard right
            yield said(text), text, *src, "misheard_good", None, None, among(term)


def teacher_pairs(texts: Texts, rewrites: list[Path], rng: random.Random):
    rows = [r for path in rewrites for r in map(json.loads, path.open())
            if r["mode"] not in ("ramble", "message") and r["why"] != "cut off" and not reject(r["mode"], r["text"], r["out"])]  # judged by today's rules
    count = Counter(r["mode"] for r in rows)
    for r in rows:
        for _ in range(max(1, min(4, ENOUGH // count[r["mode"]]))):  # a small run has few, so each is said several ways
            if r["mode"] == "clean":
                yield r["text"], r["out"], "yodas_granary", "cc-by-3.0", "speech", None
            else:
                yield texts.say(r["text"], rng), r["out"], "teacher", "apache-2.0", r["mode"], r["mode"]


def build(texts: Texts, rewrites: list[Path], heard: Path | None, out: Path, rng: random.Random, others: int | None = None):
    parts = [rule_pairs(texts, rng), choice_pairs(texts, rng), human_pairs(), teacher_pairs(texts, rewrites, rng), misheard_pairs(texts, heard, rng) if heard else []]
    rows = [dict.fromkeys(COLUMNS) | dict(zip(COLUMNS, r)) for part in parts for r in part]
    rows += [dict.fromkeys(COLUMNS) | dict(zip(COLUMNS, r)) for r in long_pairs(rows, rng)]
    rows.extend(addendum_rows())
    terms = sorted({w for r in rows for w in r["words"] or []})
    held = {json.loads(line)["input"] for line in (Path(__file__).parent / "cleanup/testset.jsonl").open()}
    rows = [r for r in rows if r["input"] not in held]
    if others is not None:
        taught = [r for r in rows if r["kind"] in ("speech", "formal", "prompt")]
        rest = [r for r in rows if r["kind"] not in ("speech", "formal", "prompt")]
        rows = taught + rng.sample(rest, min(others, len(rest)))
    for r in rows:
        if r["kind"].startswith("misheard"):
            continue
        r["nearby"] = texts.nearby(rng) if rng.random() < NEARBY else None
        if terms and rng.random() < KNOWN:  # known words usually have nothing to do with what was said
            r["words"] = rng.sample(terms, min(len(terms), rng.randint(1, 5)))
    rng.shuffle(rows)
    for name, part in (("test", rows[:2000]), ("train", rows[2000:])):
        write_pairs(part, out / f"data/{name}.parquet")


def selftest():
    added = list(addendum_rows())
    assert all(r["source"] == r["license"] == "synthetic" and r["words"] is None and r["nearby"] is None for r in added)
    assert len({r["input"].casefold() for r in added}) == len(added)
    held = {json.loads(line)["input"].casefold() for line in (Path(__file__).parent / "cleanup/testset.jsonl").open()}
    assert not held.intersection(r["input"].casefold() for r in added)
    assert {r["style"] for r in added if r["kind"] == "apology"} == {None, "formal", "casual"}
    for heard, wanted, _, _, kind, style in apology_pairs():
        if kind == "apology":
            assert re.search(r"\b(sorry|apologies|apologize)\b", wanted, re.I)
            if style is None:
                assert wanted == heard
        elif kind == "apology_correction":
            assert heard.count("sorry") == wanted.count("sorry") + 1
            assert wanted.startswith(("Sorry", "My apologies")) or "I'm sorry" in wanted
        else:
            assert "sorry" in heard and "sorry" not in wanted
        days = r"Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday"
        assert re.findall(days, wanted)[-1].lower() == re.findall(days, heard, re.I)[-1].lower()
    cues = list(spoken_edit_pairs())
    for repair, keep in zip(cues[::2], cues[1::2]):
        heard, wanted = repair[:2]
        assert "sorry" in heard and "sorry" not in wanted
        assert keep[0] == keep[1] and heard.partition(". ")[0] == wanted.partition(". ")[0]
        assert len({s.split(" Keep both versions ")[1] for s in (heard, wanted, keep[0])}) == 1
    text = "Short one. This one has enough words in it. x = foo(); is code here.\nIt was, you know, fine. A new run starts here."
    assert sentences(text) == [["Short one.", "This one has enough words in it."], ["A new run starts here."]]
    base = {"lang": "en", "parent_id": None, "deleted": False, "detoxify": None}
    ask = "Write an email to my boss asking for Friday off. Keep it short."
    assert request_text({**base, "text": ask}) == ask
    assert request_text({**base, "text": "Fix this:\n```x = 1```"}) is None
    assert request_text({**base, "lang": "es", "text": "Escribe un correo a mi jefe por favor."}) is None
    assert human_pair("{D Well, } what about, {F uh, } boats, {D you know, } made of [ bam-, + {D you know, } bamboo ] stuff, [ from the -- + -- from the -- ] -- banks of the river.") == \
        ("Well, what about, uh, boats, you know, made of bam, you know, bamboo stuff, from the from the banks of the river.",
         "Well, what about, boats, made of bamboo stuff, from the banks of the river.")
    assert human_pair("[ [ I, + I, ] + we ] sold it <laughter>.") == ("I, I, we sold it.", "We sold it.")
    common = {"we", "moved", "to", "wreck", "of", "vick", "last", "year", "the", "was", "red", "read"}
    assert misheard("We moved to wreck of vick last year.", "We moved to Reykjavik last year.", common) == \
        ("wreck of vick", "Reykjavik", "We moved to Reykjavik last year.")
    assert misheard("We run it on the ELM now.", "We run it on the LLM now.", common) == ("ELM", "LLM", "We run it on the LLM now.")
    assert misheard("The was read.", "The was red.", common) is None, "an ordinary word is not a term"
    assert misheard("We moved to Oslo.", "We moved to Reykjavik last year.", common) is None, "nothing alike"
    print("selftest ok")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--selftest", action="store_true")
    p.add_argument("--out", type=Path, default=Path.home() / "glide-data/cleanup2")
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--docs", type=int, help="read only this many documents of each source, for a try")
    sub = p.add_subparsers(dest="cmd")
    sub.add_parser("addendum", help="export only synthetic spoken edits and apologies for Tern Pairs")
    sub.add_parser("requests").add_argument("--speech", type=Path)
    sub.add_parser("restyle").add_argument("rewrites", type=Path)
    b = sub.add_parser("build")
    b.add_argument("--rewrites", type=Path, nargs="*", default=[])
    b.add_argument("--heard", type=Path, help='our recognizer on labelled clips, {"text", "label", "source"} a line, from asr/mine_hard.py --transcripts')
    b.add_argument("--others", type=int, help="keep only this many pairs besides the rewrites, for a short second fine-tune")
    a = p.parse_args()
    if a.selftest or not a.cmd:
        selftest()
    else:
        a.out.mkdir(parents=True, exist_ok=True)
        rng = random.Random(a.seed)
        if a.cmd == "addendum":
            write_pairs(list(addendum_rows()), a.out / "data/spoken-edits-train.parquet")
        elif a.cmd == "restyle":
            write_restyle(a.rewrites, a.out / "requests-2.jsonl")
        elif a.cmd == "requests":
            write_requests(Texts(rng, a.docs), a.speech, a.out / "requests-1.jsonl", rng)
        else:
            build(Texts(rng, a.docs), a.rewrites, a.heard, a.out, rng, a.others)
