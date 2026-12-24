# The training notebook, section by section

`server/train_notebook.ipynb` is the only recipe. It fetches the data, trains both
stages, calibrates, runs the ship gate and writes the bundle. It runs on the user's GPU
(a rented machine such as vast.ai, Colab or a local card), never in an agent session.

Constants below are orientation. **Read the live value before relying on one:**
`scripts/nbtool.py grep "NAME"`. Edit with `nbtool.py edit` (exact replacements), then
`nbtool.py check` and the notebook tests.

## Map

| § | Cell | What it does | Knobs that matter |
|---|---|---|---|
| 1 | 2 | deps (floors only), `MODEL_VERSION`, `SEED`, `TRAIN_MODE`, GPU and machine preflight (worker sizing), clears the files it owns in `models/`, determinism helper, sidecar schema, loaders, credential helpers, Aqua export env + preflight | `TRAIN_MODE`, `HIRES_FINETUNE`, `MODEL_VERSION`, `SEED`, `CLASS_LOGIT_BIAS`, `INCLUDE_PHYSIOLOGICAL_CLASSES`, `DINOV2_REPO_REF`, `DATA_WORKERS`, `CORPUS_SNAPSHOT_MODE`, `CORPUS_SNAPSHOT_DIR`, `SERVED_PASS_WORKERS`, `S6_EVAL_PROVIDER`, `S6_GPU_PYTHON`, `S6_SERVED_BACKEND`, `AQUA_SKIP_DYNAMIC_RANGE`, `SERVE_VOTE` |
| 1 | 4 | Kaggle / HF credentials from the environment, hidden prompt as fallback, skipped for snapshot reads | `PROMPT_FOR_MISSING_TOKENS` |
| 2 | 6 | every fetcher, supplement routing, dedup, holdout + four ratio splits, hard gates, `source_inventory.json`, next manifest | `REQUIRE_SUPPLEMENT`, `SUPPLEMENT_MIN_ROWS`, `SUPPLEMENT_PREFLIGHT`, `HOLDOUT_PERMILLE`, `THRESH_TRAIN_*`, `STRICT_SOURCE_FLOORS`, `PURGE_KAGGLE_CACHE` |
| 3 | 8 | leakage audit, `data_manifest.json`, Stage 1 detector, backbone probe | §1 `S3_REUSE_DIR`, `DETECTOR_ARCH`, `TRAIN_DETECTOR_FROM_SCRATCH`, `DETECTOR_HELDOUT_ROOTS`, `DETECTOR_FITNESS_TOL` |
| 4 | 10 | loss, sampler, augmentation, backbone + LoRA + head, training loop | `TRAIN_RGB_CACHE`, `S4_COMPILE_BLOCKS`, `CROSS_SOURCE_SUPCON_WEIGHT`, `CROP_CONSISTENCY_WEIGHT`, `USE_REGISTERS`, `TRAIN_AUGMENTATION`, `USE_LORA`, `LORA_*`, `SOURCE_WEIGHTS`, `PRIOR_SOURCE_WEIGHTS`, `BATCH`, `HEAD_EPOCHS` |
| 5 | 12 | shared teacher export helper, combined distillation, FLOAT32 TFLite and Aqua OOD floor | §1 `KD_OVERLAP_DRIFT`, `KD_CACHE_VALIDATION`, `KD_TEACHER`, `KD_T`, `KD_ALPHA`, `KD_BETA`, `KD_EPOCHS`, `KD_PATIENCE` |
| 6 | 14 | ONNX export, INT8 + drift gate, temperature, conformal, OOD, served gate, ship gate, diagnostic, persist, manifests, served pass | §1 `S6_OVERLAP_CUDA_EVAL`, `USE_TTA_HFLIP`, `PREFER_FP32`, `WARN_DRIFT`/`FAIL_DRIFT`, `TARGET_PLANT_FPR`, `MIN_DISEASE_F1`, `REQUIRE_OOD_BENCHMARK` |
| 6b | 15 | pack `models/plantvision_<RUN_ID>.tar` (deploy files at the root, evidence under `analysis/`, `aqua/`) | none |
| 7b | 18 | live scan track temperature from labelled phone reports (skipped by default) | `LIVE_TRACK_PLAN`, `LIVE_TRACK_ALLOW_SMALL` |

