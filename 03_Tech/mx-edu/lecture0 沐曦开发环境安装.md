---
title: lecture沐曦开发环境安装
aliases: []
tags: []
category:
type:
created: 2026-11-24
updated: 2026-11-24
status: 草稿
summary:
---
# 1 安装工具包
## 1.1 SDK开发工具包
![[IMG-20261123164533252.png]]
https://developer.metax-tech.com/softnova/download?dimension=metax&deliver_type=%E5%88%86%E5%B1%82%E5%8C%85&package_kind=SDK&chip_name=
解压
```shell
sudo tar -xvf maca-sdk-3.9.1.6-deb-x86_64.tar.xz
```
安装
```shell
sudo ./mxmaca-sdk-install.sh -f
```
## 1.2 安装驱动
https://developer.metax-tech.com/softnova/download?package_kind=Driver&dimension=metax&chip_name=&deliver_type=%E5%88%86%E5%B1%82%E5%8C%85
![[IMG-20261123164730583.png]]
解压
```SHELL
sudo chmod +x metax-driver-3.9.1.33-deb-x86_64.run
```
安装
```SHELL
sudo ./metax-driver-3.9.1.33-deb-x86_64.run -- -f
```

驱动对内核版本有依赖，UBUNTU24.04默认7.0版本未支持，降级到6.8，编译正常；
## 1.3 docker镜像

https://developer.metax-tech.com/softnova/docker?chip_name=MXC600&package_kind=MXMACA&dimension=docker&deliver_type=%E5%88%86%E5%B1%82%E5%8C%85&arch=amd64&system=ubuntu

![[IMG-20261123165035902.png]]
X86 + GPU PA板
IP：10.16.10.58
用户名：xilect
密码：xilect_1234
已安装docker

 镜像：只有 1 个
```shell
xilect@xilect-Default-string:~$ docker image ls
IMAGE                                                    ID             DISK USAGE   CONTENT SIZE   EXTRA
vllm-metax:0.29.0-maca.ai3.9.0.9-copy-maca.ai3.11.0.10   598a78560315       43.1GB           14GB    U
```
打个短标签
```shell
docker tag vllm-metax:0.29.0-maca.ai3.9.0.9-copy-maca.ai3.11.0.10 vllm-metax:dev
```
新建一个干净的，按原容器的参数来：
```shell
docker run -itd --name kmd-dev \
  --runtime=metax \
  --privileged \
  --ipc=host --network=host \
  --shm-size=64g \
  --device=/dev/dri --device=/dev/mxcd \
  -v /home/xilect/leonyu:/workspace \
  -v /home/xilect/models:/model_weights \
  -w /workspace \
  -e MACA_MPS_MODE=1 \
  -e TZ=Asia/Shanghai \
  vllm-metax:dev \
  /bin/bash -c "sleep infinity"
```

