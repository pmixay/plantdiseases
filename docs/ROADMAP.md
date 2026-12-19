# PlantDiseases — roadmap

**Open work only, in priority order.** Finished work lives in git history; every model
run, with its numbers, lives in `MODEL_HISTORY.md`. Companions: `DATASET_LABELING_PLAN.md`
(data loop, v9 protocol), `../deploy/README.md` (deploy, Android signing/FCM),
`../server/models/MODEL_CARD.md` (version-agnostic pipeline overview).

★ = needs a human decision or a human-only task. Tiers are in priority order, and so
are the items inside each tier. Human (★) and code items run in parallel: a code item
in a lower tier can start while a ★ item above it waits on a person. Code-checkable
items were re-verified against the tree on 2026-12-19 (every item below was still
open); data and human-task items are as last recorded. Line counts are approximate; re-measure before acting on one.

---

## Status

| track | now |
|---|---|
| **App** | 1.9 / versionCode 19 on RuStore since 2026-11-22. The next release, 2.0 / versionCode 20, is prepared on `claude/likikikpa`; the listing text, the account service redeploy and the release steps are left (P0). Plus and Pro are hidden in 2.0 and come back in 2.1 (`ProUi.ENABLED = false`); payment stays off (`ProUi.PAYMENTS_OPEN = false`). |
| **Server** | `main`'s app API and account service have the second-opinion system retired and scan likes, author profiles and scan report/block removed, and following spaces added. For 1.9, which still calls those routes, the reads answer empty (`routes_legacy_app.py`, outside the schema) so its opinion poll stops retrying; the retired writes and profiles answer 404, which 1.9 shows as a failed action. |
| **Model** | 2.7.6 deployed 2026-12-18 (dataset v9; ledger and served holdout table in `MODEL_HISTORY.md`): gamma and Aqua from `combined-336` (ledger #32), 90.0% accuracy on the 653-photo v9 holdout against 76.7% for 2.7.5, and frontier switched on with ledger #35 (336 px, smooth-mixed INT8), 93.7% on that holdout. The default notebook recipe is gamma at 336 px with the area-weighted vote sealed in `classes.json`; frontier also trains at 336 px with that vote. |
| **iPhone** | A SwiftUI app in `ios/` (iOS 18 and later, Liquid Glass on iOS 26 and later) whose screens are rebuilt after the Android app's, with its texts, icons and colours read from the Android sources at build time: scanner, result, species page, plant doctor, garden and care, guide, community with posting and the map, Yandex ID and email sign-in, the account screens. CI runs the PlantCore tests and builds an unsigned `.ipa`; the demo-mode UI tests run on a Mac with `ios/simulator.sh`. The owner has tested it on a physical iPhone; it is not on the App Store. Coverage and differences from Android: `../ios/README.md`. |
| **Accounts backend** | Live on the production VDS under `/id/`; real Yandex flow and deletion verified; email sign-in live (owner, 2026-12-14); privacy policy served at `/privacy.html`; a Telegram alert watches for stuck deletions. No backup job (owner's decision). |
| **Data** | Supplement v9 is published (Kaggle revision of the same handle, 2026-12-07): 3,910 rows after `filter_supplement`, 214 early-scorch and 118 houseplant `leaf_spot` families agreed by agent review, 77 v8 brown-tip negatives relabelled to scorch, leaf boxes on 419 rows. The 2.7.6 experiment batch (13 arms, none deployed) trained on v9 (14,154 train rows on the s0 snapshot; 653-photo holdout with 0 viral and 3 pests photos). OOD benchmark v3 was built and published on 2026-12-19 (private Kaggle `maxayyt5/plantvision-ood-benchmark-v3`): 649 photos, one family each, with scorch on 12 houseplant species (101 families), healthy false-fire from the same species (116), non-plant (246) and difficult plant (186); notebook §6 scores it in place of v2, advisory (`REQUIRE_OOD_BENCHMARK = False`). The locked set of real app photos (formerly T_v1) is planned as an arm of v4. |
| **Code / CI** | `main` is at #190. Work since 2026-11-24 is on `claude/likikikpa` (PR #191, open): OpenRouter replaced by an OpenAI-compatible backend (codex-lb), consented error reports enabled in production, the dataset round tool (`server/tools/dataset_round.py`), the in-app Community Rules accepted at sign-in, a prompt-cache check on the staff panel's Status page, the Plus plan and the panel's Subscriptions page, the YooKassa order ledger (merged 2026-12-14, switched off), push delivery through FCM (2026-12-14, off until the host has the key), shared-scan moderation in the staff panel, season defaults that follow the phone's hemisphere, Android UI polish. Deployment is one Docker stack for both services (`deploy/compose.yml`, the only production configuration; the systemd unit, start scripts and `config.example.json` are gone); the host has run it since 2026-12-14 (cleanup left, P0). Compatibility code for app and server versions before 1.8 was removed on 2026-12-14: the app's database migrations start at schema 5 and the community store upgrades from the 1.8-era server's shape. The server job gates on ruff, mypy (every server module) and pytest; every app response is checked against the app's own models (`tests/app_contract.py`). |

---

## P0 — Production

- [ ] ★ **Release app 2.0 on RuStore.** Done on the branch on 2026-12-19: version 2.0 /
      versionCode 20 (the recovery build is 21), a proprietary `LICENSE`, the tour's
      Aqua chip and doubled bottom inset fixed, the review prompt no longer covering the
      reminder sheet, email code limits per address from one IP with soft and hard
      global caps, and Plus and Pro hidden until 2.1 (`ProUi.ENABLED = false`, on the
      iPhone too: no plans card in Profile, limit dialogs only say that signing in gives
      a bigger allowance, the lunar calendar open to everyone). The owner keeps the plan
      limits as they are. Left:
      1. ★ The "why not just ask a chatbot" text for the RuStore listing.
      2. Redeploy the account service: the host runs this branch, but the new email
         limits take effect only after an `up -d` with the new image
         (`EMAIL_CODE_GLOBAL_HARD_DAILY_LIMIT` must not be below
         `EMAIL_CODE_GLOBAL_DAILY_LIMIT` in the env file, or the service will not start).
      3. Publish the current `privacy.html`, check that the served Aqua sidecar carries
         `ood` (notebook §5 writes it on every combined run and the deployed Aqua is from
         #32; only apps after 1.9 read it), and ship the `app-release.apk` of a green CI
         run of the release commit (`deploy/README.md` §10).
- [ ] **Clean up after the move to the Docker-only stack.** The host has run
      `deploy/compose.yml` from `/opt/pd-account-prod/repo` since 2026-12-14. Checked
      2026-12-17: all containers healthy, the site answers, `plantdiseases.service` is
      inactive and disabled. After a quiet week:
      1. Remove the unit file, `/opt/plantdiseases`, `/etc/plantdiseases`, the `plantd`
         user and the old copies under `/opt/pd-account-prod/deploy/`. Before deleting
         `/etc/plantdiseases/config.json`, compare it with `deploy/compose.yml` once
         (rate limit 25 per second with burst 40, the three LLM model ids, the 4 GB
         memory cap).
      2. Reinstall the deletion alert (`deploy/README.md` §8.4: it now reads the app
         queue inside the container).
- [ ] **Watch 2.7.6 in production for a week.** Deployed 2026-12-18: gamma and Aqua from
      `combined-336` (ledger #32), frontier switched on with the INT8 bundle of #35
      (`PROD_FRONTIER_ENABLED=true`). On the host a 3,072 px photo with four plants took
      6.4 s on frontier with a 1.26 GB peak; frontier shares the one inference slot with
      gamma on a 3.8 GB host. The FP32 frontier (#30) is kept on the host for rollback
      until then. Three gamma 336 runs (#29, #32, #33) average 91.0%, spread 2.2 pp.

---

## P1 — Scorch, the model's critical path

Scorch is judged on the 653-photo v9 holdout, a single source mix, and since
2026-12-19 on OOD benchmark v3 (notebook §6, advisory): 101 scorch families on 12
houseplant species plus the non-plant and difficult-plant arms. Its README on Kaggle
holds the build, review and independence record.

- [ ] ★ **Wide whole-plant shots: the area vote lets the whole frame decide.** Audit of
      the deployed path on 2026-12-18, after the owner's first look at 2.7.6 on internet
      photos (a scorched *Scindapsus pictus* in a pot called healthy at 45% by gamma and
      leaf scorch at 76% by frontier; a blotched banana called healthy at 69%). The
      served path is what §6 measured: the notebook's served pass mirrors detector,
      crops, vote and the app's 1024 px upload, and on `val_realworld` (#32, 2,132
      photos, disease macro-F1) the served vote scores 0.876 against 0.867 for the whole
      frame alone, 0.870 for the equal vote and 0.758 for the crops alone. So nothing
      between the model and the screen makes gamma look worse than §6 says. The
      failure is the vote's trade-off: crops weigh their share of the frame and the
      frame weighs 1.0, so on a wide shot with small leaf boxes the frame is 80% or
      more of the vote. On the Scindapsus (cut from the screenshot, 520 px) all four
      leaf crops said diseased (leaf spot 0.36 to 0.65, scorch up to 0.28) and the frame
      said healthy 0.87; served: healthy 0.715 with `uncertain_healthy`. The equal vote
      would have said leaf spot 0.40. The banana is a plain miss: its largest crop
      (56% of the frame) says healthy 0.96. No slice measures wide shots apart, so a
      vote change cannot be judged yet: label the owner's evaluation photos as a
      collection round (`DATASET_LABELING_PLAN.md`), report served accuracy on a
      wide-shot slice, and only then try a frame weight below 1.0 as one knob.

---

## P2 — Code that unblocks the data loop (no data needed)

- [ ] **OOD benchmark v3 follow-ups that block nothing yet** (details in
      `DATASET_LABELING_PLAN.md`): per-row rights for internet sources (a rights
      record is per source today; the non-plant arm doesn't need it), and per-arm
      floors, since `OOD_ARM_FLOORS` is keyed by species and scorch-only (decide when
      `REQUIRE_OOD_BENCHMARK` returns).

---

## P3 — Model experiments (GPU machine, 2.7.6 follow-ups)

`MODEL_VERSION = '2.7.6'` (notebook §1; deployed 2026-12-18); default mode
`combined` now trains gamma ViT-S/14 at 336 px with the area-weighted vote sealed in
`classes.json` (plus distilled Aqua MobileNetV3-Small), and frontier trains at 336 px
with the same vote. Read "Completed in the 2.7.6 batch" and "Settled — do not retry"
before proposing a lever.

- [ ] **Check the 12-18 training defaults on frontier, and the overlap switches.**
      Compiled training and the merged compiled KD teacher became the defaults after the
      combined check (#34), but no frontier run has used compiled training. Rerun #35's
      recipe with them plus `S6_OVERLAP_CUDA_EVAL`, and #34's with `KD_OVERLAP_DRIFT`
      (commit c85de686, off by default, never run on a GPU); compare the holdout and the
      time.

---

## P4 — Product

- [ ] ★ **Switch push delivery on (answers arrive at once, not at the next
      half-hourly check).** The code is on `claude/likikikpa`: the app API reports
      new answers to the account service, which queues a job per account and sends
      a contentless FCM wake-up (`type` and the community actor, nothing else); the
      phone then runs its usual answer check, which stays as the fallback
      (`deploy/README.md` §5.3). The compose file has push on by default, and
      nothing is sent until the host has the key file. The push disclosure in both
      privacy policies is approved (owner, 2026-12-14; `push_provider` in
      `deploy/release-policy-gates.json`). Left: (1) publish the current
      `privacy.html` on the site; (2) on the host, after the move
      to the Docker stack (P0): the Firebase service-account key file and an
      `up -d`, which also runs migration `0017`; (3) ship an app build with the
      receiver: 1.9 has none, and the account service registers only builds that
      say they handle the wake-up, so 1.9 keeps polling and none of its tokens are
      stored; (4) check one real delivery on a phone, and one dead token:
      the sender reads FCM's `UNREGISTERED` from the error body's `details`, a
      shape written from the SDK's behaviour and not yet seen live (a wrong guess
      shows as `fcm_not_found` on the status page and leaves the device
      registered, it never removes a live one).
- [ ] **iPhone Aqua is pinned to 2.7.5 and resizes with aliasing.** `ios/App/Aqua.swift`
      accepts only the 2.7.5 graph's digest and bundle digest, so with 2.7.6 deployed
      a fresh install cannot download Aqua (an installed 2.7.5 graph keeps running).
      It also draws the full-resolution photo into the 224 px input with
      `interpolationQuality = .low` in one step, the aliasing Android's Aqua had until
      2026-12-18 (`util/PilResize.kt` now ports Pillow's bilinear resize, which the
      notebook trained with). Measured on the 2.7.6 student with 20 photos at a 1000 to
      2000 px decode: one-step bilinear moved the class distribution by 0.11 to 0.17
      total variation on average and changed the top-1 class on 3 to 4 of them.
      Port the same resize into `Sources/PlantCore` and read the profile from the
      sidecar instead of a pinned digest.
- [ ] ★ **Check `util/PlantHealth.kt` thresholds against real scan histories.**
      `PlantHealth` turns a plant's scans into the one status the plant header, the
      health card and the room list show. Each scan scores 0 to 100: a healthy
      verdict 50 + 50 × confidence, a disease verdict 50 − 50 × confidence. The
      tunables: only scans from the last 60 days count; no score before 2 of them;
      HEALTHY needs the latest score ≥ 75 (healthy at ≥ 0.5 confidence) and no
      decline; POOR needs the last 2 or more scores < 25 (disease at > 0.5 confidence
      each), the first of them at least a day before the latest, so retakes in one
      sitting confirm nothing;
      a change of 10 points or more against a scan at least 7 days older is a trend,
      less is noise; under a treatment plan, RECOVERING needs ≥ 70 % of due work done
      and a healthy reading or a rising trend. They were reasoned, not measured:
      compare them with a few real plants before trusting a red "Poor condition".
      Android and iOS share 13 synthetic histories in `android/app/src/test/resources/health.csv`
      to check boundary behavior. Real-world calibration is still open.
- [ ] ★ **Live scan, Android admin test ([design](LIVE_SCAN.md)).** Run the
      [detector export](LIVE_DETECTOR_EXPORT.md) on the GPU worker, verify both
      TFLite graphs and check the complete bundle. A missing bundle leaves only
      framing and lighting guidance. Exercise the 2D and AR camera paths,
      per-leaf Aqua votes, explicit Gamma and species review, local highlights
      and image-free reports on real phones. Measure FPS, memory, thermal load,
      tracking loss and model parity. ★ Set exit criteria in §4.7 before testing.
      Collect 300 to 500 labelled passes for calibration and reserve at least 50
      separately labelled plants for the [audit](LIVE_SCAN_AUDIT.md). Validate the
      short-term depth matches on overlapping leaves. Cross-session matching
      and an annotated spot detector remain open. The current highlights
      show model sensitivity only.
- [ ] **A stranger can void a member's password-reset code.** Reset confirm takes only
      the address and the code, and a code dies after five wrong guesses from any IP
      (that limit has to stay global, or guessing scales with IPs). So someone who knows
      the address can kill each reset code as it is mailed. Sign-up and adding an
      address are safe: they need the pending token or the session. Fix: the reset
      request returns a token like sign-up's `pending_signup_token`, confirm requires it
      and the five guesses count per token; the app and the iPhone app send it.

---

## Later — not scheduled

- **2.8, from leaf classifier to plant doctor.** Waits for a stable scorch/nutrient
  boundary. Real-distribution data at scale (production scans; DoctorP already feeds
  starved classes); multi-label (sigmoid head, per-class thresholds and conformal,
  after the boundary is stable, never during); segmentation instead of a box, for
  measured lesion area and severity.
- ★ **Selling Plus and Pro.** Blocked on an owner with a confirmed Gosuslugi
  account. The plans come back on screen in 2.1 (`ProUi.ENABLED = true`, which also
  locks the lunar calendar behind the plans overlay again); payment is off (`ProUi.PAYMENTS_OPEN = false`,
  `YOOKASSA_MODE=off`, `RUSTORE_LIFECYCLE_ENABLED` / `RUSTORE_CHECKOUT_ENABLED` off).
  Merged 2026-12-14 from `feature/yookassa-payment-v2`: checkout moved from the RuStore
  pay sheet to a server-owned order ledger for YooKassa (one prepaid period per order,
  no auto-renewal; migration `0016_yookassa_orders`), prices come from one catalog file
  shared by the server and the Android build, and the RuStore SDK only restores earlier
  subscriptions (its validation and callback inbox stay in the code). What exists is the
  ledger and its tests against an injected sandbox provider: the service only starts in
  the `test` environment and the schema accepts sandbox orders only. Opening it needs a
  real provider adapter (HTTP client, keys, webhook address), lifting the sandbox-only
  constraints, a privacy-policy entry for the payment processor, a sandbox purchase test
  and the app switch. A RuStore subscription does not gate checkout (the check was
  removed 2026-12-14: none was ever sold). Open question from the merge review: a way
  out of an unpaid order when a member picks another plan (today: wait until the
  provider expires it). Runbook: `docs/YOOKASSA_DEPLOYMENT.md`. Also a
  decision on the achievement discount: the account service
  already derives 2 % per achievement up to 40 % (`/v1/me/community-reward`). With the
  server setting each order's amount it no longer needs a store product per step, but
  neither the catalog nor the order amount applies it yet.
- ★ **VK ID sign-in.** Blocked on an owner with a confirmed Gosuslugi account.
  Merged and switched off; it also needs VK registration.
- **Delete `routes_legacy_app.py`** (with `tests/test_legacy_app_routes.py` and
  `tests/fixtures/app_1_9_models.kt`) once few installs still run 1.9, i.e. after the
  next app release: it answers 1.9's retired-feature reads with empty shapes.
- **OOD benchmark v4: add a real-photo arm from the app** (what was planned as the
  separate locked test set T_v1, folded in on 2026-12-18). Consented app scans with
  user feedback, labelled by two people blind to the model and the user, whole plants
  kept out of every supplement and never trained on; the recipe is the carve rule in
  `DATASET_LABELING_PLAN.md` ("Locked deployment-representative test set"). It is the
  only slice that measures what users actually photograph; it grades nothing until
  each scored class has about 100 plants.
- Spider-mite split from `pests` (precision already high).
- More UI languages (server content is already bilingual).
- Expert-human consultation (ties into 2.8 safety escalation; builds on the forum).

---

## Model track: reference

### Synthetic scorch

Owner's choice (2026-11-14): try generated images for the weak class. An independent
review of the first synthetic batch (`scorch_synthetic_100`) found the stage right
(all early, edge-confined) but said do not train on it as it stood: only scorch was
synthetic, so "generator look ⇒ scorch" is easier to learn than the rim; the 100
images are about 10 templates (lesion position tied to species, 10 fixed scenes);
about 20 are ambiguous against healthy / `leaf_spot`; 3 fail the server's blur
statistic and 11 boxes need redrawing.

The v9 minimum round (2026-11-27) settles the rule: AI-generated photos may be up to
5 % of a round's kept photos, always `train_only`, one family per template, spread
across classes, agent-reviewed like any other photo (`server/tools/dataset_round.py`
enforces the cap). A larger synthetic share
would need its own run first: a matched synthetic healthy image per scorch image,
lesion position, extent and colour randomised independently of species, a
`supplement_synthetic` source at reduced weight in no `allowed_sources`, then one
paired `SEED=0` run with real-only evaluation, stopping if healthy false alarms
rise or scorch recall's CI straddles 0.

### Completed in the 2.7.6 batch (2026-12-16)

Closed from P1 and P3 after the 13-arm v9 experiment batch (full ledger and served
holdout comparison in `MODEL_HISTORY.md`):

- **2.7.6 on v9 with the augmentation ablation:** 13 arms run on v9 (`SEED=0` snapshot
  plus gamma seeds 1 and 3); `aug-off` (`serve_parity_v2_geometry_only`) was
  inconclusive on disease F1 (+4.83 pp, CI 1.53 to 9.09, inside the 9.32 pp gamma seed
  range) and doubled healthy false fires (4.04% to 8.08%), so default augmentation stays.
- **Crop-vs-whole gap:** fixed by the area-weighted vote (`SERVE_VOTE =
  area_weighted_mean`, sealed in `classes.json`), lifting the same gamma bundle from
  0.784 to 0.887 accuracy and 0.762 to 0.852 disease F1 (+9.0 pp, CI 4.3 to 16.7), and
  frontier from 0.877 to 0.931 accuracy and 0.873 to 0.924 disease F1 (+5.1 pp, CI 1.8
  to 10.0) on the 653-photo holdout.
- **Aqua distilled from the 336 px teacher:** 80.7% on the 653-photo holdout against
  74.7% for the Aqua in production (+6.0 pp, CI 2.9 to 9.2); it is in the `combined-336`
  bundle (#32).
- **INT8 that frontier survives (12-18):** `INT8_RECIPE = 'smooth-mixed'` keeps the five
  outlier projections in FP32 and passed the unchanged section 6 drift gate (+0.0050);
  the #35 bundle scores 93.7% on the holdout, level with #30's FP32 graph.
- **Frontier resolution:** 336 px adopted so every server family shares one input
  size. On the holdout it ties the matched 224 px control (0.933 accuracy each).
- **Backbone and resolution:** 336 px adopted for gamma (`gamma-336-area`: 92.19%
  accuracy, 91.43% core F1 on the 653-photo holdout); SigLIP 2 (`siglip2-gamma`,
  `siglip2-frontier`) did not beat DINOv2, and dynamic INT8 lost 0.435 / 0.430
  disease F1 against the 0.05 fail limit, so both shipped FP32.
- **`USE_REGISTERS`:** dropped by the owner (no gain on the frozen-feature screen, not
  run on GPU).
- **Domain-robust training objective:** cross-source SupCon at weights 0.1 and 0.3
  (`supcon-w01`, `supcon-w03`) gave no clear gain over default gamma (+1.87 and +1.56
  pp disease F1, both inconclusive inside the seed band).

### Settled — do not retry

Each was run as a single knob and measured; re-proposing costs a run. The scorch
numbers come from the v2 hibiscus arm, a one-species regression alarm that the
2026-08-23 audit withdrew as evidence. So read every row but the last as "do not
retry on the same instrument": a lever may be reopened once OOD benchmark v3 or the v9 holdout can
judge it. Only the temperature row is arithmetic and stays closed.
Rows marked "(2.7.6 v9)" were judged on the 653-photo v9 holdout or dropped by the
owner.

| lever | verdict | why |
|---|---|---|
| `CLASS_LOGIT_BIAS` | dead | best bias inside the 0.12 false-fire ceiling gives hibiscus 0.323; the floor needs 0.417 false-fire |
| regime-aware sampling | falsified | hibiscus 3/31 → 4/31, p=1.000 |
| regime-stratified conformal | falsified | dull stratum already better covered (0.972 vs 0.965) |
| margin-preserving preprocessing | not supported | probe +0.013 vs a +0.03 bar; letterboxing made 2.7.2 worse |
| sampler weights generally | falsified | `kaggle_ornamental` 1.0 → 0.35 left scorch flat, cost healthy recall (McNemar p=0.0074) |
| temperature refitting | impossible | `argmax(z/T) == argmax(z)`; moves confidence only |
| SigLIP 2 backbones (2.7.6 v9) | not supported | no better than DINOv2 on the 653-photo holdout (`siglip2-gamma` +1.83 pp, `siglip2-frontier` -1.89 pp, both inconclusive) and dynamic INT8 lost 0.435 / 0.430 disease F1 (fail limit 0.05) |
| `USE_REGISTERS` (2.7.6) | dropped | dropped by the owner; no gain on frozen features |
| cross-source SupCon 0.1 / 0.3 (2.7.6 v9) | not supported | +1.87 and +1.56 pp disease F1 vs gamma, both inconclusive inside the 9.32 pp seed range |

Run-to-run noise is ~2 pp at `SEED=0`; read any single-knob delta inside it as noise.

---

## Decisions

- **Reliability and safety first.** Precision, honest uncertainty and OOD/blur
  refusal over headline recall/F1.
- **Data over architecture.** The ceiling is data and precision.
- **One species surface.** `SpeciesDetailActivity` only; everything else embeds
  `ui/common/SpeciesInfoCardView`.
- **Knowledge cards are best-effort**, never blocking (LLM + cache, graceful `available:false`).
- **No new disease classes** until the scorch/nutrient boundary is stable.
- **Target store: RuStore.** No Google Play.
- **The next app release is 2.0** (owner, 2026-12-19). Until it is published, 1.9 is
  the version on RuStore.
- **No backups of production data** (owner's decision, 2026-11-14). A lost VDS
  loses the accounts and the community store; there is nothing to restore from.
- **Cost cap is the LLM gateway's own limit** (codex-lb's per-key token/cost
  limits and the pooled accounts' usage limits; OpenRouter is gone since
  2026-11-27); no in-server price ceiling and no dependency lockfile are planned.
- **No retention or training terms are required of the LLM backend** (owner's
  decision, 2026-11-27): the privacy policy says OpenAI processes the requests
  under its own terms.
- **Consented error reports are recorded in production** (2026-11-26); staging
  keeps them off.
- **Release signing runs in CI** (owner's decision, 2026-11-14): the android job
  signs with the permanent key from repository secrets.
- **Yandex is the only external sign-in** (owner's decision, 2026-11-28).
  Email/password is the next auth item (P4).
- **Yandex verification is not pursued** (owner's decision, 2026-11-28): the app
  works unverified.
- **VK ID and subscriptions wait in "Later"**, blocked on an owner with a
  confirmed Gosuslugi account (2026-11-28). VK ID stays switched off.
- **Plus and Pro are hidden in 2.0 and come back in 2.1** (owner's decision,
  2026-12-19, replacing "shown, not yet sold" of 2026-11-30). `ProUi.ENABLED = false`
  removes the profile's plans card and the plans screen; a limit dialog names no
  plan and only tells a guest that signed-in accounts get a bigger daily allowance;
  nothing is locked behind a plan, so the full lunar calendar is open to everyone.
  The limits themselves are unchanged and still enforced by the server. In 2.1 the
  app lists Free, Plus and Pro again and the lunar calendar sits behind a glass
  overlay whose button opens the plans; payment stays off
  (`ProUi.PAYMENTS_OPEN = false`) until checkout is live. Daily limits (analyses, larger-model analyses,
  identifications, Plant Doctor messages, care plans): guests 5, 1, 10, 5, 10;
  Free 15, 5, 30, 15, 30; Plus 30, 10, 60, 30, 60; Pro 60, 20, 120, 60, 120.
  Plus and Pro questions rank higher in Community (`forum_posts.priority`).
  Only uncached work counts against the limits.
- **Account data stays on the German VDS** (owner's decision, 2026-11-13).
- **Scans by area are for community members** (owner's decision, 2026-11-22).
  Joining means location access plus sharing; there is no separate sharing switch.
  Worldwide popular counts everyone with consent, anonymously, location or not.
- **Shared scans carry no identity** (2026-11-23): a shared scan opens as a photo
  with its diagnosis, distance and time; no likes, author, profile, report or block.
  Forum blocks keep the blocked-authors list. New posts and answers with photos
  always send training consent; there is no switch.
- **Bilingual data stays in Kotlin where both languages are needed at once**
  (2026-11-24): offline scan cards, disease names and the species catalog are
  saved with each scan in EN and RU from plain-JVM code. `BilingualTablesTest`
  guards them; on-screen text goes to string resources (`StringParityTest`).
  The remaining `isRussian(` calls pick server or stored EN/RU fields.
- **SQLite stores share `server/sqlite_store.py`** (2026-11-24): connection
  setup and `add_column_if_missing`; schema, migrations and pruning stay per
  store. No `PRAGMA user_version`: each store's idempotent checks run once per
  process and are cheap. Telemetry keeps day granularity (it stores only the
  error's day, by design), so it has no rolling-24 h counter to align.
- **Responses are checked against the app, not described in OpenAPI**
  (2026-11-24): `server/tests/app_contract.py` reads the Android DTOs and the
  test client fails any 2xx JSON response from an app route that would not
  decode in the app (49 routes). No `response_model`:
  FastAPI would validate and filter live responses, so a wrong model becomes a
  production 500 or a silently dropped field.
- **One JSON library on Android: kotlinx.serialization** (2026-11-24). Gson is
  gone; `@SerialName` names are unchanged, so rows and cache files written by the
  Gson-era app keep decoding.
- **No Compose migration, single `:app` module.**
- **Stay free and honest.** Calibrated, OOD-aware, offline-capable, privacy-first.
  Diagnosis and Community reading need no account; Community writes need a verified
  Yandex sign-in (email/password is in no released app yet). Posts stay linked to
  the pseudonymous actor until the account is deleted.
- **Not planned:** a first-launch intro video; room-level care defaults
  (`RoomEntity.baselineLux` stays unused).
- **The data loop is local.** Collect and judge offline → Kaggle supplement → notebook pulls it.
  Production data enters it only through a server export bundle that the owner
  processes and labels offline (2026-11-24); no notebook cell reads a server export.

---

## Working agreements

- **Training runs on a rented GPU machine, never locally** (vast.ai, RTX 4090 or 5090,
  about 32 GB RAM and 100 GB disk; a run took ≈20–35 min on the Colab A100 used
  before and is not timed on the new machine yet) via `server/train_notebook.ipynb`. Edit the notebook or pipeline code and hand the
  maintainer the cells.
- **Model choice for delegated work.** Pattern already in the repo → Sonnet 5 (spell
  out scope). New architecture across many files → Opus 5 (`effort: xhigh`; state the
  boundary, don't ask it to double-check). Undecided design → Fable 5, once. Omit
  `thinking`; give intent and constraints.
- **RU string review is a standing gate.** Review the `values-ru/strings.xml` diff on every merge.
- **CI:** see `CLAUDE.md` and the `.github/workflows/ci.yml` header. A branch matching
  no push glob gets no CI (that is how #158–#167 merged unbuilt); any new branch
  automation adds its prefix to the trigger list in the same commit.
