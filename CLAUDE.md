# CLAUDE.md

Guidance for Claude Code (claude.ai/code) when working in this repository.

## Repository layout

| Dir | Stack | What it is |
|---|---|---|
| `server/` | Python, FastAPI, ONNX Runtime | ML inference API + the two-stage pipeline. |
| `server/admin_web/` | React, TypeScript, Vite | Source of the staff panel at `/admin/`; its built bundle is committed to `server/admin_panel/`. |
| `account-server/` | Python, FastAPI, SQLAlchemy/Alembic, PostgreSQL | Separate account service: sign-in, sessions, deletion, daily quotas (Plus/Pro entitlements exist; payment is not open yet). |
| `android/` | Kotlin, Gradle, Material 3 | Phone client (CameraX, Room, Ktor + kotlinx.serialization, Hilt). |
| `ios/` | Swift, SwiftUI, XcodeGen | iPhone client. `Sources/PlantCore` (no UI, tested on Linux) and `App/` (screens); guide and gaps in `ios/README.md`. |
| `docs/` | Markdown, SVG | Roadmap, model ledger, labeling plan. `docs/assets/*.svg` come from `docs/assets/generate_assets.py` — edit that, not the SVGs. |
| `deploy/` | compose, nginx, scripts | The production Docker stack for both services (`compose.yml`), its guide (`README.md`), and `local/`, the mock stack for one machine. |
| `.claude/skills/` | Markdown, Python | The project's ML skill (see "ML work"). |

**Naming:** **PlantDiseases** is the whole project (app, repo, server, docs).
**PlantVision** is only the internal name of the recognition system (pipeline,
calibration/OOD layers, model bundles, model card, ledger). Machine-bound identifiers
keep the old spelling — don't rename `classifier_name: "plantvision"`,
`plantvision_*.tar` / `plantvision_export_*` names or the `plantvision-aqua-bundle-v1`
digest tag.

**Privacy policy:** `android/app/src/main/assets/privacy_policy.html` (parsed by
`ui/legal/PrivacyPolicyParser` and rendered as native views by `PrivacyPolicyActivity`, no
WebView) is the canonical data-disclosure surface: it must work offline and describe the
build the reader is running. Keep its `h1`/`h2`/`p`/`li` + `data-ru`/`data-en` structure. The hosted copy is root
`privacy.html`; its structured markers (contact, deleted-actor disclosure, mail and push
providers) are recorded with the owner's approvals in `deploy/release-policy-gates.json`.
No test compares the two any more: change them together by hand.

**Community rules:** `android/app/src/main/assets/community_rules.html` (same structure, shown by
`PrivacyPolicyActivity.communityRulesIntent`, the book button in the Community header). Creating an
account accepts them (the versioned disclosure in `ui/account/AccountSignInSupport`; bump
`ACCOUNT_DISCLOSURE_VERSION` when they change). Its "What is not allowed" list is
`moderation_ai.RULES`, the AI pre-moderation rubric; `tests/test_moderation_ai.py` keeps them equal.

## Where documentation lives

`README.md` (overview, class table, API table, model tiers) · `deploy/README.md`
(the Docker stack, its one configuration, nginx, operations, Android signing + FCM) · `docs/ROADMAP.md`
(open work only: next steps, model/data track, architecture and doc debt) · `docs/MODEL_HISTORY.md` (per-bundle run
ledger + cross-release comparison rules) · `docs/DATASET_LABELING_PLAN.md` ·
`docs/LIVE_SCAN.md` (live camera scan: design and its admin-only closed test) ·
`docs/YOOKASSA_MIGRATION.md` + `docs/YOOKASSA_DEPLOYMENT.md` (checkout ledger: how it works,
release and rollback runbook; in Russian) ·
`server/models/MODEL_CARD.md` (version-agnostic pipeline overview) ·
`server/train_notebook.ipynb` (full training recipe, §1–§7).

**Rule for this file:** release-scoped facts (model versions, metrics, file sizes, class
counts, what shipped when) belong in `docs/ROADMAP.md`. CLAUDE.md holds only what stays
true across releases.

## Working rules

- **Don't build or compile locally — push and let CI run it.** Editing, reading and cheap
  targeted `pytest` / single unit tests are fine; a full `assembleRelease` is not.
