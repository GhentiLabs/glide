"""Runs cleanup checkpoints on the made-up test set in batches and scores them, to pick which model ships.

    python training/cleanup/eval.py qwen-sft qwen2b-sft          # writes <checkpoint>/testset.jsonl and prints score.py's table

Quality only: speed is measured on the Mac, from the converted model (coreml/run_testset.py).
"""

import argparse
import json
from pathlib import Path

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

from common import render
from score import TESTSET, report

p = argparse.ArgumentParser()
p.add_argument("checkpoints", nargs="+")
p.add_argument("--bs", type=int, default=64)
p.add_argument("--limit", type=int, help="the first few cases only, for a smoke test; prints no score")
a = p.parse_args()

cases = [json.loads(line) for line in TESTSET.read_text().splitlines()][: a.limit]
dev = "cuda" if torch.cuda.is_available() else "mps" if torch.backends.mps.is_available() else "cpu"
for ckpt in a.checkpoints:
    tok = AutoTokenizer.from_pretrained(ckpt, padding_side="left")
    model = AutoModelForCausalLM.from_pretrained(ckpt, dtype=torch.bfloat16).to(dev).eval()
    rows = []
    for i in range(0, len(cases), a.bs):
        part = cases[i:i + a.bs]
        batch = tok([render(tok, c["input"], c.get("style"), c.get("nearby"), c.get("words")) for c in part], return_tensors="pt", padding=True).to(dev)
        with torch.no_grad():
            out = model.generate(**batch, max_new_tokens=256, do_sample=False)
        texts = tok.batch_decode(out[:, batch.input_ids.shape[1]:], skip_special_tokens=True)
        rows += [{"id": c["id"], "output": t.strip()} for c, t in zip(part, texts)]
    name = Path(ckpt) / "testset.jsonl" if Path(ckpt).is_dir() else Path(ckpt.replace("/", "-") + "-testset.jsonl")
    name.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    print(f"\n{ckpt} -> {name}")
    if not a.limit:
        report({r["id"]: r for r in rows})
