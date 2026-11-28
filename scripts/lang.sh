#!/usr/bin/env bash
# Unified Lang entry point: build / ci / install / cli / ipc.
#
#   scripts/lang.sh build [linux|apk|windows] [-o DIR] [--release|--debug] [--force]
#   scripts/lang.sh ci [-o DIR] [--skip-tests]
#   scripts/lang.sh install [-o DIR] [--prefix PREFIX] [--force]
#   scripts/lang.sh cli <args...>            # run the CLI (passthrough)
#   scripts/lang.sh ipc <args...>            # CLI → running app socket bridge
#
# Features: strict error checks, source fingerprinting (skip unchanged
# builds), bundle consistency validation, and prefix-selectable install.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

# shellcheck source=sanitize_bundle.sh
source "$SCRIPT_DIR/sanitize_bundle.sh"

# ---------------------------------------------------------------- helpers
die()  { echo "Error: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "warning: $*" >&2; }

usage() {
  cat <<'EOF'
Lang — unified build / CI / install / CLI / IPC script

Usage:
  scripts/lang.sh <command> [options]

Commands:
  build [linux|apk|windows]   Build a target (default: linux)
    -o, --output DIR          Copy final artifacts into DIR
    --release|--debug|--profile  Build mode (default: release)
    --force                   Rebuild even if sources are unchanged

  ci [-o DIR] [--skip-tests]  Analyze + test + build all targets

  install [-o DIR] [--prefix PREFIX]
    Install the Linux bundle. PREFIX defaults to ~/.local;
    use --prefix /usr/local for a system-wide install (needs root).
    Installs: bin/lang, bin/lang-cli, .desktop entry, icon.

  cli <args...>               Run the CLI (all args passed through)
  ipc <args...>               CLI → running desktop app (socket bridge)

Global:
  -h, --help                  Show this help
  FLUTTER_ROOT                Override Flutter SDK location
EOF
}

# ---------------------------------------------------------------- toolchain
# A Flutter binary on PATH is often a symlink (e.g. /usr/local/bin/flutter ->
# /opt/flutter/bin/flutter). Resolve it before deriving the SDK root; taking
# dirname twice on the link would produce /usr/local/bin/cache/... below.
resolve_sdk_root() {
  local bin="$1" resolved
  [[ -n "$bin" ]] || return 1
  resolved="$(realpath "$bin" 2>/dev/null || readlink -f "$bin" 2>/dev/null || printf '%s\n' "$bin")"
  [[ -x "$resolved" ]] || return 1
  dirname "$(dirname "$resolved")"
}

configured_root="${FLUTTER_ROOT:-/home/void/flutter/flutter}"
FLUTTER_ROOT="$(resolve_sdk_root "$configured_root/bin/flutter" || true)"
if [[ -z "$FLUTTER_ROOT" ]]; then
  flutter_bin="$(command -v flutter 2>/dev/null || true)"
  FLUTTER_ROOT="$(resolve_sdk_root "$flutter_bin" || true)"
fi
[[ -n "$FLUTTER_ROOT" && -x "$FLUTTER_ROOT/bin/flutter" ]] || \
  die "Flutter SDK not found. Set FLUTTER_ROOT to a working SDK."

FLUTTER="$FLUTTER_ROOT/bin/flutter"
DART="$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart"
if [[ ! -x "$DART" ]]; then
  # Wrapper scripts can hide the real SDK. A standalone dart on PATH is fine
  # for analyze, pub get and CLI commands.
  dart_bin="$(command -v dart 2>/dev/null || true)"
  [[ -n "$dart_bin" && -x "$dart_bin" ]] && DART="$dart_bin"
fi
[[ -x "$DART" ]] || die "Dart SDK not found at $DART. Set FLUTTER_ROOT to a Flutter SDK with bin/cache/dart-sdk, or put dart on PATH."

FLUTTER_VERSION="$("$FLUTTER" --version 2>/dev/null | head -1 || echo unknown)"

# ---------------------------------------------------------------- options
COMMAND="${1:-}"
[[ -n "$COMMAND" ]] || { usage; exit 1; }
case "$COMMAND" in
  -h|--help|help) usage; exit 0 ;;
  cli|ipc)
    shift
    exec "$DART" run "$PROJECT_DIR/cli/bin/lang.dart" "$COMMAND" "$@"
    ;;
  build|ci|install) ;;
  *) die "unknown command: $COMMAND" ;;
