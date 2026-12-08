#!/bin/sh
# Build sing-box-neo (sing-box + NeoPanel patch: per-user traffic, speed limit, online IPs, device blocks, users
# replaced without a restart) for Linux amd64 + arm64.
#
#   scripts/sing-box-neo/build.sh <sing-box-src-dir> <out-dir>
#
# <sing-box-src-dir> is a clean checkout of SagerNet/sing-box at the tag the patch is made for (SINGBOX_NEO_BASE
# below); it is never modified: the source is copied to a temporary directory and the patch is applied there, so the
# .patch file in this directory is the single source of truth. Go modules must already be in the module cache
# (GOPROXY=off unless the caller sets GOPROXY — the Docker build does). Output: <out-dir>/sing-box-neo-linux-amd64,
# <out-dir>/sing-box-neo-linux-arm64 and their SHA-256. Flags = the official release build (release/
# DEFAULT_BUILD_TAGS_OTHERS, release/LDFLAGS, -trimpath, -s -w, CGO off) + an empty build ID, no VCS stamp and
# GOAMD64=v1 / GOARM64=v8.0 spelled out: same Go version + same source = same SHA-256 on any machine.
#
# Env: GO (default: go in PATH, else /usr/local/go/bin/go), ARCHS (default "amd64 arm64"), RUN_TESTS=1 runs the
# patch's Go unit tests first, GOOS_EXTRA=darwin also builds sing-box-neo-darwin-<host arch> for local tests,
# APPLY_PATCH (default "git apply"), GOPROXY (default off). POSIX sh (the Docker build runs it with busybox).
set -euo pipefail

SINGBOX_NEO_BASE=1.14.7
SINGBOX_NEO_VERSION="${SINGBOX_NEO_BASE}-neo2"
HERE="$(cd "$(dirname "$0")" && pwd)"
PATCH="$HERE/sing-box-neo-v${SINGBOX_NEO_BASE}.patch"

SRC="${1:?usage: build.sh <sing-box-src-dir> <out-dir>}"
OUT="${2:?usage: build.sh <sing-box-src-dir> <out-dir>}"
SRC="$(cd "$SRC" && pwd)"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

GO="${GO:-$(command -v go || echo /usr/local/go/bin/go)}"
[ -x "$GO" ] || { echo "build.sh: Go not found (set GO=/path/to/go)" >&2; exit 2; }
[ -f "$PATCH" ] || { echo "build.sh: patch not found: $PATCH" >&2; exit 2; }
[ -f "$SRC/go.mod" ] && grep -q '^module github.com/sagernet/sing-box$' "$SRC/go.mod" \
  || { echo "build.sh: $SRC is not a sing-box source tree" >&2; exit 2; }
[ -f "$SRC/release/DEFAULT_BUILD_TAGS_OTHERS" ] && [ -f "$SRC/release/LDFLAGS" ] \
  || { echo "build.sh: $SRC has no release/DEFAULT_BUILD_TAGS_OTHERS / release/LDFLAGS" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sing-box-neo.XXXXXX")"
trap 'rm -rf "${WORK:?}"' EXIT
# copy without .git (and without anything a previous build left), then patch the copy
(cd "$SRC" && tar --exclude=.git -cf - .) | (cd "$WORK" && tar -xf -)
# APPLY_PATCH: another patch tool for hosts without git (the Docker build uses scripts/applypatch.go)
(cd "$WORK" && ${APPLY_PATCH:-git apply --whitespace=nowarn} "$PATCH") \
  || { echo "build.sh: the patch does not apply to $SRC (new sing-box version? see README.md)" >&2; exit 3; }

# GO_BUILD_P: parallel packages (the Docker build passes its GO_BUILD_JOBS; not recorded in the binary)
export CGO_ENABLED=0 GOFLAGS="-mod=mod${GO_BUILD_P:+ -p=$GO_BUILD_P}" GOTOOLCHAIN=local GOAMD64=v1 GOARM64=v8.0
export GOPROXY="${GOPROXY:-off}"
export GOCACHE="${GOCACHE:-$WORK/.gocache}"
TAGS="$(tr -d '\n' <"$WORK/release/DEFAULT_BUILD_TAGS_OTHERS")"
LDFLAGS="-X 'github.com/sagernet/sing-box/constant.Version=${SINGBOX_NEO_VERSION}' $(tr -d '\n' <"$WORK/release/LDFLAGS") -s -w -buildid="
echo "== sing-box-neo ${SINGBOX_NEO_VERSION} with $("$GO" version)"

if [ "${RUN_TESTS:-0}" = 1 ]; then
  (cd "$WORK" && "$GO" test -count=1 -tags "$TAGS" ./experimental/neo/ && "$GO" test -count=1 -tags "$TAGS" -run Neo ./protocol/vless/)
fi

build() { # goos goarch outname
  (cd "$WORK" && GOOS="$1" GOARCH="$2" "$GO" build -trimpath -buildvcs=false -tags "$TAGS" \
     -ldflags "$LDFLAGS" -o "$OUT/$3" ./cmd/sing-box)
}
for a in ${ARCHS:-amd64 arm64}; do
  build linux "$a" "sing-box-neo-linux-$a"
done
if [ -n "${GOOS_EXTRA:-}" ]; then
  build "$GOOS_EXTRA" "$("$GO" env GOARCH)" "sing-box-neo-$GOOS_EXTRA-$("$GO" env GOARCH)"
fi

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
echo "== SHA-256 (put the linux ones into scripts/core-versions.env as SINGBOX_NEO_SHA256_*)"
for f in "$OUT"/sing-box-neo-*; do
  echo "$(sha "$f")  $(basename "$f")"
done
