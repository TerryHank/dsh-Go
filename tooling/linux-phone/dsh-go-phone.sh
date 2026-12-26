#!/bin/sh
set -eu
umask 077
base=$(dirname "$(readlink -f "$0")")
# Keep Go's engine, agent host and desktop preferences separate from other DSH clients.
export DSH_GO_DESKTOP_HOME="$HOME"
export HOME="${XDG_DATA_HOME:-$HOME/.local/share}/dsh-go-k30"
export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share" XDG_CACHE_HOME="$HOME/.cache"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$HOME/Documents"
export DSH_BUNDLED_NODE="$base/engine/node_modules/node-linux-arm64/bin/node"
export PATH="$base/engine/node_modules/node-linux-arm64/bin:$base/engine/node_modules/.bin:$PATH"
cd "$HOME/Documents"
exec "$base/dsh_go" "$@"
