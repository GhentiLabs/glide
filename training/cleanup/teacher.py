"""Rewrites by a large open model, for what rules can't make: real spontaneous speech cleaned up, and the formal and prompt styles.

    vllm serve Qwen/Qwen3.5-35B-A3B-FP8 ...                                  # on the rented GPU; mlx_lm.server for a try on the Mac
    python training/cleanup/teacher.py requests.jsonl rewrites.jsonl --model Qwen/Qwen3.5-35B-A3B-FP8
    python training/cleanup/teacher.py drafts.jsonl corrected.jsonl --model meta-models/Muse-Glimmer-1.5-30B --reasoning low
    python training/cleanup/teacher.py --selftest

A request is {"id", "mode", "text"}, and with a "draft" (what our own model wrote, from eval.py --drafts) the teacher corrects that instead
of writing its own. It works on text, so a teacher that splits words differently from our model can do it. Modes: `clean` (a recognizer's transcript of public speech), `formal` and `prompt` (written
text to restyle), `ramble` (a typed request, retold as someone would dictate it) and `message` (a made-up message on a topic);
those two make the text a second pass restyles.
Every rewrite passes `reject` or is dropped: names, numbers and negations must survive and nothing may be added. Only public or
made-up text goes in, never the user's dictations.
"""

import argparse
import asyncio
import json
import re
from pathlib import Path

from noise import FUNCTION, bare
from score import ONES, TENS, TESTSET, report, words

RULES = "Output only the rewritten text, with no introduction, notes or quotation marks."
MODES = {
    "clean": "This is a raw transcript of someone speaking. Write down what they meant to say, in their own words. Remove um, uh and filler "
             "uses of like, you know and I mean. Remove stutters, repeated words and sentences they started and gave up on. When they "
             "correct themselves, keep only the final version. Fix punctuation and capital letters. Otherwise keep every word, in the same "
             "order: do not replace, add, shorten or summarize anything. If nothing needs fixing, repeat it unchanged. " + RULES,
    "formal": "Rewrite this message in a formal, professional tone. Use full sentences, with no contractions or slang. Keep every fact, "
              "name, number, date, condition and refusal, the speaker's point of view and the order. Add nothing: no greeting, no "
              "sign-off, no thanks, no reasons that are not there. A question stays a question and a request stays a request. " + RULES,
    "prompt": "Someone dictated this request to an AI assistant. Rewrite it so the assistant can follow it easily. Start with the goal in "
              "one sentence. If there are several separate requests, facts or limits, put each on its own line starting with \"- \". Keep "
              "every requirement, name and number, and everything they said not to do. Use their own words where you can. Never answer the "
              "request, never add requirements, suggestions or details they did not give. A question stays a question. Write it as the "
              "speaker would type it: never mention the speaker or the user. A single simple request stays one plain sentence with no "
              "list. " + RULES,
    "ramble": "Below is a typed request to an AI assistant. Retell it as a person would say it out loud in one go: first person, casual, "
              "two to six sentences, with two or three small made-up details or limits such as a number, a name, a deadline or something "
              "not to do. No lists, no headings, no filler words like um. " + RULES,
    "message": "Below is a sentence from the web. Take only its topic, and make up a short message someone might dictate to a colleague, "
               "friend or business about something like it. One to three casual sentences with contractions and everyday words, and where "
               "it fits a name, a number, a day or something that is not going to happen. No greeting line, no sign-off, no filler words "
               "like um. " + RULES,
}
CORRECT = (" You are given the original and a draft someone else wrote for it. If the draft already does all this, repeat it exactly. "
           "Otherwise repeat it with only what is wrong put right.")
TOLD = ("ramble", "message")  # made up by the teacher, so only their shape is checked
NEGATIONS = {"not", "never", "no", "without", "nothing", "nobody", "none", "cannot", "neither", "nor", "avoid", "refrain", "unable", "exclude", "leave", "skip"}
ADDED = re.compile(r"^(dear|hello|hi|here is|here's|sure|certainly)\b|\b(best regards|kind regards|sincerely|i hope this)\b", re.I)
CONTRACTION = re.compile(r"\b\w+('t|'re|'ll|'ve|'d|'m)\b|\b(it|that|there|what|he|she|let)'s\b|\b(gonna|wanna|gotta|yeah|kinda|guys|cuz)\b", re.I)


def negations(text: str) -> int:
    return sum(w in NEGATIONS or w.endswith("n't") for w in words(text))


