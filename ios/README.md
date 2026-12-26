# PlantDiseases for iPhone

A SwiftUI app for iOS 18 and later. The Android app remains the reference product; this
one offers the same core functions with native iOS navigation and, on iOS 26 and later,
Liquid Glass controls.

The design system is Android's, rebuilt in SwiftUI: the same spacing, radii, type scale,
colours, cards, buttons, chips, rows, empty states and inputs, under the names they have
on Android (`App/Design*.swift`; the catalogue of components is the header comment of
`App/Design.swift`). One rule decides the look of each element: content (cards, lists,
text, photos, and the buttons, chips and fields in the flow of a page or a form) is opaque,
in Android's colours; controls that float above content (bars, the tab bar, floating
buttons, bottom action rows, chips over a photo, the bottom message, sheets) are Liquid
Glass, the main one tinted with Android's `primary`. Only `App/Design.swift` calls the glass
APIs, each with its fallback before iOS 26.

It talks to the production services (`https://pdis.arbuz.lol/api/` and the account
service under `/id/v1/`). The owner has run it on a physical iPhone: see "Checked on a
device" below for the earlier device run and the remaining checks.

## Live scan

`live_scan` in `/api/capabilities` decides who sees the entry on the Scan tab, on a
plant's page and on a plant's own camera. With `access: "all"` and `coreml: true` (the
server has the iPhone models too) it is there for guests and members, and the phone
remembers that between launches. Otherwise it appears only
after the signed-in member's `community/admin/me` response says that roles are available
and include admin, and entering or restarting checks again (`LeafAccess`): an admin can
open the scan without the models and see what is missing. The server
authorizes the detector and each upload: the app sends the account token when it has
one. Aqua is public and shared with offline photo scans. Metrics and the image-free JSON
attachment keep their own admin checks in both cases.
A guest can read, share as text or delete a saved result on this phone.

Point the camera at the leaves. Tap a leaf to prioritise it and tap again to
release. Pinch to zoom in 2D. Each filled slot represents one leaf. Move slowly
sideways to fill its ring and the bars on its thumbnail. A check mark means all
requested sides are photographed. The live manifest sets `tuning.views` from one
to three. A missing setting gives one photo per leaf.
A steady phone can take a higher-resolution still when at least three leaves
are too small. On supported phones AR starts a new pass, sets the centre from
the leaves and records directions around the plant. Resetting the centre
preserves the collected photos. If tracking fails, the screen restarts in 2D.
The blur check scales each crop with Pillow's antialiased filter (`PilResize.plane`), as
the server does, so noise does not pass for sharpness. The detector manifest carries the
temperature for a track's class probabilities (`tuning.track_temperature`).
In 2D the leaf's position in the image and the nearest Core Motion reading at
exposure give its line of sight. AR uses the camera position relative to the leaf
or plant. Sides must differ by 15 degrees, unless the leaf itself turns (§3.3 of
[Live scan](../docs/LIVE_SCAN.md)). Every whole leaf gets a look even when all
eight places are filled. A risk gain of at least 0.3 replaces the healthiest
untapped leaf. Suspicious leaves get their other sides first. A new side resets
the ten-second wait for progress.

Closing while collecting discards the pass. It finishes automatically or with
Check leaves. The server receives up to 24 metadata-free crops of up to eight
leaves in one `live/confirm` request, then one available overview through `live/identify`
for PlantNet, both carrying the same operation UUID. A crop the server would
refuse is left out, and a pass without any crop is not sent.
The best photo goes first in each group. The query carries the group sizes
in `views` only if a leaf has several photos. To fit 11 MiB, the last leaves
give up their third photos first, then their second ones.

`live/confirm` streams NDJSON: each leaf appears as its answer arrives, the plant
gets its verdict after the last one. A plain JSON answer is read too. `LeafUpload`
repeats a request with the same UUID, which costs nothing more for 15 minutes: after
a lost connection, 500, 502, 503, 504, a short 429, `available: false`, a stream that
ends early or an error that allows it, waiting 1, 2, 4 and 8 seconds or what
`Retry-After` names, up to 30. Then the page offers Send again, and it sends by itself
when the network returns. Other refusals are final. A used-up allowance opens the usual
limit dialog; a guest can sign in and send the same pass again. A stored sign-in that
cannot be checked counts as a lost connection: the pass waits rather than go out as a
guest's. A pass started by an account is dropped when that account is no longer signed
in. `live/identify` is repeated in the same way, after 1 and 2 seconds only. The result
does not wait for it: the name joins the open page and the saved scan when it arrives.
Cancel asks first while the check runs or can still be sent again. Closing after
submission can still cost the live scan.

