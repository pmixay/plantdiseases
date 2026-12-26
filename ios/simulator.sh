#!/bin/bash
# Core tests, then the UI tests on an installed iPhone simulator.
set -euo pipefail
cd "$(dirname "$0")"
swift test
./generate.sh
device=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
phones=[d for runtime,devices in json.load(sys.stdin)["devices"].items() if ".iOS-" in runtime
        for d in devices if d["name"].startswith("iPhone")]
if not phones: sys.exit("No iPhone runtime installed. Install iOS in Xcode Settings > Components.")
print(next((p["udid"] for p in reversed(phones) if p["name"]=="iPhone 17"), phones[-1]["udid"]))')
mkdir -p artifacts
stamp=$(date +%s)
bundles=()
# Built once. Every pass below tests this build: a pass that built again would be a
# different app from the one the first pass tested.
xcodebuild build-for-testing -project PlantDiseases.xcodeproj -scheme PlantDiseases \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO
# One pass over the UI tests into its own result bundle and log: `run_tests <name>`, then
# the tests to run when it is not all of them.
# A failed test runs once more: on a loaded machine the simulator sometimes drops the
# connection to the test runner between two launches, which fails a test that then passes.
# The log keeps the first failure either way.
run_tests() {
  local pass=$1
  shift
  bundles+=("artifacts/Plant-$stamp-$pass.xcresult")
  xcodebuild test-without-building -project PlantDiseases.xcodeproj -scheme PlantDiseases \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -retry-tests-on-failure -test-iterations 2 "$@" \
    -derivedDataPath DerivedData -resultBundlePath "artifacts/Plant-$stamp-$pass.xcresult" \
    2>&1 | tee "artifacts/xcodebuild-$stamp-$pass.log"
}
# The whole simulator can go down under a test. Where several simulator systems are
# installed, the unused ones are unmounted about ten minutes after the first simulator
# call, and the simulator's host process (SimLaunchHost) has crashed doing that, which
# shuts the booted phone down and kills the app and the test runner with it.
# xcodebuild then fails the test that was running and does not retry it. Only a pass with
# that line in its log is followed by another, at most two more, over the tests it lists
# as failed; a pass that failed on assertions alone ends the run.
lost="Restarting after unexpected exit, crash, or test timeout"
only=()
for pass in first second third; do
  status=0
  run_tests "$pass" ${only[@]+"${only[@]}"} || status=$?
  log="artifacts/xcodebuild-$stamp-$pass.log"
  if [ "$status" -eq 0 ] || [ "$pass" = third ] || ! grep -q "$lost" "$log"; then break; fi
  only=()
  while IFS= read -r name; do
    only+=("-only-testing:PlantUITests/$name")
  done < <(awk '/^\t[A-Za-z0-9_]+\.test[A-Za-z0-9_]+\(\)$/ {
    sub(/^\t/, ""); sub(/\(\)$/, ""); sub(/\./, "/"); print }' "$log")
  echo "The test runner was lost during the $pass pass. Running again: ${only[*]:-every test}"
done
# The screenshots are worth the most when a test failed, so they are exported either way.
for bundle in "${bundles[@]}"; do
  xcrun xcresulttool export attachments --path "$bundle" \
    --output-path "${bundle%.xcresult}-screens" || true
done
exit "$status"
