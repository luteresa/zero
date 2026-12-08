# GPU Cache 一致性原理与 BUG 分析

> BUG：3342220、5355344、5225261
> 
> 关键词：GPU L2、Cache Coherency、GPU PTE、Write-back、IOMMU、ATS、RM、UVM

## 1. 背景

GPU 可以通过 GPU MMU 将 System Memory 或 Peer Memory 映射到自己的虚拟地址空间。PTE 除了描述地址转换关系，还包含缓存及访问属性。

当 System Memory 被映射为 GPU L2-cacheable、non-coherent 时，GPU L2 中的数据不会必然随着 CPU 修改内存而自动更新或失效。如果物理页被释放并重新分配，旧 Cache Line 可能跨越物理页的生命周期，造成数据泄露或内存破坏。

本文基于 BUG 描述及评论的截图整理，未检查实际 CL diff。硬件访问模型和伪代码用于解释原理，不代表已验证的 NVIDIA 实现。

## 2. GPU 访问 System Memory 的基本原理

```mermaid
flowchart TD
    CPU[CPU Core] --> CC[CPU Cache]
    GPU[GPU SM / Engine] --> MMU[GPU MMU / TLB]
    MMU --> L2[GPU L2 Cache]
    L2 --> BUS[Interconnect / PCIe]
    BUS --> IOMMU[IOMMU / SMMU]
    IOMMU --> MEM[System Memory]
    CC --> MEM
    CC -.- L2
```

这是逻辑示意图，不代表具体硬件的 Cache Tag、互连和地址转换单元的物理位置。ATS 等机制也可能改变实际转换路径。

| 模块            | 作用                 |
| ------------- | ------------------ |
| GPU MMU / TLB | GPU VA 到目标地址的转换及缓存 |
| GPU L2        | 缓存实际数据             |
| IOMMU / SMMU  | DMA 地址转换与访问权限控制    |
| CPU Cache     | 缓存 CPU 访问的数据       |

典型的两级地址转换模型：GPU VA → IOVA → PA。

**GPU TLB 缓存的是地址转换关系，GPU L2 缓存的是数据。删除 PTE、Invalidate TLB 并不必然清除 L2 中的数据。**

## 3. GPU PTE 的缓存与一致性属性

以下四组概念是不同的分析维度，不代表所有 GPU 都有四组独立的 PTE bit。具体编码、组合及行为由硬件定义。

### 3.1 Cacheable / Non-cacheable

控制 GPU 访问是否允许使用特定级别的内部 Cache。

| 属性 | 行为 | 特点 |
| --- | --- | --- |
| Cacheable | 允许数据在指定 Cache 中驻留和复用 | 减少总线访问，但可能产生旧数据或 Dirty Line |
| Non-cacheable | 限制缓存驻留或复用，具体行为由硬件定义 | 减少缓存污染，但可能增加总线访问 |

Cacheable 适合反复访问的计算 Buffer；Non-cacheable 常用于流式访问或某些共享控制数据，但队列和同步变量的属性必须满足硬件协议。

注意：Non-cacheable 不等于完全绕过所有 Cache。某些硬件仍可能经过 L2、执行 invalidate-then-read，甚至留下 Cache Line。这正是 BUG 3342220 的关键。

### 3.2 Snoop / Non-snoop

控制设备访问是否参与目标侧的缓存窥探机制。以 PCIe 访问 Host Memory 为例：

- **Snoop**：请求可通过平台一致性机制与 CPU Cache 协调。读取时可以获得 CPU Cache 中的最新有效数据，写入时可触发必要的一致性操作。
- **Non-snoop**：请求不要求这种窥探，软件需要保证目标数据处于设备可正确访问的状态。

PCIe No Snoop 的实际效果取决于平台、Root Complex 和 IOMMU 等配置，不能简单理解为一定直达 DRAM，也不能保证性能一定更高。

关键区别：GPU 请求能够 snoop CPU Cache，并不意味着 CPU 写入时也会自动 invalidate GPU L2。

### 3.3 Coherent / Non-coherent

