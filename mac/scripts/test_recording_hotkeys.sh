#!/bin/bash
# Author: Zeno Ren
# Compile the production macOS hotkey code directly; no microphone or global events.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR=$(mktemp -d /tmp/typcho-hotkey-tests.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc \
    "$ROOT_DIR/VoicePolishCore/Sources/VoicePolishCore/SecretStore.swift" \
    "$ROOT_DIR/VoicePolishCore/Sources/VoicePolishCore/VoicePolishConfig.swift" \
    "$ROOT_DIR/Sources/HotkeyManager.swift" \
    "$ROOT_DIR/Tests/RecordingHotkeyTests.swift" \
    -o "$TEST_DIR/recording-hotkey-tests"
"$TEST_DIR/recording-hotkey-tests"
