"""Compare Gemma 4 E2B 4-bit cleanup on Apple silicon using the same synthetic inputs.

    python training/cleanup/gemma_bench.py <local mlx-community/gemma-4-e2b-it-4bit snapshot>

Tested with mlx-lm 0.32.2 and MLX 0.32.4. Reports warm generation in milliseconds on every
ninth test case. MLX counts its own allocations, while macOS RSS also counts resident file pages.
The mapped mode expects the single-file affine checkpoint with BF16 scales and biases.
"""

import argparse
import copy
import json
import math
import os
import resource
import statistics
import time
from multiprocessing import get_context
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_lm import load, stream_generate
from mlx_lm.models.cache import make_prompt_cache

from common import SYSTEM, user_turn
from score import TESTSET

# The same eight examples as the original Gemma evaluation.
EXAMPLES = [
    ("um so the plumber is coming on friday i think", "So the plumber is coming on Friday, I think."),
    ("book the table for six no sorry seven people", "Book the table for seven people."),
    ("can you tell me how long the drive is", "Can you tell me how long the drive is?"),
    ("we could we could ask we could ask Lena to bring the ladder", "We could ask Lena to bring the ladder."),
    ("the locker combination is nine two two oh five", "The locker combination is 92205."),
    ("she said it was fine and i believe her", "She said it was fine and I believe her."),
    ("write a short note to the landlord about the heating", "Write a short note to the landlord about the heating."),
    ("send the forms to the sch to the school by noon", "Send the forms to the school by noon."),
]


def map_embeddings(model, folder):
    """Fetch only the requested rows of Gemma's per-layer embeddings from the local checkpoint."""
    text = model.language_model.model
    table = text.embed_tokens_per_layer
    file = folder / "model.safetensors"
    with file.open("rb") as f:
        size = int.from_bytes(f.read(8), "little")
        if not 0 < size <= 100_000_000:
            raise ValueError("Invalid safetensors header size")
        header = json.loads(f.read(size))

    def mapped(name, dtype, storage):
        spec = header[f"language_model.model.embed_tokens_per_layer.{name}"]
        start, end = spec["data_offsets"]
        shape = table[name].shape
        if (spec["dtype"] != dtype or tuple(spec["shape"]) != shape or start < 0
                or end - start != math.prod(shape) * np.dtype(storage).itemsize):
            raise ValueError(f"Unexpected embedding layout for {name}")
        return np.memmap(file, dtype=storage, mode="r", offset=8 + size + start, shape=shape)

    weight = mapped("weight", "U32", np.uint32)
    scales = mapped("scales", "BF16", np.uint16)
    biases = mapped("biases", "BF16", np.uint16)
    bits, group, mode = table.bits, table.group_size, table.mode

    def lookup(tokens):
        ids = np.asarray(tokens)
        return mx.dequantize(mx.array(weight[ids]), mx.array(scales[ids]).view(mx.bfloat16),
                             mx.array(biases[ids]).view(mx.bfloat16), bits=bits, group_size=group, mode=mode)

    text.embed_tokens_per_layer = lookup


def benchmark(folder, mode):
    model, tok = load(folder, lazy=True)
    if mode == "mapped":
        map_embeddings(model, folder)
    mx.eval(model.parameters())
    messages = [{"role": "system", "content": SYSTEM}]
    for question, answer in EXAMPLES:
        messages.extend([{"role": "user", "content": question}, {"role": "assistant", "content": answer}])

    def tokens(text):
        return tok.apply_chat_template(messages + [{"role": "user", "content": text}],
                                       add_generation_prompt=True, enable_thinking=False, return_dict=False)

    prefix, cache = [], None
    if mode != "standard":
        prefix = os.path.commonprefix([tokens("a"), tokens("b")])
        cache = make_prompt_cache(model)
        model(mx.array([prefix]), cache=cache)
        mx.eval([c.state for c in cache])
    startup = mx.get_peak_memory()
    mx.reset_peak_memory()
    cases = [json.loads(line) for line in TESTSET.read_text().splitlines()][::9]
    times, first, outputs = [], [], {}
    for c in [cases[-1], *cases]:  # one warm-up
        prompt = tokens(user_turn(c["input"], c.get("style"), c.get("nearby"), c.get("words")))
        assert prompt[:len(prefix)] == prefix
        limit = 2 * len(tok.encode(c["input"])) + 50
        start = time.perf_counter()
        # Each dictation must start from the fixed prefix without any previous dictation's tokens.
        stream = stream_generate(model, tok, prompt[len(prefix):], prompt_cache=copy.deepcopy(cache), max_tokens=limit)
        response = next(stream)
        first.append(time.perf_counter() - start)
        outputs[c["id"]] = (response.text + "".join(part.text for part in stream)).strip()
        mx.synchronize()
        times.append(time.perf_counter() - start)
    if cache:
        assert all(c.offset == len(prefix) for c in cache)
    print(mode, f"shared tokens {len(prefix)}, median {statistics.median(times[1:])*1000:.1f} ms, "
          f"first token {statistics.median(first[1:])*1000:.1f} ms, "
          f"peak MLX startup {startup/1e9:.3f} GB, inference {mx.get_peak_memory()/1e9:.3f} GB, "
          f"peak RSS {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss/1e9:.3f} GB", flush=True)
    return outputs


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    folder = parser.parse_args().folder
    # Use separate processes so peak memory includes startup and never includes another model.
    with get_context("spawn").Pool(1, maxtasksperchild=1) as worker:
        standard, cached, mapped = worker.starmap(benchmark, [(folder, mode) for mode in ("standard", "cached", "mapped")])
    assert standard.keys() == cached.keys() == mapped.keys()
    changed = {k: (standard[k], cached[k]) for k in standard if standard[k] != cached[k]}
    print(f"Prefix cache changes among {len(standard)} examples", changed)
    assert mapped == cached, [k for k in cached if mapped[k] != cached[k]]
