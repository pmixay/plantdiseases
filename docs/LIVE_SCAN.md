# Live scan: design and the admin-only closed test

Android live scan is an **admin-only prototype**. The app and server have
the 2D recognition and photo review flow, an optional ARCore camera path and
an experimental illustration of classifier sensitivity. These features still
need a verified detector release, camera testing and labelled plant scans.
See [P4 in the roadmap](ROADMAP.md), [detector export](LIVE_DETECTOR_EXPORT.md)
and [the audit procedure](LIVE_SCAN_AUDIT.md).

### Trying a pass

1. Open the scan tab as a community admin. Choose **Live scan (test)**.
   The app checks the role again and requests a fresh detector manifest.
   Without a verified 320 px graph the 2D camera offers framing and lighting
   feedback only. With the detector, it tracks leaves. It also checks for the
   current Aqua bundle. If Aqua is missing, health voting stays off.
2. Keep the plant in view and change the angle slowly. The app samples two
   leaves per frame. Focus, exposure and leaf size affect each vote. Repeated
   views can improve the selected photo without adding evidence.
3. On a compatible phone, **Restart in AR** discards the current pass and
   requests the 640 px graph. Aim the dot at the centre of one plant and tap
   **Set plant centre**. A failed hit asks for another attempt. The two rings
   represent 12 angles at two heights. White marks the camera sector, mint a
   visited sector and amber the next suggested sector. The count advances
   only with a tracked anchor, a valid camera position and visible leaves.
   AR startup failure returns to the 2D camera. Both modes have a 45 s limit.
4. Finish the pass and review the numbered photos. **Send all to Gamma** is a
   separate action for the whole displayed selection. Only a matching accepted
   answer can turn a leaf red. Tap its photo or **Open guide** for the article.
   **Identify this plant** previews one wide frame and asks separately before
   sending it to PlantNet. Treat its best species match as a suggestion.
5. On a confirmed diseased leaf, **Show approximate highlights** runs Aqua
   locally. Gold indicates where masking an area changed the class score.
   The highlights cannot establish the location, size or severity of damage.
   The share button exports an image-free report.

### Boundaries

AR uses a plant anchor for coverage. On depth-capable frames, the tracker
also estimates each leaf centre in 3D. A stable centre can help recover the
same ID within five seconds. With image-space tracking alone the limit is
one second. Track counts can therefore exceed the number of real leaves.
Cross-session rescans, a trained spot detector, AI Doctor and care-plan
integration, iPhone support and public release remain open. The thresholds below are provisional until measured.

---

## 1. The safety rule carries over

The harm to avoid is the same as for photos: a **confident wrong diagnosis**. Video
makes it easier to commit, for two reasons, and the design answers both.

**Frames are not independent.** Ninety frames of one leaf from one spot are one
observation, not ninety. Averaging them makes the model look far more sure than it
is, the same mistake as a random split instead of a split by plant. Section 3.3
counts only views that are really new.

**A plant has many leaves.** If each leaf has a 3% chance of a false alarm, a 20-leaf
plant shows at least one false red box 46% of the time (1 - 0.97^20). The rule for
turning red is therefore set and measured per **plant**, not per leaf, and a box turns
red only after the server confirms it (section 3.4).

Every box has one of these states, and the colour changes only with hysteresis, so a
box never flickers:

| State | Look | When |
|---|---|---|
| Scanning | grey outline | found, not judged yet |
| Seen | white | judged, nothing worrying |
| Not sure | amber | uncertain: the guide asks to look closer |
| Healthy | green | firm healthy verdict from enough independent views |
| Diseased | red | confirmed by the server, or (later, once measured) by enough independent confident views on the phone |

Before the track-level calibration in section 3.3 exists, the phone alone never shows
red.

---

## 2. Why most of the work runs on the phone

