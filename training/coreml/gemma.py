"""Export the 4-bit MLX Gemma 4 E2B text model and a Glide adapter for Core ML.
Run one part per process to bound peak conversion RAM. Input tables stay packed on disk.
"""
import argparse
import json
import math
import shutil
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from safetensors import safe_open
from safetensors.torch import load_file
from torch import nn
from torch.nn import functional as F

K, MAX, WIDTH, AUX = 16, 512, 1536, 256


def dense(packed, scales, bias):
    values = np.empty((*packed.shape, 8), dtype=np.uint8)
    for i in range(8):
        values[..., i] = (packed >> (4*i)) & 15
    x = torch.from_numpy(values).reshape(*scales.shape, 64).float()
    return x.mul_(scales[..., None]).add_(bias[..., None]).flatten(1)


class Weights:
    def __init__(self, folder, adapter):
        assert json.loads((folder / "config.json").read_text())["quantization"] == dict(bits=4, group_size=64, mode="affine")
        self.file = safe_open(folder / "model.safetensors", framework="pt")
        self.delta = load_file(adapter / "adapters.safetensors")
        self.scale = json.loads((adapter / "adapter_config.json").read_text())["lora_parameters"]["scale"]
        assert len(self.delta) == 96

    def get(self, name, rows=slice(None)):
        return self.file.get_slice("language_model.model." + name)[rows]

    def matrix(self, name, rows=slice(None)):
        w = dense(self.get(name+".weight", rows).numpy(), self.get(name+".scales", rows).float(),
                  self.get(name+".biases", rows).float())
        key = "language_model.model." + name
        if key + ".lora_a" in self.delta:
            w.addmm_(self.delta[key+".lora_b"].T, self.delta[key+".lora_a"].T, alpha=self.scale)
        return nn.Parameter(w.half(), requires_grad=False)

    def tables(self, out):
        for name, file in [("embed_tokens", "tokens.bin"), ("embed_tokens_per_layer", "layers.bin")]:
            with (out / file).open("wb") as f:
                for start in range(0, 262144, 2048):
                    rows = slice(start, start+2048)
                    packed = self.get(name+".weight", rows).numpy().view(np.uint8)
                    scales = self.get(name+".scales", rows).half().numpy().view(np.uint8)
                    biases = self.get(name+".biases", rows).half().numpy().view(np.uint8)
                    np.concatenate([packed, scales, biases], axis=1).tofile(f)


def norm(x):
    return x * torch.rsqrt(x.square().mean(-1, keepdim=True) + 1e-6)


def gelu(x):
    return F.gelu(x, approximate="tanh")


class Project(nn.Module):
    def __init__(self, weights):
        super().__init__()
        self.proj = weights.matrix("per_layer_model_projection")
        self.gain = nn.Parameter(weights.get("per_layer_projection_norm.weight").float(), requires_grad=False)

    def forward(self, x, extra):
        h = norm(F.linear(x, self.proj).reshape(K, 35, AUX)) * self.gain
        return ((h.reshape(K, -1) + extra * 16) * (2**-0.5))


class Layer(nn.Module):
    def __init__(self, weights, i):
        super().__init__()
        p = f"layers.{i}."
        self.dim = 512 if i % 5 == 4 else 256
        self.local = i < 15
        for name in ["input_layernorm", "post_attention_layernorm", "pre_feedforward_layernorm",
                     "post_feedforward_layernorm", "post_per_layer_input_norm", "self_attn.q_norm"]:
            self.register_buffer(name.split(".")[-1], weights.get(p + name + ".weight").float())
        self.register_buffer("gain", weights.get(p + "layer_scalar").float())
        for name in ["self_attn.q_proj", "self_attn.o_proj", "mlp.up_proj", "mlp.gate_proj", "mlp.down_proj",
                     "per_layer_input_gate", "per_layer_projection"]:
            setattr(self, name.split(".")[-1], weights.matrix(p + name))
        if self.local:
            self.k_proj = weights.matrix(p + "self_attn.k_proj")
            self.v_proj = weights.matrix(p + "self_attn.v_proj")
            self.register_buffer("k_norm", weights.get(p + "self_attn.k_norm.weight").float())

    def rotate(self, x, cos, sin):
        half = self.dim // 2
        a, b = x[..., :half], x[..., half:]
        return torch.cat([a*cos-b*sin, b*cos+a*sin], dim=-1)

    def forward(self, x, extra, mask, cos, sin, k, v, write, keep):
        z = norm(x) * self.input_layernorm
        q = norm(F.linear(z, self.q_proj).reshape(K, 8, self.dim)) * self.q_norm
        q = self.rotate(q.transpose(0, 1), cos, sin)
        if self.local:
            key = self.rotate(norm(F.linear(z, self.k_proj)) * self.k_norm, cos, sin)
            k[:] = k * keep + write @ key
            v[:] = v * keep + write @ norm(F.linear(z, self.v_proj))
        probs = torch.softmax(q @ k.T + mask, dim=-1)
        y = (probs @ v).transpose(0, 1).reshape(K, -1)
        x = x + norm(F.linear(y, self.o_proj)) * self.post_attention_layernorm
        y = norm(x) * self.pre_feedforward_layernorm
        y = gelu(F.linear(y, self.gate_proj)) * F.linear(y, self.up_proj)
        x = x + norm(F.linear(y, self.down_proj)) * self.post_feedforward_layernorm
        y = gelu(F.linear(x, self.per_layer_input_gate)) * extra
        return (x + norm(F.linear(y, self.per_layer_projection)) * self.post_per_layer_input_norm) * self.gain