Only attributable, accepted server answers supply diagnoses. The sample fraction
counts submitted leaves, including unresolved ones. An uncertain finding keeps that
word and an amber tone everywhere, and counts as neither healthy nor diseased. The
result says where on the plant the damage is when the affected leaves agree
(`LeafBand`). In 2D only an image taken with the phone at most 15 degrees from upright
(`CMMotionManager`) places its leaves; the others only follow the camera. Leaves that
differ by less than one of them is long have no part. AR measures heights. The result
leads to the plant doctor and joins a garden plant. A scan started from a plant joins it
by itself. The plant's timeline lists its live scans, and the result compares itself with
the plant's previous one (`LeafComparison`). Deleting the plant clears the link and keeps
the scan. Live scans do not count towards plant health.

My scans interleaves live and ordinary results. Confirmation saves the result before
species lookup. The live archive in private Application Support is excluded from backup.
The server's `views.lead` selects the photo and box shown for that leaf. Tap any
of its photos to enlarge it. Earlier scans still open with one photo per leaf.
Reopening a scan never resubmits photos.

After a successful save, a staff admin's phone automatically sends the same
image-free JSON as the share button to `live/report?platform=ios`. The app uses
the pass UUID and a bearer token. A private queue holds up to 32 pending IDs
with attempt counts and an account digest. Launch, foregrounding and reconnecting
retry temporary failures after checking the role again, up to eight attempts
per pass. Removing the scan drops its pending report. Demo mode makes no requests.

### Inference and verification

The 2D preview uses AVFoundation. ARSCNView draws the ARKit background.
The display link follows motion independently of inference. Only the newest
waiting camera buffer is retained. The next full-image Metal resize can
overlap a prediction. A normal detector update runs at most one extra tile.
At nominal thermal state the requested interval is 33 ms on a Neural Engine
configuration measured at 15 ms or faster, otherwise 66 ms. Fair and serious
states slow the worker. Critical heat suspends inference.

The `/api/aqua/coreml/` and `/api/live/coreml/` routes each
provide a `manifest` and `pack`. The app checks sizes, paths, SHA-256,
release bindings and golden predictions before activating each compiled
model. Live scan needs a matching installed Aqua and detector. If Aqua
was removed, download it from Profile first. Without a verified pack,
the corresponding feature is unavailable. A failed transfer leaves the
previous install in place.

On a private Linux worker run `bash server/tools/coreml_worker.sh --bundle
<release> --output-dir <new-directory>` from the checkout. Both paths must
be outside it. For a selected dense detector add `--detector-onnx <selected-640>`
or `--checkpoint <trusted-selected-checkpoint>` from that run. Use the
matching `Tools/coreml_graphs.py`. The output is four private files,
`aqua.json`, `aqua.pack`, `detector.json` and `detector.pack`. Keep them
together in the immutable read-only directory configured by `LIVE_COREML_DIR`.
Run `python3 server/tools/export_coreml_live.py --verify-only` with the same
bundle and output arguments after transfer. Keep all model artifacts out
of Git and app CI.

Metal maps the full-range camera planes or a decoded BGRA photo and
performs the training resize into a model-sized BGRA IOSurface. Vision
receives upright pixels. Both paths require FP16 outputs, validated against
Float32 ONNX probes. Direct Core ML reuses IOSurface output backings.
Vision wins within 20% of the direct median. Core ML uses all compute units,
with CPU only after load or validation failure. The admin report includes
a separate CPU and Neural Engine measurement and the estimated compute
plan. Check actual device execution with Core ML Instruments.

Run `swift test --package-path ios` on macOS, then the release build and
`ios/simulator.sh` on a Mac. The DEBUG UI flow uses `-UITest -LiveAdmin`
and existing guide artwork without a camera or network; `-SlowPlantName` holds the
plant's name back for 5 seconds. Test role loss,
camera denial and Settings return, macro switching, light and focus, still
capture failure, overlay alignment, AR with and without LiDAR, heat, memory,
interrupted uploads and the named part of the plant with the phone upright, looking
down and held sideways on a signed iPhone. Check missing packs first, then
the matching private Core ML packs. Verify costs with a single pass and
confirm that opening history issues no live analysis requests.

