# Live detector export

The admin-only Android leaf finder uses two fixed-size FLOAT32 graphs from
one YOLOv8n checkpoint. Only a complete training notebook run can publish
them in a release bundle. Run all export and validation work on the GPU
worker or Colab. The `combined-336-live3-colab` run reported both expected
tensor shapes, maximum absolute error 0.0014 at each size and zero score
threshold crossings. Complete bundle verification and Android device
checks are separate steps.

## Enable the profile

1. Make the matching `server/tools/export_live_detector.py` available to the
   notebook. From Colab's `/content` working directory, for example, put it at
   `/content/server/tools/export_live_detector.py`. The notebook searches
   the working directory and its parents for `server/tools/export_live_detector.py`
   or `repo/server/tools/export_live_detector.py`. On the remote worker,
   `remote_train.py setup` uploads the server tools.
2. In §1 cell 2 change the default `LIVE_DETECTOR_EXPORT = False` to
   `LIVE_DETECTOR_EXPORT = True`. Keep §3's default `DETECTOR_ARCH = 'yolov8n'`.
   Run the whole notebook in a fresh kernel with the usual data credentials.
3. Leave `PLANTVISION_LIVE_CONVERTER_PYTHON` unset to use
   `.aqua_export_env/bin/python`. Combined mode already provisions it.
   Non-distilling modes provision it for live export only when needed.
   To override the live interpreter, set the variable before §1 to a Python
   executable with the pinned `AQUA_EXPORT_TOOLCHAIN`. The override applies
   to both conversion and parity. Combined mode still runs its own Aqua preflight.

The converter uses a seeded local sample for onnx2tf's internal comparison.
Keep the matching exporter with the notebook. The three parity probes per
size below are a separate check against the original ONNX sources.

The disabled profile adds no provisioning, preflight, validation or live
artefacts. The usual §1 staging cleanup still removes stale outputs.

## What to check in the run

- **§1** loads the same `yolov8n.pt` base as §3. It transfers matching weights
  into a one-class detector, as training does. The original COCO head has
  80 classes and would fail the five-channel contract. The new head is
  untrained. With the RNG streams isolated, §1 runs both exports and the
  complete converter and parity path in temporary directories. Look for
  `Live detector preflight OK (320, 640)`. A failure stops the run before
  data acquisition or training. This check never stages a release profile.
- **§3** uses the selected `models/detector.pt`, including on a verified
  §3 reuse hit. Each size gets its own temporary checkpoint copy so the
  server's `models/detector.onnx` stays intact. Look for
  `live detector profile ready under models/live/ (all parity checks passed)`.
- **Quality** comes from two Ultralytics validations of that checkpoint on
  the same `plant_leaf.yaml` detector `val` split, with square 320 and 640 px
  inputs. Look for `Live detector val 320px` and `Live detector val 640px`.
  Each `live_detector_val` row in `run_log.jsonl` records size, precision,
  recall, mAP50 and mAP50–95. A failed measurement prints a warning and
  records `skipped` and the error type for that size. Neither the values nor
  a skipped measurement affect checkpoint selection or shipping.
- **§6** writes these records under `live_detector_val` in
  `training_metrics.json` and `metrics_by_split.live_detector_val` in
  `model_card.json`, keyed by `"320"` and `"640"`. The existing
  `stage1_detection` audit measures the served server ONNX path on
  `val_realworld` separately. The three analysis files travel under
  `analysis/` in the tar.

## Tensor and parity contract

The notebook requests static batch-one ONNX at opset 13 without graph NMS.
Check the `Live parity` lines in **both** §1 and §3 for the opset, selected
filename, actual tensor shapes and error maxima. The expected YOLOv8n
signatures are below.

| Size | ONNX `images` | ONNX output | LiteRT input | LiteRT output |
| --- | --- | --- | --- | --- |
| 320 | [1,3,320,320] | [1,5,2100] | [1,320,320,3] | [1,2100,5] |
| 640 | [1,3,640,640] | [1,5,8400] | [1,640,640,3] | [1,8400,5] |

The tool appends a `[0,2,1]` transpose to a temporary copy of a channels-first
ONNX output. It expects onnx2tf 1.28.8 to change the input to NHWC and
requires exactly one `*_float32.tflite` with dynamic-range quantization
disabled. LiteRT must expose contiguous rows of `cx, cy, width, height, score`
in input pixels. Android also accepts `[N,5]`. A channels-first LiteRT
output fails even if transposing it in Python would match the source.
Both allocated shapes and signatures must be static, with FLOAT32 I/O.

For each size, three seeded random NHWC probes go to LiteRT and to ONNX
Runtime on the **original** source, transposed to NCHW for `images`.
All rows must be finite and satisfy
`abs(actual - expected) <= 0.01 + 0.01 * abs(expected)`.
Both score columns must be in [0,1]. Any change in the inclusive FLOAT32
`score >= 0.35` decision fails parity, even within tolerance. Random probes
test conversion consistency. Check real leaf frames, letterboxing, NMS,
tracking and latency on Android before promotion.

## Release files

The exporter publishes the directory by rename only after both sizes pass.
§6 binds all four files in `bundle_manifest.json`. Check the §6b
`optional live detector (live/)` listing in `models/plantvision_<RUN_ID>.tar`.

- `live/detector_320.tflite`
- `live/detector_640.tflite`
- `live/classes.json` with both graph digests and `boxes_cxcywh_score_pixels`
- `live/live_manifest.json` with per-size sidecars and graph, sidecar and
  `plantvision-live-detector-v1` bundle digests

Extract the tar into a fresh directory and run
`python server/tools/verify_bundle.py /path/to/extracted-bundle` from the
repository root. Check that the four live roles are present as well as a
valid result. A bundle without any live group can also pass. Partial or
unbound live files can prevent startup. Never copy a standalone profile
into an existing bundle. After deployment, check the admin manifest and
both downloads. The runtime rebuilds the response from `classes.json` and
the graph bytes, with `training.img_size` set separately for each graph.

## Standalone diagnostics on the worker

For a converter investigation, run the following from `server/` with two
explicit fixed-size ONNX sources and an unused output path. The tool installs
nothing. It also accepts NHWC ONNX inputs and rows already in `[1,N,5]` or
`[N,5]` order. This command alone cannot produce a deployable bundle.

```bash
/scratch/live-export-env/bin/python tools/export_live_detector.py \
  --onnx-320 /scratch/leaf/run/detector_320.onnx \
  --onnx-640 /scratch/leaf/run/detector_640.onnx \
  --output-dir /scratch/live-export \
  --version 2.7.7 \
  --converter-python /scratch/live-export-env/bin/python
```
