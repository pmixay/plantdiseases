# Guided tour v4

Integration base: `c00488108102e5d64f705a3cfba9cae1508d5c8e` (`claude/likikikpa`).
It already contains `main` at `f8eff762079b797e9109210754f64f667349c604` and
the last published payment-branch tip `12b59aeb5425abe2c63b829b7fb65d720e2c4b45`.

## Android

The approved v4 is integrated in the real `OnboardingActivity`, before its existing
privacy page. Existing preferences, consent, navigation and payment logic are retained.
The tour runs locally and presents nine screens across six stages. Back and skip work,
selections are kept between screens, and the sample camera uses the app's own controls.
No live garden, community, camera or service calls take place. The approved text and
artwork are retained, with separators and secondary text color aligned to the current
DesignSystemRulesTest.

## iPhone

The previous timed preview is replaced inside `ios/App/Onboarding.swift`, using the
existing privacy disclosure and `introPreviewSeen` flag. `GuidedTourState` (PlantCore)
owns only local navigation and choices. `GuidedTour` renders the screens in SwiftUI,
using shared Android strings, colors, icons, and the existing iOS design components.
The original nine JPEG assets are linked by XcodeGen from Android resources without
duplicate image files. `GuidedTourArtwork` uses Canvas with the same v4 timing and
source-image coordinates. Reduced Motion, VoiceOver and inactive scenes leave the art
still. The same locally synthesized Android soundtrack is transcoded to AAC for
AVAudioPlayer (with the original 73.5 s duration), respects other audio on launch and
pauses when inactive or interrupted.

The camera and form are sample-only views: using the production camera, AI doctor or
community models would request permissions, consume services or change user data.
No subscription screen is introduced. iOS controls use the existing iOS 18 fallback
and iOS 26+ glass design.

## Verification

Android: run the existing `OnboardingIntroTest` suite and a debug build.
On iPhone, run `swift test --package-path ios`, then `cd ios && ./generate.sh &&
./simulator.sh` (Apple Silicon Mac and the Xcode version required by ios/README.md).
`GuidedTourStateTests` verifies navigation and selection preservation;
`PlantUITests.testFirstLaunch` traverses the actual screens and
`testFirstLaunchSkip` verifies the disclosure handoff.
Review light/dark mode, both languages, Dynamic Type, sound and background interruption
on a simulator and physical phone before release. SwiftUI has not been built in the
Linux integration environment. The feature branch is included in the existing Android
and iOS CI push triggers.

Photo attribution: [PHOTO-CREDITS.txt](PHOTO-CREDITS.txt).
