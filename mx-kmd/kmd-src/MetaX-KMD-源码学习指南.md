---
title: MetaX GPU KMD 源码学习指南 V3(独立完整版)
version: metax-linux-3.10.33
repo: /home/leon/work/metax-dev
created: 2026-11-25
---

# MetaX GPU KMD 源码学习指南 V3

> [!info] 这份文档怎么用
> 目标只有一个:**用最短时间吃透这套驱动的架构和技术实现,然后能动手修 bug、开发 feature。**
> 全文分三部分:
> **第一部分(第 1–5 节)建立架构认知**, 读完能定位任何一段代码在整体里的位置;
> **第二部分(第 6–9 节)讲技术实现**,内存、用户态路径、兼容机制、可观测性;
> **第三部分(第 10–12 节)是实操**,阅读路线、按改动类型找入口、动手检查清单。
>
> 标注:**[已核对]** = 在本仓库用 `grep` / `nm` / `readelf` 验证过(行号对应当前源码);**[推测]** = 由符号名或字符串推断,需在真机确认。

---

## 0. 开始前的三个前提

**前提一:你能改的代码不到一半,而且边界是确定的。** 
开源部分约 2.7 万行 `.c`,闭源部分是一个 2.2 MB 的预编译目标文件 `metaxobj/out/metax_obj.o_binary`。调度、命令队列、页表、中断、固件协议、四种芯片的寄存器操作、`/dev/mxcd` 的全部 ioctl 都在闭源层。开源层是围绕它的"操作系统胶水"。**先接受这个边界,才不会把时间花在找不存在的源码上。**

**前提二:这份代码有三层"让它在 Linux 4.14–6.16 都能编译"的噪音。**
满屏的 `#if DRM_VERSION_CODE >= …`、`#ifdef HAVE_XXX`、`mxksp_*` 别名不是设计,是妥协。**读的时候只看你自己内核对应的那一支。**

**前提三:`/dev/mxcd` 才是主入口,DRM 只是配角。**
DRM 在这里没有显示功能,只负责 GEM 对象和 render node 权限。搞不清这一点,读代码会一直别扭。

---

# 第一部分:架构

## 1. 一页纸全局图

```mermaid
graph TB
    subgraph user["用户态"]
        UMD["GPU 用户态驱动 / Runtime"]
        TOOL["mx-smi / daemon / 诊断工具"]
    end

    subgraph ko["metax.ko —— 链接成一个内核模块"]
        subgraph open["开源适配层 GPL-2.0 · ≈2.7 万行"]
            SHELL["mxcd/<br/>字符设备外壳 · mmap 分发"]
            GLUE["metaxgpu/ common/ kernel/<br/>PCI · DRM · TTM 胶水 · BO 生命周期 · mxos_ 封装 · 日志 · RAS"]
        end
        subgraph closed["闭源核心层 Proprietary · 2.2MB ELF · 4100+ 符号"]
            CORE["mxcd 核心<br/>process · ringbuf · layout · ipc · 64 个 ioctl handler"]
            SCHED["sched · queue · fence · sdma"]
            XC["xcore · ccx · smp/mailbox · irq · doorbell"]
            VM["atu · vm · mm · kmem"]
            CHIP["c500 / c600 / c600u / n100 的 chip_ops"]
            MISC["virt(SR-IOV)· sgpu · ras · eth/rdma"]
        end
    end

    K["Linux 内核(含 ttm.ko、drm.ko)"]
    HW["MetaX GPU 硬件 + MCU 固件"]

    UMD -->|"/dev/mxcd<br/>ioctl + mmap(主通道)"| SHELL
    UMD -->|"/dev/dri/renderN<br/>GEM 分配 · dmabuf"| GLUE
    TOOL -->|"/dev/mxcd"| SHELL
    SHELL --> CORE
    GLUE <-->|"metax_* 合同(双向)"| SCHED & XC & VM & CHIP & MISC
    closed -->|"mxos_* 共 525 个"| GLUE
    GLUE --> K
    closed -->|"pci_irq_msix(唯一)"| K
    GLUE --> HW
    closed --> HW
```

### 1.1 四个组件与许可

| 目录 | 职责 | 许可 |
|---|---|---|
| `interface/` | 开源与闭源之间的**全部合同**(头文件) | BSD-3-Clause |
| `metaxgpu/` `common/` `kernel/` `mxcd/` | 操作系统适配层源码 | GPL-2.0 |
| `metaxobj/out/metax_obj.o_binary` | 核心硬件逻辑层(预编译) | MetaX 专有 |
| `dkms/` `include/ksp/` `configs/` `usr/bin/` | 构建、内核适配、udev 规则、诊断脚本 | GPL-2.0 |

构建时适配层编出的 `.o` 与 `metax_obj.o` 链接成唯一的 `metax.ko`,`lsmod` 里只看到一个模块。

### 1.2 为什么这样设计

闭源二进制在编译时无法知道目标内核的 `struct mutex` 多大、`ttm_bo_init_reserved` 有几个参数。所以:

- **OS 抽象接口**(`interface/kernel_inf.h`,闭源调用开源):提供 `mxos_` 前缀的服务,把内核差异挡在二进制外。结构体大小靠运行时查表:

```c
/* interface/kernel_inf.h:28 起 */
#define MXOS_STRUCT_SIZE  MX(spinlock) MX(mutex) MX(wait_queue_head) MX(work_struct) …
extern const uint32_t mxos_struct_size[];
#define mxos_sizeof(name) (mxos_struct_size[mxos_struct_size_##name])
/* kernel/kernel_inf.c:116 */
const uint32_t mxos_struct_size[] = { #define MX(name) sizeof(struct name), MXOS_STRUCT_SIZE };
```

- **硬件抽象接口**(`interface/metax/metax.h`,3422 行,**双向**):一部分由闭源实现供开源调用,一部分由开源实现供闭源调用。

### 1.3 用数字理解这个边界 [已核对]

