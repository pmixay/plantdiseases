---
name: houseplant-disease-ml
description: >-
  ML playbook for PlantVision, the recognition system of the PlantDiseases
  houseplant-disease project (the `plantdiseases` repo). Use this WHENEVER the
  task touches: the training notebook (`server/train_notebook.ipynb`); the
  two-stage pipeline (YOLOv8n leaf detector, then frozen DINOv2 + LoRA + MLP
  head); the model families (aqua / gamma / frontier) or the distilled phone
  student; training, evaluation, calibration (temperature, RAPS conformal),
  the OOD and blur gates, or the ship gate; ONNX / TFLite export and INT8;
  comparing two models; the `server/models/` bundle and `bundle_manifest.json`
  or why the server will not boot; the supplement dataset, a collection round,
  or production photos feeding retraining; choosing a backbone or reading a
  metric. Trigger even when only a sub-piece is named ("add a disease class",
  "INT8 drift", "why is macro-F1 down", "conformal coverage", "classes.json
  mismatch", "is this improvement real", "can we use DINOv3") without naming
  the project. Prefer this skill's discipline over ad-hoc ML reasoning
  anywhere in this codebase.
---

# PlantVision ML

PlantVision turns one phone photo of a houseplant into a diagnosis or an honest
"not sure". Stage 1 finds leaves (YOLOv8n, one class). Stage 2 classifies each crop
(frozen DINOv2 ViT with LoRA adapters and an MLP head), votes across crops, then
calibrates: temperature, a conformal prediction set, and a three-signal
out-of-distribution gate. Three families share that recipe: `gamma` (ViT-S, server
default), `frontier` (ViT-B, opt-in), `aqua` (MobileNetV3-Small distilled from gamma,
runs on the phone).

Nine classes, alphabetical, logit index i is name i: `gray_mold_botrytis`, `healthy`,
`leaf_scorch_underwatering`, `leaf_spot`, `not_a_plant`, `nutrient_deficiency`,
`pests`, `powdery_mildew`, `viral_disease`. `pests` merges mealybugs and scale,
`leaf_spot` merges fungal and bacterial: neither pair separates on a phone photo.
`not_a_plant` is a trained rejection class. The source of the list is
`classifier.DEFAULT_CLASS_NAMES`.

The harm to avoid is a **confident wrong diagnosis**: a healthy plant called sick, or
a diagnosis for a blurred frame or a non-plant. That is why precision, abstention and
calibration outrank raw recall everywhere in this project.

## Where the truth is

Code first, then the docs, then this skill. When they disagree, the code is right and
the other two need fixing.

| Question | Source |
|---|---|
| What does the recipe do | `server/train_notebook.ipynb`, read through `scripts/nbtool.py` |
| What does serving do | `server/pipeline.py`, `detector.py`, `classifier.py`, `conformal.py`, `ood.py`, `bundle.py` |
| What is open, what is settled | `docs/ROADMAP.md` |
| What each release measured, how to compare | `docs/MODEL_HISTORY.md` |
| Dataset protocol and history | `docs/DATASET_LABELING_PLAN.md` |
| Version-agnostic model description | `server/models/MODEL_CARD.md` |

Release numbers (versions, metrics, row counts) belong in the ROADMAP and the ledger,
not here. This skill holds method, and `references/lab-notes.md` holds dated
measurements with their instrument.

## Hard limits

- **No training, distillation or export on the session's own machine.** There is no
  GPU here and no project artefact is produced here. Edit the notebook and the
  pipeline, test them, and hand the user the cells to run, or, when the user gives a
  GPU box to use, run the notebook there with `server/tools/remote_train.py`
  (`references/notebook.md`, "Running it"). CPU-only screening on public pretrained
  weights in a scratch directory is allowed when the user asks for experiments
  (`scripts/backbone_probe.py`); its results are hints, never release evidence.
- **The notebook is the only recipe.** No side scripts that train, no hand-edited
  bundle, no artefact copied between runs. A bundle is what one run wrote.
- **Model artefacts are never committed.** The server boots only on a manifest-bound
  bundle and has no fallback.
- **Privacy.** Training photos are consent-gated, de-identified crops with no account,
  device or free-text data. Do not add a column or a log line that weakens that.

## Find your task

| Task | Read | Then |
|---|---|---|
| Change training, add a class or a source, run an ablation | `references/notebook.md` | `nbtool.py edit` + `check`, notebook tests |
| "Is model B better", ship or not, a metric moved | `references/evaluation.md` | `paired_eval.py --served`, `eval_bootstrap.py` |
| Calibration, conformal coverage, OOD thresholds | `references/evaluation.md` | fit on the shipped graph, served statistic |
| Server will not boot, bundle errors, export, INT8, aqua | `references/serving.md` | `tools/verify_bundle.py models/` |
| A pipeline threshold or warning | `references/serving.md` | change with the notebook, ship a new bundle |
| New photos, a collection round, the supplement manifest | `references/data.md` | `tools/dataset_round.py`, `filter_supplement.py` |
| Production feedback into retraining | `references/data.md` | `tools/export_training_bundle.py` |
| Which backbone, which lever next, what was already tried | `references/lab-notes.md`, ROADMAP "Settled" | one knob, one run |

## The discipline

1. **Split by plant, resample by capture family.** Photos of one plant or one burst
   are one observation. A random split or a row-level bootstrap overstates everything.
2. **Each slice has one job.** `val_indomain` stops training, `val_realworld` gates
   shipping, `temperature_cal` and `conformal_cal` calibrate, `holdout` measures
   improvement. A slice used for two jobs stops measuring the second.
3. **A difference needs an interval.** Compare two models on the same rows with the
   paired bootstrap and read the difference interval. A gap inside the noise (about 2
   points run to run, more on small slices) is not a result, in either direction.
4. **Fit on what ships.** Temperature, conformal and OOD thresholds are fitted on the
   exported graph, through the shipped TTA, on the statistic the server computes.
   Refit after any change to the graph, the quantisation or the preprocessing.
5. **Say "not sure" honestly.** Postprocessing warns and abstains; it never replaces
   the argmax with a class the model did not pick. Coverage is advertised only when an
   out-of-sample audit backs it.
6. **One knob per run**, against a same-seed baseline on the same corpus. Two changes
   in one run cannot be told apart, and the run costs GPU hours either way.
7. **A benchmark is not data.** Anything used to grade is denied as a source, along
   with the datasets it came from.
8. **Record the instrument with the number.** Which slice, which stage (classifier
   only or served), how many families. A number without its instrument cannot be
   compared with the next one, and several past conclusions were withdrawn for
   exactly that reason.
9. **Fail loud.** A missing source, a stale upload, a leaked duplicate or a mismatched
   bundle stops the run or the boot. Never add a silent fallback around one.

## Working on the notebook

```bash
python .claude/skills/houseplant-disease-ml/scripts/nbtool.py list
python .claude/skills/houseplant-disease-ml/scripts/nbtool.py grep "HOLDOUT_PERMILLE"
python .claude/skills/houseplant-disease-ml/scripts/nbtool.py dump /tmp/nb   # then Read / sed with real line numbers
python .claude/skills/houseplant-disease-ml/scripts/nbtool.py edit edits.py  # exact replacements, all or nothing
python .claude/skills/houseplant-disease-ml/scripts/nbtool.py check
cd server && pytest tests/test_data_invariants.py tests/test_notebook_*.py \
    tests/test_served_gate_mirror.py tests/test_training_boundary.py -q
```

The cells are thousands of lines long: never read the notebook whole and never
rewrite a code cell to change a few lines. A behaviour change gets a test that
executes the changed block (the notebook tests show how). Keep the section headers in
step with the code; they are what the user reads before pressing Run.

## The loop for a model change

1. Check `docs/ROADMAP.md`: is this open, settled, or waiting on an instrument.
2. Make the change in the notebook (and the pipeline, if serving changes), with tests.
3. Tell the user which mode to run, what to watch in the output, and what result would
   count as success before they spend the run.
4. After the run: `verify_bundle.py` on the extracted tar, then the paired comparison
   against the deployed bundle on rows neither trained on.
5. Write the ledger row in `docs/MODEL_HISTORY.md` with the instrument, update the
   ROADMAP, and add anything reusable to `references/lab-notes.md` with its date.

## Files

- `references/notebook.md`: section map, guarantees, how to make each kind of change,
  how to run it and on what hardware, known limits.
- `references/evaluation.md`: slices, ship gate, model comparison, thin-class trap,
  calibration, conformal coverage bands, the OOD gate.
- `references/serving.md`: request path and thresholds, bundle contract and boot
  triage, export and quantisation, families.
- `references/data.md`: source roles, supplement manifest, collection round,
  production photos and privacy.
- `references/lab-notes.md`: dated experiments and research: backbone screen, licences,
  tooling versions, levers worth a GPU run and the ones that are not.
- `scripts/nbtool.py`: notebook navigation and safe editing.
- `scripts/backbone_probe.py`: CPU linear-probe screen for a candidate backbone.
