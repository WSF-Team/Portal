#!/usr/bin/env bash
# Records the GuidedTutorialKit pairing tutorials from the real platform
# Settings apps on the iOS, watchOS, tvOS and visionOS Simulators.
#
# The drills live in ReferenceApps/UITests/Settings*/ and drive the system
# Settings apps (com.apple.Preferences, com.apple.TVSettings,
# com.apple.NanoSettings). They never show Portal's own UI.
#
# For each tutorial:
#   1. Boot its simulator and run the Settings drill.
#   2. The drill writes /tmp/usk_drill_<platform>_ready once Settings is on
#      screen and then waits for /tmp/usk_drill_<platform>_go.
#   3. Start `xcrun simctl io recordVideo`, create the go file, let the drill
#      tour Settings, then stop the recording.
#   4. Transcode to H.264 MP4, cut trailing dead frames, extract a poster
#      frame from the Settings video (never a Portal guide screen).
#   5. Save the media into assets/<Folder>/ (fetched by the app from the repo)
#      and sync the manifest to the GuidedTutorialKit package resources.
#
# Requirements: Xcode with iOS/watchOS/tvOS/visionOS Simulator runtimes,
# ffmpeg, python3, xcodegen.
# Usage: Scripts/record-tutorials.sh [tutorial-id ...]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RES_DIR="${ROOT}/Portal/Resources/DeviceTutorials"
ASSETS_DIR="${ROOT}/assets"
MANIFEST="${RES_DIR}/Tutorials.json"
WORK="/tmp/usk_pairing_tutorial_work"
FFMPEG="${FFMPEG:-ffmpeg}"
DERIVED="${DERIVED:-/tmp/refapps_dd}"
REFAPP="${ROOT}/ReferenceApps"

IOS_UDID="${IOS_SIM_UDID:-7B661065-89D7-4061-9D3D-013389BC07BF}"
TV_UDID="${TV_SIM_UDID:-F4518247-495C-4E51-BC35-EF87EF02B8AD}"
WATCH_UDID="${WATCH_SIM_UDID:-4AB11867-E24F-4E74-B51C-20835EF51DBE}"
VISION_UDID="${VISION_SIM_UDID:-FA497282-C51B-4DC6-B0B6-05C0E4E904ED}"

for tool in xcrun ffmpeg ffprobe python3 xcodegen; do
  command -v "$tool" >/dev/null || { echo "$tool not found"; exit 1; }
done

mkdir -p "$WORK"
if [ "${SKIP_BUILD:-0}" != "1" ]; then
  echo "== Generate and build ReferenceApps Settings drills =="
  (cd "$REFAPP" && xcodegen generate >/dev/null)
  for pair in "USKSettingsIOS:${IOS_UDID}" "USKSettingsTV:${TV_UDID}" "USKSettingsWatch:${WATCH_UDID}" "USKSettingsVision:${VISION_UDID}"; do
    scheme="${pair%%:*}"; udid="${pair##*:}"
    echo "   building ${scheme}"
    xcodebuild -project "${REFAPP}/ReferenceApps.xcodeproj" -scheme "$scheme" \
      -destination "id=${udid}" -configuration Debug -derivedDataPath "${DERIVED}" \
      CODE_SIGNING_ALLOWED=NO build-for-testing > "${WORK}/build_${scheme}.log" 2>&1 \
      || { echo "Build failed for ${scheme}. See ${WORK}/build_${scheme}.log"; tail -15 "${WORK}/build_${scheme}.log"; exit 1; }
  done
fi

# id|scheme|test|platform marker|simulator udid|folder|file base|poster fraction
ENTRIES=(
  "pair-watch|USKSettingsWatch|SettingsWatchDrill/testSettingsTour|watch|${WATCH_UDID}|Watch|PairAppleWatch|0.08"
  "pair-tv|USKSettingsTV|SettingsTVDrill/testSettingsTour|tv|${TV_UDID}|TV|PairAppleTV|0.55"
  "pair-vision|USKSettingsVision|SettingsVisionDrill/testSettingsTour|vision|${VISION_UDID}|Vision|PairAppleVisionPro|0.55"
  "trust-developer|USKSettingsIOS|SettingsIOSDrill/testSettingsTour|ios|${IOS_UDID}|Installation|TrustDeveloperOnIphone|0.55"
)

WANTED=("$@")