| 指标 | 数值 | 含义 |
|---|---|---|
| 二进制定义的符号(T/D/R/B) | 约 4100 | 闭源层的能力总量 |
| 二进制未定义的符号 | 882 | 它对外部的全部依赖 |
| 其中 `mxos_*` | 525 | 对内核的依赖,全部经 `kernel/kernel_inf.c` |
| 其中 `metax_*` | 226 | **闭源反向依赖开源**的服务(BO/GEM/TTM 等) |
| 其中 `mxcd_*` | 23 | 开源 `mxcd/` 落地的 mmap、peer_mem 等 |
| 其中裸内核符号 | **1**(`pci_irq_msix`) | "对 OS 零依赖"的量化证据 |

---

## 2. 代码地图与阅读优先级

| 目录 / 文件 | 职责 | 行数 | 优先级 |
|---|---|---|---|
| `interface/metax/metax.h` | 硬件抽象合同:`metax_device`、`metax_chip_ops`、BO 接口 | 3422 | ★★★ |
| `interface/kernel_inf.h` + `kernel/kernel_inf.c` | OS 抽象合同与实现 | 895 + 2998 | ★★★ 读 `.h`;`.c` 当字典 |
| `metaxgpu/metax_driver.c` | 模块入口、100+ 模块参数、`drm_driver` | 1406 | ★★★ |
| `metaxgpu/metax_pci.c` | probe/remove、BAR、AER、reset | 2390 | ★★★ |
| `metaxgpu/metax_kms.c` | `load_kms`:多 die 分配 | 170 | ★★★ |
| `metaxgpu/metax_device.c` | `metax_device_init`:设备装配主线 | 1889 | ★★★ |
| `metaxgpu/metax_object.c` + `.h` | `metax_bo`、GEM 回调、BO 分配/映射 | 1725 | ★★★ |
| `metaxgpu/metax_ttm.c` | TTM 回调、四个内存域注册 | 2077 | ★★ |
| `metaxgpu/metax_{vram,shmem,xtt,mxme}_domain.c` | 各内存域 | 1295/267/366/502 | ★★ 按需 |
| `mxcd/*.c` | `/dev/mxcd` 外壳:cdev、mmap 落地、peer_mem、mgpu、日志 | 6 个文件 | ★★ |
| `metaxgpu/metax_model.c` `metax_native.c` `metax_sgpu.c` | native / sgpu 设备形态 | 450/106/1663 | ★★ 按需 |
| `metaxgpu/metax_dma_buf.c` `metax_p2p.c` `metax_hag.c` `metax_atu.c` `metax_io.c` `metax_mon.c` | dmabuf、多卡互联、监控 | 各 150–730 | ★ 按需 |
| `common/` | 日志 `mxlog`、RAS、PCIe TLP、devinfo、umh | 26 个文件 | ★ 按需 |
| `include/ksp/` | 内核版本适配头 | 26 个 | ★ 当字典 |
| `dkms/` | autoconf 探测 + DKMS 配置 | — | ★★ 适配内核时必读 |
| `metaxgpu/eth/` | 网卡与 RDMA 对接 | 3700+ | ☆ 可跳过 |
| `metaxobj/out/` | 闭源二进制 | — | 只看符号表 |

> [!warning] 不要通读 `kernel/kernel_inf.c`
> 它 2998 行,是几百个 `mxos_xxx()` 的一行薄封装。遇到不认识的 `mxos_` 函数再回来单条查。

---

## 3. 启动链:从 insmod 到设备可用

### 3.1 模块加载只做三件事

```c
/* metaxgpu/metax_driver.c:1303 */
static const struct metax_init_funcs init_funcs[] = {
	{ .init = mxcd_module_init,           .fini = mxcd_module_exit,           .ignore = true },
	{ .init = metax_register_pci_driver,  .fini = metax_unregister_pci_driver },
	{ .init = metax_gpu_info_init,        .fini = metax_gpu_info_fini },
};
/* :1327 metax_init():拒绝 kdump 内核 → mxlog_init → 顺序调用上表,失败回滚 */
```

`mxcd_module_init` 的返回值被**有意忽略**:字符设备起不来不应阻止模块加载。它内部依次是 `metax_pci_scan_devs → mxcd_chardev_init → mxcd_layout_init → mxcd_ipc_init → mxcd_task_init → peer_mem/sysfs/debugfs/sgpu/doorbell`,其中只有 `mxcd_chardev_init` 是开源的,其余核心在闭源层。

> [!note] 模块加载完时没有 GPU 设备
> 设备要等内核按 PCI ID 匹配后触发 probe。所以"insmod 成功但 mx-smi 看不到卡"要看 probe,而不是看 insmod。

### 3.2 PCI probe 是个薄壳

```c
/* metaxgpu/metax_pci.c:54 */
static int metax_pci_probe(struct pci_dev *pdev, const struct pci_device_id *ent)
{
	dev = drm_dev_alloc(&metax_drm_driver, &pdev->dev);
	pci_enable_device(pdev);  pci_set_drvdata(pdev, dev);
	ret = metax_driver_load_kms(dev, pdev, ent->driver_data);   // 全部重量在这
retry_init:
	ret = drm_dev_register(dev, ent->driver_data);
	if (ret == -EAGAIN && ++retry <= 3) { msleep(5000); goto retry_init; }   // 重试 3 次
	metax_drm_debugfs_init(dev->dev_private);
}
```

PCI ID 表由闭源层提供(`_mx_pci_id[]`,vendor `0x9999`),型号清单在 `common/mx_devinfo_c500.h` 等头文件里,例如 `MXC600-A 0x4100(VF 0x4118)`。错误处理挂在 `:1220` `metax_err_handler`(`error_detected` / `slot_reset` / `reset_prepare` / `reset_done`)。

### 3.3 load_kms:mdev 是数组,不是单个设备

