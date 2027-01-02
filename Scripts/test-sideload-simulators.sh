#!/usr/bin/env bash
# End-to-end simulator sideload tests for UniversalSigningKit and Zsign.
#
# For each platform (iOS, watchOS, tvOS, visionOS):
#   1. Copy the simulator build of the matching ReferenceApps test app.
#   2. Run `usk-zsign sign <platform> <copy>` which preflights the platform
#      slice, re-signs the bundle in place with Zsign (ad-hoc) and then installs
#      and launches it on the booted simulator with `xcrun simctl`.
#   3. Take a screenshot of the launched app and record the result.
#
# Requirements: Xcode with all four simulator runtimes, the ReferenceApps build
# in /tmp/refapps_dd (or set REFAPPS_PRODUCTS), and the usk-zsign CLI.
# Usage: Scripts/test-sideload-simulators.sh [ios watchos tvos visionos]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="${ROOT}/UniversalSigningKit"
CLI="${PKG}/.build/debug/usk-zsign"
PRODUCTS="${REFAPPS_PRODUCTS:-/tmp/refapps_dd/Build/Products}"
WORK="/tmp/usk_sideload_work"
RESULTS="/tmp/usk_sideload_results.log"

IOS_UDID="${IOS_SIM_UDID:-7B661065-89D7-4061-9D3D-013389BC07BF}"
TV_UDID="${TV_SIM_UDID:-F4518247-495C-4E51-BC35-EF87EF02B8AD}"
WATCH_UDID="${WATCH_SIM_UDID:-4AB11867-E24F-4E74-B51C-20835EF51DBE}"
VISION_UDID="${VISION_SIM_UDID:-FA497282-C51B-4DC6-B0B6-05C0E4E904ED}"

if [ "${SKIP_CLI_BUILD:-0}" != "1" ]; then
  echo "== Build usk-zsign CLI =="
  swift build --package-path "$PKG" --product usk-zsign > /tmp/usk_cli_build.log 2>&1 \
    || { echo "CLI build failed. See /tmp/usk_cli_build.log"; tail -20 /tmp/usk_cli_build.log; exit 1; }
fi
[ -x "$CLI" ] || { echo "usk-zsign not found at $CLI"; exit 1; }
command -v xcrun >/dev/null || { echo "xcrun not found"; exit 1; }

mkdir -p "$WORK"
: > "$RESULTS"

# platform|app relative to products|simulator udid|bundle id
ENTRIES=(
  "ios|Debug-iphonesimulator/USKTestIOS.app|${IOS_UDID}|com.wsfteam.portal.usktest.ios"
  "watchos|Debug-watchsimulator/USKTestWatch.app|${WATCH_UDID}|com.wsfteam.portal.usktest.watch"
  "tvos|Debug-appletvsimulator/USKTestTV.app|${TV_UDID}|com.wsfteam.portal.usktest.tvos"
  "visionos|Debug-xrsimulator/USKTestVision.app|${VISION_UDID}|com.wsfteam.portal.usktest.vision"
)

WANTED=("$@")
overall=0

for entry in "${ENTRIES[@]}"; do
  IFS='|' read -r platform app_rel udid bundle_id <<< "${entry}"
  if [ "${#WANTED[@]}" -gt 0 ]; then
    match=0
    for w in "${WANTED[@]}"; do [ "$w" = "$platform" ] && match=1; done
    [ "$match" -eq 0 ] && continue
  fi

  echo "===== ${platform} =====" | tee -a "$RESULTS"
  src="${PRODUCTS}/${app_rel}"
  if [ ! -d "$src" ]; then
    echo "FAIL ${platform}: reference app missing at ${src}" | tee -a "$RESULTS"
    overall=1
    continue
  fi

  dest_dir="${WORK}/${platform}"
  rm -rf "$dest_dir"
  mkdir -p "$dest_dir"
  app_copy="${dest_dir}/$(basename "$src")"
  cp -R "$src" "$app_copy"

  # Boot the simulator before the CLI install step.
  xcrun simctl shutdown "${IOS_UDID}" 2>/dev/null || true
  xcrun simctl shutdown "${TV_UDID}" 2>/dev/null || true
  xcrun simctl shutdown "${WATCH_UDID}" 2>/dev/null || true
  xcrun simctl shutdown "${VISION_UDID}" 2>/dev/null || true
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || true

  set +e
  "$CLI" sign "$platform" "$app_copy" --simulator "$udid" > "${dest_dir}/sign.log" 2>&1
  status=$?
  set -e
  cat "${dest_dir}/sign.log" | tee -a "$RESULTS"

  sleep 3
  shot="/tmp/usk_sideload_${platform}.png"
  xcrun simctl io "$udid" screenshot "$shot" >/dev/null 2>&1 || true
  if [ "$status" -ne 0 ]; then
    echo "FAIL ${platform}: usk-zsign exited with ${status}" | tee -a "$RESULTS"
    overall=1
    xcrun simctl shutdown "$udid" 2>/dev/null || true
    continue
  fi
  if grep -q "installed=true launched=true" "${dest_dir}/sign.log"; then
    echo "PASS ${platform}: Zsign-signed simulator bundle installed and launched on ${udid} (screenshot ${shot})" | tee -a "$RESULTS"
  else
    echo "FAIL ${platform}: install or launch was not confirmed" | tee -a "$RESULTS"
    overall=1
  fi
  xcrun simctl terminate "$udid" "$bundle_id" 2>/dev/null || true
  xcrun simctl shutdown "$udid" 2>/dev/null || true
done

echo "===== summary ====="
cat "$RESULTS" | grep -E "^(PASS|FAIL|=====)" || true
exit "$overall"
