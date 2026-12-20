# Evaluation: what each number means and how to compare two models

Release-scoped numbers live in `docs/MODEL_HISTORY.md` (ledger and the comparison
contract) and `docs/ROADMAP.md` (open work, settled levers). This file is the method.

## The slices and what each one is for

| Slice | Drawn | Purpose | Never use it for |
|---|---|---|---|
| `holdout` | first, sha1 bucket of eval-eligible supplement `(source, plant_id)` groups under `HOLDOUT_PERMILLE` | measures improvement between releases; membership never changes | checkpoint selection, calibration |
| `val_realworld` | ratio 0.15, seed 2 | the ship gate | early stopping |
| `val_indomain` | ratio 0.10, seed 0 | early stopping and checkpoint selection | shipping decisions |
| `temperature_cal` | ratio 0.12, seed 3 | temperature T, OOD thresholds, served gate | anything else |
| `conformal_cal` | ratio 0.15, seed 1 | RAPS `q_hat` (fit half) and coverage audit (audit half) | anything else |
| `val_studio` | PlantVillage | lab-to-field transfer monitor | any decision |

Every split moves whole `(source, plant_id)` groups, so one plant never sits on both
sides. Train-only sources (`supplement_train_only`, `supplement_boundary`, third-party
Kaggle sets, PlantVillage) are in no split. The ratio splits are redrawn every run:
their rows differ between releases, so two releases' `val_realworld` numbers are not a
comparison.

## The ship gate (§6, classifier-only argmax on `val_realworld`, shipped graph, shipped TTA)

Fails the run when any holds: disease macro-F1 `< 0.70`, healthy bias `>= 1.50`,
healthy recall `< 0.70`, or a disease class at zero recall. It answers "is this model
broken", not "is it better". The served end-to-end numbers are printed beside it and
do not gate.

§6 also requires OOD benchmark v3 (`REQUIRE_OOD_BENCHMARK = True`). It checks
classifier-head scorch recall, non-plant acceptance, difficult-plant false
rejects and false fires, and false fires across all healthy families.
Rule A rounds each deployed head's 95% capture-family bootstrap bounds
outward to 0.01. Gamma and frontier use their own limits. Combined checks
the gamma teacher. Unmeasured modes, including both SigLIP variants, still
score v3 and report gamma references with `release_blocking: false`.

## Is B better than A

1. Pick rows neither model trained on: the holdout (both models must have trained with
   the carve), supplement rows with `first_seen_model_version` later than both, or the
   locked test set once it exists. `val_realworld` of either run is not eligible.
2. Score both bundles through the serving code on the same files:
   ```bash
   cd server
   python tools/paired_eval.py --bundle-a OLD/ --bundle-b NEW/ --eval-dir DIR \
       --manifest manifest.csv --served --run-bootstrap --out preds.json
   ```
   `--argmax` is a Stage-2 diagnostic and must not decide a swap. Predictions are
   matched by class name, so class order may differ.
   In served mode `preds.json` also carries one abstention reason per row
   (`abstention_reasons_a` / `_b`: `ood`, `image_quality`, `not_a_plant` or null),
   which `build_ood_benchmark --report` uses to split rejections by gate.
3. `tools/eval_bootstrap.py preds.json` resamples capture families (the `group_ids`
   that `paired_eval` writes) and applies one resample to both models.
4. Read the **difference** interval. An interval that includes 0 is no evidence,
   whatever the gap between the two point estimates. Report the per-class recall and
   precision deltas beside it: recall alone cannot tell a better class from one the
   model simply predicts more often.

Run-to-run noise at a fixed seed is about 2 points of macro-F1, and a 500-row slice
carries about ±4 to ±5 points of sampling error. A single-run gain under that is not a
result; repeat seeds or use the paired interval.

## Thin classes break the headline metric