描述参与者之间是否由硬件维护共享数据的缓存一致性。

| 属性 | 行为 |
| --- | --- |
| Coherent | 在规定的一致性域和访问属性下，硬件维护共享数据的一致性 |
| Non-coherent | 硬件不提供完整的一致性保证，需要软件执行必要的缓存维护及同步 |

传统 PCIe 平台可能提供 I/O Coherency，但不一定支持 CPU 与 GPU 私有 Cache 的双向一致性。NVLink-C2C、CXL.cache 等可以提供更强的一致性能力，具体范围仍取决于平台；CXL.mem 本身不能简单等同于 GPU 私有 Cache 的双向一致性。

Coherent 不等于所有写入立即可见，也不等于不需要 Fence、Barrier 或原子操作。Unified Memory 同样不必然意味着硬件 Fully Coherent。

### 3.4 Volatile / Non-volatile

在本案例的 NVIDIA GPU PTE 语境中，Volatile / Non-volatile 与 GPU L2 对目标内存的访问和缓存策略有关。

- **Volatile**：采用硬件定义的 volatile 访问策略，限制缓存复用或触发特定维护行为。
- **Non-volatile**：允许按硬件定义的普通缓存策略访问。本案例中对应 L2-cacheable 映射。

PTE Volatile 是 MMU/硬件访问属性，不是 C/C++ volatile，也不能直接禁止编译器指令重排、寄存器缓存或写合并。是否绕过 L1、是否在 L2 分配 Cache Line，必须结合具体架构及指令语义判断。

### 3.5 四组属性的区别

| 属性 | 核心问题 |
| --- | --- |
| Cacheable | GPU 能否缓存和复用数据？ |
| Snoop | 设备请求是否参与目标侧缓存窥探？ |
| Coherent | 参与者之间是否由硬件维护数据一致性？ |
| Volatile | GPU 使用哪种硬件定义的 volatile 访问策略？ |

例如，GPU L2-cacheable + CPU-side snoop 仍可能是非双向一致的映射：GPU L2 miss 时可以获得 CPU 最新数据，但 GPU L2 hit 时可能直接返回旧数据。

## 4. Write-through / Write-back 与 Cache Maintenance

### 4.1 写入策略

假设 GPU 写入 A，内存原值为 Old。

| 策略 | GPU L2 | 下层内存 | 特点 |
| --- | --- | --- | --- |
| Write-through | A（Clean） | A | 写入完成后 L2 不持有独有的脏数据 |
| Write-back | A（Dirty） | Old | 最新数据可能仅存在于 L2，之后才写回 |

Write-through 也可能存在尚未完成的写事务，因此仍需要等待相关访问完成。这里的内存值表示逻辑上的下层可见数据，不要求一定已经落入物理 DRAM。

### 4.2 缓存维护与同步

| 操作                 | 含义                    |
| ------------------ | --------------------- |
| Clean / Writeback  | 将 Dirty Line 写回下层     |
| Invalidate         | 使 Cache Line 失效       |
| Clean + Invalidate | 先写回，再失效               |
| Evict              | 驱逐 Cache Line，必要时写回   |
| Memory Barrier     | 约束内存访问的顺序及相应可见性       |
| Fence / Completion | 等待指定工作或事务完成，具体保证取决于接口 |

硬件命令名为 invalidate 或 flush，不代表其精确语义一定与上述通用术语相同。本案例的 iGPU invalidate/evict 可能包含 Dirty Line 写回。

**Barrier 不天然等于 Flush；Flush 也不天然保证所有 GPU 工作已经结束。** 驱动必须同时满足访问同步、缓存维护和内存所有权交接的要求。

## 5. BUG 3342220：dGPU 读取旧数据

### 5.1 问题过程

假设进程 A 和 B 先后使用同一个物理页 P，GPU L2 对该内存采用 Write-through 策略。

| 阶段 | GPU L2 | System Memory P |
| --- | --- | --- |
| A 通过 GPU 写入 | AAAA（Clean） | AAAA |
| A unmap + free | AAAA（残留） | AAAA |
| B 分配 P，CPU 清零 | AAAA（旧数据） | 0000 |
| B 建立 cacheable 映射并读取 | 命中 AAAA | 0000 |

