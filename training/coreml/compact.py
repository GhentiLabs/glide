"""Pack Tern E2B's Core ML linear weights into grouped 8-bit palettes, one tensor at a time.

    python training/coreml/compact.py <fp16 model folder> <new folder>

Requires coremltools 9.0. The packed embedding tables and tokenizer stay unchanged.
"""
import argparse
import shutil
from pathlib import Path

import numpy as np
from coremltools.libmilstoragepython import _BlobStorageReader, _BlobStorageWriter
from coremltools.proto import MIL_pb2, Model_pb2


def palette(weight):
    if weight.ndim != 2 or weight.shape[0] % 16:
        raise ValueError(f"Expected complete groups of 16 output channels, got {weight.shape}")
    groups = weight.shape[0] // 16
    codes = np.empty(weight.shape, np.uint8)
    table = np.empty((groups, 1, 256, 1), np.float16)
    for i, block in enumerate(weight.reshape(groups, -1)):
        w = block.astype(np.float32)
        peak = max(np.max(np.abs(w)), 1e-7)
        # Spend more codes on the small weights. Reconstruct each bin at its mean.
        index = (np.rint(np.sqrt(np.abs(w) / peak) * 127) * np.sign(w) + 127).astype(np.uint8)
        count = np.bincount(index, minlength=256)
        table[i, 0, :, 0] = np.bincount(index, weights=w, minlength=256) / np.maximum(count, 1)
        codes[16*i:16*i+16] = index.reshape(16, -1)
    return codes, table


def pack(source, dest):
    dest.mkdir()
    shutil.copyfile(source / "Manifest.json", dest / "Manifest.json")
    source, dest = (p / "Data/com.apple.CoreML" for p in (source, dest))
    (dest / "weights").mkdir(parents=True)
    model = Model_pb2.Model()
    model.ParseFromString((source / "model.mlmodel").read_bytes())
    reader = _BlobStorageReader(str(source / "weights/weight.bin"))
    writer = _BlobStorageWriter(str(dest / "weights/weight.bin"))
    fn = model.mlProgram.functions["main"]
    ops = fn.block_specializations[fn.opset].operations
    linear = {op.inputs["weight"].arguments[0].name for op in ops if op.type == "linear"}
    if not linear:
        raise ValueError(f"No linear weights in {source}")
    for op in ops:
        if op.type != "const" or not op.attributes["val"].HasField("blobFileValue"):
            continue
        val = op.attributes["val"]
        if val.type.tensorType.dataType != MIL_pb2.FLOAT16:
            raise ValueError("Expected the original fp16 export")
        data = reader.read_fp16_data(val.blobFileValue.offset)
        name = op.outputs[0].name
        if name not in linear:
            val.blobFileValue.offset = writer.write_fp16_data(data)
            continue
        shape = tuple(d.constant.size for d in val.type.tensorType.dimensions)
        codes, table = palette(data.view(np.float16).reshape(shape))
        op.type = "constexpr_lut_to_dense"
        indices = op.inputs["indices"].arguments.add().value
        indices.CopyFrom(val)
        indices.type.tensorType.dataType = MIL_pb2.UINT8
        indices.blobFileValue.offset = writer.write_uint8_data(codes.reshape(-1))
        lut = op.inputs["lut"].arguments.add().value
        lut.CopyFrom(val)
        tensor = lut.type.tensorType
        tensor.rank = table.ndim
        del tensor.dimensions[:]
        for size in table.shape:
            tensor.dimensions.add().constant.size = size
        lut.blobFileValue.offset = writer.write_fp16_data(table.view(np.uint16).reshape(-1))
        del op.attributes["val"]
        linear.remove(name)
    if linear:
        raise ValueError(f"Missing linear constants: {linear}")
    del writer
    (dest / "model.mlmodel").write_bytes(model.SerializeToString())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("dest", type=Path)
    args = parser.parse_args()
    test = np.array([-2, -1, 0, 1, 2], np.float16) * np.repeat([1, 4], 16)[:, None]
    indices, lut = palette(test)
    assert np.array_equal(lut[np.arange(32)[:, None] // 16, 0, indices, 0], test)
    args.dest.mkdir(parents=True, exist_ok=False)
    for name in ("tokens.bin", "layers.bin", "tokenizer.json", "tokenizer_config.json"):
        shutil.copyfile(args.source / name, args.dest / name)
    for name in ("project", *(f"body{i}" for i in range(7)), "head0", "head1"):
        pack(args.source / f"{name}.mlpackage", args.dest / f"{name}.mlpackage")
