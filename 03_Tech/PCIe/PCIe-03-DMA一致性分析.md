---
tags: [PCIe, DMA, Linux, memory-barrier]
---

# DMA 内存屏障与 Streaming DMA：设备如何看到正确的数据？

> 对应两个连续问题：`dma_wmb()` 如何保证 Descriptor 对设备可见？Streaming DMA 有什么特点？
> 主线：[[PCIe 建链分析]] · 中断：[[PCIe-02-MSI硬件触发分析]] · 写可靠性：[[PCIe-04-Posted Write可靠性分析]]

# 第一部分：dma_wmb() 到底做了什么？

## 1. 从一段典型驱动代码开始

```c
/* 1. 准备 DMA Descriptor */
desc->addr = dma_addr;
desc->len  = size;

/* 2. 保证描述符写入的顺序 */
dma_wmb();

/* 3. 通知设备执行任务 */
writel(new_wptr, doorbell);
```

Descriptor 是写给 DMA Engine 的任务清单：数据地址、长度、方向、控制位等。Doorbell 是通知设备“有新任务”的寄存器。

![Descriptor 与 Doorbell](<descriptor.svg>)

关键不是 CPU 把代码按顺序写出来，而是设备实际观察到的顺序必须正确。

## 2. CPU 写内存，数据不一定立即进入 DDR

现代 CPU 为提高性能，包含 Store Buffer、多个 Cache 层级，以及连接内存控制器的互连结构。

![CPU 写内存路径](<cache.svg>)

假设 DDR 某个地址原来的值是 100，CPU 写入 200。新值可能在 Store Buffer，或者已经位于 CPU 的 Dirty Cache Line，而 DDR 仍然是 100。

那么 EP 通过 PCIe Memory Read 请求读取该地址时，会读到 100 吗？

对于 **DMA coherent（硬件一致性）路径**，RC/内存互连可以参与缓存一致性协议，获取由 CPU Cache 持有的新值。EP 收到的 CplD 可以包含 200，即使物理 DDR 尚未写回。这里描述的是已对该一致性域可见的新值，不是尚未发布的任意 Store Buffer 数据。

![一致性 DMA 读取](<coherent-read.svg>)

PCIe EP 不需要自己理解 CPU 的 Cache 协议；主机 RC 和一致性互连负责桥接。不是所有平台或内存映射都具备这项能力。

## 3. Cache Coherency 与 Memory Ordering 是两件事

| 概念 | 解决问题 |
|---|---|
| 一致性（Coherency） | 同一个地址，设备是否能够看到 CPU 最新发布的值？ |
| 顺序（Ordering） | 多个不同地址的写，设备是否按预期的先后关系观察？ |
| 完成（Completion） | DMA 或设备业务是否真的执行完毕？ |

即使内存是 coherent 的，也不能自动保证多个字段的可见顺序。

### 3.1 不加屏障可能发生什么？

设 Descriptor 初始 addr = 0x1000，len = 256，owner = CPU。本次要提交 addr = 0x8000、len = 4096，最后将 owner 交给设备。

```c
desc->addr = new_addr;
desc->len  = new_len;
desc->owner = DEVICE_OWNED;  /* 错误：缺少发布屏障 */
```

CPU、编译器或互连的顺序行为可能使设备先观察到 owner，又看到旧的 addr/len。DMA 就可能读写错误地址或长度。

![不加屏障与加屏障的对比](<barrier-order.svg>)

正确写法（假设描述符来自 coherent DMA 内存）：

```c
desc->addr = new_addr;
desc->len  = new_len;
dma_wmb();
WRITE_ONCE(desc->owner, DEVICE_OWNED);
writel(new_wptr, doorbell);
```

含义：设备一旦按协议观察到所有权被交付，就必须能在正确的顺序关系下读取此前填好的字段。屏障建立顺序，不是等待 DMA 完成，也不是锁。

## 4. dma_wmb() 究竟如何对设备可见？

`dma_wmb()` 是 Linux DMA API 相关的写内存屏障，约束 DMA 共享内存中的写操作顺序。它要求屏障之前的内存写相对于之后的写按规定顺序变得可观察。

**它不是把 CPU Cache 全部刷进 DDR 的命令。**

- 一致性 DMA：可见性由硬件一致性/映射属性保障，屏障建立写入的顺序关系。
- 非一致性 DMA：如果是通过 coherent DMA API 分配的内存，平台仍负责提供 API 承诺的一致性语义，可能借助特殊映射属性。
- 普通可缓存的 Streaming DMA：需要通过 DMA map/sync/unmap 完成必要的缓存维护与所有权切换；只加 `dma_wmb()` 不能替代它们。

