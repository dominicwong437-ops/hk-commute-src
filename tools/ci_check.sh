#!/usr/bin/env bash
set -euo pipefail

echo "=== Step 1: flutter pub get ==="
flutter pub get

echo "=== Step 2: flutter analyze --no-fatal-infos ==="
flutter analyze --no-fatal-infos

echo "=== Step 3: flutter test ==="
flutter test
