#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-/sdcard/Download/DSH-Go/ksu-tproxy-v1.0.0.zip}"
BIN="$ROOT/bin/mihomo"
URL="https://github.com/MetaCubeX/mihomo/releases/download/v1.19.35/mihomo-android-arm64-v8-v1.19.35.gz"
SHA="e46bfa99847ccfd88e68cd5b3afc522d90b132fd7b699ea92f4527ef13f86a79"

if [ ! -f "$BIN" ]; then
  mkdir -p "$ROOT/bin"
  echo "[build] downloading mihomo v1.19.35 android arm64-v8a..."
  wget -q -O "$BIN.gz" "$URL"
  gzip -dc "$BIN.gz" > "$BIN"
  rm -f "$BIN.gz"
  chmod 0755 "$BIN"
fi
printf '%s  %s\n' "$SHA" "$BIN" | sha256sum -c -

chmod 0755 "$ROOT/bin/mihomo" "$ROOT/service.sh" "$ROOT/customize.sh" "$ROOT/uninstall.sh" "$ROOT/scripts/tproxy.sh"

python3 - "$ROOT" "$OUT" <<'PY'
import os, stat, sys, zipfile
root, out = sys.argv[1], sys.argv[2]
exec_files = {
    'bin/mihomo', 'service.sh', 'customize.sh', 'uninstall.sh', 'scripts/tproxy.sh',
}
entries = []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in {'.git', '__pycache__'}]
    for name in filenames:
        if name == 'build.sh' or name.endswith('.pyc'):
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
