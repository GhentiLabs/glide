"""Fit a local Gemma 4 E2B adapter on harden.py's JSONL pairs with mlx-lm 0.32.2."""
import argparse
import json
from pathlib import Path

import mlx.core as mx
import mlx.optimizers as optim
import numpy as np
from mlx_lm import load
from mlx_lm.tuner.trainer import TrainingArgs, train
from mlx_lm.tuner.utils import linear_to_lora_layers, load_adapters

from common import SYSTEM, user_turn


def encode(tok, row):
    text = user_turn(row["input"], row["style"], row["nearby"], row["words"])
    messages = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": text}]
    prompt = tok.apply_chat_template(messages, add_generation_prompt=True, enable_thinking=False, return_dict=False)
    messages.append({"role": "assistant", "content": row["target"]})
    tokens = tok.apply_chat_template(messages, enable_thinking=False, return_dict=False)
    assert tokens[:len(prompt)] == prompt and len(tokens) > len(prompt)
    return tokens, len(prompt)


def main(a):
    np.random.seed(42)
    mx.random.seed(42)
    mx.set_cache_limit(512 * 1024**2)
    model, tok = load(a.model)
    model.freeze()
    lora = dict(rank=8, scale=2.0, dropout=0.0, keys=["self_attn.q_proj", "self_attn.o_proj", "mlp.down_proj"])
    config = dict(num_layers=16, lora_parameters=lora)
    if a.start:
        if json.loads((a.start / "adapter_config.json").read_text()) != config:
            raise ValueError("Expected an adapter from the same Gemma training recipe")
        load_adapters(model, a.start)
    else:
        linear_to_lora_layers(model, 16, lora)
    assert model.trainable_parameters()

    def dataset(name, size):
        rows = []
        with (a.data / f"{name}.jsonl").open() as f:
            for line in f:
                pair = encode(tok, json.loads(line))
                if len(pair[0]) <= 256:  # Never train on an answer cut off by the batch limit.
                    rows.append(pair)
                if len(rows) == size:
                    return rows
        raise ValueError(f"Only {len(rows)} usable rows in {name}")

    pairs = dataset("train", a.steps * 4)
    valid = dataset("test", 32)
    a.out.mkdir(parents=True, exist_ok=False)
    (a.out / "adapter_config.json").write_text(json.dumps(config))
    print(f"Training on {len(pairs)} pairs, {len(valid)} validation pairs")
    args = TrainingArgs(batch_size=4, iters=a.steps, steps_per_report=10, steps_per_eval=100,
                        steps_per_save=100, val_batches=8, max_seq_length=256,
                        adapter_file=str(a.out / "adapters.safetensors"))
    train(model, optim.Adam(learning_rate=5e-5), pairs, valid, args)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("model", type=Path)
    p.add_argument("data", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--steps", type=int, default=500)
    p.add_argument("--start", type=Path, help="initialize from a previous adapter with a fresh optimizer")
    main(p.parse_args())
