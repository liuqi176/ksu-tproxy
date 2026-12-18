#!/usr/bin/env bash
set -euo pipefail

# Build Concord's Android arm64 standalone core (concord run) and copy it to bin/.
# Requirements: Rust 1.100.0 + aarch64-linux-android target, Android NDK r27c,
# host clang-18/clang++-18, lld, cmake, make, perl, python3, protoc.
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="${CONCORD_SRC:-$ROOT/.build/concord-src}"
REV="3eb1c48768551095ed85057169bfd1ab760c0261"
NDK="${ANDROID_NDK_HOME:-/root/android/android-ndk-r27c}"
API="${CONCORD_API_LEVEL:-30}"
TOOLCHAIN="$(find "$NDK/toolchains/llvm/prebuilt" -mindepth 1 -maxdepth 1 -type d | head -1)"
SYSROOT="$TOOLCHAIN/sysroot"
RESOURCE_DIR="$TOOLCHAIN/lib/clang/18"
WRAP="$ROOT/.build/ndk-wrap"
mkdir -p "$WRAP" "$ROOT/bin"

CLANG="$(command -v clang-18 || command -v clang)"
CXX="$(command -v clang++-18 || command -v clang++)"
AR="$(command -v llvm-ar-18 || command -v llvm-ar)"
RANLIB="$(command -v llvm-ranlib-18 || command -v llvm-ranlib)"
STRIP="$(command -v llvm-strip-18 || command -v llvm-strip)"

cat > "$WRAP/aarch64-linux-android${API}-clang" <<EOF
#!/bin/sh
exec "$CLANG" --target=aarch64-linux-android${API} --sysroot=$SYSROOT -rtlib=compiler-rt -resource-dir=$RESOURCE_DIR -fuse-ld=lld "\$@"
EOF
cat > "$WRAP/aarch64-linux-android${API}-clang++" <<EOF
#!/bin/sh
exec "$CXX" --target=aarch64-linux-android${API} --sysroot=$SYSROOT -rtlib=compiler-rt -resource-dir=$RESOURCE_DIR -fuse-ld=lld "\$@" -L$RESOURCE_DIR/lib/linux/aarch64 -lunwind
EOF
chmod 0755 "$WRAP/aarch64-linux-android${API}-clang" "$WRAP/aarch64-linux-android${API}-clang++"

# boring-sys hard-codes the NDK toolchain file. Point its compiler variables at
# the host clang wrappers so an arm64 host does not need x86_64 NDK binaries.
python3 - "$NDK" "$WRAP/aarch64-linux-android${API}-clang" "$WRAP/aarch64-linux-android${API}-clang++" "$AR" "$RANLIB" "$STRIP" <<'PY'
import re
import sys
from pathlib import Path

ndk, cc, cxx, ar, ranlib, strip = map(str, sys.argv[1:])
p = Path(ndk) / "build/cmake/android-legacy.toolchain.cmake"
backup = p.with_name(p.name + ".orig")
if not backup.exists():
    backup.write_text(p.read_text())
s = p.read_text()

def setv(name, value):
    global s
    pat = rf"set\({name}\s*\n?\s*\"[^\"]*\"\)"
    s, n = re.subn(pat, f'set({name} "{value}")', s, count=1)
    if n != 1:
        raise SystemExit(f"cannot patch {name} in {p}")

setv("ANDROID_C_COMPILER", cc)
setv("ANDROID_CXX_COMPILER", cxx)
setv("ANDROID_ASM_COMPILER", cc)
setv("ANDROID_AR", ar)
setv("ANDROID_RANLIB", ranlib)
setv("ANDROID_STRIP", strip)
p.write_text(s)
PY

if [ ! -d "$SRC/.git" ]; then
  mkdir -p "$(dirname "$SRC")"
  git clone --filter=blob:none --no-checkout https://github.com/concord-net/concord.git "$SRC"
fi
if ! git -C "$SRC" cat-file -e "$REV^{commit}" 2>/dev/null; then
  git -C "$SRC" fetch --depth 1 origin "$REV" 2>/dev/null || git -C "$SRC" fetch --depth 1 origin main
fi
git -C "$SRC" checkout --detach "$REV" 2>/dev/null || git -C "$SRC" checkout --detach FETCH_HEAD

source "$HOME/.cargo/env" 2>/dev/null || true
export RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-1.100.0}"
export CC_aarch64_linux_android="$WRAP/aarch64-linux-android${API}-clang"
export CXX_aarch64_linux_android="$WRAP/aarch64-linux-android${API}-clang++"
export AR_aarch64_linux_android="$AR"
export RANLIB_aarch64_linux_android="$RANLIB"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
export CARGO_TARGET_DIR="${CONCORD_TARGET_DIR:-$ROOT/.build/concord-target}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
export ANDROID_NDK_HOME="$NDK"
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$SYSROOT --target=aarch64-linux-android${API}"
export CARGO_PROFILE_RELEASE_LTO="${CARGO_PROFILE_RELEASE_LTO:-off}"
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS="${CARGO_PROFILE_RELEASE_CODEGEN_UNITS:-8}"
export CARGO_PROFILE_RELEASE_OPT_LEVEL="${CARGO_PROFILE_RELEASE_OPT_LEVEL:-z}"

cargo build --release --target aarch64-linux-android -p concord-desktop --manifest-path "$SRC/Cargo.toml"
install -m 0755 "$CARGO_TARGET_DIR/aarch64-linux-android/release/concord" "$ROOT/bin/concord"
install -m 0644 "$SYSROOT/usr/lib/aarch64-linux-android/libc++_shared.so" "$ROOT/bin/libc++_shared.so"
sha256sum "$ROOT/bin/concord" "$ROOT/bin/libc++_shared.so"
