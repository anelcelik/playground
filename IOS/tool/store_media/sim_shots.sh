#!/bin/bash
# Takes the iOS Simulator screenshots that integration_test/store_nearby_test.dart
# asks for (used by .github/workflows/store-shots.yml). The test writes
# Documents/shot-request (a name) into the app's container; this takes the
# screenshot and answers with Documents/shot-done-<name>.
#   sim_shots.sh <simulator udid> <bundle id> <output folder>
udid=$1 bundle=$2 out=$3
mkdir -p "$out"
while true; do
  c=$(xcrun simctl get_app_container "$udid" "$bundle" data 2>/dev/null)
  if [ -n "$c" ] && [ -f "$c/Documents/shot-request" ]; then
    name=$(tr -cd 'A-Za-z0-9_-' < "$c/Documents/shot-request")
    rm -f "$c/Documents/shot-request"
    if xcrun simctl io "$udid" screenshot "$out/$name.png" >/dev/null 2>&1; then
      echo "[sim_shots] $out/$name.png"
    else
      echo "[sim_shots] screenshot $name FAILED"
    fi
    touch "$c/Documents/shot-done-$name"
  fi
  sleep 0.5
done
