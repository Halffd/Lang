#!/usr/bin/env bash
# Regression test for the Linux bundle sanitizer.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/sanitize_bundle.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/lang-sanitize-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/lib"
for core in libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 \
            ld-linux-x86-64.so.2 libgcc_s.so.1 libstdc++.so.6; do
  : > "$tmp/lib/$core"
done
ln -s missing-target.so "$tmp/lib/libglib-2.0.so.0"
: > "$tmp/lib/libdbusmenu-glib.so.4.0.12"
ln -s libdbusmenu-glib.so.4.0.12 "$tmp/lib/libdbusmenu-glib.so.4"

sanitize_linux_bundle "$tmp"

for core in libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 \
            ld-linux-x86-64.so.2 libgcc_s.so.1 libstdc++.so.6; do
  [[ ! -e "$tmp/lib/$core" && ! -L "$tmp/lib/$core" ]] || {
    echo "FAIL: $core was not removed" >&2
    exit 1
  }
done
[[ ! -L "$tmp/lib/libglib-2.0.so.0" ]] || {
  echo "FAIL: dangling symlink was not removed" >&2
  exit 1
}
[[ -L "$tmp/lib/libdbusmenu-glib.so.4" && -e "$tmp/lib/libdbusmenu-glib.so.4" ]] || {
  echo "FAIL: valid symlink was removed" >&2
  exit 1
}

echo "bundle sanitizer test passed"