```c
/* metaxgpu/metax_kms.c:72 */
mdev = kzalloc(sizeof(struct metax_device) * METAX_MAX_DIE_NUM + sizeof(struct metax_socket), GFP_KERNEL);
mdev->master  = mdev;
mdev->socket  = (struct metax_socket *)(mdev + METAX_MAX_DIE_NUM);
ddev->dev_private = mdev;
metax_device_init(mdev, …);                                        // 主 die
for (i = 1; i < mdev->socket->available_die_num; i++) {           // 从 die
	struct metax_device *smdev = mdev + i;                        // 数组元素
	smdev->master = mdev;  smdev->socket = mdev->socket;
	metax_device_init(smdev, …);
}
```

一个封装内可有多个 die(chiplet),共享一个 `socket`、一个 `drm_device`。**看到 `mdev + i` 别以为在遍历别的卡。** `METAX_MAX_DIE_NUM` 为 2。函数末尾按 `MX_DEVCAP_RUNPM` 决定 `runpm`,并 `complete(&mdev->mc_compeltion)`。

同一个文件里的 `metax_driver_open_kms` 有一条硬规则:

```c
/* Not allow to open kms before open mxcd */
if (IS_ERR_OR_NULL(mxcd_get_process(current)))  return -EINVAL;
```

### 3.4 metax_device_init 的完整两段

`metaxgpu/metax_device.c:1257`,约 300 行。分水岭是 `metax_sync_with_smp`(与 MCU 固件握手)。

**第一段:BAR 映射后、固件同步前(主/从 die 各走一遍)**

| # | 调用 | 归属 | 说明 |
|---|---|---|---|
| 1 | 填 `dev/ddev/pdev/series_type/dev_info` | 开源 | 日志 `initializing device (…) cap 0x%016llx` 即 `MX_DEVCAP_*` 位图 |
| 2 | `metax_device_mem_alloc` | 开源 | 一次性分配内嵌子结构 |
| 3 | 各锁初始化 | 开源 | `lock_reset` `smp_atu_lock` `priv_lock` `mailbox_lock`… |
| 4 | `metax_pci_reg_bar_init`(`metax_pci.c:1024`) | 开源 | **此后才能读寄存器** |
| 5 | `metax_device_check_arguments` | 开源 | 校验模块参数 |
| 6 | `metax_virt_detect_virtualization` | 闭源 | PF / VF / passthrough |
| 7 | `metax_soc_set_ops` | 闭源 | 装配 **`chip_ops`**(按芯片) |
| 8 | `metax_model_init`(`metax_model.c:412`) | 开源 | 装配 **`gpu_model_ops`**(native/sgpu) |
| 9 | `metax_irq_msi_vector_alloc` `metax_virt_irq_init` | 闭源 | MSI-X |
| 10 | `metax_virt_request_pf_grant` | 闭源 | 初始化期间独占整卡 |
| 11 | 读寄存器 `0x200` | 开源 | 设置**全局变量** `xcore_version`、`eth_version`(只按首个设备赋值一次) |
| 12 | `metax_pci_private_init`、`pci_enable_atomic_ops_to_root` | 开源 | SR-IOV、PCIe atomic |

**第二段:固件同步后**

| # | 调用 | 归属 | 说明 |
|---|---|---|---|
| 13 | `metax_soc_preinit` | 闭源 | |
| 14 | **`metax_sync_with_smp`** | 闭源 | 初始化失败的常见落点 |
| 15 | `metax_soc_mgpu_init` `metax_warmreset_hv_init` `metax_register_gpu_instance` | 闭源 | Metalink 拓扑 |
| 16 | mini mode 判定 | 开源 | VBIOS 版本 / license 校验失败 → `metax_device_mini_init`:**probe 成功但设备不可用** |
| 17 | `metax_device_ip_pre_init` → `metax_soc_init` | 闭源 | IP block 初始化 |
| 18 | `metax_mon_init` `metax_ras_init` | 混合 | 监控、RAS |
| 19 | `metax_pci_doorbell_init` | 开源 | 门铃 |
| 20 | `metax_device_ip_init` | 闭源 | IP block 启动 |
| 21 | `pci_mon_enable` `ras_mon_enable` `evtcnt_mon_init` | 混合 | |
| 22 | `metax_virt_release_pf_grant` | 闭源 | 与 #10 成对 |
| 23 | `metax_soc_postinit` `metax_smp_metax_smi_init` | 闭源 | |
| 24 | **`metax_mxcd_device_init`** | 闭源 | **挂进 mxcd layout,用户态此后才可见** |
| 25 | `metax_platform_init` 等 | 开源 | |

排查口诀:**probe 返回失败 → 看 1–14;probe 成功但卡不可用 → 看 16–24。**

---

## 4. 核心数据结构与三张函数表

### 4.1 metax_device(`interface/metax/metax.h:588`)

约 260 行,按子系统分块记,**它是索引不是读物**:

| 分组 | 字段 |
|---|---|
| 身份 | `dev` `ddev` `pdev` `master` `socket` `pdata` `series_type` |
| 芯片与能力 | `dev_info`(`devcap`、`port_num`、`xcore_version`)、`card_info`、`hwips[]`、`chip_ops`(`:779`)、`gpu_model`、`gpu_model_ops` |
| 寄存器 | `reg_base` `reg_size` `reg_mem` |
| 多卡 | `mgpu` `mxlk_ops` |
| 固件 | `mailbox_*` `fw_valid_bitmap`、`smp_atu_lock` |
| 内存 | `mc` `vm_manager` `kmem` `mman` `sbp`、`vram_kernel_used` `vram_pt_used` |
| 中断 / DMA / 计算 | `irq` `msix_shadow` `int_lock`、`sdma`、`xcore` |
| 虚拟化 / 电源 | `virt` `sgpu_mgr`、`runpm` `pm_enabled` `mc_pdev` |

### 4.2 metax_bo(`metaxgpu/metax_object.h:36`)

