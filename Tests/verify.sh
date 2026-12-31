#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p build.noindex
NATIVE=$(uname -m)
TEST_ARCHS=${TEST_ARCHS:-${TEST_ARCH:-$NATIVE}}
run_bin() {
  if [ "$ARCH" != "$NATIVE" ]; then
    arch -"$ARCH" "$1"
  else
    "$1"
  fi
}
for ARCH in $TEST_ARCHS; do
  if [ "$ARCH" != "$NATIVE" ]; then
    arch -"$ARCH" /usr/bin/true 2>/dev/null || { echo "Cannot execute $ARCH tests on $NATIVE (Rosetta required)." >&2; exit 1; }
  fi
  if [ ! -f "build.noindex/DSP-$ARCH.o" ] || [ "Sources/DSP/DSP.cpp" -nt "build.noindex/DSP-$ARCH.o" ] || [ "Sources/DSP/DSP.h" -nt "build.noindex/DSP-$ARCH.o" ]; then
    clang++ -arch "$ARCH" -std=c++20 -O2 -mmacosx-version-min=14.2 -c Sources/DSP/DSP.cpp -o "build.noindex/DSP-$ARCH.o"
  fi
  if [ ! -f "build.noindex/AudioBridge-$ARCH.o" ] || [ "Sources/Audio/AudioBridge.mm" -nt "build.noindex/AudioBridge-$ARCH.o" ] || [ "Sources/Audio/AudioBridge.h" -nt "build.noindex/AudioBridge-$ARCH.o" ]; then
    clang++ -arch "$ARCH" -std=c++20 -O2 -fobjc-arc -mmacosx-version-min=14.2 -c Sources/Audio/AudioBridge.mm -o "build.noindex/AudioBridge-$ARCH.o"
  fi
  echo "==> Running tests for $ARCH"
  clang++ -arch "$ARCH" -std=c++17 -O2 -mmacosx-version-min=14.2 Sources/DSP/DSP.cpp Tests/DSP/DSPTests.cpp -o "build.noindex/dsp-tests-$ARCH"
  run_bin "build.noindex/dsp-tests-$ARCH"
  clang++ -arch "$ARCH" -std=c++17 -O2 -mmacosx-version-min=14.2 Tests/DSP/StabilityTests.cpp -o "build.noindex/stability-tests-$ARCH"
  run_bin "build.noindex/stability-tests-$ARCH"
  xcrun swiftc -swift-version 5 -target "$ARCH-apple-macosx14.2" Sources/App/APO.swift Tests/DSP/APOTests.swift -o "build.noindex/apo-tests-$ARCH"
  run_bin "build.noindex/apo-tests-$ARCH"
  xcrun swiftc -swift-version 5 -target "$ARCH-apple-macosx14.2" -import-objc-header Sources/Audio/AudioBridge.h \
    Sources/App/Models.swift Sources/App/APO.swift Sources/App/EQState.swift Sources/App/EQDisplayCache.swift \
    Sources/App/GraphInteraction.swift Sources/App/Verification.swift Sources/App/Settings.swift \
    Sources/App/SetupGuide.swift Sources/App/BrandMark.swift Tests/App/ModelTests.swift \
    "build.noindex/DSP-$ARCH.o" "build.noindex/AudioBridge-$ARCH.o" \
    -Xlinker -lc++ -framework SwiftUI -framework AppKit -framework CoreAudio -framework Foundation -framework ServiceManagement \
    -o "build.noindex/model-tests-$ARCH"
  run_bin "build.noindex/model-tests-$ARCH"
done
codesign --verify --deep --strict build.noindex/DeviceEQ.app
echo "DSP, stability, parser and bundle checks passed ($TEST_ARCHS). No live audio or permission requests."