### 4.1 ARM64 和 x86 有什么差异？

Linux 内核不同架构实现可能变化，下表是典型实现：

| 架构 | 常见 __dma_wmb() | 原因 |
|---|---|---|
| ARM64 | `dmb oshst` | 弱内存顺序，需要约束 Outer Shareable 域的写顺序 |
| x86 | `barrier()`（编译器屏障） | 普通一致性、正常 WB 内存的写顺序本身较强 |

`dmb oshst` 不是 cache clean，也不是通用的“把所有写等到 DDR”。x86 的特殊内存类型、WC 或非普通存储路径也不能照搬这一结论。驱动使用可移植的 DMA API 即可，而不是按 CPU 型号随意省略屏障。

## 5. dma_wmb() 与 writel() 的关系

`dma_wmb()` 本身不保证 MMIO 访问的所有顺序属性；标准 `writel()` 在 Linux 的默认 MMIO 映射语义下，保证此前对 coherent DMA 内存的写在相应设备 MMIO 写前有序。

因此，对于只填 descriptor、再使用标准 `writel()` 敲门铃的简单模式，额外的 `dma_wmb()` 可能是冗余的；如果设备会独立轮询 owner/valid，则仍需在发布该字段前建立 DMA 内存顺序。

| API | 主要用途 |
|---|---|
| `dma_wmb()` | DMA 共享内存中，先准备数据，再发布状态 |
| `dma_rmb()` | DMA 共享内存中，先观察状态，再读取结果 |
| `writel()` | 有规定顺序语义的 MMIO 写 |
| `writel_relaxed()` | 放松部分与普通内存之间的顺序约束；不能直接假定等价 |
| `dma_sync_single_for_device()` | Streaming buffer 交给设备之前的必要同步 |
| `readl()` | MMIO 读；在合适条件下可用于刷新此前 posted MMIO 写 |

使用 relaxed 接口和特殊映射时，必须依据架构及驱动的内存顺序规则正确选择屏障。

## 6. 反方向：CPU 如何读取设备写回的数据？

设备完成 DMA 后，可能写入 result/status，再设置 DONE 或 owner。

![反向发布与获取](<dma-rmb.svg>)

```c
if (READ_ONCE(desc->owner) == CPU_OWNED) {
    dma_rmb();
    result = desc->result;
}
```

前提是设备确实保证先写 result，再发布 owner；CPU 的屏障不能纠正设备内部乱序。如果 result 位于 Streaming DMA buffer，还需要进行相应的同步 CPU 操作，再访问 payload。

## 7. 四种情况快速判断

| 场景 | 需要什么 |
|---|---|
| Coherent 内存，多个字段后发布 owner | dma_wmb() |
| Coherent 内存，设备写结果后发布 DONE，CPU 读结果 | dma_rmb() |
| 非一致性普通 Streaming buffer，CPU 修改后交设备 | dma_map_* 或 dma_sync_*_for_device |
| CPU 敲 MMIO Doorbell，要求此前共享内存已准备好 | 正确的 MMIO accessor 和必要屏障 |

**口诀：Cache 一致性解决“看到什么”，屏障解决“按什么顺序看到”，业务完成机制解决“是否做完”。**

---

# 第二部分：Streaming DMA 有什么特点？

## 8. Linux DMA API 的两种典型映射方式

| 比较项 | Coherent DMA | Streaming DMA |
|---|---|---|
| 常用接口 | dma_alloc_coherent() | dma_map_single() / dma_map_sg() |
| 典型用途 | Descriptor、Ring、设备控制/状态区 | 大块数据、网络包、图像、Tensor |
| 生命周期 | 常常长期存在，持续共享 | 按传输或批次建立映射，也可长期映射并同步 |
| CPU 与设备访问 | API 保证一致性语义，仍须协议与屏障 | 强调 CPU/设备所有权交替 |
| 缓存维护 | 通常不需显式 map/sync cache | API 按平台和方向进行必要操作 |
| CPU Cache 属性 | 依赖架构和映射，不一定不可缓存 | 普通 CPU buffer 通常可缓存 |
| IOMMU | 可能建立映射 | 可能建立/撤销映射 |
| 数据量 | 适合频繁访问的控制数据 | 适合吞吐型 payload |

Streaming 指的是面向一次或一段 DMA 传输的映射/同步模式，不是“数据必须连续不断流动”，也不是 PCIe 专有的一种 TLP 类型。

