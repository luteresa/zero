---
tags: [PCIe, MSI, IRQ, Linux]
---

# PCIe MSI：EP 如何通过硬件自动发送中断？

> 问题：EP 发送 MSI 可以由硬件自动触发，也可以由 EP 软件调用接口。硬件究竟怎样发送？以 DMA 完成为例。
> 前置：[[PCIe 建链分析]]
> 相关：[[PCIe-04-Posted Write可靠性分析]] · [[PCIe-03-DMA一致性分析]]

## 1. 先搞清楚 MSI 是什么

传统中断通过专门的电平或边沿信号通知 CPU。PCIe 的 MSI（Message Signaled Interrupt）不需要一条专门的中断线：**它本质上是一笔由 EP 发出的 PCIe Memory Write 请求。**

![MSI 信号路径](<03_Tech/PCIe/assets/PCIe-02-MSI硬件触发分析/ msi-path.svg>)

EP 写入主机配置好的 Message Address，写入的内容是 Message Data。主机中断控制器/中断重映射单元识别该消息，将它转换成发往 CPU 的中断。

注意两个不同的事情：

| 事情 | 谁做 |
|---|---|
| 分配中断、配置 MSI Address/Data、打开使能 | RC 侧操作系统和驱动 |
| 判断什么事件需要发中断 | EP 内部硬件逻辑或 EP 软件 |
| 将事件转换成 PCIe MWr TLP 并上线发送 | EP PCIe 控制器硬件 |
| 将 MSI 消息分发给 CPU | RC 侧中断硬件 |
| 执行中断处理函数 | RC 侧 CPU/Linux 驱动 |

所谓软件发送 MSI，也不是 CPU 手工拼串行比特；软件请求控制器发送，最后还是由硬件完成协议传输。

## 2. RC 如何为 EP 准备 MSI

PCIe 枚举时，RC 读取 EP Configuration Space，发现 MSI Capability 或 MSI-X Capability。如果驱动使用 MSI，Linux 会分配中断资源并写入设备对应的配置寄存器。

| MSI Capability 字段 | 用途 |
|---|---|
| MSI Enable | 允许设备发送 MSI |
| Multiple Message Capable | 设备最多支持多少个 MSI 向量 |
| Multiple Message Enable | 主机实际启用多少向量 |
| Message Address（32/64 bit） | EP 发 MSI 时使用的目标地址 |
| Message Data | EP 发 MSI 时写入的消息内容 |
| Mask/Pending（若支持） | 中断屏蔽、待处理状态 |

例如，在一个简化的 x86 系统中，未启用中断重映射时，主机可能配置：

```text
MSI Enable      = 1
Message Address = 0xFEE00000
Message Data    = 0x0045
```

这里的地址指向 APIC 消息地址区域，数据包含中断向量等信息；0x45 只是示意值，不是固定的 Linux IRQ 编号。真实地址、数据和目标 CPU 由主机内核、架构、IOMMU 中断重映射等决定，EP 不应自行硬编码。

RC 驱动常用接口（简化）：

```c
n = pci_alloc_irq_vectors(pdev, 1, 4, PCI_IRQ_MSI | PCI_IRQ_MSIX);
if (n < 0)
    return n;
irq = pci_irq_vector(pdev, 0);
ret = request_irq(irq, my_irq_handler, 0, "my_ep", priv);
/* 失败时回收向量；remove 时 free_irq、pci_free_irq_vectors */
```

MSI-X 与 MSI 的基本传输原理一样，也是 Memory Write，但每个向量的地址、数据及屏蔽通常位于 BAR 中的 MSI-X Table，不同于 MSI Capability 内的集中配置。

## 3. 硬件自动触发实例：DMA 完成

假设 Orin EP 或 FPGA EP 内有一个能够访问主机内存的 DMA Engine。它有如下示意寄存器：

| 寄存器 | 功能 |
|---|---|
| DMA_SRC | 源地址 |
| DMA_DST | 目的地址 |
| DMA_LEN | 传输长度 |
| DMA_IRQ_EN | 完成中断使能 |
| DMA_IRQ_VECTOR | 选择中断向量 |
| DMA_START | 启动 DMA |
| DMA_STATUS | Busy / Done / Error |

RC 驱动先配置 DMA，再启动任务。EP DMA Engine 由硬件状态机执行，计数器跟踪传输进度。传输达到设备定义的完成条件后，DMA 更新完成状态，并产生内部的 dma_done 信号。

![DMA 自动触发 MSI](<03_Tech/PCIe/assets/PCIe-02-MSI硬件触发分析/ dma-hardware.svg>)

这就是“自动”的含义：不需要 Orin 的 ARM CPU 在每笔 DMA 完成时执行一次发中断函数。

### 3.1 硬件内部逻辑（概念示意）

```verilog
// 仅为说明事件触发，不是完整可综合 MSI 发送模块
if (dma_done && irq_enable)
    msi_pending <= 1'b1;
if (msi_sent)
    msi_pending <= 1'b0;
```

实际设计还需要处理屏蔽、选择向量、请求握手、失败重试、多个事件竞争、复位和并发新事件。尤其不能将一个短脉冲直接当成必然成功的请求：控制器忙时要保留 pending，直到请求被接受/完成。

### 3.2 硬件自动发中断的时序

![DMA 完成到 MSI 的时序](<03_Tech/PCIe/assets/PCIe-02-MSI硬件触发分析/ msi-timing.svg>)