record_one() {
  local id="$1" scheme="$2" test="$3" platform="$4" udid="$5" folder="$6" base="$7" poster_frac="$8"
  local mov="${WORK}/${base}.mov" mp4="${WORK}/${base}.mp4" poster="${WORK}/${base}Poster.png"
  local log="${WORK}/${base}.log" ready="/tmp/usk_drill_${platform}_ready" go="/tmp/usk_drill_${platform}_go"
  rm -f "$mov" "$mp4" "$poster" "$log" "$ready" "$go"

  echo "== Recording ${id} on ${platform} Settings (${scheme}) =="
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || true
  xcrun simctl terminate "$udid" com.apple.Preferences 2>/dev/null || true
  xcrun simctl terminate "$udid" com.apple.TVSettings 2>/dev/null || true
  xcrun simctl terminate "$udid" com.apple.NanoSettings 2>/dev/null || true
  sleep 2

  xcodebuild -project "${REFAPP}/ReferenceApps.xcodeproj" -scheme "$scheme" \
    -destination "id=${udid}" -configuration Debug -derivedDataPath "${DERIVED}" \
    CODE_SIGNING_ALLOWED=NO test-without-building \
    -only-testing:"${scheme}/${test}" > "$log" 2>&1 &
  local test_pid=$!

  local waited=0
  while [ ! -f "$ready" ] && [ "$waited" -lt 180 ]; do
    if ! kill -0 "$test_pid" 2>/dev/null; then break; fi
    sleep 0.5
    waited=$((waited + 1))
  done
  if [ ! -f "$ready" ]; then
    echo "Drill for ${id} did not reach the Settings screen. See ${log}"
    tail -20 "$log" || true
    wait "$test_pid" 2>/dev/null || true
    xcrun simctl shutdown "$udid" 2>/dev/null || true
    return 1
  fi
  sleep 1

  xcrun simctl io "$udid" recordVideo --codec=h264 --force "$mov" > "${WORK}/${base}_record.log" 2>&1 &
  local rec_pid=$!
  sleep 2
  touch "$go"

  local test_status=0
  wait "$test_pid" || test_status=$?

  sleep 1
  kill -INT "$rec_pid" 2>/dev/null || true
  wait "$rec_pid" 2>/dev/null || true
  xcrun simctl shutdown "$udid" 2>/dev/null || true

  if [ "$test_status" -ne 0 ]; then
    echo "XCUITest failed for ${id} (status ${test_status}). See ${log}"
    tail -20 "$log"
    return 1
  fi
  if [ ! -s "$mov" ]; then echo "Recording for ${id} is empty"; return 1; fi

  "$FFMPEG" -y -i "$mov" -c:v libx264 -profile:v main -pix_fmt yuv420p \
    -crf 23 -r 30 -an -movflags +faststart "$mp4" >/dev/null 2>&1

  duration=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$mp4" 2>/dev/null || echo "15")
  seek=$(awk "BEGIN{printf \"%.2f\", ${duration}*${poster_frac}}")
  "$FFMPEG" -y -ss "$seek" -i "$mp4" -frames:v 1 "$poster" >/dev/null 2>&1

  mkdir -p "${ASSETS_DIR}/${folder}"
  cp "$mp4" "${ASSETS_DIR}/${folder}/${base}.mp4"
  cp "$poster" "${ASSETS_DIR}/${folder}/${base}Poster.png"
  echo "   saved ${folder}/${base}.mp4 (${duration}s, $(du -h "$mp4" | cut -f1)) and poster"
}

for entry in "${ENTRIES[@]}"; do
  IFS='|' read -r id scheme test platform udid folder base poster_frac <<< "${entry}"
  if [ "${#WANTED[@]}" -gt 0 ]; then
    match=0
    for w in "${WANTED[@]}"; do [ "${w}" = "${id}" ] && match=1; done
    [ "${match}" -eq 0 ] && continue
  fi
  record_one "$id" "$scheme" "$test" "$platform" "$udid" "$folder" "$base" "$poster_frac"
done

echo "== Update manifest =="
python3 - "$MANIFEST" "$ASSETS_DIR" <<'PY'
import json, os, sys
path = sys.argv[1]
assets_dir = sys.argv[2]
with open(path) as f:
    manifest = json.load(f)
for t in manifest["tutorials"]:
    video = os.path.join(assets_dir, t["videoResourceName"])
    if os.path.exists(video) and os.path.getsize(video) > 0:
        t["demonstrationStatus"] = "recordedFromSimulator"
with open(path, "w") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")
print("updated", path)
PY

cp "${MANIFEST}" "${ROOT}/UniversalSigningKit/Sources/GuidedTutorialKit/Resources/Tutorials.json"

echo "Done. Media is in ${ASSETS_DIR}; commit and push assets/ so the app can fetch it. Run 'xcodegen generate' and rebuild Portal if the manifest changed."
