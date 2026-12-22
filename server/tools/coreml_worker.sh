#!/usr/bin/env bash
# Private Linux worker, from a checkout. Only write the two distribution files to the output.
set -euo pipefail
umask 077
here="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
python3.12 -m venv "$scratch/env"
py="$scratch/env/bin/python"
"$py" -m pip install --index-url https://download.pytorch.org/whl/cpu torch==2.7.0 torchvision==0.22.0
"$py" -m pip install coremltools==9.0 numpy==2.1.3 protobuf==5.29.6 onnx==1.22.0 \
  onnxruntime==1.30.0 ai-edge-litert==2.2.0 ultralytics==8.3.161
export YOLO_AUTOINSTALL=false YOLO_CONFIG_DIR="$scratch" PYTHONNOUSERSITE=1
"$py" "$here/export_coreml_live.py" "$@"
"$py" "$here/export_coreml_live.py" "$@" --verify-only