- **Never train models locally** (no GPU here; no distillation or ONNX/TFLite export
  either). Training, evaluation and export run on the user's rented GPU machine
  (vast.ai) or Colab via `server/train_notebook.ipynb`. Edit the notebook or pipeline
  and hand the user the cells to run. On a GPU box, `server/tools/remote_train.py`
  runs the notebook through Jupyter.
- **Git:** feature work on `claude/**` branches (cloud sessions push to `ccr-*`). Don't push to `main` without explicit
  permission. Don't open a PR unless asked.

## Common commands

### Server (`cd server`)
```bash
pip install -r requirements-dev.txt
ruff check .
mypy --config-file server/pyproject.toml   # type check; run from the REPO ROOT, not server/ (config in pyproject.toml)
pytest tests -q -n auto                        # full suite in parallel (pytest-xdist); no model weights needed
pytest tests/test_endpoints.py::test_name -q   # single test
```
- `tests/conftest.py` swaps a `FakePipeline` into `main` and `pipeline` before the
  lifespan runs, redirects all DBs and `AI_CACHE_DIR` to tmp dirs, neutralises the rate
  limiter in `client` (`rate_limited_client` keeps it on), and per test clears
  `main._analyze_cache` (same-photo dedup would leak verdicts), `main._DAILY_QUOTAS`
  and the inference admission slots (all requests share one TestClient peer; quota tests
  lower `_DailyQuota.limit` via monkeypatch). A test that needs its own community store
  takes `community_store` / `community_http_store` — never `importlib.reload(community)`,
  which re-creates classes `main` already holds. New pipeline behaviour means keeping
  `FakePipeline`'s response shape in sync, or patching `main.pipeline`.
- Both test clients check every 2xx JSON response from a route the app calls
  against the app's Kotlin DTOs (`tests/app_contract.py`, `ROUTES`): a dropped
  required field or a changed type fails the test that produced it. A new app
  endpoint gets a `ROUTES` entry; the DTOs are read from `android/` at test time.
- Run as a flat package from `server/` (`uvicorn main:app`); `main.py` resolves imports
  both flat and as `server.*` via try/except.
- mypy checks the `server.*` spelling of every module. A new top-level module goes
  into two lists in `server/pyproject.toml`'s `[tool.mypy]` overrides: the flat
  fallback names (`ignore_missing_imports`) and, if it has the try/except import
  fallback, the `no-redef` list. Its `from .x import` lines need no `type: ignore`.

### Staff panel (`cd server/admin_web`)
```bash
npm ci
npm run typecheck && npm run build   # writes server/admin_panel (committed)
```
- Building this panel locally is the exception to "don't build locally": the bundle in
  `server/admin_panel/` is committed (the server image copies it, no Node at deploy), so
  every source change is rebuilt and committed with its bundle. CI rebuilds and fails on
  a diff; never edit `server/admin_panel/` by hand.
- The page runs under the strict CSP in `routes_admin_panel.py` (no inline script or
  style, self-hosted fonts). API paths are literals in `src/api/` and
  `tests/test_admin_panel.py` matches them against the OpenAPI schema. The panel only
  hides what roles do not allow (`src/lib/roles.ts` mirrors `account_roles.py`); the
  server stays authoritative. Details: `server/admin_web/README.md`.

### Account server (`account-server/`, tests live in `server/tests/account/`)
```bash
cd server && pytest tests/account -q          # account tests; also part of the full server run
```
- Account tests share the server's pytest run and venv (`server/requirements-dev.txt`
  includes `account-server/requirements.txt`; Python 3.14 everywhere). `tests/account/conftest.py`
  puts `account-server/` on `sys.path` and sets the account env per test — it must not leak
  into server tests. `app.main.app` is built lazily so importing it needs no env.
- Tests use deterministic mock providers — no real Yandex/VK/RuStore credential is
  needed or may be committed. There is no live-PostgreSQL CI job any more.
- `openapi.json` is generated by `account-server/export_openapi.py <output>` (needs the
  account env vars) and contract-tested; the app API has the same pair
  (`server/tools/export_openapi.py`, `server/openapi.json`, `tests/test_openapi_contract.py`).
  Regenerate in the same commit as any API change.

