<div align="center">

<img src="docs/assets/hero.svg" alt="PlantDiseases — snap a leaf, get a diagnosis you can trust" width="100%">

<br>

[![CI](https://github.com/pmixay/plantdiseases/actions/workflows/ci.yml/badge.svg)](https://github.com/pmixay/plantdiseases/actions/workflows/ci.yml)
![Android 12+](https://img.shields.io/badge/Android-12%2B-3DDC84?logo=android&logoColor=white)
![Kotlin](https://img.shields.io/badge/Kotlin-Material%203-7F52FF?logo=kotlin&logoColor=white)
![FastAPI](https://img.shields.io/badge/FastAPI-ONNX%20Runtime-009688?logo=fastapi&logoColor=white)
![EN · RU](https://img.shields.io/badge/UI-EN%20%C2%B7%20RU-2A6B46)
![License: proprietary](https://img.shields.io/badge/license-proprietary-lightgrey)

[What it does](#what-it-does) · [Classes](#what-it-recognises) · [How it works](#how-it-works) · [Status](#project-status) · [Quick start](#quick-start) · [API](#api) · [Docs](#documentation)

</div>

---

## What it does

Point the phone at a houseplant leaf. A two-stage model finds the leaf, classifies
it, says how sure it is — or says it can't tell — and the app turns the verdict into
a care plan you can follow.

| | |
|---|---|
| 📷 **Diagnose from a photo** | 9-class verdict with calibrated confidence, top-3 alternatives and a conformal prediction set. A blur gate and an out-of-distribution gate refuse shots the model shouldn't judge. |
| 📴 **Works offline** | With no connection the app switches to the on-device **Aqua** model by itself: a MobileNetV3-Small TFLite file, downloaded once from your server and cached. No network at scan time. |
| 🩺 **No photo? Describe it** | Symptom triage diagnoses from a checklist when the camera or the ML pipeline can't be used. |
| 🌍 **Bilingual care plans** | Every diagnosis ships in English and Russian: description, treatment checklist, prevention, watering / feeding / humidity schedule, red flags. |
| 🪴 **Personal garden** | Plants grouped into rooms, scan history per plant, a month-grid care calendar, treatment plans, watering and feeding reminders, a lunar calendar, side-by-side photo comparison and a health trend. |
| 🤖 **AI plant doctor** | Opt-in chat scoped to your scan's diagnosis (any OpenAI-compatible backend; codex-lb in production). |
| 🔎 **Species ID** | PlantNet identification fills in what the plant *is*, because that changes what you'd call the problem. |
| 👥 **Community** | Opt-in shared scans on a map and nearby feed, plus a forum where growers answer each other. Anonymous: no account, no login. |

| Scan result | Garden | Care calendar | Community map |
|:---:|:---:|:---:|:---:|
| ![Leaf spot result](docs/assets/screenshots/result.png) | ![Garden with four plants](docs/assets/screenshots/garden.png) | ![Calendar with reminders](docs/assets/screenshots/calendar.png) | ![Community map](docs/assets/screenshots/map.png) |

Android screenshots use demo data. Map © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright).

Every optional integration (PlantNet, the LLM backend) degrades to a clear
"not configured" state instead of failing.

---

## What it recognises

Nine classes — eight plant states and a real `not_a_plant` rejection head. `leaf_spot`
merges bacterial and fungal spots and `pests` merges mealybugs and scale: in each case
the two can't be reliably told apart from a phone photo. Photos are the in-app guide
examples.

<table>
<tr>
<td align="center" width="33%"><img src="docs/assets/classes/healthy.jpg" width="220" alt="Healthy"><br><b>Healthy</b><br>Здоровое растение</td>
<td align="center" width="33%"><img src="docs/assets/classes/leaf_spot.jpg" width="220" alt="Leaf spot"><br><b>Leaf spot</b><br>Пятнистость листьев</td>
<td align="center" width="33%"><img src="docs/assets/classes/powdery_mildew.jpg" width="220" alt="Powdery mildew"><br><b>Powdery mildew</b><br>Мучнистая роса</td>
</tr>
<tr>
<td align="center"><img src="docs/assets/classes/gray_mold_botrytis.jpg" width="220" alt="Gray mold"><br><b>Gray mold (Botrytis)</b><br>Серая гниль</td>
<td align="center"><img src="docs/assets/classes/leaf_scorch_underwatering.jpg" width="220" alt="Leaf scorch"><br><b>Leaf scorch (under-watering)</b><br>Краевой ожог</td>
<td align="center"><img src="docs/assets/classes/nutrient_deficiency.jpg" width="220" alt="Nutrient deficiency"><br><b>Nutrient deficiency</b><br>Дефицит питания</td>
</tr>
<tr>
<td align="center"><img src="docs/assets/classes/pests.jpg" width="220" alt="Sap-sucking pests"><br><b>Sap-sucking pests</b><br>Сосущие вредители</td>
<td align="center"><img src="docs/assets/classes/viral_disease.jpg" width="220" alt="Viral disease"><br><b>Viral disease</b><br>Вирусное заболевание</td>
<td align="center" valign="middle">🚫🌿<br><b>Not a plant</b><br>Не растение<br><br>a trained rejection class, so a shoe or a screenshot is refused rather than diagnosed</td>
</tr>
</table>

The API also accepts **out-of-head** feedback labels the classifier does not predict
(`edema`, `sunburn_or_scorch`, `other`, and `is_a_plant` — the one-tap "the reject was
wrong" correction). They are stored with `out_of_head=1` and feed the retraining loop.
The canonical class list is `DEFAULT_CLASS_NAMES` in [`server/classifier.py`](server/classifier.py);
at runtime the manifest-bound `classes.json` is the source of truth.

---

## How it works

<img src="docs/assets/pipeline.svg" alt="Inference pipeline: blur gate, leaf detector, classifier, calibration, OOD gate, bilingual diagnosis; plus the on-device Aqua tier" width="100%">

- **Two stages, because a room is not a leaf.** YOLOv8n finds the leaf first, so the
  classifier (frozen DINOv2 ViT-S/14 + LoRA + MLP head) sees a tight crop. Votes from the
  top crops and the whole frame are averaged.
- **Two gates that can say "I can't tell".** The *blur gate* stops an unfocused shot
  before any model runs (`image_quality` abstention). The *OOD AND-gate* abstains only
  when the detector, an embedding-space k-NN distance, **and** the absence of a
  `not_a_plant` veto all agree.
- **Calibrated, never rewritten.** Temperature scaling plus RAPS conformal sets;
  post-processing never swaps the argmax for a lower-probability disease, it only adds
  soft warnings (`uncertain_healthy`, `disease_suspected:*`, `low_confidence`).
- **Fail-closed artefacts.** The server refuses to boot unless one complete,
  notebook-produced bundle verifies byte-for-byte (size + SHA-256) against its manifest.
  No demo fallback, no auto-download.

### Model tiers

| Tier | Backbone | Where it runs |
|---|---|---|
| `aqua` | MobileNetV3-Small distilled from `gamma` → TFLite float32 | **On the phone, offline.** Blur gate and `not_a_plant` head; no calibrated OOD overlay. |
| **`gamma`** | frozen DINOv2 ViT-S/14 + LoRA + MLP head → ONNX | **Server default.** Full pipeline above. |
| `frontier` | frozen DINOv2 ViT-B/14 + LoRA + MLP head → ONNX, INT8 (smooth-mixed) | Server CPU, off unless `FRONTIER_ENABLED` (on in production since 2026-12-18, several seconds per photo). Offered as a re-check of uncertain results; the button stays disabled until it is enabled. |

The app picks the tier itself, with no picker: Aqua when it is offline, Gamma otherwise.
An uncertain Gamma result (low confidence, a two-class conformal set, "uncertain
healthy", an inconclusive rejection) gets a "Check with the larger model" button
that re-runs the photo on `frontier` and replaces the result.

An unknown family falls back to the default; an unavailable one answers `available:false`
rather than erroring. Training happens only in the notebook, on a rented GPU machine:
[`server/train_notebook.ipynb`](server/train_notebook.ipynb) — the server and the app only
load, verify and run models. Pipeline contract: [`MODEL_CARD.md`](server/models/MODEL_CARD.md).

---

## Project status

**Deployed:** model **2.7.6** (2026-12-18: gamma and Aqua from ledger #32, frontier from #35) · app **1.9** · 95 API operations.
Per-run numbers live in [`docs/MODEL_HISTORY.md`](docs/MODEL_HISTORY.md); the roadmap
below is a summary of [`docs/ROADMAP.md`](docs/ROADMAP.md).

<img src="docs/assets/per-class.svg" alt="Per-class precision and recall of model 2.7.6 gamma; gray mold recall and nutrient deficiency precision are the weakest" width="100%">

On the 653-photo holdout the served 2.7.6 pipeline is right 90.0% of the time with gamma
and 93.7% with frontier, against 76.7% for 2.7.5. Scorch, long the weak class, went from
0.49 to 0.83 recall with gamma (0.91 with frontier). The weakest spots now are gray mold
recall and nutrient deficiency precision; viral disease and pests cannot be judged on
real photos yet (the holdout has 0 and 3 of them).

| | Work left, by priority |
|---|---|
| 🔴 **Critical path** | Wide whole-plant shots: label a wide-shot slice before changing the vote |
| 🟠 **Production** | The "why not just ask a chatbot" text for the RuStore listing |
| 🟡 **Model checks** | Compiled training on frontier and the overlap speed switches, on the GPU machine |
| 🔵 **Product** | Check push on a real phone · check the plant health thresholds against real scan histories |

Full list, rationale and the "settled — do not retry" table: [`docs/ROADMAP.md`](docs/ROADMAP.md).

---

## Quick start

### Server

Both services run only in Docker. The local stack needs no model weights and no
real sign-in provider (mock sign-in, a weight-free pipeline, synthetic data):

```bash
cd deploy/local
cp env.example .env
docker compose up -d --build     # app API on 127.0.0.1:18000, account API on 127.0.0.1:18001
```

Model weights are **not committed**. The real model runs in the production stack
([`deploy/README.md`](deploy/README.md)) from one complete notebook-produced bundle,
which is preflighted without loading any graph:

```bash
cd server && python tools/verify_bundle.py /path/to/bundle
```

Tests need no weights and no Docker:
`cd server && pip install -r requirements-dev.txt && pytest tests -q -n auto`.

### Android

Open `android/` in current Android Studio (AGP 9.1, Gradle 9.5, JDK 17, `compileSdk` 37,
`minSdk` 31, 64-bit ARM phones only). Every build enables real Yandex OAuth and targets the production server
(the URLs are fixed in `app/build.gradle.kts`); no endpoint arguments are required. A
build for the local stack sets `ACCOUNT_REAL_OAUTH=false`, `APP_API_BASE_URL` and
`ACCOUNT_API_BASE_URL` ([`deploy/README.md`](deploy/README.md) §9).

Release signing, FCM push and TLS are covered in
[`deploy/README.md`](deploy/README.md).
Production loads the optional species-ID integration from
`PLANTNET_API_KEY_FILE`, and points the AI features at an OpenAI-compatible
backend with `LLM_BASE_URL` (plus `LLM_API_KEY_FILE`); without them, the server
runs normally and reports the corresponding feature as unavailable.
Direct keys require an explicit `ENVIRONMENT=test` or
`ENVIRONMENT=development`; an unset, staging, or production environment fails
closed and accepts only the corresponding owner-only secret file.

---

### iPhone

`ios/` holds a SwiftUI app for iOS 18 and later with the Android app's core functions
(scan, species, plant doctor, garden and care, community, account). Its
[guide](ios/README.md) covers the build, installing the unsigned `.ipa` on your own
iPhone, what differs from Android and what has not been checked on a device.

## API

All routes live under `/api`; [`server/openapi.json`](server/openapi.json) is the complete,
authoritative list.

<details>
<summary><b>Route overview</b> (click to expand)</summary>

**Core**

| Method | Path | Description |
|---|---|---|
| `GET`  | `/api/health`              | Liveness + uptime + class count |
| `GET`  | `/api/capabilities`        | Per-family availability (aqua / gamma / frontier) **plus** consolidated server version, model architecture, and bilingual class metadata (this folds in the former `/api/version` & `/api/classes`) |
| `POST` | `/api/telemetry/errors` | Consent-gated, errors-only technical reports |
| `POST` | `/api/usage/daily` | Anonymous once-a-day usage report: counts only, no identifier; the server keeps daily totals and never the IP (`server/usage_metrics.py`) |

**Diagnosis**

| Method | Path | Description |
|---|---|---|
| `POST` | `/api/analyze` | Photo → bilingual diagnosis (`?family=aqua\|gamma\|frontier`, default `gamma`) |
| `POST` | `/api/symptom-diagnose` | No-photo symptom triage |
| `POST` | `/api/identify` | PlantNet species identification |
| `POST` | `/api/chat` | AI plant doctor |
| `POST` | `/api/care-plan` · `/api/progression` | Care schedule + treatment checklist · trend across scans |
| `POST` | `/api/feedback` · `/api/feedback/image` | "Was this right?" — append-only training signal |

**[Live scan](docs/LIVE_SCAN.md)** (Android and iPhone)

| Method | Path | Description |
|---|---|---|
| `GET` | `/api/live/manifest` · `/api/live/model` | Live scan: detector manifest and TFLite downloads. All `/api/live/*` routes are for staff admins until `LIVE_SCAN_ACCESS=all` opens them to members and guests (`live_scan` in `/api/capabilities`). Use `?size=320` for 2D (default) or `?size=640` for ARCore. A valid bundle without the live group returns `{"available":false}`. |
| `GET` | `/api/live/coreml/manifest` · `/api/live/coreml/pack` | The same detector as a Core ML pack for the iPhone, from `LIVE_COREML_DIR`. Aqua's pack is public under `/api/aqua/coreml/`. `live_scan.coreml` in `/api/capabilities` is true when both can be served. |
| `POST` | `/api/live/confirm` | Confirmation of 1 to 8 ordered JPEG frames of one live pass, streamed leaf by leaf with `Accept: application/x-ndjson`: Gamma on every frame, then Frontier on at most the two it was least sure of. One `live_scan` unit per pass id (`X-Idempotency-Key`), shared with `/api/live/identify`. The same photos under the same id are answered again for free for 15 minutes, other photos get 409. If the detector or real Gamma pipeline is unavailable, the handler returns `{"available":false}` without parsing frames or charging. |
| `POST` | `/api/live/identify` | PlantNet identification of the pass's wide frame, the `/api/identify` path charged to the same `live_scan` unit. One lookup per pass id, a repeat returns its answer. |

**Content & media**

| Method | Path | Description |
|---|---|---|
| `GET` | `/api/guide/photo/{key}` | Disease and pest example photos |
| `GET` | `/api/aqua/manifest` · `/api/aqua/model` | On-device model manifest + bytes |
| `GET` | `/api/species-info` · `/api/species-diseases` · `/api/species-profile` | Localized species summary · common conditions · flowering + range |
| `GET` | `/api/popular` | Region-aware popular-plants bundle |
| `GET` | `/api/plant-photo` | SSRF-guarded Wikimedia image proxy |

**Community** (opt-in, anonymized, coarse-rounded coordinates)

| Method | Path | Description |
|---|---|---|
| `POST` | `/api/community/scan`      | Share a scan into the anonymized corpus (opt-in, coarse-rounded coords) |
| `GET`  | `/api/community/nearby`    | Shared-scans feed (`scope=nearby` ~30 km / `country` / `worldwide`; coords stripped, distance only) |
| `GET`  | `/api/community/map` · `/api/community/heatmap` | Map markers (rounded coords) and k-anonymized density grid |
| `GET`  | `/api/community/by-species` | Recent shared scans of a given species |
| `POST` | `/api/community/view` | Record a view of a shared scan |
| `GET` · `DELETE` | `/api/community/safety/blocks[/{block_id}]` | List or remove caller-owned blocks by opaque ID (blocks are made on forum posts and answers) |
| `GET`  | `/api/community/thumb/{filename}` | Community scan thumbnail |
| `GET`  | `/api/community/feed` · `/api/community/search` · `/api/community/spaces` | Forum feed (`all` / `needs_help` / `solved` / `mine` / `following`, hot/new/top), RU+EN search with "search with my scan" filters, curated spaces |
| `GET` · `POST` | `/api/community/spaces/following` · `/api/community/spaces/{slug}/follow` | The spaces I follow; follow or unfollow one (account required) |
| `GET` · `POST` · `PATCH` · `DELETE` | `/api/community/posts[/{post_id}]` | Forum posts (question, scan with the server's verdict, recovery update, tip) with threaded answers |
| `POST` | `/api/community/posts/{id}/like` · `/answers` · `/accept` · `/api/community/answers/{id}/reaction` | Like a post; answer with steps, diagnosis tag and photos; accept; like or mark an answer not helpful |
| `POST` · `GET` | `/api/community/media[/{media_id}]` | Upload a re-encoded forum photo (optionally bound to an analysis token); serve it while its post is visible |
| `PUT` · `DELETE` | `/api/community/me/avatar` | Publish (re-encoded square JPEG, ≤ 512 px) or withdraw my Community profile photo; opt-in in the app, account required |
| `GET`  | `/api/community/avatars/{author_token}` | A member's public profile photo (404 when none); authors in the feed and threads carry `avatar_version`, sent back as `?v=` to cache-bust |
| `GET`  | `/api/community/helpers/{author_token}` · `/api/community/me/achievements` | Level, achievements and helper stats (own view adds the achievement discount) |
| `*`    | `/api/community/admin/…` · `/api/community/moderation/…` | Staff tools (queue with optional AI pre-moderation verdicts, remove/restore, lock, sanctions, appeals, roles, audit, shared-scan take-down and legacy scan reports under `/scans`) and members' notices and appeals |
| `GET`  | `/admin/` | Desktop staff panel (moderation, plus status, errors, limits and training data for admins) over the staff routes; Yandex ID sign-in in the browser (`deploy/README.md` §8.2) |
| `GET`  | `/api/admin/status` · `/api/admin/errors/…` | Admin-only operations: service status and client error reports (not public) |
| `GET`  | `/api/admin/usage` · `scans` · `diseases` · `geo` · `community` | Admin-only anonymous usage statistics from daily totals (not public; `server/routes_admin_usage.py`) |

Response shapes and validation rules are documented inline in
[`server/main.py`](server/main.py).
Moderation is done in the staff panel (`/admin/`).

---

## Project layout

```
plantdiseases/
├── android/                Kotlin app (Material 3, CameraX, Room, Ktor, Hilt DI)
├── account-server/         FastAPI account service (sign-in, sessions, deletion, daily quotas) + PostgreSQL
├── server/                 FastAPI server + ML pipeline
│   ├── main.py             HTTP layer, middleware, validation
│   ├── pipeline.py         Two-stage pipeline + blur/OOD gates
│   ├── detector.py         Stage 1 — YOLOv8n
│   ├── classifier.py       Stage 2 — frozen DINOv2 ViT-S/14 + head
│   ├── ai_services.py      OpenAI-compatible chat transport, caches, shared prompt prefix
│   ├── plantnet.py         PlantNet species identification
│   ├── plant_doctor.py     AI Plant Doctor chat sessions
│   ├── species_ai.py       Species common diseases + species profile (LLM)
│   ├── care_plan.py        Rules-based care plan + optional LLM polish
│   ├── training_store.py   Consent-gated, de-identified training samples + feedback receipts
│   ├── account_auth.py     Verifies account tokens; account_entitlements.py consumes daily quotas
│   ├── conformal.py        RAPS prediction sets
│   ├── diseases_data.py    Bilingual disease database
│   ├── train_notebook.ipynb End-to-end training recipe
│   └── models/             MODEL_CARD.md + .gitkeep (weights provisioned out of band)
├── deploy/                 The production Docker stack (both services), its guide, nginx
│                           files, the deletion alert and the local mock stack
├── docs/                   ROADMAP · MODEL_HISTORY · DATASET_LABELING_PLAN · LIVE_SCAN · assets/
├── .github/workflows/      ci.yml — push-only CI (ruff + pytest for server and account
│                           service; ktlint + detekt + unit tests + CI-only APK builds)
├── CLAUDE.md               Working notes for agents in this repo
└── README.md               You are here
```

---

## Documentation

| Doc | What's in it |
|---|---|
| [`deploy/README.md`](deploy/README.md) | The Docker stack, its one configuration, model bundle, integrations, nginx + TLS, operations, Android signing and FCM |
| [`docs/ROADMAP.md`](docs/ROADMAP.md) | Live status and open work |
| [`docs/MODEL_HISTORY.md`](docs/MODEL_HISTORY.md) | Every archived training run with its metrics, and how to compare releases fairly |
| [`server/models/MODEL_CARD.md`](server/models/MODEL_CARD.md) | Version-agnostic pipeline, calibration and limitations contract |
| [`docs/DATASET_LABELING_PLAN.md`](docs/DATASET_LABELING_PLAN.md) | The data-collection and judging loop |
| [`docs/LIVE_SCAN.md`](docs/LIVE_SCAN.md) | Live camera scan: design, phases, hardware, the closed test and who may use it |
| [`server/train_notebook.ipynb`](server/train_notebook.ipynb) | Training, calibration, ONNX/TFLite export |
| [`account-server/README.md`](account-server/README.md) | The account service's contract |

---

## License

Proprietary, all rights reserved ([`LICENSE`](LICENSE)). No part of this repository may
be used, copied or distributed without the owner's written permission.

Third-party model weights (DINOv2 — Apache-2.0; Ultralytics YOLOv8 — AGPL-3.0), datasets
(PlantVillage, PlantDoc, iNaturalist, COCO, Open Images), and runtime libraries
(including osmdroid and the RuStore update/review SDKs in the Android app) remain under
their own licenses.
