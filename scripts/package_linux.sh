#!/usr/bin/env bash
# Package a validated Flutter Linux bundle as AppImage + Flatpak.
#
#   scripts/package_linux.sh [BUNDLE_DIR]
#
# Outputs:
#   dist/appimage/Lang-<arch>.AppImage
#   dist/flatpak/lang-<arch>.flatpak
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
# shellcheck source=sanitize_bundle.sh
source "$SCRIPT_DIR/sanitize_bundle.sh"
BUNDLE="${1:-$PROJECT_DIR/build/linux/x64/release/bundle}"
DIST="$PROJECT_DIR/dist"
ARCH="$(uname -m)"
APP_ID="dev.lang.Lang"

die()  { echo "Error: $*" >&2; exit 1; }
info() { echo "==> $*" >&2; }
warn() { echo "warning: $*" >&2; }

[[ -d "$BUNDLE" && -x "$BUNDLE/lang" ]] || die "no usable Linux bundle at $BUNDLE"

ensure_appimagetool() {
  if command -v appimagetool >/dev/null 2>&1; then
    command -v appimagetool
    return 0
  fi

  local tool="$PROJECT_DIR/.dart_tool/appimagetool-$ARCH"
  if [[ ! -x "$tool" ]]; then
    local url="https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-${ARCH}.AppImage"
    info "Downloading appimagetool for $ARCH..."
    mkdir -p "$(dirname "$tool")"
    if command -v curl >/dev/null 2>&1; then
      curl -fL --retry 2 -o "$tool" "$url" || return 1
    elif command -v wget >/dev/null 2>&1; then
      wget -q -O "$tool" "$url" || return 1
    else
      return 1
    fi
    chmod +x "$tool"
  fi
  printf '%s\n' "$tool"
}

package_appimage() {
  case "$ARCH" in
    x86_64|aarch64) ;;
    *) warn "AppImage skipped: unsupported architecture $ARCH"; return 0 ;;
  esac

  local tool
  tool="$(ensure_appimagetool)" || {
    warn "AppImage skipped: appimagetool unavailable"
    return 0
  }

  local appdir="$DIST/appimage/Lang.AppDir"
  local out="$DIST/appimage/Lang-$ARCH.AppImage"
  info "Assembling AppImage ($ARCH)..."
  rm -rf "$appdir"
  mkdir -p "$appdir/lib"
  cp "$BUNDLE/lang" "$appdir/lang"
  if [[ -x "$BUNDLE/lang-cli" ]]; then
    cp "$BUNDLE/lang-cli" "$appdir/lang-cli"
  else
    warn "lang-cli not built yet; this AppImage will not include it"
  fi
  cp -a "$BUNDLE/lib/." "$appdir/lib/"
  sanitize_linux_bundle "$appdir/lib"
  ensure_linux_bundle_libs "$appdir/lib"
  [[ -f "$appdir/lib/libapp.so" ]] || die "AppDir missing lib/libapp.so"
  cp -a "$BUNDLE/data" "$appdir/data"
  cat > "$appdir/lang.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Lang
Exec=lang
Icon=lang
Categories=Education;
EOF
  cat > "$appdir/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
# Flutter resolves lib/libapp.so relative to the executable, so keep the
# bundle's original lib/ layout inside the AppDir.
export LD_LIBRARY_PATH="$HERE/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$HERE/lang" "$@"
EOF
  chmod +x "$appdir/AppRun"
  cp "$BUNDLE/data/flutter_assets/assets/app_icon.png" "$appdir/lang.png" 2>/dev/null || true

  ARCH="$ARCH" "$tool" "$appdir" "$out"
  [[ -s "$out" ]] || die "appimagetool produced no AppImage at $out"
  info "AppImage ready at $out"
}

package_flatpak() {
  if ! command -v flatpak >/dev/null 2>&1; then
    warn "Flatpak skipped: flatpak CLI not installed"
    return 0
  fi

  local branch
  branch="$(flatpak list --runtime --columns=application,branch 2>/dev/null \
    | awk -F'\t' '$1 == "org.freedesktop.Platform" { print $2; exit }')"
  if [[ -z "$branch" ]]; then
    warn "Flatpak skipped: org.freedesktop.Platform runtime not installed"
    return 0
  fi
  if ! flatpak info "org.freedesktop.Sdk/$ARCH/$branch" >/dev/null 2>&1; then
    warn "Flatpak skipped: org.freedesktop.Sdk/$ARCH/$branch not installed"
    return 0
  fi

  local root="$DIST/flatpak"
  local app="$root/app"
  local repo="$root/repo"
  local out="$root/lang-$ARCH.flatpak"
  info "Assembling Flatpak ($ARCH, runtime $branch)..."
  rm -rf "$root"
  mkdir -p "$root"

  flatpak build-init "$app" "$APP_ID" org.freedesktop.Sdk org.freedesktop.Platform \
    "$branch" --arch="$ARCH"
  mkdir -p "$app/files/bin" "$app/files/lib"
  cp "$BUNDLE/lang" "$app/files/lang"
  if [[ -x "$BUNDLE/lang-cli" ]]; then
    cp "$BUNDLE/lang-cli" "$app/files/bin/lang-cli"
  else
    warn "lang-cli not built yet; this Flatpak will not include it"
  fi
  cp -a "$BUNDLE/lib/." "$app/files/lib/"
  # Vendored Flutter libs pull host glibc copies and dangling system-library
  # links into the bundle. Both would shadow the Flatpak runtime.
  sanitize_linux_bundle "$app/files/lib"
  ensure_linux_bundle_libs "$app/files/lib"
  cp -a "$BUNDLE/data" "$app/files/data"
  mkdir -p "$app/files/share/applications" \
    "$app/files/share/icons/hicolor/256x256/apps"
  cat > "$app/files/share/applications/$APP_ID.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Lang
Exec=lang
Icon=dev.lang.Lang
Categories=Education;
EOF
  cp "$BUNDLE/data/flutter_assets/assets/app_icon.png" \
    "$app/files/share/icons/hicolor/256x256/apps/$APP_ID.png" 2>/dev/null || true
  cat > "$app/files/bin/lang" <<'EOF'
#!/bin/sh
export LD_LIBRARY_PATH="/app/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec /app/lang "$@"
EOF
  chmod +x "$app/files/bin/lang"

  flatpak build-finish "$app" \
    --command=lang \
    --share=network \
    --share=ipc \
    --socket=x11 \
    --socket=wayland \
    --socket=pulseaudio \
    --filesystem=home \
    --device=dri \
    --talk-name=org.freedesktop.Notifications \
    --talk-name=org.kde.StatusNotifierWatcher \
    --talk-name=org.freedesktop.Flatpak
  flatpak build-export --arch="$ARCH" "$repo" "$app" stable
  flatpak build-bundle --arch="$ARCH" \
    --runtime-repo=https://flathub.org/repo/flathub.flatpakrepo \
    "$repo" "$out" "$APP_ID" stable
  [[ -s "$out" ]] || die "flatpak build-bundle produced no bundle at $out"
  info "Flatpak ready at $out"
}

package_appimage
package_flatpak