```c
struct metax_bo {
	struct ttm_buffer_object	tbo;              // 内嵌,本体
	struct ttm_bo_kmap_obj		kmap;
	struct ttm_place		places[METAX_BO_MAX_PLACES];
	struct ttm_placement		placement;    // 放置策略
	u32 favourite_domains; u64 flags;
	struct metax_vm_bo_chain	*vm_bo;           // GPU 虚拟地址映射链
	struct metax_bo		*parent;                   // 子分配
	void *private_data;  u32 mem_type;  atomic_t pinned;
};
#define ttm_to_metax_bo(_tbo) container_of((_tbo), struct metax_bo, tbo)
```

沐曦**没有重造显存管理**,而是完整复用内核 TTM:`ttm.ko` 是内核自带的,依赖方向 `metax → ttm → drm`。开源层只加了两样:domain 概念和 `parent` 链。

### 4.3 三张函数表,分清层次

| 表 | 定义位置 | 维度 | 取值 | 实现 | 装配点 |
|---|---|---|---|---|---|
| `mdev->chip_ops` | `metax.h:427` `struct metax_chip_ops` | 硬件芯片 | c500 / c600 / c600u / n100 | **闭源** | `metax_soc_set_ops()` |
| `mdev->gpu_model_ops` | `metax_model.h:44` | 设备形态 | native / sgpu | **开源** `metax_native.c:96`、`metax_sgpu.c:1648` | `metax_model_set_ops()` `metax_model.c:48` |
| `mxksp_ttm_device_funcs` | `metax_ttm.c:1454` | TTM 回调 | — | **开源** | `metax_mman_init` |

`gpu_model_ops` 决定用户看到的 GPU 是整卡还是切分出的 sGPU:gpuid、显存配额(`request_vram`)、进程绑定、cgroup 权限、sysfs 展示。由模块参数 `gpu_model`(0=native,1=sgpu)或 sysfs `model` 文件切换;不支持 SGPU 的设备强制回 native。

### 4.4 DRM 驱动对象

```c
/* metaxgpu/metax_driver.c:1278 */
struct drm_driver metax_drm_driver = {
	.driver_features = DRIVER_GEM | DRIVER_RENDER,     // 没有 MODESET
	.open = metax_driver_open_kms,
	.gem_free_object_unlocked = metax_gem_object_free,
	.gem_prime_import_sg_table = metax_gem_prime_import_sg,
	.name = DRIVER_NAME, .major = 3, .minor = 10, .patchlevel = 33,
};
```

没有自定义 DRM ioctl,没有 crtc/connector。`_kms` 只是沿用 AMD 的命名习惯。

---

## 5. 闭源层能力地图(由符号表反推)

> [!warning] 合规
> 本节只使用 `nm` 符号表与字符串表,没有反汇编。企业环境请先确认 `metaxobj/out/LICENSE` 的条款。

### 5.1 按前缀看功能分布 [已核对]

| 前缀 | 数量 | 负责 |
|---|---|---|
| `mxcd_ioctl*` | 64 | 每个 ioctl 一个 handler(`reg_rw`、`send_xpu_packet`、`mp_map_xpu_memory`、`import/export_dmabuf`、`export/import_shmem`、`va_to_pa`、`daemon`、`update_flash`…) |
| `metax_sched*` `metax_queue*` `metax_fence*` | 36 / 26 / 10 | 命令队列调度、dma_fence |
| `metax_xcore*` | 32 | 计算核心(CCX)、命令提交 |
| `metax_virt*` | 30 | SR-IOV PF/VF、mailbox、passthrough |
| `metax_mm*` `metax_vm*` `metax_atu*` | 26 / 21 / — | GPU 地址空间、页表、ATU |
| `metax_smp*` `metax_mailbox*` | 19 / 5 | 与 MCU 固件通信 |
| `metax_irq*` `metax_int*` | 18 / 5 | MSI-X 分发 |
| `metax_ras*` + 各芯片 `_ras*` | 18 + 12 | 错误检测 |
| `metax_sdma*` | 11 | 拷贝引擎 |
| `metax_kmem*` | 10 | 内核显存分配器 |
| `mxcd_task*` `mxcd_layout*` `mxcd_ipc*` `mxcd_evt*` `mxcd_doorbell*` | 18/13/7/8/5 | 进程、拓扑、跨进程共享、事件、门铃 |
| `mx{c500,c600,c600u,n100}_soc*` | 各 5 | **`chip_ops` 的四种实现** |
| `mx_devinfo*` `mx_smi*` | 16 / 7 | 设备能力、smi 后端 |

### 5.2 判断一个函数归谁(一条命令) [已核对]

```bash
B=metaxobj/out/metax_obj.o_binary; s=metax_device_get_hwip
nm  $B | awk -v s=$s '$3==s{print "closed defines:", $2}'   # 有 T/D → 闭源实现
nm -u $B | awk -v s=$s '$2==s{print "closed needs it"}'      # 有 → 开源实现
grep -rn "\b$s\b" --include=*.c . | grep -v '\.o$'           # 源码定义与调用点
```

**`metax_` 前缀不能用来判断归属。** 例:`metax_soc_set_ops`、`metax_sync_with_smp`、`metax_irq_msi_vector_alloc`、`metax_virt_*` 是闭源;`metax_bo_ctor`、`metax_bo_kmap`、`metax_device_mem_alloc`、`metax_init_mem_type`、`metax_ttm_backend_bind`、`metax_device_get_hwip` 是开源。

### 5.3 闭源层不能碰的东西

调度、ringbuf、xcore 寄存器、ATU/VM 页表、中断处理、mailbox 协议、`chip_ops`、所有 ioctl handler 与命令号表。**对这些只能:调模块参数、改 `mxos_` 封装、加日志/trace、或向原厂提需求。**

---

# 第二部分:技术实现

## 6. 内存管理:TTM + 四个域

### 6.1 分工

