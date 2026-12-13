# NeuralLM

`hushrelay-lm.bin` is an optional neural context language model bundled at build time and never committed
to this repository (`.gitignore` excludes `*.bin`).

`ios/project.yml` marks `NeuralLM/hushrelay-lm.bin` as an optional resource for both `HushrelayMobile` and
`HushrelayKeyboard`. Without it, Hushrelay builds and runs normally using Hushrelay's built-in typing model alone.

To generate `hushrelay-lm.bin` yourself from a signed Gboard Android APK's English (`en-840`) language
pack, follow the step-by-step instructions in the root [`README.md`](../../README.md#3-optional-neural-language-model-hushrelay-lmbin)
and [`ios/scripts/convert-gboard-lm.py`](../scripts/convert-gboard-lm.py).