Disease macro-F1 averages over the disease classes **present** in the slice, each with
equal weight. On supplement-only slices two classes are nearly absent (measured on the
v9 manifest, 2026-12): eval-eligible rows hold 6 `pests` and 2 `viral_disease` out of
2,312, and the predicted holdout (677 rows, 669 families) holds 4 `pests` and no
`viral_disease`. Four rows then carry one sixth of the metric.

Measured effect on a linear probe: the 7-class macro-F1 had a 95 % half-width of
±0.095, while the same predictions scored on the five well-supplied classes gave
differences resolvable at ±0.02. So on the holdout or any supplement-only slice:

- lead with accuracy, per-class recall and precision with CIs, and macro-F1 over the
  classes with real support (state which);
- quote the all-class macro-F1 with its interval and its class count, never alone;
- a `pests` or `viral_disease` claim needs `val_realworld`, where public sources
  supply those classes, or new eval rows for them.

## Calibration

- **Temperature.** One scalar T on `temperature_cal` NLL, from the shipped graph's
  logits under the shipped TTA, by LBFGS with a strong-Wolfe line search run to
  convergence. T never changes an argmax, so no accuracy metric moves with it; it
  moves confidences, the warnings that read them and the conformal sets.
- **Conformal (RAPS).** `q_hat` on the fit half, coverage measured on the audit half.
  A grid over alpha, lambda and k picks the smallest mean set size whose audit
  coverage clears `CONF_TARGET_COVERAGE` (0.90) plus two standard errors. The server
  advertises 0.90 only when `coverage_basis == 'audit_target'`; alpha is a search
  knob and `1 - alpha` is never the promise.
- **Coverage is a random variable of the calibration draw.** For split conformal at
  alpha 0.10 the realised coverage lies in this band for 95 % of calibration sets:

  | n calibration | band | half-width |
  |---|---|---|
  | 100 | 0.836 to 0.951 | 5.7 pp |
  | 200 | 0.856 to 0.938 | 4.1 pp |
  | 500 | 0.873 to 0.925 | 2.6 pp |
  | 1000 | 0.881 to 0.918 | 1.9 pp |
  | 2000 | 0.887 to 0.913 | 1.3 pp |

  An audit reading of 0.87 at n = 200 is inside the band and is not a broken model.
  The guarantee is marginal and assumes the calibration rows are exchangeable with
  production photos, which they are only roughly.
- Both are fitted on single-image probabilities while the server votes across crops.
  Treat served confidence as approximately calibrated, not exactly.

## OOD and the served gate

`not_a_plant` is a trained class, so a natural `not_a_plant` argmax is already a
rejection. The overlay gate adds a second route for junk that maps to a plant class.
It needs all three: detector confidence under 0.40, a classifier-side signal (the
embedding k-NN distance over its threshold when a bank ships, otherwise MaxLogit under
its floor), and no veto from the head (`P(not_a_plant)` at or above
`nap_head_mass_floor`).

Thresholds are fitted in §6 on the **served** statistic (vote members, the server's
crops) at `TARGET_PLANT_FPR = 0.05` on `temperature_cal` plants and written to
`classes.json -> ood.served_gate`. A threshold fitted on whole-image statistics does
not transfer to crops, which is why `ood.embedding.threshold` is provenance only. A
MaxLogit floor that does not separate plants from non-plants ships as `null`, and
`served_gate: null` serves with the overlay off. `tests/test_served_gate_mirror.py`
keeps the notebook's gate equal to `pipeline._decide_nap_route`.

## Reading a result honestly

- A point estimate without an interval is not a finding.
- Rows are not independent: burst shots, rotations and re-encodes of one capture are
  one family. Resample families, and count families when stating n.
- A benchmark of one species from one session measures that species and session.
- Label noise bounds what a metric can show: agent-judged rows are not ground truth.
- Before claiming a lever failed or worked, check `docs/ROADMAP.md` "Settled" and note
  which instrument judged it. A verdict from a superseded instrument is not settled.
