# Live scan: design and the admin-only closed test

Android live scan is an **admin-only prototype**. The app and server have
the 2D recognition and photo review flow, an optional ARCore camera path and
an experimental illustration of classifier sensitivity. These features still
need a verified detector release, camera testing and labelled plant scans.
See [P4 in the roadmap](ROADMAP.md), [detector export](LIVE_DETECTOR_EXPORT.md)
and [the audit procedure](LIVE_SCAN_AUDIT.md).

### Trying a pass

Use an Android 12+ build containing the live screen. This tree reports
2.0 (versionCode 20), so record the build revision too. Sign in online as
a community admin (§4.1) and allow camera access.

1. Open the ordinary scan tab. Tap the top-right **Live scan** icon.
   The app checks the role again and requests a fresh detector manifest.
   Without a verified 320 px graph the 2D camera offers framing and lighting
   feedback only. With the detector, it checks for an Aqua update before
   tracking leaves. A failed update can leave the last verified Aqua active.
   Without usable Aqua votes there are no photos for Gamma or PlantNet.
2. Keep one leaf in focus in good light. Change both angle and distance
   slowly in 2D. Tap a leaf to prioritise it. The app inspects up to two
   leaves per analysed frame. A repeated view can improve the selected photo
   without adding a vote.
3. On a compatible phone, **Restart in AR** discards the current pass and
   requests the 640 px graph. Aim the dot at the centre of one plant and tap
   **Set plant centre**. If the dot remains, move slowly and retry. The two rings
   represent 12 angles at two heights. White marks the camera sector, mint a
   visited sector and amber the next suggested sector. The count advances
   only with a tracked anchor, a valid camera position and visible leaves.
   AR startup failure returns to the 2D camera.
4. Keep going until the leaf bar reaches the current goal. Large plants
   use a sample of 12 leaves (§3.8). In AR, the bar also
   includes the ring coverage and cannot reach full until the minimum ring
   coverage is visited. The pass then ends and sends itself: selected leaf
   photos for checking and one wide photo for the plant's name. There is no
   send button and no separate question. This costs one live scan (§3.4).
   **Stop scan** is always available. It ends an
   incomplete pass without sending or charging it. When no leaf is visible,
   the hint asks the user to move closer or point at one leaf.
5. The results screen shows batch progress, then the plant summary and
   the selected targets under **Checked leaves**. Tap a row to see its
   submitted image and original leaf box. Only an accepted answer can
   turn a leaf red. The header includes **New scan**.
6. On a confirmed diseased leaf, **Show approximate highlights** runs Aqua
   locally. Gold indicates where masking an area changed the class score.
   The highlights cannot establish the location, size or severity of damage.
   An admin can share the image-free report from this page, now or
   later from the gallery.

### Boundaries

AR uses a plant anchor for coverage. Where ARCore follows enough feature
points on a leaf, the tracker also knows the leaf's place in 3D, which can
help recover the
same ID within five seconds. Image tracks expire after one second, or
1.8 seconds for a locked leaf. Track counts can exceed the number of real
leaves. The result includes a basic local care plan. Cross-session rescans,
a trained spot detector, AI Doctor, iPhone support and public release
remain open. The thresholds below are provisional until measured.

---

## 1. The safety rule carries over

The harm to avoid is the same as for photos: a **confident wrong diagnosis**. Video
makes it easier to commit, for two reasons, and the design answers both.

**Frames are not independent.** Ninety frames of one leaf from one spot are one
observation, not ninety. Averaging them makes the model look far more sure than it
is, the same mistake as a random split instead of a split by plant. Section 3.3
counts only views that are really new.

**A plant has many leaves.** With independent 3% false alarm risks, a 20-leaf
plant shows at least one false red box 46% of the time (1 - 0.97^20). The rule for
turning a reviewed box red requires server confirmation for that track
(section 3.4). Evaluate false reds per **plant** in the [audit](LIVE_SCAN_AUDIT.md).

The live overlay uses white outlines and blue for the selected leaf. A
missed detection hides the box. In review, overview boxes are white.
Leaf targets are amber when unresolved, green for a confirmed healthy
leaf and red for confirmed disease.

The phone alone never shows red.

---

## 2. Why most of the work runs on the phone

### Speed triage and sustained path

The earlier GPU path ran the full frame and four corners on each update.
Detector time includes resize, packing, transfer, inference, readback,
decode and NMS. The same worker also tracks leaves, checks crops, runs
Aqua, encodes candidate JPEGs on demand and samples PSS. The main thread
draws the overlay.

| Stage before the speed change | A56 estimate | Reason |
|---|---:|---|
| CameraX RGBA conversion and rotation | 8–18 ms | 1920x1440 stream, CPU upright copy |
| Detector input preparation | 20–35 ms | five resize/letterbox and float packs |
| Detector inference and readback | 250–290 ms | five serial 640 GPU runs, no cache on first start |
| Decode and NMS | 3–8 ms | Kotlin output scan per region |
| Tracker and crop quality | 1–5 ms | box association and downscale |
| Aqua | 2–12 ms | up to two synchronous crops |
| JPEG, overlay, PSS and bookkeeping | 2–12 ms | JPEG only on a candidate, PSS every five seconds |

The worker skips frames when busy. Every detector update includes the
whole image. The GPU uses the verified 640 px graph, FP16, high priority
and a serialized program cache in the app no-backup directory. XNNPACK
uses 320 px in 2D and 640 px in AR, with one to four threads. The thread
rule reserves a core when at least three are available.

CameraX starts updates at least 66 ms apart. AR polls at a nominal 100 ms
interval. Both modes use a minimum spacing of 125 ms at thermal headroom
0.85 and 200 ms at 0.95. At 0.95 the number of full-frame-only updates
between tile runs doubles. These are scheduling rules. Measure sustained
rates on the test phone using the session report.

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
| Tracking | each analysed detector frame | phone | Box matching, with optional ARCore pose and depth |
| Finding | up to 15 per second | phone | Leaf detector, track IDs, sampled crop quality |
| Judging | up to two tracks per analysed frame | phone | Aqua on usable crops, a per-track verdict built from distinct views |
| Confirming | up to eight frames per scan | server | The served Gamma pipeline on selected full frames once the plant is covered, then Frontier on at most two of them |

