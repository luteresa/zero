---
title: Linux Device Model 与 GPU KMD
aliases:
  - Linux 驱动概念解析
tags:
  - linux/driver
  - gpu/kmd
  - linux/pci
kernel: "v6.1"
---

# Linux Device Model 与 GPU KMD

> [!summary]
> 总线决定设备如何匹配驱动，父子关系描述设备拓扑，class 提供按功能组织的 sysfs 视图，字符设备负责把 `open()` 等文件操作交给驱动。它们可以围绕同一块 GPU 协作。

本文以主线 **Linux v6.1** 为基准。示例中的 `mygpu` 为虚构驱动，`gpu0`、`card0`、`renderD128` 和 PCI 地址均为示例。代码分段展示接口和资源所有权，硬件初始化、并发及文件生命周期需由实际驱动实现。

## 1. Device、Driver、Bus、Class

| 对象 | 核心结构体 | 职责 |
|---|---|---|
| Device | `struct device` | 通用设备对象，可表示物理设备、逻辑功能或接口节点。承载引用计数、拓扑及 PM、DMA 等集成点 |
| Driver | `struct device_driver` | 在所属总线上注册的驱动对象。一个驱动可绑定多个实例，一个设备同一时刻最多绑定一个驱动 |
| Bus | `struct bus_type` | 组织设备和驱动，定义匹配及总线级探测入口 |
| Class | `struct class` | 按功能归类设备，例如 `drm`、`input`、`tty` |
| Kobject | `struct kobject` | 支撑引用计数、对象层级和 sysfs 表示 |

`struct device` 的 `parent`、`bus`、`class` 分别表达拓扑、匹配域、功能分类，三者可以独立设置。`driver` 指向关联的驱动，在 probe 期间也会被设置，最终成功绑定要看 probe 的结果。`driver_data` 可通过 `dev_set_drvdata()` 保存实例私有数据。`devt` 可用于公布字符或块设备号。

```mermaid
flowchart LR
    B["bus_type：匹配规则"] -->|组织| D["device：设备实例"]
    B -->|组织| R["device_driver：驱动"]
    D -->|成功绑定| R
    D -->|parent| P["父设备"]
    D -->|class| C["功能分类"]
    D -->|kobj| K["对象生命周期与 sysfs"]
```

| 总线 | 设备包装类型 | 驱动包装类型 |
|---|---|---|
| Platform | `platform_device` | `platform_driver` |
| PCI / PCIe | `pci_dev` | `pci_driver` |
| USB（接口驱动） | `usb_interface` | `usb_driver` |
| I²C | `i2c_client` | `i2c_driver` |
| SPI | `spi_device` | `spi_driver` |

设备包装类型内嵌 `struct device dev`，驱动包装类型内嵌 `struct device_driver driver`。用 `&pdev->dev` 可以传入通用设备 API。`to_platform_device()` 和 `to_pci_dev()` 基于 `container_of()`，只能对实际内嵌在对应类型中的 `device` 使用。总线注册路径已管理内嵌对象，无需再次 `device_register()`。例如四个由同一 PCI 驱动匹配的 GPU function 各自执行 probe，各自持有私有状态。

### 注册、匹配、绑定

下面是启用自动探测、匹配成功时的典型同步路径，省略引用计数、锁、异步分支及错误回滚。

```text
设备先注册或后到：
device_register() = device_initialize() + device_add()
device_add()
  -> bus_probe_device() -> device_initial_probe()
  -> __device_attach() -> __device_attach_driver()

驱动先注册或后到：
driver_register()
  -> bus_add_driver() -> driver_attach() -> __driver_attach()

两侧的匹配与探测：
driver_match_device() -> bus->match(dev, drv)
  匹配后 -> driver_probe_device() -> __driver_probe_device()
         -> really_probe() -> call_driver_probe()
         -> bus->probe(dev)，或在无总线 probe 时调用 drv->probe(dev)
  探测成功 -> driver_bound()
```

