#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-/sdcard/Download/DSH-Go/ksu-tproxy-v1.1.22.zip}"
BIN="$ROOT/bin/mihomo"
SHA="a0879a9cd81da58a2096ad1490c03091d1c8fb085358d69868271d96e9d0da38"
CONCORD="$ROOT/bin/concord"
CONCORD_SHA="fa5176703459aee53143410b749391efd06bbfc7fa645f2ae89832b13fb0aeff"
CONCORD_LIB="$ROOT/bin/libc++_shared.so"

if [ ! -f "$BIN" ]; then
  if [ -x "$ROOT/build_mihomo_lowmem.sh" ]; then
    "$ROOT/build_mihomo_lowmem.sh"
  else
    echo "[build] missing bin/mihomo; run build_mihomo_lowmem.sh first" >&2
    exit 1
  fi
fi
printf '%s  %s\n' "$SHA" "$BIN" | sha256sum -c -

if [ ! -f "$CONCORD" ] || [ ! -f "$CONCORD_LIB" ]; then
  if [ -x "$ROOT/build_concord_android.sh" ]; then
    "$ROOT/build_concord_android.sh"
  else
    echo "[build] missing bin/concord or bin/libc++_shared.so; run build_concord_android.sh first" >&2
    exit 1
  fi
fi
printf '%s  %s\n' "$CONCORD_SHA" "$CONCORD" | sha256sum -c -

chmod 0755 "$ROOT/bin/mihomo" "$CONCORD" "$ROOT/service.sh" "$ROOT/customize.sh" "$ROOT/uninstall.sh" "$ROOT/scripts/tproxy.sh"
chmod 0644 "$CONCORD_LIB"

python3 - "$ROOT" "$OUT" <<'PY'
import os, stat, sys, zipfile
root, out = sys.argv[1], sys.argv[2]
exec_files = {
    'bin/mihomo', 'bin/concord', 'service.sh', 'customize.sh', 'uninstall.sh', 'scripts/tproxy.sh',
}
entries = []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in {'.git', '__pycache__', '.build'}]
    for name in filenames:
        if name in {'build.sh', 'build_mihomo_lowmem.sh', 'build_concord_android.sh'} or name.endswith('.pyc'):
            continue
        full = os.path.join(dirpath, name)
        rel = os.path.relpath(full, root).replace(os.sep, '/')
        if rel.startswith('data/'):
            continue
        entries.append((full, rel))
entries.sort(key=lambda x: x[1])
os.makedirs(os.path.dirname(out), exist_ok=True)
with zipfile.ZipFile(out, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for full, rel in entries:
        zi = zipfile.ZipInfo(rel)
        zi.date_time = (2026, 12, 15, 0, 0, 0)
        zi.compress_type = zipfile.ZIP_DEFLATED
        mode = 0o755 if rel in exec_files else 0o644
        zi.external_attr = (mode << 16)
        with open(full, 'rb') as f:
            z.writestr(zi, f.read())
print(f'[build] wrote {out} ({os.path.getsize(out) / 1048576:.2f} MiB, {len(entries)} files)')
PY
sha256sum "$OUT"