def numbers(text: str) -> set[str]:
    return {w for w in words(text) if w[0].isdigit() or w in ONES[2:] or w in TENS[2:]}  # "one" and "zero" are ordinary words


def names(text: str) -> set[str]:
    """Words capitalized inside a sentence, and ones with odd capitals or digits such as iPhone and v2."""
    found = set()
    for sentence in re.split(r"(?<=[.!?:])\s+|\n", text):
        for i, w in enumerate(re.sub(r"^\s*([-*•]|\d+[.)])\s+", "", sentence).split()):
            b = w.strip(".,!?;:\"'()-*")
            if len(b) > 1 and not b.startswith("I'") and (any(c.isupper() for c in b[1:]) or (i and b[0].isupper())):
                found.add(bare(b).removesuffix("'s"))
    return found


def reject(mode: str, text: str, out: str) -> str | None:
    """Why this rewrite can't be trained on, or None."""
    said, wrote = words(text), words(out)
    if not wrote:
        return "empty"
    if ADDED.search(out) and not ADDED.search(text):
        return "greeting, sign-off or introduction"
    if mode in TOLD:
        return "list" if "\n" in out.strip() else "length" if not 6 <= len(wrote) <= 160 else None
    if re.search(r"\bthe (speaker|user)\b", out, re.I) and not re.search(r"\bthe (speaker|user)\b", text, re.I):
        return "talks about the speaker"
    if re.fullmatch(r"(?:[-*•]|\d+[.)]) .*", out.strip()):
        return "list of one"
    if missing := numbers(text) - numbers(out):
        return f"lost number {sorted(missing)[0]}"
    if added := numbers(out) - numbers(text):
        return f"added number {sorted(added)[0]}"
    squash = lambda t: re.sub(r"[^a-z0-9]", "", t.lower().replace("’", "'"))  # so Wi-Fi and C++ are found
    if missing := {n for n in names(text) if squash(n) not in squash(out)}:
        return f"lost name {sorted(missing)[0]}"
    if added := {n for n in names(out) if squash(n) not in squash(text)}:
        return f"added name {sorted(added)[0]}"
    if (negations(text) > 0) != (negations(out) > 0) or negations(out) < negations(text) - 1:
        return "negation"
    if mode == "clean":
        # Its own words, in its own order: what is left must be a subsequence of what was said.
        rest = iter(said)
        if not all(w in rest for w in wrote):
            return "changed or moved a word"
        return "dropped too much" if len(wrote) < 0.6 * len(said) else None
    if len(wrote) > 1.4 * len(said) + 6:
        return "too long"
    content = {w for w in said if w not in FUNCTION and len(w) > 3}
    if content and len(content & set(wrote)) < 0.6 * len(content):
        return "strayed from what was said"
    if mode == "formal" and (CONTRACTION.search(out) or "\n" in out.strip()):
        return "not formal"
    if mode == "prompt" and len(said) >= 25 and "\n" not in out.strip():
        return "one long line"
    if mode == "prompt" and out.rstrip().endswith("?") != text.rstrip().endswith("?") and "\n" not in out.strip():
        return "question changed"
    return None