结果：B 读取到 A 的旧数据。内存本身可能是正确的，但 GPU 返回了错误的数据，存在**跨进程数据泄露风险**。

### 5.2 原修复为什么不够

RM 原来只在 free cacheable memdesc 时执行 L2 invalidate。

根据 BUG 描述，Ampere 之前相关 non-cacheable read 使用 invalidate-then-read，仍可能在 L2 中留下 Cache Line。因此，仅根据旧 memdesc 是否 cacheable 来判断是否需要清理，并不能覆盖所有残留情况。

### 5.3 修复方案

在建立新的 cacheable mapping 之前执行 L2 invalidate，并保证操作完成后才允许新映射被访问。

```mermaid
flowchart LR
    A[旧映射释放] --> B[新物理页使用者]
    B --> C[L2 Invalidate]
    C --> D[建立并启用 Cacheable Mapping]
    D --> E[GPU 读取新数据]
```

该方案不依赖上一任使用者的映射属性。在本案例的 Write-through 场景下，残留 Clean Line 可以安全失效，前提是旧写事务已经完成。

BUG 3342220：2021 年提出，截图记录 2023-02 进入 chips_a。

## 6. BUG 5355344：iGPU 内存破坏

### 6.1 问题过程

根据 BUG 描述，Blackwell iGPU（N1x / DIGITS / DGX Spark、Thor 等相关平台）的 L2 对目标内存采用 Write-back 策略。之前的 map 时 invalidate 方案不再安全。

| 阶段 | GPU L2 | System Memory P |
| --- | --- | --- |
| A 通过 GPU 写入 | AAAA（Dirty） | Old |
| A unmap + free | AAAA（Dirty 残留） | Old |
| B 分配 P，CPU 清零 | AAAA（Dirty 残留） | 0000 |
| B map 时执行 Flush/Invalidate | AAAA 被写回后失效 | AAAA |

结果：旧进程的 Dirty Line 写回了已经属于 B 的物理页，直接破坏新使用者的数据。

即使 B 不建立 GPU 映射，只要旧 Dirty Line 仍可写回原页，正常 Eviction 也可能造成类似破坏。具体是否发生取决于硬件地址转换和写回路径。

### 6.2 根本原因

Write-through 场景主要需要防止旧 Cache Line 被读取；Write-back 场景还必须防止旧 Dirty Line 在内存所有权切换后写回。

不能简单改为 map 时丢弃 Dirty Line，因为 Dirty Line 可能是合法写入的唯一最新副本。真正的问题是旧映射退出时没有完成应有的缓存维护。

### 6.3 修复方案

将 L2 Flush/Invalidate 从新 mapping 建立时，提前到旧 non-coherently cached mapping 的 unmap 阶段。

## 7. iGPU Unmap 的关键时序

```mermaid
flowchart TD
    A[停止相关 GPU 访问并完成必要同步] --> B[GPU VA Unmap / 清除 PTE]
    B --> C[GPU TLB Invalidate]
    C --> D[L2 Flush / Invalidate / Evict]
    D --> E[等待缓存维护及写回事务完成]
    E --> F[DMA Unmap]
    F --> G[释放物理页或归还所有权]
```

截图明确的核心顺序：GPU VA unmap + TLB invalidate → L2 invalidate/evict → DMA unmap。图中的访问同步、完成等待及最终释放是由安全生命周期推导出的必要条件，不代表实际 CL 中独立存在这些函数调用。

### 7.1 为什么在 GPU VA Unmap 之后？

如果先清理 L2，而旧 PTE/TLB 仍可被使用，GPU 可能再次访问内存并产生 Dirty Line。

因此，需要撤销旧地址映射，并通过必要的同步保证旧访问和 in-flight transaction 不会在清理后重新污染 Cache。共享或别名映射也必须纳入访问同步。

### 7.2 为什么在 DMA Unmap 之前？