esac
shift

TARGET="linux"
OUTPUT_DIR=""
PREFIX=""
MODE="release"
FORCE=0
SKIP_TESTS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--output)   OUTPUT_DIR="${2:?-o needs a directory}"; shift 2 ;;
    -o=*|--output=*) OUTPUT_DIR="${1#*=}"; shift ;;
    --prefix)      PREFIX="${2:?--prefix needs a path}"; shift 2 ;;
    --prefix=*)    PREFIX="${1#*=}"; shift ;;
    --release)     MODE="release"; shift ;;
    --debug)       MODE="debug"; shift ;;
    --profile)     MODE="profile"; shift ;;
    --force)       FORCE=1; shift ;;
    --skip-tests)  SKIP_TESTS=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    linux|apk|windows) TARGET="$1"; shift ;;
    *) die "unknown option: $1" ;;
  esac
done

if [[ -n "$PREFIX" ]]; then
  PREFIX="$(eval echo "$PREFIX")"   # expand ~ if quoted by the caller
fi

# ---------------------------------------------------------------- fingerprint
# Hash of all inputs that can affect a given build target. A matching
# fingerprint + valid bundle means the build can be skipped.
fingerprint() {
  local scope="$1"
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/lang-fp.XXXXXX")"
  {
    printf 'flutter=%s\n' "$FLUTTER_VERSION"
    printf 'scope=%s\nmode=%s\n' "$scope" "$MODE"
  } > "$tmp"
  case "$scope" in
    linux)   find lib packages assets linux cli scripts pubspec.yaml pubspec.lock -type f -print0 2>/dev/null ;;
    apk)     find lib packages assets android scripts pubspec.yaml pubspec.lock -type f -print0 2>/dev/null ;;
    windows) find lib packages assets windows scripts pubspec.yaml pubspec.lock -type f -print0 2>/dev/null ;;
  esac | sort -z | xargs -0 sha256sum >> "$tmp" 2>/dev/null || true
  sha256sum "$tmp" | cut -d' ' -f1
  rm -f "$tmp"
}

is_fresh() {
  local scope="$1" out="$2" marker
  marker="$out/.lang-fingerprint-$scope-$MODE"
  [[ "$FORCE" -eq 0 ]] || return 1
  [[ -f "$marker" ]] || return 1
  [[ "$(cat "$marker")" == "$(fingerprint "$scope")" ]]
}

save_fingerprint() {
  local scope="$1" out="$2"
  mkdir -p "$out"
  fingerprint "$scope" > "$out/.lang-fingerprint-$scope-$MODE"
}

# ---------------------------------------------------------------- validation
# A Linux bundle is consistent when executable, data, assets and shared
# libraries all exist and the compiled CLI sits alongside the app.
validate_bundle() {
  local bundle="$1" errors=0
  local check
  for check in \
    "lang" \
    "lang-cli" \
    "lib/libapp.so" \
    "lib/libkeybinder-3.0.so.0" \
    "data/flutter_assets/assets/app_icon.png"; do
    if [[ ! -f "$bundle/$check" ]]; then
      warn "bundle missing: $check"
      errors=$((errors + 1))
    fi
  done
  # Flutter 3.50 emits AssetManifest.bin; older SDKs emit .json.
  if [[ ! -e "$bundle/data/flutter_assets/AssetManifest.bin" &&
        ! -e "$bundle/data/flutter_assets/AssetManifest.json" ]]; then
    warn "bundle missing: AssetManifest.bin/json"
    errors=$((errors + 1))
  fi
  [[ -x "$bundle/lang" ]] || { warn "bundle binary not executable: lang"; errors=$((errors + 1)); }
  [[ -x "$bundle/lang-cli" ]] || { warn "CLI not executable: lang-cli"; errors=$((errors + 1)); }
  local so_count
  so_count="$(find "$bundle/lib" -name '*.so' -type f 2>/dev/null | wc -l)"
  if [[ "$so_count" -eq 0 ]]; then
    warn "bundle has no shared libraries in lib/"
    errors=$((errors + 1))
  fi
  # A bundled glibc shadows the runner's libc. System libs then demand newer
  # GLIBC symbols than the bundled one provides, so refuse unsanitized bundles.
  local core
  for core in libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 \
              ld-linux-x86-64.so.2 libgcc_s.so.1 libstdc++.so.6; do
    if [[ -e "$bundle/lib/$core" || -L "$bundle/lib/$core" ]]; then
      warn "bundle must not ship host runtime: $core"
      errors=$((errors + 1))
    fi
  done
  local dangling
  dangling="$(find "$bundle/lib" -maxdepth 1 -xtype l 2>/dev/null | wc -l)"
  if [[ "$dangling" -ne 0 ]]; then
    warn "bundle has $dangling dangling library symlink(s)"
    errors=$((errors + 1))
  fi
  # Reject the divergent /usr/local AppDir layout: it cannot run outside
  # the Docker image and is not what CMake/CI produce.
  if [[ -e "$bundle/usr/local/lang" || -e "$bundle/usr/lib" ]]; then
    warn "bundle uses the legacy /usr/local AppDir layout"
    errors=$((errors + 1))
  fi
  return "$errors"
}