`TRAIN_MODE`: `gamma` (ViT-S/14 at 336 px, server bundle only), `combined` (default:
gamma bundle + distilled aqua TFLite, the student at 224 px), `frontier` (ViT-B/14 at
336 px, server bundle). The mode names
the run; `classes.json -> model_family` names the artefact (`gamma` for both gamma and
combined). The server-only modes `siglip2_gamma` (B/32 at 256 px) and
`siglip2_frontier` (B/16 at 224 px) export gamma and frontier respectively.
They use pinned timm weights, attention pooling and mean and standard deviation
of 0.5 per channel throughout training, calibration and serving.

## What each section guarantees

**§1.** A run starts clean: the notebook's own files in `models/` are deleted, so a
failed run leaves nothing that looks like a bundle. Determinism is set by
`assert_determinism(phase)` and re-asserted at the top of §4, §5 and §6, because
Ultralytics turns it off when the detector finishes. The Aqua converter (TensorFlow
2.19 + onnx2tf 1.28.8) lives in its own CPython 3.12 env built with `uv`, and the whole
export path is tested on a throwaway student before any training.

**§2.** Every saved image has a JSON sidecar (`CropAnnotation`: `source`, `plant_id`,
rights, `capture_family_id`, `first_seen_model_version`). Order is the contract:
fetch all sources, dedup train (SHA-256, pHash within Hamming 6), carve the permanent
holdout (sha1 bucket of eval-eligible supplement groups), then `val_realworld` 0.15,
`val_indomain` 0.10, `temperature_cal` 0.12, `conformal_cal` 0.15. Splits move whole
`(source, plant_id)` groups from a sorted listing. PlantVillage and train-only sources
are in no split's `allowed_sources`. The supplement is required and fails loud; other
Kaggle sources fail soft, then the per-source floors catch a silent loss.
Immediately after applying the PlantDoc caps, §2 drops train images that match
the test set by SHA-256. It records the count and leaves the test set intact.

With a corpus snapshot, the writer freezes the **end of §2** after the gates.
It publishes the classification tree (including studio and empty directories),
detector box index, source inventory and next supplement CSV in one directory
rename. The manifest binds the recipe, source list, revisions, counters and
writer run ID. Its corpus digest is SHA-256 of a canonical JSON index keyed by
relative path, with size and SHA-256 per file and null for directories. A reader
checks the recipe and every staged file, replaces train and val, restores the
fetch state and reruns the same class, group, supplement and source checks and
rights report. Any mismatch stops the run. There is no top-up or fetch fallback.
§3 still audits leakage and seals the **post-pruning** classification digest.
Both `data_manifest.json` and `run_manifest.json` carry `corpus_snapshot` with
`mode`, `digest` and `written_by_run`. The latter two are null in off mode.

Keep `SEED` fixed. It drives Kaggle folder sampling, PlantDoc, PlantVillage,
MPLD, Open Images and COCO hard-negative draws. Train dedup keeps the first
sorted match, holdout uses a fixed hash bucket, and the ratio draws use
seeds 2, 0, 3 and 1 in the order above. Those fixed choices cannot undo a
change in the source caps.

**§3.** Held-out near-duplicates of train rows are dropped from the held-out side;
for the holdout the train side is pruned instead, so the holdout never changes. The
default `DETECTOR_ARCH='yolov8n'` trains a fresh detector with `S3_REUSE_DIR = ''`.
The experimental `dfine_n` stops after dataset preparation for the separate
`tools/detector_lab/` trial. Photos that the
classifier holds out in a split scored through the detector go to detector validation.

For repeated arms on one trusted worker, set §1 `S3_REUSE_DIR` to the same private
local directory, e.g. `/content/cache/s3`, outside the snapshot, data and outputs.
Run the complete cells with source available. §3 always rebuilds the automatic
dataset. It checks the ordered image and label bytes, normalised YAML, effective
settings, source, versions, device, seed, ordered probe rows, class indices,
transforms and actual model weights. A supplied detector YAML always trains fresh
because it can reference external data. An automatic batch reduction prevents
publication under the original batch size.