### 3.1 Finding: the leaf detector on the phone

- **Model.** The notebook's optional live profile takes the current YOLOv8n
  checkpoint and stages fixed 320 and 640 px graphs. The converter must pass
  parity against each original ONNX source. See [the export procedure](LIVE_DETECTOR_EXPORT.md).
  Android runs LiteRT 2.5.0 CompiledModel. The 2D path verifies 320 px for
  CPU fallback and requests the matching authorized 640 px graph for
  acceleration. AR uses 640 px on every backend. Aqua always runs on
  the CPU with XNNPACK. It is too small to gain from the GPU, which the detector uses.
- **Backend selection.** Try the LiteRT GPU delegate, then CPU (XNNPACK, up to
  four cores). No NPU or vendor dispatch plugin ships here. A
  non-CPU candidate must report full non-CPU acceleration. On first load
  compare every synthetic-input score with the same graph on CPU (absolute
  difference at most 0.01 for FP16 rounding). After sidecar filtering and
  NMS, require equal counts and one-to-one matches at IoU 0.95 or better.
  Cache by device build, graph SHA-256 and backend. A changed sidecar
  invalidates a pass. A failure disables that backend for this graph and
  build, retrying the whole frame on the next backend.
- **Small leaves.** Run the full frame on every detector update, using the
  same verified graph for both quick updates and tile sweeps. Start with a
  sweep to size the plant. On GPU add four corners with 20% overlap
  on each axis every fifth update. Refresh sooner if 700 ms have passed
  and at least two full-frame-only updates have run. On CPU add one corner
  in rotation every other update. Quick frames never advance that rotation.
  Each run uses the sidecar score, NMS IoU and maximum count. Ignore
  unconfirmed inner-edge fragments. Prefer complete boxes and allow two
  different tiles to corroborate a fragment above the NMS IoU. Merge in
  upright coordinates with that IoU and cap the result at 64 boxes for
  tracking and drawing. Only detections from the current frame count.
- **Preprocessing parity.** The server letterboxes with Pillow's bilinear resize and
  grey 114 padding (`server/detector.py: letterbox`). The phone does the same with
  `util/PilResize.kt`, which already matches Pillow byte for byte, and gets its own
  parity test (as `PilResizeTest` does for Aqua). The Aqua audit of 2026-12-18 showed
  what a near-miss resize costs: top-1 changed on 3 to 4 of 20 photos.
- **Camera frames.** CameraX `ImageAnalysis` with `OUTPUT_IMAGE_FORMAT_RGBA_8888` and
  `STRATEGY_KEEP_ONLY_LATEST`, rotated by `imageInfo.rotationDegrees`, bound next to
  `Preview`. Both prefer 4:3 at 1920 x 1440 with lower sizes preferred on
  fallback. Before viewport cropping this gives a tile about 1067 x 800
  source pixels for a 640 px input. Avoid still-photo resolutions and
  cap analysis at 15 Hz to bound conversion and resize work. Crop
  to the shared viewport before rotation. Request preview stabilization
  where supported. CameraX continuous AF resumes after two seconds of
  AF/AE metering. A tap meters the preview point and takes priority for
  five seconds. Periodic metering then follows the selected leaf, falling
  back to the largest leaf when unlocked. It runs at most every four
  seconds, every eight when steady.
