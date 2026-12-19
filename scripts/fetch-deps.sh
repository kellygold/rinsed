#!/bin/bash
# Fetches the two prebuilt pieces the build needs and that are too large for git. Run once after cloning.
# Both come from their publishers' own release channels and are checked against pinned SHA-256 values.
#   1. ONNX Runtime 1.24.2 (Microsoft, MIT): the library that runs the detection model.
#   2. MLX Metal shader library 0.32.5 (Apple, MIT): needed by the optional prompt assistant.
set -euo pipefail
cd "$(dirname "$0")/.."
fetch() {  # url, sha256, destination
  if [[ -f "$3" ]] && [[ "$(shasum -a 256 "$3" | cut -d ' ' -f1)" == "$2" ]]; then return; fi
  curl --fail --location --retry 3 --silent --show-error "$1" -o "$3.partial"
  [[ "$(shasum -a 256 "$3.partial" | cut -d ' ' -f1)" == "$2" ]] || { echo "Checksum mismatch for $1" >&2; rm -f "$3.partial"; exit 1; }
  mv "$3.partial" "$3"
}
mkdir -p .deps
stage=$(mktemp -d "$PWD/.deps/stage.XXXXXX"); trap 'rm -rf "$stage"' EXIT

ort=.deps/onnxruntime-osx-arm64-1.24.2.tgz
fetch https://github.com/microsoft/onnxruntime/releases/download/v1.24.2/onnxruntime-osx-arm64-1.24.2.tgz \
      0af4fa503e8ea285245b47ee42d0a7461b8156a81270857da0c1d4ecf858abde "$ort"
tar -xzf "$ort" -C "$stage"
slice=vendor/onnxruntime-spm/onnxruntime.xcframework/macos-arm64
rm -rf "$slice"; mkdir -p "$slice/Headers/onnxruntime"
cp "$stage"/onnxruntime-osx-arm64-1.24.2/lib/libonnxruntime.1.24.2.dylib "$slice/"
cp "$stage"/onnxruntime-osx-arm64-1.24.2/include/*.h "$slice/Headers/onnxruntime/"
mkdir -p vendor/notices
cp "$stage"/onnxruntime-osx-arm64-1.24.2/LICENSE vendor/notices/onnxruntime-LICENSE.txt
cp "$stage"/onnxruntime-osx-arm64-1.24.2/ThirdPartyNotices.txt vendor/notices/onnxruntime-ThirdPartyNotices.txt

# The wheel is a zip; only the shader library inside it is used. The macOS 15 build is the one used on 15 and later.
wheel=.deps/mlx_metal-0.32.5-py3-none-macosx_15_0_arm64.whl
fetch https://files.pythonhosted.org/packages/28/1a/7c90ef75e831b9cc8ce01b8461d04b05ce9579318c77723131e1097ddfc6/mlx_metal-0.32.5-py3-none-macosx_15_0_arm64.whl \
      4d1803083d1d04092ebb0fdbc1e204bbc6c4c1ddce3732a2409b33ff3b04e26c "$wheel"
unzip -q -o "$wheel" 'mlx/lib/mlx.metallib' -d "$stage/wheel"
cp "$stage/wheel/mlx/lib/mlx.metallib" vendor/mlx.metallib
# The same shaders built for macOS 14, which refuses the build above. make_app.sh puts only its difference from that build in the app.
wheel14=.deps/mlx_metal-0.32.5-py3-none-macosx_14_0_arm64.whl
fetch https://files.pythonhosted.org/packages/82/9f/de0f97f5f59cef6335c5a22ce9f262da0f1743f70e7ab080286f5fb3bdee/mlx_metal-0.32.5-py3-none-macosx_14_0_arm64.whl \
      c662c3543b9c5da2cbe121269cdf099d14447a48dac2d4d3e96965df3629c787 "$wheel14"
unzip -q -o "$wheel14" 'mlx/lib/mlx.metallib' -d "$stage/wheel14"
cp "$stage/wheel14/mlx/lib/mlx.metallib" vendor/mlx-macos14.metallib
echo "Dependencies ready: $(du -sh "$slice" | cut -f1) ONNX Runtime, $(du -sh vendor/mlx.metallib | cut -f1) MLX shaders"