A miss publishes a complete directory by rename. `READY` holds the SHA-256 of
`stage.json`, which binds both detector files, the probe curve, diagnostics,
PlantDoc parents and final RNG states. A partial or damaged entry triggers
training. A hit copies and rechecks the files, replays the probe warnings and
restores Python, NumPy and torch CPU and CUDA streams. §6 checks the parents
again before served RAPS. Each consumer keeps its own run ID. Compare `section3`
in the run manifest and model card for origin, producer, key and digests.
Check `s3_dataset_build`, `s3_lookup` (when enabled), `s3_detector_train`,
`s3_export` and `s3_probe` in the run log. Skipped work records zero seconds.

**§4.** Backbone frozen; LoRA (rank 16, alpha 32, dropout 0.05) on `attn.qkv`,
`attn.proj`, `mlp.fc1`, `mlp.fc2` of the last 8 blocks at `LORA_LR`; head
`LayerNorm → Linear → GELU → Dropout → Linear` at `HEAD_LR`. Loss is logit adjustment
(τ 0.5) + label smoothing 0.05 with a source-weighted prior. The source-weighted
sampler is on, the class-balanced one is off, and they cannot be combined. Early stop
on `val_indomain` disease macro-F1. Augmentation keeps serving geometry
(`Resize(int(IMG * 1.05))` then `RandomCrop(IMG)`): no RandomResizedCrop, no erasing.
`CROSS_SOURCE_SUPCON_WEIGHT=0.0` keeps the standard objective. A positive
weight requires LoRA and adds a training-only projection of the head's input
embedding. The separate `CROP_CONSISTENCY_WEIGHT=0.0` experiment adds a
second crop view only at positive weight and cannot run with SupCon.
The run manifest, model card and metrics record the objective.

§1 `TRAIN_RGB_CACHE=True` lets fork workers share the exact PIL RGB output of
the first resize. Each resolution starts a fresh temporary file in the run
directory. Allow disk for twice the square RGB footprint per photo on average
plus 2 GiB free. Workers append actual sizes on demand and publish only complete
writes. Failures print and log a reason and use live images. Random transforms
still run on every draw. Combined reuses the file through KD if sample order
matches. The last consumer truncates and closes it before export.

§1 `S4_COMPILE_BLOCKS=True` (default since 2026-12-18; `False` keeps training
eager) compiles the post-PEFT block forwards with `fallback_random=True` for training steps only.
Evaluation, restoration and export stay eager. On compiler failure, the step
clears partial gradients, restores RNG state and retries eagerly before AdamW.
Check the run log for fallbacks. The model card and run manifest record all
four requested §4/§5 execution options under `training_execution`.

For the standard Frontier objective at 336 px, §4 splits each sampled batch
of 128 into four consecutive microbatches of 32. Each contributes its share of
the mean loss. Clipping, AdamW and the LR schedule advance once per valid batch.
Dropout draws and floating-point reductions can differ from one physical batch.
SupCon and crop consistency keep whole batches and may need more memory.
Gamma, combined, SigLIP and the 224 control keep their usual updates.

§1 `HIRES_FINETUNE = None` keeps one stage. To follow the 224 winner with three
336 px epochs, use `tools/remote_runs/hires_frontier_336.py`. It sets the base
size to 224 and requests `img_size=336`, `epochs=3`, `lr_scale=0.1` and
`params='head+lora'`. Only server-only DINOv2 modes support this continuation.
The optional `'head'` policy freezes the learned adapters. §4 rebuilds loaders
with the same sampler, resets AdamW, warmup/cosine and patience, and compares
the restored base at epoch zero with later epochs on 336 px `val_indomain`.
Ties keep the earlier weights. Export and calibration use the final size even
if epoch zero wins. See `training_objective.hires_finetune` for both winners.

**§5.** Student trained with soft-target KL (T 3), hard CE and a cosine feature term
to the teacher's CLS embedding, on a class-balanced sampler. Checkpoint chosen on
all-class macro-F1 of `val_indomain` at the served view. Export is ONNX then onnx2tf:
exactly one FLOAT32 TFLite, input `[1,H,W,3]`, parity with the torch student on CPU.
INT8 collapses this student and FLOAT16 needs a delegate; neither is a fallback. The
run aborts if the Aqua artefact fails.