如果 Cache Writeback 仍依赖 DMA/IOMMU 地址转换，提前解除 DMA Mapping 可能导致写回失败、IOMMU Fault，或者在地址被复用时错误写入其他内存。

因此，本案例要求 L2 写回及失效完成后，才能解除相关 DMA Mapping。具体写回路径由硬件决定。

### 7.3 为什么选择 Unmap 而不是 Free？

同一块内存可能被多个 GPU、多个 VA Space 或 P2P Mapping 使用。在 free 时集中清理，需要追踪所有曾经访问该内存的 GPU，还需要处理 GPU teardown 等复杂情况。

在 unmap 时清理，可以让每个 Mapping 对自己的缓存维护义务负责。物理页仍需在所有相关映射、引用和访问都安全结束后才能释放。

## 8. 最终修复策略

根据截图中 rel-38 集成 CL 的描述：

| 对比项  | dGPU（本案例 Write-through） | Tegra/iGPU（本案例 Write-back）  |
| ---- | ----------------------- | --------------------------- |
| BUG  | 3342220                 | 5225261（RM）+ 5355344（UVM）   |
| 问题   | Stale Read              | Memory Corruption           |
| 残留状态 | Clean Line              | Dirty Line                  |
| 修复时机 | 建立 cached map 前         | cached non-coherent unmap 时 |
| 目的   | 防止新映射读取旧数据              | 防止旧数据在所有权交接后写回              |

该策略是针对截图所述平台的硬件行为，不应推广为所有 dGPU 都是 Write-through、所有 iGPU 都是 Write-back。

## 9. RM / UVM 软件实现

RM（Resource Manager）负责底层资源、内存映射和硬件策略管理；UVM（Unified Virtual Memory）管理统一虚拟内存及相关 GPU VA 映射。

### 9.1 RM：BUG 5225261

- 将 cache/snoop 策略决策从 `dmaUpdateVASpace()` 提前到 `dmaAllocMapping()`。
- 在 `CLI_DMA_MAPPING_INFO` 中新增 `bNeedL2InvalidateAtUnmap`，记录 unmap 时的缓存维护义务。
- 没有 mapping info 的 RM 内部映射，按截图描述禁止建立需要 unmap-invalidate 的映射。
- `nvGpuOpsBuildExternalAllocPtes()` 将标志传递给 UVM，并补齐 UVM 路径缺失的 map 时 invalidate。
- 新增 HAL `kmemsysNeedInvalidateGpuCacheOnUnmap`；截图记录最初遗漏 GB10Y/GB20Y（TEGRA_DGPU_BLACKWELL），后续补齐。

设计思想：在 map 时确定策略，在 unmap 时执行对应义务，避免释放时重新推导映射属性。

```c
/* 概念伪代码，不是实际 NVIDIA 源码 */
info->bNeedL2InvalidateAtUnmap =
    hw_requires_unmap_invalidate(gpu) &&
    is_noncoherent_cached_mapping(info);

/* Unmap path: relevant accesses synchronized */
gpu_va_unmap();
gpu_tlb_invalidate_and_sync();
if (info->bNeedL2InvalidateAtUnmap)
    gpu_l2_flush_invalidate_and_wait();
dma_unmap();
```

### 9.2 UVM：BUG 5355344

UVM 自己管理 external allocation 的 PTE unmap，不经过 RM 的对应 VA unmap 路径，因此仅修改 RM 不够。

- UVM 根据 RM 返回的标志执行 L2 invalidate。
- 在 `clc96f.h` 中公开 L2 invalidate/flush method 字段（截图关联 BUG 5395602）。
- 新增 UVM 复现测试。
- UVM semaphore pool 在相关 Write-back iGPU 上使用 fully coherent mapping，因此截图指出不受此问题影响。

```mermaid
flowchart TD
    HAL[HAL: 硬件策略] --> RM[RM: Mapping 属性及维护标志]
    RM --> R[RM Unmap Path]
    RM --> U[UVM External Allocation Unmap Path]
    R --> L2[L2 Cache Maintenance]
    U --> L2
```

