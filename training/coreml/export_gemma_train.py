"""Generate weight maps and Core ML graphs with rank-8 LoRA slots for the pinned Gemma exports.

python training/coreml/export_gemma_train.py <full> <compact> Packages/GlideKit/Tests/CleanerTests/Training/Gemma
Only the graph and offsets ship in the app. The frozen tensors stay in the downloaded packages.
"""
import hashlib
import json
import re
import struct
import sys
from copy import deepcopy
from pathlib import Path

from coremltools.proto import Model_pb2

RANK = 8
TARGETS = ("q_proj", "o_proj", "down_proj")


def shape(t):
    return [d.constant.size for d in t.tensorType.dimensions]


def inspect(root, part):
    folder = root / f"{part}.mlpackage/Data/com.apple.CoreML"
    raw = (folder / "model.mlmodel").read_bytes()
    model = Model_pb2.Model.FromString(raw)
    fn = model.mlProgram.functions["main"]
    ops = fn.block_specializations[fn.opset].operations
    path = folder / "weights/weight.bin"
    weights, gains = {}, []
    with path.open("rb") as f:
        def offset(value):
            f.seek(value.blobFileValue.offset)
            magic, _, length, data = struct.unpack("<IIQQ", f.read(24))
            assert magic == 0xDEADBEEF and data + length <= path.stat().st_size
            return data

        for op in ops:
            name = op.outputs[0].name.removesuffix("_promoted_to_fp16")
            if not name.startswith(("layers_", "parts_", "gain")):
                continue
            if op.type == "const":
                value = op.attributes["val"]
                if name.endswith("_gain"):
                    gains.append(struct.unpack("<e", value.immediateValue.tensor.bytes.values)[0])
                elif value.HasField("blobFileValue"):
                    weights[name] = dict(shape=shape(value.type), data=offset(value))
            elif op.type == "constexpr_lut_to_dense":
                get = lambda key: op.inputs[key].arguments[0].value
                rows, cols = shape(op.outputs[0].type)
                assert shape(get("lut").type) == [rows // 16, 1, 256, 1]
                weights[name] = dict(shape=[rows, cols], data=offset(get("indices")), lut=offset(get("lut")))
    # Core ML coalesces identical norm weights across layers. Map each use, not just each definition.
    if part == "body6":
        uses = [o.inputs["y"].arguments[0].name for o in ops if o.type == "mul" and "_q_norm_" in o.inputs["y"].arguments[0].name]
        assert len(uses) == 5
        for i, name in enumerate(uses):
            weights[f"layers_{i}_q_norm"] = weights[name.removesuffix("_promoted_to_fp16")]
        assert len(weights) == 65
    return model, dict(digest=hashlib.sha256(raw).hexdigest(), size=path.stat().st_size, weights=weights, gains=gains)


def add_slots(model, body):
    fn = model.mlProgram.functions["main"]
    ops = fn.block_specializations[fn.opset].operations
    prototype = next(o for o in ops if o.type == "const" and o.attributes["val"].HasField("blobFileValue"))
    cursor = body["size"]
    slots = []

    def named(op, name):
        op.outputs[0].name = name
        op.attributes["name"].immediateValue.tensor.strings.values[0] = name
        return op

    def linear(base, x, name, rows, cols):
        nonlocal cursor
        weight = named(deepcopy(prototype), name + "_weight")
        value = weight.attributes["val"]
        tensor = value.type.tensorType
        tensor.rank = 2
        del tensor.dimensions[:]
        for n in (rows, cols):
            tensor.dimensions.add().constant.size = n
        weight.outputs[0].type.CopyFrom(value.type)
        assert cursor % 64 == 0
        value.blobFileValue.offset = cursor
        cursor += 64 + rows * cols * 2
        op = named(deepcopy(base), name)
        del op.inputs["bias"]
        op.inputs["weight"].arguments[0].name = name + "_weight"
        op.inputs["x"].arguments[0].name = x
        op.outputs[0].type.tensorType.dimensions[1].constant.size = rows
        return [weight, op]

    updated = []
    for op in ops:
        updated.append(op)
        if op.type != "linear":
            continue
        key = op.inputs["weight"].arguments[0].name.removesuffix("_promoted_to_fp16")
        if not re.fullmatch(r"layers_[0-4]_(" + "|".join(TARGETS) + ")", key):
            continue
        slots.append(key)
        rows, cols = body["weights"][key]["shape"]
        original = op.outputs[0].name
        named(op, original + "_base")
        updated.extend(linear(op, op.inputs["x"].arguments[0].name, key + "_a", RANK, cols))
        updated.extend(linear(op, key + "_a", key + "_b", rows, RANK))
        add = named(deepcopy(op), original)
        add.type = "add"
        add.inputs.clear()
        add.inputs["x"].arguments.add().name = original + "_base"
        add.inputs["y"].arguments.add().name = key + "_b"
        updated.append(add)
    assert slots == [f"layers_{i}_{name}" for i in range(5) for name in TARGETS]
    del ops[:]
    ops.extend(updated)
    return slots


def export(root, dest, variant):
    model, body = inspect(root, "body6")
    heads = [inspect(root, f"head{i}")[1] for i in range(2)]
    assert len(body["gains"]) == 5 and all(len(h["weights"]) == 9 for h in heads)
    slots = add_slots(model, body)
    manifest = dict(rank=RANK, slots=slots, body=body, heads=heads)
    (dest / f"{variant}.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    (dest / f"{variant}.graph").write_bytes(model.SerializeToString(deterministic=True))


if __name__ == "__main__":
    full, compact, dest = map(Path, sys.argv[1:])
    dest.mkdir(exist_ok=True, parents=True)
    export(full, dest, "full")
    export(compact, dest, "compact")
