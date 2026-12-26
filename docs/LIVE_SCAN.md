# Live scan: design, closed test and opening it

The live scan is ready for everybody on both phones and **closed until the owner
opens it**: `LIVE_SCAN_ACCESS` on the server is `admin` by default, and only staff
admins see it. Setting it to `all` opens it for members and guests without an app
release ([deploy §8.6](../deploy/README.md#86-live-scan-opening-and-closing-it)).
Before that it needs a verified detector release, tests on real phones and labelled
plant scans (§4.7). See [P4 in the roadmap](ROADMAP.md),
[detector export](LIVE_DETECTOR_EXPORT.md) and [the audit procedure](LIVE_SCAN_AUDIT.md).
This document describes Android. The iPhone app follows the same design and server
contract, including the manifest's side count, grouped uploads and one result
per leaf. [ios/README.md](../ios/README.md) describes its engine.

### Trying a pass

Use an Android 12+ build containing the live screen and record the build
revision. While the scan is closed, sign in online as a community admin (§4.1).
Allow camera access.

1. Open the ordinary scan tab and tap **Live scan**, or use the live scan button
   on a garden plant's page. The camera opens at once. Meanwhile the app checks
   the access again, requests a fresh detector manifest and checks for an Aqua update. The
   detector joins the running picture. Without a verified detector the
   screen says so and offers another try.
2. Point the camera at the leaves. Each leaf gets a thin white outline. One
   good look collects it: a light tap of the phone, a ring on the leaf with one
   of three parts filled, and its photo in the next free place of the row. Then
   move slowly to the side: two more photos from other angles fill the ring, and
   it turns into a check mark. One instruction at a time
   says what helps, and a short label shows which leaf it is about. Tap a leaf
   to put it first, tap it again to release it. Pinch to zoom.
3. On a compatible phone, **AR** in the top bar starts the pass again in AR,
   after a question if leaves are already collected. The centre of the plant
   is set by itself, and **Set centre again** corrects it. A plant with eight
   leaves or more also needs three of twelve directions, and a small ring
   shows them from above. If AR cannot run, the scan goes on in 2D.
4. The pass ends by itself when all places are filled from three sides, or when
   every leaf in view is and nothing new comes for four seconds (§3.8). The result
   page opens and sends the leaf photos and one wide photo. **Check N leaves**
   does the same earlier, from the first leaf on. This costs one live scan
   (§3.4). Closing the screen before that sends nothing and costs nothing.
   So does leaving the app: the photos are dropped and the pass starts again
   on return.
5. The results screen fills in leaf by leaf as the server answers, then shows the
   plant summary and the selected targets under **Checked leaves**. Tap a row to see its
   submitted image and original leaf box. Only an accepted answer can
   turn a leaf red. The header includes **New scan**.
6. On a confirmed diseased leaf, **Show approximate highlights** runs Aqua
   locally. Gold indicates where masking an area changed the class score.
   The highlights cannot establish the location, size or severity of damage.
   An admin's phone sends the image-free report of the pass to the server by
   itself (§4.6). An admin can also share it from this page, now or later from
   the gallery.

### Boundaries

AR uses a plant anchor for coverage. Where ARCore follows enough feature
points on a leaf, the tracker also knows the leaf's place in 3D, which can
help recover the
same ID within five seconds. Image tracks expire after one second, or
1.8 seconds for a locked leaf. Track counts can exceed the number of real
leaves. The result includes a basic local care plan. Two scans of a plant are
compared by their share of affected leaves only. Recognising the same leaf again
and a trained spot detector remain open. The thresholds below are provisional
until measured.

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

One worker used to do everything for one image: convert 1920 x 1440 pixels to
RGB, turn them, run up to five detector inputs, track, judge and photograph.
Only then could it take the next image. The path now works like this:

| Thread | Work for one image |
|---|---|
| Camera | Measures the camera motion on every image. When the pipeline wants the image, copies its visible YUV planes into a reused buffer and gives the image back. In AR the ARCore render thread does the copy and nothing else. |
| CPU | Scales the detector input straight from the YUV planes. Tracks, judges and photographs the leaves of the image that the detector has just finished. |
| Detector | Runs the model, reads the result back, decodes it and applies NMS. |
| Side | Full-resolution photos, memory and heat readings. |

`util/live/LivePipeline.kt` connects them. While the detector runs one image, the
next is prepared. At most one image waits for each step and a newer one replaces
it. A prepared image older than 120 ms is replaced as well. The boxes, votes and
photos of one update always come from the same image. Nothing allocates a full-size
picture. The pass keeps three plane copies and two input buffers.

The screen does not wait for the detector. `util/live/CameraMotion.kt` measures how
the picture moves from image to image, and every box follows that move until the
next update.

The shortest time between two updates depends on the heat:

| Thermal headroom | 2D | AR |
|---|---:|---:|
| below 0.85, or unknown | 66 ms | 100 ms |
| from 0.85 | 125 ms | 160 ms |
| from 0.95 | 200 ms | 250 ms |

AR asks for less because the camera view, the overlay and the detector share one
GPU. In both modes the detector runs with low GPU priority, so that the short
drawing work goes first. The preview and the box motion keep their full rate at
any heat. These are scheduling rules, not measured rates. Read `updates_per_second`,
`camera_fps`, `latency_mean_ms` and `first_box_ms` in the session report of the phone.

ART compiles the pixel loops ahead of time from `src/main/baseline-prof.txt`. After a
sideloaded install the profile only takes effect once Android has optimised the
app in the background, usually at night on the charger. Until then the first scan
runs slower.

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
| Following | every camera image | phone | Moves the boxes with the camera: image motion in 2D, the ARCore pose in AR |
| Finding | up to 15 per second in 2D, 10 in AR | phone | Leaf detector, box matching, track IDs, sampled crop quality |
| Judging | up to two tracks per analysed frame | phone | Aqua on usable crops, a per-track verdict built from distinct views |
| Confirming | up to eight frames per scan | server | The served Gamma pipeline on selected full frames once the plant is covered, then Frontier on at most two of them |

### 3.1 Finding: the leaf detector on the phone

- **Model.** The notebook's optional live profile takes the current YOLOv8n
  checkpoint and stages fixed 320 and 640 px graphs. The converter must pass
  parity against each original ONNX source. See [the export procedure](LIVE_DETECTOR_EXPORT.md).
  Android runs LiteRT 2.5.0 CompiledModel. Both camera modes use the 640 px graph
  on the GPU when it is fast enough and the matching 320 px graph otherwise.
  Every scan needs a fresh authorised manifest before a graph may run. Aqua always
  runs on the CPU with XNNPACK. It is too small to gain from the GPU, which the
  detector uses.
- **Backend selection.** Try 640 px on the LiteRT GPU delegate, then 320 px on the
  GPU, then the CPU (XNNPACK, up to four cores). No NPU or vendor dispatch
  plugin ships here. A GPU candidate must report full non-CPU acceleration. On first
  load compare every synthetic-input score with the same graph on CPU (absolute
  difference at most 0.01 for FP16 rounding). After sidecar filtering and
  NMS, require equal counts and one-to-one matches at IoU 0.95 or better.
  Cache by device build, graph SHA-256 and backend. A changed sidecar
  invalidates a pass. A failure disables that backend for this graph and
  build, retrying the whole image on the next backend. A failed CPU is tried
  again in the next scan, because nothing is behind it.
  Each start runs the GPU graph three times before the first image. When the
  better of the last two runs takes more than 100 ms, the 640 px graph is given
  up for the 320 px one and tried again after 24 hours (`gpu_slow_640` in the
  report). The open graph is kept while the screen is open, so a restart only
  checks the manifest and the files.
- **Small leaves.** Run the whole image on every update. Add one part of it when that
  can help: no leaf yet, a leaf smaller than 12% of the long side, or at least six
  leaves. A phone held upright shows a tall picture, which is cut into two halves.
  Any other shape has four corners. Parts overlap by 20% and take turns. They run
  on every update, on every second one while no leaf is found or when one run takes
  more than 75 ms, and on every eighth when all leaves are large. At headroom 0.85 it
  is every third update and at 0.95 every sixth, or 12th and 24th for large
  leaves only. Each run uses the sidecar score, NMS IoU and maximum count.
  A box cut by the inner edge of a part is dropped, because the whole image shows
  that leaf complete. Merge in upright coordinates with the same IoU and cap the
  result at 64 boxes.
- **Full-resolution photos (2D).** When the pass asks for it, because several leaves are too
  small in the video, the app takes one photo in memory. The phone must have been
  steady for a quarter of a second, below headroom 0.95, with no other photo on its
  way and 1.5 s after the last one. Only the visible part is decoded, at most ten
  megapixels of it. The detector runs the whole photo and all its parts, one at a
  time between the video images. The boxes are moved to the newest video image
  with the measured camera motion. Without a known motion the photo is
  dropped, and after two such photos in a row the pass takes no more. There is no shutter sound, and where the law requires one the app takes no
  photo. A phone that cannot run three camera streams, or fails once, goes on without
  photos for that pass.
- **Preprocessing parity.** The server letterboxes with Pillow's bilinear resize and
  grey 114 padding (`server/detector.py: letterbox`). The phone does the same with
  `util/PilResize.kt`, which already matches Pillow byte for byte, and gets its own
  parity test (as `PilResizeTest` does for Aqua). In live images brightness and colour
  are scaled with that same filter in their own resolutions, and only finished pixels
  become RGB (limited-range BT.601, as before). `CameraFrameTest` compares the
  detector input with the earlier path, which converted the full image first. The
  difference must stay below one grey level on average and nine anywhere. The Aqua audit of 2026-12-18 showed
  what a near-miss resize costs: top-1 changed on 3 to 4 of 20 photos.
- **Camera frames.** CameraX `ImageAnalysis` with `YUV_420_888` and
  `STRATEGY_KEEP_ONLY_LATEST`, bound next to `Preview` and, where the phone allows
  three streams, `ImageCapture`. The first two prefer 4:3 at 1920 x 1440 with lower
  sizes preferred on fallback, photos at most 3264 x 2448. All streams share one viewport,
  so normalised boxes cover exactly the camera view. Preview stabilization is
  off: it delays the picture, moves it away from the analysed image and rules
  out photos on many phones. CameraX continuous AF resumes after two seconds of
  AF/AE metering. A tap meters the preview point and takes priority for
  five seconds. Periodic metering then follows the selected leaf, or the largest
  one that is not collected. It runs at most every four seconds, every eight when
  steady, and not while a photo is taken.
- **Camera motion.** Each image is averaged to a grey grid of 96 cells on the long
  side. Shift, zoom and brightness against a key image are found with
  Lucas-Kanade from coarse to fine, after a small search for fast moves. A plain wall,
  stripes, a blurred swing or a new scene give no motion instead of a guess. Then
  a box stays where it was until the next update.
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

- **2D (phases 1 and 2).** Before IoU matching, every box moves with the measured camera
  motion since the last update. When that is unknown, similarly sized boxes on
  adjacent updates vote for a common translation in bins of 1/32 of the
  image per axis. The leading bin must be unique and supported by at least
  two pairs and one fifth of the smaller set. Carry even missed boxes by
  the mean shift of those pairs. Without consensus use short constant-velocity
  prediction and a discounted stationary hypothesis. Match high scores first.
  A strong detection near a prediction can recover a similar-sized box
  below the usual overlap if the remaining association is unique in both
  directions. While the camera move is known, that reach is 1/16 of the view: a leaf
further away is a neighbour, not the missed one. Low scores can only maintain tracks. Image tracks expire
  after one second, except that a locked track can recover for up to 1.8 s
  with a unique strong match and normal predicted overlap. When the camera
  move is unknown, a missed track expires after 250 ms, because a quick swing
  puts the next leaf in the same place. Only fresh
  detections can be inspected, counted or collected. A leaf that an update
  missed stays on screen for up to 600 ms, moved with the camera, or 250 ms
  when the motion is unknown. The detector passes scores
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
  number of real leaves visible also affect this rate. `detector_ms`
  averages complete detector updates of both kinds. Compare `full_only_ms`
  with `tiled_ms` and `tiled_frames`. Across all detector updates,
  `prepare_ms` covers scaling and input packing and `runner_ms` covers
  synchronous transfer, inference, readback and output validation.
  `convert_mean_ms` is now the time to copy the camera planes.
- **Measuring speed.** The report also holds `camera_fps`, `ar_render_fps`,
  `updates_per_second`, `latency_mean_ms` (camera image to its boxes),
  `wait_mean_ms` (prepared image to detector), `judge_mean_ms`, `motion_mean_ms`,
  the number, size and time of full-resolution photos, and the times from
  the start of the pass to the first image, the ready models, the first box
  and the first collected leaf.

### 3.3 Judging: one good look per leaf

The phone decides which photo of a leaf is good enough to send. The server
decides what is wrong with the leaf.

- **A good look.** The whole leaf is in the picture, its box is at least
  160 px on the short side, the crop passes the blur statistic of
  `util/BlurGate.kt`, the light is right, and Aqua looked at the crop. The
  look, its box and its photo always come from the same image. Two leaves are
  looked at per update, twelve in a still.
- **Unclear leaves.** When Aqua abstains, or is not installed, a leaf is
  collected after two good looks, or after one in a still. It is marked as
  unclear in the ledger and the server decides. So no leaf can hold a pass
  up for a reason the person cannot see or change.
- **Three sides.** A spot that glare or the shape of the leaf hides in one photo
  shows in the next, so each collected leaf gets up to three photos (`LeafSides`),
  as many as the server's manifest allows in `tuning.views`. A server without that
  field gets one photo of each leaf. Another side is a line of sight at least
  15 degrees away from every kept one. In AR the line comes from the camera pose, in
  2D from the phone's rotation sensor together with the leaf's place in the picture
  (`PhoneAim`), so turning the phone on the spot does not count. A leaf turned by
  hand counts when at least 24 of the 64 bits of its appearance hash changed. A phone
  without the sensor needs a changed hash and a changed crop size.
- **Suspicious leaves first.** Every whole leaf in view gets a first look before any
  leaf gets a second one, also when all places are taken. Then suspicious leaves get
  their other sides before healthy-looking ones. A leaf whose risk is at least 0.3
  higher than that of the healthiest collected leaf takes its place, except from a
  leaf the person tapped. No place is kept empty for a sick leaf that may come.
- **Evidence ledger.** Each leaf keeps up to four votes. A leaf
  that is already collected is looked at again when nothing else waits, and a
  clearly better photo replaces the one of the same side. Votes after the first need
  another angle, as before: 15 degrees or 25% of distance in AR, or a changed
  appearance hash and crop size in 2D. The angle is measured in space, so a
  trembling hand right above a leaf is not a new view.
- **Track temperature.** Several views of one leaf are not fully independent, so
  their fused probabilities are raised to `1/T` and renormalised. T comes from the
  manifest (`tuning.track_temperature`, 1 until it is fitted) and stands in the
  report as `track_temperature` ([audit](LIVE_SCAN_AUDIT.md)).
- **What the vote is for.** Its risk ranks leaves for the free places and for
  the upload, and it goes into the report. The scan screen shows no
  diagnosis: no colour, no word and no count of suspicious leaves.
- **The same leaf twice.** `LeafMemory` moves collected leaves along with the
  camera. A leaf that leaves the picture and comes back under a new track ID
  is recognised by its place in space, its place in the picture or its look,
  and is neither collected nor counted again.

### 3.4 Confirming: the server checks the best frames

- **What is sent.** The photos of each selected leaf, up to three from different
  sides with the best one first: the leaf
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
- **Which leaves.** Tapped leaves first, then leaves whose vote is
  suspicious, then by risk down to the healthy ones. At most eight,
  and every collected leaf has a photo that can be sent. A photo the
  server would refuse (over 1 MiB or 1024 px, or without a valid target) never
  enters a pass, and a pass without a photo is not sent. A batch over 11 MB
  (`LiveUpload`) gives up third and second photos, the least suspicious leaves first.
- **One answer from several sides.** Gamma judges every photo, and
  `pipeline.combine_views` averages them like the crops of one photo, with two rules.
  Sides that look healthy do not speak against a disease that two other sides
  clearly show, because the damage may not be visible from there. A disease that
  only one side clearly shows never ends as a clean answer: the leaf gets the warning
  `views_disagree`, stays unresolved and goes to Frontier first. A blurred photo does not
  count. When the photos rejected as no plant are as many as the usable ones, the
  leaf is rejected. Every leaf's first photo is judged before any second one, and
  when the time for extra photos runs out (§6) the rest are left out. The fusion has not
  been measured on labelled groups of photos yet.
- **Second opinion.** After Gamma the server picks the hardest leaves of
  the batch and runs Frontier on at most two of them (`live_confirm.hardest`).
  Of a leaf with several photos Frontier sees the one that decided, and its answer
  becomes the leaf's. Leaves whose sides disagree go first. Otherwise a frame is hard when Gamma looked at a plant and could not settle: its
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
  four-core reference host, for up to 24 analyses, plus up to two
  Frontier analyses. One pass is one `live_scan` unit, counted per plant
  fully covered: guests 1, Free 3, Plus 7, Pro 15 a day. The unit covers
  the Gamma batch, the Frontier frames and the identification, and a pass
  spends none of `gamma_analysis`, `frontier_analysis` or
  `plant_identification`. Public pricing is open.

### 3.5 Guidance

- **One instruction at a time.** `Guidance.advise` picks the line under the
  picture from the leaves that are still open. A tapped leaf comes first, then
  the problem that most leaves in view share. "Move slowly to the side" comes when
  collected leaves in view need another side and nothing here can be collected at
  once, and "Go back to the leaves" when such leaves are out of view. A line stays for at least
  1.2 seconds, except after a tap and at the end. If nothing was collected for
  five seconds, the advice changes: "Zoom in with two fingers" after "Move
  closer", because the same words will not help.
- **One label on the picture.** It repeats the instruction in one or two words
  next to the leaf it is about. No other text is drawn.
- **Choose a leaf.** A tap gives a leaf a blue outline, the first look and the
  first place in the upload, and focuses the camera on it. It is collected as
  soon as one look is good. A second tap, or a tap next to all leaves, releases
  it. The tap is matched with the outlines as they are drawn at that moment.
- **Whole-plant photo.** With three or more leaves too small in the video, the
  pass asks for one full-resolution photo and for a still hand. A phone that
  cannot take it, or two photos that bring nothing, only end this offer.
- **Outlines.** `LiveOverlayView` asks on every drawn frame where the camera
  motion has carried each box. A new detection is reached within 80 ms instead
  of in a jump. A leaf the detector misses stays for up to 600 ms, then fades.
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
- **When a pass is sent.** When it is complete (§3.8) or when the person taps
  **Check N leaves**. Both happen with the sentence about the photos and
  PlantNet on screen. Everything else drops the photos: closing, leaving the
  app, changing the mode or a camera error. In 2D a camera error is also no
  first image for ten seconds, or no new one for four.

### 3.6 Result and help

A covered pass opens `LiveResultActivity` and sends itself. The screen shows
the batch check, then the species lookup. Both uploads use the same pass ID.
A quota denial uses the usual allowance dialog.

**The wait.** The card names the step that runs: sending, with a bar that
follows the uploaded bytes, then checking, with the number of leaves already
answered. Each row fills in when its answer arrives. The plant's verdict, plan,
garden, doctor and share buttons wait for the last one, because an early red
leaf is not the plant's result. After 50 seconds the text says that the check
takes longer than usual. The screen stays on until the answer is there.

**When a check fails.** The server keeps a pass's batch and its answers under the
pass id for 15 minutes (§4.3). Sending the same photos again within that time joins
the running check or returns the finished answers, and never costs a second scan.
So the app repeats a temporary failure by itself after 1, 2, 4 and 8 seconds, or
after the server's `Retry-After` up to 30 seconds. Then `LiveProblem` names the
case and the page offers the next step. While the page is open the pass also goes
out by itself as soon as a lost network is back.

| Case | How the app knows | Next step |
|---|---|---|
| Not sent | The connection failed before the last byte went out | Send again, same pass id |
| Server busy | 500, 502, 503, 504, 429 with `Retry-After`, `available: false`, or a stream error with `retry` | Send again, same pass id |
| No answer | The connection was lost before the last answer | Send again, same pass id |
| Live scans used up | 402 or 429 with quota headers | Photo scan, or sign in as a guest and send the same pass |
| Network limit | 429 without quota headers | Photo scan |
| Already sent | 409: the server no longer keeps this pass, or it has other photos | New scan |
| Failed | Any other refusal or a broken answer | New scan |
| No photos | The pass kept no leaf photo | New scan |

A failed check asks for no species, since a name alone would cost a live scan.
A failed name lookup is repeated in the same way on both phones, after 1 and 2
seconds or the server's `Retry-After`, and costs nothing more (§4.3). If it still
fails, the scan is kept without a name.
A broken answer for one leaf leaves that leaf unresolved and keeps the others.
Closing a check that runs or can still be sent asks first. A pass belongs to the
account that started it and is dropped when that account signs out.

The page is the regular scan result for several leaves, with the same
sections in the same order: photo, verdict, diseases found, species, care
plan, treatment, prevention, checked leaves. The shared pieces live in
`ui/result/ResultSections.kt`. The bottom bar leads to the next step: the
plan when there is a verdict, otherwise the step from the table above. New
scan stays in the header for those who may scan. **Add to garden** uses the regular
plant picker, and the plant doctor starts with the main finding, the share of
leaves, where the damage sits and whether the result is uncertain. Everybody can share the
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
- **Where the damage sits.** Each sent leaf knows its third of the plant, upper,
  middle or lower, from its height in space (AR) or in one picture put together
  from the measured camera moves (2D, `LeafHeights`). In 2D only images taken with the
  phone upright count, at most 15 degrees off by its gravity sensor: when the phone looks
  down or is held sideways, up in the picture is not up on the plant. A leaf without an
  upright image has no third, and neither has any when their spread is less than the mean
  longer side of a leaf, as on one level. This holds on both phones, and AR does not need
  it. A flat rosette low in the picture can still get a wrong third, because the rule
  knows the tilt of the phone and not the direction to the plant. Check it on real plants.
  The page names a third only with at least three certainly affected leaves, 75% of
  them there, and a checked leaf in another third.
- The main finding uses the normal care-plan card with the app's local
  rules for that class. This basic plan has no species-specific tailoring.
  It uses no extra quota and writes no cache. An inconclusive sample
  gets no plan.
- **Checked leaves** opens the full result of one leaf: the photo its answer is
  about with the target box, its other sides below, confidence, model, how many photos
  were judged and how many of them say the same, plan, treatment and alternatives, or
  the reason it could not be judged. On diseased leaves, local Aqua highlights show
  sensitivity to masking. They cannot establish damage location, size or
  severity. Use Previous or Next to move between leaves and Back to return.

**History.** As soon as the server has answered for at least one leaf, the
scan is saved on the phone once. The plant's name is added when its lookup
ends, so closing the page during the lookup loses only the name. `LiveScanStore` writes the overview and
the leaf JPEGs with their other sides to `files/live_scans/<pass ID>/`, then one
`live_scans` row with the combined summary and a versioned JSON record of
each leaf's answer, box and order. The image-free session report goes into the
same folder as `report.json`. It leaves the phone when the user shares it, and by
itself only from an admin's phone (§4.6). Closing during the check, an early stop, a failed upload and a
quota denial before the leaf answers save nothing. A failed save shows a short
message and leaves the result on screen.

An uncertain verdict is saved as such. It is amber in the gallery, on the plant's
timeline and in shared text, and counts as neither healthy nor diseased in a filter.

**Garden.** A scan started from a plant's page belongs to that plant, any other can
be added to one. The plant's timeline lists its live scans and opens them. Deleting
the plant clears the link and keeps the scan. The page compares the scan with the
previous live scan of the same plant: affected among clearly judged leaves, then
and now, with the note that other leaves may have been checked. It says nothing
when either scan has more unclear than clear leaves, and nothing about single
leaves or new spots.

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
scans stay out of `PlantHealth`, profile stats, feedback, community posts and
training data.

### 3.7 Later: plant-level reasoning and rescans

- The page says where the damage sits (§3.6). Drawing a cause from it, such as
  "all low, brown edges" against "on new growth", is the "from leaf classifier to
  plant doctor" step in `ROADMAP.md` (Later, 2.8).
- Recognising the same leaf next week and measuring new spots would require
  validated cross-session matching and spot localisation.

---

## 4. The closed test

### 4.1 Who gets it

| `LIVE_SCAN_ACCESS` | Who may scan |
|---|---|
| `admin` (default) | Accounts with the community **`admin`** role. The operator grants it through the account service on the host (see [deployment §8.3](../deploy/README.md#83-staff-roles)). Moderators and experts have no access. |
| `all` | Everybody. Members by their plan's `live_scan` allowance, guests one scan a day for a public address. |

Any other word counts as `admin`. The debug panel and the JSON report stay with
admins in both cases.

### 4.2 The entry

- **Where.** A **Live scan** pill on the camera page, also on a plant's own
  camera, and a button on the page of a garden plant.
- **When it shows.** `GET /api/capabilities` carries `live_scan: {available, access, coreml}`.
  The entry shows when it is available for `all`, or for a signed-in account whose
  `GET /api/community/admin/me` answered with the admin role. The app remembers
  the last open answer, so the entry does not blink and shows offline. For
  everybody else there is no placeholder, no toast and no hint that something is
  hidden. An iPhone needs its own model files (§4.5), so with `all` it also wants
  `coreml` to be true.
- **The screen.** `ui/live/LiveScanActivity` (`exported="false"`) checks both again
  on start (`LiveAccess.decide`). It refuses only when the account state has settled
  and both questions were answered. A missing answer never turns into a refusal.

### 4.3 The server decides, the button only hides

- Every live route depends on `deps.live_access(m)`. With access `admin` that is
  401 without a session, 403 `admin_required` for any other role and 503 when roles
  cannot be read (it fails closed). The server caches roles for 60 s
  (`account_roles.ROLE_CACHE_SECONDS`), so new requests can still succeed briefly
  after revocation. An open pass does not poll the role.
- Someone who unpacks the APK of a closed release could at most open an empty screen:
  without access there is no model to download and no confirmation.

A valid bundle can omit the entire live group. In that case all live
routes answer with HTTP 200, `{"available":false}` and
`Cache-Control: no-store`. A partial or unbound group can prevent the
main pipeline from starting. At request time the server rebuilds the
manifest from `classes.json` and both graph files. Confirmation also
requires the real Gamma pipeline. When unavailable, the handler skips
multipart parsing, inference and account quota consumption.

| Route | Phase | Enabled response |
|---|---|---|
| `GET /api/live/manifest` | 1 | Schema 1 lists both sizes under `models`. Each has its own `classes` sidecar, `sha256`, `classes_sha256`, `bundle_sha256`, `filename` and `size_bytes`. The detector rows are `cx, cy, width, height, score` in input pixels. The default is 320 px. |
| `GET /api/live/model?size=320` | 1 | The selected TFLite graph as `application/octet-stream`. Sizes 320 and 640 are supported. |
| `POST /api/live/confirm` | 2 | `{"available":true,"results":[…],"frontier":{…}}` with one analysis per submitted frame in upload order: Gamma's, or Frontier's for the frames listed in `frontier.frames`. With `Accept: application/x-ndjson` the same as a stream, see below. |
| `POST /api/live/identify` | 2 | The `/api/identify` answer for the pass's wide frame: `available`, `results`, `source`, `organ`. |
| `POST /api/live/report?platform=android` | 2 | `{"stored":true}`. Staff admins only, whatever the access setting. One JSON report of at most 256 KB per pass, under the pass id in `X-Idempotency-Key`. It costs nothing. |

Send one to eight JPEG files as repeated multipart fields named `frames`, one per
leaf. With `views=3,3,2` in the query they are several photos of each leaf instead,
leaf by leaf with the best one first: up to eight leaves with one to three photos each,
and one result per leaf. Only a server whose manifest has `tuning.views` takes that. The
answer to such a leaf has `views`: `judged` photos, how many of them `agree` with the
final class (null after Frontier) and `lead`, the photo the detection belongs to.
Each file must be at most 1 MiB and 1024 px on its longest side. Both
dimensions must meet the existing photo minimum (48 px by default). The server
checks the per-IP daily live limit (`LIVE_DAILY_QUOTA`, 60 requests across
both POST routes, in place of the analysis and identification limits) before
parsing and validates the whole batch before charging.
Failure during inference can still cost the unit, but the same pass can be sent
again for it. Confirmation skips PlantNet, the photo response cache, scan
history, publication and feedback tokens, and training capture.

`frontier` reports the second opinion: `status` is `ran`, `partial` (it
failed part way), `failed`, `timeout` (the pass ran out of time, §6),
`not_needed` (nothing was uncertain) or `unavailable` (no Frontier pipeline). Where
Frontier gave no answer, Gamma's stands. `requested` is how many frames were
picked, at most two; `frames` lists each replaced result by `index` with
Gamma's `gamma_class`, `gamma_confidence` and `gamma_verdict_status`.

`POST /api/live/identify` takes one image as the multipart field `image`
with `organ` and `locale` query parameters. It is the PlantNet path of
`/api/identify` (`analysis.identify_admitted`): the not-a-plant gate, the
PlantNet cache and the per-IP PlantNet allowance all apply.

**The stream.** One JSON object per line, each with `event`: `accepted` (the batch is
in and charged), `leaf` with `index` and `result`, `wait` while nothing is ready,
`done` with `frontier`, or `error` with `detail` and `retry`, which ends the stream. A
later `leaf` for the same index replaces the first one: that is Frontier's second
opinion. With `views` the index is the leaf's, and a leaf comes when all of its photos are
judged. Refusals, and `available: false`, are plain JSON with their usual status.

**One pass, one unit.** The app creates one UUID per pass and sends it as
`X-Idempotency-Key` on both requests, keeping it across a 401 token refresh and
every repeat. The first request that needs paid work consumes one `live_scan` unit
under that id. The server keeps the pass as one job (`live_jobs.py`), and it runs to
its end even when the phone is gone. The same photos in the same grouping under the same id join the job
or get its stored answers, without inference and without a charge, for 15 minutes
and at most 200 passes. Beyond that, passes that were charged nothing make room before
paid ones, the oldest first. A job that failed on the server's side can run again
twice.
Other photos under a used id, or an id whose answers are no longer kept, get
409 `operation_already_consumed`. The plant's name works the same way: one PlantNet
lookup per pass, and at most three tries when the gate sees no plant. Jobs live in
memory: production runs one worker, and a restart loses the running ones. A pass
whose only request was an identification that never reached PlantNet is
refunded and its id closed. A pass that confirmed frames keeps its charge. A guest's
pass is known by its id, so changing from Wi-Fi to mobile data does not lose it.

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
- The [iPhone app](../ios/README.md) has the same gate and needs its own Core ML
  packs on the server (`LIVE_COREML_DIR`), one for the detector and one for Aqua,
  both made from the served bundle. `coreml` in `live_scan` is true only when both
  can be served.

### 4.6 Privacy

- Unsent frames, poses, coverage directions and Aqua probes stay on the phone.
  The app checks authorization and downloads models before recognition.
- Nothing is uploaded until the pass is finished (§3.8). Then the
  server receives up to 24 metadata-free JPEGs of at most eight leaves without a further
  question. Live confirmation does not write server history, publish
  a post, issue a feedback token or add any training examples.
- A finished scan, its overview and its submitted leaf photos are saved only
  in the app's private storage (§3.6). They never enter the shared photo
  library or a new upload, and the backup rules exclude them like regular
  scans. The user can delete one scan or clear the history.
- After a batch that was answered, the app sends the available
  wide photo through the PlantNet proxy, also
  without a separate question. The screen says so while scanning
  (`live_scan_note`). PlantNet receives only the metadata-free JPEG, the
  organ hint and the language, as the privacy policy already states for
  species identification. The server may answer from its PlantNet cache, where
  the answers of photo lookups stay for 7 days, but a live lookup adds nothing to
  it. The session report does not contain this request.
- The server holds the photos only while it judges them. It keeps the answers, and a
  digest that recognises the same photos, in memory for 15 minutes, so that a repeat is
  free. The pass id and who paid for it, for a guest the public address, are dropped
  within three days. Nothing is written to disk or to a log.
- `android/app/src/main/assets/privacy_policy.html` and the hosted `privacy.html`
  describe the live scan. The hosted copy goes out together with the server that
  runs this version, not before.
- **Test measurements.** The phone of a signed-in staff admin sends the JSON report of
  a finished and saved scan to the server by itself (`LiveReportWorker`): once per pass,
  when there is a network, with up to eight repeats. The server checks the role again.
  Everybody else's report stays on the phone. The server keeps reports without
  the account in `LIVE_REPORT_DIR`, the newest 2,000 for at most 180 days
  (`live_reports.py`). They are read on the host only, no route returns them.
  The debug overlay shows frame rate, stage
  timings, delegate and thermal status. The report contains the
  device model, final detector backend and size, timings, track counts,
  verdicts, visited AR sector count and
  sampled peak process PSS in MB. Detector time averages complete updates
  with and without tiles, including any backend retry. Stage means use
  every observation. After 4,096 observations per stage, p90 uses a uniform
  reservoir of 4,096 values. The report excludes images, world positions,
  account IDs and locations. PSS is sampled every five seconds and can miss
  shorter peaks. Only an admin can share it (§3.6). `sides_target`, `judged_leaves` and
  `swaps` describe the pass, and each track says how many `sides` were photographed,
  whether it was `replaced` by a more suspicious leaf, and `server_views`.
  The image-free report fields also include `convert_*`, `detect_inference_*`,
  `detect_frame_*`, `decode_nms_*`, `tracker_*`, `aqua_crop_*`,
  `aqua_inference_*`, `aqua_frame_*` and `jpeg_*` mean/p90 pairs,
  `detector_accelerator`, `aqua_accelerator`, `fallback_reason`,
  `xnnpack_threads`, `achieved_fps`, `thermal_start` and `thermal_end`.
- The iPhone sends the admin report to `/api/live/report?platform=ios` after
  saving the scan. Its timing and compute plan fields describe Core ML. Pending
  reports can retry on launch, on returning to the foreground or when connectivity
  returns, with a fresh admin check and at most eight attempts per pass. The
  report contains no photos. Deleting the scan cancels pending delivery.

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
| Closed: guest, moderator, failed role lookup or withdrawn role | Check a fresh lookup and retry after cache expiry (§4.2 and §4.3). The activity exits only on a clear refusal. Direct API calls require admin. |
| Open, on a test server: guest, member, spent allowance | The entry appears without a restart. A refused guest signs in and sends the same pass. |
| Network off during sending and during checking, then on | The leaves already answered stay. The pass goes on by itself and costs one unit (check the allowance before and after). |
| Missing graph, bad checksum, unavailable Aqua | Framing only for a bad detector. Usable boxes without health votes for a missing classifier. |
| Camera permission denied and later granted | No camera starts before permission. The same screen can retry. |
| Cold load, cached load and failed backend | Check the selected graph, delegate, probe latency and fallback on the next pass. |
| Whole plant, then close-up | Check tile boundaries, missed leaves and duplicate IDs against hand counts. |
| Tap, hold steady, then change distance | Check that focus returns to continuous operation and the lens does not hunt. Verify that boxes stay on their leaves while the phone moves. |
| Normal and inverted portrait, asymmetric test image | Boxes coincide with the visible leaf in the preview and in the reviewed JPEG. |
| Restart in AR, decline services, interrupt, return to 2D | A single camera owner, no frozen preview, no evidence from the previous pass. |
| Let AR set the centre, set it again by hand, lose tracking, revisit the same angle | The centre appears after about a second of visible leaves. Directions pause without tracking and each counts once. |
| Walk around a plant in AR with collected leaves | The camera view stays smooth, boxes stay on their leaves between detections, check marks stay in place. |
| Move a leaf out of view for two seconds | Recovery by its place in space requires a fresh, unique match. No ghost leaf is displayed. Record ID switches by hand. |
| Overlap two leaves, then isolate one | Multiple Gamma regions stay unresolved. Review shows the exact submitted target. |
| Stop, review, switch accounts or restart mid-request | No upload before the pass is finished (§3.8) and no stale result on the new pass. |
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
pass has one deadline of 45 s for both models (`LIVE_PASS_TIMEOUT`), or 75 s with
several photos of a leaf (`LIVE_VIEWS_TIMEOUT`), of which second and third photos may
use the first 60%. If Gamma
does not finish by then, the check fails and can run again. If Frontier does
not, Gamma's answers stand (`timeout`, §4.3). Frontier time per frame is not measured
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
| `ui/live/LiveOverlayView.kt`, `OverlayLeaves.kt`, `CameraPills.kt`, `LeafSlotsView.kt`, `LiveHints.kt` | Outlines, check marks and the direction ring on the picture, the row of places, the instruction |
| `ui/live/ArScene.kt`, `ArSurface.kt`, `ArHealth.kt`, `util/live/ArCoreSessionController.kt` | The AR pass: session, camera view on the GPU, images for the detector, plant anchor and failure checks |
| `util/live/ArCameraView.kt`, `ArLeafMap.kt`, `ArCentring.kt`, `ArImageCrop.kt` | Camera poses, boxes and marks in space, automatic plant centre, the on-screen part of the image |
| `util/live/ArCoverage.kt`, `ArScanGuide.kt` | Directions around the plant and movement hints |
| `util/live/ArDepthSnapshot.kt` | Leaf places from feature points and reprojection for short rescans |
| `util/live/LiveFrameAnalyzer.kt`, `LivePass.kt`, `LiveCandidates.kt`, `ScanPlan.kt`, `LeafMemory.kt`, `Guidance.kt` | Frame quality, bounded evidence, goal and end of a pass, hints, review and the pass id |
| `util/live/PhoneAim.kt`, `LeafSides.kt`, `LiveUpload.kt` | Line of sight in 2D, the photos of a leaf from different sides, their order in the upload |
| `util/live/LiveConfirmationPolicy.kt`, `LiveSessionReport.kt`, `worker/LiveReportWorker.kt` | Acceptance checks, the image-free report and its upload from an admin's phone |
| `util/live/LeafSensitivity.kt` | On-demand approximate highlights |
| `util/live/LeafDetector.kt`, `DetectorRuntime.kt`, `LeafTiles.kt` | LiteRT backend checks, tiled detection, letterbox through `PilResize` |
| `ui/live/PlantCamera.kt` | CameraX streams, focus, torch and zoom in 2D |
| `util/live/LivePipeline.kt`, `CameraFrame.kt`, `CameraMotion.kt` | Threads and order of the work, YUV copies and scaling, box motion |
| `util/live/LiveCamera.kt`, `Speed.kt`, `PassMeter.kt` | Metering, camera clock, photo rule, pace and timings |
| `util/live/LeafTracker.kt`, `EvidenceLedger.kt`, `Guidance.kt` | Tracking, fusion, hints (pure Kotlin) |
| `util/live/LiveModelManager.kt` | Installation, SHA-256 checks and storage |
| `data/repository/LiveModelRepository.kt`, `LiveScanRepository.kt` | Manifest, model, confirmation and optional identification |
| `res/values/strings.xml`, `values-ru/strings.xml` | EN and RU strings |
| Tests | `LiveScanGateTest` (Robolectric, `@Config(sdk = [33])`: gone for a guest, an error, `available: false` and non-admins, shown for an admin), `LeafTrackerTest`, `EvidenceLedgerTest`, `GuidanceTest`, `ScanPlanTest` (goal and end of a pass), `OverlayLeavesTest` (outlines between detections), `LivePassTest` (one pass id for both uploads), a letterbox parity test against Pillow digests |

**Server**

| File | What |
|---|---|
| `routes_live.py`, `live_confirm.py` | `register(router, m)` registers the downloads for both phones and delegates the two POST routes. All of them depend on `deps.live_access(m)` (§4.3). |
| `live_reports.py` | Checks and stores the reports of admins' scans |
| `tools/export_live_detector.py`, `tools/audit_live_scan.py` | Detector conversion and parity, offline audit of labelled reports |
| `bundle.py`, `tools/verify_bundle.py` | The `live` artefact group |
| `tests/test_live_routes.py` | 401, 403, 503 (roles unavailable) and 200 for each route |
| `tests/app_contract.py` | A `ROUTES` entry per route the app calls |
| `openapi.json` | Regenerate with `tools/export_openapi.py` alongside route changes. The model endpoint returns binary on success despite the JSON-only response entry. |
| `pyproject.toml` | `routes_live` in both mypy override lists |
| `deploy/compose.yml` | `LIVE_STATIC_DIR` |

**Notebook.** The detector TFLite export and its parity check, edited with `nbtool.py`
and run on the GPU machine (never locally).

## 3.8 How many leaves, and when it is done

`ScanPlan` decides both. The person sees the goal as a row of places that fill
with leaf photos, never as a percentage or an estimate of the plant's size.

- **Goal.** The most leaves seen together within the last three seconds, at
  most eight, which is what one upload holds. Track IDs are left out, so a leaf
  that comes back under another ID does not raise it. The goal grows when more
  leaves come into view, and shrinks when the peak is older than three seconds,
  never below the leaves already collected.
- **Done.** The pass ends when the goal is collected, each leaf from three sides, and
  every whole leaf in view had a look. A goal of three to seven
  has to stand for three seconds after the first leaf. It also ends when every
  leaf in view is collected like that and nothing new came for four seconds. With one or
  two leaves this is the only way, so that a person who shows leaf after leaf
  can reach the next one. When three or more
  leaves were seen together, it never ends by itself with fewer than three.
- **Never stuck.** A leaf that is cut by the edge of the picture, too small or
  blurred gets advice, and so does one that needs another side. After ten seconds without
  a new leaf or side it no longer holds the pass up, a tapped one after 25. **Check N leaves** works at any time
  from the first leaf.
- **Spread.** On a plant with eight leaves or more, at most four come from one
  third of its height (or width, for a flat row) while another third still shows
  leaves to collect. There is no waiting time between leaves. A tapped leaf is
  exempt. In AR the directions do this instead.
- **Directions in AR.** With a goal of eight the pass needs three of the twelve
  directions around the plant (§3.5). Some places stay free for them: four
  leaves can come from the first direction and six from two. If the person stays
  on one side for six seconds, the pass takes what that side offers. Smaller
  plants need no directions.

All of these numbers are design values. None has been measured on a phone yet.
