# A100 与 Orin 内核模式驱动对照

本文比较 PCIe 版 NVIDIA A100（OpenRM 620.70.06）与集成 GPU 的 NVIDIA Orin（nvgpu，L4T r36.4.3）。源码符号按课件所用版本记录。

## 1. 驱动模块与设备绑定

A100 的主要模块可按用途独立加载。

| 模块 | 主要职责 |
| --- | --- |
| `nvidia.ko` | 注册 PCI 驱动，管理设备资源、寄存器访问、提交调度与固件 |
| `nvidia-uvm.ko` | 统一虚拟内存 |
| `nvidia-modeset.ko` | 显示模式设置 |
| `nvidia-drm.ko` | 接入 Linux DRM 显示框架 |

无需显示的计算服务器通常可以省去 modeset 和 DRM 模块。Orin 的 GPU 驱动模块名为 `nvgpu`，注册的 platform driver 名为 `gk20a`。

![A100 通过 PCIe 枚举，Orin 通过设备树发现。两条路径均由总线匹配驱动并调用 probe。](device-binding.svg)

内核枚举设备，模块加载时注册驱动。设备或驱动加入总线后，总线可尝试匹配。匹配通过后调用 `probe`，初始化成功后建立绑定。设备移除或驱动卸载时，`remove` 释放相应资源。

### 1.1 A100 的 PCIe 枚举

PCIe 的 Root Complex 连接处理器和内存，Switch 扩展端口并转发事务，Endpoint 提供最终的外设功能（例如 GPU、网卡或 NVMe SSD）。PCIe 采用点对点串行链路。每条链路由若干 lane 组成，常用宽度有 ×1、×4、×8 和 ×16。PCIe 版 A100 使用 ×16，实际速率与宽度由链路训练协商。读写请求及完成响应通过事务层数据包（TLP）传输。

内核沿 PCIe 拓扑扫描并登记功能，使用专用配置事务读取各功能的配置空间。传统配置区为 256 字节，PCIe 扩展到 4 KiB。配置空间开头是标准头部，包含设备标识及资源信息。

| 字段 | 用途 |
| --- | --- |
| Vendor ID | 标识厂商，NVIDIA 为 `0x10de` |
| Device ID | 区分设备型号 |
| Class Code | 3 字节类别码。课件列出的类/子类为 `0x0300`（VGA）和 `0x0302`（3D 控制器） |
| Subsystem Vendor ID / Subsystem ID | 标识板卡厂商与板型 |
| BAR0–BAR5 | 描述地址窗口，64 位 BAR 占用两个相邻槽位 |
| Capabilities | 指示 MSI、MSI-X 等能力及其位置 |

课件展示的 OpenRM 匹配表固定 Vendor ID 为 `0x10de`，设备及子系统标识使用通配条件，并按 VGA 或 3D 控制器类别筛选。命中表项只会触发探测，驱动还需在初始化时确认具体芯片及支持情况。

### 1.2 Orin 的设备树发现

Orin 的 GPU 是 SoC 内集成引擎，由设备树描述。内核启动时解析设备树，为相应节点创建 `platform_device` 并注册到 platform 总线。

| 属性 | 用途 |
| --- | --- |
| `compatible` | 标识硬件，例如 `nvidia,ga10b`，和驱动的 `of_match_table` 匹配 |
| `reg` | 描述寄存器窗口的基址与长度，供驱动获取 MMIO 资源 |
| `interrupts` | 描述中断资源，供驱动按索引取得 IRQ |

`tegra_gk20a_of_match` 覆盖多个 Tegra GPU 世代。Orin 的 `nvidia,ga10b` 表项通过 `.data` 指向 `ga10b_tegra_platform`。表中还包括 Xavier 的 `nvidia,gv11b`、Tegra X1 的 `nvidia,tegra210-gm20b` 和虚拟 GPU 的 `nvidia,ga10b-vgpu`。课件所示驱动关闭了 sysfs 手动绑定和解绑入口。

### 1.3 两条探测路径

| 环节 | A100 / OpenRM | Orin / nvgpu |
| --- | --- | --- |
| 注册 | `pci_driver` 提供 `name`、`id_table`、`probe`、`remove` 和 `shutdown`，并声明偏好异步探测 | `platform_driver` 通过 `of_match_table` 声明支持的设备 |
| 入口 | `nv_pci_probe` 接收 `pci_dev` 与命中的表项，必要时把初始化交给延迟工作线程 | `gk20a_probe` 接收 `platform_device`，用 `of_match_device` 取平台参数，缺少数据时返回 `-ENODATA` |
| 初始化 | 遍历 BAR 找寄存器窗口，读取设备与子系统标识和总线位置，关联设备状态并设置 DMA 掩码与段大小 | 按物理 GPU 或虚拟 GPU 选择路径，物理设备最终经 `gk20a_init_support` 初始化子系统 |
| 清理 | 每个实例有独立状态，按初始化的逆序释放已获取资源 | 探测失败时按获取资源的逆序回退 |

## 2. BAR、MMIO 与 DMA

