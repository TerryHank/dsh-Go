#!/bin/bash
# Use a separate QA application ID and isolated HOME, never a real session.
# The primary instance logs inbox dispatches when DSH_GO_FRAME_REPORT=1.
set -euo pipefail
runner=${1:?path to QA launcher}
log=${2:?QA log path}
root=$(mktemp -d)
trap 'rm -f -- "$root/one.txt" "$root/two.txt"; rmdir "$root"' EXIT
printf 'first local draft\n' >"$root/one.txt"
printf 'second local draft\n' >"$root/two.txt"
expected=$(sha256sum "$root/one.txt" "$root/two.txt")
events() { grep -c "^DSH_INBOX $1" "$log" || true; }
dispatch() {
  local type=$1
  shift
  local before
  before=$(events "$type")
  "$runner" "$@"
  for ((n=0;n<100;n++)); do
    if (( $(events "$type") > before )); then return; fi
    sleep .1
  done
  echo "No $type delivery" >&2
  return 1
}
dispatch link --open dshgo://open/performance
sleep 2
dispatch entry --new-chat
sleep 2
dispatch share --open "$root/one.txt" "$root/two.txt"
sleep 5
actual=$(sha256sum "$root/one.txt" "$root/two.txt")
test "$expected" = "$actual"
echo "INBOX_OK link, new chat, file batch, both originals unchanged"
