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

    echo "== package AppImage + Flatpak =="
    /app/scripts/package_linux.sh /app/dist/bundle
    cp /app/dist/bundle/lang-cli /app/dist/lang-cli

    echo "== done =="
    ls -la /app/dist /app/dist/appimage
  '

echo "Artifacts in dist/:"
ls -la dist/ dist/appimage/
