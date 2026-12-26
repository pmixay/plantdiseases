# Data: sources, the supplement, collection rounds, production photos

The full protocol and its history are in `docs/DATASET_LABELING_PLAN.md`; the source
table is the notebook's §2 header. This file is what to keep in your head.

## Rules that protect every number

1. **The group is `(source, plant_id)`**, and a capture family (burst shots, crops,
   re-encodes of one plant in one session) is one group. Splits move groups, bootstrap
   resamples families, targets are counted in families.
2. **A row is graded on only when it says so.** Anything without an explicit
   `eval_ok` + `never` record trains. Nothing becomes evaluation data by accident.
3. **Never rename or move a published supplement file, and never add a
   `capture_family_id` to a published row.** The holdout hashes `(source, plant_id)`;
   both change it and silently redraw the instrument.
4. **Reference sets are never data.** The OOD benchmark, and every public dataset it
   was built from, are denied inside `_kaggle_download` (`KAGGLE_BENCHMARK_SLUGS`,
   `KAGGLE_DENY_SLUGS`, `KAGGLE_DENY_FOLDERS`). A clean pHash gate against the
   benchmark does not prove independence: a re-upload of the benchmark's source
   passes it. Deny at the branch a leaked folder belongs to.
5. **A lister that truncates proves nothing.** Use `tools/kaggle_inventory.py`
   (raises instead of capping) before concluding a source has no usable folder.

## Source roles

| Role | Sources | In splits |
|---|---|---|
| eval-eligible | `supplement` (`eval_ok` rows), `plantdoc`, `inat`, `inat_pest`, `doctorp`, `doctorp_pepper`, and the `not_a_plant` sources `coco`, `inat_animalia`, `openimages_indoor`, `coco_hard_partial_plant`, `inat_hard_greentexture` | every ratio split |
| train-only | `supplement_train_only`, `supplement_boundary`, `kaggle_ornamental`, `kaggle_houseplant`, `kaggle_species`, `mpld`, `inat_physiological` (free-text queries) | none |
| monitor | `plantvillage`, capped in train | `val_studio` only |

The four `make_*_split` calls share one `allowed_sources` set; read it with
`nbtool.py grep "allowed_sources"` before relying on this table. Each source
has a sampler weight (`SOURCE_WEIGHTS`), a prior weight (`PRIOR_SOURCE_WEIGHTS`) and a
row floor (`REQUIRED_SOURCE_FLOORS`, enforced under `STRICT_SOURCE_FLOORS`): a source
that silently returns nothing stops the run instead of shipping a thinner model.

## The supplement

Private Kaggle dataset `maxayyt5/houseplant-disease-eval-supplement`: class folders
plus `manifest.csv`. Required (`REQUIRE_SUPPLEMENT`), checked in the first minute of §2
(`SUPPLEMENT_PREFLIGHT`: readable, and at least `SUPPLEMENT_MIN_ROWS` rows, which
catches a stale upload).

| Column | Effect |
|---|---|
| `filename`, `class` | required; the class must match the folder |
| `split_hint` | `eval_ok` or `train_only` |
| `first_seen_model_version` | `never`, blank, or a version. A row first seen at or before the running `MODEL_VERSION` trains |
| `hn_kind` | `boundary` rows are train-only at their own weight; `texture` / `generic` are hard negatives |
| `capture_family_id` | the group; a family with any training member trains as a whole |
| `filter_verdict` | from `filter_supplement.py`; non-`keep` rows are skipped, `bench_leak` and `phash_mismatch` stop the run |
| `<name>.txt` beside the photo | YOLO leaf boxes for Stage 1 |

A photo with no manifest row loads train-only from its folder. After a run,
`analysis/supplement_manifest_next.csv` in the tar is the manifest with
`first_seen_model_version` stamped on the rows that run trained on: publish it as the
next revision's `manifest.csv`.

## A collection round

`server/tools/dataset_round.py` runs the round; agents do the judgement steps from the
contact sheets and briefs it writes.

```
harvest -> screen -> sheets + brief triage -> sheets + brief review
        -> boxes draft / edit / export -> merge -> build
        -> filter_supplement.py -> publish (kaggle datasets version)
```

- `screen` drops only objective defects (unreadable, small, under the server's blur
  floor, near-duplicate in the batch, in a reference corpus or in the benchmark) and
  exits non-zero on a benchmark hit or a synthetic-cap breach.
- `merge`: agreed real photos become `eval_ok`, disputed ones `train_only` with capped
  confidence, one family per plant or source page.
- `filter_supplement.py --root SUPP --bench BENCH --out REPORT` re-checks the built
  tree on the actual bytes and writes the verdict column. Copy its CSV over
  `manifest.csv` before publishing.
- Count the result in families per class against the targets in the labeling plan
  before publishing. The thin eval classes are the first target (`evaluation.md`).

Labels from agents are judgements, not ground truth: two reviewers, disputes train
only, and the locked test set (two human adjudicators) is the instrument that can
settle a close call.

## Production photos

- **Capture** is off unless `TRAINING_CAPTURE_ENABLED`, needs the user's consent, and
  runs after the response. Only a detector-backed leaf crop is stored, re-encoded with
  no metadata, at most 1024 px. Abstentions are never stored. Confident non-disease
  results are sampled (`TRAINING_HEALTHY_KEEP_RATE`), with a per-class daily cap and a
  retention window.
- **`training_store.py`** has no account, actor, device, IP, filename or free-text
  column. A 256-bit receipt links a feedback tap to a sample for 30 days; only its
  hash is stored.
- **Review state:** `auto_yes` when the conformal set is exactly the predicted class
  (or confidence at or above `TRAINING_CONF_HIGH` when conformal is not trusted),
  else `pending`.
- **Feedback** labels come from `feedback_labels.py`: in-head classes follow
  `classifier.DEFAULT_CLASS_NAMES`; out-of-head ones (`edema`, `sunburn_or_scorch`,
  `other`, `is_a_plant`) are stored with `out_of_head` and feed retraining only.
  `is_a_plant` is the "the rejection was wrong" signal.
- **Export:** `tools/export_training_bundle.py --output-dir DIR` is the one path from
  production to training. Labels ride along as hints; near-duplicates share a
  `capture_family`. `tools/analyse_training_data.py --db training.db` is a read-only
  inventory and overconfidence report.
- **Fold-in contract:** the model never grades or calibrates on its own confident
  calls. `auto_yes` rows are train-only; evaluation rows need an independent judge.
  Exported photos enter the supplement through a normal collection round.