## Layout

| Path | What it is |
|---|---|
| `Sources/PlantCore/` | Everything that is not a view: DTOs, request builders, the account engine, schedules, the lunar calendar, text. Foundation only, so it compiles and is tested on Linux. The app target compiles the same files into the app module. |
| `App/` | SwiftUI screens, the Keychain vault, the camera and the on-device model runner. |
| `Tests/PlantCoreTests/` | XCTest for `PlantCore`, plus `TextStyleTests`, which holds the Swift sources to the project's text rules (no middle dot, bullet or long dash in UI text, no greyed text). |
| `UITests/` | XCUITest on the simulator, in demo mode: no network, no account, a separate garden. |
| `project.yml` | The XcodeGen spec. The Xcode project is generated, never committed. |
| `android_content.py` | Writes `App/AndroidContent.json` at generation: the symptom questionnaire, labels and offline care cards from the Android sources, and the plans screen's prices and daily limits from the account service's catalogue and quota policy, and whether plans are on screen at all (Android `ProUi.ENABLED`). |
| `android_resources.py` | Writes `App/AndroidStrings.json` and `App/Android.xcassets` at generation: every string, plural and string array of Android's `values/` and `values-ru/`, every colour with its night value, and every `<vector>` drawable as an SVG image set. |

## Build

On a Mac with Xcode 27 (the iOS 27 SDK; Liquid Glass needs the iOS 26 SDK or later):

```sh
brew install xcodegen
cd ios
./generate.sh        # the generated Android files and PlantDiseases.xcodeproj
./simulator.sh       # portable tests, then the UI tests on an iPhone simulator
./package.sh         # artifacts/PlantDiseases-unsigned.ipa for a real iPhone
```

For interactive use run `./generate.sh`, open `PlantDiseases.xcodeproj` and choose the
PlantDiseases scheme. Regenerate after adding a source file or changing anything
`android_content.py` or `android_resources.py` reads.

On Linux or macOS, `swift test --package-path ios` from the repository root runs the
`PlantCore` tests with Swift 6 and Python 3. SwiftUI, the camera, MapKit and the model
runtime need the Apple build.

The app uses Apple's frameworks for on-device inference. It downloads Aqua
automatically after onboarding when online,
including over cellular. If the transfer fails, the app tries again when it returns to the
foreground or reconnects. Each of those also checks the server's manifest, so a new Aqua
release replaces the installed one, and a manifest without a model removes it. How the model
is fed (class order, input size, resize, normalization, the out-of-distribution floor) comes
from the server's sidecar with Android's rules, and the photo is shrunk with Pillow's
bilinear resize, the one the model was trained with (`Sources/PlantCore/AquaRelease.swift`,
`PilResize.swift`). A release whose class list differs from the app's waits for an app
update. Removing Aqua in Profile stops automatic downloads until a manual download succeeds.

## Android resources

The screens take their texts, icons and colours from Android's own resource files, by their
Android names. `android_resources.py` reads every XML file in `values/` and `values-ru/`
(strings, plurals, string arrays and colours, with `values-night/` for the dark colours) and
the vector drawables in `drawable/` and `drawable-night/`. It applies aapt's text rules
(quotes, whitespace, escapes, `@string/` references, inline markup dropped), falls back to the
English text where Russian has none (the strings marked `translatable="false"`), and converts
each vector drawable to SVG. Shapes, selectors, layer lists and animated vectors are left out:
`Design.swift` redraws those. A one-ink icon becomes a template image that follows the
foreground style; a picture with several colours (flags, plan badges, illustrations) keeps its
own, with a dark variant where Android has one. Anything it cannot convert stops the run and
names the resource.

In Swift, with `s` the `Store`:

```swift
s.r("garden_empty_title")        // getString, with format arguments after the name
s.rq("plants_count", n)          // getQuantityString, the count is the argument by default
s.ra("weekday_initials")         // getStringArray
Icon("ic_leaf", size: 20)        // a vector drawable, 24 points by default
tone("primary")                  // a colour, light or night
```

