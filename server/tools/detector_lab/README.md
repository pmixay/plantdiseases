# Stage 1 trial on the GPU box

**Unrun prototype.** D-FINE-N is the first screen. The default notebook still
trains YOLOv8n. The experimental switch stops after dataset preparation.
This directory drives an isolated trial from that stopped kernel. Only the
notebook invokes training and exports weights (see `test_training_boundary.py`).
There is no release path from a scratch directory.

## Before renting time

* Review a specific `Peterande/D-FINE` commit, including dependencies, and a
  specific Nano checkpoint. Record the full commit, weight SHA-256, model card,
  licences, required notices, all upstream training sets and backbone lineage.
  Resolve permission for commercial use and derived weights separately. Prefer
  a documented COCO-only detector checkpoint over extra unverified data.
  Check COCO overlap with our classifier's non-plant sources. Stop if unresolved.
* Use a clean checkout outside this repo and an isolated, pinned CUDA environment
  with the notebook dependencies, upstream dependencies, PyYAML, ONNX,
  onnxruntime (CPU provider), pycocotools and scikit-learn. Save the environment
  and GPU identity. No credentials or datasets belong in git.
* Check the assumptions in `prototype.py` and §3's `_dfine_lab_fit_export`
  against that revision. Verify the config path, absolute `__include__`, recursive
  merges, `epoches`, LR and augmentation schedules, `stop_epoch`, CLI flags,
  output paths, one-class head replacement on tuning, category 0 without COCO
  remapping, empty-target support and zero extra downloads. Check RGB float
  [0,1] with no additional validation normalization or stretch. Inspect a
  batch with boxes overlaid. Verify `src.core.YAMLConfig`, EMA state format,
  safe checkpoint loading, `deploy()`, normalized cxcywh and one foreground
  logit with sigmoid. A background column or softmax needs a reviewed wrapper.
  Fix upstream API differences before the trial. Keep all safety checks.

## One GPU, scratch only

Start in `server/` on the box. In a disposable run use §1–§3, gamma, seed 0,
the same pinned sources as the control, no user `data.yaml`. To set the only
architecture knob use the repository's `nbtool.py edit` with this edits file,
then `nbtool.py check` (paths below assume the repository root for nbtool).

```python
EDITS = [(8, "DETECTOR_ARCH = 'yolov8n'", "DETECTOR_ARCH = 'dfine_n'")]
```

Expect §3 to stop with **D-FINE-N dataset ready**. Any other error is a stop.
Leave §4–§6 alone. In the same kernel run the following in a scratch console.
Set the environment variables to the reviewed checkout, local file, file
digest and full commit. Check the example config name first.

```python
import os
from tools.detector_lab import prototype

trial = dict(dataset=patched, repo=os.environ["DFINE_REPO"],
             base_config="configs/dfine/dfine_hgnetv2_n_coco.yml",
             weights=os.environ["DFINE_WEIGHTS"],
             weights_sha256=os.environ["DFINE_SHA256"],
             revision=os.environ["DFINE_COMMIT"],
             seed=SEED, fit_export=_dfine_lab_fit_export)
prototype.run(work="/scratch/leaf-smoke", smoke=True, **trial)
```

The driver preserves §3 membership, renders the serving letterbox, converts
boxes to COCO pixels and keeps empty backgrounds. Check `splits.json` counts
and image/label hashes against a conversion of the control's generated tree.
Check detector train/val disjointness and family leakage against the source
sidecars and box index, including background siblings. Stop on leakage.
`trial.json` records pins. Keep upstream logs and all checkpoints in scratch.
The provisional config uses AMP, batch 16 and 640 px evaluation. Check free
space for PNGs and per-epoch checkpoints, peak VRAM, usable throughput and
the effective batch before budgeting the longer run.

The smoke test requests one epoch and `best_stg1.pth`. It exports a static
opset 17 graph. The scratch `classes.json` identifies the adapter only.
Parity compares CPU eager before deployment conversion with ORT CPU for
all queries on up to 32 validation images at absolute and relative tolerance
1e-4. Score crossings at 0.15 or 0.40 fail. Inspect the graph and reject
custom domains, external weights, graph NMS or an unsupported CPU operation.
Check actual box selection and crop members near ties on real photos too.