## 9. 例子：CPU 先处理图像，再交给设备

假设 CPU 对一张大图像进行预处理，之后交给 Orin EP 执行计算。图像数据在普通内存中，CPU 希望使用 Cache 获得高性能；设备只在任务阶段访问。

![Streaming DMA 所有权](<streaming-lifecycle.svg>)

1. CPU 分配 buffer，填充数据。
2. `dma_map_single()` 建立 DMA 映射并进行必要缓存维护。
3. 将返回的 dma_addr 写入描述符，设备开始读取。
4. CPU 不再擅自访问此设备所有的 buffer。
5. 确认 DMA 已经完成并停止访问后，解除映射或同步回 CPU。
6. CPU 可以再次访问。

例如：

```c
/* 小块、物理上适合 dma_map_single 的 kmalloc 内存 */
buf = kmalloc(size, GFP_KERNEL);
if (!buf)
    return -ENOMEM;

memcpy(buf, src, size);
dma_addr = dma_map_single(dev, buf, size, DMA_TO_DEVICE);
if (dma_mapping_error(dev, dma_addr)) {
    kfree(buf);
    return -EIO;
}

/* 提交 dma_addr 给设备；等待设备完成或安全取消 */
submit_dma(dma_addr, size);
wait_dma_done();  /* 示意：实际须处理超时、错误与停止 */

dma_unmap_single(dev, dma_addr, size, DMA_TO_DEVICE);
kfree(buf);
```

注意：100 MB 级 buffer 不能简单假设 kmalloc 一定能够分配；通常考虑页、Scatter-Gather 或其他合适机制。不能把任意 vmalloc 地址、栈地址或用户态虚拟地址直接当作单一 DMA 地址交给设备。

## 10. dma_map_single() 到底做了什么？

![DMA Mapping 路径](<mapping.svg>)

它可能进行以下工作（取决于平台）：

- 将 CPU buffer 对应物理内存转换成设备可用的 DMA 地址。
- 如果使用 IOMMU，建立 IOVA 到物理页的映射，并设置相应权限。
- 根据设备 DMA mask 判断设备能否访问目标内存。
- 如果无法直接访问，可能使用 SWIOTLB bounce buffer，进行必要的数据拷贝。
- 对非一致性平台，按 DMA 方向进行必要的 Cache clean / invalidate 等维护。

`dma_addr_t` 不是 CPU 虚拟地址；也不应假设等于 CPU 物理地址。Linux DMA API 抽象了这些差异。

### 非一致性例子：CPU 写入 200，DDR 仍为 100

在设备只能读取 DDR 的情况下，CPU 产生 Dirty Cache Line，设备可能还看到旧值。针对 CPU → 设备，映射/同步步骤会执行必要的 cache clean（或其他平台特定操作），使设备可看到新数据。

![非一致性缓存维护](<cache-sync.svg>)

设备写入内存后，CPU Cache 可能还持有旧值，CPU 重新取得 buffer 前需要相应同步，以免读到旧 Cache。真实操作随架构、Cache line、方向和映射状态而异，应调用 DMA API，不能靠手写通用 cache flush。

## 11. DMA 方向一定要选对

注意方向是**站在设备与主机内存之间看**。

| 方向 | 数据走向 | 例子 |
|---|---|---|
| DMA_TO_DEVICE | 主机内存 → 设备（设备读） | 输入图像、发送网络包 |
| DMA_FROM_DEVICE | 设备 → 主机内存（设备写） | 推理结果、接收网络包 |
| DMA_BIDIRECTIONAL | 两个方向 | 设备可能读写同一 buffer |

方向影响缓存维护、bounce buffer 拷贝和部分 IOMMU 的权限。不要为了省事全部选择 BIDIRECTIONAL；应与实际设备访问行为一致。映射、同步、解除映射必须使用匹配的参数。

## 12. 每次 map/unmap 与长期 map 后 sync 有何区别？

![两种 Streaming 用法](<two-modes.svg>)

### 模式一：每笔任务 map → DMA → unmap

简单，适用于单次传输。高频操作时，IOMMU 映射、TLB 管理或缓存维护可能引入开销。

### 模式二：映射一次，重复使用

Buffer 多次由 CPU 和设备轮流访问，以 `dma_sync_single_for_cpu()` 和 `dma_sync_single_for_device()` 完成同步与所有权交接。

