"""Converts a cleanup model to the folder the app downloads: 8-bit bodies for the Neural Engine with their LoRA slots in fp16,
the fp16 head, the embedding and the tokenizer.

    python convert.py <hf_model_dir> <out_dir> [--parts 2] [--max 512] [--bits 8]

body0, body1, ... .mlpackage hold the layers in order with their state (the Neural Engine takes at most 12 of the 0.8B's a
model), head.mlpackage turns hidden states into the greedy next token, and embed.bin is the embedding's fp16 rows, which the
app reads itself. Then run export_train.py on the folder for the nightly trainer.
"""

import argparse
import functools
import shutil
from pathlib import Path

import coremltools as ct
import coremltools.models.utils as ct_utils
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from safetensors import safe_open

from qwen35 import Qwen35, inputs_for


class Head(nn.Module):
    """Greedy next token, in vocabulary slices of at most 16384 rows, the Neural Engine's limit."""

    def __init__(self, embed: torch.Tensor, rows: int = 15520):
        super().__init__()
        self.rows = rows
        self.parts = nn.ParameterList([nn.Parameter(p, requires_grad=False) for p in embed.split(rows)])

    def forward(self, h):
        best, where = [], []
        for p in self.parts:
            v, i = F.linear(h, p).max(-1)
            best.append(v)
            where.append(i)
        best, where = torch.stack(best, -1), torch.stack(where, -1)                     # [K, parts]
        part = best.argmax(-1, keepdim=True)
        return (where.gather(-1, part).squeeze(-1) + part.squeeze(-1) * self.rows).to(torch.int32).unsqueeze(0)


def pipeline():
    """The default passes without const_deduplication, which would merge the all-zero LoRA B slots into one blob. A fresh
    one per conversion: a conversion changes the pipeline it is given (the next one lost its fp16 casts)."""
    p = ct.PassPipeline.DEFAULT
    p.remove_passes(["common::const_deduplication"])
    return p


def save(ml, out, bits, lora=()):
    consts = [op for f in ml._mil_program.functions.values() for op in f.operations if op.op_type == "const"]
    # Only weights read by linear ops: 8-bit embeddings, convs and gains broke greedy output (it never stopped).
    skip = set(lora) | {op.name for op in consts if {c.op_type for c in op.outputs[0].child_ops} != {"linear"}}
    if bits == 8:
        cfg = ct.optimize.coreml.OptimizationConfig(
            global_config=ct.optimize.coreml.OpLinearQuantizerConfig(mode="linear_symmetric", granularity="per_channel"),
            op_name_configs={n: None for n in skip})
        # Quantizing converts the program again with the default passes; give that conversion ours instead.
        convert_again = ct_utils._mil_convert
        ct_utils._mil_convert = lambda *a, **k: convert_again(*a, pass_pipeline=pipeline(), **k)
        try:
            ml = ct.optimize.coreml.linear_quantize_weights(ml, cfg)
        finally:
            ct_utils._mil_convert = convert_again
    ml.save(out)


def convert(model_dir, out, parts=2, MAX=512, bits=8, K=16):
    out.mkdir(parents=True, exist_ok=True)
    names = ["x", "cos", "sin", "mask", "write", "active", "pick"]
    n_lora, n_layers = 0, len(Qwen35(model_dir, K, MAX, only=range(0)).layers)
    for part in range(parts):
        start, stop = n_layers * part // parts, n_layers * (part + 1) // parts
        m = Qwen35(model_dir, K, MAX, only=range(start, stop)).eval()
        ex = (torch.zeros(K, m.width), *inputs_for(list(range(K)), K, K, MAX))
        inputs = [ct.TensorType(name=n, shape=t.shape, dtype=np.float16) for n, t in zip(names, ex)]
        m.forward = functools.partial(m.body, start=start, stop=stop)
        with torch.no_grad():
            traced = torch.jit.trace(m, ex)
        states = [ct.StateType(wrapped_type=ct.TensorType(shape=getattr(m, n).shape, dtype=np.float16), name=n)
                  for n in m.states_in(start, stop)]
        ml = ct.convert(traced, inputs=inputs, states=states, outputs=[ct.TensorType(name="h", dtype=np.float16)],
                        minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16,
                        pass_pipeline=pipeline(), skip_model_load=True)
        lora = [op.name for f in ml._mil_program.functions.values() for op in f.operations if op.op_type == "const" and "lora" in op.name]
        n_lora += len(lora)
        save(ml, str(out / f"body{part}.mlpackage"), bits, lora)
        print(f"body{part}: layers {start}-{stop - 1}", flush=True)
        del m, traced, ml

    with safe_open(str(Path(model_dir) / "model.safetensors"), "pt") as f:
        embed = f.get_tensor(next(k for k in f.keys() if k.endswith("embed_tokens.weight"))).float()
    embed.numpy().astype(np.float16).tofile(out / "embed.bin")
    head = Head(embed).eval()
    with torch.no_grad():
        traced = torch.jit.trace(head, (torch.zeros(K, embed.shape[1]),))
    ml = ct.convert(traced, inputs=[ct.TensorType(name="h", shape=(K, embed.shape[1]), dtype=np.float16)],
                    outputs=[ct.TensorType(name="next", dtype=np.int32)], minimum_deployment_target=ct.target.macOS15,
                    compute_precision=ct.precision.FLOAT16, skip_model_load=True)
    ml.save(str(out / "head.mlpackage"))  # fp16: 8-bit made the head slower on the GPU
    for name in ("chat_template.jinja", "tokenizer.json", "tokenizer_config.json"):
        shutil.copy(Path(model_dir) / name, out / name)
    print(f"saved {out}: {parts} bodies, head and embedding, {n_lora} LoRA consts left in fp16")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("model_dir", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--parts", type=int, default=2)
    p.add_argument("--max", type=int, default=512)
    p.add_argument("--bits", type=int, choices=(8, 16), default=8)
    a = p.parse_args()
    convert(a.model_dir, a.out, a.parts, a.max, a.bits)