### Android (`cd android`)
```bash
./gradlew ktlintCheck detekt testDebugUnitTest
./gradlew testDebugUnitTest --tests "com.plantdiseases.app.util.CareScheduleTest"   # single test
./gradlew :app:assembleDebug -PAPP_API_BASE_URL=http://10.0.2.2:18000/ -PACCOUNT_API_BASE_URL=http://10.0.2.2:18001/ -PACCOUNT_REAL_OAUTH=false   # app for the local mock stack (deploy/local)
```
- `assembleRelease` is CI-only for agents. The CI android job signs the release and
  APK with the permanent key from repository secrets, checks the certificate
  and uploads the APK unzipped as the `app-release.apk` artifact (`deploy/README.md` §10).
- Every build targets the production server (URLs fixed in `app/build.gradle.kts`);
  there is no staging variant. Only a local mock-stack build overrides them, as above.
  `connectedDebugAndroidTest` needs a device and CI never runs it.
- Unit tests run under Robolectric (real resources, in-memory Room) — prefer `src/test/`
  over `src/androidTest/`.

### iPhone (`ios/`)
```bash
swift test --package-path ios            # PlantCore tests; runs on Linux, from the repo root
swiftc -frontend -parse ios/App/*.swift  # syntax only: SwiftUI cannot be type-checked off a Mac
```
- The app compiles only on the macOS runner (`.github/workflows/ios.yml`: one `ipa` job that
  runs the PlantCore tests and builds the unsigned app, gated per branch like the main CI), so
  push and read the `ipa` job's log. CI runs no UI tests: `ios/simulator.sh` runs them on a Mac.
  The Xcode project is generated by XcodeGen from `ios/project.yml` and never committed.
- Everything that is not a view goes into `ios/Sources/PlantCore` (Foundation only, types
  stay `internal`: the app target compiles the same files into the app module, so App
  files do not import it and a type name must be unique across both folders).
- Screens never call a Liquid Glass API directly: `ios/App/Design.swift` wraps each one
  with its fallback for systems before iOS 26.
- Screens follow the Android layouts, block for block (`ios/README.md` lists every
  difference). Content (cards, rows, text, buttons and chips in the flow) is opaque in
  Android's colours; only what floats over it is glass: the tab bar, bars, floating
  buttons, bottom action rows, chips over a photo or the camera, sheets. A pushed screen
  hides the tab bar, as Android does (`pageTitle` or `pushedPage`).
- `ios/android_content.py` generates `App/AndroidContent.json` from Android, account and
  server sources (questionnaire, offline care cards, plan prices and limits): change the
  source, not a copy in Swift. A new input also goes into the workflow's path list.
  `ios/android_resources.py` does the same for Android's own resources: texts, vector icons
  and colours reach the screens by their Android names (`s.r`, `Icon`, `tone`), so a text
  Android has is never retyped in Swift.
- The typography rules below apply to the Swift sources too
  (`ios/Tests/PlantCoreTests/TextStyleTests.swift`).
- UI tests run in demo mode (`-UITest`, debug builds): no network, no Keychain, a separate
  garden, no first-launch pages unless `-FirstLaunch` asks for them. Keep `guard !s.demo`
  on network paths.

### CI (`.github/workflows/ci.yml`)
- Push-only on `main`, `claude/**`, `work/**`, `codex/**`, `model-*`, `ccr-*`;
  deliberately no `pull_request` trigger (rationale in the workflow header). A branch
  matching none of these gets no CI.
- A `paths-filter` job gates the **android** and **server** (server + account) jobs. It gates
  **per branch, not per push**: it diffs `origin/main...origin/<branch>`, so once any
  commit on a branch touches `android/**`, every later push there runs the android job,
  docs-only ones included. Only a branch whose entire diff touches no filtered path runs
  nothing. (On `main` it uses `github.event.before`, so it gates per push.)
- The android job holds the release signing key (env of the Gradle step only); no job
  holds provider credentials. Every branch in the trigger list can use that key.
