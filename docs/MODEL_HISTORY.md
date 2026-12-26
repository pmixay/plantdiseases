# PlantVision — model history ledger

**What this is.** Every archived gamma/aqua bundle the maintainer still holds, in
training order, with the numbers read straight out of each archive's own
`model_card.json` / `training_metrics.json` / `classes.json` / `conformal.json` /
`temperature.json` / `run_log.jsonl` (extracted 2026-09-21; nothing here was
re-scored). It exists so a version-over-version question can be answered from
one table instead of fifteen downloads. `docs/ROADMAP.md` stays the home of
*open* work; this file is the record of what each run measured and why the
numbers moved.

**Read the numbers with these three rules or not at all.**

1. **`val_realworld` is re-drawn every run.** It is a seeded ratio split over
   whatever corpus that run had, so its composition drifts with every data
   change (support per class below moves by ±30 % between adjacent runs). At
   n≈2k the sampling noise on disease macro-F1 is ≈±0.04–0.05, and two runs of
   an identical config at `SEED=0` differed by 2 pp on `val_indomain`. A
   cross-version delta smaller than that is eval-set drift plus run noise, not
   a model change. Only per-class moves larger than ~0.1, and moves that repeat
   across precision *and* recall, are read as real below.
2. **Only 2.7.2 carries a never-trained slice.** The permanent holdout
   (`HOLDOUT_PERMILLE = 300`, sha1 bucket over `(source, plant_id)` of the
   supplement's `eval_ok` rows) first exists in 2.7.2. Every earlier bundle
   trained on those rows, so the holdout number is comparable *forward* to
   2.8.x, never backward. See "How to compare two releases".
3. **The out-of-domain sentinel numbers quoted in older docs are not in the
   archives.** None of the fifteen `model_card.json` files carries an
   `ood_benchmark` block; those scores were produced outside the notebook and
   the 2026-08-23 audit found them non-independent (one species, one session,
   pseudo-replicates, mixed served/argmax instruments). They are cited here only
   as the *reason a release was rejected*, never as a measurement.

None of the fifteen pre-2.7.5 archives carries `bundle_manifest.json`,
`data_manifest.json` or `run_manifest.json`, so **none boots on the current
strict server**. They remain valid as `tools/paired_eval.py --argmax
--allow-legacy-unbound` diagnostic inputs. **2.7.5 (row 16, added 2026-10-05)
is the first manifest-bound archive**: it passes `tools/verify_bundle.py` and
boots the current server unmodified. **Rows 17 to 35 (added 2026-12-16 to
2026-12-18) are the 2.7.6 experiment batch on dataset v9**. Rows 17 to 34 are
manifest-bound experiment arms and row 35 is the deployed frontier. Row 21
(`default-r`) is the batch baseline; `aug-off-r` seals
`serve_parity_v2_geometry_only` and is not the release recipe. Row 36 is the
combined gamma and Aqua bundle deployed on 2026-12-21.

## Ledger

| # | trained (UTC) | version | archive | train n | val_rw n | rw disease mF1 | indomain mF1 (best ep) | holdout mF1 | shipped graph | T | RAPS set size | aqua rw mF1 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 2026-06-03 12:12 | 2.3.1 (8-class, no LoRA) | [upgrmodels.tar](https://drive.google.com/file/d/1s10Lo_-xLiHLCIzYZqKAsprC78F-xJgh/view?usp=sharing) | 7304 | 1408 | 0.767 | 0.804 (7) | — | FP32 | 0.71 | 2.63 | — |
| 2 | 2026-06-04 08:46 | 2.3.1 | [modelsvnew.tar](https://drive.google.com/file/d/1LOZxxTMPi0JcTm3aGv8I9TMs7HZ9Lfjq/view?usp=sharing) | 8432 | 1662 | 0.815 | 0.812 (7) | — | FP32 | 0.75 | 2.56 | — |
| 3 | 2026-06-04 15:03 | 2.3.1 | [trmodels.tar](https://drive.google.com/file/d/1txV9lZM6WoLJ-9LfdHM5vItuvPdCBgvS/view?usp=sharing) | 9236 | 1644 | 0.792 | 0.791 (8) | — | INT8 | 0.73 | 1.93 | — |
| 4 | 2026-06-07 19:23 | 2.4.0 | [models-070626.tar](https://drive.google.com/file/d/1CuLXayMf8ROCvMpw0vd-72AmawTkm4Yl/view?usp=sharing) | 11546 | 1880 | 0.819 | 0.826 (14) | — | INT8 | 0.81 | 1.88 | — |
| 5 | 2026-06-08 14:30 | 2.4.0 | [models-080626.tar](https://drive.google.com/file/d/1RmpfLhynWhPkIxsKFlKknLG76xiaYT5S/view?usp=sharing) | 12340 | 1937 | 0.774 | 0.861 (5) | — | INT8 | 0.79 | 1.86 | — |
| 6 | 2026-06-09 19:19 | 2.5.0 | [models090626.zip](https://drive.google.com/file/d/1bDxWgG2c6wzJIONJ-ra1ypL3byF-U2-t/view?usp=sharing) | 12362 | 1938 | 0.835 | 0.862 (9) | — | INT8 | 0.71 | 1.87 | — |
| 7 | 2026-06-15 15:50 | 2.6.0 | [models-150626.zip](https://drive.google.com/file/d/1UKw9Bsop8d0TO9oxBLBivrgUzHHali7L/view?usp=sharing) | 13311 | 2213 | 0.865 | 0.858 (12) | — | INT8 | 0.78 | 1.89 | — |
| 8 | 2026-06-19 12:26 | 2.6.0 | [models-190626.tar](https://drive.google.com/file/d/1PYAgxnpRTkXNTf7YZ6TUIlNKILumkODy/view?usp=sharing) | 13304 | 2334 | 0.865 | 0.876 (15) | — | FP32 | 0.73 | 1.84 | — |
| 9 | 2026-06-21 15:25 | 2.6.5 | [models-210626.tar](https://drive.google.com/file/d/1DTtnoNQZE5u_e-Lg7n97PL4WBc04UorC/view?usp=sharing) | 12811 | 2150 | 0.861 | 0.877 (22) | — | INT8 | 0.84 | 1.89 | — |
| 10 | 2026-06-25 14:44 | 2.6.7 | [models-250626.tar](https://drive.google.com/file/d/1PHjRyB9uUEKZt6sB-A6vxVPzhyhC-9uY/view?usp=sharing) | 12084 | 1854 | 0.862 | 0.848 (11) | — | INT8 | 0.76 | 1.90 | — |
| 11 | 2026-06-29 10:42 | 2.6.8 | [models-290626.tar](https://drive.google.com/file/d/1aA2aIL8juLOFK3xzQQTtO8TjYcyAZxfX/view?usp=sharing) | 13827 | 2183 | 0.858 | 0.890 (19) | — | INT8 | 0.85 | 1.87 | 0.011 (degenerate INT8) |
| 12 | 2026-07-03 20:02 | 2.6.9 | [models-030726.tar](https://drive.google.com/file/d/1BmYiUDzypSQk8ENFon4XIXsuXUfl65Jh/view?usp=sharing) | 14315 | 2151 | 0.834 | 0.865 (5) | — | INT8 | 0.74 | 1.88 | 0.761 |
| 13 | 2026-08-08 17:41 | 2.7.0 | [models-080826.tar](https://drive.google.com/file/d/1N_f4JSsCS68xUHLwA_c6MEFx3Zc5m-s6/view?usp=sharing) | 13948 | 2201 | 0.860 | 0.884 (9) | — | INT8 | 0.81 | 1.54 | 0.788 |
| 14 | 2026-08-14 11:01 | 2.7.1 | [models-140826.tar](https://drive.google.com/file/d/1Z3VkyGSsIgFOPxoKCrRBLO_glz9tqeGu/view?usp=sharing) | 14000 | 2184 | 0.870 | 0.877 (8) | — | INT8 | 0.76 | 1.52 | 0.791 |
| 15 | 2026-08-17 11:14 | 2.7.2 | [models-170826.tar](https://drive.google.com/file/d/14YuB8HdVtAb6z2OgDmMvUscjRoXyURIt/view?usp=sharing) | 13660 | 2116 | 0.841 | 0.870 (19) | 0.863 | INT8 | 0.82 | 1.48 | 0.761 |
| 16 | 2026-10-05 20:24 | 2.7.5 | [plantvision_2.7.5-combined-s0-20261005T191530Z-67a8a28b.tar](https://drive.google.com/file/d/1jU2uX7Yb-N-A8Enu2f5XytUJRR-f04nv/view?usp=sharing) | 13724 | 2098 | 0.865 | 0.886 (10) | 0.897 | INT8 | 0.83 | 1.51 | 0.801 |
| 17 | 2026-12-15 17:50 | 2.7.6 aug-off-r (arm: `TRAIN_AUGMENTATION='off'`; `serve_parity_v2_geometry_only`) | exp. arm (not deployed) | 14154 | 2088 | 0.833 | 0.823 (4) | 0.850 | INT8 | 0.70 | 1.48 | — |
| 18 | 2026-12-15 18:51 | 2.7.6 gamma-seed1 (seed replicate: `SEED=1`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 13988 | 2174 | 0.867 | 0.871 (10) | 0.875 | FP32 | 0.80 | 1.49 | — |
| 19 | 2026-12-15 20:16 | 2.7.6 frontier-r (arm: `TRAIN_MODE='frontier'`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.878 | 0.871 (11) | 0.921 | FP32 | 0.74 | 1.42 | — |
| 20 | 2026-12-15 20:42 | 2.7.6 siglip2-gamma-colab (arm: `train_mode='siglip2_gamma'`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.841 | 0.843 (10) | 0.878 | FP32 | 0.77 | 1.49 | — |
| 21 | 2026-12-15 21:51 | 2.7.6 default-r (baseline: combined/gamma s0; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.840 | 0.831 (3) | 0.852 | INT8 | 0.65 | 1.54 | 0.784 |
| 22 | 2026-12-15 22:46 | 2.7.6 vote-area (arm: `SERVE_VOTE=area_weighted_mean`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.841 | 0.830 (3) | 0.849 | INT8 | 0.61 | 1.48 | — |
| 23 | 2026-12-15 23:30 | 2.7.6 gamma-336-r (arm: gamma `img_size` 224->336; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.864 | 0.857 (7) | 0.881 | INT8 | 0.67 | 1.51 | — |
| 24 | 2026-12-16 00:41 | 2.7.6 siglip2-frontier (arm: `TRAIN_MODE='siglip2_frontier'`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.873 | 0.860 (14) | 0.906 | FP32 | 0.78 | 1.47 | — |
| 25 | 2026-12-16 01:00 | 2.7.6 supcon-w01 (arm: `CROSS_SOURCE_SUPCON_WEIGHT=0.1`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.837 | 0.841 (3) | 0.849 | INT8 | 0.64 | 1.51 | — |
| 26 | 2026-12-16 01:22 | 2.7.6 gamma-seed3 (seed replicate: `SEED=3`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 13968 | 2170 | 0.860 | 0.864 (9) | 0.873 | FP32 | 0.74 | 1.46 | — |
| 27 | 2026-12-16 05:10 | 2.7.6 crop-aug (arm: `CROP_CONSISTENCY_WEIGHT=0.25`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.837 | 0.830 (5) | 0.884 | INT8 | 0.72 | 1.52 | — |
| 28 | 2026-12-16 05:44 | 2.7.6 supcon-w03 (arm: `CROSS_SOURCE_SUPCON_WEIGHT=0.3`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.837 | 0.838 (3) | 0.854 | INT8 | 0.66 | 1.50 | — |
| 29 | 2026-12-16 07:14 | 2.7.6 gamma-336-area (arm: gamma 336 + `SERVE_VOTE=area_weighted_mean`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14154 | 2088 | 0.870 | 0.859 (11) | 0.909 | INT8 | 0.64 | 1.48 | — |
| 30 | 2026-12-16 16:31 | 2.7.6 frontier-336 (arm: `TRAIN_MODE='frontier'` at 336 px + area vote; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14125 | 2079 | 0.901 | 0.903 (8) | 0.907 | FP32 | 0.60 | 1.52 | — |
| 31 | 2026-12-16 17:51 | 2.7.6 frontier-224 (arm: matched 224 px control of #30; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14125 | 2079 | 0.889 | 0.901 (9) | 0.901 | FP32 | 0.66 | 1.51 | — |
| 32 | 2026-12-17 16:59 | 2.7.6 combined-336 (default recipe: gamma 336 + area vote, Aqua distilled from it; `serve_parity_v2_unablated`) | `plantvision_2.7.6-combined-s0-20261217T145308Z-7f401845.tar` (deployed 2026-12-18: gamma and Aqua; superseded by #36 on 2026-12-21) | 14056 | 2132 | 0.867 | 0.892 (9) | 0.895 | INT8 | 0.64 | 1.53 | 0.777 |
| 33 | 2026-12-17 18:47 | 2.7.6 gamma-336-seed1 (arm: default gamma recipe, `SEED=1`; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14081 | 2142 | 0.833 | 0.892 (5) | 0.877 | INT8 | 0.71 | 1.45 | — |
| 34 | 2026-12-18 16:14 | 2.7.6 combined-336-fast (speed check: #32's recipe, seed and corpus with compiled training, merged compiled KD teacher, resized-photo cache and §3 reuse; `serve_parity_v2_unablated`) | exp. arm (not deployed) | 14056 | 2132 | 0.865 | 0.891 (9) | 0.899 | INT8 | 0.64 | 1.53 | 0.785 |
| 35 | 2026-12-18 18:54 | 2.7.6 frontier-336-int8b (arm: #30's frontier 336 recipe with `INT8_RECIPE='smooth-mixed'`, the §6 memory fix and §3 reuse; `serve_parity_v2_unablated`) | `plantvision_2.7.6-frontier-s0-20261218T162551Z-920e988d.tar` (deployed 2026-12-18: frontier) | 14056 | 2132 | 0.878 | 0.894 (10) | 0.952 | INT8 (smooth-mixed) | 0.68 | 1.44 | — |
| 36 | 2026-12-21 13:34 | 2.7.6 combined-336-live3 (first `live/` bundle; #32's gamma 336 + area vote recipe, Aqua distilled from it, `LIVE_DETECTOR_EXPORT=True`; `serve_parity_v2_unablated`) | `plantvision_2.7.6-combined-s0-20261221T115118Z-c65fb008.tar` (deployed 2026-12-21 14:01: gamma and Aqua; replaces #32) | 14102 | 2128 | 0.875 | 0.881 (21) | 0.923 | INT8 | 0.67 | 1.46 | 0.763 |

## Per-class recall on `val_realworld` (classifier-only argmax, hflip TTA)

| version (date) | gray_mold | healthy | scorch | leaf_spot | nap | nutrient | pests | powdery | viral |
|---|---|---|---|---|---|---|---|---|---|
| 2.3.1 (06-03) | 0.86 | 0.90 | 0.68 | 0.82 | 0.98 | 0.53 | — | 0.94 | 0.90 |
| 2.3.1 (06-04) | 0.80 | 0.93 | 0.66 | 0.89 | 0.98 | 0.52 | 0.98 | 0.97 | 0.87 |
| 2.3.1 (06-04) | 0.80 | 0.89 | 0.60 | 0.93 | 0.97 | 0.70 | 0.96 | 1.00 | 0.86 |
| 2.4.0 (06-07) | 0.79 | 0.88 | 0.68 | 0.87 | 0.98 | 0.60 | 0.96 | 0.93 | 0.93 |
| 2.4.0 (06-08) | 0.85 | 0.87 | 0.64 | 0.85 | 0.97 | 0.76 | 0.95 | 0.96 | 0.87 |
| 2.5.0 (06-09) | 0.81 | 0.92 | 0.76 | 0.89 | 0.96 | 0.80 | 0.96 | 0.91 | 0.90 |
| 2.6.0 (06-15) | 0.86 | 0.87 | 0.86 | 0.84 | 0.96 | 0.92 | 0.97 | 0.93 | 0.92 |
| 2.6.0 (06-19) | 0.87 | 0.92 | 0.84 | 0.88 | 0.97 | 0.90 | 0.95 | 0.89 | 0.85 |
| 2.6.5 (06-21) | 0.84 | 0.90 | 0.74 | 0.86 | 0.97 | 0.89 | 0.95 | 0.94 | 0.93 |
| 2.6.7 (06-25) | 0.83 | 0.90 | 0.81 | 0.85 | 0.97 | 0.88 | 0.97 | 0.93 | 0.90 |
| 2.6.8 (06-29) | 0.89 | 0.91 | 0.79 | 0.83 | 0.98 | 0.78 | 0.96 | 0.95 | 0.90 |
| 2.6.9 (07-03) | 0.87 | 0.86 | 0.61 | 0.88 | 0.97 | 0.87 | 0.93 | 0.94 | 0.90 |
| 2.7.0 (08-08) | 0.90 | 0.91 | 0.72 | 0.87 | 0.96 | 0.91 | 0.94 | 0.94 | 0.85 |
| 2.7.1 (08-14) | 0.84 | 0.93 | 0.74 | 0.86 | 0.97 | 0.92 | 0.96 | 0.96 | 0.86 |
| 2.7.2 (08-17) | 0.86 | 0.93 | 0.71 | 0.90 | 0.95 | 0.83 | 0.92 | 0.96 | 0.88 |
| 2.7.5 (10-05) | 0.92 | 0.93 | 0.72 | 0.82 | 0.97 | 0.86 | 0.93 | 0.93 | 0.91 |
| 2.7.6 aug-off-r [geometry_only] (12-15) | 0.84 | 0.90 | 0.80 | 0.92 | 0.97 | 0.86 | 0.89 | 0.96 | 0.73 |
| 2.7.6 gamma-seed1 [unablated] (12-15) | 0.81 | 0.91 | 0.84 | 0.89 | 0.96 | 0.91 | 0.91 | 0.91 | 0.93 |
| 2.7.6 frontier-r [unablated] (12-15) | 0.84 | 0.92 | 0.82 | 0.95 | 0.98 | 0.91 | 0.94 | 0.96 | 0.83 |
| 2.7.6 siglip2-gamma-colab [unablated] (12-15) | 0.73 | 0.91 | 0.87 | 0.91 | 0.97 | 0.82 | 0.88 | 0.94 | 0.84 |
| 2.7.6 default-r [baseline, unablated] (12-15) | 0.84 | 0.90 | 0.79 | 0.88 | 0.96 | 0.77 | 0.90 | 0.98 | 0.83 |
| 2.7.6 vote-area [unablated] (12-15) | 0.81 | 0.90 | 0.80 | 0.89 | 0.96 | 0.77 | 0.91 | 0.98 | 0.83 |
| 2.7.6 gamma-336-r [unablated] (12-15) | 0.84 | 0.92 | 0.86 | 0.91 | 0.97 | 0.80 | 0.92 | 0.97 | 0.82 |
| 2.7.6 siglip2-frontier [unablated] (12-16) | 0.85 | 0.93 | 0.87 | 0.93 | 0.96 | 0.89 | 0.92 | 0.96 | 0.82 |
| 2.7.6 supcon-w01 [unablated] (12-16) | 0.80 | 0.90 | 0.79 | 0.87 | 0.97 | 0.74 | 0.91 | 0.98 | 0.84 |
| 2.7.6 gamma-seed3 [unablated] (12-16) | 0.83 | 0.93 | 0.79 | 0.90 | 0.97 | 0.82 | 0.91 | 0.92 | 0.85 |
| 2.7.6 crop-aug [unablated] (12-16) | 0.80 | 0.87 | 0.90 | 0.94 | 0.96 | 0.80 | 0.86 | 0.99 | 0.79 |
| 2.7.6 supcon-w03 [unablated] (12-16) | 0.81 | 0.91 | 0.79 | 0.88 | 0.97 | 0.77 | 0.89 | 0.95 | 0.83 |
| 2.7.6 gamma-336-area [unablated] (12-16) | 0.81 | 0.91 | 0.88 | 0.93 | 0.97 | 0.80 | 0.93 | 0.98 | 0.86 |
| 2.7.6 frontier-336 [unablated] (12-16) | 0.86 | 0.91 | 0.85 | 0.94 | 0.99 | 0.98 | 0.95 | 0.96 | 0.93 |
| 2.7.6 frontier-224 [unablated] (12-16) | 0.81 | 0.91 | 0.87 | 0.94 | 0.98 | 0.91 | 0.95 | 0.98 | 0.90 |
| 2.7.6 combined-336 [unablated] (12-17) | 0.80 | 0.92 | 0.82 | 0.91 | 0.99 | 0.85 | 0.91 | 0.94 | 0.91 |
| 2.7.6 gamma-336-seed1 [unablated] (12-17) | 0.80 | 0.88 | 0.74 | 0.85 | 0.98 | 0.91 | 0.92 | 0.94 | 0.90 |
| 2.7.6 combined-336-live3 [unablated] (12-21) | 0.83 | 0.90 | 0.81 | 0.91 | 0.97 | 0.86 | 0.94 | 0.95 | 0.92 |

## Per-class precision on `val_realworld`

| version (date) | gray_mold | healthy | scorch | leaf_spot | nap | nutrient | pests | powdery | viral |
|---|---|---|---|---|---|---|---|---|---|
| 2.3.1 (06-03) | — | — | — | — | — | — | — | — | — |
| 2.3.1 (06-04) | — | — | — | — | — | — | — | — | — |
| 2.3.1 (06-04) | — | — | — | — | — | — | — | — | — |
| 2.4.0 (06-07) | — | — | — | — | — | — | — | — | — |
| 2.4.0 (06-08) | — | — | — | — | — | — | — | — | — |
| 2.5.0 (06-09) | 0.75 | 0.94 | 0.52 | 0.90 | 0.99 | 0.74 | 0.94 | 0.97 | 0.89 |
| 2.6.0 (06-15) | 0.84 | 0.97 | 0.71 | 0.91 | 0.99 | 0.72 | 0.90 | 0.95 | 0.85 |
| 2.6.0 (06-19) | 0.84 | 0.94 | 0.77 | 0.85 | 0.99 | 0.74 | 0.92 | 0.88 | 0.95 |
| 2.6.5 (06-21) | 0.89 | 0.95 | 0.70 | 0.89 | 0.98 | 0.75 | 0.95 | 0.94 | 0.81 |
| 2.6.7 (06-25) | 0.83 | 0.95 | 0.75 | 0.88 | 0.97 | 0.68 | 0.97 | 0.93 | 0.90 |
| 2.6.8 (06-29) | 0.82 | 0.94 | 0.75 | 0.91 | 0.98 | 0.75 | 0.91 | 0.91 | 0.87 |
| 2.6.9 (07-03) | 0.88 | 0.92 | 0.66 | 0.88 | 0.97 | 0.57 | 0.94 | 0.93 | 0.90 |
| 2.7.0 (08-08) | 0.86 | 0.93 | 0.76 | 0.85 | 0.98 | 0.72 | 0.94 | 0.90 | 0.90 |
| 2.7.1 (08-14) | 0.89 | 0.92 | 0.74 | 0.85 | 0.99 | 0.75 | 0.96 | 0.95 | 0.92 |
| 2.7.2 (08-17) | 0.84 | 0.93 | 0.70 | 0.88 | 0.99 | 0.62 | 0.98 | 0.87 | 0.88 |
| 2.7.5 (10-05) | 0.84 | 0.90 | 0.73 | 0.89 | 0.98 | 0.77 | 0.95 | 0.93 | 0.91 |
| 2.7.6 aug-off-r [geometry_only] (12-15) | 0.78 | 0.93 | 0.71 | 0.84 | 0.99 | 0.58 | 0.95 | 0.95 | 0.94 |
| 2.7.6 gamma-seed1 [unablated] (12-15) | 0.82 | 0.95 | 0.71 | 0.87 | 0.98 | 0.76 | 0.93 | 0.95 | 0.92 |
| 2.7.6 frontier-r [unablated] (12-15) | 0.91 | 0.96 | 0.81 | 0.86 | 0.98 | 0.71 | 0.97 | 0.96 | 0.87 |
| 2.7.6 siglip2-gamma-colab [unablated] (12-15) | 0.91 | 0.94 | 0.63 | 0.88 | 0.97 | 0.71 | 0.94 | 0.88 | 0.91 |
| 2.7.6 default-r [baseline, unablated] (12-15) | 0.74 | 0.91 | 0.66 | 0.86 | 0.98 | 0.74 | 0.95 | 0.96 | 0.89 |
| 2.7.6 vote-area [unablated] (12-15) | 0.74 | 0.92 | 0.67 | 0.86 | 0.98 | 0.74 | 0.94 | 0.96 | 0.90 |
| 2.7.6 gamma-336-r [unablated] (12-15) | 0.80 | 0.92 | 0.77 | 0.88 | 0.99 | 0.69 | 0.95 | 0.97 | 0.92 |
| 2.7.6 siglip2-frontier [unablated] (12-16) | 0.87 | 0.95 | 0.79 | 0.87 | 0.99 | 0.72 | 0.95 | 0.89 | 0.91 |
| 2.7.6 supcon-w01 [unablated] (12-16) | 0.74 | 0.91 | 0.72 | 0.87 | 0.98 | 0.71 | 0.94 | 0.95 | 0.89 |
| 2.7.6 gamma-seed3 [unablated] (12-16) | 0.87 | 0.90 | 0.74 | 0.87 | 0.98 | 0.69 | 0.96 | 0.97 | 0.95 |
| 2.7.6 crop-aug [unablated] (12-16) | 0.84 | 0.95 | 0.62 | 0.82 | 0.98 | 0.65 | 0.95 | 0.96 | 0.88 |
| 2.7.6 supcon-w03 [unablated] (12-16) | 0.70 | 0.91 | 0.74 | 0.85 | 0.97 | 0.72 | 0.96 | 0.96 | 0.89 |
| 2.7.6 gamma-336-area [unablated] (12-16) | 0.86 | 0.95 | 0.74 | 0.88 | 0.99 | 0.74 | 0.95 | 0.95 | 0.88 |
| 2.7.6 frontier-336 [unablated] (12-16) | 0.91 | 0.97 | 0.84 | 0.92 | 0.99 | 0.72 | 0.97 | 0.96 | 0.86 |
| 2.7.6 frontier-224 [unablated] (12-16) | 0.91 | 0.96 | 0.82 | 0.91 | 0.99 | 0.72 | 0.95 | 0.96 | 0.85 |
| 2.7.6 combined-336 [unablated] (12-17) | 0.83 | 0.94 | 0.87 | 0.86 | 0.98 | 0.73 | 0.96 | 0.91 | 0.85 |
| 2.7.6 gamma-336-seed1 [unablated] (12-17) | 0.82 | 0.94 | 0.72 | 0.89 | 0.98 | 0.60 | 0.94 | 0.96 | 0.75 |
| 2.7.6 combined-336-live3 [unablated] (12-21) | 0.86 | 0.94 | 0.77 | 0.86 | 0.98 | 0.75 | 0.97 | 0.93 | 0.90 |

## Eval-slice support on `val_realworld` (rows per class)

| version (date) | gray_mold | healthy | scorch | leaf_spot | nap | nutrient | pests | powdery | viral |
|---|---|---|---|---|---|---|---|---|---|
| 2.3.1 (06-03) | 22 | 366 | 28 | 194 | 560 | 19 | 0 | 48 | 171 |
| 2.3.1 (06-04) | 20 | 338 | 62 | 209 | 565 | 33 | 239 | 29 | 167 |
| 2.3.1 (06-04) | 20 | 338 | 62 | 209 | 569 | 33 | 239 | 37 | 137 |
| 2.4.0 (06-07) | 53 | 386 | 117 | 231 | 548 | 62 | 265 | 67 | 151 |
| 2.4.0 (06-08) | 53 | 576 | 45 | 216 | 552 | 25 | 265 | 67 | 138 |
| 2.5.0 (06-09) | 53 | 535 | 45 | 234 | 556 | 25 | 265 | 77 | 148 |
| 2.6.0 (06-15) | 71 | 554 | 121 | 233 | 599 | 122 | 265 | 80 | 168 |
| 2.6.0 (06-19) | 91 | 631 | 106 | 236 | 625 | 90 | 265 | 71 | 219 |
| 2.6.5 (06-21) | 94 | 626 | 106 | 251 | 501 | 91 | 265 | 66 | 150 |
| 2.6.7 (06-25) | 94 | 505 | 97 | 199 | 409 | 82 | 240 | 69 | 159 |
| 2.6.8 (06-29) | 88 | 634 | 104 | 218 | 508 | 87 | 264 | 87 | 193 |
| 2.6.9 (07-03) | 91 | 600 | 103 | 209 | 507 | 87 | 265 | 105 | 184 |
| 2.7.0 (08-08) | 82 | 621 | 107 | 236 | 516 | 77 | 266 | 112 | 184 |
| 2.7.1 (08-14) | 89 | 620 | 107 | 229 | 519 | 77 | 266 | 102 | 175 |
| 2.7.2 (08-17) | 69 | 615 | 90 | 232 | 495 | 65 | 265 | 93 | 192 |
| 2.7.5 (10-05) | 88 | 581 | 90 | 233 | 489 | 65 | 265 | 91 | 196 |
| 2.7.6 aug-off-r [geometry_only] (12-15) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 gamma-seed1 [unablated] (12-15) | 86 | 587 | 117 | 248 | 486 | 65 | 265 | 87 | 233 |
| 2.7.6 frontier-r [unablated] (12-15) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 siglip2-gamma-colab [unablated] (12-15) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 default-r [baseline, unablated] (12-15) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 vote-area [unablated] (12-15) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 gamma-336-r [unablated] (12-15) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 siglip2-frontier [unablated] (12-16) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 supcon-w01 [unablated] (12-16) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 gamma-seed3 [unablated] (12-16) | 86 | 604 | 117 | 265 | 491 | 65 | 265 | 100 | 177 |
| 2.7.6 crop-aug [unablated] (12-16) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 supcon-w03 [unablated] (12-16) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 gamma-336-area [unablated] (12-16) | 86 | 573 | 117 | 245 | 479 | 65 | 265 | 100 | 158 |
| 2.7.6 frontier-336 [unablated] (12-16) | 86 | 588 | 117 | 245 | 481 | 65 | 265 | 98 | 134 |
| 2.7.6 frontier-224 [unablated] (12-16) | 86 | 588 | 117 | 245 | 481 | 65 | 265 | 98 | 134 |
| 2.7.6 combined-336 [unablated] (12-17) | 86 | 621 | 117 | 245 | 479 | 65 | 265 | 102 | 152 |
| 2.7.6 gamma-336-seed1 [unablated] (12-17) | 86 | 633 | 117 | 254 | 482 | 65 | 265 | 98 | 142 |
| 2.7.6 combined-336-live3 [unablated] (12-21) | 86 | 621 | 117 | 245 | 476 | 65 | 264 | 102 | 152 |

## Training rows per class

| version (date) | gray_mold | healthy | scorch | leaf_spot | nap | nutrient | pests | powdery | viral |
|---|---|---|---|---|---|---|---|---|---|
| 2.3.1 (06-03) | 86 | 1185 | 113 | 1169 | 2149 | 407 | 0 | 1022 | 1173 |
| 2.3.1 (06-04) | 78 | 1185 | 242 | 1179 | 2141 | 460 | 915 | 1046 | 1186 |
| 2.3.1 (06-04) | 78 | 1435 | 490 | 1429 | 2136 | 279 | 1163 | 1057 | 1169 |
| 2.4.0 (06-07) | 455 | 1818 | 691 | 1819 | 2139 | 664 | 1012 | 1415 | 1533 |
| 2.4.0 (06-08) | 455 | 2431 | 913 | 1836 | 2122 | 645 | 1012 | 1408 | 1518 |
| 2.5.0 (06-09) | 454 | 2456 | 914 | 1810 | 2141 | 646 | 1012 | 1412 | 1517 |
| 2.6.0 (06-15) | 530 | 2554 | 1075 | 1861 | 2261 | 1020 | 1012 | 1419 | 1579 |
| 2.6.0 (06-19) | 600 | 2685 | 1021 | 1860 | 2360 | 896 | 1012 | 1409 | 1461 |
| 2.6.5 (06-21) | 593 | 2733 | 1023 | 1853 | 1930 | 700 | 1013 | 1414 | 1552 |
| 2.6.7 (06-25) | 339 | 2585 | 921 | 1955 | 1568 | 636 | 918 | 1573 | 1589 |
| 2.6.8 (06-29) | 356 | 3237 | 1013 | 2136 | 1927 | 682 | 1014 | 1695 | 1767 |
| 2.6.9 (07-03) | 366 | 3621 | 1013 | 2151 | 1938 | 682 | 1014 | 1716 | 1814 |
| 2.7.0 (08-08) | 403 | 3737 | 1253 | 2155 | 1951 | 768 | 1032 | 1391 | 1258 |
| 2.7.1 (08-14) | 399 | 3732 | 1254 | 2177 | 1945 | 768 | 1032 | 1420 | 1273 |
| 2.7.2 (08-17) | 371 | 3663 | 1187 | 2133 | 1888 | 723 | 1030 | 1378 | 1287 |
| 2.7.5 (10-05) | 388 | 3721 | 1196 | 2145 | 1853 | 725 | 1030 | 1396 | 1270 |
| 2.7.6 aug-off-r [geometry_only] (12-15) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 gamma-seed1 [unablated] (12-15) | 386 | 3702 | 1507 | 2193 | 1819 | 740 | 1032 | 1388 | 1221 |
| 2.7.6 frontier-r [unablated] (12-15) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 siglip2-gamma-colab [unablated] (12-15) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 default-r [baseline, unablated] (12-15) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 vote-area [unablated] (12-15) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 gamma-336-r [unablated] (12-15) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 siglip2-frontier [unablated] (12-16) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 supcon-w01 [unablated] (12-16) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 gamma-seed3 [unablated] (12-16) | 386 | 3624 | 1507 | 2220 | 1821 | 739 | 1032 | 1389 | 1250 |
| 2.7.6 crop-aug [unablated] (12-16) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 supcon-w03 [unablated] (12-16) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 gamma-336-area [unablated] (12-16) | 386 | 3741 | 1507 | 2218 | 1840 | 739 | 1032 | 1375 | 1316 |
| 2.7.6 frontier-336 [unablated] (12-16) | 386 | 3731 | 1508 | 2218 | 1838 | 739 | 1032 | 1390 | 1283 |
| 2.7.6 frontier-224 [unablated] (12-16) | 386 | 3731 | 1508 | 2218 | 1838 | 739 | 1032 | 1390 | 1283 |
| 2.7.6 combined-336 [unablated] (12-17) | 386 | 3705 | 1509 | 2218 | 1857 | 739 | 1032 | 1368 | 1242 |
| 2.7.6 gamma-336-seed1 [unablated] (12-17) | 386 | 3656 | 1509 | 2218 | 1868 | 740 | 1032 | 1388 | 1284 |
| 2.7.6 combined-336-live3 [unablated] (12-21) | 386 | 3705 | 1510 | 2218 | 1859 | 739 | 1032 | 1378 | 1275 |

## Calibration / quantisation / OOD sidecars

| version (date) | INT8 drift (int8−fp32 mF1) | paired-bootstrap significant | T | RAPS α chosen | audit coverage | mean set size | k-NN threshold | MaxLogit floor | NAP head veto |
|---|---|---|---|---|---|---|---|---|---|
| 2.3.1 (06-03) | -0.024 | False | 0.71 | 0.1 | 0.993 | 2.63 | — | 1.800 | — |
| 2.3.1 (06-04) | 0.000 | False | 0.75 | 0.1 | 0.994 | 2.56 | — | — | — |
| 2.3.1 (06-04) | -0.011 | False | 0.73 | 0.15 | 0.973 | 1.93 | 0.650 | — | — |
| 2.4.0 (06-07) | -0.002 | False | 0.81 | 0.2 | 0.976 | 1.88 | 0.655 | — | — |
| 2.4.0 (06-08) | 0.002 | False | 0.79 | 0.2 | 0.966 | 1.86 | 0.610 | — | — |
| 2.5.0 (06-09) | 0.003 | False | 0.71 | 0.2 | 0.959 | 1.87 | 0.595 | — | — |
| 2.6.0 (06-15) | 0.001 | False | 0.78 | 0.2 | 0.969 | 1.89 | 0.588 | — | — |
| 2.6.0 (06-19) | -0.014 | True | 0.73 | 0.2 | 0.981 | 1.84 | 0.623 | — | — |
| 2.6.5 (06-21) | 0.006 | False | 0.84 | 0.2 | 0.984 | 1.89 | 0.580 | — | — |
| 2.6.7 (06-25) | -0.006 | False | 0.76 | 0.2 | 0.991 | 1.90 | 0.606 | — | — |
| 2.6.8 (06-29) | 0.004 | False | 0.85 | 0.2 | 0.988 | 1.87 | 0.615 | — | — |
| 2.6.9 (07-03) | 0.010 | True | 0.74 | 0.2 | 0.954 | 1.88 | 0.594 | — | — |
| 2.7.0 (08-08) | 0.001 | False | 0.81 | 0.6 | 0.980 | 1.54 | 0.594 | 2.013 | — |
| 2.7.1 (08-14) | -0.004 | False | 0.76 | 0.6 | 0.976 | 1.52 | 0.607 | 1.894 | — |
| 2.7.2 (08-17) | 0.001 | False | 0.82 | 0.6 | 0.987 | 1.48 | 0.630 | 1.750 | 0.05 |
| 2.7.5 (10-05) | 0.007 | False | 0.83 | 0.6 | 0.945 (out-of-sample, n=236) | 1.51 | 0.608 | 2.080 | 0.05 |
| 2.7.6 aug-off-r [geometry_only] (12-15) | -0.009 | False | 0.70 | 0.6 | 0.948 (out-of-sample, n=233) | 1.48 | 0.596 | 2.206 | 0.05 |
| 2.7.6 gamma-seed1 [unablated] (12-15) | -0.021 | True | 0.80 | 0.6 | 0.976 (out-of-sample, n=247) | 1.49 | 0.604 | 2.192 | 0.05 |
| 2.7.6 frontier-r [unablated] (12-15) | -0.801 | True | 0.74 | 0.6 | 0.961 (out-of-sample, n=233) | 1.42 | 0.674 | 2.052 | 0.05 |
| 2.7.6 siglip2-gamma-colab [unablated] (12-15) | -0.435 | True | 0.77 | 0.6 | 0.953 (out-of-sample, n=233) | 1.49 | 0.430 | 2.198 | 0.05 |
| 2.7.6 default-r [baseline, unablated] (12-15) | -0.005 | False | 0.65 | 0.6 | 0.953 (out-of-sample, n=233) | 1.54 | 0.572 | 2.140 | 0.05 |
| 2.7.6 vote-area [unablated] (12-15) | -0.004 | False | 0.61 | 0.6 | 0.949 (out-of-sample, n=217) | 1.48 | 0.576 | 2.156 | 0.05 |
| 2.7.6 gamma-336-r [unablated] (12-15) | -0.006 | False | 0.67 | 0.6 | 0.957 (out-of-sample, n=233) | 1.51 | 0.615 | 2.291 | 0.05 |
| 2.7.6 siglip2-frontier [unablated] (12-16) | -0.430 | True | 0.78 | 0.6 | 0.957 (out-of-sample, n=233) | 1.47 | 0.419 | 2.461 | 0.05 |
| 2.7.6 supcon-w01 [unablated] (12-16) | -0.002 | False | 0.64 | 0.6 | 0.944 (out-of-sample, n=233) | 1.51 | 0.574 | 2.126 | 0.05 |
| 2.7.6 gamma-seed3 [unablated] (12-16) | -0.015 | True | 0.74 | 0.6 | 0.969 (out-of-sample, n=256) | 1.46 | 0.613 | 2.376 | 0.05 |
| 2.7.6 crop-aug [unablated] (12-16) | -0.006 | False | 0.72 | 0.6 | 0.940 (out-of-sample, n=233) | 1.52 | 0.599 | 2.194 | 0.05 |
| 2.7.6 supcon-w03 [unablated] (12-16) | 0.002 | False | 0.66 | 0.6 | 0.940 (out-of-sample, n=233) | 1.50 | 0.574 | 2.180 | 0.05 |
| 2.7.6 gamma-336-area [unablated] (12-16) | 0.000 | False | 0.64 | 0.6 | 0.954 (out-of-sample, n=217) | 1.48 | 0.603 | 2.213 | 0.05 |
| 2.7.6 frontier-336 [unablated] (12-16) | -0.794 | True | 0.60 | 0.6 | 0.991 (out-of-sample, n=216) | 1.52 | 0.647 | 2.287 | 0.05 |
| 2.7.6 frontier-224 [unablated] (12-16) | -0.840 | True | 0.66 | 0.6 | 0.986 (out-of-sample, n=216) | 1.51 | 0.660 | 2.107 | 0.05 |
| 2.7.6 combined-336 [unablated] (12-17) | -0.009 | False | 0.64 | 0.6 | 0.968 (out-of-sample, n=216) | 1.53 | 0.609 | 2.216 | 0.05 |
| 2.7.6 gamma-336-seed1 [unablated] (12-17) | -0.003 | False | 0.71 | 0.6 | 0.953 (out-of-sample, n=213) | 1.45 | 0.605 | 2.141 | 0.05 |
| 2.7.6 combined-336-live3 [unablated] (12-21) | -0.006 | False | 0.67 | 0.6 | 0.981 (out-of-sample, n=215) | 1.46 | 0.626 | 2.094 | 0.05 |

## Release notes — what changed, and why the numbers moved

Dates are `trained_at` from the card. "Knob" lines are the diff of
`model_card.json → hyperparams` against the previous archive; "data" lines are
the diff of `train_counts` / `source_inventory`.

### 2.3.1 ×3 (06-03, 06-04 ×2) — bootstrap era
- 06-03: 8-class head (no `pests`), frozen DINOv2 + MLP only, FP32 shipped
  (INT8 drift 0.024 > warn 0.02).
- 06-04 a: LoRA added (rank 8, α 16, last 6 blocks), `pests` class added from
  iNat (239 eval rows). Disease mF1 0.767 → 0.815 — a real gain, but also a
  different eval set (viral 171 → 167, `pests` appears).
- 06-04 b: `kaggle_houseplant` supplement added (weight 0.7). First INT8 ship.
  Nutrient recall 0.52 → 0.70 on a 33-row slice, i.e. inside noise.

### 2.4.0 ×2 (06-07, 06-08) — DoctorP + LoRA r16
- Knobs: LoRA rank 8 → 16, α 16 → 32, last 6 → 8 blocks; `doctorp` (real app
  photos, weight 1.0), `kaggle_ornamental` 0.8, `kaggle_nutrient` 0.5,
  `kaggle_strawberry` 0.5, `kaggle_species` 0.7 added; `kaggle_houseplant`
  0.7 → 0.35.
- Data: train 9.2k → 11.5k; gray_mold 78 → 455, scorch 490 → 691, nutrient
  279 → 664. Eval slices for the weak classes finally reach n>50.
- The 06-08 re-run (identical knobs, healthy train +613) stopped at epoch 5 with
  rw mF1 0.774 vs 0.819 the day before: the first recorded instance of the
  2 pp-plus run-to-run band, on the *same* config.

### 2.5.0 (06-09) — head selection
- Knob: `select_weakclass_precision_weight` introduced (0.0 — the head-select
  phase is logged from here on). Per-class precision starts being recorded.
- rw mF1 0.835; nutrient recall 0.80 / precision 0.74; scorch precision 0.52 is
  the worst physiological-class precision on record.

### 2.6.0 ×2 (06-15, 06-19) — the eval supplement enters
- Knobs: `supplement` (weight 0.9) and `doctorp_pepper` (0.8) added.
- Data: nutrient train 646 → 1020, scorch 914 → 1075; val nutrient 25 → 122.
- rw mF1 0.865 on both runs; scorch recall 0.76 → 0.86, nutrient 0.80 → 0.92 —
  the largest single-release weak-class gain in the ledger and the one most
  plausibly real (both classes, both P and R, on 5× larger slices).
- 06-19 differs from 06-15 by seven training images and shipped **FP32**
  because INT8 was significantly worse (paired bootstrap, drift 0.014). The two
  runs are the "replicate band" pair cited in §6 of the notebook
  (`REPLICATE_BAND`).

### 2.6.5 (06-21) — `coleaf` removed
- Data: `coleaf` source dropped; NAP train 2360 → 1930. rw 0.861 (flat).
  Scorch recall 0.84 → 0.74 on 106 rows and viral precision 0.95 → 0.81 are
  inside noise for those slice sizes.

### 2.6.7 (06-25) — agricultural proxy purge
- Data: `kaggle_strawberry` (the strawberry-Botrytis proxy) removed; gray_mold
  train 593 → 339, NAP 1930 → 1568. gray_mold R/P 0.84/0.89 → 0.83/0.83 on
  clean foliage. Last run to carry the old stable `test` split (0.866).

### 2.6.8 (06-29) — the incumbent until 2.7.5
- No knob change. Data: healthy train +652, powdery +122, viral +178, gray_mold
  +17; boundary hard-negatives sit in the eval-eligible `supplement`.
- rw mF1 0.858, best in-domain epoch 19 (0.890); healthy R/P 0.91/0.94;
  nutrient P 0.75, scorch P 0.75, R 0.79.
- **The 2.6.8 archive's aqua TFLite is degenerate** (`aqua_int8_tflite`,
  disease mF1 0.011 — predicts gray_mold for everything). The server bundle is
  fine; the on-device model in this archive must not be served. Fixed in 2.6.9
  by shipping float32.

### 2.6.9 (07-03) — the boundary-negative regression (not shipped)
- Knob: `supplement_boundary` created as a train-only source at weight **0.9**.
- Effect: scorch R 0.79 → 0.61 (103 rows), nutrient P 0.75 → 0.57, healthy R
  0.91 → 0.86; head best epoch 19 → 5; rw mF1 0.834. A paired bootstrap vs 2.6.8
  on common rows excluded 0 (2.6.8 +0.021…+0.046), so this one is real. Cause:
  697 boundary negatives at 5.8 % of every batch taught "browning = healthy".
- Aqua fixed: float32 TFLite, rw mF1 0.761.

### (no archive) 2.6.10 (07-20) and 2.6.11–2.6.13 — see `DATASET_LABELING_PLAN.md`
- 2.6.10 re-ran v7 with `supplement_boundary` 0.9 → 0.35 and recovered scorch
  recall (0.61 → 0.75); it lost a 2.26k-image source mid-run and anchors no A/B.
  2.6.11–2.6.13 never trained; their code (`split_hint` routing,
  `supplement_train_only`) became 2.7.0.

### 2.7.0 (08-08) — dataset v8, first run
- Knobs: `supplement_boundary` 0.35 (the 2.6.10 fix), `supplement_train_only`
  0.9 (new: sub-0.80-confidence positives train but never grade or calibrate),
  `kaggle_ornamental` 0.8 → 1.0, `kaggle_nutrient` removed.
- Data (v8 routing 1,900 eval-eligible / 695 train-only / 787 boundary):
  scorch train 1013 → 1253, nutrient 682 → 768, gray_mold 366 → 403; viral
  1814 → 1258 and powdery 1716 → 1391 (the ornamental source swap and the
  field-crop purge). `source_inventory` is persisted from here on.
- rw mF1 0.860, nutrient R 0.91 / P 0.72, scorch R 0.72 / P 0.76, gray_mold R
  0.90: in-domain fully recovered from 2.6.9 and level with 2.6.8.
- Calibration: the RAPS grid was widened (α up to 0.6, λ up to 1.0) and now
  picks **α = 0.6** with audit coverage 0.980 and mean set size 1.54 (was 1.87).
  See "Sidecar findings" — the server reports `1 − α` as `coverage`.
- Rejected on the out-of-domain sentinel (the "2.6.9 → 2.7.0 cliff"); that
  measurement is not in the archive and is exploratory after the audit.

### 2.7.1 (08-14) — single-knob ablation, reverted
- Knob: `kaggle_ornamental` 1.0 → 0.35, nothing else. rw mF1 0.870 (+0.010,
  noise); no per-class move outside its slice's CI. Sentinel: no change on the
  scorch arm, healthy false-fire up — the reason it was reverted.

### 2.7.2 (08-17) — holdout carve + NAP head veto (not shipped)
- Knobs: `kaggle_ornamental` back to 1.0. Serving: `nap_head_mass_floor = 0.05`
  (three-of-three OOD gate), `max_logit_scope = plant_only` (MaxLogit floor
  re-enabled at 1.75 after auto-disabling since 2.3.1), `z1_bias_sweep` and
  `stage1_audit` recorded.
- Data: the permanent holdout takes 535 supplement `eval_ok` rows out of
  *both* train and the ratio splits (scorch 116, NAP 112, healthy 99, nutrient
  80, powdery 55, gray_mold 54, leaf_spot 16, pests 3, viral 0). Train drops
  ~340 rows; val_realworld thins (nutrient 77 → 65, scorch 107 → 90, gray_mold
  89 → 69).
- rw mF1 0.841 (−0.029 vs 2.7.1: within the band, and consistent with losing
  ~550 in-domain rows from training); nutrient P 0.62 is the lowest since
  2.6.9; healthy R/P 0.93/0.94 unchanged.
- **Holdout (never trained): supported disease mF1 0.863 over 6 classes, acc
  0.918**; scorch R 0.84 / P 0.95, nutrient R 0.86 / P 0.99, gray_mold 0.93 /
  0.94, powdery 0.95 / 0.95, healthy R 0.98 / P 0.85. leaf_spot (16), pests (3)
  and viral (0) are unreadable there.
- Stage 1 audit on val_realworld: no-box rate 18.9 % damaged vs 13.3 % healthy
  (ratio 1.42), 84 % on not_a_plant (correct behaviour).
- The private-sentinel scorch number (0.097) that rejected it is not in the
  archive.

### (no archive) 2.7.3 (08-22) — regime-aware sampling + regime conformal
- Stopped by the then-blocking OOD gate before writing a bundle; both levers
  falsified and removed. Its in-domain numbers exist only in the Colab log.

### 2.7.5 (10-05) — v8 again, first manifest-bound bundle — **deployed**
- Recipe vs 2.7.2: no sampler or loss knob moved. Training geometry is the
  serving transform with a random crop (`serve_parity_v2_unablated`, no scale
  augmentation); the served OOD gate is fitted on the served statistic;
  conformal advertises its audit-backed 0.90; the Aqua converter runs in its
  own CPython 3.12 env (Colab is 3.13, torch 2.11). `cudnn_deterministic:
  false` in the card: Ultralytics unsets determinism when `detector.train()`
  returns, so §4/§5 ran non-deterministic. Since 2026-10-09 the notebook
  re-asserts it at the top of §4, §5 and §6 (`assert_determinism`) and seals
  the training-time state into `run_manifest.json → determinism`.
- Data: the same v8 corpus as 2.7.2 within ±2 % per class (train 13,724 vs
  13,660) and **the identical 535-row holdout** (every per-class count equal).
- rw mF1 0.865 (INT8; FP32 0.858, paired CI straddles 0), indomain 0.886 at
  epoch 10 — top of the 0.84–0.87 band, not outside it. leaf_spot recall 0.82
  is the lowest since 2.3.1 (13 → viral, 12 → healthy); healthy precision 0.90
  the lowest recorded.
- **Holdout, same rows as 2.7.2, neither trained on them:** supported disease
  mF1 0.897 vs 0.863, accuracy 0.910 vs 0.918. Healthy precision there fell
  0.85 → 0.784: 15 of 116 scorch, 5 nutrient and 5 powdery rows are called
  healthy. Paired-bootstrapped against 2.7.2 on 2026-10-27 (below): the mF1
  gain is **not confirmed** (pests n=3 and leaf_spot n=16 sit in the macro).
- New instrument (one served pass, `detector.onnx`, 1024 px upload):
  end-to-end `served_vote` 0.824 vs whole-image 0.865 (fold 0.846, crop-only
  0.763); nutrient loses most (0.86 → 0.69). Stage 1 no-box at conf 0.25:
  gray_mold 0.386, pests 0.381, scorch 0.211, healthy 0.191 — gray_mold 2.02×
  healthy trips the warning. Served OOD gate out of sample: head-or-gate NAP
  recall 0.967 at plant false-reject 0.011.
- v2 sentinel (diagnostic, classifier-only argmax): hibiscus scorch **0/31**,
  healthy false-fire 0.066. The 2.7.0 data cause is unchanged
  (`kaggle_ornamental` still 11.3 % of draws, zero scorch).
- Aqua FLOAT32 TFLite rw mF1 0.801 (best recorded), drift vs gamma 0.065;
  TFLite↔ONNX parity 2.2e-5 on real photos.
- Archive 49.3 MB: only the manifest-bound artefacts (the FP32 graph is no
  longer bundled beside the shipped INT8 one), plus `analysis/` with
  `supplement_manifest_next.csv` (2,286 rows stamped `first_seen_model_version
  = 2.7.5`) — the base manifest for v9.
- **Paired vs 2.6.8 on never-trained photos (2026-10-08).** 1,019 iNat
  observations created after 2.7.5's §2 fetch (2026-10-05 19:35Z; both runs
  fetched `order_by=created_at desc`, so neither saw them), labelled with the
  notebook's own taxon conventions: healthy 174 (the 20 houseplant genera),
  pests 116 (scale/mealybug families; 86 `needs_id`), powdery 239
  (*Erysiphaceae*, green-content ≥ 0.04), not_a_plant 490 (green-texture taxa
  + Animalia). `tools/paired_eval.py --allow-legacy-unbound`, row bootstrap
  (one photo per observation). 2.6.8 served = the current server code with no
  fitted served gate, not its production build.

  | | argmax 2.6.8 | argmax 2.7.5 | served 2.6.8 | served 2.7.5 |
  |---|---|---|---|---|
  | disease mF1 (pests + powdery) | 0.825 | **0.895** | 0.844 | **0.903** |
  | Δ (2.7.5 − 2.6.8), 95 % CI | | +0.070 [+0.041, +0.101] | | +0.059 [+0.029, +0.091] |
  | powdery recall (McNemar) | 0.661 | **0.774** (p<0.001) | 0.728 | **0.808** (p=0.001) |
  | pests recall / precision | 0.966 / 0.767 | 0.966 / **0.875** | 0.966 / 0.752 | 0.931 / **0.900** |
  | healthy recall | 0.914 | 0.897 | 0.885 | 0.885 |
  | healthy → told diseased | 6.3 % | 8.0 % (p=0.51) | 9.2 % | 8.6 % |
  | diseased → told healthy | 4.8 % | 4.2 % | 3.7 % | 3.1 % |
  | not_a_plant rejected | 0.927 | 0.902 (p=0.06) | 0.904 | 0.914 (p=0.50) |

  2.6.8 calls white powdery coatings and non-plants `pests` (18 + 17 served);
  2.7.5 does not. No safety rate differs significantly. Not covered: scorch,
  nutrient, leaf_spot, viral, gray_mold (no iNat source with a clean taxon
  label) — scorch is the class the v2 sentinel and the holdout flag.
- **Paired vs 2.6.8 on the holdout and the v2 sentinel (2026-10-08).** The
  holdout was rebuilt from supplement v8 with §2's routing and sha1 bucket
  (535 rows, every per-class count equal to the run's). Its `provenance`
  column splits it: 375 `carried_from_v5` rows existed when 2.6.8 trained
  (it may have trained on about half of them), 160 rows (v7 / v8 / v8b /
  `new`) entered after 2.6.8 and are unseen by both.

  | | argmax 2.6.8 | argmax 2.7.5 | served 2.6.8 | served 2.7.5 |
  |---|---|---|---|---|
  | holdout, all 535 — disease mF1 | 0.813 | 0.898 (+0.085 [+0.002, +0.165]) | 0.766 | 0.817 (+0.051 [−0.060, +0.149]) |
  | holdout, all 535 — accuracy | **0.940** | 0.908 (p=0.02) | **0.886** | 0.847 (p=0.02) |
  | holdout, all — scorch recall / sick → "healthy" | 0.897 / 11 | 0.810 / 25 | 0.767 / 30 | 0.655 / 46 |
  | **holdout, 160 unseen by both — disease mF1** | 0.773 | **0.904 (+0.131 [+0.052, +0.216])** | 0.752 | 0.852 (+0.100 [−0.018, +0.206]) |
  | holdout, 160 unseen — scorch recall / sick → "healthy" | 29/39 / 10 | 31/39 / 10 | 26/39 / 12 | 30/39 / 12 |
  | sentinel: hibiscus scorch recall | **31/31** | 0/31 | **31/31** | 1/31 |
  | sentinel: healthy false-fire (healthy hibiscus) | 2.6 % (0/12) | 7.9 % (6/12), p=0.02 | 3.3 % (0/12) | 5.3 % (5/12) |

  2.6.8's holdout edge exists only on rows it could have trained on; on the
  rows neither saw, 2.7.5 is ahead or tied everywhere, the healthy lean
  included. **The sentinel is not independent of 2.6.8.** The notebook it
  trained with (`d356cff`, 2026-06-29) fetched
  `pappu54/indoor-plant-disease-dataset-23-classes` — "rose / hibiscus /
  turmeric / chrysanthemum / money-plant", with "Hibiscus scorch" named as
  scorch supply. That source is gone (403), so its overlap with the
  benchmark's upstream cannot be measured, but Kaggle hibiscus sets are known
  re-uploads of it (`aditisalvi04`, Hamming 0). Read 2.6.x's 31/31 as
  same-species (possibly same-photograph) training, and the 2.6.9 → 2.7.0
  "cliff" as the loss of that source, not of a scorch capability. 2.7.5 has
  never seen hibiscus (deny-listed branch), and it shows: healthy hibiscus is
  misread too.

- **Paired vs 2.7.2 on the shared holdout (2026-10-27).** Both models were
  scored on the identical 535 rows neither trained on, row bootstrap (5,000
  resamples, one row = one resample unit; the v8 manifest has no capture-family
  IDs, so the CIs do not control pseudo-replication and are optimistic). The
  tree was rebuilt from the Kaggle supplement v8 manifest with §2's routing
  (`eval_ok`, not boundary, `sha1(source|plant_id) % 1000 < 300`): 535 rows,
  every per-class count equal to 2.7.2's (scorch 116, NAP 112, healthy 99,
  nutrient 80, powdery 55, gray_mold 54, leaf_spot 16, pests 3, viral 0), saved
  as RGB JPEG q92 like the notebook does. Check on the rebuild: its whole-image
  argmax reads 2.7.5 at mF1 0.904 / accuracy 0.916 against this row's 0.897 /
  0.910. 2.7.2 is an unbound legacy bundle (`--allow-legacy-unbound`) with no
  fitted served gate, so its served pass runs with the OOD overlay off.

  | | served 2.7.2 | served 2.7.5 | argmax 2.7.2 | argmax 2.7.5 |
  |---|---|---|---|---|
  | disease mF1 [95 % CI] | 0.788 [0.712, 0.855] | 0.841 [0.767, 0.894] | 0.882 [0.811, 0.933] | 0.904 [0.831, 0.951] |
  | Δ (2.7.5 − 2.7.2), 95 % CI | | +0.054 [−0.031, +0.137] | | +0.022 [−0.059, +0.104] |
  | accuracy (McNemar) | 0.851 | 0.839 (34 vs 28, p=0.53) | 0.914 | 0.916 (18 vs 19, p=1.0) |
  | scorch recall / scorch → "healthy" | 0.655 / 21 | 0.629 / 31 | 0.836 / 9 | 0.828 / 14 |
  | sick → "healthy" (of 324) | 39 | 49 | 18 | 22 |
  | healthy precision (served) | 0.701 | 0.662 (Δ −0.039 [−0.097, +0.015]) | | |
  | leaf_spot precision (n=16 true) | 0.452 | 0.652 (Δ +0.201 [+0.024, +0.388]) | | |

  **Read:** no significant difference on any aggregate. The mF1 point
  estimates favour 2.7.5 but both CIs straddle 0, and accuracy is flat. The one
  significant per-class move is leaf_spot precision, on 16 true rows. The
  healthy lean is not better: scorch → "healthy" rises 21 → 31 served and
  9 → 14 argmax (per-class recall CIs include 0). So 2.7.5's lead over 2.6.8
  on never-trained photos stands, but its gain over 2.7.2 on the holdout does
  not. The 2026-10-08 served 2.7.5 holdout figures above (mF1 0.817, scorch
  0.655 / 46) differ from this run's (0.841, 0.629 / 49) by a few rows; the
  two evals did not use the same files.

### 2.7.6 (12-15 to 12-17) - v9 experiment batch (none deployed)

- **Setup and recipe:** All four 2.7.6 recipe changes (PlantDoc detector
  holdout, sorted ratio splits, LBFGS temperature fit, served-view Aqua KD)
  apply here, so `val_realworld` and served numbers are not comparable with
  2.7.5. Eleven `SEED=0` arms share corpus snapshot `72ace984...`
  (14,154 train rows, 2,088 `val_realworld` rows); `gamma-seed1` and
  `gamma-seed3` ran with `CORPUS_SNAPSHOT_MODE='off'` (re-drawn ratio splits).
  Only `default-r` (row 21) ran `TRAIN_MODE='combined'` (Aqua rw mF1 0.784).
  `aug-off-r` (row 17) seals `serve_parity_v2_geometry_only` and is compared
  only against same-seed `default-r`. Dynamic INT8 collapsed on ViT-B
  backbones (`frontier-r` -0.801, `siglip2-gamma-colab` -0.435,
  `siglip2-frontier` -0.430) and failed the paired-bootstrap gate on
  `gamma-seed1` (-0.021) and `gamma-seed3` (-0.015), so those five arms fell
  back to FP32. In `vote-area` (row 22) and `gamma-336-area` (row 29),
  temperature and RAPS were fitted on served per-photo probabilities
  (`audit_n=217`, 81 detector-train rows excluded).
- **Served holdout comparison (653 photos, paired capture-family bootstrap,
  5,000 draws, seed 0):** All 13 arms were evaluated through the served
  pipeline on the identical 653-photo v9 holdout (support: `gray_mold` 54,
  `healthy` 99, `scorch` 201, `leaf_spot` 49, `not_a_plant` 112, `nutrient`
  80, `pests` 3, `powdery` 55, `viral` 0). Disease F1 averages the 6 present
  disease classes; Core F1 averages the 5 well-supplied disease classes
  (excluding `pests` and `viral`). Gated rows score wrong; healthy false fire
  is the share of healthy photos called diseased.

  | arm | accuracy (%) | core F1 (%) | disease F1 (%) | scorch recall (%) | healthy precision (%) | healthy false fire (%) | delta disease F1 vs base (pp, 95% CI) |
  |---|---|---|---|---|---|---|---|
  | gamma (`default-r`, #21) | 78.41 | 81.41 | 76.17 | 63.18 | 48.96 | 4.04 | base |
  | aug-off (`aug-off-r`, #17) | 84.84 | 85.77 | 81.00 | 72.14 | 64.08 | 8.08 | +4.83 [1.53, 9.09] (inconclusive) |
  | gamma-336 (`gamma-336-r`, #23) | 81.32 | 83.87 | 84.17 | 64.18 | 53.14 | 5.05 | +8.00 [1.11, 18.03] (inconclusive) |
  | vote-area (#22) | 87.90 | 88.34 | 83.62 | 85.07 | 74.80 | 6.06 | +7.44 [1.48, 15.31] (inconclusive) |
  | supcon-w01 (#25) | 80.55 | 83.65 | 78.04 | 67.16 | 50.27 | 4.04 | +1.87 [0.36, 3.61] (inconclusive) |
  | siglip2-gamma (`siglip2-gamma-colab`, #20) | 85.60 | 86.93 | 78.00 | 74.63 | 63.33 | 4.04 | +1.83 [-3.88, 7.31] (inconclusive) |
  | gamma-seed1 (#18) | 85.45 | 87.60 | 85.50 | 76.62 | 62.34 | 3.03 | +9.32 [1.69, 18.17] (noise ref) |
  | gamma-seed3 (#26) | 82.24 | 85.95 | 82.73 | 64.68 | 52.81 | 5.05 | +6.56 [-1.00, 15.26] (noise ref) |
  | frontier (`frontier-r`, #19) | 87.75 | 89.74 | 87.28 | 79.60 | 66.43 | 4.04 | base (frontier) |
  | siglip2-frontier (#24) | 86.68 | 89.14 | 85.39 | 76.62 | 63.83 | 9.09 | -1.89 [-9.70, 5.25] (inconclusive) |
  | crop-aug (#27) | 84.07 | 86.10 | 86.04 | 77.11 | 64.18 | 11.11 | +9.86 [1.54, 19.45] (gain) |
  | supcon-w03 (#28) | 80.70 | 83.29 | 77.74 | 69.15 | 50.27 | 4.04 | +1.56 [0.31, 3.09] (inconclusive) |
  | **gamma-336-area (#29)** | **92.19** | **91.43** | **88.70** | **90.05** | **84.55** | **5.05** | **+12.52 [5.09, 21.82] (gain)** |

  `gamma-336-area` is the best gamma arm: core F1 +10.03 pp [6.50, 13.68],
  accuracy +13.78 pp [10.72, 16.85], scorch recall +26.87 pp [20.44, 33.51],
  and healthy precision +35.59 pp [29.10, 42.69] over `gamma`, with healthy
  false fire flat (+1.01 pp [-3.41, 5.66]). `crop-aug` also cleared the
  9.32 pp noise bar on disease F1 but pushed healthy false fires from 4.04% to
  11.11% (+7.07 pp [2.35, 12.37]).
- **Same-bundle vote test (equal mean -> area-weighted mean, 653-photo
  holdout):** Changing only the serving vote rule on the same trained weights
  lifted `gamma` from 0.784 to 0.887 accuracy, 0.762 to 0.852 disease F1
  (+9.0 pp, CI 4.3 to 16.7), and +7.5 pp core F1 (CI 4.6 to 10.5); `frontier`
  went from 0.877 to 0.931 accuracy, 0.873 to 0.924 disease F1 (+5.1 pp, CI
  1.8 to 10.0), and 0.897 to 0.937 core F1 (+4.0 pp, CI 1.8 to 6.3).
- **Caveats:** The v9 holdout has **0 `viral_disease`** and **3 `pests`**
  photos, so those two classes are unreadable here (and 534 legacy rows use
  singleton family proxies, so CIs cannot account for unidentified bursts).
  Every experiment arm is a **single-seed (`SEED=0`) result**; the 224 px
  gamma seed replicates (`gamma`, `gamma-seed1`, `gamma-seed3`, which also
  re-drew ratio splits) span 9.32 pp in served disease F1. Gamma 336 has three
  runs (#29, #32, #33, below).
- **Frontier at 336 px (#30) against its matched 224 px control (#31), Colab L4,
  12-16:** Same corpus snapshot (`3b8e452b...`, 14,125 train and 2,079
  `val_realworld` rows), seed and code; only `img_size` differs. This fetch is not
  the one the 13 arms used, so **do not compare their `val_realworld` or
  `end_to_end` numbers with #30 and #31**: iNaturalist returns different photos on
  each fetch and the ratio splits then reshuffle. Measured between `72ace984...`
  and a 12-17 fetch, 1,015 of about 2,100 `val_realworld` photos are shared and 624
  had been training photos. The 653 holdout photos are identical. Served holdout,
  area vote everywhere:

  | arm | accuracy (%) | core F1 (%) | disease F1 (%) | scorch recall (%) | healthy precision (%) | healthy false fire (%) |
  |---|---|---|---|---|---|---|
  | gamma 224 (`vote-area`, #22) | 87.90 | 88.34 | 83.62 | 85.07 | 74.80 | 6.06 |
  | gamma 336 (`gamma-336-area`, #29) | 92.19 | 91.43 | 88.70 | 90.05 | 84.55 | 5.05 |
  | frontier 224 (`frontier-r`, #19, vote override) | 93.11 | 93.70 | 92.37 | 89.05 | 83.48 | 2.02 |
  | frontier 224 control (#31) | 93.26 | 93.27 | 92.01 | 93.53 | 87.74 | 5.05 |
  | frontier 336 (#30) | 93.26 | 93.74 | 90.62 | 90.55 | 85.09 | 2.02 |

  #30 minus #31, paired photo bootstrap (2,000 draws): accuracy +0.0 pp
  [-1.8, +1.5], core F1 +0.5 pp [-1.7, +2.6], disease F1 -1.4 pp [-6.2, +1.7].
  They disagree on 31 photos, 14 right on each side; the disease F1 gap is one
  extra false `pests` call. So 336 px neither helps nor hurts frontier on the
  holdout, and it is adopted to keep one input size across families. Gamma gains
  +4.3 pp accuracy [+2.0, +6.6] from 336 px on the same test, but that interval
  covers photo sampling only: the three 224 px gamma seeds above span 7 pp in
  served accuracy (equal vote), so the seed replicates still have to confirm it.
  Dynamic INT8 collapsed again (-0.794, -0.840) and both ship FP32. One
  single-thread forward takes 2.45 s at 336 px against 1.07 s at 224 px (p50, Colab
  Xeon). `S6_EVAL_PROVIDER='cuda_fp32'` was admitted on both runs.
- **Release candidate `combined-336` (#32) against production (12-17):** the default
  recipe, `SEED=0`, corpus `b8930734...`, gamma INT8 and Aqua from one run. Production
  2.7.5 is scored with its own sealed settings (224 px, equal vote) on the same 653
  photos; 2.7.2 and later held out 534 of them and the other 119 are marked
  `first_seen_model_version: never`.

  | served bundle | accuracy (%) | core F1 (%) | disease F1 (%) | scorch recall (%) |
  |---|---|---|---|---|
  | production 2.7.5 (#16) | 76.7 | 82.7 | 81.4 | 48.8 |
  | combined-336 (#32) | 90.0 | 90.6 | 89.8 | 82.6 |
  | combined-336-live3 (#36) | 91.6 | 91.7 | 93.1 | 89.1 |
  | gamma-336-area (#29) | 92.2 | 91.4 | 88.7 | 90.0 |

  #32 minus production, paired photo bootstrap (2,000 draws): accuracy +13.3 pp
  [+10.0, +16.5], core F1 +7.9 pp [+4.5, +11.4]. 201 of the 653 photos are scorch, so
  these accuracies are not production rates. #32 minus #29, the same recipe and seed on
  another corpus fetch: accuracy -2.1 pp [-4.3, -0.2], core F1 -0.8 pp [-3.6, +2.0].
  Over 224 px (#22), #32 gains +2.1 pp accuracy [+0.0, +4.3] where #29 gained +4.3, so
  read the 336 px gain as about 3 pp.
- **How much gamma 336 varies between runs (12-17):** #33 is the default recipe with
  `SEED=1` on a third corpus fetch. Its INT8 graph passed the drift gate and the bundle
  passed the ship gate. #36 (12-21) is the same recipe with seed 0 on a fourth fetch
  (corpus s3).

  | gamma 336 run | accuracy (%) | core F1 (%) | disease F1 (%) | scorch recall (%) |
  |---|---|---|---|---|
  | #29, seed 0 | 92.2 | 91.4 | 88.7 | 90.0 |
  | #32, seed 0 | 90.0 | 90.6 | 89.8 | 82.6 |
  | #33, seed 1 | 90.7 | 90.8 | 89.9 | 82.1 |
  | #36, seed 0 (corpus s3) | 91.6 | 91.7 | 93.1 | 89.1 |
  | mean | 91.1 | 91.1 | 90.4 | 86.0 |

  Over the four runs accuracy spans 2.2 pp and disease F1 4.4 pp, so a single-run
  difference smaller than that says nothing about a recipe. Scorch recall varies most
  (82 to 90%). #33 minus
  production: accuracy +13.9 pp [+10.7, +17.0]. #33 minus #32: +0.6 pp [-1.4, +2.8].
  #33's lower `val_realworld` F1 (0.833) comes from its own split and is not
  comparable; the same holds for #36's `val_realworld` and `indomain` (corpus s3)
  against #32 and #34. The holdout figures use the identical 653 photos.
- **Training speed (12-18):** #34 repeats #32 on the same corpus snapshot and seed with the
  speed changes of commits c109730b and 897767e7 switched on. It took 97.2 minutes on the
  Colab L4 instead of 137.7, and matched #32 everywhere it was measured.

  | | #32 (eager) | #34 (speed changes on) |
  |---|---|---|
  | §3 detector + probe | 14.0 + probe | 12.8 + 1.0 min, entry published for reuse |
  | §4, 14 epochs | 31.3 min (132 s/epoch) | 19.5 min (81 s/epoch, loader wait ~1 s) |
  | §5 Aqua KD, 30 epochs | 33.5 min (65 s/epoch) | ~15 min (29 s/epoch, validation 0.2 s) |
  | §6 | 51.4 min | ~31 min |
  | best epoch, in-domain disease F1 | 9, 0.892 | 9, 0.891 |
  | INT8 drift on `val_realworld` | +0.0092 | +0.0077 |
  | served holdout: accuracy / disease F1 / core F1 | 0.900 / 0.898 / 0.906 | 0.900 / 0.896 / 0.904 |
  | Aqua holdout accuracy (paired, #34 − #32) | | −0.15 pp [−2.14, +1.84] |

  Compiled training and the merged compiled KD teacher became the notebook defaults
  after this run. The frontier rerun `frontier-336-int8b` reused #34's
  detector and probe through `S3_REUSE_DIR`, skipping about 13 minutes.
- **Frontier 336 INT8, first attempt (12-18, no bundle):** `frontier-336-int8-colab`
  (smooth-mixed INT8) passed the drift gate on `val_realworld` (FP32 0.8829, INT8 0.8815,
  drift +0.0014, CI [−0.0097, +0.0066]), so §6 continued on the CPU. Its kernel was then
  killed for lack of memory in the embedding pass: one 128-photo INT8 ViT-B batch needs
  8.3 GiB, and the kernel already held about 38 GB. Commit e510af53 frees memory before
  §6's CPU passes; `frontier-336-int8b` reruns it.
- **Frontier 336 INT8 (#35, 12-18):** the rerun with e510af53 passed the drift gate
  (FP32 0.8834, INT8 0.8784, drift +0.0050, CI [−0.0134, +0.0031]) and the ship gate, and
  shipped `classifier_int8.onnx` (bundle 136 MB against 362 MB for #30). §6 kept the
  kernel near 6 GB, and available memory never fell below 43.6 GB. 176 minutes on the
  Colab L4 with eager training. Served pipeline on the 653-photo holdout:

  | | accuracy | disease F1 | core F1 | scorch recall |
  |---|---|---|---|---|
  | production 2.7.5 | 0.767 | 0.814 | 0.827 | 0.49 |
  | #32 combined-336 (gamma) | 0.900 | 0.898 | 0.906 | 0.83 |
  | #36 combined-336-live3 (gamma) | 0.916 | 0.931 | 0.917 | 0.89 |
  | #30 frontier-336, FP32 | 0.933 | 0.906 | 0.937 | 0.91 |
  | #35 frontier-336, INT8 | 0.937 | 0.954 | 0.944 | 0.91 |

  #35 minus #32: accuracy +3.7 pp [+1.4, +6.1], disease F1 +5.5 pp [+1.3, +12.4], both
  significant. #35 minus #30: +0.5 pp [−1.1, +2.0], inconclusive (#30 trained on another
  corpus fetch), so INT8 loses nothing measurable. #35 minus production: +17.0 pp
  [+13.9, +20.1].
- **Aqua from #32:** whole image, 653 photos, with the app's MaxLogit floor
  (the then-production bundle's sidecar has none): accuracy 80.7% against
  74.7% for production 2.7.5 (+6.0 pp [+2.9,
  +9.2]), core F1 0.839 against 0.795 (+4.3 pp [+1.3, +7.6]); it abstains on 23 photos.
  Against `default-r`'s Aqua (224 px teacher): +2.4 pp [-0.3, +5.1], inconclusive.
- **INT8 for frontier (CPU sweep, 12-17):** plain dynamic INT8 fails because a few
  channels reach far above the rest. SmoothQuant (alpha 0.5) with per-channel dynamic
  INT8 on all 48 block projections (`smooth-trunk`) passes the gate rule on `frontier-r`
  at 224 px (0.8725 against 0.8785, CI [-0.0139, +0.0017]), but fails it on #30 at
  336 px. Five projections stay 16 to 57x above their median after smoothing
  (0/fc1, 0/qkv, 0/proj, 8/fc2, 11/fc2, the same five at 224 px); `smooth-mixed` keeps
  projections above 12x in FP32.

  | #30 at 336 px | disease F1 (2,132 photos) | INT8 - FP32, 95% CI | rule | holdout accuracy | MB | 10 views, 4 threads |
  |---|---|---|---|---|---|---|
  | FP32 | 0.9118 | - | reference | 93.3% | 345 | 3.7 s |
  | dynamic | 0.1372 | [-0.805, -0.744] | fail | - | 88 | - |
  | `smooth-trunk` | 0.8979 | [-0.0240, -0.0045] | fail | 93.1% | 91 | - |
  | `smooth-mixed` | 0.9080 | [-0.0105, +0.0019] | pass | 93.3% | 119 | 2.0 s |

  This is a diagnostic, not a gate result: #30's own validation fetch is lost, some of
  the 2,132 photos may have been its training photos, and `smooth-mixed` was designed
  after `smooth-trunk` failed on them. A new frontier run must pass section 6 itself.
- **Combined gamma live3 (#36, 12-21):** This repeats #32's default gamma
  336 + area vote recipe, with Aqua distilled from it, and adds
  `LIVE_DETECTOR_EXPORT=True`. It is the first bundle with the `live/` group
  and the first run gated by OOD benchmark v3 (`17a3bbc9`). The corpus snapshot
  is s3 (`5d7b1fef...`), written by the 12-20 live2 run, so this fresh §2 fetch
  makes `val_realworld` and `val_indomain` incomparable with #32 and #34, which
  used corpus s1. It trained 14,102 rows from scratch on a Colab L4 in 116.7
  minutes with no §3 cache. The gamma graph is dynamic INT8 with drift -0.0062
  (not significant); T=0.6748, RAPS mean set size 1.4605.

  The live detector's 320/640 exports had parity max_abs 0.0014 with 0
  crossings. On 817 validation images, 320 px scored P/R/mAP50/mAP50-95 =
  0.6941 / 0.6423 / 0.7006 / 0.4625 and 640 px = 0.7261 / 0.7202 / 0.7704 /
  0.5192. The classifier-head OOD v3 gate passed. Its point rates were scorch
  recall 0.842, non-plant accepted 0.179, difficult false reject 0.038,
  difficult false fire 0.220 and all-healthy false fire 0.162.

  Served holdout on 653 photos was 0.916 accuracy, 0.931 disease F1 and 0.917
  core F1, with 4 abstentions and scorch recall 0.891 (#32: 0.826). Against #32
  this was +0.015 [-0.003, +0.035], +0.032 [-0.009, +0.099] and +0.010 [-0.015,
  +0.038], respectively, all inconclusive. Its Aqua, scored the app's way (whole
  image, MaxLogit floor, 653 photos), ties #32's Aqua: accuracy 80.1% against
  80.7% (-0.6 pp [-3.1, +1.7]), disease F1 -1.4 pp [-4.7, +1.5], core F1
  -0.6 pp [-3.2, +2.1]; it abstains on 16 photos (#32's Aqua: 23).

  The bundle has served gamma and Aqua since 2026-12-21 14:01 UTC, with frontier
  #35 kept. It went in on the then-current server; a server update attempted
  first failed the account grants check (its schema head lagged the migrations,
  fixed in `c2f4b0a7`) and was rolled back. The server moved to `b73618e2` at
  14:44 with the same bundle.
- **Recipe code changes (`73f129d5`, `80fd72e7`):** The notebook can now seal
  the serving vote rule into `classes.json` (`server/bundle.py` and
  `server/pipeline.py` read it and keep equal mean for bundles without it).
  The default notebook recipe is now gamma at 336 px with the area vote
  (frontier got the area vote at 224 px, and 336 px in `a9b6fcd2`), and section 6
  checks Aqua at its own TFLite input size so a 336 px combined run evaluates the
  224 px student correctly.

### OOD benchmark v3 on deployed 2.7.6 heads (2026-12-20)

`server/tools/score_ood_v3.py` measured the **classifier head only** on the
shipped INT8 graphs, matching §6. Each cell gives the point estimate and
95% capture-family bootstrap interval. Each of the 649 photos represents
one family. The 302 healthy families include all 186 difficult plants.

| Bundle | Scorch recall (101) | Non-plant accepted (246) | Difficult false reject (186) | Difficult false fire (186) | All-healthy false fire (302) |
|---|---|---|---|---|---|
| gamma #32 | 0.762 [0.683, 0.842] | 0.179 [0.134, 0.228] | 0.043 [0.016, 0.075] | 0.237 [0.177, 0.296] | 0.162 [0.119, 0.205] |
| frontier #35 | 0.822 [0.743, 0.891] | 0.183 [0.138, 0.232] | 0.027 [0.005, 0.054] | 0.269 [0.204, 0.333] | 0.212 [0.166, 0.258] |
| gamma #36 live3 | 0.842 | 0.179 | 0.038 | 0.220 | 0.162 |

The #36 row is the point rates from its own §6 gate; the capture-family intervals were
not computed for it. §6 now gates each family using rule A, rounding its lower recall bound down
and its upper error bounds up to 0.01.

The **served path** on the same photos (`score_ood_v3.py --served`: blur gate,
detector, crops, area-weighted vote, OOD gate, the app's 1024 px upload) is what
users see. Rejected means `not_a_plant` or an OOD abstention; no photo got any
other abstention.

| Bundle | Scorch recall (101) | Non-plant accepted (246) | Difficult false reject (186) | Difficult false fire (186) | All-healthy false fire (302) | Same-species healthy false fire (116) |
|---|---|---|---|---|---|---|
| gamma #32 | 0.752 [0.663, 0.832] | 0.142 [0.102, 0.187] | 0.086 [0.048, 0.129] | 0.194 [0.140, 0.253] | 0.139 [0.099, 0.179] | 0.052 [0.017, 0.095] |
| frontier #35 | 0.851 [0.782, 0.921] | 0.142 [0.102, 0.187] | 0.043 [0.016, 0.075] | 0.258 [0.194, 0.323] | 0.209 [0.162, 0.255] | 0.129 [0.069, 0.198] |

The served v3 path was not measured for #36 live3, so its served row is omitted.

Paired, frontier minus gamma: scorch recall +9.9 pp [+4.0, +16.8], all-healthy
false fire +7.0 pp [+2.6, +11.3], same-species healthy false fire +7.8 pp
[+2.6, +13.8]: frontier catches more early scorch and fires more on healthy
leaves. The served OOD gate rejects more non-plants than the head alone (0.142
accepted against 0.18) and costs gamma some difficult plants (0.086 rejected
against 0.043). What still passes as a plant: plastic plants (0.46 gamma, 0.50
frontier) and other objects (0.32, 0.37). Senescent leaves are the weakest
difficult kind: called diseased 0.55 (gamma) and 0.71 (frontier), rejected
0.29 and 0.16.

## Where the dataset rounds show up

| round | first run | what it changed in the mix | what moved |
|---|---|---|---|
| v2–v3 supplement (06-15) | 2.6.0 | `supplement` + `doctorp_pepper`; nutrient/scorch supply ×1.5 | scorch R 0.76 → 0.86, nutrient R 0.80 → 0.92 — the biggest defensible gain |
| ag-proxy purge (06-21/25) | 2.6.5, 2.6.7 | `coleaf`, `kaggle_strawberry` out; gray_mold train −43 % | gray_mold precision held on clean foliage; NAP supply −800 |
| v6 boundary negatives (06-29) | 2.6.8 | boundary rows in the eval-eligible pool | healthy precision 0.94; nutrient P 0.68 → 0.75 |
| v7 boundary → train-only @0.9 (07-03) | 2.6.9 | 697 boundary rows pinned to train at 5.8 % of draws | scorch R −0.18, nutrient P −0.18, healthy R −0.05 (real) |
| **v8** (08-08) | 2.7.0 | `split_hint` routing (1,900 / 695 / 787), boundary weight 0.35, field-crop purge, ornamental source swap | in-domain back to the 2.6.8 level; viral/powdery train −556/−325; sentinel scorch arm collapsed (exploratory) |
| holdout carve (08-17) | 2.7.2 | 535 `eval_ok` rows never trained, drawn before every ratio split | first forward-comparable number: holdout mF1 0.863 |
| **v9** (12-15) | 2.7.6 (exp. batch) | early-scorch and houseplant `leaf_spot` families, 77 brown-tip relabels, 419 boxes; train scorch 1196->1507, holdout 535->653 (scorch 116->201, leaf_spot 16->49) | best arm `gamma-336-area` reached 92.19% acc / 91.43% core F1 served on holdout (single seed; none deployed) |
| user-scan fold-in (08-06 export) | none yet | 2,727 exported files, 80 feedback-positive head-class rows | see `DATASET_LABELING_PLAN.md` — the locked test set T must be carved from these *before* any of them enter a supplement |

The honest summary of v8: it fixed the integrity of the in-domain gate (sub-floor
positives no longer grade or calibrate the model; boundary negatives no longer
swamp the physiological classes) and it did not move in-domain capability —
2.6.8 / 2.7.0 / 2.7.1 / 2.7.2 are 0.858 / 0.860 / 0.870 / 0.841, one noise band.
What it could not do is supply the missing photographic regime (early, dull,
edge-confined scorch on a green blade; picked leaf on plain ground), which is
why the collection target moved to first-party v9.

## Sidecar findings (things the archives say that the docs do not)

- **Conformal `alpha` has been 0.6 since 2.7.0.** The §6 grid search minimises
  mean set size subject to audit coverage ≥ 0.9 + 2 SE, and the 2.7.0 grid
  admits α up to 0.6. Because the model is right ~92 % of the time and the set
  always holds top-1, α = 0.6 still audits at 0.98 coverage with sets of 1.5 —
  but `server/conformal.py` reports `coverage = 1 − alpha`, so any 2.7.x bundle
  makes `/api/analyze` advertise **`coverage: 0.4`** while `conformal.json`
  carries `target_coverage: 0.9`. **Fixed 2026-09-21:** `conformal.py` now
  advertises `target_coverage` when the sidecar carries the out-of-sample
  audit that backs it (`coverage_basis = audit_target`), else `1 − alpha`.
- **INT8 drift gate.** Through 2.7.5, INT8 was significantly worse only once
  (2.6.0 on 06-19,
  drift 0.014, CI excluded 0 → FP32 shipped) and was significantly *better*
  once (2.6.9). Every other run: |drift| ≤ 0.011, CI straddles 0. The drift
  gate is doing its job: in the 2.7.6 batch, dynamic INT8 collapsed on ViT-B
  backbones (`frontier-r` -0.801, `siglip2-gamma-colab` -0.435,
  `siglip2-frontier` -0.430) and also tripped the paired-bootstrap gate on
  `gamma-seed1` (-0.021) and `gamma-seed3` (-0.015), so all five fell back to
  FP32 while every other gamma arm shipped INT8.
- **Temperature sits at 0.71–0.85 on every run** (the head is under-confident
  after label smoothing 0.05 + logit adjustment τ 0.5); it never approaches the
  [0.05, 10] validity clamp. Under the converged LBFGS fit in 2.7.6 (and
  served-probability fitting on area-vote arms), T sits at 0.61 to 0.80.
- **The k-NN OOD threshold is stable (0.58–0.66)**; the MaxLogit floor
  auto-disabled on every export from 06-04 to 2.6.9 and only returned with the
  `plant_only` scope in 2.7.0 (2.01) → 2.7.2 (1.75).
- **The DINOv2 linear-probe diagnostic reads 0.84 top-1 on val_realworld** in
  both 2.6.8 (0.839) and 2.7.2 (0.844) after 8 epochs, which is why "features
  are fine, the head and the data are the levers" has held.
- **Classifier latency**: cpu single-thread with hflip TTA ≈ 183 ms p50 since
  2.6.5 (299 ms on the 06-19 FP32 build).

## How to compare two releases (the evaluation-dataset contract)

Five slices are drawn per run in §2, in this order, and the order is the
contract:

1. **`holdout`** (2.7.2+): every `(source, plant_id)` group of the supplement's
   `eval_ok` rows whose `sha1(source|plant_id)` bucket is < 300/1000. Drawn
   *first*, so no ratio split can drain it; leakage against it is resolved on the
   *train* side in §3 (pHash ≤ 6, same-class and cross-class), so the instrument
   is never mutated. Membership is a property of the row, so it stays fixed as
   the corpus grows and a row that was ever held out is never re-admitted.
2. **`val_realworld`** (ratio 0.15, seed 2), **`val_indomain`** (0.10, seed 0),
   **`temperature_cal`** (0.12, seed 3), **`conformal_cal`** (0.15, seed 1):
   group-aware ratio splits over the allowed sources (PlantDoc, iNat, COCO,
   Open Images, DoctorP, `supplement`; never `supplement_train_only`,
   `supplement_boundary`, Kaggle third-party or PlantVillage). Same-plant leakage
   is impossible by construction; same-*regime* overfitting is not, which is the
   whole lesson of 2.7.0–2.7.2.
3. **`val_studio`** = PlantVillage, transfer monitor only.

So: **`val_indomain` stops training, `val_realworld` gates shipping, `holdout`
measures improvement** — and the first two are different rows in every run.

**End-to-end and Stage-1 numbers changed instrument in 2.7.5.** Up to 2.7.2,
`stage1_detection` came from Ultralytics on `detector.pt` at full camera
resolution, and `end_to_end.disease_macro_f1` was the top box's unpadded crop
alone (no `combined` run ever produced it). From 2.7.5 both come from one served
pass: `detector.onnx` with the server's letterbox/NMS, padded crops, the app's
1024 px upload size. `end_to_end.disease_macro_f1` is the served mean vote; the
nearest older quantity is `crop_only_disease_macro_f1`, and even that one now
uses padded crops. Read a cross-boundary delta of a few points as the
instrument, not the model.

**Four recipe changes take effect with the first 2.7.6 run** (made 2026-12-14, before
any 2.7.6 bundle existed, so they are part of that recipe, not a version of their own):

- **Stage 1 no longer trains on photos Stage 2 is graded on.** PlantDoc photos whose
  classifier crops sit in `val_realworld`, `temperature_cal` or the holdout go to
  detector validation instead of detector training (`DETECTOR_HELDOUT_ROOTS`, §3;
  supplement boxes already followed this rule). The detector trains on fewer PlantDoc
  photos, so `stage1_detection` and every served number on those splits are not
  comparable with 2.7.5 and earlier: the old values carried a small optimistic bias
  from a detector that had seen the frame. Read the first cross-boundary delta as
  the instrument.
- **Ratio splits are reproducible.** Groups are sorted before the seeded draw, so the
  same corpus gives the same `val_*` rows on any filesystem. Earlier draws depended on
  directory walk order. The holdout was always a property of the row and is unchanged.
- **Temperature is fitted to convergence** (LBFGS with a strong-Wolfe line search).
  The old fixed-step fit stopped within about 5 to 8 % of the optimum in T on
  synthetic checks, so a T that moves by that much against the ledger's 0.71 to 0.85
  is the fit, not the model. Argmax metrics cannot move with it.
- **The aqua student is validated on the served view** (resize by
  `EVAL_RESIZE_RATIO`, then centre crop), not on a plain resize, so its KD
  validation macro-F1 shifts slightly against earlier runs.

**Supplement-only slices are thin in two classes.** v9's eval-eligible rows hold 6
`pests` and 2 `viral_disease` photos; the holdout drawn from them holds about 4 and 0.
All-class disease macro-F1 on the holdout therefore swings by several points on a
handful of rows (a linear-probe check gave a 95 % half-width of ±0.095 on the
all-class figure, against about ±0.02 for a paired difference over the five
well-supplied classes). Report accuracy, per-class recall and precision with CIs, and
macro-F1 over the supported classes, and say which classes those are.

To compare release A with release B on data *both* never saw:

- **Holdout** — valid for any pair where both trained with the carve (2.7.2 and
  later; 2.7.2 and 2.7.5 share the identical 535 rows). For 2.6.8 or 2.7.0/2.7.1 vs a 2.8.x candidate it is one-sided: the
  old model trained on ~70 % of it.
- **Locked test set T** (`DATASET_LABELING_PLAN.md`, "Locked
  deployment-representative test set") — production scans adjudicated by two
  humans, `first_seen_model_version = never`, private, never in any supplement.
  This is the only slice that can be fair to 2.6.8 *and* to a new candidate,
  because neither trained on it. It is specified and not yet carved.
- **Supplement `eval_ok` rows with `first_seen_model_version` later than both
  candidates** — §2 on this branch routes any row first seen at or before the
  candidate's version to `supplement_train_only`, so v9 rows stamped `never`
  or `> both` are eval-fair to both.
- **OOD sentinel v2** — never trained by 2.7.x, but 2.6.x trained on the same
  species (possibly the same photographs) through `pappu54` (2.7.5 notes
  above); one species, one session, ≥ 11 pseudo-replicates and no non-plant
  arm. Retired in favour of v3.
- **OOD benchmark v3** — use the per-family classifier limits from rule A for
  regression checks and paired served results for comparisons.

The mechanics: score both bundles served (`tools/paired_eval.py --served
--manifest`), then `tools/eval_bootstrap.py` with the capture family as the
resampling unit; read the *difference* CI, not the two point estimates. A CI
that straddles 0 is not evidence, whatever the headline gap.

**Augmentation ablation runs.** A run trained with `TRAIN_AUGMENTATION = 'off'` (§4)
seals profile `serve_parity_v2_geometry_only` instead of `serve_parity_v2_unablated`
(`run_manifest.json → augmentation_profile.version`). Compare it only against a
same-seed default-profile run on the same corpus, label every row by profile version,
and never file it under the release recipe above.
