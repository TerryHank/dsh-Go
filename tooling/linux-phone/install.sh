#!/bin/bash
# Install a prepared bundle as the desktop user. Never replace an existing version.
set -eu
src=$(dirname "$(realpath "$0")")
root="$HOME/.local/opt/dsh-go-phone"
version=2.3.3-k30.3
dst="$root/$version"
desktop="$HOME/.local/share/applications/io.github.ccch1mneyyy.dsh_go.desktop"
test "$(uname -sm)" = "Linux aarch64"
test "$(id -u)" -ne 0
test -x "$src/dsh_go" && test -x "$src/engine/node_modules/.bin/dsh" || exit 1
mkdir -p "$root" "$(dirname "$desktop")"
if [[ -e "$dst" || -L "$dst" || -e "$desktop" || -L "$desktop" ]]; then
    echo "Existing version or launcher found, left unchanged" >&2
    exit 1
fi
if ldd "$src/dsh_go" | grep -q 'not found'; then
    ldd "$src/dsh_go" >&2
    exit 1
fi
mkdir "$dst"
cp -a "$src/." "$dst/"
cat >"$desktop" <<EOF
[Desktop Entry]
Name=DSH Go
Name[zh_CN]=DSH Go 手机版
Comment=Personal Linux ARM64 mobile build
Exec="$dst/dsh-go-phone.sh" --open %U
MimeType=x-scheme-handler/dshgo;text/plain;image/png;image/jpeg;application/pdf;
Actions=NewChat;Settings;
Icon=$dst/data/flutter_assets/desktop/app_icon.png
Terminal=false
Type=Application
Categories=Development;
StartupNotify=true
X-Purism-FormFactor=Mobile;Workstation;

[Desktop Action NewChat]
Name=New chat
Name[zh_CN]=新建对话
Exec="$dst/dsh-go-phone.sh" --new-chat

[Desktop Action Settings]
Name=Performance
Name[zh_CN]=性能与刷新率
Exec="$dst/dsh-go-phone.sh" --open dshgo://open/performance
EOF
desktop-file-validate "$desktop"
update-desktop-database "$(dirname "$desktop")"
printf 'Installed %s\n' "$dst"
