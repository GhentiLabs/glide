"""Runs the made-up test set through converted packages on the Neural Engine, laid out as the app keeps them, and scores it.

    python training/coreml/run_testset.py <package_dir> <outputs.jsonl> [--limit N]

package_dir holds body0, body1, ... and head (.mlpackage), embed.bin and the tokenizer. The default is the app's own folder,
opened read only: packages are compiled into a temporary folder unless a `compiled` folder is already there.
"""

import argparse
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import coremltools as ct
import numpy as np
from transformers import AutoTokenizer

sys.path[:0] = [str(Path(__file__).parent), str(Path(__file__).parent.parent / "cleanup")]
import breakset
from common import user_turn
from harness import Runner
from score import CHALLENGE, TESTSET, challenge_report, report

APP = Path.home() / "Library/Application Support/Glide/Models/glide-cleanup-coreml"


class Engine:
    def __init__(self, folder: Path, K=16, MAX=512):
        self.tmp = tempfile.TemporaryDirectory()
        self.tok = AutoTokenizer.from_pretrained(folder)
        n = len(list(folder.glob("body*.mlpackage")))
        t0 = time.time()
        self.bodies = [ct.models.CompiledMLModel(self.compiled(folder, f"body{i}"), compute_units=ct.ComputeUnit.CPU_AND_NE) for i in range(n)]
        self.head = ct.models.CompiledMLModel(self.compiled(folder, "head"), compute_units=ct.ComputeUnit.CPU_AND_GPU)
        rows = np.memmap(folder / "embed.bin", np.float16, "r")
        self.embed = rows.reshape(248_320, -1)
        self.states = [b.make_state() for b in self.bodies]
        names = [[s.name for s in ct.utils.load_spec(str(folder / f"body{i}.mlpackage")).description.state] for i in range(n)]
        # A rejected guess has already moved the linear-attention state; attention keys and values are simply overwritten.
        linear = [[s for s in part if s.startswith(("conv", "rec"))] for part in names]
        self.time = {}
        self.runner = Runner(self.step, lambda: self.save(linear), self.load, K, MAX)
        self.runner.cache_prefix(self.tok, lambda: self.save(names), self.load)
        print(f"{n} bodies, width {self.embed.shape[1]}, loaded in {time.time() - t0:.0f} s, shared prompt {self.runner.prefix} tokens")

    def compiled(self, folder, name):
        if (folder / f"compiled/{name}.mlmodelc").exists():
            return str(folder / f"compiled/{name}.mlmodelc")
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(folder / f"{name}.mlpackage"), self.tmp.name], check=True, capture_output=True)
        return f"{self.tmp.name}/{name}.mlmodelc"

    def save(self, names):
        return [{n: s.read_state(n).copy() for n in part} for s, part in zip(self.states, names)]

    def load(self, saved):
        for state, part in zip(self.states, saved):
            for n, v in part.items():
                state.write_state(n, v)

    def step(self, ids, cos, sin, mask, write, active, pick):
        names = ("cos", "sin", "mask", "write", "active", "pick")
        fixed = {n: t.numpy().astype(np.float16) for n, t in zip(names, (cos, sin, mask, write, active, pick))}
        h = self.embed[ids]
        for i, (body, state) in enumerate(zip(self.bodies, self.states)):
            t = time.time()
            h = body.predict({"x": h, **fixed}, state)["h"]
            self.time.setdefault(f"body{i}", []).append(time.time() - t)
        t = time.time()
        out = self.head.predict({"h": h})["next"][0].tolist()
        self.time.setdefault("head", []).append(time.time() - t)
        return out


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("folder", nargs="?", type=Path, default=APP)
    p.add_argument("outputs", type=Path)
    p.add_argument("--limit", type=int, help="every Nth case only, about this many, for a quick look")
    suite = p.add_mutually_exclusive_group()
    suite.add_argument("--break-set", dest="suite", action="store_const", const=(breakset.BREAKSET, breakset.report))
    suite.add_argument("--challenge", dest="suite", action="store_const", const=(CHALLENGE, challenge_report))
    p.set_defaults(suite=(TESTSET, report))
    a = p.parse_args()
    engine = Engine(a.folder)
    path, summarize = a.suite
    cases = [json.loads(line) for line in path.read_text().splitlines()]
    cases = cases[:: max(1, len(cases) // a.limit)] if a.limit else cases
    rows = []
    for c in cases:
        t = time.time()
        out = engine.runner.clean(engine.tok, c["input"], turn=user_turn(c["input"], c.get("style"), c.get("nearby"), c.get("words")))
        rows.append({"id": c["id"], "output": out, "sec": round(time.time() - t, 4)})
    a.outputs.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    print("per call: " + ", ".join(f"{k} {np.median(v) * 1000:.1f} ms" for k, v in engine.time.items()))
    if not a.limit:
        summarize({r["id"]: r for r in rows})
