#!/bin/bash

# Build and install the app locally, or package it on request.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Rabbit"
CONFIGURATION="Release"
ARCH=""
EXPECTED_VERSION=""
CHECK_VERSION=true
VERBOSE=false
MODE=install
INSTALL_DIR=""
OUTPUT_DIR=""
LOCAL_PACKAGE=true
BYPASS_NOTARY=true
GENERATE_DS_STORE=false

usage() {
    cat <<EOF
Usage: $0 [options]
Build and install Rabbit in /Applications, then launch the new app.

  --universal          Build for both Intel and Apple Silicon
  --intel-only         Build for Intel
  --arm-only           Build for Apple Silicon
  --dmg                Package an unsigned DMG in build/installers/
  --separate           Package separate Intel and Apple Silicon DMGs
  --version <version>  Require VERSION to match this value
  --no-check           Skip the version consistency check
  --verbose            Show full build output
  --output-dir <path>  Write packages to a different directory
  --install            Build, install, and launch the app (default)
  --no-install         Build the app bundle only
  --install-dir <path> Install to another directory (default: /Applications)
  --signed             Sign and notarize the DMG (universal by default)
  --bypass-notary      Sign the DMG without notarizing it
  --generate-ds-store  Regenerate the installer window layout asset
  --help               Show this help
EOF
}

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --universal) ARCH="x86_64 arm64"; shift ;;
        --intel-only) ARCH="x86_64"; shift ;;
        --arm-only) ARCH="arm64"; shift ;;
        --separate) ARCH=separate; shift ;;
        --version|--install-dir|--output-dir)
            [ "$#" -ge 2 ] && [ -n "$2" ] && [[ "$2" != --* ]] || fail "$1 requires a value"
            case "$1" in
                --version) EXPECTED_VERSION="$2" ;;
                --install-dir) INSTALL_DIR="$2" ;;
                --output-dir) OUTPUT_DIR="$2" ;;
            esac
            shift 2
            ;;
        --no-check) CHECK_VERSION=false; shift ;;
        --verbose) VERBOSE=true; shift ;;
        --dmg) MODE=package; shift ;;
        --install) MODE=install; shift ;;
        --no-install) MODE=app; shift ;;
        --signed) LOCAL_PACKAGE=false; BYPASS_NOTARY=false; shift ;;
        --bypass-notary) LOCAL_PACKAGE=false; BYPASS_NOTARY=true; shift ;;
        --generate-ds-store) GENERATE_DS_STORE=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) fail "Unknown option: $1 (see --help)" ;;
    esac
done

if [ "$MODE" != package ]; then
    [ -z "$OUTPUT_DIR" ] && [ "$LOCAL_PACKAGE" = true ] &&
        [ "$GENERATE_DS_STORE" = false ] && [ "$ARCH" != separate ] ||
        fail "DMG options require --dmg"
fi
if [ "$GENERATE_DS_STORE" = true ] && [ "$LOCAL_PACKAGE" = false ]; then
    fail "--generate-ds-store requires unsigned packaging"
fi

cd "$PROJECT_ROOT"

command -v python3 >/dev/null 2>&1 || fail "Missing required tool: python3"
if [ "$CHECK_VERSION" = true ]; then ./scripts/version.py check; fi
VERSION="$(./scripts/version.py get)"
[ -z "$EXPECTED_VERSION" ] || [ "$EXPECTED_VERSION" = "$VERSION" ] || fail "--version must match VERSION ($VERSION)"

if [ -z "$ARCH" ]; then
    if [ "$LOCAL_PACKAGE" = false ]; then ARCH="x86_64 arm64"; else ARCH="$(uname -m)"; fi
fi
case "$ARCH" in
    arm64) SUFFIX=AppleSilicon; DISPLAY_NAME="Apple Silicon" ;;
    x86_64) SUFFIX=Intel; DISPLAY_NAME=Intel ;;
    "x86_64 arm64") SUFFIX=Universal; DISPLAY_NAME=Universal ;;
    separate) ;;
    *) fail "Unsupported architecture: $ARCH" ;;
esac

if [ "$MODE" = package ]; then
    OUTPUT_DIR="${OUTPUT_DIR:-$PROJECT_ROOT/build/installers}"
    source "$PROJECT_ROOT/scripts/installer.sh"
    package_installer
    exit
fi

required_tools=(xcodebuild ditto)
if [ "$MODE" = install ]; then required_tools+=(pgrep osascript xattr open); fi
for tool in "${required_tools[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || fail "Missing required tool: $tool"
done

BUILD_DIR="$PROJECT_ROOT/build/local-$SUFFIX"
DERIVED_DATA="$BUILD_DIR/DerivedData"
BUILT_APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME.app"
PACKAGED_APP="$BUILD_DIR/$APP_NAME.app"
mkdir -p "$BUILD_DIR"

build_args=(
    build
    -project "$PROJECT_ROOT/Rabbit.xcodeproj"
    -scheme "$APP_NAME"
    -configuration "$CONFIGURATION"
    -destination "generic/platform=macOS"
    -derivedDataPath "$DERIVED_DATA"
    "MARKETING_VERSION=$VERSION"
    "CLANG_CXX_LANGUAGE_STANDARD=gnu++20"
    'OTHER_CPLUSPLUSFLAGS=$(inherited) -D_LIBCPP_ENABLE_EXPERIMENTAL'
    "ARCHS=$ARCH"
    ONLY_ACTIVE_ARCH=NO
    CODE_SIGNING_ALLOWED=YES
    CODE_SIGNING_REQUIRED=YES
    CODE_SIGN_STYLE=Manual
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
    CODE_SIGN_IDENTITY=-
    DEVELOPMENT_TEAM=
    # Ad-hoc signatures have no Team ID to match the embedded audio frameworks.
    RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION=YES
)
if [ "$VERBOSE" = false ]; then build_args+=(-quiet); fi

