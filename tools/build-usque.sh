#!/usr/bin/env bash
# Build the usque MASQUE engine (Diniboy1123/usque, MIT) from source
# for EasyLink. usque exposes a local SOCKS5 proxy over Cloudflare
# WARP MASQUE (Connect-IP / HTTP3); sing-box reaches it through a
# socks outbound. Never substitute a prebuilt release binary: this
# script is the complete, pinned build recipe.
#
# Usage: tools/build-usque.sh <android-arm64|android-armv7|windows-amd64>
# Output:
#   android-arm64  -> android/app/src/main/jniLibs/arm64-v8a/libusque.so
#   android-armv7  -> android/app/src/main/jniLibs/armeabi-v7a/libusque.so
#   windows-amd64  -> bind/windows/core/usque.exe
# The .so name is deliberate: Android 10+ only execs files from the
# app native library dir, so the engine ships as a "native library"
# and is extracted there (useLegacyPackaging / extractNativeLibs).
#
# usque v5.0.0 go.mod requires Go 1.27.5 while the rest of CI pins
# Go 1.26.0 for sing-box libbox, so GOTOOLCHAIN is pinned here for
# this build only instead of raising the global CI Go version.
set -euo pipefail

USQUE_VERSION="${USQUE_VERSION:-v5.0.0}"
# Pinned commit for v5.0.0; the build fails if the tag ever moves.
USQUE_COMMIT="${USQUE_COMMIT:-671805cc9fd54748ace416710c886d556fb33bd0}"
USQUE_REPO="${USQUE_REPO:-https://github.com/Diniboy1123/usque.git}"
ROOT="${USQUE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
WORK="${USQUE_WORK:-$ROOT/../usque}"
TARGET="${1:?usage: build-usque.sh <android-arm64|android-armv7|windows-amd64>}"

command -v go >/dev/null || { echo "Go is required" >&2; exit 1; }
command -v git >/dev/null || { echo "git is required" >&2; exit 1; }

if [ ! -d "$WORK/.git" ]; then
  git clone --depth 1 --branch "$USQUE_VERSION" "$USQUE_REPO" "$WORK"
fi
cd "$WORK"
git fetch --depth 1 origin tag "$USQUE_VERSION" || true
git checkout -f "$USQUE_VERSION"
HEAD="$(git rev-parse HEAD)"
if [ "$HEAD" != "$USQUE_COMMIT" ]; then
  echo "usque $USQUE_VERSION resolved to $HEAD, expected pinned $USQUE_COMMIT" >&2
  exit 1
fi
echo "usque $USQUE_VERSION ($HEAD)"

export GOTOOLCHAIN="${USQUE_GOTOOLCHAIN:-go1.27.5}"
LDFLAGS="-s -w"

case "$TARGET" in
  android-arm64)
    # Pure Go (CGO off): usque's dns_android.go (!cgo) installs a
    # working resolver for Android, where /etc/resolv.conf is absent.
    OUT="$ROOT/android/app/src/main/jniLibs/arm64-v8a/libusque.so"
    mkdir -p "$(dirname "$OUT")"
    CGO_ENABLED=0 GOOS=android GOARCH=arm64 \
      go build -trimpath -ldflags "$LDFLAGS" -o "$OUT" .
    ;;
  android-armv7)
    # android/arm requires external (cgo) linking in Go, so build
    # with the NDK clang (API 26 = app minSdk). The cgo resolver
    # uses bionic getaddrinfo, so DNS works on the TV. A linux/arm
    # static binary would also exec, but it loses dns_android.go
    # and the pure-Go resolver has no resolv.conf on Android.
    NDK="${ANDROID_NDK_HOME:-}"
    if [ -z "$NDK" ] && [ -n "${ANDROID_HOME:-}" ]; then
      NDK="$ANDROID_HOME/ndk/28.2.13676358"
    fi
    [ -n "$NDK" ] || { echo "ANDROID_NDK_HOME (or ANDROID_HOME) is required for android-armv7" >&2; exit 1; }
    CC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/armv7a-linux-androideabi26-clang"
    [ -x "$CC" ] || { echo "NDK clang not found: $CC" >&2; exit 1; }
    OUT="$ROOT/android/app/src/main/jniLibs/armeabi-v7a/libusque.so"
    mkdir -p "$(dirname "$OUT")"
    CGO_ENABLED=1 CC="$CC" GOOS=android GOARCH=arm GOARM=7 \
      go build -trimpath -ldflags "$LDFLAGS" -o "$OUT" .
    ;;
  windows-amd64)
    OUT="$ROOT/bind/windows/core/usque.exe"
    mkdir -p "$(dirname "$OUT")"
    CGO_ENABLED=0 GOOS=windows GOARCH=amd64 \
      go build -trimpath -ldflags "$LDFLAGS" -o "$OUT" .
    ;;
  *)
    echo "unknown target: $TARGET" >&2
    exit 1
    ;;
esac

chmod +x "$OUT" || true
SIZE="$(wc -c < "$OUT" | tr -d ' ')"
echo "usque $TARGET -> $OUT ($SIZE bytes)"
if [ "$SIZE" -lt 1000000 ]; then
  echo "usque output suspiciously small: $SIZE bytes" >&2
  exit 1
fi