§1 `KD_CACHE_VALIDATION=True` retains ordered CPU batches after the first
validation (about 0.56 MiB per 224 px FP32 input). A zero-worker DataLoader
replays them with the same iterator seed draw and short final batch each epoch.
`KD_TEACHER='merged_compile'` (default since 2026-12-18) distils from a separate
merged copy of the frozen §4 teacher with compiled blocks. `'merged'` merges
without compiling, and `'original'` uses the §4 teacher itself. The original
remains available for §6. Merging and compilation change results only by float
rounding: on 2026-12-18 combined-336-fast (both on) matched #32 (both off) on
the same corpus and seed: holdout accuracy 0.900 vs 0.900, served disease F1
0.896 vs 0.898, ship gate passed, in 97 instead of 138 minutes. Frontier has
not had a full compiled run yet: check its holdout against an eager run.

§1 `KD_OVERLAP_DRIFT=False` keeps export after KD. With it enabled for
combined, §5 deep-copies the restored teacher, merges on the original device,
then builds both graphs privately and restores Python, NumPy and torch CPU
and CUDA RNG states before student initialization. A fresh CPU process runs
the two drift passes with the original dataset, ordered batches and collator.
Its CPU affinity reserves eight CPUs for loaders and one for the main process,
with at most three CPUs for drift. ORT session options stay unchanged.

Admission checks MemAvailable and cgroup headroom before export and launch.
Allow 37 GiB available for a conservative 27 GiB drift budget, 4 GiB each
for queued pairs and pinned copies, and 2 GiB extra. Check for 5 GiB free
in `/dev/shm` too. §5 kills and reaps unfinished work. §6 verifies SHA-256
of both graphs, the ordered image bytes, labels and batches, the recipe
including teacher identity, and the result file. Reuse lasts for one §6
execution. Any miss runs the usual export and CPU drift.

**§6.** Everything is fitted on the graph that ships and through the TTA mode that
ships. Order: export → INT8 → drift gate → temperature → conformal → OOD → served gate
→ ship gate → diagnostic → persist → manifests → served pass.
§1 defaults to `S6_EVAL_PROVIDER='cpu'`. The optional `'cuda_fp32'` normally
starts a separate GPU interpreter after CPU precision selection and requires
seeded bulk and served parity checks. See `server/tools/remote_runs/README.md`.
With §1 `S6_OVERLAP_CUDA_EVAL=True` (default off), Frontier with a declared
vote runs those same checks first. While CPU drift runs, the admitted worker
collects raw temperature, conformal and audit rows, both embedding splits
and final indomain, studio and holdout batches. Only an FP32 winner uses
them. A failed trial or INT8 winner discards the cache and follows ordinary
provider selection. Fitting, gates and the post-ship diagnostic stay in order.

Both experiments record requested and effective use, fallback reason and
overlap seconds under `overlaps` in the model card and run manifest.
Check `kd_overlap_drift` and `s6_overlap_cuda_eval` phases with suffixes
`_start`, `_end` and `_fallback` in the run log. `kd_overlap_drift_usage`
samples CPU seconds and RSS for the main and child processes. Compare
same-seed outputs, gate decisions and total wall time on the same host.
Overlapping seconds alone cannot establish a speedup.

Declared votes always reuse the selected CPU drift batches and keep
served temperature outputs in RAM for the gate subset. The gate recomputes
member probabilities at the fitted temperature and uses the same weighted
vote. The single-frame embedding bank still has its own pass.
`SERVED_PASS_WORKERS=1` runs serial inference with decode and letterbox
ahead. Set 0 for automatic sizing or 2–4 for fixed photo concurrency. The
Frontier run specs set 0. For the undeclared vote, 1 with CPU retains the
original independent inference passes. `S6_SERVED_BACKEND` independently
allows an opt-in parity trial of bounded CPU pools or static YOLO on CUDA.
The default `SERVE_VOTE`,
`area_weighted_mean` with frame weight 1.0, weights crops by unpadded frame area,
seals the rule in `classes.json` and refits on the served views. `None` restores
single-image calibration and the undeclared equal vote.
See `evaluation.md` and `serving.md`.

## Making a change

- **One knob per run.** Run-to-run noise at a fixed seed is about 2 points of macro-F1;
  two changes in one run cannot be told apart.
- **A recipe change that moves shipped numbers bumps `MODEL_VERSION`**, unless the
  current version has not produced a bundle yet (check `docs/ROADMAP.md`). The version
  also drives supplement routing (`first_seen_model_version`), so do not bump it casually.