docker使用脚本
```shell
#!/usr/bin/env bash
# docker_metax.sh —— 在 MetaX 机器上按目录进出开发容器
#
#   ./docker_metax.sh                 进入当前目录对应的容器（不存在则创建）
#   ./docker_metax.sh /path/to/dir    进入指定目录对应的容器
#   ./docker_metax.sh status          查看当前目录的容器状态
#   ./docker_metax.sh stop            停止容器
#   ./docker_metax.sh rm              删除容器（容器层改动丢失，挂载目录不受影响）
#   ./docker_metax.sh list            列出本机所有 metax- 容器
#
# 设计要点：
#   1) 一个目录一个容器。容器名 = metax-<目录名>-<路径哈希前8位>。
#      docker start 无法改挂载点，所以用"每目录一容器"保证挂载永远正确。
#   2) 容器不删，只停。exit 退出即停容器，但容器层（pip 装的包、改的配置）保留。
#   3) 挂载路径与宿主机完全一致（-v "$PWD:$PWD"），进容器不用重新认路。
#   4) 自动补组名：镜像 /etc/group 里没有宿主 video/render 的 gid 时，会派生一层
#      极薄的镜像（base 不变）来登记组名，避免容器内 id/groups 刷
#      "cannot find name for group ID 992"。
#
# 环境变量：
#   METAX_IMAGE   镜像名，默认 vllm-metax:dev（不存在时自动从 vllm-metax:* 打标签）
#   METAX_SHM     共享内存，默认 16g
#   METAX_ROOT=1  以 root 进容器（默认用你的 uid，文件归属正确；装 apt 包时才需要 root）
#   METAX_EXTRA   追加给 docker run 的参数，例如 METAX_EXTRA="-p 8000:8000"
#   METAX_PATH    容器内 PATH，默认把 /opt/conda/bin 放在最前（torch 装在这里）
#   METAX_DRIVER  宿主驱动用户态目录，默认 /opt/mxdriver，会只读挂进容器覆盖镜像内版本

set -uo pipefail

IMAGE="${METAX_IMAGE:-vllm-metax:dev}"
SHM="${METAX_SHM:-16g}"
EXTRA="${METAX_EXTRA:-}"
DRIVER="${METAX_DRIVER:-/opt/mxdriver}"
PATH_IN_CONTAINER="${METAX_PATH:-/opt/conda/bin:/opt/maca/bin:/opt/maca/mxgpu_llvm/bin:/opt/maca/ompi/bin:/opt/maca/ucx/bin:/opt/mxdriver/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"

c_info() { printf '\033[36m[metax]\033[0m %s\n' "$*"; }
c_warn() { printf '\033[33m[metax]\033[0m %s\n' "$*"; }
c_die()  { printf '\033[31m[metax]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
}

# ---------- 参数解析 ----------
ACTION=enter
TARGET_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    enter|status|stop|rm|list) ACTION="$1"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) c_die "未知选项：$1（用 --help 查看用法）" ;;
    *) TARGET_ARG="$1"; shift ;;
  esac
done

# ---------- 定位目录、算出容器名 ----------
if [ "$ACTION" = list ]; then
  command -v docker >/dev/null || c_die "找不到 docker 命令"
  docker ps -a --filter 'name=^metax-' \
    --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}'
  exit 0
fi

TARGET="$(cd "${TARGET_ARG:-$PWD}" 2>/dev/null && pwd)" \
  || c_die "目录不存在或不可访问：${TARGET_ARG:-$PWD}"

HASH="$(printf '%s' "$TARGET" | md5sum | cut -c1-8)"
BASE="$(basename "$TARGET" | tr -cd 'A-Za-z0-9._-' | cut -c1-24)"
NAME="metax-${BASE:-root}-${HASH}"

exists()     { docker inspect -f '{{.Id}}' "$NAME" >/dev/null 2>&1; }
is_running() { [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = "true" ]; }

# ---------- 子命令 ----------
case "$ACTION" in
  status)
    if exists; then
      docker ps -a --filter "name=^${NAME}$" \
        --format '  容器  {{.Names}}  {{.Status}}'
      printf '  挂载  %s\n' "$TARGET"
    else
      c_info "容器 $NAME 尚未创建（首次运行 ./docker_metax.sh 会自动建）"
    fi
    exit 0 ;;
  stop)
    if is_running; then
      docker stop "$NAME" >/dev/null && c_info "已停止 $NAME"
    else
      c_info "$NAME 本来就没在运行"
    fi
    exit 0 ;;
  rm)
    if exists; then
      docker rm -f "$NAME" >/dev/null && c_info "已删除 $NAME，下次运行会重建"
    else
      c_info "$NAME 不存在，无需处理"
    fi
    exit 0 ;;
esac

# ---------- 前置检查 ----------
command -v docker >/dev/null || c_die "找不到 docker 命令"
docker info >/dev/null 2>&1 || c_die "docker 守护进程不可用（检查 systemctl status docker，或当前用户是否在 docker 组）"

ensure_image() {
  docker image inspect "$IMAGE" >/dev/null 2>&1 && return 0
  local found
  found="$(docker images --format '{{.Repository}}:{{.Tag}}' \
           | grep -m1 '^vllm-metax:' | grep -v ':dev$' || true)"
  [ -n "$found" ] || return 1
  docker tag "$found" "$IMAGE" >/dev/null 2>&1 || return 1
  c_info "已把 $found 打标签为 $IMAGE（以后命令更短）"
  return 0
}

# 没有终端时（比如 ssh 直接执行命令）降级为 -i，避免 "input device is not a TTY"
if [ -t 0 ] && [ -t 1 ]; then TTY=(-it); else TTY=(-i); fi

# ---------- 进入 ----------
if exists; then
  if is_running; then
    c_warn "容器已在运行（可能另一个终端在里面）。本次以 exec 进入，exit 只退出终端，容器继续跑。"
    docker exec "${TTY[@]}" -w "$TARGET" "$NAME" bash
    exit $?
  fi
  c_info "启动已有容器 $NAME"
  c_info "挂载目录 $TARGET  →  容器内同一路径；执行 exit 容器随即停止。"
  docker start -ai "$NAME"
  exit $?
fi

ensure_image || c_die "找不到镜像 vllm-metax:*，请用 METAX_IMAGE=<镜像tag> 指定"

# ---------- 补齐容器内缺失的组名 ----------
# /dev/dri/renderD128 的属组是 render(992)，镜像的 /etc/group 里没有这个 gid，
# 于是容器里 id / groups / ls -l 会一直打印 "cannot find name for group ID 992"。
# 派生一层极薄的镜像把组名补上（图层与基础镜像共享，几乎不占空间）。
GID_ADD=()
for _g in video render; do
  _gid="$(getent group "$_g" 2>/dev/null | cut -d: -f3)"
  [ -n "${_gid:-}" ] && GID_ADD+=("$_g:$_gid")
done

ensure_group_names() {
  [ ${#GID_ADD[@]} -gt 0 ] || return 0
  local have item name gid missing="" tag
  have="$(docker run --rm --entrypoint sh "$IMAGE" -c 'cat /etc/group' 2>/dev/null || true)"
  for item in "${GID_ADD[@]}"; do
    name="${item%%:*}"; gid="${item##*:}"
    printf '%s\n' "$have" | awk -F: -v g="$gid" '$3==g{f=1} END{exit !f}' && continue
    missing+="RUN groupadd -g $gid $name 2>/dev/null || true"$'\n'
  done
  [ -n "$missing" ] || return 0

  tag="$IMAGE-g$(printf '%s' "${GID_ADD[*]}" | md5sum | cut -c1-6)"
  if ! docker image inspect "$tag" >/dev/null 2>&1; then
    mkdir -p "$HOME/.metax-build" || return 0
    printf 'FROM %s\n%b' "$IMAGE" "$missing" > "$HOME/.metax-build/Dockerfile"
    DOCKER_BUILDKIT=0 docker build -q -t "$tag" "$HOME/.metax-build" >/dev/null 2>&1 || {
      c_warn "补组名镜像构建失败，继续用原镜像（只会多一行 group 提示，不影响功能）"
      return 0
    }
    c_info "已生成补组名镜像 $tag（只多一个图层，基础镜像不变）"
  fi
  IMAGE="$tag"
}
ensure_group_names

RUN_ARGS=(
  --runtime=metax
  --privileged
  --ipc=host
  --network=host
  --shm-size "$SHM"
  -v "$TARGET:$TARGET"
  -w "$TARGET"
  -e TZ=Asia/Shanghai
  -e MACA_MPS_MODE=1
  -e PATH="$PATH_IN_CONTAINER"
)

# 默认【不】挂宿主机的 /opt/mxdriver。
# 实测可用的组合是：宿主机内核驱动 3.10.33 + 镜像自带的 3.9.0.14 用户态。
# 反过来把宿主用户态挂进去，会覆盖镜像内版本，torch 直接报
# "CUDA driver initialization failed"。确实需要覆盖时才设 METAX_MOUNT_DRIVER=1。
if [ "${METAX_MOUNT_DRIVER:-0}" = "1" ] && [ -d "$DRIVER" ]; then
  RUN_ARGS+=( -v "$DRIVER:$DRIVER:ro" )
fi

[ -e /dev/mxcd ] && RUN_ARGS+=( --device=/dev/mxcd )
[ -e /dev/dri ]  && RUN_ARGS+=( --device=/dev/dri )

if [ "${METAX_ROOT:-0}" != "1" ]; then
  RUN_ARGS+=( --user "$(id -u):$(id -g)" -e HOME=/tmp/metax-home )
  # /dev/mxcd 是 root:video 0660，/dev/dri 通常也是 video 组。
  # 只用 --user 不带组，容器里读不到设备，torch 会报
  # "CUDA driver initialization failed"（而 root 跑是正常的，很容易误判成版本问题）。
  for _item in "${GID_ADD[@]}"; do
    RUN_ARGS+=( --group-add "${_item##*:}" )
  done
fi

if [ -n "$EXTRA" ]; then
  RUN_ARGS+=( $EXTRA )
fi

c_info "首次创建容器 $NAME"
c_info "镜像 $IMAGE，挂载 $TARGET  →  容器内同一路径，exit 即停止。"
docker run "${TTY[@]}" --name "$NAME" "${RUN_ARGS[@]}" "$IMAGE" \
  /bin/bash -c 'mkdir -p "$HOME" 2>/dev/null; exec bash'

echo
c_info "已退出容器。"
docker ps -a --filter "name=^${NAME}$" --format '  容器  {{.Names}}  {{.Status}}'
c_info "文件都在 $TARGET 下，容器停止不影响；下次直接 ./docker_metax.sh 再进。"
```
# 2.配置环境变量
环境相关
```SHELL
export PATH=$PATH:/opt/maca/mxgpu_llvm/bin:/opt/maca/bin
export MACA_PATH=/opt/maca
export LD_LIBRARY_PATH=/opt/maca/lib:/opt/maca/mxgpu_llvm/lib
```

