# Live detector export

`server/tools/export_live_detector.py` is the offline release step for the Phase 1 Android leaf finder. It does not train a model, download weights, or update the server bundle. Run it in the reviewed converter environment on the GPU machine after the notebook or a reviewed detector run has produced fixed-size ONNX graphs.

## Inputs

The command requires two explicit graphs.

- `--onnx-320` is the graph with a `[1, 3, 320, 320]` or `[1, 320, 320, 3]` input.
- `--onnx-640` is the graph with a `[1, 3, 640, 640]` or `[1, 640, 640, 3]` input.
- Each graph has one float output containing one YOLO single-class detector row per prediction. Rows are `cx, cy, width, height, score` in input-pixel coordinates, with either `[1, N, 5]`, `[1, 5, N]`, or `[N, 5]` layout. Graph-side NMS is rejected.

No live detector export is verified in this repository. A release must provide
both fixed-size ONNX sources and run the converter and parity checks on the
reviewed GPU/Colab environment.

## Command

Run the command from `server/` under the converter environment. It must already provide the pinned `onnx2tf`, ONNX, ONNX Runtime, NumPy and `ai-edge-litert` (the TFLite interpreter for the parity check). The script does not invoke `pip`.

```bash
/scratch/live-export-env/bin/python tools/export_live_detector.py \
  --onnx-320 /scratch/leaf/run/detector_320.onnx \
  --onnx-640 /scratch/leaf/run/detector_640.onnx \
  --output-dir /scratch/live-export \
  --version 2.7.7 \
  --converter-python /scratch/live-export-env/bin/python
```

The output directory must not already exist. The script creates a temporary sibling directory and renames it into place only after both graphs pass all checks.

## Checks and outputs

For each graph, the script validates the static ONNX input and output contract, rejects custom domains and graph NMS, canonicalizes a `[1, 5, N]` output to `[1, N, 5]`, then invokes `onnx2tf` with dynamic range quantization disabled. The resulting graph must have float32 input `[1, size, size, 3]` and float32 output `[1, N, 5]` or `[N, 5]`. `classes.json` explicitly declares `boxes_cxcywh_score_pixels`, and Android converts those rows to normalized xyxy boxes before undoing letterbox padding.

Three deterministic random NHWC probes compare the original ONNX graph with the converted TFLite graph. Tensor shapes and shape signatures must both be static. The outputs must agree within `1e-2` absolute and relative tolerance, and no score may cross the live detector threshold during parity. These probes check conversion consistency. They cannot establish accuracy on real plant images. Review real image examples and device timings separately before promotion.

A successful directory contains only these files.

- `detector_320.tflite`
- `detector_640.tflite`
- `classes.json`, including required `graph_sha256` entries for both graphs and the NHWC, letterbox and output contract
- `live_manifest.json`, containing per-size model, sidecar and bundle SHA-256 values

The manifest uses the same `plantvision-live-detector-v1` binding as the server and Android `LiveModelManager`. Use the notebook to bind the four files into the release bundle. Run the server bundle verifier before deployment and the closed Android smoke test afterwards.

## Notebook integration

The training notebook keeps this profile opt-in. Set
`LIVE_DETECTOR_EXPORT = True` in §1 and point
`PLANTVISION_LIVE_CONVERTER_PYTHON` at the pinned converter interpreter before
running the complete §3 cell. The notebook exports 320px and 640px ONNX sources
from the current detector checkpoint, then invokes this tool. It stages each
checkpoint in a temporary directory so Ultralytics cannot overwrite the normal
`models/detector.onnx`. The tool's output is written to `models/live/` only after
both graphs pass conversion, tensor-contract, and ORT/TFLite parity checks. The
notebook launches the tool with the converter environment's Python, so that
same environment supplies ONNX, ONNX Runtime, NumPy, and the LiteRT or
TensorFlow Lite interpreter during parity.

When enabled, §6 binds `live/detector_320.tflite`,
`live/detector_640.tflite`, `live/classes.json`, and
`live/live_manifest.json` as an all-or-none optional group in
`bundle_manifest.json`. The normal server bundle remains unchanged when the
flag is false. The bundle verifier checks the group digests and rejects a
partial or stale live directory.