核心原则：硬件策略由 HAL/RM 决定，实际维护操作由拥有映射生命周期的模块执行。

### 9.3 分支记录

截图记录：r580_00（CL 36273032）、r580_78（36275975）、chips_a（36310384）、rel-38；只影响 Linux，r580_WOA 不需要。上述为截图记录，未通过 CL diff 独立验证。

## 10. ATS Invalidate 与 L2 Invalidate

ATS（Address Translation Services）允许设备获取并缓存地址转换结果。

| 操作 | 清理对象 |
| --- | --- |
| GPU TLB Invalidate | GPU VA 地址转换缓存 |
| IOMMU IOTLB Invalidate | IOMMU 地址转换缓存 |
| ATS Invalidate | 设备侧 ATS 地址转换缓存 |
| GPU L2 Invalidate | GPU 数据缓存 |

ATS Invalidate 本身不能普遍等同于 L2 Flush。

根据截图中的硬件 BUG 4201160，原设计希望 ATS Invalidate 联动清理 iGPU Cache，但 Blackwell iGPU 没有实现预期行为，Rubin iGPU 计划在硬件上修复。因此当前软件需要显式执行 L2 Cache Maintenance。具体硬件联动机制未得到验证。

## 11. 与 Linux DMA API 的关系

| Linux DMA API | 作用 |
| --- | --- |
| `dma_map_sg()` | 建立 DMA Mapping，并按平台及方向处理必要的 CPU 侧缓存维护 |
| `dma_sync_*_for_device()` | 将 streaming DMA buffer 交给设备访问时进行必要同步 |
| `dma_sync_*_for_cpu()` | 将 streaming DMA buffer 交给 CPU 访问时进行必要同步 |
| `dma_unmap_sg()` | 结束 DMA Mapping，并按 API 语义处理必要维护 |

Linux DMA API 通常负责 CPU Cache 与 DMA 设备之间的可见性及映射管理，但不会通用地替 GPU 驱动清理 GPU 私有 L2。GPU KMD 必须根据硬件要求额外维护 GPU Cache。

## 12. BUG 验证要点

| 场景 | 验证目标 |
| --- | --- |
| A 写入 → free → B 清零 → GPU read | Stale Read |
| A 写入 → free → B 写入 → GPU map | Dirty Writeback |
| A free → B 写入 → GPU Cache 压力 | 延迟 Eviction |
| Non-cacheable / Cacheable 切换 | 不同映射属性的残留 |
| RM / UVM External Mapping | 两条 unmap 路径覆盖 |
| Multi-GPU / P2P / Context Destroy / Teardown | 共享及异常释放路径 |
| Fully Coherent Mapping / 高频 map-unmap | 避免不必要维护及性能回退 |

测试需要确认实际物理页复用，并验证缓存维护及写回事务完成后才允许 DMA Unmap 和内存释放。以上为建议验证矩阵，不代表已执行的测试结果。

## 13. 总结：缓存一致性与内存生命周期

GPU KMD 必须同时管理四种生命周期：

1. Physical Memory：物理页的分配、引用和所有权。
2. DMA Mapping：设备访问内存的地址转换和权限。
3. GPU VA Mapping：GPU 虚拟地址映射及 TLB。
4. GPU Cache：实际数据的缓存、写回和失效。

对于本案例的 Write-back non-coherent mapping，安全释放的核心关系是：

```text
停止旧访问并同步
    → GPU VA Unmap + TLB Invalidate
    → L2 Writeback + Invalidate（完成）
    → DMA Unmap
    → 物理页释放 / 所有权交接
```

理解缓存一致性问题时，应分别回答四个问题：

- 地址还能不能访问？——MMU / TLB / IOMMU。
- 数据是不是最新的？——Cache Coherency / Cache Maintenance。
- 访问顺序及事务是否正确完成？——Barrier / Fence / Completion。
- 内存现在属于谁？——Memory Ownership / Mapping Lifecycle。

**两个 BUG 的本质不是单纯缺少一次 L2 Invalidate，而是 Cache 生命周期与物理内存所有权生命周期没有正确衔接。**