```shell
export CUCC_PATH=/opt/maca/tools/cu-bridge
export PATH=${CUCC_PATH}/bin:${CUCC_PATH}/tools:${PATH}
export MACA_PATH=/opt/maca
export CUDA_PATH=${CUCC_PATH}
```

```
macainfo报段错误，修改"/dev/mxcd"访问权限
 1） 建规则
```shell
 echo 'KERNEL=="mxcd", MODE="0660", GROUP="render"' | sudo tee /etc/udev/rules.d/99-metax-mxcd.rules sudo udevadm control --reload-rules sudo udevadm trigger --name-match=mxcd 
```
2）用户加组 
```shell
sudo usermod -aG render xilect 
```
3)立刻验证（不用重登） 
```shell
ls -l /dev/mxcd sg render -c "macainfo | head -6"
```

# 3.驱动编译
## 3.1 准备驱动及内核源码
（1）kmd代码
安装驱动包后，kmd代码在/usr/src/metax-linux-3.10.33/，拷贝一份，做调试修改用
```shell
sudo chown -R "$USER:$USER" /usr/src/metax-linux-3.10.33
cp -a /usr/src/metax-linux-3.10.33/ ~/leonyu/metax-linux
cd ~/leonyu/metax-linux

git init
git config user.name  "xilect"
git config user.email "xilect@localhost"
git add -A
git commit -m "baseline: metax-linux 3.10.33 as installed"
```

**调试方法：拷贝代码，手工用 `insmod` 加载实验版本，不替换 `/lib/modules/` 下的正式模块。**​ 

这样最坏的情况是系统崩溃、重启，重启后自动加载的仍是 DKMS 编译的原厂版本，环境自动恢复。

（2）下载内核源码：

```shell
mkdir -p ~/leonyu/kernel-src && cd ~/leonyu/kernel-src 
apt-get source linux-hwe-7.0 
```

```shell
cd ~/leonyu
ln -sfn /home/xilect/leonyu/kernel-src/linux-hwe-7.0-7.0.0 kernel
```
构建源码工程：
```shell
cd ~/leonyu && ctags -R --languages=C --c-kinds=+p \ kernel/include kernel/drivers/gpu/drm metax-linux
```

```shell
cd ~/leonyu 
find kernel/include kernel/drivers/gpu/drm metax-linux -name '*.[ch]' > cscope.files 
wc -l cscope.files 
cscope -bqk -i cscope.files
```
~/.vimrc 添加
```shell
set tags=./tags,tags
set cscopetag
if filereadable("cscope.out")
  cs add cscope.out
