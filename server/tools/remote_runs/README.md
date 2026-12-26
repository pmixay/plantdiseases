# Run specs for `tools/remote_train.py`

One file per run: `EDITS = [(cell_index, old, new), ...]`, the format of the ML
skill's `nbtool.py edit`. Each `old` must occur exactly once in its cell, so a spec
that no longer matches the notebook fails before anything is uploaded
(`tests/test_remote_train.py` checks every spec against the live notebook).

A spec changes one knob against the run named in its docstring. The default run has
no edits and needs no spec: `remote_train.py launch 2.7.6-default`.

| Spec | Against | Knob |
|---|---|---|
| `aug_off.py` | default run | §4 `TRAIN_AUGMENTATION='off'` (ROADMAP P1, run 2) |
| `crop_aug.py` | default run's gamma bundle | §4 `CROP_CONSISTENCY_WEIGHT=0.25`, soft agreement on tighter views (hypothesis) |
| `gamma_224.py` | default run's gamma bundle | input 224 px, the default before 2.7.6 (the default is 336) |
| `registers.py` | default run's gamma bundle | `USE_REGISTERS=True` (ROADMAP P3) |
| `vote_equal.py` | default run's gamma bundle | §1 `SERVE_VOTE=None`: the equal vote and single-image calibration of the bundles before 2.7.6. The default weights each unpadded box by its fraction of frame area, frame weight 1.0, and §6 refits temperature, RAPS and the served gate on it. |
| `s6speed.py` | default run | §1 `SERVED_PASS_WORKERS=0` auto-sizes photo concurrency. The default 1 runs serial inference. Declared votes reuse drift batches and temperature rows at either setting. |
| `seed1.py`, `seed2.py` | default run's gamma bundle | `SEED` (run-to-run spread, not a lever) |
| `int8_per_channel.py` | default run's gamma bundle | §6 `per_channel=True` (lab-notes lever 5) |
| `frontier.py` | Frontier baseline | DINOv2 ViT-B/14 at 336 px throughout |
| `frontier_s6gpu.py` | `frontier.py` | Request CUDA for §6 FP32 evaluation after CPU precision selection |
| `frontier_int8.py` | `frontier.py` | Build the smoothed INT8 candidate with outlier layers in FP32 (`INT8_RECIPE='smooth-mixed'`); the unchanged drift gate decides |
| `frontier_224.py` | `frontier.py` | 224 px throughout |
| `hires_frontier_336.py` | `frontier.py` | 224 px base, then up to three 336 px head + LoRA epochs at 0.1× LR |
| `siglip2_gamma.py` | default run's gamma bundle | SigLIP 2 ViT-B/32 at 256 px |
| `siglip2_frontier.py` | `frontier_224.py` | SigLIP 2 ViT-B/16 at 224 px (set the same §6 workers for timing) |
| `supcon_w01.py`, `supcon_w03.py` | default run's gamma bundle | §4 `CROSS_SOURCE_SUPCON_WEIGHT` of 0.1 or 0.3 |
| `corpus_write.py` | default run | Publish the §2 corpus at `/plantvision/corpus/s0` |
| `corpus_read.py` | `corpus_write.py` | Verify and reuse that corpus in a fresh run |

## Frontier on a Colab L4

Run **`frontier.py` first**. It tests the 336 px memory budget immediately.
Then compare `hires_frontier_336.py` on the same seed, corpus and worker count.
Use `frontier_224.py` for a size control. These three specs set
`SERVED_PASS_WORKERS=0` for automatic §6 concurrency. They retain the area vote, four-crop
cap, hflip and default augmentation. A manual notebook run defaults to 1.
For a configured Jupyter controller, from `server/` run each arm separately
with a fresh name, for example

```bash
python tools/remote_train.py launch frontier-336 --threads 8 --edits tools/remote_runs/frontier.py
python tools/remote_train.py wait frontier-336 --timeout 36000
```

Plan about **5 h per arm** on an L4 with 12 vCPUs and a warm corpus.
Allow ~5 min for §§1–2, ~20 for §3, ~58 for §4 at 16 epochs (~37 for
224 + 3), ≤1 for §5 teacher freeze, ~226 for §6 including the FP32 CPU
passes, and ~3 for packing. CPU throughput is the largest uncertainty.
Use the first `frontier_epoch` rows to check CUDA peaks and validation time.
Compare the same post-audit classification hash, the selected precision,
all gates and paired served results on the untouched holdout.

### Optional CUDA evaluation

`frontier_s6gpu.py` sets §1 `S6_EVAL_PROVIDER = 'cuda_fp32'`. Keep the box
kernel's CPU ONNX Runtime. Prepare a separate Linux venv at
`/content/pv-s6` or change `S6_GPU_PYTHON` to its Python executable.
Install NumPy, only `onnxruntime-gpu` at the kernel ORT version, and
CUDA/cuDNN libraries compatible with that wheel and the driver. No wheel
changes occur in §6. The default `'cpu'` needs no extra interpreter.

The child runs the selected DINOv2 FP32 graph with TF32 disabled.
Gamma and combined can use the same setting when FP32 wins.
Precision selection, INT8, detector crops, realworld classifier-only scores
and production stay on CPU. The opt-in enables batch reuse even at one
worker. Check `s6_eval_provider` in the run manifest and model card for the
effective provider, sampled errors, agreement and any fallback reason.
Failed admission keeps the classifier on CPU. A later worker failure
stops §6. Rerun with both backend defaults before packaging. The sample cannot
guarantee identical fitted thresholds or decisions on every row.

### Other performance trials

Leave §1 `S6_SERVED_BACKEND='default'` for the original CPU thread settings
and detector. For declared voting, `'bounded_cpu'` tries shared CPU sessions
for served photos with spinning disabled. At a 12 CPU budget and three
photo workers it requests three detector and eight classifier intra-op threads,
including callers. The probe requires exact confidence, box, logit and
embedding agreement. Alternatively, `'cuda_detector'` tries static YOLO
through its own worker using the same interpreter as the classifier option.
It requires identical ordered integer boxes, confidence error ≤0.0001 and
unchanged confidence decisions at both audit and gate cutoffs. Both options
require a real crop among 16 seeded temperature rows. Inspect
`s6_eval_provider.served_backend` for fallback. These checks cover a sample.

Combined runs cache deterministic RGB resizes on fork hosts with enough
free memory. Every draw still gets a new augmented view and teacher forward.
The optional §1 `AQUA_SKIP_DYNAMIC_RANGE=True` omits the request for a
discarded converter output. Both FLOAT32 verification steps remain mandatory.

## Other modes and corpus snapshots

The gamma-bundle specs also set `TRAIN_MODE='gamma'`: a combined run
trains the same teacher and then distils the student from it, so skipping §5 does
not change the server bundle being compared.

The corpus specs keep `TRAIN_MODE='combined'`. Use a private, unused snapshot
path for the writer. Wait for its §2 digest before starting readers. Keep the
seed, model version, data settings and §2 source identical. Compare the snapshot
digest and the post-audit §3 classification hash across runs. Seed replicates
need separate corpora.

The PlantDoc duplicate cleanup changes the §2 source hash. Use a fresh writer
path and the same new path for its readers. Keep earlier snapshots for their
original recipe.
