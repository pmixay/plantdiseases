# Serving: pipeline, bundle, export

Constants are orientation; the source is `server/pipeline.py`, `detector.py`,
`classifier.py`, `bundle.py`. Read the live value before quoting one.

## One request through `PlantDiseasePipeline.analyze`

1. **Blur gate** before any model: variance of the Laplacian on a 320 px downscale
   under 50 short-circuits to an `image_quality` abstention. Android `util/BlurGate.kt`
   mirrors it (`tests/test_blur_parity.py`).
2. **Stage 1** `detector.onnx`, single class, 640 px letterbox, confidence floor 0.15,
   at most 10 boxes. Boxes under 0.5 % of the frame or under 32 px are dropped; crops
   are padded 10 %.
3. **Stage 2** on the top crops (at most 4) plus the whole frame as one extra vote
   (`FOLD_WHOLE_FRAME_VOTE`). Preprocess per `classes.json`: resize to
   `img_size * eval_resize_ratio`, centre crop, ImageNet normalise, hflip TTA averaged
   in logit space. Votes are averaged.
4. **Temperature** from `temperature.json`, then probabilities.
5. **OOD overlay** (`_decide_nap_route`): three of three, see `evaluation.md`. A fired
   gate reroutes to `not_a_plant` with warning `nap_ood_gated`.
6. **Postprocessing never swaps a class.** It canonicalises to the argmax and adds
   warnings: `uncertain_healthy` (healthy under 0.75, or margin under 0.10, or any
   disease at 0.12 or more, the last with `disease_suspected:<class>`),
   `low_confidence` (top-1 under 0.75; a viral verdict under 0.65),
   `viral_variegation_caveat` (every viral verdict), `very_low_confidence` (under 0.40).
7. **Conformal set** from `conformal.json` (RAPS). `coverage` is the audited target
   when the sidecar proves it, else `1 - alpha`.

Abstention reasons: `image_quality`, `not_a_plant`, `ood`, `unknown`. Severity is not
predicted: there is no trained target for it.

Change a threshold here only with evidence from the served statistic, and keep
`FakePipeline` (`tests/conftest.py`) and the Kotlin DTO contract
(`tests/app_contract.py`) in step with any response-shape change.

## The bundle

A bundle is what one notebook run wrote, bound by `bundle_manifest.json`. The server
never downloads, repairs or mixes artefacts and has no demo fallback.

- **Roles:** `classifier`, `detector`, `classes`, `temperature`, `conformal`,
  `ood_embedding`, `data_manifest`, `run_manifest`, and for combined runs
  `aqua_classifier`, `aqua_classes`, `aqua_onnx` (all three or none).
- **Each artefact** is bound by path, size and SHA-256. Unknown top-level keys,
  unknown roles, a path outside the tree, a non-finite JSON number or
  `fallback_allowed != false` reject the bundle.
- **Exactly one classifier graph** is selected and ships as `classifier.onnx`;
  §6b deletes the alternates before packing.
- **`classes.json`** is the serving configuration: class list (must equal the ONNX head
  width, else `ClassifierLoadError`), `img_size`, `eval_resize_ratio`, `tta`,
  `model_family`, `ood` (`embedding` or `null`, `max_logit`, `nap_head_mass_floor`,
  `served_gate`).
- **`serving_contract`** records the detector, crop, classifier, blur and OOD levers
  the run was calibrated with; the pipeline checks them against its own constants at
  boot (`tests/test_bundle_runtime_contract.py`). Changing a serving constant
  therefore invalidates deployed bundles: change it together with the notebook and
  ship a new bundle.

Preflight and triage:

```bash
cd server && python tools/verify_bundle.py models/     # same checks as boot
```

| Symptom | Cause |
|---|---|
| `BundleLoadError` naming a hash or size | file changed after the run, or a partial copy |
| unknown role or top-level field | bundle from a different schema; rebuild, do not edit the manifest |
| `ClassifierLoadError` on head width | `classes.json` from another run |
| serving-contract mismatch | a pipeline constant changed since the bundle was built |
| frontier reports `available:false` | `FRONTIER_ENABLED` unset or `models/frontier/` failed to load; gamma keeps serving by design |
| `/api/aqua/manifest` says `available:false` | `aqua_classifier.tflite` or its `classes.json` missing or invalid in `AQUA_STATIC_DIR` (production: the bundle's `aqua/` folder) |

Deploy: both services run only in Docker (`deploy/README.md`). Extract the tar into a
fresh directory on the host, point `PROD_MODELS_DIR` at it and recreate the app
container: the bundle is mounted read-only at `/app/models` and its `aqua/` folder is
served as it is (`AQUA_STATIC_DIR: /app/models/aqua`). Frontier is off in production
(`FRONTIER_ENABLED: "false"`; its bundle would go to `FRONTIER_MODELS_DIR`). Config and
bundles are read once at start.

## Export (§5 and §6)

- **Server classifier:** `torch.onnx.export(..., opset_version=17, dynamo=False)`, then
  `quantize_dynamic(weight_type=QInt8)`. Dynamic quantisation is the right tool for a
  transformer on CPU (weights only, no calibration set, MatMul and Gemm).
- **INT8 or FP32:** INT8 ships unless `PREFER_FP32`, or macro-F1 drift exceeds
  `FAIL_DRIFT` (0.05), or the paired bootstrap shows INT8 significantly below FP32.
  A point-estimate inversion between the two is noise at this sample size. Either
  way the shipped file is named `classifier.onnx`, and temperature, conformal and OOD
  are fitted on that file.
- **Parity:** ONNX against torch on CPU, same inputs, before anything is fitted.
- **Aqua:** student ONNX (opset 18) to onnx2tf in a separate CPython 3.12 env
  (TensorFlow 2.19, onnx2tf 1.28.8). Exactly one FLOAT32 TFLite, input `[1,H,W,3]`,
  verified against the torch student on CPU. INT8 collapses this student and FLOAT16
  needs a delegate; neither is a fallback. The app downloads it from
  `/api/aqua/model`; it is never in the APK.
- **Detector:** Ultralytics export to ONNX; the server runs its own letterbox and NMS,
  and §6's served pass scores that exact path.

## Families

`classes.json -> model_family`: `aqua` (on device), `gamma` (server default),
`frontier` (opt-in, own pipeline instance). An unknown family string falls back to the
default; an unavailable family answers HTTP 200 with `available:false`.
`/api/capabilities` reports the tiers.

## Tests that guard this

`test_pipeline_helpers.py`, `test_classifier_config.py`, `test_detector_contract.py`,
`test_conformal.py`, `test_ood.py`, `test_bundle.py`,
`test_bundle_runtime_contract.py`, `test_blur_parity.py`, `test_aqua_hosting.py`,
`test_served_gate_mirror.py`. None needs model weights.
