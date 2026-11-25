#!/bin/sh
# Builds the Acme Bank demo (`make demo`): generates the project, then `xcodebuild
# build-for-testing` for the simulator, so the app and both test bundles compile. CI runs it in the
# demo workflow, outside `make check`, so an SDK change that breaks the demo is caught without
# slowing every build. Does not run the UI tests: those need a booted simulator.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
LOG="${TMPDIR:-/tmp}/acme-bank-demo-build.$$.log"
trap 'rm -f "$LOG"' EXIT

sh "$ROOT/Scripts/demo-project.sh" >/dev/null
if ! xcodebuild -version > "$LOG" 2>&1; then
    echo "build-demo: FAILED — xcodebuild is not usable (check xcode-select)" >&2
    cat "$LOG" >&2
    exit 1
fi
if ! xcodebuild -project "$ROOT/Demo/AcmeBank/AcmeBank.xcodeproj" -scheme AcmeBank \
        -destination 'generic/platform=iOS Simulator' -derivedDataPath "$ROOT/.build/demo-derived" \
        -skipPackagePluginValidation build-for-testing > "$LOG" 2>&1; then
    echo "build-demo: FAILED" >&2
    # In CI, the whole log; locally, the errors.
    if [ -n "${CI:-}" ]; then cat "$LOG" >&2; else grep -E "error:|\*\* BUILD FAILED" "$LOG" | head -20 >&2; fi
    exit 1
fi
echo "build-demo: ok (AcmeBank + tests build for the simulator)"
