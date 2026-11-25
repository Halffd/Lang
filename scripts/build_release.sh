#!/usr/bin/env bash
# Build APK + Linux AppImage inside the lang-builder docker image.
# Artifacts land in dist/. Thin wrapper around scripts/lang.sh so local
# and container builds share the same validation + CLI compilation.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE=lang-builder
docker build -t "$IMAGE" -f docker/Dockerfile .

mkdir -p dist

docker run --rm --shm-size=4g \
  -v "$PWD":/app \
  -v lang-pub-cache:/opt/pub-cache \
  -v lang-gradle-cache:/root/.gradle \
  "$IMAGE" bash -c '
    set -e
    rm -f /root/.gradle/caches/journal-*/journal-*.lock 2>/dev/null || true

    echo "== build apk =="
    /app/scripts/lang.sh build apk -o /app/dist/apk

    echo "== build linux =="
    /app/scripts/lang.sh build linux -o /app/dist/bundle

    echo "== package AppImage =="
    D=/app/dist/appimage/Lang.AppDir
    rm -rf "$D"
    mkdir -p "$D/usr/lib"
    B=/app/dist/bundle
    cp "$B/lang" "$D/lang"
    cp "$B/lang-cli" "$D/lang-cli"
    cp "$B"/lib/*.so "$D/usr/lib/"
    cp -r "$B/data" "$D/"
    cat > "$D/lang.desktop" <<EOF
[Desktop Entry]
Name=Lang
Exec=lang
Icon=lang
Type=Application
Categories=Education;
EOF
    cat > "$D/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
export LD_LIBRARY_PATH="\$HERE/usr/lib:\$LD_LIBRARY_PATH"
exec "\$HERE/lang" "\$@"
EOF
    chmod +x "$D/AppRun"
    cp "$B/data/flutter_assets/assets/app_icon.png" "$D/lang.png" 2>/dev/null || true

    (cd /app/dist/appimage && ARCH=x86_64 appimagetool Lang.AppDir Lang-x86_64.AppImage)

    echo "== done =="
    ls -la /app/dist /app/dist/appimage
  '

echo "Artifacts in dist/:"
ls -la dist/ dist/appimage/
