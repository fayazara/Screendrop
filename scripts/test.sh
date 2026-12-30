#!/bin/zsh
# Builds and runs the tests. From anywhere, with Xcode open or not:
#
#   scripts/test.sh                          everything
#   scripts/test.sh CropTests AgentToolTests  only these suites
#
# The app under test starts with no windows and a home folder of its own (TestHost.swift). It is
# signed to run on this Mac only, so no certificate is needed, and optimised: the tests that compare
# pixels take five times as long otherwise.
set -o pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# A build folder of its own: Xcode's can report success without compiling a change.
build="${SCREENDROP_TEST_BUILD:-$HOME/Library/Caches/Screendrop Tests}"
mkdir -p "$build"
only=()
for suite in "$@"; do only+=("-only-testing:ScreendropTests/$suite"); done

xcodebuild test -project Screendrop.xcodeproj -scheme "Screendrop Dev" -destination "platform=macOS" \
  -derivedDataPath "$build" "${only[@]}" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO \
  SWIFT_OPTIMIZATION_LEVEL=-O ENABLE_TESTABILITY=YES COMPILER_INDEX_STORE_ENABLE=NO > "$build/test.log" 2>&1
result=$?
# Swift Testing marks its lines with SF Symbols, so match the words after them.
grep -E "error:|recorded an issue|recorded a known issue|Test run with|TEST (SUCCEEDED|FAILED)" "$build/test.log" | grep -vE "^[0-9]{4}-" | awk '!seen[$0]++'
echo "Full log: $build/test.log"
exit $result
