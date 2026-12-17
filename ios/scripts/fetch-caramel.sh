#!/usr/bin/env bash
# Fetch Caramel-2 and export the compact on-device checkpoint used by the
# Hushrelay iPhone app. Everything lands locally; weights are never committed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CARAMEL_DIR="${CARAMEL_DIR:-$HOME/caramel-2}"
OUTPUT="${CARAMEL_OUTPUT:-$ROOT/ios/CaramelWeights}"

need() { command -v "$1" >/dev/null 2>&1 || { echo "missing $1 (brew install $2)" >&2; exit 1; }; }
SOURCE_REV=f44268ee688ffb1d857c65905e0e35a5e5dd30f8
WEIGHTS_REV=c9d3330b16626cbbf49339387c67386326aed792
need git git
need uv uv
need ffmpeg ffmpeg

if [ ! -d "$CARAMEL_DIR/.git" ]; then
  git clone https://github.com/naklecha/caramel-2.git "$CARAMEL_DIR"
  git -C "$CARAMEL_DIR" checkout --detach "$SOURCE_REV"
fi
cd "$CARAMEL_DIR"

if [ ! -x .venv/bin/python ]; then
  uv venv --python 3.12 .venv
fi
if ! .venv/bin/python -c "import mlx, tokenizers, soundfile, pyloudnorm, scipy" >/dev/null 2>&1; then
  uv pip install --python .venv/bin/python -r requirements.txt
fi
for name in config.json tokenizer.json model.safetensors vocoder.safetensors voices.safetensors; do
  [ -s "weights/$name" ] && continue
  .venv/bin/hf download naklecha/caramel-2 \
    config.json tokenizer.json model.safetensors vocoder.safetensors voices.safetensors \
    --revision "$WEIGHTS_REV" --local-dir weights
  break
done

"$CARAMEL_DIR/.venv/bin/python" "$ROOT/scripts/quantize-caramel.py" \
  --caramel-dir "$CARAMEL_DIR" --output "$OUTPUT"
"$CARAMEL_DIR/.venv/bin/python" "$ROOT/scripts/prepare-caramel-replies.py" "$OUTPUT"
echo "Caramel-2 iOS checkpoint ready in $OUTPUT"