```c
dma = dma_map_single(dev, buf, size, DMA_FROM_DEVICE);
if (dma_mapping_error(dev, dma))
    return -EIO;

for (i = 0; i < n; i++) {
    start_rx_dma(dma, size);
    wait_rx_done(); /* 确保设备已经不再写此 buffer */

    dma_sync_single_for_cpu(dev, dma, size, DMA_FROM_DEVICE);
    consume_result_readonly(buf, size);

    dma_sync_single_for_device(dev, dma, size, DMA_FROM_DEVICE);
}
dma_unmap_single(dev, dma, size, DMA_FROM_DEVICE);
```

这里 CPU 只读接收结果。若 CPU 还要写入供设备读取的数据，应按真实访问需求选择适当方向和协议。

这些 sync 函数**不会替你停止 DMA**，也不是互斥锁。必须先由队列、完成位、中断、fence 等机制确认设备不再访问该 buffer，然后才能切换所有权。

## 13. Scatter-Gather DMA：大块数据不必物理连续

对于大量页组成的 buffer，CPU 的逻辑连续数据未必对应连续物理页。DMA API 可使用 scatterlist，将一组内存段映射给设备。

![SG 映射](<scatter-gather.svg>)

```c
/* sglist 已经正确构造，orig_nents 是原始项数 */
mapped_nents = dma_map_sg(dev, sglist, orig_nents, DMA_TO_DEVICE);
if (!mapped_nents)
    return -EIO;

for_each_sg(sglist, sg, mapped_nents, i) {
    program_desc(sg_dma_address(sg), sg_dma_len(sg));
}
start_dma();
wait_dma_done();
dma_unmap_sg(dev, sglist, orig_nents, DMA_TO_DEVICE);
```

IOMMU 或 DMA 层可能合并相邻的段，所以返回的 mapped_nents 可能小于原始项数。设备描述符使用映射后的段数量和 DMA 地址/长度；unmap 及 sg sync 使用原始 nents。

## 14. 实际设备：控制面与数据面

例如 X86 RC + Orin EP、网卡或 GPU：

| 内存 | 常用组织方式 | 原因 |
|---|---|---|
| Command Ring / Descriptor | Coherent DMA | CPU 和硬件频繁交互 |
| Completion / Fence | Coherent DMA 或平台定义共享机制 | 频繁读取少量状态 |
| 图像、Tensor、网络包 | Streaming 或专用大内存映射机制 | 大数据吞吐 |
| Doorbell | MMIO（BAR 寄存器） | 通知设备新任务 |
| MSI/MSI-X | PCIe Memory Write 消息 | 设备通知 CPU |

实际 GPU 驱动还涉及 BO、VRAM、GART、dma-buf 等机制，并非所有 payload 都直接使用 dma_map_single，但控制面/数据面分离思想一致。

![控制面与数据面](<control-data.svg>)

## 15. x86 与 ARM 平台对比

|                 | x86 常见 coherent DMA     | ARM 非一致性设备（可能情况） |
| --------------- | ----------------------- | ---------------- |
| CPU Cache 中存在新值 | 硬件互连可提供一致性数据            | 设备可能无法看到，需要缓存维护  |
| map/unmap       | 仍可能进行 IOMMU、bounce、权限操作 | 除映射外可能有 cache 操作 |
| 驱动能否省略 DMA API  | 不能                      | 不能               |
| 屏障是否有用          | 有                       | 有                |

ARM 系统也可以支持 coherent DMA，具体取决于 SoC、设备连接路径及映射；不要把 ARM 等同于非一致性。

## 16. 最终复习

- `dma_alloc_coherent()` 解决共享控制区的一致性语义，不解决所有顺序问题。
- `dma_map_*` 不只是计算地址，还可能做 IOMMU、缓存维护、bounce 等。
- Streaming DMA 强调 CPU 和设备交替拥有 buffer，可以重复同步。
- `dma_wmb()/dma_rmb()` 建立发布/获取顺序，不是 cache flush。
- Doorbell 通知新任务，DMA 完成状态/fence 通知任务结果，MSI 是通知载体。三者不能相互替代。

## 参考

- Linux [Dynamic DMA mapping Guide](https://docs.kernel.org/core-api/dma-api-howto.html)
- Linux [DMA API](https://docs.kernel.org/core-api/dma-api.html)
- Linux [Memory barriers](https://docs.kernel.org/core-api/wrappers/memory-barriers.html)
- 内核源码典型位置：`include/asm-generic/barrier.h`、`arch/arm64/include/asm/barrier.h`、`arch/x86/include/asm/barrier.h`。
