# CaramelWeights

The on-device Caramel-2 checkpoint lives here when the iPhone
app is built with Labs › Talk back with Caramel-2. It is **not committed**
(weights are fetched and quantized locally):

```sh
ios/scripts/fetch-caramel.sh
```

That script clones Caramel-2, installs its Python environment, downloads the
~2.4 GB upstream model from Hugging Face, and writes the compact checkpoint:

| File | Size | Notes |
| --- | ---: | --- |
| `model.safetensors` | ~657 MB | 4-bit embeddings / backbones / acoustic encoder, 5-bit flow estimator, 8-bit sensitive projections, FSQ and stop head |
| `vocoder.safetensors` | ~92 MB | F16 weights, cast to F32 on load |
| `voices.safetensors` | ~2 MB | female and male voice prefixes |
| `tokenizer.json` | ~4 MB | SentencePiece BPE tokenizer |
| `config.json` | 4 KB | model architecture |
| `replies.safetensors` | ~278 MB | Qwen2.5-0.5B-Instruct, MLX 4-bit |
| `replies.bpe` | ~3 MB | byte vocabulary and merge table |

Total is about 1.04 GB on disk. Voice weights use roughly 840 MB when the vocoder is expanded to
F32 in memory, with no `com.apple.developer.kernel.increased-memory-limit`
entitlement. Apache-2.0; keep Caramel-2's LICENSE and NOTICE with any
redistribution.