设备通过 BAR 声明窗口大小和类型。固件或操作系统为窗口分配地址并写回 BAR。访问地址落入窗口时，设备按窗口内偏移定位对应资源。驱动获取并保留窗口资源，再将所需 MMIO 区域映射到内核虚拟地址空间。以课件中的 NVIDIA GPU 用法为例，BAR0 用于控制寄存器，BAR1 用于访问显存，doorbell 位于用于提交的 MMIO 窗口。具体布局取决于设备。

课件中的 `lspci` 示例来自沐曦设备（`9999:4001`，驱动 `METAX`），用于观察 PCIe 资源分配。

```text
$ lspci -vv -s 0000:2c:00.0
2c:00.0 Display controller: Device 9999:4001 (rev 01)
    Subsystem: Device 9999:4001
    Interrupt: pin A routed to IRQ 915
    NUMA node: 0
    Region 0: Memory at 22c000000000 (64-bit, prefetchable) [size=64G]
    Region 2: Memory at 22d000000000 (64-bit, prefetchable) [size=8M]
    Region 5: Memory at a8a00000 (32-bit, non-prefetchable) [size=1M]
    Expansion ROM at a8800000 [disabled] [size=2M]
    Capabilities: <access denied>
    Kernel driver in use: METAX
    Kernel modules: metax
```

| 机制 | 谁发起 | 典型用途 |
| --- | --- | --- |
| MMIO | CPU 通过内核映射访问设备寄存器 | 读状态、写控制寄存器或 doorbell |
| DMA | 设备使用 DMA 地址访问内存 | GPU 读取 GPFIFO 和 pushbuffer，或搬运大块数据，完成时可发出中断 |

CPU 执行代码时使用虚拟地址，由 CPU 页表翻译。驱动通过映射访问设备寄存器的物理资源。设备进行 DMA 时使用 DMA API 返回的设备可见地址。有 IOMMU 的系统可通过 IOMMU 将 I/O 虚拟地址翻译到物理内存。DMA 掩码声明设备的寻址范围，供内核选择可达的 DMA 地址。

## 3. 中断处理

| 环节 | A100 / OpenRM | Orin / nvgpu |
| --- | --- | --- |
| 中断来源 | PCIe 配置空间能力，如 MSI-X | 设备树声明的中断线 |
| 分组 | 按中断向量区分来源 | 分为 stall 与 nonstall |
| 上半部 | 确认中断归属并触发后续处理 | 确认事件，必要时返回 `IRQ_WAKE_THREAD` |
| 后续分发 | RM（Resource Manager） | CIC 监视器 |

Orin 通过 `platform_irq_count()` 统计中断资源，通过 `platform_get_irq()` 按索引获取 IRQ。只有一条中断线时，它归入 stall。多条时，最后一条归入 nonstall，其余归入 stall。stall 用于需要停住引擎并处理的错误或异常，nonstall 用于完成通知等无需停住引擎的事件。

驱动使用 `devm_request_threaded_irq()` 注册处理程序，设备解绑时由设备资源管理机制释放。stall 路径中的 `gk20a_intr_isr_stall` 调用 `nvgpu_cic_mon_intr_stall_isr` 进行分发。

## 4. 开源 KMD 参考

三星 Exynos 与 AMD Xclipse GPU 是课件提到的 SoC 集成 GPU 对照案例。原笔记记录 GitHub 上有开源代码可参考，未附具体仓库。

| SoC | GPU | 课件记录的架构 |
| --- | --- | --- |
| Exynos 2200 | Xclipse 920 | RDNA 2，2022 年商用，支持硬件光追 |
| Exynos 2400 | Xclipse 940 | RDNA 3，2024 年商用 |
| Exynos 2500 | Xclipse 950 | 课件引用的资料指向 RDNA 3 或 3.5 |
| Exynos 2600 | Xclipse 960 | 课件列为 RDNA 4 或采用部分 RDNA 4 特性的定制架构 |
| Exynos 2700 | Xclipse 970 | 课件中的预测为 RDNA 5、三星 2 nm |

## 5. 任务提交与调度

课件从 channel、GPFIFO、doorbell、runlist、PBDMA 到执行引擎介绍提交链路。可以分成三项职责。

1. **填队列。** 提交方将命令写入 pushbuffer，并在 channel 的 GPFIFO 环形队列中写入指向命令缓冲区的条目。发布新写指针前要保证条目和命令数据对 GPU 可见。
2. **通知和执行。** 提交方通过 MMIO 写 doorbell，硬件据此获知有待处理工作。runlist 描述可调度的 channel 或 channel group，PBDMA 取 GPFIFO 条目及命令并送往执行引擎。
3. **跟踪完成。** 生产者推进写指针，消费者推进读指针，两者按队列长度回绕。队列的判空、判满规则由实现决定。读指针反映队列消费进度，任务完成由 fence 或完成通知单独跟踪。

课件把 A100 的用户态提交与 Orin 的内核态提交作为两条路径来比较，涉及提交入口、doorbell token、GPFIFO 读写指针、内存屏障和 fence。原截图是章节提纲，未给出 token 位域或指针计算公式。