Timed on 4 CPU cores with ONNX Runtime and the 2.7.6 bundle (ledger #32), 2026-12-18:

| Model | Input | Time per run |
|---|---|---|
| Leaf detector (`detector.onnx`, YOLOv8n) | 640 x 640 | 48 ms |
| gamma classifier (`classifier_int8.onnx`, ViT-S/14) | 336 x 336, one view | 54 ms |
| Aqua student (`aqua_student.onnx`, MobileNetV3-Small) | 224 x 224 | 1.4 ms |

Streaming 10 frames a second to the server, each with a detector pass and four leaf
crops with flip TTA, needs about 5 s of compute per second of video: one 4-core host
could not keep up with a single user. So the phone tracks, finds and judges, and the
server only checks a few chosen frames.

---

## 3. Architecture: four loops at different speeds

| Loop | Speed | Where | Job |
|---|---|---|---|
| Tracking | every frame | phone | Camera pose and depth (ARCore / ARKit, phase 3); in 2D, plain frame-to-frame box matching |
| Finding | 5 to 10 per second | phone | Leaf detector, tracker (stable leaf IDs), blur check |
| Judging | each leaf, in turn | phone | Aqua on the leaf's crop, a per-leaf verdict built from independent views |
| Confirming | a few frames per scan | server | The served gamma pipeline on the best frame of each leaf that needs it |

### 3.1 Finding: the leaf detector on the phone

- **Model.** The notebook's optional live profile takes the current YOLOv8n
  checkpoint and stages fixed 320 and 640 px graphs. The converter must pass
  parity against each original ONNX source. See [the export procedure](LIVE_DETECTOR_EXPORT.md).
  The Android prototype runs LiteRT on CPU at 320 px in 2D and 640 px in AR.
  Accelerator performance remains unmeasured.
- **Preprocessing parity.** The server letterboxes with Pillow's bilinear resize and
  grey 114 padding (`server/detector.py: letterbox`). The phone does the same with
  `util/PilResize.kt`, which already matches Pillow byte for byte, and gets its own
  parity test (as `PilResizeTest` does for Aqua). The Aqua audit of 2026-12-18 showed
  what a near-miss resize costs: top-1 changed on 3 to 4 of 20 photos.
- **Camera frames.** CameraX `ImageAnalysis` with `OUTPUT_IMAGE_FORMAT_RGBA_8888` and
  `STRATEGY_KEEP_ONLY_LATEST`, rotated by `imageInfo.rotationDegrees`, bound next to
  `Preview`. The analysis resolution is chosen so the detector's input is a downscale.
- **Later.** Retrain the detector on video frames (motion blur, half-visible leaves) as
  its own run, one knob, once the closed test has shown where it fails.

### 3.2 Tracker

- **2D (phases 1 and 2).** IoU matching with a constant-velocity box model, in the
  spirit of ByteTrack: high-score boxes first, low-score boxes only to keep existing
  tracks alive, a track dies after about 1 s unseen. A track is one leaf.
- **AR (phase 3).** When a tracked camera supplies a depth map, the app
  transforms the upright box centre into CPU image coordinates and samples
  nine nearby depths. It requires seven valid samples from 0.2 to 3 m
  and rejects a wide spread. It unprojects the median with the matching
  intrinsics and camera pose. After two consistent observations, a fresh
  strong detection can recover the ID within five seconds if the two centres
  are within 2.5 cm, the original point projects into the central half of the
  new box and the match is unique in both directions. Weak detections and
  motion prediction alone cannot restore stale tracks. These thresholds
  still need device validation, particularly for overlapping leaves.

### 3.3 Judging: one verdict per leaf from independent views

- Aqua runs on at most two track crops per frame, round robin, with the same
  preprocessing as today (`AquaClassifier`, now Pillow-exact).
- **Evidence ledger.** Each track keeps its best crop and a list of *independent*
  views. A new view counts only if the viewpoint really changed: in AR, the camera
  turned by about 15 degrees or more around the leaf or plant anchor, or its distance changed by about
  25%; in 2D, a 64-bit appearance hash changes by at least 10 bits and the short side changes by at least 15%.
  Frames in between update the best crop and nothing else.
- **Quality weights.** Blur statistic (the same as `util/BlurGate.kt`), crop size
  (at least 160 px on the short side), exposure. A view below the floors is ignored.
- **Fusion and calibration.** The verdict is the mean of the independent views'
  probabilities, with a track-level temperature fitted on the closed test's labelled
  scans. Until that fit exists, phone verdicts can show grey, white, amber or green,
  never red.

### 3.4 Confirming: the server checks the best frames

- **What is sent.** For each leaf that needs it, the frame where that leaf is
  sharpest and largest, downscaled to a 1024 px long side like the photo upload
  (`util/UploadImageSanitizer.kt`). The guide has brought the camera close, so this
  frame is mostly that leaf.
- **What runs.** The served pipeline (`pipeline.analyze`), unchanged: the statistic
  notebook §6 measured. Running the classifier on cut-out crops instead would be a new,
  unmeasured statistic: on `val_realworld` (#32) crops alone scored 0.758 disease
  macro-F1 against 0.876 for the served vote.
- **Which leaves.** Rank uncertain tracks first and use spare slots for up to
  two healthy audits. Prefer good frames with a single detection. A frame
  shared by two tracks has one upload slot and one target. At most eight
  full frames are sent per scan, in review order.
- **Species.** One whole-plant frame per plant through the existing identification
  path (`POST /api/identify`, PlantNet, the `plant_identification` quota). The species
  appears on the review screen through `SpeciesInfoCardView`. A separate prompt
  shows the exact photo and the allowance it uses.
- **Cost.** One frame costs about one photo analysis (about 0.6 s on the 4-core host
  above), so a scan costs at most 8. During the closed test each confirm call uses one
  `gamma_analysis` unit, the cost of one scan; pricing for a public release is decided
  later.

### 3.5 Guidance

- **2D hints (phase 1).** From quality only: "closer" (crop under 160 px), "hold
  still" (blur), "more light" (exposure), "found N leaves, keep going".
- **Question-driven hints (phase 2).** When a leaf's top two classes are a known
  confusion, the guide asks for the view that separates them:
  - `pests` in the top two: "show the underside of this leaf";
  - `leaf_scorch_underwatering` against `nutrient_deficiency`: "show the lower, older
    leaves" (deficiency tends to start on old leaves);
  - `viral_disease`: "show the newest leaves".
- **Coverage (phase 3).** With AR, the space around the plant's anchor is split into
  sectors (12 around, 2 heights). The direction favours the nearest sector
  that has yet to contain an observation. No unseen leaves are inferred.
- **Stop rule.** Every leaf has a firm verdict or an honest "not sure" after 4
  independent views, and (in AR) at least 70% of sectors are covered; or 45 s have
  passed. People will not walk around a plant much longer than that.

### 3.6 Result and help

- The review shows one full frame per candidate, its original leaf box and
  the confirmed or unresolved state. The summary distinguishes all tracks
  from the subset submitted to Gamma.
- A confirmed disease links to the existing guide. A separate species card
  can open the species page. Grouped findings and care actions are future work.
- In the closed test a live scan is **not** saved into the garden history, so it
  cannot move `PlantHealth` before its numbers are trusted.

### 3.7 Later: plant-level reasoning and rescans

- Where the damage sits says a lot: "3 of 14 leaves, all low, brown edges" points to a
  different cause than "clustered on new growth". This is the "from leaf classifier to
  plant doctor" step in `ROADMAP.md` (Later, 2.8).
- The classifier's embeddings can recognise the same leaf next week, so a rescan can
  say "2 new spots since last scan".

---

## 4. The closed test

### 4.1 Who gets it

Accounts that hold the community **`admin`** role (role grants live in the account
service and are managed from the staff panel). Moderators and experts do not get it.

### 4.2 The hidden button on the scan screen

- **View.** In `fragment_camera.xml`, a 48 dp `ImageButton` `btn_live_scan` at the top
  end of the preview, styled like `close_scan` (`bg_camera_pill`, white tint), with a
  new vector `ic_live_scan` and the content description `live_scan_open`
  ("Live scan (test)" / "Живой скан (тест)"). `android:visibility="gone"` by default.
- **When it shows.** Only on the scan tab (not `identifyMode`, not a plant-targeted
  scan with `targetPlantId`), for a signed-in account whose `GET
  /api/community/admin/me` answered `available: true` with `isAdmin`
  (`ForumRepository.staffMe()`, `StaffMe.isAdmin`). Anything else keeps it gone:
  a guest, a failed or offline request, `available: false`, any other role. No
  placeholder, no toast, no hint that something is hidden.
- **When it is checked.** While the camera tab is resumed, it observes the
  session and connectivity. A positive shortcut check is cached in memory
  for up to five minutes for that session. Signing out or going offline
  clears the cache.
- **The screen.** The button opens `ui/live/LiveScanActivity` (`exported="false"`).
  The activity asks `staffMe()` again on start and finishes if the answer is not admin.

### 4.3 The server decides, the button only hides

- Every live route depends on `deps.admin_required(m)`: 401 without a session,
  403 `admin_required` for any other role, 503 when roles cannot be read (it fails
  closed). The server caches roles for 60 s (`account_roles.ROLE_CACHE_SECONDS`), so a
  revoked admin loses access within a minute.
- Someone who unpacks the APK could at most open an empty screen: without the role
  there is no model to download and no confirmation.

Without the complete detector bundle, all three routes answer an admin with
HTTP 200, `{"available":false}` and `Cache-Control: no-store`. Confirmation also
requires the real Gamma pipeline. An unavailable server skips multipart parsing,
inference and account quota consumption.

| Route | Phase | Enabled response |
|---|---|---|
| `GET /api/live/manifest` | 1 | Schema 1 lists both sizes under `models`. Each has its own `classes` sidecar, `sha256`, `classes_sha256`, `bundle_sha256`, `filename` and `size_bytes`. The detector rows are `cx, cy, width, height, score` in input pixels. The default is 320 px. |
| `GET /api/live/model?size=320` | 1 | The selected TFLite graph as `application/octet-stream`. Sizes 320 and 640 are supported. |
| `POST /api/live/confirm` | 2 | `{"available":true,"results":[…]}` with one Gamma analysis per submitted frame in upload order. |

Send one to eight JPEG files as repeated multipart fields named `frames`.
Each file must be at most 1 MiB and 1024 px on its longest side. Both
dimensions must meet the existing photo minimum (48 px by default). The server
validates the whole batch before reserving one `gamma_analysis` unit.
The app sends a fresh UUID as `X-Idempotency-Key` for each batch and keeps
that UUID across a single 401 token refresh. A consumed UUID returns 409
without running inference again. A failed batch has no partial results.
Confirmation skips PlantNet, the photo response cache, scan history,
publication and feedback tokens, and training capture.

Android only confirms a track if the submitted timestamp still identifies
its best frame. Gamma must accept the diagnosis with a consistent probability
vector, no warnings and at least 0.75 confidence. If a prediction set is
present, it must contain only the winning class. Gamma combines votes from
detected regions, so Android leaves a multi-region result unconfirmed.
The sole detected region must also be the primary region and must overlap
the submitted leaf box by at least 0.5 intersection over union,
measured in upright image coordinates. These are provisional closed-test
checks. Track-level calibration still requires labelled scans.

### 4.4 Model files

- The detector TFLite and its sidecar go into the bundle as a new artefact group
  (`live/detector_320.tflite`, `live/detector_640.tflite`, `live/classes.json`
  and `live/live_manifest.json`), bound
  by `bundle_manifest.json` like every artefact, all or none, as `bundle.py` already
  does for the Aqua group. `tools/verify_bundle.py` grades it.
- The server serves the files from `LIVE_STATIC_DIR`, in production the bundle's own
  `live/` folder (a new setting in `deploy/compose.yml`, the same pattern as
  `AQUA_STATIC_DIR`). Never committed, never in the APK.
- The app downloads them into `filesDir/live/` with the SHA-256 check that
  `AquaModelManager` uses. The client checks both sidecars against the two
  graph digests and keeps one previous generation per size. The app checks
  for an Aqua update before opening the camera with the verified detector.

### 4.5 What ships in the build

- The code ships in the normal release build: there is no staging variant and no
  separate flavour. The gate is the role.
- Strings are bilingual like every other string, and follow the typography rules.
- iPhone: not part of the closed test. When the Android button ships, `ios/README.md`
  gets a line in its list of differences.

### 4.6 Privacy

- Camera frames, poses, coverage directions and Aqua probes stay on the phone.
  The app checks authorization and downloads models before recognition.
- Gamma receives up to eight metadata-free JPEGs after the user chooses
  **Send all to Gamma**. Live confirmation does not write scan history, publish
  a post, issue a feedback token or add any training examples.
- Optionally the user may send one separately previewed photo through the
  existing PlantNet proxy. Its identification quota and caching policy apply.
  Neither the confirmation batch nor the session report contains this request.
- **Before any public release** the data disclosure is reviewed and, if it changes,
  `android/app/src/main/assets/privacy_policy.html` and the hosted `privacy.html` are
  updated together.
- **Test measurements stay local.** The debug overlay shows frame rate, stage
  timings, delegate and thermal status. The optional JSON report contains the
  device model, timings, track counts, verdicts, visited AR sector count and
  sampled peak process PSS in MB. The report excludes images, world positions,
  account IDs and locations. PSS is sampled every five seconds and can miss
  shorter peaks. Each share uses a unique file in the app cache. A later
  share removes cached reports older than one day.

### 4.7 What the closed test has to answer

Fix the target numbers before the test starts, not after.

| Question | Measured by |
|---|---|
| Does it run? | Per device: detector ms at 320 and 640 px, sustained fps over a 45 s scan, thermal status, memory |
| Does tracking hold? | Tracks per real leaf (ID switches) in the session reports |
| Is the phone honest? | Agreement of phone verdicts with server confirmation; the miss rate on the audit leaves |
| Are red boxes safe? | False red rate per plant on at least 50 plants that testers label (healthy or the true disease), with an interval |
| Is it usable? | Median time to finish a pass, share of scans finished |

---

### Device acceptance checklist

Record the build, detector and Aqua versions, AR services version, device and
conditions with each set of reports. Repeat on an Android 12 phone without AR
services, a supported phone without depth and a depth-capable phone. Mark
unsupported combinations explicitly. Keep manual ground truth separate.

| Exercise | Expected result |
|---|---|
| Guest, moderator, failed role lookup or withdrawn role | No shortcut or immediate exit. Direct API calls fail closed. |
| Missing graph, bad checksum, unavailable Aqua | Framing only for a bad detector. Usable boxes without health votes for a missing classifier. |
| Camera permission denied and later granted | No camera starts before permission. The same screen can retry. |
| Normal and inverted portrait, asymmetric test image | Boxes coincide with the visible leaf in the preview and in the reviewed JPEG. |
| Restart in AR, decline services, interrupt, return to 2D | A single camera owner, no frozen preview, no evidence from the previous pass. |
| Set centre, lose tracking, revisit the same angle | Wait for a valid hit. Coverage pauses without tracking and repeated sectors count once. |
| Move a leaf out of view for two seconds | Depth recovery requires a fresh, unique match. No ghost leaf is displayed. Record ID switches by hand. |
| Overlap two leaves, then isolate one | Multiple Gamma regions stay unresolved. Review shows the exact submitted target. |
| Stop, review, switch accounts or restart mid-request | No upload before the corresponding consent and no stale result on the new pass. |
| Optional highlights and species card | Cancelling either action preserves the verdict. Highlights stay inside the photo and never change the guide. |
| Repeat 45 s passes in each mode | Inspect stage times, sampled PSS, FPS, heat, coverage and memory after leaving. Check the report for the absence of images and coordinates. |

---

## 5. Phases

| Phase | What it delivers | Rough size |
|---|---|---|
| 0. Gate and skeleton | The hidden button, `LiveScanActivity` with Preview + ImageAnalysis, the debug overlay, the live routes returning `available: false` | about 1 week |
| 1. Live leaf finder (2D) | Detector TFLite export (one GPU run), tracker, boxes, quality hints, session report | 4 to 6 weeks |
| 2. Per-leaf verdicts | Evidence ledger, question-driven hints, `/api/live/confirm`, the result screen with leaf boxes, a labelled set of 300 to 500 scans for track-level calibration | 6 to 8 weeks, mostly data |
| 3. AR | ARCore on Android, boxes anchored in 3D, coverage arrows, rescans | 2 to 3 months |
| 4. Spot-level boxes | A spot detector and thousands of hand-drawn spot boxes; a soft heatmap first, labelled as approximate | 3 to 4 months, mostly labelling |

### What still needs validation

ARCore is optional. CameraX releases its use cases before the dedicated AR
camera starts. ARCore owns a session, camera texture and offscreen EGL context.
It supplies upright CPU images to the same worker as the 2D path. A new
frame is skipped when the worker is busy. Explicit centre hits use a plane
or feature point. Tracking loss suspends evidence. The plant anchor is
discarded when the pass ends. Test on hardware with and without AR services
and verify pose stability, camera switching and overlay alignment.

The [ARCore depth guide](https://developers.google.com/ar/develop/java/depth/developer-guide)
describes the conversion from CPU image pixels to depth texture coordinates.
The [camera reference](https://developers.google.com/ar/reference/java/com/google/ar/core/Camera)
defines the intrinsics and orientation used to project leaf centres.

The phase 4 preview masks a 3 by 3 grid on a quality-approved crop. Aqua
must agree with Gamma at a baseline score of at least 0.75. A candidate
must reduce that score by at least 0.08 and exceed the median reduction
by 0.05. At most two cells get a second, smaller mask. An abstention,
ambiguous result or insufficient change suppresses the illustration.
This costs at most 12 inferences on demand and never changes the verdict.
A spot model still needs independent location annotations and evaluation.

---

## 6. Hardware

**Server.** The closed test (a few admins) fits the current host, with the inference
slot held for up to about 5 s per scan. A public release needs about 8 CPU cores and
8 to 16 GB of RAM; frontier confirmation costs about 4 times gamma per frame. A GPU
only makes sense for streaming video, which this design avoids.

**Phone** (the phone timings are estimates; the closed test measures them):

| Tier | Phones | Runs |
|---|---|---|
| 2D live (phases 0 to 2) | Every phone the app supports: Android 12+ with 4 GB RAM | Detector at 320 px, 5 to 10 fps, on CPU or GPU delegate; Aqua a few ms per leaf |
| AR (phase 3), Android | Android 12+ with Google Play Services for AR. Test 6 GB devices, including devices with no depth support. | Prototype uses a 640 px detector on CPU. Measure before considering GPU or neural acceleration. |
| AR (phase 3), iPhone | Every iPhone on iOS 18 (XS / XR and newer): all have ARKit and a Neural Engine; LiDAR on Pro models helps, not required | Same, through Core ML |

The whole live session (camera buffers, AR session, models) should stay within 300 to
500 MB; 45 s scans are short enough for thermals.

---

## 7. Where the code goes

Screens are activity + controller + repository (no ViewModel). Everything that is not
a view is plain Kotlin and tested on the JVM.

**Android**

| File | What |
|---|---|
| `ui/camera/CameraFragment.kt`, `res/layout/fragment_camera.xml` | The hidden button and the admin check |
| `ui/live/LiveScanActivity.kt`, `LiveScanController.kt`, `res/layout/activity_live_scan.xml` | The live screen |
| `ui/live/LiveOverlayView.kt` | Upright preview, review, coverage rings and highlights |
| `ui/live/ArCameraController.kt`, `util/live/ArCoreSessionController.kt` | Optional camera ownership and plant anchor |
| `util/live/ArCoverage.kt`, `ArScanGuide.kt` | Pose, sector counts and movement hints |
| `util/live/ArDepthSnapshot.kt` | Depth, leaf centres and reprojection for short rescans |
| `util/live/LiveFrameAnalyzer.kt`, `LivePass.kt`, `LiveCandidates.kt` | Frame quality, bounded evidence, review and consent |
| `util/live/LeafSensitivity.kt` | On-demand approximate highlights |
| `util/live/LeafDetector.kt` | LiteRT detector, letterbox through `PilResize` |
| `util/live/LeafTracker.kt`, `EvidenceLedger.kt`, `Guidance.kt` | Tracking, fusion, hints (pure Kotlin) |
| `util/live/LiveModelManager.kt` | Download and SHA-256 check, like `AquaModelManager` |
| `data/repository/LiveModelRepository.kt`, `LiveScanRepository.kt` | Manifest, model, confirmation and optional identification |
| `res/values/strings.xml`, `values-ru/strings.xml` | EN and RU strings |
| Tests | `LiveScanGateTest` (Robolectric, `@Config(sdk = [33])`: gone for a guest, an error, `available: false` and non-admins, shown for an admin), `LeafTrackerTest`, `EvidenceLedgerTest`, `GuidanceTest`, a letterbox parity test against Pillow digests |

**Server**

| File | What |
|---|---|
| `routes_live.py` | `register(router, m)`, the three routes, each behind `deps.admin_required(m)` |
| `bundle.py`, `tools/verify_bundle.py` | The `live` artefact group |
| `tests/test_live_routes.py` | 401, 403, 503 (roles unavailable) and 200 for each route |
| `tests/app_contract.py` | A `ROUTES` entry per route the app calls |
| `openapi.json` | Regenerated with `tools/export_openapi.py` in the same commit |
| `pyproject.toml` | `routes_live` in both mypy override lists |
| `deploy/compose.yml` | `LIVE_STATIC_DIR` |

**Notebook.** The detector TFLite export and its parity check, edited with `nbtool.py`
and run on the GPU machine (never locally).
