#!/usr/bin/env bash
# Make a Flutter Linux bundle use the host C runtime.
#
# Flutter's CMake copy step brings glibc/libgcc copies from the build host into
# bundle/lib and leaves versioned symlinks to system libraries dangling. When
# the runner has a newer glibc than the build host, the bundled libc shadows
# the system one and system libraries fail with GLIBC_2.4x not found. Remove
# those core libraries and dangling links so the loader uses the host copies.
sanitize_linux_bundle() {
  local lib_dir="${1:?need a bundle or lib directory}"
  [[ -d "$lib_dir" ]] || return 0
  if [[ "$(basename "$lib_dir")" != lib && -d "$lib_dir/lib" ]]; then
    lib_dir="$lib_dir/lib"
  fi

  local core
  for core in libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 \
              ld-linux-x86-64.so.2 libgcc_s.so.1 libstdc++.so.6; do
    rm -f "$lib_dir/$core"
  done

  # Dangling links would otherwise hide system libraries that match the
  # runner's libc. Real symlinks (for example dbusmenu) are kept.
  find "$lib_dir" -maxdepth 1 -xtype l -delete 2>/dev/null || true
}

# Flutter copies system libraries into bundle/lib only when CMake happens to
# install them. libkeybinder is linked by tray_manager on Linux but is not
# copied, and Flatpak's runtime does not provide it. Vendor the real file so
# both AppImage and Flatpak work without depending on the host library path.
ensure_linux_bundle_libs() {
  local lib_dir="${1:?need a bundle or lib directory}"
  [[ -d "$lib_dir" ]] || return 0
  if [[ "$(basename "$lib_dir")" != lib && -d "$lib_dir/lib" ]]; then
    lib_dir="$lib_dir/lib"
  fi

  local machine triple
  machine="$(uname -m)"
  case "$machine" in
    x86_64)  triple="x86_64-linux-gnu" ;;
    aarch64) triple="aarch64-linux-gnu" ;;
    *)       triple="" ;;
  esac

  local name candidate
  for name in libkeybinder-3.0.so.0; do
    [[ -e "$lib_dir/$name" || -L "$lib_dir/$name" ]] && continue
    for candidate in \
      "/usr/lib/$triple/$name" \
      "/usr/lib/$name" \
      "/lib/$triple/$name" \
      "/lib/$name"; do
      if [[ -e "$candidate" ]]; then
        cp -L "$candidate" "$lib_dir/$name"
        break
      fi
    done
  done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  [[ $# -eq 1 ]] || { echo "usage: $0 BUNDLE_OR_LIB_DIR" >&2; exit 1; }
  sanitize_linux_bundle "$1"
fi
