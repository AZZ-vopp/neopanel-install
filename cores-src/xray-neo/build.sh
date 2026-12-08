#!/bin/sh
# Build xray-neo (Xray-core + NeoPanel per-user speed limit patch) for Linux amd64 + arm64.
#
#   scripts/xray-neo/build.sh <xray-src-dir> <out-dir>
#
# <xray-src-dir> is a clean checkout of XTLS/Xray-core at the tag the patch is made for (XRAY_NEO_BASE below); it is
# never modified: the source is copied to a temporary directory and the patch is applied there, so the .patch file
# in this directory is the single source of truth. Go modules must already be in the module cache (GOPROXY=off unless the caller sets it; the
# build never downloads anything). Output: <out-dir>/xray-neo-linux-amd64, <out-dir>/xray-neo-linux-arm64 and their
# SHA-256. The build is reproducible (CGO off, -trimpath, no VCS stamp, empty build ID): same Go version + same
# source = same SHA-256.
#
# Env: GO (default: go in PATH, else /usr/local/go/bin/go), ARCHS (default "amd64 arm64"), RUN_TESTS=1 runs the
# patch's Go unit tests first, GOOS_EXTRA=darwin also builds xray-neo-darwin-<host arch> for local tests,
# APPLY_PATCH (default "git apply"), GOPROXY (default off). POSIX sh (the Docker build runs it with busybox).
set -euo pipefail

XRAY_NEO_BASE=26.11.9
HERE="$(cd "$(dirname "$0")" && pwd)"
PATCH="$HERE/xray-neo-v${XRAY_NEO_BASE}.patch"

SRC="${1:?usage: build.sh <xray-src-dir> <out-dir>}"
OUT="${2:?usage: build.sh <xray-src-dir> <out-dir>}"
SRC="$(cd "$SRC" && pwd)"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

GO="${GO:-$(command -v go || echo /usr/local/go/bin/go)}"
[ -x "$GO" ] || { echo "build.sh: Go not found (set GO=/path/to/go)" >&2; exit 2; }
[ -f "$PATCH" ] || { echo "build.sh: patch not found: $PATCH" >&2; exit 2; }
[ -f "$SRC/go.mod" ] && grep -q 'module github.com/xtls/xray-core' "$SRC/go.mod" \
  || { echo "build.sh: $SRC is not an Xray-core source tree" >&2; exit 2; }
grep -q "Version_x byte = ${XRAY_NEO_BASE%%.*}" "$SRC/core/core.go" \
  || echo "build.sh: warning: $SRC does not look like Xray $XRAY_NEO_BASE — the patch may not apply" >&2

WORK="$(mktemp -d "${TMPDIR:-/tmp}/xray-neo.XXXXXX")"
trap 'rm -rf "${WORK:?}"' EXIT
# copy without .git (and without anything a previous build left), then patch the copy
(cd "$SRC" && tar --exclude=.git -cf - .) | (cd "$WORK" && tar -xf -)
# APPLY_PATCH: another patch tool for hosts without git (the Docker build uses scripts/applypatch.go)
(cd "$WORK" && ${APPLY_PATCH:-git apply --whitespace=nowarn} "$PATCH") \
  || { echo "build.sh: the patch does not apply to $SRC (new Xray version? see README.md)" >&2; exit 3; }

# GO_BUILD_P: parallel packages (the Docker build passes its GO_BUILD_JOBS; not recorded in the binary)
export CGO_ENABLED=0 GOFLAGS="-mod=mod${GO_BUILD_P:+ -p=$GO_BUILD_P}" GOTOOLCHAIN=local GOAMD64=v1 GOARM64=v8.0
export GOPROXY="${GOPROXY:-off}"
export GOCACHE="${GOCACHE:-$WORK/.gocache}"
echo "== xray-neo ${XRAY_NEO_BASE} with $("$GO" version)"

if [ "${RUN_TESTS:-0}" = 1 ]; then
  (cd "$WORK" && "$GO" test -count=1 ./common/neospeed/ && "$GO" test -count=1 -run Neo ./app/dispatcher/)
fi

build() { # goos goarch outname
  (cd "$WORK" && GOOS="$1" GOARCH="$2" "$GO" build -trimpath -buildvcs=false \
     -ldflags "-s -w -buildid=" -o "$OUT/$3" ./main)
}
for a in ${ARCHS:-amd64 arm64}; do
  build linux "$a" "xray-neo-linux-$a"
done
if [ -n "${GOOS_EXTRA:-}" ]; then
  build "$GOOS_EXTRA" "$("$GO" env GOARCH)" "xray-neo-$GOOS_EXTRA-$("$GO" env GOARCH)"
fi

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
echo "== SHA-256 (put the linux ones into scripts/core-versions.env as XRAY_NEO_SHA256_*)"
for f in "$OUT"/xray-neo-*; do
  echo "$(sha "$f")  $(basename "$f")"
done