A text that Android has is never retyped in Swift: use `s.r`. `s.t(en, ru)` is for the rare
text that exists only on the iPhone. Pass names as string literals: `AndroidResourceNamesTests`
scans `App/*.swift` and fails on a name that Android does not have or that is the wrong kind
(a string used as a plural, an icon that is not a vector drawable). `AndroidStrings` in
`Sources/PlantCore` holds the lookups and the `java.util.Formatter` subset the strings use
(`%s`, `%d`, `%1$s`, `%02d`, `%%`), and the plural rules for English and Russian.

## Install on your own iPhone

`package.sh` and the `ipa` job of the [iOS workflow](../.github/workflows/ios.yml) build
`PlantDiseases-unsigned.ipa`: a release build for arm64 with no code signature. The job
keeps it for 7 days as the `PlantDiseases-unsigned-ipa` artifact of each
[workflow run](https://github.com/pmixay/plantdiseases/actions/workflows/ios.yml).

An iPhone runs only signed apps, so the package has to be signed on the way in:

- with a sideloading tool that signs with your Apple ID (a free Apple ID works; the
  signature lasts 7 days, then the app has to be installed again), or
- from Xcode: generate the project, pick your personal team under Signing & Capabilities
  and run it on the connected phone.

Either way the phone asks to trust the developer profile (Settings, General, VPN & Device
Management) and, on current iOS, to turn on Developer Mode. Garden data stays on the phone
between installs as long as the app is updated, not deleted.

## Release 2.0

The project uses marketing version 2.0 and build 20, matching Android. The iPhone app
supports portrait. Xcode merges `Info.plist` with the generated bundle information.
The launch screen uses the light or dark background colour. Camera and When In Use
location descriptions live in `App/{en,ru}.lproj/InfoPlist.strings`. The system chooses
their language. The photo picker grants access to the selected items. Location defaults
to reduced accuracy.

`App/PrivacyInfo.xcprivacy` declares app preferences, account and installation identifiers,
email, coarse location, photos, user content, product interactions and support requests.
Review the combined Xcode privacy report and the App Store Connect answers with each
SDK or service change. Existing installations see the updated online services disclosure
once. Plant Doctor asks before sending the conversation. Corrections can include a photo.

`package.sh` checks the unsigned bundle for the manifest, both localizations and key
Info.plist values. For distribution, run `./generate.sh` on a Mac, select the registered
team and matching app identifier in Signing & Capabilities, and check the next build
number. Archive the Release scheme for a generic iOS device. Validate in Organizer and
distribute to App Store Connect for internal TestFlight testing. Keep signing and review
credentials out of Git. Local reminders need no push capability.

## Joining Community

The map and Similar scans require both sharing and location. A guest can browse after
joining. Accepted server scans are published automatically only while signed in.
Cancel leaves the map or closes the prompt in the result. A denial keeps the prompt
visible with Open Settings. After granting access, return to that screen to finish
joining. If iOS ends the app during the change, open the feature and join again.
Check system Location Services and Screen Time restrictions if permission stays off.
Use the map menu to leave even after revoking access.

A failed location fix leaves a pannable map. Near me tries again. Failed data requests
offer Retry, and a restored network path reloads the area. The Community menu offers
a moderation contact without requiring location.

## Sign-in

Email sign-in (register with a six-digit code, sign in, reset the password) works against
the production account service as built. The refresh token, the installation id and a
pending signup live in the Keychain on this device only; the access token stays in memory.

Yandex ID opens in the system web sheet with the Android registration: the same public
client id and the redirect of Yandex's Android library. It has not been tried with a real
Yandex login on an iPhone. App Review 4.8 may ask for an equivalent private sign-in option
beside it, such as Sign in with Apple. `AccountYandexTests` tracks changes to that library.

Open Profile, Account, Delete account and confirm identity to delete an account.
Email uses password verification. A Yandex account confirms with the provider. A VK-only account cannot sign in or confirm deletion on iPhone.

## Hosted testing

The workflow runs on every push to a work branch that touches the app or a source it is
generated from (decided per branch, like the main CI). Its one job, `ipa`, runs
`swift test` and then the unsigned release build with Xcode 27.2.

The UI tests are not run in CI. `simulator.sh` runs them on a Mac with an iPhone simulator
and keeps the result bundles, the `xcodebuild` logs and the exported screenshots in
`artifacts/`. A failed test runs once more. When the simulator itself goes down under a
test (its host process can crash, which kills the app and the test runner),
`simulator.sh` runs the tests that were lost again, at most twice; a pass that failed on
assertions alone is not repeated.

The UI tests run the app in demo mode (`-UITest`, debug builds only): they check the
two-answer symptom threshold, a canned diagnosis in each result state, saving it to a new
plant, the care calendar and the language switch, the first-launch pages (`-FirstLaunch`:
the product preview, the privacy page and its policy), and two tours open the main screens
and the ones behind them (tools, notifications, community filters, search, map denial and cancellation, the
plant doctor, my scans, the plant page's tabs and reminders) and keep a picture of each.
They use no network and no account.

## What is implemented

| Area | On iPhone | Differences from Android |
|---|---|---|
| Home and first launch | Home tab in Android's order (header with the notifications bell, the greeting of the hour, the Scan and Identify cards, the four tools, the popular-species, popular-diseases and guide carousels), the first-launch product preview and the page on how photos are used with "Agree and start" | The first-launch page has no model-training row: photos are sent with `training_consent` false. There are no step-by-step tips over the screens, so "Replay all tips" on Profile shows the first-launch pages again |
| Scan | The camera page as on Android (live picture, pinch zoom, tap to focus, the controls on a dark fade with dark torch and gallery buttons, glass shutter; the thirds guide behind Android's `grid_overlay_enabled` key, off by default), free-form crop with rotate, the analysis screen with the blur question, the scanning animation and Android's error panels, the model chosen on its own (Aqua offline when installed, else Gamma with fallback to Aqua), Frontier and "improve" rechecks, species identification on its own camera screen, the light meter and the water calculator | For southern time zones the app sends the local growing or dormant season. Otherwise the server picks the season. Photos are re-encoded before upload (no EXIF or GPS) and `training_consent` is always false. Captures are not saved to the photo library. iPhone apps cannot read the ambient light sensor, so the light meter estimates lux from the camera's exposure and does not record its peak on the plant |
| Result | Android's block order (`activity_result.xml`): photo with leaf boxes and the "Detection Area" label, status card (status, amber "not sure it is healthy" for a hedged healthy verdict, name, appearance dialog, confidence bar, date, low-confidence advice, larger-model recheck), pipeline warning (offline with "Improve with online analysis"), species card, doctor and community buttons, cure plan card (`CarePlanCard`, pills, note, follow-up, reminder defaults, details panel), similar scans, "Why this diagnosis", feedback with the correction sheet, symptom checker; rejections keep the description card. Bottom bar: Add to garden (plant list or the create-plant sheet with species suggestions; the result stays open), New scan, Share | "Use for reminders" sets the plant's watering and feeding intervals directly instead of opening a reminder sheet; attaching starts no treatment checklist; no training-consent toggle |
| Species and doctor | Species page in Android's section order (hero and photo strip, About with facts, care plan card without details, Fertiliser, Tips, pet toxicity, Flowering chart, Native range, lunar calendar, Diseases and pests folded to two rows, community scans); species card as `SpeciesInfoCardView` with the Wikipedia attribution dialog; plant doctor sheet with header pill, bubbles with time, rotating hint, clear button, conversation saved per scan | Native range is a country list, not a world map; the doctor always keeps the conversation per scan (Android uses the plant's conversation once the scan is in the garden) |
| Garden | Garden tab with the "Do today" card, search and room cards (rooms can be empty, renamed and deleted), room icons for the preset rooms, room screen, add and edit plant dialog with the room picker (a new plant opens in its room), plant page with Android's header (cover button, room, non-zero counters), action tiles and Overview (with the scan timeline and journal), Care, Lunar and Gallery tabs, the plant doctor and delete in the bar, the journal sheet, the plant's own scan camera (Android's `PlantScanActivity`), paged photo viewer, before and after compare, care calendar (month grid, day screen with overdue, pending and completed tasks, task screen, undo of a completed task) | "Scan" on the plant page opens that plant's own camera; the accepted result joins the plant. A new plant opens its room and then its page as two pushes, where Android opens both at once. The doctor button in the bar needs a scan of the plant. The journal sheet shows its hint on the field's edge and does not raise the keyboard by itself, and VoiceOver names the Lunar tab "Lunar", not "Lunar calendar". The Care calendar and Add room buttons keep the design system's padding, not Android's narrower 8dp. No progression notification, no sharing a past scan, no measured light line. Treatment steps show no products or conditions, and a completed step has no history line |
| Reminders | Reminder sheet of the plant page (More, Reminders) with the list and its switches, editor (name, description, icon, every N days, time), editable times for watering and feeding (09:00 by default), local notifications with Android's texts, Done and Snooze 1d. Done records care and starts the next interval. Snooze adds one alert 24 hours later | The app queues up to 60 alerts across the garden. Each plant gets its next alert first while space lasts. The queue refills at launch, on return to the foreground and after care changes. If the queue runs out, open the app to refill it |
| Lunar calendar | Per plant, on the plant page only: month grid coloured by rating, day panel with a drawn moon phase, sign and advice, legend, upcoming favourable days. Today's phase is always visible; the month and the advice sit under a glass panel with "See plans" for the free tier while plans are on screen (open to everyone while Android's `ProUi.ENABLED` is false) | The hemisphere comes from the time zone. The moon has no texture or libration wobble, and picking an upcoming day does not scroll to the day panel |
| Community | Android's feed page (rules book, overflow menu, search bar, Filters sheet, removable active filters with Follow, the moderator-decision popup), search with the last-scan card and highlighted words, threads with the inline answer bar (reply, diagnosis, photos; a guest sees the tools locked), the post composer with similar solved questions, likes, accepted answers, editing and deleting your own posts, report and block for members, community membership (sharing on plus a coarse location; a member's accepted scans are shared once on their own, as on Android), blocked authors, helper profiles with achievements, the map with the heat grid and pins, the staff moderation queue | No push: new answers are asked for when the app opens or returns to the front, the tab shows their count and a bell in the Community header opens them. The overflow menu also lists blocked authors. The map uses Apple's map tiles, not OpenStreetMap. No profile-photo prompt. Answers cannot be edited, as on Android. Post and answer photos are sent with `training_consent` false |
| Account | Profile tab in Android's order (avatar with the name and a member's edit button beside it, account button, plans card while plans are on screen, language and theme, my scans, my achievements, replay guidance, privacy policy, statistics once there are scans, version), quick sign-in sheet in place of every guest action, account disclosure with the community rules, Yandex and email sign-in, registration and password reset, account screen (nickname, linked methods, devices, sign out, deletion with re-authentication), plans screen, the daily-limit dialog | Plans follow Android's `ProUi.ENABLED` (hidden while it is false, then the dialogs name no plan) and are never sold (as on Android while payments are closed). The plans screen is Android's comparison table with the plan choice below it, but has no Subscribe, restore or manage-subscription buttons, and switches Plus and Pro without the sliding indicator. No VK, no linking of a second sign-in method. Generic Android device labels appear as Other device. The Profile settings have no autosave, answer-notification, telemetry or community-photo switches and no moderation row; Profile has controls to remove or retry Aqua |
| Offline | Aqua download and updates checked against the manifest's digests, the model fed by its sidecar (Pillow's resize, the out-of-distribution floor), blur gate, on-device inference, basic offline care | A release with classes the app does not know is not installed (Android installs it) |
| Guide, symptoms, notifications, legal, my scans | Android's plant-care guide (26 articles in five tabs, search with highlight and recent searches, article sheet and article page with in-text links), the symptom checker, the notification centre, the privacy policy and community rules as native text with a RU/EN switch, my scans with filters, delete and clear history | Notifications are what the app finds when the screen opens (due care reminders, Community answers and moderators' decisions), not pushes. A decision opens in its row, as on Android, with its post, an active mute or ban and the Appeal button. The privacy policy is the Android app's text. Guide photos other than the eight bundled class photos come from the server and are not cached for offline |

## Checked on a device

The owner's 2026-12-21 physical iPhone run predates these release changes.
Repeat the macOS tests, unsigned build and simulator tour. On a signed device, test
fresh permission, denial, Settings return, approximate access, failed fixes, network
recovery and leaving. Repeat from Similar scans. Check English and Russian, small and
large iPhones, VoiceOver, accessibility text, keyboard, dark mode and reduced motion
and transparency. Verify sign-in, deletion and reinstall while signed in. The Keychain
can keep the previous session across reinstalls. The new install should start as a guest
and revoke that session (`AccountEngine.forgetEarlierInstall`).

Health tests reuse [Android's 13 generated histories](../android/app/src/test/resources/health.csv).
They check that the two implementations agree, not that the thresholds are right.
