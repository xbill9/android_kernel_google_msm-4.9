#!/bin/bash
# Build the kernel outside the platform build, with the LineageOS 24.0 tree's prebuilt toolchain
# and the ROM's own kernel config (LTO, CFI).
#   kbuild.sh --rom        the kernel that `sargo test` tests and the ROM ships: checks this tree's
#                          newest kernel commit out in the ROM tree and builds the image, device
#                          trees and modules in the ROM's KERNEL_OBJ, with the ROM's paths and
#                          names, so that the ROM build after it finds nothing to redo.
#   kbuild.sh [target...]  compile this tree as it is, in KOUT (default target Image.lz4; for
#                          example net/ipv4/tcp.o: one file). For compile checks.
# Env: KOUT (default /android/sargo-bpf-test/kout; not used by --rom), LINEAGE_TREE, JOBS.
# Exit status is make's; the image is arch/arm64/boot/Image.lz4 in the output directory.
set -u
SRC=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)
# The physical path, as the platform build has it: the commands kbuild saves contain it, and a
# different spelling of the same directory recompiles everything.
B=$(readlink -f "${LINEAGE_TREE:-$HOME/android/lineage-24.0}")
ROMOBJ=$B/out/target/product/sargo/obj/KERNEL_OBJ
DEFCONFIG=
if [ "${1:-}" = --rom ]; then
  # The newest commit that changed the kernel source, not HEAD: the version string carries the
  # commit id, and a new id alone relinks the whole kernel (full LTO).
  KC=$(git -C "$SRC" log -1 --format=%H HEAD -- . ':(exclude)backport-tools' ':(exclude,glob)*.md')
  K=$B/kernel/google/msm-4.9
  if [ "$(git -C "$K" rev-parse HEAD)" != "$KC" ]; then
    git -C "$K" fetch -q --depth=1 "file://$SRC" "$KC" && git -C "$K" checkout -q "$KC" || exit 1
  fi
  SRC=$K; KOUT=$ROMOBJ
  # The names the platform build's sandbox gives (compile.h: a change relinks the kernel).
  export KBUILD_BUILD_USER=nobody KBUILD_BUILD_HOST=android-build
  DEFCONFIG=$SRC/arch/arm64/configs/bonito_defconfig
  set -- Image.lz4 dtbs modules
fi
KOUT=${KOUT:-/android/sargo-bpf-test/kout}
mkdir -p "$KOUT"
if [ -z "$DEFCONFIG" ] && ! cmp -s "$ROMOBJ/.config" "$KOUT/.config"; then
  cp "$ROMOBJ/.config" "$KOUT/.config" || { echo "no ROM kernel config; run kbuild.sh --rom first"; exit 1; }
fi
CL=$B/prebuilts/clang/kernel/linux-x86/clang-r416183b
KT=$B/prebuilts/kernel-build-tools/linux-x86
BT=$B/prebuilts/build-tools
SYS=--sysroot=$B/prebuilts/gcc/linux-x86/host/x86_64-linux-glibc2.17-4.8/sysroot
# Failing gcc/cc stubs first on PATH, so nothing falls back to the host GCC unnoticed.
SHIM=$KOUT/.shim; mkdir -p "$SHIM"
for c in gcc g++ cc c++; do printf '#!/bin/sh\necho "host $0 called: $*" >&2\nexit 1\n' > "$SHIM/$c"; chmod +x "$SHIM/$c"; done
ln -sf "$KT/bin/dtc" "$SHIM/dtc"
DTC=$KT/bin/dtc
[ -n "$DEFCONFIG" ] && [ -x "$B/out/host/linux-x86/bin/dtc" ] && DTC=$B/out/host/linux-x86/bin/dtc
kmake() {
  PATH=$SHIM:$B/prebuilts/tools-lineage/linux-x86/bin:$BT/linux-x86/bin:$CL/bin:$PATH \
  BISON_PKGDATADIR=$BT/common/bison \
  "$BT/linux-x86/bin/make" -j"${JOBS:-10}" -C "$SRC" O="$KOUT" ARCH=arm64 \
  HOSTCFLAGS="$SYS -I$KT/include" \
  HOSTLDFLAGS="$SYS -Wl,-rpath,$KT/lib64 -L $KT/lib64 -fuse-ld=lld --rtlib=compiler-rt" \
  LLVM=1 LLVM_IAS=1 LZ4=$KT/bin/lz4 \
  LEX=$BT/linux-x86/bin/flex YACC=$BT/linux-x86/bin/bison M4=$BT/linux-x86/bin/m4 \
  CROSS_COMPILE=$B/prebuilts/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-android- \
  CROSS_COMPILE_ARM32=$B/prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9/bin/arm-linux-androideabi- \
  HOSTCC=$CL/bin/clang HOSTCXX=$CL/bin/clang++ HOSTLD=$CL/bin/ld.lld HOSTAR=$CL/bin/llvm-ar \
  DTC_EXT=$DTC CLANG_TRIPLE=aarch64-linux-gnu- CC=clang \
  PAHOLE=$KT/bin/pahole "$@"
}
# The ROM's config is its defconfig through olddefconfig (LineageOS make-kernel-config).
if [ -n "$DEFCONFIG" ] && [ "$DEFCONFIG" -nt "$KOUT/.config" -o ! -s "$KOUT/.config" ]; then
  cp "$DEFCONFIG" "$KOUT/.config" && kmake olddefconfig || exit 1
fi
kmake "${@:-Image.lz4}"