1. DMA 完成数据传输，并保证此前数据/完成记录符合设备定义的顺序。
2. DMA 产生完成事件，Interrupt Generator 检查使能、屏蔽和向量选择。
3. Interrupt Generator 向 PCIe IP 发出 MSI 请求。
4. IP 根据主机配置的 Address 和 Data 形成 Memory Write TLP。
5. 链路层加上相应的可靠性保护，PHY 把包发送出去。
6. RC 接收 MSI，向 CPU 注入中断。
7. Linux 中断处理函数读取/确认完成记录、回收描述符或唤醒上层任务。

控制器的 sent 信号具体含义由 IP 手册规定，一般不表示 Linux ISR 已经执行。

## 4. 以 FPGA PCIe IP 接口为例

AMD/Xilinx 某些 UltraScale 系列 PCIe IP 提供类似以下 MSI 接口（不同 IP 版本的名称/位宽不同，例如 PG156、PG343）：

| 信号 | 方向（相对于 PCIe IP） | 意义 |
|---|---|---|
| cfg_interrupt_msi_enable | 输出 | 主机是否使能 MSI |
| cfg_interrupt_msi_mmenable | 输出 | 每功能启用的消息数量 |
| cfg_interrupt_msi_int | 输入 | 请求对应 MSI 向量，通常为 one-hot |
| cfg_interrupt_msi_function_number | 输入 | 指定 PCIe Function（若接口提供） |
| cfg_interrupt_msi_sent | 输出 | IP 报告 MSI 请求已发送 |
| cfg_interrupt_msi_fail | 输出 | IP 报告发送失败 |

例如，DMA 使用 MSI 向量 2（从 0 开始），假设接口支持 32 个向量：

```verilog
cfg_interrupt_msi_int = 32'h0000_0004; // bit 2
```

这不是直接将 0x4 写到 APIC。如果向量已启用，PCIe IP 会按 MSI 向量规则结合主机写入的 Message Data 产生最终消息。必须遵守该 IP 的握手规则，不能假设请求一拉高就一定发成功。

![FPGA MSI 请求接口](<03_Tech/PCIe/assets/PCIe-02-MSI硬件触发分析/ fpga-msi.svg>)

## 5. PCIe 总线上实际上看到了什么？

上一例在 PCIe 协议分析仪上的含义大致如下：

![MSI Memory Write TLP](<03_Tech/PCIe/assets/PCIe-02-MSI硬件触发分析/ msi-tlp.svg>)

| 字段 | 示例 |
|---|---|
| TLP Type | Memory Write |
| Address | 0xFEE00000（示例） |
| Payload | 0x00000045（示例） |
| Length | 1 DW（4 字节） |
| Requester ID | EP 对应的 Bus/Device/Function |

MSI 不是名为 MSI 的单独 TLP 类型。它使用 Memory Write，属于 Posted 请求，不等待事务层 Completion。链路层仍提供可靠传输，详见 [[PCIe-04-Posted Write可靠性分析]]。

对于 x86，RC 侧可能由 APIC/MSI 路由硬件或中断重映射单元进一步解析；内核记录的 Linux IRQ 编号与 CPU 中断向量不一定相同。

## 6. 硬件触发与软件触发的区别

以 Linux PCI Endpoint Framework 为例，某个 EP Function 驱动主动通知 RC 时，可使用类似：

```c
/* 具体参数和支持能力依赖内核版本、EPC 驱动 */
pci_epc_raise_irq(epc, func_no, vfunc_no, PCI_IRQ_MSI, 1);
```

调用路径通常是 EP Function 驱动 → Endpoint Controller Framework → EPC 驱动 → 控制器寄存器/出站窗口 → MSI TLP。不一定每个控制器都提供独立 MSI 生成器，也不应假设该 API 的触发向量编号与某个 FPGA 接口完全一样。

| | 硬件触发 | 软件触发 |
|---|---|---|
| 触发源 | DMA/FIFO/硬件队列完成、错误事件 | EP CPU/固件判断后执行 API |
| 是否每次需要 EP CPU | 通常不需要 | 需要 |
| 最终 PCIe 传输 | 控制器生成 MWr | 控制器生成 MWr |
| 优点 | 低延迟，高吞吐 | 灵活，便于自定义协议 |

## 7. GPU、Orin EP 中的应用

GPU 有 SDMA、Compute、MMU、RAS 等硬件模块。它们可以产生任务完成、缺页、错误等事件。某些设计先写入 Interrupt Handler Ring，再按策略发送 MSI/MSI-X；驱动读取事件队列，识别具体来源。不需要每个事件都由 GPU 固件 CPU 逐次生成中断。

对于 X86 RC + Orin EP：

- 如果使用支持 DMA 自动中断/远端 MSI 的硬件路径，可以让 DMA 完成逻辑直接触发远端 MSI。
- 如果 Orin DMA 完成事件只会产生本地 GIC 中断，则需要 Orin EP 驱动处理本地中断，再由 EPC 接口触发远端 MSI，或者使用另一个硬件机制。
- 是否支持真正直接自动发远端 MSI 取决于 Orin 的具体 PCIe 控制器、DMA 模块、软件栈和配置，不能仅凭 SoC 名称确定。

**最终记忆：RC 配置 MSI，EP 的事件逻辑决定何时发，PCIe IP 硬件负责如何发，主机中断系统决定送给哪个 CPU，驱动处理业务。**

## 参考

- Linux [PCI MSI Driver Guide](https://docs.kernel.org/PCI/msi-howto.html)
- Linux [PCI Endpoint Framework](https://docs.kernel.org/PCI/endpoint/pci-endpoint.html)
- AMD/Xilinx PG156、PG343：以所用 PCIe IP 版本的 MSI 接口章节为准。
