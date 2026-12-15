#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="${MIHOMO_SRC:-$ROOT/.build/mihomo-src}"
VERSION="v1.19.35"
BUILD_TIME="2026-12-15T14:00:00Z"
TAGS="with_gvisor with_low_memory no_tailscale no_zerotier no_easytier no_fake_tcp"
BIN="$ROOT/bin/mihomo"
EXPECTED_SHA="a0879a9cd81da58a2096ad1490c03091d1c8fb085358d69868271d96e9d0da38"

if [ ! -d "$SRC/.git" ]; then
  mkdir -p "$(dirname "$SRC")"
  git clone --depth 1 --branch "$VERSION" https://github.com/MetaCubeX/mihomo.git "$SRC"
fi

cd "$SRC"
CUR="$(git describe --tags --exact-match 2>/dev/null || true)"
if [ "$CUR" != "$VERSION" ]; then
  git fetch --depth 1 origin "refs/tags/$VERSION:refs/tags/$VERSION" 2>/dev/null || true
  git checkout --detach "$VERSION"
fi

mkdir -p "$ROOT/bin"
GOOS=android GOARCH=arm64 CGO_ENABLED=0 GOTOOLCHAIN=go1.22.2 \
  go build -trimpath -buildvcs=false -tags "$TAGS" \
  -ldflags "-X github.com/metacubex/mihomo/constant.Version=${VERSION}-lowmem -X github.com/metacubex/mihomo/constant.BuildTime=${BUILD_TIME} -s -w -buildid=" \
  -o "$BIN" .
chmod 0755 "$BIN"
printf '%s  %s\n' "$EXPECTED_SHA" "$BIN" | sha256sum -c -
ls -l "$BIN"