def chat(r: dict, model: str, reasoning: str | None) -> dict:
    """The chat request for one row. A model that always reasons runs at its own default sampling."""
    system, user = MODES[r["mode"]], r["text"]
    if "draft" in r:
        system, user = system + CORRECT, f"<original>\n{r['text']}\n</original>\n<draft>\n{r['draft']}\n</draft>"
    how = ({"max_tokens": 3000, "extra_body": {"chat_template_kwargs": {"reasoning_effort": reasoning}}} if reasoning else
           {"max_tokens": 600, "temperature": 0.8 if r["mode"] in TOLD else 0, "extra_body": {"chat_template_kwargs": {"enable_thinking": False}}})
    return {"model": model, "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}], **how}


async def rewrite(requests: Path, out: Path, model: str, url: str, concurrency: int, reasoning: str | None):
    from openai import AsyncOpenAI

    client = AsyncOpenAI(base_url=url, api_key="EMPTY", timeout=600)
    done = {json.loads(line)["id"] for line in out.open()} if out.exists() else set()
    todo = iter([r for r in map(json.loads, requests.open()) if r["id"] not in done])
    kept, dropped = 0, {}

    async def worker(f):
        nonlocal kept
        for r in todo:  # workers share one iterator, so each request is sent once
            try:
                reply = await client.chat.completions.create(**chat(r, model, reasoning))
            except Exception as e:  # retried on the next run, since it leaves no line
                print("skipped", r["id"], type(e).__name__, flush=True)
                continue
            text = (reply.choices[0].message.content or "").strip()
            why = "cut off" if reply.choices[0].finish_reason == "length" else reject(r["mode"], r["text"], text)
            kept += why is None
            if why:
                key = r["mode"] + ": " + " ".join(why.split()[:2])
                dropped[key] = dropped.get(key, 0) + 1
            f.write(json.dumps({**r, "out": text, "why": why}, ensure_ascii=False) + "\n")

    with out.open("a") as f:
        await asyncio.gather(*(worker(f) for _ in range(concurrency)))
    print(f"{kept} kept, {sum(dropped.values())} dropped: {dict(sorted(dropped.items(), key=lambda x: -x[1]))}")


def own_score(out: Path, *how):
    """How good this model is at the job itself, on the made-up cases it has instructions for; the other kinds count as missing."""
    cases = [c for c in map(json.loads, TESTSET.open()) if c.get("style") != "casual" and not c.get("nearby") and not c.get("words")]
    asked = out.with_suffix(".asked.jsonl")
    asked.write_text("".join(json.dumps({"id": c["id"], "mode": c.get("style") or "clean", "text": c["input"]}) + "\n" for c in cases))
    asyncio.run(rewrite(asked, out, *how))
    report({r["id"]: {"output": r["out"]} for r in map(json.loads, out.open())})


def selftest():
    row = {"mode": "clean", "text": "um the the bus is late"}
    assert chat(row, "m", None)["messages"][1]["content"] == row["text"] and chat(row, "m", None)["temperature"] == 0
    fix = chat({**row, "draft": "The the bus is late."}, "m", "low")
    assert "The the bus" in fix["messages"][1]["content"] and fix["messages"][0]["content"].endswith(CORRECT) and "temperature" not in fix
    formal = "yeah we can't move the 3 boxes to Oslo before Friday"
    assert reject("formal", formal, "We cannot move the three boxes to Oslo before Friday.") is None
    assert reject("formal", formal, "We can move the three boxes to Oslo before Friday.") == "negation"
    assert reject("formal", formal, "The speaker cannot move the three boxes to Oslo before Friday.") == "talks about the speaker"
    assert reject("prompt", formal, "- We can't move the three boxes to Oslo before Friday.") == "list of one"
    assert reject("formal", formal, "We cannot move the boxes to Oslo before Friday.") == "lost number three"
    assert reject("formal", formal, "We cannot move the three boxes before Friday.") == "lost name oslo"
    assert reject("formal", formal, "We cannot move the three boxes to Oslo before Friday, Anna.") == "added name anna"
    assert reject("formal", formal, "Dear team, we cannot move the three boxes to Oslo before Friday.").startswith("greeting")
    assert reject("formal", formal, "We can't move the three boxes to Oslo before Friday.") == "not formal"
    speech = "so I was I was going to the the shop closes at six"
    assert reject("clean", speech, "The shop closes at six.") == "dropped too much"
    assert reject("clean", speech + " and we need bread and milk for the morning", "The shop closes at six and we need bread and milk for the morning.") is None
    assert reject("clean", "we need bread", "We need some bread.") == "changed or moved a word"
    ask = "fix the login page and add a test and don't touch the header"
    assert reject("prompt", ask, "Fix the login page.\n- Add a test\n- Don't touch the header") is None
    assert reject("prompt", ask, "Fix the login page.\n- Add a test") == "negation"
    assert reject("prompt", "what's the difference between a will and a trust?", "Explain the difference between a will and a trust.") == "question changed"
    assert reject("prompt", ask, "Fix the login page and make sure the form validates input, shows clear errors and works well on "
                  "mobile.\n- Add a test\n- Don't touch the header") == "too long"
    print("teacher ok")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("requests", nargs="?", type=Path)
    p.add_argument("out", nargs="?", type=Path)
    p.add_argument("--model")
    p.add_argument("--url", default="http://127.0.0.1:8000/v1")
    p.add_argument("--concurrency", type=int, default=256)
    p.add_argument("--testset", type=Path, metavar="OUT", help="answer the made-up test set instead, and score it")
    p.add_argument("--reasoning", help="for a model that always reasons: how much, e.g. low")
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args()
    how = (a.model, a.url, a.concurrency, a.reasoning)
    selftest() if a.selftest else own_score(a.testset, *how) if a.testset else asyncio.run(rewrite(a.requests, a.out, *how))
