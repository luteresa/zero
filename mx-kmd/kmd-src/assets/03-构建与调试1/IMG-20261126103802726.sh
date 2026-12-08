#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

KVER=$(uname -r)
KDIR=/lib/modules/$KVER/build
ARCH=$(uname -m)
JOBS=$(nproc)

if [ "$ARCH" = aarch64 ]; then ARCH=arm64; fi
if [ "$JOBS" -gt 16 ]; then JOBS=16; fi

usage() {
  echo "用法: $0 [build|clean|distclean]"
  echo "  build      增量编译（默认）"
  echo "  clean      删除中间件，保留 config.h"
  echo "  distclean  彻底清理，含 configure/config.h"
  exit 1
}

case "${1:-build}" in
build)
  [ -d "$KDIR" ] || { echo "no kernel headers: $KDIR"; exit 1; }
  if [ "${SKIP_PREBUILD:-0}" != 1 ]; then
    echo ">>> pre-build for $KVER"
    ./dkms/pre-build.sh "$KVER"
  fi
  echo ">>> make gpu"
  make ARCH="$ARCH" -j"$JOBS" KERNEL_PATH="$KDIR" \
       MXCD_STATIC_PEER_MEM_SUPPORT=y gpu
  echo ">>> ok:"; ls -lh metaxgpu/metax.ko
  ;;

clean)
  [ -d "$KDIR" ] || { echo "no kernel headers: $KDIR"; exit 1; }
  echo ">>> make clean"
  make ARCH="$ARCH" KERNEL_PATH="$KDIR" clean
  echo ">>> 已删除 .o/.ko/.cmd/Module.symvers（config.h 保留）"
  ;;

distclean)
  [ -d "$KDIR" ] || { echo "no kernel headers: $KDIR"; exit 1; }
  echo ">>> make clean_dkms"
  make ARCH="$ARCH" KERNEL_PATH="$KDIR" clean_dkms
  echo ">>> 已回到干净源码树（下次 build 会重新跑 pre-build）"
  ;;

strip)
  [ -f metaxgpu/metax.ko ] || { echo "先 build"; exit 1; }
  cp metaxgpu/metax.ko metaxgpu/metax.ko.debug
  strip --strip-debug metaxgpu/metax.ko
  ls -lh metaxgpu/metax.ko metaxgpu/metax.ko.debug
  ;;
*)
  usage
  ;;
esac

