#!/bin/sh
# 25.3 — run by the Dockerfile's Go stage (golang:1.27.0-alpine, busybox sh): fetch Xray-core and sing-box at the
# pinned tags from GitHub, check that each tag still points at the pinned commit (a moved tag stops the build), build
# xray-neo + sing-box-neo for linux amd64 + arm64 with scripts/{xray-neo,sing-box-neo}/build.sh (same flags as a
# local build; Go modules come from proxy.golang.org and go.sum checks them), then compare every SHA-256 with
# scripts/core-versions.env — any difference stops the build.
#
#   scripts/docker-cores.sh <out-dir>
#
# Env: GO_BUILD_JOBS (parallel Go packages / GOMAXPROCS, default 2 — a 2 GB VPS), GOPROXY (default proxy.golang.org).
set -eu

XRAY_REPO=XTLS/Xray-core
XRAY_TAG=v26.11.9
XRAY_COMMIT=676eaf66f8f05d4d558ee7a74b4736623d3feeb9
SINGBOX_REPO=SagerNet/sing-box
SINGBOX_TAG=v1.14.7
SINGBOX_COMMIT=36c518d82febfc36a2ce65ab5557ab14948e9afa

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?usage: docker-cores.sh <out-dir>}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
SRC="$(mktemp -d "${TMPDIR:-/tmp}/neo-src.XXXXXX")"
JOBS="${GO_BUILD_JOBS:-2}"
export GOPROXY="${GOPROXY:-https://proxy.golang.org}" GOMAXPROCS="$JOBS" GO_BUILD_P="$JOBS"
# the build cache of the Dockerfile's cache mount (build.sh would use a fresh one): rebuilds only recompile what changed;
# Go's cache is keyed by content, the SHA-256 check below still compares the result
export GOCACHE="${GOCACHE:-$(go env GOCACHE)}"

# GitHub's tag archive carries the commit it was made from in its pax header ("comment=<sha>")
fetch() { # repo tag commit dir
  url="https://github.com/$1/archive/refs/tags/$2.tar.gz"
  echo "== $url"
  wget -q -O "$4.tar.gz" "$url" || { echo "docker-cores: download failed: $url" >&2; exit 4; }
  got="$( (gzip -dc "$4.tar.gz" 2>/dev/null || true) | head -c 4096 | tr -c '[:alnum:]=\n' '\n' | grep -m1 '^comment=' | cut -d= -f2)"
  if [ "$got" != "$3" ]; then
    echo "docker-cores: $1 $2 is commit '${got:-?}', pinned $3 — the tag moved; stop (update the pin only after checking the new code)" >&2
    exit 4
  fi
  mkdir -p "$4"
  tar -xzf "$4.tar.gz" -C "$4" --strip-components=1
  rm -f "$4.tar.gz"
}

fetch "$XRAY_REPO" "$XRAY_TAG" "$XRAY_COMMIT" "$SRC/xray"
fetch "$SINGBOX_REPO" "$SINGBOX_TAG" "$SINGBOX_COMMIT" "$SRC/sing-box"

# patch tool from the standard library only (no git / patch in golang:alpine)
GO111MODULE=off GOFLAGS= go build -o "$SRC/applypatch" "$HERE/applypatch.go"
export APPLY_PATCH="$SRC/applypatch"

sh "$HERE/xray-neo/build.sh" "$SRC/xray" "$OUT"
sh "$HERE/sing-box-neo/build.sh" "$SRC/sing-box" "$OUT"

fail=0
for pair in xray-neo:XRAY_NEO sing-box-neo:SINGBOX_NEO; do
  name="${pair%%:*}"; var="${pair##*:}"
  for arch in amd64 arm64; do
    ARCH="$(echo "$arch" | tr a-z A-Z)"
    want="$(grep "^${var}_SHA256_${ARCH}=" "$HERE/core-versions.env" | cut -d= -f2)"
    got="$(sha256sum "$OUT/$name-linux-$arch" | cut -d' ' -f1)"
    if [ -n "$want" ] && [ "$got" = "$want" ]; then
      echo "ok   $name-linux-$arch $got (= core-versions.env)"
    else
      echo "FAIL $name-linux-$arch $got, core-versions.env ${var}_SHA256_${ARCH}=${want:-?}" >&2
      fail=1
    fi
    grep -m1 "^${var}_VERSION=" "$HERE/core-versions.env" | cut -d= -f2 >"$OUT/$name-linux-$arch.version"
  done
done
rm -rf "$SRC"
[ "$fail" = 0 ] || { echo "docker-cores: SHA-256 differs from scripts/core-versions.env — not putting these binaries into the image" >&2; exit 5; }
