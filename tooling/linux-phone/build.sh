#!/bin/bash
# Run on an ARM64 Linux host with Flutter 3.47.7, GTK3, libpulse, libsecret, GStreamer appsink and video,
# Ayatana AppIndicator, SQLite, Clang, CMake, Ninja, Node and npm.
set -eu
cd "$(dirname "$0")/../.."
test "$(uname -sm)" = "Linux aarch64"
export DSH_LINUX_PHONE=1
out="${1:-$PWD/dist/phone-arm64}"
mkdir -p "$out"
out="$(realpath "$out")"
if [ -e "$out/dsh_go" ]; then
    echo "Use a new staging directory for each build" >&2
    exit 1
fi
(
    cd app
    original=$(mktemp)
    cp pubspec.lock "$original"
    trap 'cp "$original" pubspec.lock; rm -f -- "$original"' EXIT
    cp ../tooling/linux-phone/pubspec.lock pubspec.lock
    export PUB_HOSTED_URL=https://pub.flutter-io.cn
    flutter pub get --enforce-lockfile
    flutter build linux --release --no-pub --target-platform=linux-arm64 \
        --dart-define=DSH_LINUX_PHONE=true --dart-define=DSH_APP_VERSION=2.3.3+3
)
cp -a app/build/linux/arm64/release/bundle/. "$out/"
install -m755 tooling/linux-phone/dsh-go-phone.sh "$out/"
install -m644 tooling/linux-phone/take_photo.py tooling/linux-phone/notify.py "$out/data/"
mkdir -p "$out/engine"
cp tooling/linux-phone/package{,-lock}.json "$out/engine/"
(
    cd "$out/engine"
    npm ci --no-audit --no-fund
    export PATH="$PWD/node_modules/node-linux-arm64/bin:$PATH"
    node_modules/.bin/dsh --version
)
install -m755 tooling/linux-phone/install.sh "$out/"
cp LICENSE THIRD_PARTY_NOTICES.md "$out/"
echo "Ready: $out"