class Body(nn.Module):
    def __init__(self, weights, part):
        super().__init__()
        self.part = part
        self.layers = nn.ModuleList(Layer(weights, 5*part+i) for i in range(5))
        if part < 3:
            for i, layer in enumerate(self.layers):
                for name in ("k", "v"):
                    self.register_buffer(f"{name}{i}", torch.zeros(MAX, layer.dim))

    def forward(self, x, extra, mask, c, s, cg, sg, write=None, ks=None, vs=None, kg=None, vg=None):
        if self.part == 0:
            x = x * math.sqrt(WIDTH)
        keep = 1-write.sum(-1, keepdim=True) if write is not None else None
        for i, layer in enumerate(self.layers):
            if self.part < 3:
                k, v = getattr(self, f"k{i}"), getattr(self, f"v{i}")
            else:
                k, v = (kg, vg) if i == 4 else (ks, vs)
            cos, sin = (cg, sg) if i == 4 else (c, s)
            x = layer(x, extra[:, i*AUX:(i+1)*AUX], mask, cos, sin, k, v, write, keep)
        if self.part == 2:
            return x, self.k3.clone(), self.v3.clone(), self.k4.clone(), self.v4.clone()
        return x


class Head(nn.Module):
    def __init__(self, weights, part):
        super().__init__()
        self.register_buffer("gain", weights.get("norm.weight").float())
        self.parts = nn.ParameterList(weights.matrix("embed_tokens", slice(i, i+16384))
                                      for i in range(part*131072, (part+1)*131072, 16384))

    def forward(self, h):
        x = norm(h) * self.gain
        result = [F.linear(x, w).max(-1) for w in self.parts]
        return torch.stack([r.values for r in result], -1), torch.stack([r.indices for r in result], -1).int()


def convert(base, adapter, out, part):
    torch.set_num_threads(3)
    out.mkdir(exist_ok=True, parents=True)
    weights = Weights(base, adapter)
    if part == "tables":
        weights.tables(out)
        for name in ["tokenizer.json", "tokenizer_config.json"]:
            shutil.copyfile(base / name, out / name)
        return
    inputs = dict(x=(K, WIDTH))
    outputs = ["h"]
    if part == "project":
        m = Project(weights)
        inputs["extra"] = (K, 35*AUX)
    elif part.startswith("head"):
        m = Head(weights, int(part[-1]))
        inputs = dict(h=(K, WIDTH))
        outputs = ["values", "indices"]
    else:
        index = int(part[-1])
        m = Body(weights, index)
        inputs.update(extra=(K, 5*AUX), mask=(K, MAX), c=(K, 128), s=(K, 128), cg=(K, 256), sg=(K, 256))
        shared = dict(ks=(MAX, 256), vs=(MAX, 256), kg=(MAX, 512), vg=(MAX, 512))
        if index < 3:
            inputs.update(write=(MAX, K))
        else:
            inputs.update(shared)
        if index == 2:
            outputs.extend(shared)
    with torch.no_grad():
        traced = torch.jit.trace(m.eval().half(), check_trace=False, example_kwarg_inputs={k: torch.zeros(shape,dtype=torch.float16) for k, shape in inputs.items()})
    states = [ct.StateType(wrapped_type=ct.TensorType(shape=b.shape, dtype=np.float16), name=n)
              for n,b in m.named_buffers() if n[:1] in ('k','v') and n[1:].isdigit()]
    ml = ct.convert(traced, inputs=[ct.TensorType(name=n,shape=t,dtype=np.float16) for n,t in inputs.items()],
                    outputs=[ct.TensorType(name=n, dtype=np.int32 if n=="indices" else np.float16) for n in outputs],
                    states=states, minimum_deployment_target=ct.target.macOS15, skip_model_load=True)
    ml.save(str(out / (part+".mlpackage")))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("base", "adapter", "out"):
        p.add_argument(name, type=Path)
    p.add_argument("part", choices=["tables","project","head0","head1",*[f"body{i}" for i in range(7)]])
    convert(**vars(p.parse_args()))
