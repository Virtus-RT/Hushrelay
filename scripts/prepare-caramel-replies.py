"""Prepare the fixed Qwen2.5 0.5B MLX checkpoint for offline talk back."""
import json
from pathlib import Path
import shutil
import struct
import sys

from huggingface_hub import hf_hub_download

REPO = "mlx-community/Qwen2.5-0.5B-Instruct-4bit"
REVISION = "a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3"


def export_tokenizer(source, destination):
    # Undo the GPT-2 byte alphabet once at build time. Store raw token bytes
    # followed by ranked (left, right, merged) IDs for the Swift BPE encoder.
    model = json.loads(Path(source).read_text())["model"]
    vocab = model["vocab"]
    direct = [*range(33, 127), *range(161, 173), *range(174, 256)]
    decode = {chr(n): n for n in direct}
    for i, byte in enumerate(n for n in range(256) if n not in direct):
        decode[chr(256 + i)] = byte
    with destination.open("wb") as out:
        out.write(struct.pack("<II", len(vocab), len(model["merges"])))
        for i, (token, index) in enumerate(sorted(vocab.items(), key=lambda item: item[1])):
            assert i == index
            raw = bytes(decode[c] for c in token)
            out.write(struct.pack("<H", len(raw)))
            out.write(raw)
        for merge in model["merges"]:
            a, b = merge.split(" ")
            out.write(struct.pack("<III", vocab[a], vocab[b], vocab[a + b]))


if __name__ == "__main__":
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    tokenizer = hf_hub_download(REPO, "tokenizer.json", revision=REVISION)
    weights = hf_hub_download(REPO, "model.safetensors", revision=REVISION)
    export_tokenizer(tokenizer, output / "replies.bpe")
    shutil.copyfile(weights, output / "replies.safetensors")