- **AR camera.** `ui/live/ArScene.kt` draws ARCore's camera texture on a
  `GLSurfaceView` at the camera's rate, and the render thread never waits for
  the detector. `Session.update()` runs in BLOCKING mode, so the thread sleeps
  until the next picture. The detector gets a CPU image only when it asks for
  one, after the picture is drawn. The image comes with the crop that is on
  screen and its rotation, both from `Frame.transformCoordinates2d`, so boxes
  from 0 to 1 cover exactly the camera view.
  ARCore uses a 640 x 480 image itself, so
  [that size costs nothing extra](https://developers.google.com/ar/develop/java/machine-learning)
  and any other size needs one more camera stream. A leaf photo needs 160 px,
  which is over half of the visible width at 640 x 480 and under a fifth at
  1920 x 1080 on a tall screen. The app therefore takes the largest rear 30 fps
  image up to 1920 x 1080, then the smallest texture that fills a full HD
  screen. Focus is AUTO. Depth, plane finding, light estimation, Instant
  Placement and stabilization are off because the scan does not use them.
- **Later.** Retrain the detector on video frames (motion blur, half-visible leaves) as
  its own run, one knob, once the closed test has shown where it fails.

### 3.2 Tracker

- **2D (phases 1 and 2).** Before IoU matching, similarly sized boxes on
  adjacent updates vote for a common translation in bins of 1/32 of the
  image per axis. The leading bin must be unique and supported by at least
  two pairs and one fifth of the smaller set. Carry even missed boxes by
  the mean shift of those pairs. Without consensus use short constant-velocity
  prediction and a discounted stationary hypothesis. Match high scores first.
  A strong detection near a prediction can recover a similar-sized box
  below the usual overlap if the remaining association is unique in both
  directions. Low scores can only maintain tracks. Image tracks expire
  after one second, except that a locked track can recover for up to 1.8 s
  with a unique strong match and normal predicted overlap. Only fresh
  detections can be drawn, inspected or counted. The detector passes scores
  of at least 0.35 in this profile. A new track requires 0.50. Track IDs
  are estimates and restart each pass.
- **AR (phase 3).** There is no depth map. ARCore documents that depth adds
  significant computation on every frame, and the detector needs that time.
  A leaf gets a place in space from the feature points ARCore follows anyway:
  at least three in the middle of its box, most of them at the same distance.
  After two consistent observations, a fresh strong detection can recover the
  ID within five seconds if the two places are within 2.5 cm, the old one
  projects into the central half of the new box and the match is unique in
  both directions. Weak detections and motion prediction alone cannot restore
  stale tracks. Smooth leaves often have too few points and are then tracked
  by their boxes only. These thresholds still need device validation,
  particularly for overlapping leaves.
- **Boxes and marks between detections (AR).** `util/live/ArLeafMap.kt` moves
  each box with the newest camera pose on every drawn frame. The distance of a
  leaf comes from the directions it was seen in once they differ by five
  degrees, before that from its feature points, then from the plant centre, and
  0.5 m as a last resort. A collected leaf keeps a check mark at its place. A
  mark whose distance is only assumed is hidden as soon as the camera has moved
  far enough for it to be on the wrong leaf.
- **Measuring continuity.** The debug panel and image-free report show
  `new_ids_per_frame` (all IDs created divided by `detector_frames`, including
  the initial set) and `views_per_track` (five counts for zero through four
  accepted independent views, including expired tracks). Changes in the
  number of real leaves visible also affect this rate. `detector_ms` now
  averages complete detector updates of both kinds. Compare `full_only_ms`
  with `tiled_ms` and `tiled_frames`. Across all detector updates,
  `prepare_ms` covers resize and input packing and `runner_ms` covers
  synchronous transfer, inference, readback and output validation.

### 3.3 Judging: one verdict per leaf from independent views

- Aqua runs on at most two crops per frame in inspection priority order
  (§3.8), with the same preprocessing as the photo path. Each observation
  uses the box and pixels from that frame. A retained photo can predate
  the final vote. Its box, timestamp and JPEG stay together.
- **Evidence ledger.** Each track records the best frame timestamp and up
  to four votes. Each vote after the first must differ from every previous
  view. AR poses with the same reference type (leaf or plant) need at least
  15 degrees of azimuth change or 25% change in distance. In 2D or when the
  reference type changes, the 64-bit appearance hash must change by at least
  10 bits and the crop short side by at least 15%. Intermediate views can
  still improve the best photo while the track is unfinished.
- **Quality weights.** Blur statistic (the same as `util/BlurGate.kt`), crop size
  (at least 160 px on the short side), exposure. A view below the floors is ignored.
- **Fusion and calibration.** The phone uses a quality-weighted mean of
  accepted probability vectors. Local green needs at least two consistent
  views. Capturing a finished leaf or rechecking it for sample credit
  leaves the verdict unchanged. Fitting a track-level
  temperature still requires labelled scans.

### 3.4 Confirming: the server checks the best frames

- **What is sent.** The best retained photo of each selected leaf: the leaf
  with a 10% margin, cut from the full-resolution camera image. The server
  votes over everything in a photo, so a wide frame of a plant could not be
  tied to one leaf. A single detection takes priority over higher crop
  quality in a crowded frame. `LiveFrameAnalyzer` encodes the crop as a JPEG
  with a long side of at most 1024 px. The one wide photo for species is
  still a full frame, so consider the background: a covered pass sends
  automatically.
- **What runs.** The server calls `pipeline.analyze` on each frame using
  the vote measured in notebook §6. On `val_realworld` (#32) crops alone
  scored 0.758 disease macro-F1 against 0.876 for the served vote.
- **Which leaves.** Prefer chosen leaves, including a one-view SEEN
  leaf. Otherwise rank uncertain tracks first and use spare slots for
  healthy audits. The two-audit limit includes chosen healthy leaves.
  A shared frame has one upload slot and one target. At most eight
  full frames are sent per scan, in review order.
- **Second opinion.** After Gamma the server picks the hardest frames of
  the batch and runs Frontier on at most two of them (`live_confirm.hardest`).
  A frame is hard when Gamma looked at a plant and could not settle: its
  conformal set holds more than one class, or its calibrated top-1 is under
  the pipeline's confidence floors (the `low_confidence`,
  `very_low_confidence` and `uncertain_healthy` warnings), or it abstained
  without a rejection reason. Larger sets go first, then lower confidence.
  A blurred frame (`image_quality`), a `not_a_plant` answer and the
  out-of-distribution gate are rejections, not doubt, and are never sent on:
  a larger model cannot repair the photo. These are the same signals that
  already stop the phone from confirming a Gamma answer (§4.3), so Frontier
  is spent exactly where Gamma could not have turned a leaf red or green.
  With nothing uncertain Frontier is not called. With no Frontier pipeline
  (`FRONTIER_ENABLED` off or not loaded), or when it fails or times out,
  the Gamma answers stand and the response says so. The pass never fails
  for it.
- **Whose answer counts.** Where Frontier ran on a frame, its answer is that
  frame's verdict and replaces Gamma's in `results`. It passes through the
  same abstention rules and the same phone-side checks (§4.3), so the safety
  rule is unchanged: a leaf turns red only on a confident accepted server
  answer. A Frontier abstention leaves the leaf unresolved even when Gamma
  had named a class.
- **Species.** One overview per pass through the identification path
  (`POST /api/live/identify`, PlantNet), sent automatically after the
  confirmation batch. The species appears on the review screen through
  `SpeciesInfoCardView`. The app prefers a frame with several complete
  leaves. The same image can also be selected for Gamma. A PlantNet cache
  hit claims nothing.
- **Cost and metering.** Allow roughly 0.6 s per Gamma frame on the
  four-core reference host, for up to eight analyses, plus up to two
  Frontier analyses. One pass is one `live_scan` unit, counted per plant
  fully covered: guests 1, Free 3, Plus 7, Pro 15 a day. The unit covers
  the Gamma batch, the Frontier frames and the identification, and a pass
  spends none of `gamma_analysis`, `frontier_analysis` or
  `plant_identification`. Public pricing is open.

### 3.5 Guidance

- **Choose a leaf.** Tap a detected leaf to give it a blue outline and
  the first of the two inspection slots. Tap it again or tap empty space
  to release it. Tapping another leaf switches the selection. The hit test
  uses the overlay's upright viewport, including the fitted AR bitmap.
  CameraX meters the tap. AR keeps AUTO focus and prioritises the leaf
  without point metering. A missed detection cannot produce a capture.
- **Capture feedback.** The first usable view with a complete box, an
  accepted Aqua observation and a retained JPEG produces a short message
  and a confirmation haptic where enabled. A capture does not establish
  a healthy verdict. A repeat can improve the photo without adding a vote.
  After one uncertain view with no more specific question, the brief
  “Hold still on this leaf” hint gives way to angle and distance guidance.
  Compare `small_crops` (short side below 160 px) with `crop_checks` and
  `aqua_calls` to distinguish size problems from repeated viewpoints.
- **2D hints (phase 1).** From quality only: "closer" (crop under 160 px), "hold
  still" (blur), "more light" (exposure), "found N leaves, keep going".
- **Question-driven hints (phase 2).** For unfinished amber tracks, quality
  permitting, the first matching rule on the top two classes wins.
  - `pests` in the top two: "show the underside of this leaf";
  - `leaf_scorch_underwatering` against `nutrient_deficiency`: "show the lower, older
    leaves" (deficiency tends to start on old leaves);
  - `viral_disease`: "show the newest leaves".
- **Coverage (phase 3).** AR counts 12 directions around the plant and ignores
  height. A direction counts while a leaf is in view, the camera is tracked,
  0.12 to 4 m from the middle of the plant and not right above it. The arrow
  points to the nearest direction still missing. A large plant needs three.
- **Plant centre (AR).** It is set without a button after leaves were in view
  for a second: the middle of the leaves at their median distance, from the
  leaf places above or a hit test on feature points. If ARCore measures nothing
  for 2.5 seconds, a usual leaf size gives a rough distance, which a measured
  one can replace for 10 seconds. The person can set the centre again, which
  starts the directions again.
- **Fully covered.** This is the one condition that sends a pass
  (`util/live/LiveCoverage`). Sample mode uses §3.8. In leaf-by-leaf 2D
  a leaf is in view and every leaf in
  view is finished, meaning a firm local healthy verdict from two consistent
  independent views or four independent views (§3.3). In AR: the same, and
  the camera has visited at least 70% of the ring sectors around the plant
  anchor (17 of 24). Expired tracks remain in the report.
- **Not covered.** The screen names what is missing, such as leaves that need
  another angle or ring sectors that have not been visited. The user can tap
  **Stop scan** at any point. A pass that ends without full
  coverage uploads nothing and incurs no charge. An explicit stop after
  analysis starts leaves an image-free report available to share. Leaving
  the screen or changing mode discards the pass.

### 3.6 Result and help

A covered pass opens `LiveResultActivity` and sends itself. The screen shows
the batch check, then the species lookup. Both uploads use the same pass ID.
A quota denial uses the usual allowance dialog.

**The wait.** The card names the step that runs: sending, with a bar that
follows the uploaded bytes, then checking, with a bar that shows no share
because the server reports none. The photos on trial stay in view. After
35 seconds the text says that the check takes longer than usual. The screen
stays on until the answer is there.

**When a check fails.** The server gives one pass id one batch, so the app
never sends a batch again that the server may have taken. `LiveProblem` names
the cases and the page offers the best next step for each:

| Case | How the app knows | Next step |
|---|---|---|
| Not sent | The connection failed before the last byte went out. The server drops an incomplete batch before it charges. | Send again, same pass id |
| Server busy | 503, `available: false`, or 429 with `Retry-After`. All come before the charge. | Send again, same pass id |
| Live scans used up | 402 or 429 with quota headers | Photo scan |
| Network limit | 429 without quota headers | Photo scan |
| Already sent | 409 | New scan |
| No answer | The connection failed after the last byte. The batch may have been charged. | New scan |
| Failed | Any other refusal or a broken answer | New scan |
| No photos | The pass kept no leaf photo | New scan |

A failed check asks for no species, since a name alone would cost a live scan.
A broken answer for one leaf leaves that leaf unresolved and keeps the others.

The page is the regular scan result for several leaves, with the same
sections in the same order: photo, verdict, diseases found, species, care
plan, treatment, prevention, checked leaves. The shared pieces live in
`ui/result/ResultSections.kt`. The bottom bar leads to the next step: the
plan when there is a verdict, otherwise the step from the table above. New
scan stays in the header for those who may scan. Everybody can share the
readable result as text, also without a verdict and from a reopened scan.

**The report is for admins.** The image-free JSON report goes along only when
the server has confirmed the admin role to this page (`seesLiveReport`, apart
from the entry rule `admitsLiveScan`). Without a fresh answer, such as for a
saved scan opened offline, only the text is shared. The report is streamed
through a private read-only provider. Its unique URI expires on the next
share, after a day of device uptime or when the process exits, whichever
happens first.

The header uses the exact overview JPEG submitted for identification.
Because the review retains no overview geometry, the phone runs the
verified detector on this photo for neutral white outlines. If detection is
unavailable the photo stays unmarked, and a reopened scan shows it without
outlines. The species uses the regular species card, with its cached
Wikipedia lookup.

The verdict describes a **sample**. Its denominator is the number of
selected leaf frames (up to eight), even when the camera sampled twelve
leaves. It shows a share of leaves and no confidence for the plant. With one
checked leaf it shows the confidence of that leaf. When a disease leads, a
second line counts the healthy leaves. Each
target has at most one vote, the answer in its batch slot
after any Frontier substitution. An answer is **certain** when the review
policy confirms it (§4.3). An accepted answer about the same leaf with a
warning, under 0.75 confidence or with several possible classes is shown as
**uncertain**, with the reason, as a photo scan shows it. Missing answers,
abstentions and failed attribution stay unresolved and the card reports
their count.

- Any certain disease takes precedence, then the most frequent, then the
  higher mean confidence, then the first in submission order. An uncertain
  disease leads only when healthy leaves do not outweigh the rest of the
  sample, and the card says that the result is not certain.
  Each disease has a count, its highest-confidence thumbnail and the regular
  appearance dialog with its guide link.
- Healthy requires no certain disease and healthy answers for at least half
  the sample. Without any certain answer they must also outnumber the
  diseased leaves, and the card says "Not sure it is healthy". Without a
  leading answer the result stays inconclusive. An empty sample has no diagnosis.
- The main finding uses the normal care-plan card with the app's local
  rules for that class. This basic plan has no species-specific tailoring.
  It uses no extra quota and writes no cache. An inconclusive sample
  gets no plan.
- **Checked leaves** opens the full result of one leaf: its photo and target
  box, confidence, model, plan, treatment and alternatives, or the reason it
  could not be judged. On diseased leaves, local Aqua highlights show
  sensitivity to masking. They cannot establish damage location, size or
  severity. Use Previous or Next to move between leaves and Back to return.

**History.** When the check finishes with an answer for at least one leaf,
the scan is saved on the phone once. `LiveScanStore` writes the overview and
the submitted leaf JPEGs to `files/live_scans/<pass ID>/`, then one
`live_scans` row with the combined summary and a versioned JSON record of
each leaf's answer, box and order. The image-free session report goes into the
same folder as `report.json` and leaves the phone only when the user shares
it. Closing during the check, an early stop, a failed upload and a
quota denial before the leaf answers save nothing. A failed save shows a short
message and leaves the result on screen.

The gallery lists live and photo scans together, newest first. A live scan
has its own card: a "Live scan" label, a strip of leaves and the share of
leaves, with no confidence. Opening it shows the same pages from storage
without an account, upload or quota. Deleting it, or clearing the history,
removes the row and its photos. Photo folders without a row are removed at
app start.

The session holder keeps the pass in memory across rotation. Closing,
starting again or losing the account session clears it. When Android removes
the page but keeps the process, a running check goes on and saves its result.
After process death the page reopens from the saved scan. Without one it says
that the scan cannot be opened and closes. Saved live
scans stay out of `PlantHealth`, the garden, profile stats, feedback,
community posts and training data.

### 3.7 Later: plant-level reasoning and rescans

- Where the damage sits says a lot: "3 of 14 leaves, all low, brown edges" points to a
  different cause than "clustered on new growth". This is the "from leaf classifier to
  plant doctor" step in `ROADMAP.md` (Later, 2.8).
- Recognising the same leaf next week and measuring new spots would require
  validated cross-session matching and spot localisation.

---

## 4. The closed test

### 4.1 Who gets it

Only accounts with the community **`admin`** role qualify. The operator
grants it through the account service on the host (see
[deployment §8.3](../deploy/README.md#83-staff-roles)). The staff panel can grant moderator
and expert roles. Neither grants live access.

### 4.2 The hidden button on the scan screen

- **View.** In `fragment_camera.xml`, a 48 dp `ImageButton` `btn_live_scan` at the top
  end of the preview, styled like `close_scan` (`bg_camera_pill`, white tint), with a
  new vector `ic_live_scan` and the content description `live_scan_open`
  ("Live scan" / "Живой скан"). `android:visibility="gone"` by default.
- **When it shows.** Only on the scan tab (not `identifyMode`, not a plant-targeted
  scan with `targetPlantId`), for a signed-in account whose `GET
  /api/community/admin/me` answered `available: true` with `isAdmin`
  (`ForumRepository.staffMe()`, `StaffMe.isAdmin`). Anything else keeps it gone:
  a guest, a failed or offline request, `available: false`, any other role. No
  placeholder, no toast, no hint that something is hidden.
- **When it is checked.** While the camera tab is resumed, it observes the
  session and connectivity. On resume or a change of online session, the
  shortcut can reuse a positive answer for that session for up to five
  minutes. Observed sign-out or offline state clears it. When the
  five minutes are over, the button stays visible while the same account is
  asked again, and goes when the answer is negative or fails.
- **The screen.** The button opens `ui/live/LiveScanActivity` (`exported="false"`).
  The activity asks `staffMe()` again on start and finishes if the answer is not admin.

### 4.3 The server decides, the button only hides

- Every live route depends on `deps.admin_required(m)`: 401 without a session,
  403 `admin_required` for any other role, 503 when roles cannot be read (it fails
  closed). The server caches roles for 60 s (`account_roles.ROLE_CACHE_SECONDS`), so a
  new requests can still succeed briefly after revocation. An open pass
  does not poll the role.
- Someone who unpacks the APK could at most open an empty screen: without the role
  there is no model to download and no confirmation.

A valid bundle can omit the entire live group. In that case all four
routes answer an admin with HTTP 200, `{"available":false}` and
`Cache-Control: no-store`. A partial or unbound group can prevent the
main pipeline from starting. At request time the server rebuilds the
manifest from `classes.json` and both graph files. Confirmation also
requires the real Gamma pipeline. When unavailable, the handler skips
multipart parsing, inference and account quota consumption.

| Route | Phase | Enabled response |
|---|---|---|
| `GET /api/live/manifest` | 1 | Schema 1 lists both sizes under `models`. Each has its own `classes` sidecar, `sha256`, `classes_sha256`, `bundle_sha256`, `filename` and `size_bytes`. The detector rows are `cx, cy, width, height, score` in input pixels. The default is 320 px. |
| `GET /api/live/model?size=320` | 1 | The selected TFLite graph as `application/octet-stream`. Sizes 320 and 640 are supported. |
| `POST /api/live/confirm` | 2 | `{"available":true,"results":[…],"frontier":{…}}` with one analysis per submitted frame in upload order: Gamma's, or Frontier's for the frames listed in `frontier.frames`. |
| `POST /api/live/identify` | 2 | The `/api/identify` answer for the pass's wide frame: `available`, `results`, `source`, `organ`. |

Send one to eight JPEG files as repeated multipart fields named `frames`.
Each file must be at most 1 MiB and 1024 px on its longest side. Both
dimensions must meet the existing photo minimum (48 px by default). The server
checks the per-IP daily live limit (`LIVE_DAILY_QUOTA`, 60 requests across
both POST routes, in place of the analysis and identification limits) before
parsing and validates the whole batch before charging.
A failed batch has no partial results. Failure during inference can still
cost the unit. Confirmation skips PlantNet, the photo response cache, scan
history, publication and feedback tokens, and training capture.

`frontier` reports the second opinion: `status` is `ran`, `partial` (it
failed part way), `failed`, `not_needed` (nothing was uncertain) or
`unavailable` (no Frontier pipeline); `requested` is how many frames were
picked, at most two; `frames` lists each replaced result by `index` with
Gamma's `gamma_class`, `gamma_confidence` and `gamma_verdict_status`.

`POST /api/live/identify` takes one image as the multipart field `image`
with `organ` and `locale` query parameters. It is the PlantNet path of
`/api/identify` (`analysis.identify_admitted`): the not-a-plant gate, the
PlantNet cache and the per-IP PlantNet allowance all apply.

**One pass, one unit.** The app creates one UUID per pass and sends it as
`X-Idempotency-Key` on both requests, keeping it across a 401 token
refresh. The first request that needs paid work consumes one `live_scan`
unit under that id; for the other the consume is a free replay. So that a
reused id cannot buy unlimited work, the server records each pass id
(`main._live_passes`) and gives it one confirmation batch and one PlantNet
lookup. A repeat of either answers 409 `operation_already_consumed` without
inference. The record is per process and bounded (20000 passes, oldest
dropped): production runs one worker, and after a restart or an eviction a
replayed id finds no record and is refused, never served again. A pass
whose only request was an identification that never reached PlantNet is
refunded and its id closed. A pass that confirmed frames keeps its charge.
A released 2.0 build still sends a fresh UUID per confirmation and calls
`/api/identify` for the species: its batch costs one `live_scan` unit, and
a frame answered by Frontier stays unresolved there because that build
confirms Gamma answers only.

Android only confirms a track if the submitted timestamp still identifies
its best frame. The server model (Gamma, or Frontier where it replaced Gamma)
must accept the diagnosis with a consistent probability
vector, no warnings and at least 0.75 confidence. A viral verdict always
carries a warning, so it remains unresolved. If a prediction set is
present, it must contain only the winning class. In a leaf photo, where the
target box fills at least 0.6 of the image, at least half of the primary
region must lie on the target. A photo without a detected region also counts,
because the server then judges the whole crop. An overlapping neighbour can
still influence the vote. In a wider frame Gamma combines votes from every
detected leaf, so Android accepts only a lone region that overlaps the target
by at least 0.5 intersection over union. These are provisional closed-test
checks. Track-level calibration still requires labelled scans.

### 4.4 Model files

- The optional group contains `live/detector_320.tflite`,
  `live/detector_640.tflite`, `live/classes.json` and `live/live_manifest.json`.
  `bundle.py` and `tools/verify_bundle.py` require `bundle_manifest.json` to
  bind all four together.
- Production sets `LIVE_STATIC_DIR` to the bundle's own `live/` folder in
  `deploy/compose.yml`. Keep the models out of git and the APK.
- The app checks both manifest entries against both graph digests, then
  verifies the requested graph, sidecar and bundle hashes. It stores them
  under `filesDir/live/` and keeps one previous generation per size. Even
  a cached detector needs a fresh authorized manifest.
- `LiveModelRepository.prepare` asks for the manifest once per scan, for both
  sizes, while the camera already runs. It returns the sizes that passed. The
  first ready size counts at once, the other one gets up to ten more seconds.
  A slower download goes on in the background and serves the next scan. A
  second caller joins a running preparation of the same account. One size
  that fails does not take the other with it, and a size the manifest no
  longer lists is not returned.
- The Aqua check runs beside it. The scan waits for it only when the phone
  has no Aqua yet.
- Before a download the app removes leftovers of interrupted ones and checks
  for free space: the size of the graph plus 32 MB.

### 4.5 What ships in the build

- The code ships in the normal release build: there is no staging variant and no
  separate flavour. The gate is the role.
- Strings are bilingual like every other string, and follow the typography rules.
- [iPhone](../ios/README.md) is outside the closed test.

### 4.6 Privacy

- Unsent frames, poses, coverage directions and Aqua probes stay on the phone.
  The app checks authorization and downloads models before recognition.
- Nothing is uploaded until the plant is fully covered (§3.5). Then the
  server receives up to eight metadata-free JPEGs without a further
  question. Live confirmation does not write server history, publish
  a post, issue a feedback token or add any training examples.
- A finished scan, its overview and its submitted leaf photos are saved only
  in the app's private storage (§3.6). They never enter the shared photo
  library or a new upload, and the backup rules exclude them like regular
  scans. The user can delete one scan or clear the history.
- After a batch that was answered, the app sends the available
  wide photo through the PlantNet proxy, also
  without a separate question. The screen says so while scanning
  (`live_scan_local`). PlantNet receives only the metadata-free JPEG, the
  organ hint and the language, as the privacy policy already states for
  species identification. Its caching policy applies. The session report
  does not contain this request.
- **Before any public release** the data disclosure is reviewed and, if it changes,
  `android/app/src/main/assets/privacy_policy.html` and the hosted `privacy.html` are
  updated together.
- **Test measurements stay local.** The debug overlay shows frame rate, stage
  timings, delegate and thermal status. The optional JSON report contains the
  device model, final detector backend and size, timings, track counts,
  verdicts, visited AR sector count and
  sampled peak process PSS in MB. Detector time averages complete updates
  with and without tiles, including any backend retry. Stage means use
  every observation. After 4,096 observations per stage, p90 uses a uniform
  reservoir of 4,096 values. The report excludes images, world positions,
  account IDs and locations. PSS is sampled every five seconds and can miss
  shorter peaks. Only an admin can share it (§3.6).
  The image-free report fields also include `convert_*`, `detect_inference_*`,
  `detect_frame_*`, `decode_nms_*`, `tracker_*`, `aqua_crop_*`,
  `aqua_inference_*`, `aqua_frame_*` and `jpeg_*` mean/p90 pairs,
  `detector_accelerator`, `aqua_accelerator`, `fallback_reason`,
  `xnnpack_threads`, `achieved_fps`, `thermal_start` and `thermal_end`.

### 4.7 What the closed test has to answer

Fix the target numbers before the test starts, not after.

| Question | Measured by |
|---|---|
| Does it run? | Per device: detector ms at 320 and 640 px, sustained fps until coverage, thermal status, memory |
| Does tracking hold? | Record visible switches by hand. The overlay omits track IDs, so matching report IDs to real leaves requires separate instrumentation. |
| Is the phone honest? | Agreement of phone verdicts with server confirmation; the miss rate on the audit leaves |
| Are red boxes safe? | Use at least 50 independently labelled audit plants. Report the false red rate and Wilson 95% interval for plants with an accepted confirmation, alongside the full plant count. |
| Is it usable? | Log starts, interruptions and finishes separately. Compute median completion time and share finished. JSON elapsed time spans the first and last analysed frames. |

---

### Device acceptance checklist

Record the build, detector and Aqua versions, AR services version, device and
conditions with each set of reports. Repeat on an Android 12 phone without AR
services and on at least two supported phones, one of them mid-range. Mark
unsupported combinations explicitly. Keep manual ground truth separate.

| Exercise | Expected result |
|---|---|
| Guest, moderator, failed role lookup or withdrawn role | Check a fresh lookup and retry after cache expiry (§4.2 and §4.3). The activity exits on a failed start check. Direct API calls require admin. |
| Missing graph, bad checksum, unavailable Aqua | Framing only for a bad detector. Usable boxes without health votes for a missing classifier. |
| Camera permission denied and later granted | No camera starts before permission. The same screen can retry. |
| Cold load, cached load and failed backend | Check the selected graph, delegate, probe latency and fallback on the next pass. |
| Whole plant, then close-up | Check tile boundaries, missed leaves, duplicate IDs and CPU round-robin visibility against hand counts. |
| Tap, hold steady, then change distance | Check that focus returns to continuous operation and the lens does not hunt. Verify alignment with stabilization enabled. |
| Normal and inverted portrait, asymmetric test image | Boxes coincide with the visible leaf in the preview and in the reviewed JPEG. |
| Restart in AR, decline services, interrupt, return to 2D | A single camera owner, no frozen preview, no evidence from the previous pass. |
| Let AR set the centre, set it again by hand, lose tracking, revisit the same angle | The centre appears after about a second of visible leaves. Directions pause without tracking and each counts once. |
| Walk around a plant in AR with collected leaves | The camera view stays smooth, boxes stay on their leaves between detections, check marks stay in place. |
| Move a leaf out of view for two seconds | Recovery by its place in space requires a fresh, unique match. No ghost leaf is displayed. Record ID switches by hand. |
| Overlap two leaves, then isolate one | Multiple Gamma regions stay unresolved. Review shows the exact submitted target. |
| Stop, review, switch accounts or restart mid-request | No upload before full coverage and no stale result on the new pass. |
| Optional highlights and species card | Cancelling either action preserves the verdict. Highlights stay inside the photo and never change the guide. |
| Repeat completed passes in each mode | Inspect stage times, sampled PSS, FPS, heat, coverage and memory after leaving. Check the report for the absence of images and coordinates. |

---

## 5. Phases

These are scope and effort estimates. Device acceptance is still open.

| Phase | What it delivers | Rough size |
|---|---|---|
| 0. Gate and skeleton | The hidden button, `LiveScanActivity` with Preview + ImageAnalysis, the debug overlay, the live routes returning `available: false` | about 1 week |
| 1. Live leaf finder (2D) | Detector TFLite export (one GPU run), tracker, boxes, quality hints, session report | 4 to 6 weeks |
| 2. Per-leaf verdicts | Ledger, question-driven hints, `/api/live/confirm` and boxed review are implemented. Collect 300 to 500 labelled passes and fit track calibration. | 6 to 8 weeks, mostly data |
| 3. AR | Android ARCore camera at full rate, plant anchor, directions, boxes that follow the camera and marks on collected leaves. Cross-session rescans remain open. | 2 to 3 months |
| 4. Spot-level boxes | Approximate Aqua highlights only. A spot detector and thousands of hand-drawn spot boxes remain open. | 3 to 4 months, mostly labelling |

### What still needs validation

ARCore is optional. CameraX releases its use cases before the AR camera
starts. One `ArScene` owns the session for one pass: it opens and closes it on
its own thread, draws on the render thread and reports any failure once, after
which the scan goes on in 2D. It gives up when no picture arrives within 10
seconds, when the picture or the detector's images stop for 4 seconds, or when
tracking has not started 10 seconds after the first picture. Tracking loss
later in the pass only pauses the directions. The anchor is discarded when the
pass ends.

None of this has been measured on a phone yet. Check:

- the camera view's frame rate while the detector runs on the same GPU, and
  whether 1920 x 1080 images slow ARCore down;
- the time from choosing AR to the first picture and to the first box;
- how often leaves have enough feature points, and how far the automatic
  centre is from the real middle of the plant;
- boxes and marks while walking around the plant and while turning the phone;
- the change to 2D and back, a call or another camera app during AR, and a
  phone without AR services.

The [camera reference](https://developers.google.com/ar/reference/java/com/google/ar/core/Camera)
defines the display-oriented pose and the projection that place leaves on screen.

The phase 4 preview masks a 3 by 3 grid on a quality-approved crop. Aqua
must agree with Gamma at a baseline score of at least 0.75. A candidate
must reduce that score by at least 0.08 and exceed the median reduction
by at least 0.05. At most two cells get a second, smaller mask and must
pass both thresholds again. Invalid scores, an out-of-distribution result
or a top `not_a_plant` score suppress the illustration.
This costs at most 12 inferences on demand and never changes the verdict.
A spot model still needs independent location annotations and evaluation.

---

## 6. Hardware

**Server.** Production configures one inference worker. The roughly 5 s
estimate for eight frames uses the four-core timings in §2. Measure on the
test host. Admission covers upload parsing, decoding, quota authorization
and sequential Gamma analysis, then at most two Frontier analyses. The
default 30 s inference timeout covers the whole Gamma loop, and the Frontier
frames have the same budget again. Frontier time per frame is not measured
on the reference host. Public capacity and accelerator needs remain open.

**Phone** (the phone timings are estimates; the closed test measures them):

| Tier | Phones | Runs |
|---|---|---|
| 2D live (phases 0 to 2) | Android 12+. Include 4 GB devices in testing. | Prefer the authorized 640 px GPU graph and fall back to 320 px on XNNPACK. Measure sustained rate and thermal headroom. |
| AR (phase 3), Android | ARCore-supported Android 12+ phone with Google Play Services for AR installed or installable. Test 6 GB devices. | The same GPU/CPU selection and cache. Compare the camera view's frame rate, sustained analysis rate, tracking and focus with the negotiated CPU stream. |

Check the 300 to 500 MB process memory estimate and watch thermal status
over repeated completed passes. Neither RAM figure is an app requirement.

---

## 7. Where the code goes

The activity uses controllers and repositories directly. JVM tests cover
the decision logic and selected Android components. Camera, ARCore and
interpreter integration still need device tests.

**Android**

| File | What |
|---|---|
| `ui/camera/CameraFragment.kt`, `ui/live/LiveScanGate.kt`, `res/layout/fragment_camera.xml` | The hidden button and the admin check |
| `ui/live/LiveScanActivity.kt`, `LiveScanController.kt`, `res/layout/activity_live_scan.xml` | The live screen |
| `ui/live/LiveResultActivity.kt`, `util/live/LiveSessionHolder.kt`, `LiveProblem.kt`, `LiveResultModel.kt` | Covered pass handoff, uploads, failures and plant summary |
| `ui/live/LeafPhotoView.kt`, `LiveResultImages.kt` | Result photos with leaf outlines and highlights |
| `ui/live/LiveOverlayView.kt` | Outlines over the camera preview and coverage rings |
| `ui/live/ArScene.kt`, `ArSurface.kt`, `ArHealth.kt`, `util/live/ArCoreSessionController.kt` | The AR pass: session, camera view on the GPU, images for the detector, plant anchor and failure checks |
| `util/live/ArCameraView.kt`, `ArLeafMap.kt`, `ArCentring.kt`, `ArImageCrop.kt` | Camera poses, boxes and marks in space, automatic plant centre, the on-screen part of the image |
| `util/live/ArCoverage.kt`, `ArScanGuide.kt` | Directions around the plant and movement hints |
| `util/live/ArDepthSnapshot.kt` | Leaf places from feature points and reprojection for short rescans |
| `util/live/LiveFrameAnalyzer.kt`, `LivePass.kt`, `LiveCandidates.kt`, `LiveCoverage.kt` | Frame quality, bounded evidence, the full-coverage rule, review and the pass id |
| `util/live/LiveConfirmationPolicy.kt`, `LiveSessionReport.kt` | Acceptance checks and image-free report |
| `util/live/LeafSensitivity.kt` | On-demand approximate highlights |
| `util/live/LeafDetector.kt`, `DetectorRuntime.kt`, `LeafTiles.kt` | LiteRT backend checks, tiled detection, letterbox through `PilResize` |
| `util/live/LiveCamera.kt` | Stream ranking, metering and upright pixel conversion |
| `util/live/LeafTracker.kt`, `EvidenceLedger.kt`, `Guidance.kt` | Tracking, fusion, hints (pure Kotlin) |
| `util/live/LiveModelManager.kt` | Installation, SHA-256 checks and storage |
| `data/repository/LiveModelRepository.kt`, `LiveScanRepository.kt` | Manifest, model, confirmation and optional identification |
| `res/values/strings.xml`, `values-ru/strings.xml` | EN and RU strings |
| Tests | `LiveScanGateTest` (Robolectric, `@Config(sdk = [33])`: gone for a guest, an error, `available: false` and non-admins, shown for an admin), `LeafTrackerTest`, `EvidenceLedgerTest`, `GuidanceTest`, `LiveCoverageTest` (the full-coverage rule that sends a pass), `LivePassTest` (one pass id for both uploads), a letterbox parity test against Pillow digests |

**Server**

| File | What |
|---|---|
| `routes_live.py`, `live_confirm.py` | `register(router, m)` registers the two downloads and delegates confirmation. All three require `deps.admin_required(m)`. |
| `tools/export_live_detector.py`, `tools/audit_live_scan.py` | Detector conversion and parity, offline audit of labelled reports |
| `bundle.py`, `tools/verify_bundle.py` | The `live` artefact group |
| `tests/test_live_routes.py` | 401, 403, 503 (roles unavailable) and 200 for each route |
| `tests/app_contract.py` | A `ROUTES` entry per route the app calls |
| `openapi.json` | Regenerate with `tools/export_openapi.py` alongside route changes. The model endpoint returns binary on success despite the JSON-only response entry. |
| `pyproject.toml` | `routes_live` in both mypy override lists |
| `deploy/compose.yml` | `LIVE_STATIC_DIR` |

**Notebook.** The detector TFLite export and its parity check, edited with `nbtool.py`
and run on the GPU machine (never locally).

## 3.8 Dense plants and honest sizing

The live screen estimates size from the largest simultaneous detector result retained
for three seconds. Track IDs are deliberately excluded from this estimate. A leaf
that disappears for a second and returns under another tracker ID does not increase
the estimate. The estimate is used only for the small-plant target and is never
shown as a cumulative track count.

An estimate of 12 or more switches to sample mode. Two dense views
within the window or the first credited sample make the switch permanent.
Otherwise the mode can revert when the estimate drops to eight or fewer.
Sample mode credits at most two leaves per rolling three seconds in 2D
or two per AR azimuth across both rings. For 2D, the app uses thirds of
the detected extent, switching to horizontal thirds for a flat row.
AR uses height thirds when depth provides enough vertical range.
Each third can contribute up to six leaves. No coordinates or sector
labels are sent in the report.

An eligible tap in sample mode earns one of the 12 places, even when
the verdict is still uncertain. A leaf finished before the switch or
while a limit was full needs a fresh accepted observation to earn credit.
The same ID cannot earn a second place.
If a limit blocks credit, the photo can still be selected for checking.
Keep the lock and show a fresh usable view when the region has room.
The photo queue prefers chosen leaves, including a one-view SEEN leaf,
and still deduplicates timestamps, limits healthy audits to two and sends
at most eight leaf frames plus one wide frame. All confirmation checks apply.

After the selected leaf, inspection slots favour unfinished suspicious leaves. A suspicious
leaf has an UNSURE or disease state. The remaining slots prefer a region with
fewer samples, then a larger and sharper crop. A visible suspicious leaf keeps the
pass incomplete until it is finished or has been absent for more than one second.
The overlay draws checking, suspicious and sampled leaves, with a maximum of eight
outlines in sample mode. It does not paint tracker IDs.

The progress label says Checked 3 of 5 leaves for a small plant and Checked 7 of 12
sample leaves for a dense plant. It adds the number of leaves that need a closer
look and a region hint such as Show lower leaves or Move around the plant. A
leaf-by-leaf pass completes when its visible estimate is reached and no visible
suspicious leaf is pending. A sample pass completes after 12 spread samples, no
visible suspicious leaf is pending, and AR has reached the existing 17 of 24
ring-sector minimum. Completion still sends one pass with the existing idempotency
and metering behavior. Stop scan remains available. Stopping early drops all
uploads and sends no pass.

For a five-leaf plant, keep the whole plant in view, then change angle slowly
until the bar reaches five. Suspicious leaves may ask for another side or the
underside. For a 60-leaf plant, the title changes to Large plant, follow the
region hint, move around the plant, and collect 12 representative leaves. The
time to completion needs device testing with up to two inspections
per analyzed frame.
