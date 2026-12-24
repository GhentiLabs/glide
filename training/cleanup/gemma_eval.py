"""Score a local MLX Gemma model with or without a Glide adapter. Uses synthetic prompts only."""
import argparse
import json
from pathlib import Path

import mlx.core as mx
from mlx_lm import load
from mlx_lm.generate import batch_generate

import breakset
import score
from common import SYSTEM, user_turn


def main(a):
    mx.set_cache_limit(512 * 1024**2)
    model, tok = load(a.model, adapter_path=a.adapter)
    a.out.mkdir(parents=True, exist_ok=False)
    for path, report in [(score.CHALLENGE, score.challenge_report),
                         (score.TESTSET, score.report), (breakset.BREAKSET, breakset.report)]:
        cases = [json.loads(line) for line in path.read_text().splitlines()]
        prompts, limits = [], []
        for c in cases:
            text = user_turn(c["input"], c.get("style"), c.get("nearby"), c.get("words"))
            messages = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": text}]
            prompts.append(tok.apply_chat_template(messages, add_generation_prompt=True, enable_thinking=False, return_dict=False))
            limits.append(2 * len(tok.encode(c["input"])) + 50)
        result = batch_generate(model, tok, prompts, max_tokens=limits, prefill_batch_size=4, completion_batch_size=12)
        outputs = {c["id"]: {"id": c["id"], "output": y.strip()} for c, y in zip(cases, result.texts, strict=True)}
        assert len(outputs) == len(cases)
        (a.out / path.name).write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in outputs.values()))
        report(outputs)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("model", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--adapter", type=Path)
    main(p.parse_args())