validate_apk() {
  local dir="$1" count
  count="$(find "$dir" -maxdepth 1 -name '*-release.apk' -type f 2>/dev/null | wc -l)"
  [[ "$count" -gt 0 ]] || { warn "no release APKs in $dir"; return 1; }
  local apk
  for apk in "$dir"/*-release.apk; do
    [[ -s "$apk" ]] || { warn "empty APK: $apk"; return 1; }
  done
  return 0
}

# ---------------------------------------------------------------- builds
ensure_pub_get() {
  info "Resolving dependencies..."
  "$FLUTTER" pub get > /dev/null
}

compile_cli() {
  local dest="$1"
  info "Compiling standalone CLI into $(basename "$dest")..."
  "$DART" compile exe "$PROJECT_DIR/cli/bin/lang.dart" -o "$dest"
}

build_linux() {
  local build_dir="$PROJECT_DIR/build/linux/x64/$MODE/bundle"
  local out="${OUTPUT_DIR:-$build_dir}"
  if is_fresh linux "$out" && validate_bundle "$out"; then
    info "Linux $MODE bundle up to date at $out — skipping build"
  else
    # CMake refuses to reuse a cache generated under a different path
    # (common when the repo is moved or bind-mounted). Detect and drop it.
    local cmake_cache="$PROJECT_DIR/build/linux/x64/$MODE/CMakeCache.txt"
    if [[ -f "$cmake_cache" ]]; then
      local cached_home
      cached_home="$(grep -m1 '^CMAKE_HOME_DIRECTORY:' "$cmake_cache" | cut -d= -f2- || true)"
      if [[ -n "$cached_home" && "$cached_home" != "$PROJECT_DIR" ]]; then
        warn "stale CMake cache ($cached_home) — cleaning $MODE build dir"
        rm -rf "$PROJECT_DIR/build/linux/x64/$MODE"
      fi
    fi

    info "Building Linux $MODE bundle..."
    "$FLUTTER" config --enable-linux-desktop > /dev/null
    ensure_pub_get
    "$FLUTTER" build linux "--$MODE"
    sanitize_linux_bundle "$build_dir"
    ensure_linux_bundle_libs "$build_dir"
    compile_cli "$build_dir/lang-cli"

    if [[ "$out" != "$build_dir" ]]; then
      mkdir -p "$out"
      cp -R "$build_dir/." "$out/"
      sanitize_linux_bundle "$out"
      ensure_linux_bundle_libs "$out"
    fi
    validate_bundle "$out" || die "bundle consistency check failed at $out"
    save_fingerprint linux "$out"
    info "Linux bundle ready at $out"
  fi

  # Every Linux build produces release artifacts, including cache hits.
  "$SCRIPT_DIR/package_linux.sh" "$build_dir"
}

build_apk() {
  local src="$PROJECT_DIR/build/app/outputs/flutter-apk"
  local out="${OUTPUT_DIR:-$src}"
  if is_fresh apk "$out" && validate_apk "$out"; then
    info "APKs up to date at $out — skipping build"
    return 0
  fi

  info "Building release APKs..."
  ensure_pub_get
  "$FLUTTER" build apk --release --split-per-abi
  if [[ "$out" != "$src" ]]; then
    mkdir -p "$out"
    cp "$src"/*-release.apk "$out/"
  fi
  validate_apk "$out" || die "APK consistency check failed at $out"
  save_fingerprint apk "$out"
  info "APKs ready at $out"
}

build_windows() {
  local src="$PROJECT_DIR/build/windows/x64/runner/$MODE"
  local out="${OUTPUT_DIR:-$src}"
  if is_fresh windows "$out" && [[ -f "$out/lang.exe" ]]; then
    info "Windows $MODE build up to date at $out — skipping build"
    return 0
  fi

  info "Building Windows $MODE runner..."
  "$FLUTTER" config --enable-windows-desktop > /dev/null
  ensure_pub_get
  "$FLUTTER" build windows "--$MODE"
  [[ -f "$src/lang.exe" ]] || die "Windows build produced no lang.exe"
  if [[ "$out" != "$src" ]]; then
    mkdir -p "$out"
    cp -a "$src/." "$out/"
  fi
  save_fingerprint windows "$out"
  info "Windows build ready at $out"
}

# ---------------------------------------------------------------- commands
cmd_build() {
  case "$TARGET" in
    linux)   build_linux ;;
    apk)     build_apk ;;
    windows) build_windows ;;
    all)     build_linux; build_apk; build_windows ;;
    *) die "unknown build target: $TARGET" ;;
  esac
}

cmd_ci() {
  info "Checking Linux bundle sanitizer..."
  bash "$PROJECT_DIR/test/bundle_sanitizer_test.sh" || die "bundle sanitizer test failed"

  info "Analyzing first-party Dart sources..."
  # dart analyze (not flutter analyze) keeps deprecation infos non-fatal.
  "$DART" analyze lib cli packages/lang_core/lib || die "analyze failed"

  if [[ "$SKIP_TESTS" -eq 0 ]]; then
    info "Running tests..."
    "$FLUTTER" test || die "tests failed"
  else
    warn "tests skipped (--skip-tests)"
  fi

  build_linux
  # APK / Windows builds need their own SDKs; CI workflows call those
  # targets explicitly. Locally we build what the toolchain supports.
  info "CI checks passed."
}

cmd_install() {
  local bundle="${OUTPUT_DIR:-$PROJECT_DIR/build/linux/x64/$MODE/bundle}"
  [[ -d "$bundle" ]] || die "no Linux bundle at $bundle (run: build linux -o DIR)"
  # Older bundles shipped glibc and dangling links; repair them before use.
  sanitize_linux_bundle "$bundle"
  validate_bundle "$bundle" || die "refusing to install an inconsistent bundle"

  PREFIX="${PREFIX:-$HOME/.local}"
  if [[ "$PREFIX" == /usr/* ]]; then
    [[ "$(id -u)" -eq 0 ]] || die "writing to $PREFIX requires root"
  fi

  local dest="$PREFIX/lib/lang"
  info "Installing Lang into $PREFIX..."
  mkdir -p "$PREFIX/bin" "$dest" \
    "$PREFIX/share/applications" \
    "$PREFIX/share/icons/hicolor/256x256/apps"
  cp -R "$bundle/." "$dest/"

  cat > "$PREFIX/bin/lang" <<EOF
#!/usr/bin/env sh
exec "$dest/lang" "\$@"
EOF
  chmod +x "$PREFIX/bin/lang"

  install -m 0755 "$bundle/lang-cli" "$PREFIX/bin/lang-cli"

  cat > "$PREFIX/share/applications/lang.desktop" <<'EOF'
[Desktop Entry]
Name=Lang
Exec=lang
Icon=lang
Type=Application
Categories=Education;
EOF

  local icon="$bundle/data/flutter_assets/assets/app_icon.png"
  if [[ -f "$icon" ]]; then
    cp "$icon" "$PREFIX/share/icons/hicolor/256x256/apps/lang.png"
  fi

  info "Installed: $PREFIX/bin/lang (app), $PREFIX/bin/lang-cli (CLI)"
  if [[ "$PREFIX" != /usr/* ]]; then
    info "Make sure $PREFIX/bin is on your PATH."
  fi
}

case "$COMMAND" in
  build)   cmd_build ;;
  ci)      cmd_ci ;;
  install) cmd_install ;;
esac
