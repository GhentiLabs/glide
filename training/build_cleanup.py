# /// script
# requires-python = ">=3.11,<3.13"
# dependencies = ["huggingface_hub>=0.30", "pyarrow", "num2words"]
# ///
"""Build transcript-cleanup pairs for the Glide cleanup model.

Most pairs start from written English in public-domain and CC sources, made spoken by the rules in cleanup/noise.py, so the target
is exact. disfl_qa and DisfluencySpeech add disfluencies people made. A large open model (cleanup/teacher.py, on a rented GPU) adds
public spontaneous speech from our own recognizer, cleaned up, and the formal and prompt styles. Some of every kind carries nearby
on-screen text, which the target ignores.

Only public or made-up data goes in. The user's own dictations never do.

    uv run training/build_cleanup.py requests --speech transcripts.jsonl     # what the teacher should rewrite
    uv run training/build_cleanup.py restyle rewrites-1.jsonl                # its made-up messages, to restyle in a second pass
    uv run training/build_cleanup.py build --rewrites rewrites-1.jsonl rewrites-2.jsonl
    uv run training/build_cleanup.py --selftest
"""

import argparse
import gzip
import json
import random
import re
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "cleanup"))
from noise import NAMES, bare, opening, spoken, tricky, usable

SOURCES = [  # (name, glob under datasets/, license, max documents)
    ("stackexchange", "common-pile/stackexchange/*.stackexchange.com/documents/00000_se.jsonl.gz", "cc-by-sa-4.0", 40_000),
    ("youtube_commons", "common-pile/youtube/0000[0-3]_youtube_commons.jsonl.gz", "cc-by-4.0", 20_000),
]
OASST = "datasets/OpenAssistant/oasst2/2023-11-05_oasst2_prompts.messages.jsonl.gz"
UNSAID = re.compile(r"[{}<>=;\\|`#@()\[\]\"*_~^/]|https?:|\w+\.\w+\(|\b[A-Z]{6,}\b|\.\.|\b(?:Mr|Mrs|Ms|Dr|St|vs|etc|No|Prof)\.$")  # what nobody dictates, or a bad split
RULE_PAIRS = 200_000
NEARBY = 0.12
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
        inside = Counter()
        openings: dict[str, list[str]] = {}
        for name, pattern, lic, docs in SOURCES:
            for doc in self.docs(fs, pattern, min(docs, limit or docs)):
                for run in sentences(doc):
                    for s in run:
                        inside.update(bare(w) for w in s.split()[1:] if w[:1].isupper() and bare(w).isalpha())
                        if o := opening(s, rng):
                            openings.setdefault(bare(o.split()[0]), []).append(o)
                    while run:
                        k = rng.choice([1, 1, 2, 3, 4])
                        while k > 1 and sum(len(s.split()) for s in run[:k]) > 90:
                            k -= 1
                        self.chunks.append((" ".join(run[:k]), name, lic))
                        run = run[k:]
            print(f"{name}: {len(self.chunks)} chunks so far", flush=True)
        self.names = {w for w, n in inside.items() if n >= 3 and w != "i"} | NAMES
        self.openings = openings
        rng.shuffle(self.chunks)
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
        return spoken(text, rng, self.names, self.openings)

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
    if speech:  # {"id", "text"} a line, from asr/mine_hard.py --transcripts over YODAS clips
        said = [json.loads(line) for line in speech.open()]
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
        short = len(text.split()) <= 30
        if short and text[-1] == "." and rng.random() < 0.08:
            yield texts.say(text, rng), text[:-1], source, lic, "casual", "casual"
        elif rng.random() < 0.12:
            yield text, text, source, lic, "good", None
        else:
            yield texts.say(text, rng), text, source, lic, "rules", None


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


def teacher_pairs(texts: Texts, rewrites: list[Path], rng: random.Random):
    for r in (json.loads(line) for path in rewrites for line in path.open()):
        if r["why"] or r["mode"] in ("ramble", "message"):
            continue
        if r["mode"] == "clean":
            yield r["text"], r["out"], "yodas_granary", "cc-by-3.0", "speech", None
        else:
            yield texts.say(r["text"], rng), r["out"], "teacher", "apache-2.0", r["mode"], r["mode"]


def build(texts: Texts, rewrites: list[Path], out: Path, rng: random.Random):
    import pyarrow as pa
    import pyarrow.parquet as pq

    keys = ("input", "target", "source", "license", "kind", "style")
    rows = [dict(zip(keys, r)) for part in (rule_pairs(texts, rng), human_pairs(), teacher_pairs(texts, rewrites, rng)) for r in part]
    held = {json.loads(line)["input"] for line in (Path(__file__).parent / "cleanup/testset.jsonl").open()}
    rows = [r for r in rows if r["input"] not in held]
    for r in rows:
        r["nearby"] = texts.nearby(rng) if rng.random() < NEARBY else None
    rng.shuffle(rows)
    schema = pa.schema([(k, pa.string()) for k in (*keys, "nearby")])
    (out / "data").mkdir(parents=True, exist_ok=True)
    for name, part in (("test", rows[:2000]), ("train", rows[2000:])):
        pq.write_table(pa.Table.from_pylist(part, schema), out / f"data/{name}.parquet")
        print(name, len(part), dict(Counter(r["kind"] for r in part)))


def selftest():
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
    print("selftest ok")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--selftest", action="store_true")
    p.add_argument("--out", type=Path, default=Path.home() / "glide-data/cleanup2")
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--docs", type=int, help="read only this many documents of each source, for a try")
    sub = p.add_subparsers(dest="cmd")
    sub.add_parser("requests").add_argument("--speech", type=Path)
    sub.add_parser("restyle").add_argument("rewrites", type=Path)
    sub.add_parser("build").add_argument("--rewrites", type=Path, nargs="*", default=[])
    a = p.parse_args()
    if a.selftest or not a.cmd:
        selftest()
    else:
        a.out.mkdir(parents=True, exist_ok=True)
        rng = random.Random(a.seed)
        if a.cmd == "restyle":
            write_restyle(a.rewrites, a.out / "requests-2.jsonl")
        elif a.cmd == "requests":
            write_requests(Texts(rng, a.docs), a.speech, a.out / "requests-1.jsonl", rng)
        else:
            build(Texts(rng, a.docs), a.rewrites, a.out, rng)