| 问题 | 谁回答 |
|---|---|
| BO 生命周期、锁、reserve、eviction 策略、dma-buf 互操作 | **Linux TTM** |
| 分配/释放 BO 对象、GEM 集成 | 开源 `metax_object.c` |
| 有哪些内存域、各域多大 | 开源 `metax_init_mem_type`、`metax_ttm.c:1655` 起 |
| BO 怎么绑到 GPU 页表、用哪个引擎搬 | 开源 `metax_ttm_backend_bind` + 闭源 `metax_atu_*` |
| 寄存器操作 | 闭源 |

### 6.2 四个内存域

```c
/* metaxgpu/metax_ttm.c:1655 起 */
ttm_bo_init_mm(&mdev->mman->bdev, TTM_PL_VRAM,    vram_size    >> PAGE_SHIFT);   // 标准域:显存
ttm_bo_init_mm(&mdev->mman->bdev, TTM_PL_TT,      sys_mem_size >> PAGE_SHIFT);   // 标准域:系统内存
ttm_bo_init_mm(&mdev->mman->bdev, METAX_PL_SHMEM, 0);                            // 私有域
ttm_bo_init_mm(&mdev->mman->bdev, METAX_PL_MXME,  …);                            // 私有域
```

| 域 | 文件 | 用途 |
|---|---|---|
| VRAM | `metax_vram_domain.c`(1295 行) | 设备本地显存 |
| TT / SHMEM | `metax_shmem_domain.c` | 系统内存、共享内存 |
| XTT | `metax_xtt_domain.c` | 与 Metalink 相关的跨卡内存 [推测] |
| MXME | `metax_mxme_domain.c` | 私有扩展内存 |

### 6.3 BO 创建链(精读主线)

```
metax_bo_alloc_kernel (:452) / metax_bo_alloc_user (:470)
  → metax_bo_ctor (:733)
      kzalloc(metax_bo) → drm_gem_private_object_init → gem_obj->funcs
      bo->tbo.bdev = &mdev->mman->bdev
      metax_bo_domain_to_ttm_placement()            // domain 位 → ttm_placement
      ttm_bo_init_reserved(…, &metax_bo_dtor)       // TTM 接管
  → 用户态经 mmap 偏移拿到 BO:metax_bo_mmap_offset → ttm_bo_mmap
释放:metax_gem_object_free (:173) → ttm_bo_put → metax_bo_dtor
内核映射:metax_bo_kmap (:865)
```

`metax_ttm.c` 实现 `ttm_tt_create`(`:1102`)、`ttm_tt_populate`、`backend_bind`(`:163`)、`io_mem_reserve`、`eviction_valuable`(`:1443`)、fault(`:1798`)等回调。

### 6.4 版本分支最多的地方

`DRM_VERSION_CODE` 出现次数:`metax_ttm.c` 96、`metax_object.c` 40、`metax_vram_domain.c` 24、`metax_mxme_domain.c` 23、`metax_shmem_domain.c` 20、`metax_xtt_domain.c` 18。**读这些文件时只展开你内核对应的那个分支。**

---

## 7. 用户态路径:一个进程从打开到提交

```mermaid
sequenceDiagram
    participant P as 进程(每个线程)
    participant C as /dev/mxcd(开源壳)
    participant B as mxcd 核心(闭源)
    participant D as /dev/dri/renderN
    participant T as GEM/TTM(开源)

    P->>C: open()
    C->>C: mxcd_open():拒绝 32 位 compat;检查 driver_unloaded
    C->>B: mxcd_create_process() → struct mxcd_task 关联到 current
    P->>D: open(render node)
    D->>D: metax_driver_open_kms():无 mxcd_task 则 -EINVAL
    P->>D: GEM 创建 / dmabuf import-export
    D->>T: metax_gem_create → metax_bo_ctor → ttm_bo_init_reserved
    P->>C: mmap(offset = [gpu_id | type])
    C->>B: doorbell / VPUE / VPUD / SMP / XPU MMIO …
    P->>C: ioctl(分配 ringbuf、map xpu memory、send packet …)
    C->>B: mxcd_ioctl() → mxcd_ioctl_xxx();每次先过 cgroup 检查
    P->>C: 等待事件
    C->>B: mxcd_evt_wait_many ← 中断 metax_irq_* → mxcd_evt_wakeup
```

### 7.1 开源 `mxcd/` 六个文件

| 文件 | 职责 |
|---|---|
| `mxcd_cdev.c`(274) | `register_chrdev`、class、`open`、`mmap` 分发、cgroup 检查、`mxcd_fops` |
| `mxcd_init.c`(105) | `mxcd_module_init/exit` |
| `mxcd_task_mmap.c`(299) | 各 mmap 类型的落地:`mxcd_mcu_cmd_ringbuf_mmap`、`mxcd_vpue_mmap`、`mxcd_shared_vram_mmap`… |
| `mxcd_peer_mem.c`(524) | peer memory(GPUDirect RDMA 对接),导出 `mxcd_query_peer_mem` |
| `mxcd_mgpu.c`(182) | 多卡 |
| `mxcd_log.c` | 日志 |

### 7.2 四个关键事实

- **mmap 的 offset 是编码的**(`mxcd_cdev.c:101`):`MXCD_MMAP_GPU_ID_GET()` 取卡号,`offset & MXCD_MMAP_TYPE_MASK` 取类型。共 17 种:`DOORBELL`、`MCU_CMD_RINGBUF`、`VPUE`、`VPUD`、`SMP0/1`、`XPU_MMIO`、`FLUSH_MMIO`、`HW_RB_STATUS`、`CCX0-2_LOG`、`SHARED_RESERVED`、`UTC_TIME_RESERVED`、`ETHSC_DBS_BUF`。
- **用户态直接 mmap 门铃和寄存器来提交命令**,内核不在每次提交的路径上,只负责中断后唤醒。[推测] 这解释了为什么 mxcd 的 ioctl 多是"分配资源、建立映射"类。
- **cgroup 权限检查的是 render node**(`mxcd_cdev.c:165` `mxcd_devcgroup_check_permission`):容器里"能打开 `/dev/mxcd` 但 ioctl 返回 -EPERM"通常是这里。
- **ioctl 命令号不在开源树里。** `interface/mxcd_ioctl.h`(192 行)只有 flag(如 `MXCD_IOC_ALLOC_MEM_FLAGS_VRAM/XTT/USERPTR/DOORBELL/SHMEM/MXME`)和参数结构体。要知道某个 cmd 对应什么:查 `interface/mx_shared.h`、`interface/metax/mxcd_priv.h` 的结构体,或在真机 `strace` + 调高 `mxcd_log_level`。

