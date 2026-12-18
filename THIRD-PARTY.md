# Third-party software and models

Rinsed is built on the following. Their full licence texts are copied into the app at
`Rinsed.app/Contents/Resources/Notices/` by `make_app.sh`.

## Shipped inside the app

| Component | Used for | Licence |
|---|---|---|
| ONNX Runtime 1.24.2 (Microsoft) | Running the detection model | MIT |
| Sparkle 2.11.0 | Checking for and installing updates, only when asked or when automatic checks are turned on | MIT |
| ONNX Runtime Objective-C bindings (Microsoft), in `vendor/onnxruntime-spm` | Calling ONNX Runtime from Swift | MIT |
| MLX and its Metal shader library 0.32.5 (Apple) | Running the prompt assistant | MIT |
| mlx-swift, mlx-swift-lm (Apple, ml-explore) | Running the prompt assistant | MIT |
| swift-transformers, swift-huggingface, swift-jinja (Hugging Face) | Tokenizer and chat template for the assistant | Apache-2.0 |
| swift-collections, swift-numerics, swift-crypto, swift-asn1, swift-syntax (Apple) | Support libraries | Apache-2.0 |
| EventSource (Mattt) | Dependency of swift-huggingface; not used at run time | MIT |
| yyjson (YaoYuan) | JSON parsing inside the tokenizer | MIT |

The app only ever loads models from a folder on this Mac. The Hugging Face libraries are used for their tokenizer
code; their download features are not called.

## Models (not shipped; added at set-up)

| Model | Used for | Licence |
|---|---|---|
| GLiNER2 privacy filter, `fastino/gliner2-privacy-filter-PII-multi`, converted to ONNX with 16-bit weights | Finding names, addresses and numbers | Apache-2.0 |
| Qwen3 4B Instruct 2507, 4-bit MLX build, `mlx-community/Qwen3-4B-Instruct-2507-4bit` (Alibaba Cloud) | The prompt bar | Apache-2.0 |