After parity and CPU timing pass, use a fresh directory for the 60-epoch trial.

```python
prototype.run(work="/scratch/leaf-full", smoke=False, **trial)
```

The trial reads upstream `best_stg2.pth` for feasibility only. Before a
release comparison verify checkpoint numbering, retain each epoch and apply
§3's recall selection within 1% of best weighted AP using the same evaluator
and recall definition for both detectors. Never select on classifier holdout.

## Measure both graphs

From `server/` with the same ORT build and CPU allocation as the small VDS,
set `A` to an extracted control, `B` to the fresh trial directory and
`PHOTOS` to a fixed representative set of upload-sized images. Run on the
target CPU as well as the box. Use a single worker, repeat with deployment
thread settings, alternate order and log CPU model, quota and peak RSS.

```bash
export ONNX_INTRA_OP_THREADS=1
for d in "$A" "$B"; do
  python -m tools.detector_lab.evaluate bench "$d" "$PHOTOS"
  python -m tools.detector_lab.evaluate ap "$d" "$B"
done
```

`bench` reports detector bytes and mean/p50/p95 milliseconds per decoded
image including letterbox and postprocessing after ten warmups. `ap` scores
both on the same converted detector val PNGs with pycocotools. This is COCO
AP50 and AP50:95 **after** the serving floor, NMS and ten-box cap. Report
small-object AP/AR, background false positives and no-box rates alongside.
This diagnostic differs from upstream training AP and the classifier holdout.

## Release experiment owed after feasibility

1. Integrate the verified recipe in §3, replacing the explicit stop only then.
   Retain current-run ownership checks, base weight identity, split hashes and
   export success. Generalize the YOLO-specific identity and seal the upstream
   pin in §6. Use separate clean notebook runs (gamma, same seed, data bytes,
   serving constants, classifier and augmentation settings). Synchronize RNG
   states entering the probe and §4 for both arms since trainers consume
   randomness differently. Verify identical classifier graph hashes or
   investigate any drift before attributing a difference to Stage 1.
2. Run all standard gates in both arms. Refit §6 on the actual exported graphs,
   including the served overlay on temperature_cal. Verify the new layout in
   `classes.json.detector`, `serving_contract.detector` and the fitted gate.
   Require a successful fit and inspect plant false rejects and NAP recall on
   val_realworld. No reused sidecars, disabled-overlay workaround or manual
   bundle edits. Recheck §6b packaging, then extract each tar separately.
3. Now set `B` to the **extracted candidate bundle**. Use the actual permanent
   holdout tree and a matching evaluation manifest with audited capture
   families, provenance and first-seen versions. Set `NEWEST` to the later
   model version. Verify identical holdout bytes and families, all rows unseen
   by both arms and no unexpected drops. If a historical manifest lacks
   provenance or group IDs, obtain an audited evaluation-only join first.
   Never change the published training manifest or accept row-level intervals.

```bash
python tools/verify_bundle.py "$A"
python tools/verify_bundle.py "$B"
python tools/paired_eval.py --bundle-a "$A" --bundle-b "$B" \
  --label-a yolov8n --label-b dfine_n --served \
  --eval-dir data_v2/classification/val/holdout --manifest "$MANIFEST" \
  --split-hint eval_ok --eval-through-version "$NEWEST" \
  --out /scratch/paired.json --run-bootstrap
python -m tools.detector_lab.evaluate accuracy /scratch/paired.json
```

Use A minus B throughout. Record rows and families, accuracy with its paired
95% interval, coverage and abstention counts by reason, each class's support,
recall and precision with paired intervals. Inspect healthy and scorch errors
and NAP separately. Report supported-class macro-F1 with its class list.
Thin or missing classes need additional independent data. Time the final
graphs again and measure full pipeline latency too, since the number of crops
changes classifier work. Archive results by bundle ID. Repeat paired seeds
for an inconclusive outcome. Restore the default switch via the inverse
exact nbtool edit and check in a disposable notebook if needed.