---

## 8. 三层内核兼容机制

| 层 | 形态 | 谁决定 | 规模 |
|---|---|---|---|
| **A. DRM 版本宏** | `#if DRM_VERSION_CODE >= DRM_VERSION(6, 1, 0)` | 顶层 `Makefile` 传 `-DDRM_VER/PATCH/SUB`(RHEL 读 `RHEL_DRM_VERSION`,其它发行版取内核版本) | 共约 210 处 |
| **B. `HAVE_*` 宏** | `#ifdef HAVE_DEVCGROUP_CHECK_PERMISSION` | **`dkms/pre-build.sh` → autoconf `configure` 探测** → `dkms/config/config.h`,Makefile 用 `-include` 强制包含 | `dkms/m4/*.m4` 51 个探测;当前环境 59 个 `HAVE_` |
| **C. `mxksp_*` 适配头** | `mxksp_ttm_device`、`mxksp_mbo_base()` | 纯头文件 `include/ksp/` | 26 个文件 |

`include/ksp/README` 的约定:`mxksp_helper_*.h` 含宏判断、自动包含;`mxksp_*.h` 不含判断、手动包含。`mxksp_ttm_device` 就是 TTM 的原类型换了件随内核变形的马甲,**不是沐曦自造的抽象**。

**6.8 内核上的读法**:A 层只看 `>= 6.x` 分支;B 层看 `grep define HAVE_ dkms/config/config.h` 里为 1 的;C 层当别名。

**适配新内核 API 的做法**:优先 C 层加别名(头文件内用版本宏解决)→ 不行再加 B 层(`dkms/m4/` 新增探测并在 `configure.ac` 注册)→ 尽量不往 A 层堆 `#if`。换内核后必须重跑 `pre-build.sh`,否则 `HAVE_*` 与实际内核不符。

---

## 9. 可观测性:不改代码能拿到什么

| 入口 | 内容 | 归属 |
|---|---|---|
| `/sys/module/metax/parameters/` | 100+ 模块参数,定义在 `metax_driver.c:79-400`。0644 的可运行时改:`disable_metalink`、`gpu_sched_timeout`、`warmreset_timeout_scale`、`dump_ras_ce`、`enable_warmreset_select_gpu`、`fw_path`、`emu_make_fuse0` | 开源 |
| dmesg | `mxlog`,按模块分 channel:`METAX_LOG_PCI/SOC/SMP/XCORE/SCHED/RAS/ETH…`(`metax_log.h:31-63`)与 `MXCD_LOG_MEMORY/RINGBUF/EVENT/…`;`mxcd_log_level` 0–8、`mxcd_log_flags` 位图 | 混合 |
| **tracepoint** `/sys/kernel/tracing/events/metax/`、`events/mxcd/` | `metax:metax_sched_task` `run_task` `sched_task_wait_dep` `bo_move` `int_*` `vm_bo_*` `pasid_*` `vm_set_ptes`;`mxcd:evt_wait_enter` `evt_wait_exit` `evt_wakeup` | 开源定义(`metaxgpu/metax_trace.h`、`mxcd/mxcd_trace.h`,`kernel/kernel_trace.c` 导出 `mxos_trace_*`),闭源触发 |
| `/sys/kernel/debug/mxcd/` | 由闭源 `mxcd_debugfs_*` 创建 | 闭源 |
| `/sys/kernel/debug/dri/N/` | `ttm` 等 DRM debugfs | 混合 |
| `/sys/devices/virtual/mxcd/mxcd/`(或 class `metax`) | layout、manager | 闭源 |
| `/sys/bus/pci/devices/…/` | `model`、`smi*` | 混合 |
| `usr/bin/kmd_diagnostic.sh` | 一键收集以上到 `kmd-diagnostic/` | 脚本 |

```bash
sudo su
echo 1 > /sys/kernel/tracing/events/metax/enable
echo 1 > /sys/kernel/tracing/events/mxcd/enable
grep -E 'sched_task|evt_wait|evt_wakeup' /sys/kernel/tracing/trace_pipe   # 一次提交到完成
cat /sys/module/metax/parameters/{gpu_sched_timeout,disable_metalink,runpm}
```

**排查问题的顺序**:先 `kmd_diagnostic.sh` + dmesg + tracepoint 建立现象,再决定读哪段代码。

---

# 第三部分:实操

## 10. 构建与安装

### 10.1 日常开发

```bash
./build.sh        # pre-build → make gpu → rmmod → insmod → dmesg tail
# 等价于:
./dkms/pre-build.sh "$(uname -r)"
make ARCH=x86_64 -j"$(nproc)" KERNEL_PATH=/lib/modules/$(uname -r)/build \
     MXCD_STATIC_PEER_MEM_SUPPORT=y gpu
```

- **不要用裸 `make`**:默认目标是 `all: gvm`,而这棵树没有 `mxgvm/` 目录。GPU 是独立 target `gpu`。
- 调试构建:`make debug_og KERNEL_PATH=… TARGET_NAME=gpu`(`-Og -g`),或 `make debug`。
- `pre-build.sh` 生成 `dkms/config/config.h`(第 8 节 B 层)。
- `MX_BUILD_MODE`:本树没有 `mxobjcom/mxobjcom.mk`,所以走 gcc 模式,直接把 `metaxobj/out/metax_obj.o` 链进去。
- **闭源二进制是 x86-64 ELF**(`.text` 约 813 KB),本树不能直接编 arm64,需要对应架构的二进制包。