- **Add a class:** `CLASSES` (§1, alphabetical is the logit order), a source in §2 with
  a floor in `THRESH_TRAIN_PER_CLASS`, a content card in `server/diseases_data.py` (EN
  and RU), `classifier.DEFAULT_CLASS_NAMES`. The server refuses a bundle whose class
  list does not match the ONNX head, so old and new bundles are not interchangeable.
- **Add a data source:** a fetcher that writes sidecars with a real `plant_id` (the
  photo or the plant, not the file), then decide: eval-eligible (add to every
  `make_*_split` `allowed_sources`) or train-only (add to none). Give it a
  `SOURCE_WEIGHTS` entry and a `REQUIRED_SOURCE_FLOORS` entry. Check it against the
  deny-lists first (`data.md`).
- **Switch backbone family:** `TRAIN_MODE`, or `USE_REGISTERS` for DINOv2. A backbone outside
  the supported modes needs a loader and a licence check (`lab-notes.md`).
- **Change input resolution:** `TRAIN_MODES[mode]['img_size']` in §1, a multiple of
  the mode's patch size (14 for DINOv2, 32 or 16 for SigLIP 2). §4, §6 and the bundle read it as `IMG`, the server reads it
  from `classes.json`, and the student keeps its own `STUDENT_IMG` (§6 evaluates the
  Aqua TFLite at its graph's own input size). Training memory and serving latency grow
  with the token count, about 2.25 times from 224 to 336; §1 sizes the `/dev/shm`
  share per data worker from the largest stage's size.
- **Ablation:** one arm differs in one knob, same seed, same corpus, scored with
  `tools/paired_eval.py` then `tools/eval_bootstrap.py`. `TRAIN_AUGMENTATION = 'off'`
  is the wired example and seals its own profile name in `run_manifest.json`.

## Tests that read the notebook

`tests/test_data_invariants.py` (string and regex pins on recipe invariants),
`test_notebook_determinism.py`, `test_notebook_holdout.py`, `test_notebook_supplement.py`
(these execute notebook code against synthetic folders), `test_served_gate_mirror.py`
(the §6 gate must equal `pipeline._decide_nap_route`), `test_training_boundary.py`,
`test_build_ood_benchmark.py`. A notebook edit that changes behaviour gets a test that
executes the changed block; a string pin is the fallback.

## Running it

- **Target machine:** one rented GPU container (vast.ai, a PyTorch image with
  Jupyter): RTX 4090 (24 GB) or RTX 5090 (32 GB), about 32 GB RAM, 100 GB disk, 12 or
  more vCPUs. Nothing in the notebook imports a hosted-notebook SDK.
- **On a rented GPU box:** `server/tools/remote_train.py` drives the box through its
  Jupyter server: `setup`, `secrets`, `launch NAME [--edits SPEC]`, `tail`, `wait`,
  `fetch`. A run is the notebook plus one spec from `server/tools/remote_runs/`
  (the `nbtool.py edit` format), executed there by papermill in its own directory;
  the spec and the commit are stored beside the bundle as `edits.json`. TLS is
  always verified: against `JUPYTER_CA_BUNDLE`, or against the box's own
  certificate (`JUPYTER_PINNED_CERT`) once its fingerprint was confirmed on the box.

- **One corpus for several runs.** Leave §1's `CORPUS_SNAPSHOT_MODE = 'off'`
  for the ordinary rebuild. To share, set `CORPUS_SNAPSHOT_DIR` to an unused
  private absolute path outside run data, model and cache directories. Set
  `CORPUS_SNAPSHOT_MODE = 'write'` on one production run. Wait for §2 to print
  the digest, then use `'read'` with that directory in separate working
  directories. Keep `MODEL_VERSION`, `SEED`, data constants and the whole §2
  code cell identical. Run the entire cell in IPython or compile it from its
  own source file so its SHA-256 can be checked. With papermill and ipykernel,
  §2 can also recover the cell from the current execution request if the
  compiler cache is empty. A writer refuses an existing
  destination. Protect the snapshot like the private supplement.
- Readers hardlink classification files when possible and copy across devices.
  Treat linked files as immutable. The pruning passes unlink files and the
  detector gets writable copies. §3 still loads the full PlantDoc photos at
  the saved HF commit, and §6 runs its separate benchmark download. Check
  both the shared digest and §3's `classification_sha256` before comparing arms.
- **Optional download cache.** Set `PLANTVISION_SHARED_CACHE` to a shared
  directory for COCO archives and extraction, Open Images CSVs and MPLD.
  The default is each run's `data_v2/`. Concurrent misses may duplicate work.
  Downloads and extraction publish by atomic rename. This setting alone
  does not freeze live sources or change the Kaggle and HF library caches.
- **Needs:** CUDA GPU, `KAGGLE_API_TOKEN` for an account that can read the private
  supplement on fresh builds (§2 checks the manifest before fetching sources).
  Snapshot reads skip the prompts and §2 needs no network or credentials.
  A full run needs network for iNat, HF, COCO, Zenodo,
  GitHub and `dl.fbaipublicfiles.com`. Tokens come from the kernel's environment; the
  credentials cell asks with hidden input for a missing one and writes nothing to disk.
  An unattended run (nbconvert, papermill) exports them in the launching shell and sets
  `PROMPT_FOR_MISSING_TOKENS = False`.
- **GPU fit.** The December CPU memory measurements in the lab notes used
  224 px. Frontier at 336 targets a 22.5 GB L4 or 24 GB RTX 4090 with bf16
  and four microbatches. Check `frontier_epoch`, `gamma_epoch` or `combined_epoch`
  in the run log for training and evaluation time, loader wait within training
  (`loader_wait_s`) and peak allocated and reserved GiB. Validation keeps
  batch 128 without gradients. The detector starts at batch 128 and 640 px.
  Ultralytics may halve its batch on a first-epoch out-of-memory error.
- **Machine preflight (§1).** In a container `os.cpu_count()` and `psutil` describe the
  host, so §1 reads the scheduler affinity, the cgroup CPU quota and memory limit,
  `/dev/shm` and the free disk, prints them, and sizes the worker pools:
  `EVAL_WORKERS` (train and eval loaders: half the usable cores, at most 12) and
  `WORKER_CEILING` (detector and distillation, each also capped at 8). It stops the run
  when `/dev/shm` cannot hold two workers' batches (Docker's default is 64 MB and ends
  in "Bus error" in §3) or the disk has under 10 GB free, and warns under 40 GB disk,
  24 GB RAM or 16 GB VRAM. A first run writes about 30 to 40 GB (an estimate from the
  source sizes, not measured). Lab notes hold the loader memory measurement.