- Easy to undo by accident: `maxParallelForks` in `app/build.gradle.kts` and the
  `~/.m2/repository/org/robolectric` cache step (Robolectric resolves `android-all` via its
  own Maven resolver, which the Gradle-home cache doesn't cover). Measure timings with
  `--profile`; don't write numbers here.

## ML work — use the bundled skill

Anything touching the model (notebook, pipeline, model families, training/eval/calibration,
ONNX/TFLite export + INT8, ship gate, `models/` bundle, the supplement and its collection
rounds, feedback→retraining loop) goes through `.claude/skills/houseplant-disease-ml/`
(`SKILL.md`, `references/`, `scripts/`). Follow its discipline (group-aware splits,
paired-bootstrap comparisons, calibration + conformal, honest-uncertainty refusal) rather
than ad-hoc ML reasoning. Helpers: `scripts/nbtool.py list|section N|grep PATTERN|dump DIR|edit EDITS.py|check`
reads and edits the huge notebook without loading it whole (never rewrite a code cell to
change a few lines); `server/tools/verify_bundle.py models/` grades a
`bundle_manifest.json`; `scripts/backbone_probe.py` screens a candidate backbone with a
linear probe on CPU, only when experiments are asked for, in a scratch directory, and its
result is a hint for a GPU run, never release evidence.

## Architecture — the invariants

**Two-stage pipeline** (`server/pipeline.py`): Stage 1 leaf detector (`detector.py`,
single-class, so Stage 2 sees a tight crop) → Stage 2 ONNX classifier (`classifier.py`,
architecture-neutral: class list, input size, TTA and model family all come from
`classes.json`; has a real `not_a_plant` rejection head). Results are mean-voted across
the top crops plus the whole frame as one extra vote. Class table: `README.md`.

Safety gates (the reason for the architecture):
- **Blur gate** runs *before* Stage 1 and short-circuits to an `image_quality` abstention.
  It is one statistic on both tiers — Android `util/BlurGate.kt` mirrors the server's.
- **OOD AND-gate** abstains (`nap_ood_gated`) only when detector confidence *and* a
  classifier-side OOD signal (embedding k-NN distance, `ood.py`; MaxLogit fallback) agree
  *and* the classifier's own `not_a_plant` head does not veto. A natural `not_a_plant`
  argmax is already a rejection. The head-mass floor is checked first
  (`classes.json -> ood.nap_head_mass_floor`; `null` restores the two-signal behaviour).
- Overlay thresholds come **only** from `classes.json -> ood.served_gate` (fit in notebook
  §6 on the *served* statistic); `ood.embedding.threshold` is provenance and never
  rejects; `served_gate: null` serves with the overlay off.
- Temperature scaling + RAPS conformal sets (`conformal.py`) let the server say "I'm not
  sure" honestly.

**Model families** (`classes.json -> model_family`; `/api/capabilities` reports tiers):
`aqua` runs on-device (TFLite downloaded from `/api/aqua/model`, never bundled in the APK),
`gamma` is the server default, `frontier` loads only under `FRONTIER_ENABLED` into its own
pipeline instance. Preserve: an unknown family string falls back to the default; an
unavailable family answers HTTP 200 `available:false`, not an error. Details: `README.md`.

**Server layout:** `main.py` is the HTTP layer (app, middleware, admission, limiter and quota
state, lifespan) and wires the flat modules beside it (`ls server/`). The route
handlers live in `routes_*.py`, each with its own request models and helpers; each
`register(router, m)` gets the `main` module and reaches `main`'s state as `m.name` and other
modules as `m.module.name` at call time — never `from main import …` — so a test's patch is
seen. Tests patch the module that owns a name (`community`, `ai_services`, `routes_forum`, …);
code moved out of `main` that needs its state takes `m` as its first argument (`analysis.py`).
Shared route dependencies live in `deps.py`. Privacy-sensitive: `training_store.py` and `telemetry.py` are
consent-gated and de-identified (no account, actor, device or IP data; no free text).
`usage_metrics.py` / `geoip.py` (anonymous usage totals) are aggregate-only:
daily counts per dimension, no identifiers; the client IP is looked up in memory and never stored.
`moderation_ai.py` (optional AI first look at forum reports) sends only the reported content and
report categories, never identities, and may only close reports, never change content or sanction.
`account_*.py` are fail-closed clients to the account service. `beta_runtime.py` /
`synthetic_pipeline.py` are a weight-free pipeline for local/staging only — never a
production fallback. `server/tools/` is offline helpers, never imported by the server.

**Android** (`com.plantdiseases.app`): `ui/<feature>/` over `data/`, `di/` (Hilt),
`util/`, `worker/`, `push/`, `auth/`, `billing/`. XML layouts with view binding — no
Compose, no ViewModel/LiveData: screens are activity + controller + repository. Server
URLs are baked at build time into `BuildConfig.APP_API_BASE_URL` / `ACCOUNT_API_BASE_URL`;
no in-app override.

**Accounts.** Identity lives in `account-server/` (own PostgreSQL), not the app API. It owns
provider identities, sessions/refresh tokens, deletion state and quotas. Plans
are Free < Plus < Pro (`SubscriptionTier`; limits and the quota policy in
`account-server/app/services/entitlements.py`, Plus = 2x Free, Pro = 2x Plus). `ProUi.ENABLED`
decides whether they are on screen at all (the profile's plans card, the plans screen, the
lunar calendar's glass overlay with a "See plans" button, plan wording in limit dialogs);
off, nothing is locked behind a plan and a limit dialog only says that signing in gives a
bigger allowance. The iPhone reads the same flag through `ios/android_content.py`, and
`docs/ROADMAP.md` says which way it is set. Plans cannot be bought while
`ProUi.PAYMENTS_OPEN = false` keeps checkout off; the achievement discount and the
auto-renewal deletion note follow that flag. Prices have one source, `account-server/app/billing/subscription_catalog.properties`
(minor units): the account server charges from it and the Android build compiles it into
`BuildConfig`, so a price is never written anywhere else. Checkout is a server-owned order
ledger (`services/yookassa_checkout.py`: one prepaid period per order, no auto-renewal)
behind a provider protocol; the RuStore Pay SDK only restores earlier subscriptions. The app
API and Community only see an Ed25519 access token (random community actor + nickname),
verify it locally against the service's JWKS, then confirm the session is still current
with the account service. Diagnosis and Community reading need no account; Community
writes and metered features do. A guest's tap on a community action opens
`ui/account/QuickSignIn` (a sheet that signs in with Yandex ID in place), never a toast
plus the account screen; report and block are hidden from guests. Entitlements/quotas are server-authoritative: the app never
trusts a billing result, and the inference service asks the account service to consume a
unit before cost-bearing work. Deletion tombstones public content via an outbox before the private account rows are erased.

**Push is a contentless wake-up.** The account service is the only holder of device tokens
(encrypted `push_devices`) and the only FCM sender (`app/push_sender.py`, the
`push_notification_jobs` queue). The app API only reports which community actors have new
activity (`account_push.py`, hooked to the forum's events) and holds no Firebase credential. The
message carries a type and the actor, never post, answer or nickname text; the phone answers by
running `ForumAnswerCheckWorker`, the same check as its half-hourly poll, which stays as the
fallback for phones without Google services. No key file (`FCM_SERVICE_ACCOUNT_FILE`) means no
sender: registration answers 503 and nothing else changes. A build registers only by sending
`wakeups: true`, so an app released before the receiver existed is never stored or woken.

**One species surface.** Species info lives on `SpeciesDetailActivity` alone; every other
screen embeds `ui/common/SpeciesInfoCardView`. Never build a second species card.

**Garden navigation.** The care month grid is its own screen
(`ui/garden/care/CareCalendarActivity`); the lunar calendar is per-plant, on the plant
detail screen only.

## Conventions & gotchas

- **Fail-fast bundle contract.** Model artefacts are never committed or auto-downloaded;
  there is no demo fallback. Boot requires a notebook-produced `models/bundle_manifest.json`;
  `server/bundle.py` / `tools/verify_bundle.py` bind every artefact by path, size and
  SHA-256, reject mixed/legacy trees and select exactly one classifier graph.
  `classes.json`, `temperature.json`, `conformal.json` are required; `ood.embedding: null`
  is the MaxLogit-only path, a declared embedding requires its bank. A class list that
  mismatches the ONNX head width raises `ClassifierLoadError` — no pad/truncate shim.
  Preflight: `python tools/verify_bundle.py models/`. Disease-guide photos are committed
  in `server/static/guide/`. The Aqua TFLite model is never committed: it is served from
  `AQUA_STATIC_DIR`, in production the bundle's own `aqua/` folder.
- **Both services run only in Docker.** `deploy/compose.yml` is the one production
  configuration: settings in its `environment:` blocks, host values (names, ports, image
  tags, directories, passwords) in one env file on the host, keys as owner-only files. There
  is no systemd unit, start script or second config file. A setting production needs goes
  into that compose file; an integration defaults to on there and turns on when its key
  file exists (`${VAR-default}`, so a blank value in the env file switches it off). The
  images are `server/Dockerfile` and `account-server/Dockerfile`; CI does not build them.
- **Config precedence** (`config.py`): an optional `server/config.json` (gitignored;
  `PLANTDISEASES_CONFIG` overrides the path) **>** same-named env
  var **>** default. Production has no `config.json`: a container is configured only by
  the `environment:` block of `deploy/compose.yml`. A blank value in `config.json` counts as unset (env var wins), but a
  **blank env var wins as an empty string** — except via `get_bool`, which treats blank or
  unrecognised values as unset and warns. Nested JSON sections flatten to UPPERCASE keys
  without the section name (`api_keys` stays a dict). Read once at import: restart to apply.
- **Optional integrations degrade gracefully, never crash.** Missing `PLANTNET_API_KEY` /
  `LLM_BASE_URL` (the OpenAI-compatible chat backend, `ai_services._call_llm`) / FCM creds →
  endpoints return `available:false` and the app shows a specific "not configured" UX.
  Preserve this.
- **Typography: no grey text, plain punctuation.** Text uses `@color/on_surface`; the muted
  ink `on_surface_secondary` (also `colorOnSurfaceVariant`) is for icon tints only, never
  text; don't fade text with alpha to make it secondary. The one gray is `guest_locked`,
  the disabled ink of a guest's locked community actions (like/answer icons and counts,
  locked inputs). Captions are 12sp minimum and bold (a section header's subtitle is a
  regular caption). UI text
  (strings, layouts, Kotlin literals, server content) has no middle dot, em dash or en
  dash: use `-`, `,` or `:`. `DesignSystemRulesTest` (app) and `tests/test_text_style.py`
  (server) enforce this; LLM and Wikipedia text is normalised by `server/text_style.py`.
- **Plain page headers, no hero blocks.** Every screen's header follows the Home and Community
  tabs: page background, a 20sp black title in page ink (`TextAppearance.App.Toolbar` for
  toolbars, whose colour is `toolbar_title` = page ink), actions beside it, supporting text
  below. No green gradient bands or cards behind headers; `DesignSystemRulesTest` fails if a
  hero drawable or colour comes back. Light pages use dark status-bar icons; screens that draw
  a photo or the camera under the status bar switch to light icons themselves.
- **Bilingual everywhere.** New diagnosis content, error cards and UI strings need EN and
  RU (server: `diseases_data.py`; app: `strings.xml` + `values-ru`).
- **Lint is zero-tolerance.** Server: ruff (`server/pyproject.toml`). Android: ktlint +
  detekt with `ignoreFailures = false` and **empty baselines**
  (`android/config/detekt/baseline.xml`, `android/app/config/ktlint/baseline.xml`) — never
  baseline a new violation. Android Lint is deliberately not the gate; ktlint relaxations
  live in `android/.editorconfig`.
- **One JSON library: kotlinx.serialization.** The Ktor client decodes the wire;
  `util/AppJson` handles Room field JSON and `util/ResponseCache` (lenient, so rows
  and cache files from the Gson-era app still decode). `@SerialName` is the JSON
  name for both, so renaming one changes stored data too. Cache reads are typed
  (`ResponseCache.get<T>(key)`), with no reflection for R8 to break.
  `data/remote/ApiService.kt` has no Retrofit interface: it is `RetryInterceptor`
  + the Ktor `PlantApiClient`.
- **No `HiltWorkerFactory`, on purpose** (`hilt-work` would double-initialise WorkManager
  against `androidx.startup`). Workers get DI via `di/AppEntryPoint.kt`.
- **Room `exportSchema = false`.** Every migration is hand-written and registered
  (destructive fallback is the last resort); migration tests hand-build old-shaped DBs and
  let `onValidateSchema` assert (see `Migration6To7Test.kt`). The chain starts at schema 5,
  the oldest that app 1.8 wrote; an older install starts with an empty database.
- **No compatibility code for app versions before 1.8** (migrations, stored-format readers,
  API shims). `routes_legacy_app.py` is different: it answers the released app's retired reads.
- **Robolectric tests must annotate `@Config(sdk = [33])`** — there is no
  `robolectric.properties`. Add `application = Application::class` unless the test needs
  the Hilt graph: by default Robolectric constructs the real `PlantDiseasesApp` (component,
  channels, background launches) before every test method. `PlantDiseasesAppBootTest` is
  the one that boots it on purpose.
- **`/api/feedback` accepts labels the head does not predict** via
  `FEEDBACK_OUT_OF_HEAD_CLASSES` in `feedback_labels.py` (incl. `is_a_plant`, the "the reject was
  wrong" signal that retrains the rejection head). They are tagged `out_of_head` and feed
  retraining, not inference. The in-head set derives from `classifier.DEFAULT_CLASS_NAMES`;
  never hard-code it.