### 10.2 DKMS 路径

`dkms build metax-linux/3.10.33 -k $(uname -r)`。`dkms.conf` 在只有 `metaxgpu/` 存在时设 `make_target=gpu`。`dkms.post_install` 安装 `configs/70-metax.rules`(`mxcd`、`renderD*` → `video` 组 0660)并把 `usr/bin/*` 拷到 `/usr/bin`。`dkms.post_build` 把 `Module.symvers` 放到 `/lib/modules/$kver/extra/`——`metax.ko` **向其它内核模块导出符号**(`metax_rdma_*`、`metax_p2p_*`、`mxcd_query_peer_mem`),RDMA 驱动编译时需要。

### 10.3 卸载

`rmmod` 前确认无进程占用:`sudo lsof /dev/mxcd /dev/dri/renderD*`。`rmmod` 卡住多半是闭源侧有未完成的 fence,先用 `metax:metax_sched_task` trace 看哪个任务一直不完成。

---

## 11. 阅读路线:四遍法

**不要按目录顺序读。** 每一遍都要有明确产出。

### 第一遍:骨架(约 2 小时)→ 产出:自己画一张启动图

| 顺序 | 位置 | 看什么 |
|---|---|---|
| 1 | `README.md` | 双层架构与许可 |
| 2 | `metax_driver.c:1303-1400` | `init_funcs`、`metax_init` |
| 3 | `metax_pci.c:54-124` | probe 薄壳 |
| 4 | `metax_kms.c:72-170` | 多 die 数组、open_kms 规则 |
| 5 | `metax_device.c:1257-1560` | 对照第 3.4 节两段表 |
| 6 | `metax.h:588-847` | `metax_device` 分块 |

### 第二遍:打通用户态进程生命周期(约 1 天)→ 产出:能讲清"线程申请 1 GB 显存并提交一个任务,内核里发生了什么"

| 顺序 | 位置 | 看什么 |
|---|---|---|
| 1 | `mxcd/mxcd_cdev.c`、`mxcd_init.c` | open、mmap 分发、cgroup |
| 2 | `interface/mxcd_ioctl.h`、`mx_shared.h`、`mxcd_priv.h` | 用户态能请求什么(合同) |
| 3 | `metax_object.h:36`、`metax_object.c:173/452/470/733/865` | BO 创建、释放、kmap |
| 4 | `metax_ttm.c:1454` 起的 `metax_ttm_device_funcs`、`:1655` 的域注册 | TTM 回调 |
| 5 | 按需:`metax_vram_domain.c` | 具体域 |
| 6 | `kernel_trace.c` + 真机 trace | 验证理解 |

### 第三遍:按兴趣补专题(每个独立)

- **native / sgpu** → `metax_model.c` → `metax_native.c` → `metax_sgpu.c` + `metax_sgpu.h` `mxcd_sgpu.h`
- **PCIe / reset / AER** → `metax_pci.c`(`:1024` BAR、`:1128-1230` reset 与 err_handler)
- **dmabuf / 多卡** → `metax_dma_buf.c`、`metax_p2p.c`、`metax_hag.c`
- **RDMA 对接** → `mxcd_peer_mem.c` + `Module.symvers` 里的 `metax_rdma_*`
- **RAS** → `common/mx_ras.c` + `interface/mx_ras.h`
- **虚拟化** → `metax_vf.h` `metax_xvm.h`(实现多在闭源)+ `metax_pci.c` 的 sriov 分支
- **内核适配** → `include/ksp/README`、`dkms/config/config.h`、任选一个 `dkms/m4/*.m4`
- **网络** → `metaxgpu/eth/`(与计算关系不大,最后看)

### 第四遍:闭源边界

用 5.2 节的命令,对 `interface/metax/metax.h` 里的每个声明跑一遍,生成自己的"谁实现谁"清单。**不需要反汇编。**

---

## 12. 动手改代码

### 12.1 按改动类型找入口

| 要改的东西 | 入口 | 归属 | 备注 |
|---|---|---|---|
| 新增/调整模块参数 | `metax_driver.c`(变量 + `module_param_named` + `MODULE_PARM_DESC`) | 开源 | **闭源层按名字直接引用这些全局变量**(`xcore_version`、`metax_disable_metalink`、`smp_timeout_scale` 等都在 `nm -u` 里),**名字和类型不能改** |
| BO 分配/释放/映射 | `metax_object.c` `:173/452/470/733/865` | 开源 | 改签名要同步 `interface/metax/metax.h`;闭源按旧 ABI 调用 |
| 内存域 / TTM 回调 | `metax_ttm.c` + 四个 `*_domain.c` | 开源 | 版本分支最多,只改 6.x 分支 |
| dmabuf 导入导出 | `metax_dma_buf.c`、prime 回调 | 开源 | |
| PCIe、BAR、reset、AER | `metax_pci.c` | 开源 | |
| 新增 PCI ID / 型号描述 | `common/mx_devinfo_*.h`、`include/mx_pci_id.h` | 开源 | 只能加 ID 与能力描述,`chip_ops` 实现在闭源 |
| 设备形态 / sGPU 配额 | `metax_model.c` `metax_native.c` `metax_sgpu.c` | 开源 | |
| 新增 mxcd **mmap** 类型 | `mxcd_cdev.c` switch + `mxcd_task_mmap.c` + `interface/metax/mxcd.h` | 开源 | 可行 |
| 新增 **ioctl** | — | **闭源** | handler 与命令表都不可见,开源侧做不到 |
| 日志 | `common/mxlog.c`、`interface/mxlog.h`、`metaxgpu/metax_log.c` | 开源 | |
| 新增 tracepoint | `metax_trace.h` / `mxcd_trace.h` + `kernel_trace.c` + `interface/kernel_trace.h` | 开源 | 只能从开源侧触发 |
| peer memory | `mxcd/mxcd_peer_mem.c` | 开源 | |
| `mxos_*` 封装 | `kernel/kernel_inf.c` | 开源 | **高风险**:闭源层 525 个依赖的必经之路,改动保持纯转发 |
| 新内核适配 | 第 8 节三层 | 开源 | |
| 调度、ringbuf、xcore、页表、中断、mailbox、芯片寄存器 | — | **闭源** | 只能调参 / 上报 |

