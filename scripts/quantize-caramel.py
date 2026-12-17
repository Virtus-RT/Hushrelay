#!/usr/bin/env python3
"""Export a compact on-device Caramel-2 checkpoint for Hushrelay iOS.

This quantizes the acoustic model's Linear and embedding weights with MLX's
affine group-wise quantizer and copies the tokenizer, voices, config and a
half-precision vocoder into one directory the Swift package can load.

Measured quality on an M5 Max with whisper-small (24 sentences, both voices,
all six tones, pauses and hesitations):

  * all 2-bit or 3-bit: runaway / garbled audio, unusable
  * 4-bit everywhere: mostly clear, but specific seeds/pauses fail badly
    ("Oh, I love that. <p:200> Say less." became 22 s of babble)
  * flow estimator at 4-bit or below: occasional failures
  * flow estimator at 5-bit, sensitive projections/FSQ at 8-bit, backbone and
    encoder at 4-bit: matches BF16 transcripts across the suite (both 23/24
    with the same number-formatting miss and pause artefact as BF16)

So this exporter keeps the embedding, 14-layer language backbone, 4-layer
residual backbone and 12-layer acoustic encoder at 4-bit, raises the 12-layer
flow estimator to 5-bit, and keeps the small sensitive projections, FSQ
bottleneck, stop head and patch input projection at 8-bit. That is about 657 MB
of acoustic weights instead of 2.2 GB BF16, plus a ~92 MB F16 vocoder.

Run inside the caramel-2 virtualenv (its requirements are enough):

  ~/caramel-2/.venv/bin/python scripts/quantize-caramel.py \
      --caramel-dir ~/caramel-2 --output ios/CaramelWeights
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn

GROUP_SIZE = 64
BACKBONE_BITS = 4
EMBEDDING_BITS = 4
ENCODER_BITS = 4
FLOW_BITS = 5
SENSITIVE_BITS = 8
SENSITIVE_PREFIXES = ("fsq_layer.",)
SENSITIVE_MODULES = {
    "feat_encoder.in_proj",
    "enc_to_lm_proj",
    "lm_to_dit_proj",
    "res_to_dit_proj",
    "fusion_concat_proj",
    "stop_proj",
    "stop_head",
}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--caramel-dir", type=Path, default=Path.home() / "caramel-2")
    parser.add_argument("--output", type=Path, default=Path("ios/CaramelWeights"))
    parser.add_argument("--vocoder-f16", action="store_true", default=True)
    args = parser.parse_args()

    caramel_dir = args.caramel_dir.expanduser().resolve()
    weights_dir = caramel_dir / "weights"
    if not (weights_dir / "model.safetensors").exists():
        parser.error(f"missing {weights_dir / 'model.safetensors'}; run the Caramel-2 download first")
    sys.path.insert(0, str(caramel_dir))
    from caramel import CaramelEngine  # noqa: PLC0415

    engine = CaramelEngine(weights_dir)
    model = engine.model
    embedding = model.base_lm.embed_tokens

    def predicate(path: str, module: nn.Module):
        if module is embedding or not isinstance(module, (nn.Linear, nn.Embedding)):
            return False
        if path in SENSITIVE_MODULES or path.startswith(SENSITIVE_PREFIXES):
            bits = SENSITIVE_BITS
        elif path.startswith("estimator."):
            bits = FLOW_BITS
        elif path.startswith("feat_encoder."):
            bits = ENCODER_BITS
        else:
            bits = BACKBONE_BITS
        return {"group_size": GROUP_SIZE, "bits": bits, "mode": "affine"}

    nn.quantize(model, class_predicate=predicate)
    quantized_embedding = nn.QuantizedEmbedding(
        embedding.weight.shape[0], embedding.weight.shape[1],
        group_size=GROUP_SIZE, bits=EMBEDDING_BITS,
    )
    quantized_embedding.weight, quantized_embedding.scales, quantized_embedding.biases = mx.quantize(
        embedding.weight, GROUP_SIZE, EMBEDDING_BITS, mode="affine")
    model.base_lm.embed_tokens = quantized_embedding
    mx.eval(model.parameters())

    output = args.output.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    model.save_weights(str(output / "model.safetensors"))

    for name in ("voices.safetensors", "tokenizer.json"):
        shutil.copy2(weights_dir / name, output / name)
    shutil.copy2(weights_dir / "config.json", output / "config.json")

    # The vocoder weights are not quantized (convolutions stay float); storing
    # them as F16 halves disk/bundle size, and the Swift loader casts to F32.
    vocoder = mx.load(str(weights_dir / "vocoder.safetensors"))
    if args.vocoder_f16:
        vocoder = {k: v.astype(mx.float16) for k, v in vocoder.items()}
    mx.save_safetensors(str(output / "vocoder.safetensors"), vocoder)
    mx.eval(list(vocoder.values()))

    info = {
        "format": "caramel-2-mlx-affine",
        "group_size": GROUP_SIZE,
        "embedding_bits": EMBEDDING_BITS,
        "backbone_bits": BACKBONE_BITS,
        "encoder_bits": ENCODER_BITS,
        "flow_bits": FLOW_BITS,
        "sensitive_bits": SENSITIVE_BITS,
        "vocoder_dtype": "float16" if args.vocoder_f16 else "float32",
        "source": "naklecha/caramel-2 (Apache-2.0)",
    }
    (output / "quantization.json").write_text(json.dumps(info, indent=2) + "\n")

    files = ["model.safetensors", "vocoder.safetensors", "voices.safetensors", "tokenizer.json", "config.json"]
    total = sum((output / name).stat().st_size for name in files)
    print(f"Wrote {output}")
    for name in files:
        print(f"  {name:24s} {(output / name).stat().st_size / 1e6:8.1f} MB")
    print(f"  total                    {total / 1e6:8.1f} MB")


if __name__ == "__main__":
    main()