printf 'Building %s %s (%s)…\n' "$APP_NAME" "$VERSION" "$SUFFIX"
xcodebuild "${build_args[@]}" 2>&1 | tee "$BUILD_DIR/build.log"
[ -x "$BUILT_APP/Contents/MacOS/$APP_NAME" ] || fail "Build did not produce a runnable app: $BUILT_APP"
rm -rf "$PACKAGED_APP"
ditto "$BUILT_APP" "$PACKAGED_APP"
printf 'App built: %s\n' "$PACKAGED_APP"

if [ "$MODE" = app ]; then exit 0; fi

INSTALL_DIR="${INSTALL_DIR:-/Applications}"
USE_SUDO=false
if [ ! -w "$INSTALL_DIR" ]; then
    # New custom directories can be created without sudo when their parent is writable.
    if [ ! -d "$INSTALL_DIR" ] && [ -w "$(dirname "$INSTALL_DIR")" ]; then
        mkdir -p "$INSTALL_DIR"
    else
        printf 'Administrator permission is needed to install in %s.\n' "$INSTALL_DIR"
        sudo -v
        USE_SUDO=true
        sudo mkdir -p "$INSTALL_DIR"
    fi
fi
INSTALL_DIR="$(cd "$INSTALL_DIR" && pwd)"
TARGET_APP="$INSTALL_DIR/$APP_NAME.app"
[ ! -L "$TARGET_APP" ] || fail "Refusing to replace a symlink: $TARGET_APP"
[ ! -e "$TARGET_APP" ] || [ -d "$TARGET_APP" ] || fail "Install destination is not an app directory: $TARGET_APP"
if [ -d "$TARGET_APP" ] && [ ! -w "$TARGET_APP" ] && [ "$USE_SUDO" = false ]; then
    printf 'Administrator permission is needed to replace %s.\n' "$TARGET_APP"
    sudo -v
    USE_SUDO=true
fi

install_command() {
    if [ "$USE_SUDO" = true ]; then sudo "$@"; else "$@"; fi
}
STAGE_DIR="$(install_command mktemp -d "$INSTALL_DIR/.Rabbit-install.XXXXXX")"
REPLACE_PENDING=false
cleanup_install() {
    local status=$?
    if [ "$REPLACE_PENDING" = true ] && [ -e "$TARGET_APP" ]; then
        if ! install_command mv "$TARGET_APP" "$STAGE_DIR/failed.app"; then
            printf 'Could not roll back the new app. Recovery files are in %s\n' "$STAGE_DIR" >&2
            return 1
        fi
    fi
    if [ -d "$STAGE_DIR/previous.app" ] && [ ! -e "$TARGET_APP" ]; then
        if ! install_command mv "$STAGE_DIR/previous.app" "$TARGET_APP"; then
            printf 'Could not restore the previous app; it is preserved at %s/previous.app\n' "$STAGE_DIR" >&2
            return 1
        fi
    fi
    install_command rm -rf "$STAGE_DIR"
    return "$status"
}
trap cleanup_install EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Copy completely before moving the old bundle, so failed copies leave it intact.
install_command ditto "$PACKAGED_APP" "$STAGE_DIR/$APP_NAME.app"
# ditto preserves the bundle's timestamp even when Xcode changes its icon.
# Give macOS a fresh modification date when it discovers the replacement.
install_command touch "$STAGE_DIR/$APP_NAME.app"

# Request a normal quit so playback state and database changes are saved.
# Never replace the bundle if the app refuses to quit or is still shutting down.
if pgrep -x "$APP_NAME" >/dev/null; then
    printf 'Quitting %s…\n' "$APP_NAME"
    # Match the install path too when upgrading a Rabbit build with a different bundle ID.
    osascript -l JavaScript -e '
        ObjC.import("AppKit")
        function run([target]) {
            for (const app of $.NSWorkspace.sharedWorkspace.runningApplications.js) {
                if (ObjC.unwrap(app.bundleIdentifier) === "iuxt.Rabbit" || ObjC.unwrap(app.bundleURL.path) === target) {
                    app.terminate
                }
            }
        }
    ' "$TARGET_APP" || fail "Could not quit $APP_NAME; the installed app has not been replaced"
    remaining_seconds=30
    while pgrep -x "$APP_NAME" >/dev/null; do
        [ "$remaining_seconds" -gt 0 ] || fail "$APP_NAME is still running; the installed app has not been replaced"
        sleep 1
        remaining_seconds=$((remaining_seconds - 1))
    done
fi

if [ -d "$TARGET_APP" ]; then
    install_command mv "$TARGET_APP" "$STAGE_DIR/previous.app"
fi
REPLACE_PENDING=true
install_command mv "$STAGE_DIR/$APP_NAME.app" "$TARGET_APP"
install_command xattr -rsd com.apple.quarantine "$TARGET_APP" ||
    fail "Could not remove the quarantine attribute from $TARGET_APP"
REPLACE_PENDING=false
printf 'Installed: %s\n' "$TARGET_APP"
open "$TARGET_APP" || fail "App installed, but could not launch $TARGET_APP"
printf 'Started: %s\n' "$TARGET_APP"