### 12.2 动手前检查清单

1. **定位归属**:5.2 节命令。闭源 → 改参数或绕过。
2. **读 ABI 约束**:`interface/` 下所有非 `static` 符号都是合同。改结构体布局、删函数、改参数会让链接失败(`undefined reference`)或更糟的静默错位。**必须亲眼看到 `metax.ko` 生成。**
3. **只改对应分支**:6.8 看 `>= 6.x` 和当前为 1 的 `HAVE_`。
4. **先加可观测性再改逻辑**:tracepoint 或 `metax_log_debug` 把现状打出来。
5. **构建**:`./build.sh` 或 `make debug_og … TARGET_NAME=gpu`;`modinfo metaxgpu/metax.ko` 核对 `vermagic`、`depends`。
6. **验证顺序**:`insmod` → `dmesg | grep -i metax`(看 `initializing device … cap`、`sync with smp`、`device init ok`)→ `ls /dev/mxcd /dev/dri/` → `mx-smi` → 最小 workload → trace 看调度闭环 → `rmmod` 不挂。

### 12.3 常见误区

| 误区 | 事实 |
|---|---|
| 以为 `mdev` 是单个设备 | 是数组首地址,`mdev + i` 是第 i 个 die |
| 在源码里找 `mxcd_ioctl`、`mxcd_create_process`、`mxcd_task_init` | 都在闭源层 |
| 用 `metax_` 前缀判断闭源/开源 | 双向合同,必须查符号表 |
| 把 `gpu_model_ops` 当芯片 ops | 它是 native/sgpu;芯片 ops 是闭源的 `chip_ops` |
| 以为 DRM 负责显示 | 没有 MODESET,只有 GEM + render node |
| 通读 `kernel_inf.c` | 当字典查 |
| 把 `mxksp_ttm_*` 当自造抽象 | 就是 TTM 原类型的别名 |
| 用裸 `make` | 默认目标是 gvm,用 `build.sh` 或 `make gpu` |
| 忽略 `pre-build.sh` | `HAVE_*` 探测结果决定编译是否正确 |

---

## 13. 速查表

| 想知道 | 去哪 |
|---|---|
| 模块怎么启动 | `metax_driver.c:1303` `init_funcs`、`:1327` `metax_init` |
| 设备怎么初始化 | `metax_device.c:1257`,对照第 3.4 节 |
| 多 die 怎么组织 | `metax_kms.c:72` |
| 某函数归谁 | 第 5.2 节命令 |
| 闭源层依赖哪些模块参数 | `nm -u metaxobj/out/metax_obj.o_binary \| grep -v mxos_ \| grep -v ' U metax_'` 对照 `metax_driver.c` |
| 闭源层有哪些子系统 | 第 5.1 节 |
| 芯片能力位 | `dev_info.devcap` + `MX_DEVCAP_*`;型号表 `common/mx_devinfo_*.h` |
| PCI ID | `common/mx_devinfo_c*.h` 的 `MX_DEV_PCI_*` 列表 |
| 显存怎么分配 | `metax_object.c:733` `metax_bo_ctor` |
| 显存怎么迁移 | `metax_ttm.c` `ttm_bo_move` 相关回调(`:1454` 函数表) |
| BO 运行时在哪个域 | `/sys/kernel/debug/dri/*/ttm` |
| 用户态入口 | `mxcd/mxcd_cdev.c`;参数结构 `interface/mx_shared.h`、`mxcd_priv.h` |
| mmap 类型编码 | `interface/metax/mxcd.h` + `mxcd_cdev.c:101` |
| native vs sgpu | `metax_model.c`、`metax_native.c`、`metax_sgpu.c` |
| 多卡互联 | `metax_p2p.c`、`metax_hag.c` |
| 虚拟化 | `metax_vf.h`、`metax_xvm.h`、`metax_pci.c` sriov 分支 |
| 错误处理 | `common/mx_ras.c`;PCIe AER `metax_pci.c:1220` |
| 事件追踪 | `/sys/kernel/tracing/events/{metax,mxcd}/` |
| 日志级别 | `mxcd_log_level`、`mxcd_log_flags` 参数 |
| 内核适配状态 | `grep define HAVE_ dkms/config/config.h` |
| 模块依赖 / 导出 | `modinfo -F depends metax`;根目录 `Module.symvers` |
| 固件文件 | `metax/mxc600u/{vpue,vpud0,vpud1}_fw.bin` 等;`fw_path` 可覆盖 |
| 一键诊断 | `usr/bin/kmd_diagnostic.sh` |

---

## 附:一句话总结

> 这是一个**用双向接口缝合的双层驱动**。开源层负责 PCI/DRM/TTM 胶水、BO 生命周期,以及 525 个 `mxos_*` 系统调用封装;闭源层负责调度、xcore、VM/ATU、中断、固件通信、四种芯片的 `chip_ops`,以及 `/dev/mxcd` 的全部核心逻辑。两份合同都在 `interface/`:`kernel_inf.h` 是 OS 抽象(闭源调开源),`metax.h` 是硬件抽象(双向)。启动从 `metax_init` → PCI probe → `load_kms`(多 die 数组)→ `metax_device_init`(BAR 前 / 固件同步后两段)→ `metax_mxcd_device_init` 挂上 mxcd。用户态必须先开 `/dev/mxcd` 再开 render node,通过 mmap 门铃与寄存器直接提交命令,内核经中断 + `mxcd_evt_wakeup` 通知完成。**能改的边界由符号表决定:闭源未定义的你能改,闭源已定义的你只能调参。**