`match` 选择候选项，`probe` 获取资源并让设备可用。依赖的时钟、电源域等尚未就绪时，probe 可返回 `-EPROBE_DEFER`，由核心重试。解绑进入对应的 remove 路径，`struct device` 则由其引用计数和 `release` 回调管理最终释放。参见 [driver core](https://github.com/torvalds/linux/blob/v6.1/drivers/base/dd.c)、[bus core](https://github.com/torvalds/linux/blob/v6.1/drivers/base/bus.c)。

## 2. Platform 与 PCIe

| 维度 | Platform GPU | PCIe GPU |
|---|---|---|
| 设备如何出现 | DT、适用的 ACPI 枚举路径，或板级代码、父驱动显式注册 | PCI Core 访问配置空间，枚举 PCI function |
| 匹配依据 | override、OF compatible、ACPI ID、platform ID 或名称 | PCI ID 规则，如 vendor/device、subsystem、class/mask，也支持动态 ID |
| MMIO | 固件或注册者提供的 `IORESOURCE_MEM`，DT 常来自 `reg` | PCI Core 从 BAR 得知资源并处理地址分配 |
| IRQ | `platform_get_irq()`，例如通过固件描述获取 | `pci_alloc_irq_vectors()` 与 `pci_irq_vector()`，按需选择 MSI/MSI-X 或允许 INTx |
| 典型额外工作 | clocks、resets、regulators、电源域 | enable、BAR 申请和映射、DMA mask、bus mastering |
| sysfs 视图 | `/sys/bus/platform/devices/` | `/sys/bus/pci/devices/0000:01:00.0` |

### Platform 设备

Platform 是 Linux 的设备组织方式。SoC GPU 即使在物理上经 AXI 或 NoC 连接，也可以由 platform 总线组织。典型 DT 路径中，内核只对符合填充规则的节点创建设备，I²C、SPI 等子设备由相应总线处理。

```text
of_platform_populate()
  -> of_platform_bus_create()
  -> of_platform_device_create_pdata()
     -> of_device_alloc()
     -> of_device_add() -> device_add()

platform 驱动注册：
platform_driver_register() -> __platform_driver_register() -> driver_register()

当设备进入探测：
platform_match() -> driver core -> platform_probe() -> pdrv->probe(pdev)
```

`platform_match()` 优先检查 `driver_override`，设置后直接比较驱动名。随后检查 OF、ACPI。若驱动提供 `id_table`，直接以该表的匹配结果返回。仅在无 ID 表时走最后的设备名比较。参见 [OF 填充](https://github.com/torvalds/linux/blob/v6.1/drivers/of/platform.c)、[platform 总线](https://github.com/torvalds/linux/blob/v6.1/drivers/base/platform.c)。

```c
static int gpu_platform_probe(struct platform_device *pdev)
{
    void __iomem *regs;
    int irq;

    regs = devm_platform_ioremap_resource(pdev, 0);
    if (IS_ERR(regs))
        return PTR_ERR(regs);

    irq = platform_get_irq(pdev, 0);
    if (irq < 0)
        return irq;

    return gpu_core_probe(&pdev->dev, regs, irq);
}

static const struct of_device_id gpu_of_ids[] = {
    { .compatible = "vendor,mygpu" },
    { }
};
MODULE_DEVICE_TABLE(of, gpu_of_ids);

static struct platform_driver gpu_platform_driver = {
    .probe = gpu_platform_probe,
    .remove = gpu_platform_remove, /* v6.1 中此回调返回 int */
    .driver = {
        .name = "mygpu",
        .of_match_table = gpu_of_ids,
    },
};
```

### PCIe 设备

标准 PCIe Endpoint 经配置空间发现，通常无需在 DTS 中为 Endpoint 手工填 BAR 地址。PCI host bridge 及其窗口、中断等仍可能来自固件描述。PCIe 设备在 Linux 中使用 `pci_dev` 和 `pci_driver`。

```text
典型根总线扫描：
pci_scan_root_bus_bridge() -> pci_scan_child_bus()
  -> pci_scan_child_bus_extend() -> pci_scan_slot()
  -> pci_scan_single_device()
     -> pci_scan_device() -> pci_setup_device()
     -> pci_device_add() -> device_initialize() + device_add()
        此时 match_driver = false

资源处理后启动驱动：
pci_bus_add_devices() -> pci_bus_add_device()
  -> match_driver = true
  -> device_attach()

匹配与探测：
pci_bus_match() -> pci_match_device()
  -> driver core 的探测路径（匹配成功后）
  -> pci_device_probe() -> PCI 探测包装层 -> pci_driver.probe()
```

`pci_device_add()` 已把内嵌设备加入设备模型。`pci_bus_add_device()` 补充 PCI sysfs 项并允许匹配。参见 [PCI 枚举](https://github.com/torvalds/linux/blob/v6.1/drivers/pci/probe.c)、[PCI 启动探测](https://github.com/torvalds/linux/blob/v6.1/drivers/pci/bus.c)、[PCI 驱动](https://github.com/torvalds/linux/blob/v6.1/drivers/pci/pci-driver.c)。

```c
static void gpu_free_irq_vectors(void *data)
{
    pci_free_irq_vectors(data);
}

static int gpu_pci_probe(struct pci_dev *pdev,
                         const struct pci_device_id *id)
{
    struct device *dev = &pdev->dev;
    int ret;

    ret = pcim_enable_device(pdev);
    if (ret)
        return ret;

    /* 演示设备使用 BAR0 和 32 位 DMA，实际按硬件能力选择。 */
    ret = pcim_iomap_regions(pdev, BIT(0), "mygpu");
    if (ret)
        return ret;

    ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
    if (ret)
        return ret;

    ret = pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_MSI | PCI_IRQ_MSIX);
    if (ret < 0)
        return ret;

    ret = devm_add_action_or_reset(dev, gpu_free_irq_vectors, pdev);
    if (ret)
        return ret;

    pci_set_master(pdev);
    return gpu_core_probe(dev, pcim_iomap_table(pdev)[0],
                          pci_irq_vector(pdev, 0));
}

static const struct pci_device_id gpu_pci_ids[] = {
    { PCI_DEVICE(0x1234, 0x5678) }, /* 演示 ID */
    { }
};
MODULE_DEVICE_TABLE(pci, gpu_pci_ids);

static struct pci_driver gpu_pci_driver = {
    .name = "mygpu",
    .id_table = gpu_pci_ids,
    .probe = gpu_pci_probe,
    .remove = gpu_pci_remove, /* 返回 void */
};
```

示例把 IRQ 向量的释放挂入 devres。若公共 core 随后用 `devm_request_irq()` 注册处理程序，反向释放顺序会先拆处理程序、再释放向量。remove 仍应停止提交、DMA 和中断源。若 core 初始化到一半失败，也应回滚已启动的硬件和已发布的接口。

## 3. 同一个 GPU 模块如何支持多种设备形态

| 场景 | 结论 |
|---|---|
| 同一个 `.ko` 同时注册 PCI 和 platform 驱动 | 可以。两个驱动对象，两个 probe 入口，共用 GPU core |
| 同一个 `struct device` 同时属于 PCI 和 platform 总线 | `dev->bus` 只有一个槽位 |
| PCI 或 platform GPU 发布 class device | 可以。通常是一个带 `parent` 的独立逻辑设备 |
| PCI GPU 创建 platform 子设备 | 可以。子设备有自己的 `struct device` 和绑定关系 |
| 同一 GPU 对外提供多个字符入口 | 可以。每个入口使用对应的设备号，子系统可按 minor 分发 |
| 两个总线前端同时接管同一硬件功能 | 会争用寄存器、中断、复位和电源状态。应明确资源所有权 |

```c
static int __init gpu_init(void)
{
    int ret;

    ret = platform_driver_register(&gpu_platform_driver);
    if (ret)
        return ret;

    ret = pci_register_driver(&gpu_pci_driver);
    if (ret)
        platform_driver_unregister(&gpu_platform_driver);

    return ret;
}

static void __exit gpu_exit(void)
{
    pci_unregister_driver(&gpu_pci_driver);
    platform_driver_unregister(&gpu_platform_driver);
}

module_init(gpu_init);
module_exit(gpu_exit);
```

同一个模块用一对 `module_init()` / `module_exit()` 统一注册和回滚。`module_platform_driver()` 和 `module_pci_driver()` 适用于各自独立的单驱动模块。两个前端各自解析资源，再把对应实例的 `struct device *`、MMIO、IRQ 交给公共 core。若需要 bus-specific reset 或电源回调，可由前端提供操作表。

### PCI 父设备与 platform 子设备

有独立管理边界的片上功能，例如示意性的板载监控单元，可以由 PCI 前端创建一个 platform 子设备。v6.1 可用 `platform_device_register_full()`，按需通过 `platform_device_info` 提供 `parent`、`name`、子功能资源及平台数据。父驱动需要在回滚和 remove 时先 `platform_device_unregister()`，让子驱动退出，再释放父设备依赖的 BAR、IRQ 或时钟。若父驱动已独占 BAR，子设备直接再次申请同一范围可能失败。可以由父驱动提供受控的寄存器访问接口，或规划独立可声明的资源。父子关系本身也不会自动把父设备的 DMA 配置传给子设备。参见 [platform 注册实现](https://github.com/torvalds/linux/blob/v6.1/drivers/base/platform.c)。

```mermaid
flowchart TD
    SOC["SoC GPU：platform_device"] --> PF["platform_driver.probe"]
    PCIE["PCIe GPU：pci_dev"] --> PCI["pci_driver.probe"]
    PF --> CORE["公共 GPU core：每设备实例状态"]
    PCI --> CORE
    CORE --> UAPI["DRM / KFD 或专用 UAPI"]
    CORE --> ATTR["sysfs / hwmon 属性"]
    PCIE -. "可选：独立硬件功能" .-> CHILD["platform 子设备"]
```

## 4. Class、Device、Cdev 与用户空间

| API | 注册对象或作用 | 用户空间表现 |
|---|---|---|
| `class_create(THIS_MODULE, "mygpu")` | 注册 `struct class`，这是 v6.1 签名 | `/sys/class/mygpu/` |
| `alloc_chrdev_region()` | 分配并保留 `dev_t` 范围 | 可用 `MAJOR()`、`MINOR()` 读取设备号 |
| `cdev_init()` / `cdev_add()` | 设置 `file_operations`，建立设备号到 `cdev` 的映射 | 节点存在时，VFS 可派发字符设备操作 |
| `device_create()` | 注册带 `class`、`parent`、`devt`、`drvdata` 的 `struct device` | class 链接和设备属性，`devt` 非零时可经 devtmpfs 等机制出现 `/dev` 节点 |
| `device_create_file()` / 属性组 | 注册设备属性 | `/sys/class/mygpu/gpu0/temperature` 等 |

`/sys/class/mygpu/gpu0` 通常是指向 `/sys/devices/…` 下设备对象的符号链接。若 devtmpfs 已启用并挂载，设备核心可创建对应节点。用户空间设备管理器也可按规则处理节点权限、属组和额外链接。`device_create()` 与 `cdev_add()` 使用同一个 `dev_t` 时，两者分别提供同一个字符入口的发布信息和操作分发。参见 [device core](https://github.com/torvalds/linux/blob/v6.1/drivers/base/core.c)、[devtmpfs](https://github.com/torvalds/linux/blob/v6.1/drivers/base/devtmpfs.c)、[字符设备核心](https://github.com/torvalds/linux/blob/v6.1/fs/char_dev.c)。

### sysfs 路径

sysfs 也是用户空间接口。常见用途包括读取温度、频率、功耗及状态，通过有写回调的属性配置策略。实际温度接口通常使用 hwmon 的 `temp*_input`，单位为毫摄氏度。

```c
static ssize_t temperature_show(struct device *dev,
                                struct device_attribute *attr,
                                char *buf)
{
    struct gpu_device *gpu = dev_get_drvdata(dev);

    return sysfs_emit(buf, "%d\n", READ_ONCE(gpu->temperature_mC));
}
static DEVICE_ATTR_RO(temperature);

/* gpu_dev 发布时，可注册属性组。单项演示：
 * ret = device_create_file(gpu_dev, &dev_attr_temperature);
 */
```

```text
cat /sys/class/mygpu/gpu0/temperature
  -> VFS read -> kernfs / seq_file -> sysfs_kf_seq_show()
  -> device 的 sysfs_ops.show，即 dev_attr_show()
  -> temperature_show()
```

上面是普通文本属性的读取路径。可写属性由 sysfs 走 `store`。属性组可用 `device_create_with_groups()` 随逻辑设备注册，减少设备发布时用户空间先看到对象、后看到属性的窗口。参见 [sysfs 文本属性实现](https://github.com/torvalds/linux/blob/v6.1/fs/sysfs/file.c)。

### 字符设备路径

```c
static const struct file_operations gpu_fops = {
    .owner          = THIS_MODULE,
    .open           = gpu_open,
    .release        = gpu_release,
    .unlocked_ioctl = gpu_ioctl,
    .mmap           = gpu_mmap,
    .poll           = gpu_poll,
};

/* 假设 gpu->class 已创建，gpu 私有状态已初始化。 */
static int gpu_register_chrdev(struct gpu_device *gpu, struct device *parent)
{
    int ret;

    ret = alloc_chrdev_region(&gpu->devt, 0, 1, "mygpu");
    if (ret)
        return ret;

    cdev_init(&gpu->cdev, &gpu_fops);
    gpu->cdev.owner = THIS_MODULE;

    ret = cdev_add(&gpu->cdev, gpu->devt, 1);
    if (ret)
        goto err_region;

    gpu->node = device_create(gpu->class, parent, gpu->devt, gpu, "gpu0");
    if (IS_ERR(gpu->node)) {
        ret = PTR_ERR(gpu->node);
        goto err_cdev;
    }

    return 0;

err_cdev:
    cdev_del(&gpu->cdev);
err_region:
    unregister_chrdev_region(gpu->devt, 1);
    return ret;
}
```

这里用一个实例讲解。多 GPU 可以在模块级共享 class，并分配唯一 minor 和节点名。移除时，驱动需要阻止新操作、撤下设备模型对象和 cdev 映射，并释放设备号，所有实例都撤下之后再销毁共享 class。`cdev_add()` 成功即可能被已有节点打开，发布失败的回滚也需处理已经打开的 fd。`cdev_del()` 之后已打开的 fd 仍可调用 fops，因此私有状态需按文件引用保活，热拔插后须阻止访问已拆除的硬件，并处理仍存活的映射。`.owner` 负责模块引用，设备实例的引用另外管理。

```mermaid
flowchart TD
    U["用户进程"] --> S["读 sysfs 属性"]
    U --> N["打开 /dev/gpu0"]
    S --> K["kernfs / sysfs"]
    K --> A["device_attribute.show"]
    N --> I["字符 inode：i_rdev"]
    I --> C["chrdev_open：按设备号定位 cdev"]
    C --> F["file_operations：open / ioctl / mmap / poll"]
```

首次打开字符特殊文件时，VFS 经 `def_chr_fops.open` 进入 `chrdev_open()`。它复用已有的 `inode->i_cdev`，或以 `inode->i_rdev` 在 `cdev_map` 查找。随后替换 `file->f_op`，再调用驱动的 `.open`。之后的 `ioctl()`、`mmap()` 等由 fd 对应的 `file->f_op` 派发。普通驱动可在 `gpu_open()` 用 `container_of(inode->i_cdev, struct gpu_device, cdev)` 找到实例，并将持有引用的私有上下文放入 `file->private_data`。

| 组合 | class 下有设备对象 | 自动出现 `/dev/gpu0` | 字符节点能打开 |
|---|---|---|---|
| 只保留设备号并添加 cdev | 无 | 无 | 可用正确设备号手工创建字符节点后打开 |
| 只创建带该设备号的 class device | 有 | 系统支持节点发布时可以 | 无匹配 cdev 且未自动加载处理者时，字符打开路径返回 `ENXIO` |
| cdev 和 class device 均注册 | 有 | 系统支持节点发布时可以 | 可进入驱动 `.open`，其结果还取决于权限和驱动状态 |

手工实验应读取实际分配的主次设备号，例如 `240:0` 时可执行 `mknod /dev/gpu0 c 240 0`。能打开节点的前提还包括挂载选项和访问权限，`ioctl`、`mmap` 则需要对应 fops。`/dev/gpu0` 本身就是用户进程使用的入口。

## 5. AMDGPU、DRM 和 KFD 实例

| 入口 | 所属层 | 用途 |
|---|---|---|
| `/sys/bus/pci/devices/0000:01:00.0/` | PCI 设备模型 | PCI ID、配置和资源等 |
| `/sys/class/drm/card0/device/` | DRM class 设备指向其父设备 | 可回到 GPU 的 PCI 设备，查看 AMDGPU 和 hwmon 属性 |
| `/dev/dri/card0` | DRM primary node | 显示/KMS 及允许的 DRM 请求，相关操作受权限与 DRM master 等约束 |
| `/dev/dri/renderD128` | DRM render node | 无 KMS 的渲染与计算请求，受 render-node ioctl 白名单和节点权限约束 |
| `/dev/kfd` | KFD 全局字符入口 | 支持的 GPU 上的拓扑相关资源选择、HSA 队列、内存及 doorbell 等计算请求 |
| `/sys/class/kfd/kfd/topology/` | KFD sysfs | 节点、内存及互连拓扑 |
| `/sys/kernel/debug/dri/0/` | DRM debugfs | 调试信息，依赖内核配置及挂载 |

### DRM 如何把 minor 接到 AMDGPU

```text
PCI core -> amdgpu_pci_probe()
  -> devm_drm_dev_alloc(..., &amdgpu_kms_driver, ..., ddev)
  -> amdgpu_driver_load_kms()
  -> drm_dev_register()
     -> drm_minor_register() 为对应 minor 发布设备并登记到 IDR

DRM core 初始化：
register_chrdev(DRM_MAJOR, "drm", &drm_stub_fops)

打开 DRM 节点：
chrdev_open() -> drm_stub_open()
  -> drm_minor_acquire(iminor(inode))
  -> 切换到 minor 所属 drm_driver.fops
  -> AMDGPU 提供的 DRM open 路径
```

`drm_sysfs_minor_alloc()` 创建带 DRM class、`devt` 和父设备的 `struct device`。AMDGPU 将 PCI 设备作为 DRM 设备的父对象，并向 DRM core 提供 `amdgpu_kms_driver`。v6.1 的 DRM core 共享一个字符注册入口，按 minor 查找，GPU 驱动无需为每个 DRM 节点各自调用 `cdev_add()`。以后续 `DRM_IOCTL_AMDGPU_CS` 为例，`drm_ioctl()` 根据 ioctl 描述及权限派发到 AMDGPU 命令提交实现。参见 [AMDGPU PCI 和 DRM 驱动定义](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c)、[DRM minor 和字符分发](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/drm_drv.c)、[DRM sysfs](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/drm_sysfs.c)。

### KFD 如何发布字符入口

启用相应内核配置后，`kfd_chardev_init()` 用 `register_chrdev(0, …, &kfd_fops)` 分配主设备号并安装操作，再用 `class_create()` 和 `device_create()` 发布 minor 0。`register_chrdev()` 经 `__register_chrdev()` 同时处理设备号和 cdev 注册。`/dev/kfd` 是全局入口，计算请求可通过 `gpu_id` 等定位目标 GPU。AMDGPU 与 KFD 通过 `amdgpu_amdkfd.c` 等桥接代码集成。SoC/PCIe 双前端及 PCI 下的 platform 子设备是前文的架构示例，AMDGPU 的这里所示路径由 PCI 前端绑定。参见 [KFD 字符入口](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/amd/amdkfd/kfd_chardev.c)、[AMDGPU/KFD 桥接](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/amd/amdgpu/amdgpu_amdkfd.c)。

### GPU KMD 分层

| 层 | 职责 | 典型实现 |
|---|---|---|
| 总线前端 | 发现后的绑定、资源获取、DMA 配置、PM 与热拔插入口 | `gpu_pci.c`、`gpu_platform.c` |
| 公共设备与硬件层 | 每实例状态、寄存器、固件、复位和中断处理 | device、IRQ、firmware 代码 |
| 内存与执行层 | BO、显存和系统内存、GPUVA、队列和 ring、调度与 fence | GEM/TTM、GPU VM、DRM sched 或硬件队列 |
| 子系统与 UAPI | 用户句柄、ioctl 校验、共享或映射、权限、拓扑和状态 | DRM、KFD、sysfs/hwmon |

典型依赖顺序是前端资源就绪 → core 初始化 → 发布用户入口。卸载按依赖逆序执行，并把开放文件、正在执行的作业和映射生命周期纳入资源管理。

## 6. Linux v6.1 源码索引

| 主题 | v6.1 源码 | 建议搜索 |
|---|---|---|
| 通用结构体 | [device.h](https://github.com/torvalds/linux/blob/v6.1/include/linux/device.h)、[device/](https://github.com/torvalds/linux/tree/v6.1/include/linux/device) | `struct device`、`struct device_driver`、`struct bus_type`、`struct class` |
| 设备对象与 class | [core.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/core.c)、[class.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/class.c) | `device_add`、`device_create_groups_vargs`、`__class_create` |
| 驱动注册、匹配与绑定 | [driver.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/driver.c)、[bus.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/bus.c)、[dd.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/dd.c) | `driver_register`、`bus_probe_device`、`really_probe`、`driver_bound` |
| Platform | [base/platform.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/platform.c)、[of/platform.c](https://github.com/torvalds/linux/blob/v6.1/drivers/of/platform.c) | `platform_match`、`platform_probe`、`of_platform_populate` |
| PCI / PCIe | [pci/probe.c](https://github.com/torvalds/linux/blob/v6.1/drivers/pci/probe.c)、[pci/bus.c](https://github.com/torvalds/linux/blob/v6.1/drivers/pci/bus.c)、[pci-driver.c](https://github.com/torvalds/linux/blob/v6.1/drivers/pci/pci-driver.c) | `pci_device_add`、`pci_bus_add_device`、`pci_bus_match`、`pci_device_probe` |
| sysfs、节点和字符设备 | [sysfs/file.c](https://github.com/torvalds/linux/blob/v6.1/fs/sysfs/file.c)、[devtmpfs.c](https://github.com/torvalds/linux/blob/v6.1/drivers/base/devtmpfs.c)、[char_dev.c](https://github.com/torvalds/linux/blob/v6.1/fs/char_dev.c) | `sysfs_kf_seq_show`、`devtmpfs_create_node`、`cdev_add`、`chrdev_open` |
| DRM | [drm_drv.c](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/drm_drv.c)、[drm_sysfs.c](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/drm_sysfs.c)、[drm_ioctl.c](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/drm_ioctl.c) | `drm_dev_register`、`drm_stub_open`、`drm_sysfs_minor_alloc`、`drm_ioctl` |
| AMDGPU 与 KFD | [amdgpu_drv.c](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c)、[amdgpu_cs.c](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/amd/amdgpu/amdgpu_cs.c)、[kfd_chardev.c](https://github.com/torvalds/linux/blob/v6.1/drivers/gpu/drm/amd/amdkfd/kfd_chardev.c) | `amdgpu_pci_probe`、`amdgpu_cs_ioctl`、`kfd_chardev_init`、`kfd_ioctl` |

> [!tip] 用三个问题定位对象
> 谁拥有硬件资源？看总线设备和绑定的驱动。用户从哪里查看或配置属性？沿 class 或 bus 的 sysfs 视图找属性。用户从哪里打开 GPU 并提交工作？沿字符节点的设备号查到 cdev，再追踪对应 fops 与 ioctl。