- **Worker count is part of a comparison.** The train loader seeds its augmentations
  per worker, so two same-seed runs on different worker counts differ. Run both arms of
  an ablation on the same machine type, or set `DATA_WORKERS` to the same number in
  both. Numbers from a different card are not bitwise comparable either way.
- **Everything is written beside the notebook** (`data_v2/`, `models/`,
  `.aqua_export_env/`). Copy `models/plantvision_<RUN_ID>.tar` off the machine before
  the instance is destroyed.
- **A local card newer than the wheel** (RTX 50-series is `sm_120`): install a torch
  build for it before running; §1 stops with the fix if the wheel does not match.
- **Python 3.14 kernels:** DataLoader workers are forced to `fork` (`MP_CONTEXT`),
  because datasets defined in cells cannot be pickled into a forkserver worker.
- **After the run:** `python tools/verify_bundle.py <extracted dir>`, then score against
  the deployed bundle (`evaluation.md`), then add the ledger row in
  `docs/MODEL_HISTORY.md` and update `docs/ROADMAP.md`.

## Known limits (need a GPU run to change safely)

- iNat groups are per observation, not per observer, so one person's plant can sit on
  both sides of a split.
- Temperature and conformal are fitted on single-image probabilities; the server votes
  across crops. The served gate is the only threshold fitted on the served statistic.
- The conformal audit fold is also what the grid search selects on, so its coverage is
  slightly optimistic. Small-sample coverage bands are in `evaluation.md`.
- The ship gate is classifier-only on whole images; the served numbers are reported
  beside it, not gated on.
- §5's export goes through torch's default exporter (dynamo since torch 2.9) while §6
  pins the legacy one (`dynamo=False`). Both are tested by the run itself; a torch
  upgrade can change either.
