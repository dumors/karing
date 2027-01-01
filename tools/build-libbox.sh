#!/usr/bin/env bash
# Build the official sing-box libbox AAR for EasyLink.
#
# Core: SagerNet/sing-box v1.14.13 (GPL-3.0). The corresponding source is
# the public tag below; this script is the complete build recipe, which
# is how EasyLink satisfies the GPL source-availability requirement for
# the core binary. Do NOT substitute a libbox.so extracted from any
# prebuilt APK.
#
# Requirements: OpenJDK 17 (build_libbox enforces it), Go 1.26.0
# (sing-box v1.14.13 go.mod), Android SDK + NDK, gomobile/gobind.
# Output: android/libbox/libbox.aar (+ .sha256), arm64-v8a by default;
# set LIBBOX_ABIS=android/arm64,android/arm for arm64+armv7.
set -euo pipefail

SING_BOX_VERSION="${SING_BOX_VERSION:-v1.14.13}"
SING_BOX_REPO="${SING_BOX_REPO:-https://github.com/SagerNet/sing-box.git}"
LIBBOX_ABIS="${LIBBOX_ABIS:-android/arm64}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${LIBBOX_WORK:-$ROOT/../sing-box}"
OUT_DIR="$ROOT/android/libbox"

# Build tags used by upstream cmd/internal/build_libbox for the main
# Android variant (androidapi 24), recorded here for reproducibility.
# The script below calls upstream's own build_libbox so tags stay in
# sync with the pinned version; this list is documentation:
#   with_gvisor,with_quic,with_wireguard,with_utls,with_naive_outbound,
#   with_clash_api,with_usbip,with_openvpn,with_openconnect,http2legacy,
#   badlinkname,tfogo_checklinkname0,with_tailscale,ts_omit_logtail,
#   ts_omit_ssh,ts_omit_drive,ts_omit_taildrop,ts_omit_webclient,
#   ts_omit_doctor,ts_omit_capture,ts_omit_kube,ts_omit_aws,
#   ts_omit_synology,ts_omit_bird
# gomobile: -javapkg=io.nekohasekai -libname=box ./experimental/libbox

if [ ! -d "$WORK/.git" ]; then
  git clone --depth 1 --branch "$SING_BOX_VERSION" "$SING_BOX_REPO" "$WORK"
fi
cd "$WORK"
git fetch --depth 1 origin tag "$SING_BOX_VERSION" || true
git checkout "$SING_BOX_VERSION"
echo "sing-box $(git rev-parse HEAD) ($SING_BOX_VERSION)"

command -v go >/dev/null || { echo "Go 1.26.0 is required" >&2; exit 1; }
command -v java >/dev/null || { echo "OpenJDK 17 is required" >&2; exit 1; }
java -version 2>&1 | grep -q 'version "17' || {
  echo "build_libbox requires OpenJDK 17 exactly" >&2; exit 1;
}
[ -n "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}" ] || {
  echo "ANDROID_HOME/ANDROID_SDK_ROOT must point at the Android SDK" >&2; exit 1;
}

# sing-box needs the sagernet gomobile fork (upstream x/mobile has no
# -libname flag); version pinned to sing-box v1.14.13's Makefile.
go install github.com/sagernet/gomobile/cmd/gomobile@v0.1.13
go install github.com/sagernet/gomobile/cmd/gobind@v0.1.13
export PATH="$(go env GOPATH)/bin:$PATH"
gomobile init

# Upstream builder (produces libbox.aar in the repo root). -platform
# limits ABIs; omit it for the full android target set.
go run ./cmd/internal/build_libbox -platform "$LIBBOX_ABIS"

mkdir -p "$OUT_DIR"
cp libbox.aar "$OUT_DIR/libbox.aar"
(cd "$OUT_DIR" && sha256sum libbox.aar > libbox.aar.sha256)
echo "Wrote $OUT_DIR/libbox.aar"
ls -lh "$OUT_DIR/libbox.aar"
cat "$OUT_DIR/libbox.aar.sha256"
