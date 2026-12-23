#!/bin/sh
# Generates Demo/AcmeBank/AcmeBank.xcodeproj from Demo/AcmeBank/project.yml.
#
# The project is gitignored; project.yml is the artifact. XcodeGen is fetched as a release binary
# into .build/tools, so building the demo needs no package manager. Pinned to one version and
# checksum so two machines generate the same project.
#
#   Scripts/demo-project.sh            # generate (fetching xcodegen on first run)
#   Scripts/demo-project.sh --check    # exit 1 if project.yml is malformed, without writing
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEMO="$ROOT/Demo/AcmeBank"
TOOLS="$ROOT/.build/tools"
XCODEGEN_VERSION="2.46.0"
XCODEGEN_URL="https://github.com/yonaskolb/XcodeGen/releases/download/${XCODEGEN_VERSION}/xcodegen.zip"
# sha256 of the 2.46.0 release zip. Change together with the version.
XCODEGEN_SHA256="4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806"

xcodegen_bin() {
    # Always the pinned copy, even when another xcodegen is on PATH: the point of the pin is that
    # two machines generate the same project. One directory per version, so a bumped pin never
    # reuses an older download.
    dir="$TOOLS/xcodegen-$XCODEGEN_VERSION"
    local_bin="$dir/xcodegen/bin/xcodegen"
    if [ ! -x "$local_bin" ]; then
        mkdir -p "$dir"
        echo "demo-project: fetching XcodeGen $XCODEGEN_VERSION into $dir" >&2
        curl -sSL --fail --max-time 120 -o "$dir/xcodegen.zip" "$XCODEGEN_URL"
        actual=$(shasum -a 256 "$dir/xcodegen.zip" | cut -d' ' -f1)
        if [ "$actual" != "$XCODEGEN_SHA256" ]; then
            echo "demo-project: XcodeGen download checksum mismatch ($actual); refusing to run it" >&2
            rm -f "$dir/xcodegen.zip"
            exit 1
        fi
        (cd "$dir" && unzip -qo xcodegen.zip && rm -f xcodegen.zip)
    fi
    echo "$local_bin"
}

# The signing team for device builds, which you choose: never guessed, because the first team Xcode
# knows may be your employer's. Empty still builds for the simulator; a device build needs it.
export DEMO_DEVELOPMENT_TEAM="${DEMO_DEVELOPMENT_TEAM:-}"
if [ -z "$DEMO_DEVELOPMENT_TEAM" ]; then
    echo "demo-project: no DEMO_DEVELOPMENT_TEAM; simulator builds only (see Demo/AcmeBank/README.md)" >&2
else
    echo "demo-project: signing with team $DEMO_DEVELOPMENT_TEAM" >&2
fi

# The bundle identifiers' prefix. A bundle ID belongs to the first Apple team that registers it, so
# for a device build set your own, e.g. com.yourname.acmebank.
export DEMO_BUNDLE_ID_PREFIX="${DEMO_BUNDLE_ID_PREFIX:-com.example.acmebank}"

# Live mode reads Demo/AcmeBank/Resources/LiveConfig.plist (gitignored), which the demo backend's
# `npm run app-config` prints. The generated scheme carries no settings and no credentials.
if [ -f "$DEMO/Resources/LiveConfig.plist" ]; then
    echo "demo-project: Resources/LiveConfig.plist found; the demo can use live mode" >&2
else
    echo "demo-project: no Resources/LiveConfig.plist; the demo starts offline (see Demo/backend/README.md)" >&2
fi

BIN=$(xcodegen_bin)
cd "$DEMO"
case "${1:-}" in
    --check) "$BIN" dump --spec project.yml --type summary >/dev/null && echo "demo-project: project.yml ok" ;;
    "")      "$BIN" generate --spec project.yml --use-cache >/dev/null && echo "demo-project: generated $DEMO/AcmeBank.xcodeproj" ;;
    *)       echo "usage: $0 [--check]" >&2; exit 2 ;;
esac