endif
```
重建脚本：gen-tags.sh
```shell
#!/bin/bash 
set -euo pipefail
cd "$HOME/leonyu" 
find kernel/include kernel/drivers/gpu/drm metax-linux -name '*.[ch]' > cscope.files 
ctags -R --languages=C --c-kinds=+p kernel/include kernel/drivers/gpu/drm metax-linux 
cscope -bqk -i cscope.files 
echo "ok: $(wc -l < cscope.files) files | tags $(du -h tags | cut -f1)"
```

## 3.2 编译驱动：build.sh
```shell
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
```
## 3.3 安装调试 install.sh
```shell
sudo rmmod metax 2>/dev/null || echo "(还没加载)"
sudo insmod ./metaxgpu/metax.ko
lsmod | grep metax
sudo dmesg | tail -20
```

## 3.4 替换正式版本
修改好，确认没问题，拷贝回内核默认路径
```shell
sudo rsync -a --exclude='.git' --exclude='*.o' --exclude='*.ko' ~/metax-linux/ /usr/src/metax-linux-3.10.33/
sudo dkms remove metax-linux/3.10.33 --all
sudo dkms install metax-linux/3.10.33 -k $(uname -r)
```






---

## 参考链接

沐曦通用GPU快速上手指南：
https://developer.metax-tech.com/api/client/document/preview/%E5%AE%89%E8%A3%85%E6%8C%87%E5%8D%97/%E5%BF%AB%E9%80%9F%E4%B8%8A%E6%89%8B%E6%8C%87%E5%8D%97/MXC500/3.10.1/index.html