---
tags: [PCIe, TLP, Posted-Write, ACK, AER]
---

# PCIe Posted Write 为什么不需要应答？如何保证正确完整性？

> 主问题：为什么 PCIe 写请求不用等待响应？万一数据传错、丢失或未完成怎么办？
> 主线[[PCIe 建链分析]]： · MSI：[[PCIe-02-MSI硬件触发分析]] · DMA 顺序：[[PCIe-03-DMA一致性分析]]
> 下文链路级 Sequence Number/LCRC/ACK/NAK 以 Gen1–Gen5 的 Non-Flit 模式为例。Gen6 及 FLIT 模式使用不同的链路层保护结构，基本的事务层区分仍成立。

## 1. 先区分两个完全不同的“应答”

| 名称 | 所在层 | 保证什么 |
|---|---|---|
| ACK/NAK | Data Link Layer | 当前一跳链路的包接收/重传状态 |
| Completion（Cpl） | Transaction Layer | 某个 Non-Posted 请求的事务响应 |
| Completion with Data（CplD） | Transaction Layer | 读请求的响应及数据 |
| 设备 DONE/Fence | 应用/设备内部协议 | 具体任务完成或状态达到约定条件 |

**Memory Write 不需要 Completion，不代表没有链路确认。**

![ACK 与 Completion 对比](<ack-vs-cpl.svg>)

标准 Posted Memory Write 请求无事务层 Completion。链路层 ACK/NAK 是硬件自动处理，CPU 驱动通常不参与。

## 2. 为什么 Memory Write 设计成 Posted？

| 请求类型 | 类别 | 是否期待 Completion |
|---|---|---|
| Memory Write (MWr) | Posted | 否 |
| Memory Read (MRd) | Non-Posted | 是，通常为 CplD |
| Configuration Read | Non-Posted | 是 |
| Configuration Write | Non-Posted | 是，通常无数据 |
| Message（如常见消息） | 通常 Posted | 通常否 |

以一个简单写操作为例：

```c
writel(0x12345678, bar + REG_OFFSET);
```

CPU 的写可能进入主机的 MMIO/PCIe 写入路径，随后 RC 形成 Memory Write TLP 并发出。CPU 不必等待 EP 返回一个事务层“寄存器已写好”的 Cpl。这允许连续的写请求流水化。

读则必须拿到数据，例如：

```c
val = readl(bar + STATUS_REG);
```

RC 发送 Memory Read，EP 返回 CplD（可能由目标/桥接逻辑产生），CPU 才能获得结果。

![Posted 写和读流水线](<pipeline.svg>)

假设一个写往返延迟是 1 µs，如果每次写必须串行等待应答，1 秒只能进行约 100 万次。Posted Write 避免这种逐笔等待，适合 DMA 大量写数据。这个例子是思想模型；Non-Posted 也可以通过多个 outstanding Tag 并行，实际带宽取决于链路、窗口、Credits、包长和设备实现。

## 3. 数据在链路上传输错误怎么办？

在传统 Non-Flit 模式下，发送端 Data Link Layer 给 TLP 加上 Sequence Number（12 bit）和 LCRC（32 bit）。发送端还把需要重传的 TLP 保留在 Replay Buffer 中，直到收到对应 ACK。

![传统链路层保护结构](<lcrc.svg>)

接收端会检查 LCRC 和序号。对连续正确接收的 TLP，可以累计确认。若收到错误 TLP 或出现序号异常，链路层按照协议丢弃并请求重传；发送端根据确认状态重发。

### 3.1 具体例子

假设发送端连续发出 TLP 100、101、102：

- 100 CRC 正确，接收端接受。
- 101 CRC 错误，被丢弃。
- 102 即使 CRC 正确，因为前面缺少 101，不能作为正常连续包交付。
- 接收端 NAK 表示最后正确连续接收到 100（图为概念时序）。
- 发送端从 Replay Buffer 重传未确认的 101、102。
- 接收端依序正确接收，累计 ACK 到 102，发送端释放已确认的 replay 项。

![NAK 与 Replay 时序](<replay.svg>)

ACK 可以累计，不一定每一个 TLP 都独立对应一个 ACK。如果 ACK 在链路中丢失，发送端可基于 Replay Timer 等机制进行重传。接收端利用序号识别已经成功接受的重复 TLP，防止同一跳因重放而重复交付事务。

这就是为什么 Posted Write 虽然没有事务层 Completion，仍不等于在物理链路上“发完不管”。

CRC 对错误检测能力很强，但不是数学上永久无错的承诺；链路故障、复位及无法恢复的错误仍可能造成业务失败。

## 4. 如何避免发送太快，把接收端缓冲区撑爆？

PCIe 使用 Credit-Based Flow Control（基于信用的流量控制）。

接收端先告诉发送端，我还有多少接收缓冲资源；发送端只有拥有足够 credit 才能发相应类型的包。接收端释放内部资源后，再更新 credit。

![基于 Credit 的流量控制](<credit.svg>)

| Credit 类型 | 含义 |
|---|---|
| PH | Posted Header |
| PD | Posted Data |
| NPH | Non-Posted Header |
| NPD | Non-Posted Data |
| CplH | Completion Header |
| CplD | Completion Data |

注意此处 CplD 是 credit 类别名，不是单指某个 CplD TLP。传统模式下数据 credit 通常以 16 字节为单位；实际受协商、VC 等规则约束。

ACK 与 Credit 是不同机制：

- ACK：之前的 TLP 在当前链路被可靠接受了。
- Credit：接收端还有没有空间接收新的 TLP。

ACK 到了不代表对应接收缓冲一定已经释放；Credit 有余量也不代表之前的包已被目标业务处理完。

## 5. 有 Switch 时，可靠性是逐跳还是端到端？

![逐跳 LCRC 与端到端保护](<switch.svg>)

RC → Switch → EP 形成两段独立 Link。对于传统模式：

- RC 到 Switch：各自使用本链路 Sequence Number/LCRC/ACK/Replay。
- Switch 到 EP：另有一套独立的链路层保护。
- Switch 上游发送 ACK，只表示 Switch 上游端口接受了包；不等于 EP 已完成。

可选的 ECRC（End-to-End CRC）则提供事务包端到端的错误检测能力，但是否启用取决于设备及配置。ECRC 检测错误时，不意味着会自动从原始发起端重发整条事务；按协议进行错误报告/处理。

## 6. ACK 到了，是否说明数据已经写到 DDR？

不一定。以 EP DMA 向 RC 写入主机内存为例，写数据可能经历以下阶段：

![从链路接收到业务完成](<write-stages.svg>)

| 阶段 | 意义 |
|---|---|
| 1. EP 生成 MWr | DMA 发起写入 |
| 2. MWr 在链路传输 | PHY/Data Link 发送 |
| 3. 接收端 ACK | 当前一跳正确接收 |
| 4. RC / Switch 内部处理 | 包可能仍在缓冲、路由或互连路径 |
| 5. 写到主机可见内存域 | 新数据成为 CPU/设备按一致性协议可访问的数据 |
| 6. 业务完成 | 所有数据完成并发布状态/fence，由软件确认 |

“可见内存域”不一定等于 DRAM 芯片中已经完成物理写入。CPU Cache、内存一致性、写缓冲、持久化要求还涉及各自规则。

如果 EP 的 BAR 连接的是控制寄存器，写数据到达 BAR 也不代表设备已经执行完命令，例如启动 DMA 只是让 DMA 开始运行。

## 7. CPU 如何确认 Posted MMIO Write 已经到达设备？

一个常见方法是，在写完后立即读取同一个设备上安全可读的寄存器（且满足 PCIe/平台顺序条件）：

```c
writel(value, bar + CONTROL_REG);
readl(bar + SAFE_STATUS_REG); /* flush posted write */
```

![MMIO Readback](<readback.svg>)

因为读请求是 Non-Posted，需要返回 Completion；在普通有序、同一适当设备路径条件下，读不能越过此前相关的 posted 写，因此返回的读结果可用来刷新之前的 posted 写路径。

注意：

- 选没有读清除、副作用的安全寄存器；可能是配置空间读（例如设备复位相关场景需遵循平台和驱动规则）。
- 不应把任意另一设备的读取当成刷新前一设备写的依据。
- Relaxed Ordering、不同 Traffic Class、Requester ID、路径、特殊 MMIO 属性等需要遵守实际排序规则。
- Readback 不自动验证写入值正确，也不证明设备任务做完；要判断设备内部是否完成，应检查 DONE、Completion Queue、Fence 等。

### 与 DMA 屏障的区别

| 方法 | 解决的问题 |
|---|---|
| dma_wmb() | DMA 共享内存发布顺序 |
| dma_sync_* | Streaming DMA 的缓存与所有权同步 |
| writel() | 有序 MMIO 通知 |
| writel() + 安全 readl() | 在满足规则时刷新 Posted MMIO Write |
| 设备 DONE/Fence | 确认业务完成 |

## 8. EP 连续写数据，然后发送 MSI，会不会 MSI 先到？

这是 DMA 写数据最关键的实际问题。

例如 Orin EP 通过 DMA 向 x86 RC 内存写结果，然后写完成状态，并发送 MSI。

![数据、Fence、MSI 的正常顺序](<data-fence-msi.svg>)

正常有序传输条件下，MSI 的 Memory Write 不应越过此前需要在它之前可见的数据写入；PCIe 与系统互连的排序规则提供基础。但前提是设备内部先完成提交数据，再发完成记录和 MSI，并遵守适用的排序条件。

尤其要核对：

- 同一个 Requester、适用顺序域及 Traffic Class。
- Relaxed Ordering、ID-Based Ordering 等属性没有打破需要的顺序。
- 如果数据 DMA 与 MSI 来自不同内部 Engine，控制器必须提供正确的跨模块同步。
- 主机完成处理中仍应使用正确的 DMA 内存屏障和 cache 同步。

示例（示意，descriptor 来自 coherent DMA，payload 是 Streaming DMA）：

```c
irqreturn_t my_irq_handler(int irq, void *data)
{
    struct my_dev *d = data;

    if (!READ_ONCE(d->desc->done))
        return IRQ_NONE;

    dma_rmb();
    /* 设备必须已停止访问这个 payload */
    dma_sync_single_for_cpu(d->dev, d->dma,
                            d->size, DMA_FROM_DEVICE);
    consume_result(d->buf, d->size);

    /* 设备重新使用前才进行交接 */
    dma_sync_single_for_device(d->dev, d->dma,
                               d->size, DMA_FROM_DEVICE);
    /* 按设备协议回收/重新发布 descriptor */
    return IRQ_HANDLED;
}
```

MSI 到来并不意味着所有 buffer 必然已同步给 CPU；具体还是要依据设备的完成语义和 DMA API 规则。

## 9. 如果真的发生无法恢复的错误怎么办？

PCIe 有 AER（Advanced Error Reporting）等错误报告机制：

| 级别 | 示例和含义 |
|---|---|
| Correctable | Receiver Error、Bad TLP、Bad DLLP 等；可由链路等机制恢复 |
| Uncorrectable Non-Fatal | 某些事务无法成功，但链路/其他功能仍可能继续运行 |
| Uncorrectable Fatal | 严重错误可能需要链路或设备恢复 |
| Completion Timeout | Non-Posted 请求未按时收到响应 |
| Unsupported Request / Completer Abort | 请求不支持或目标无法完成等错误（依事务而定） |

具体严重度由能力和配置决定。Posted Write 没有事务层 Completion，遇到问题可能通过错误消息、AER 日志、设备状态或上层超时检测，而不是收到该写请求的 Cpl。链路中断甚至可能无法可靠送回错误信息。因此关键业务协议应有完成队列、序号、校验、超时恢复等，而不是只依赖“CPU 写寄存器成功返回”。

Linux 常用排查：

```bash
lspci -vv -s <BDF>
dmesg | grep -Ei 'pcie|aer|corrected|uncorrected|fatal|timeout'
```

重点查看 LnkSta、DevSta、AER 状态；设备自身还有 DMA error/status 等寄存器。能否从系统读到 AER 取决于平台是否交由 OS 管理等条件。

Gen6 FLIT 模式使用 FLIT 级的 CRC、FEC、重传等保护机制，不能直接套用传统 Non-Flit 每 TLP LCRC 的包封装描述。

## 10. 最终记忆

| 要保证的事情 | 机制 |
|---|---|
| 数据传输过程中发现错误 | LCRC / FLIT CRC、序号等 |
| 当前链路错误重传 | ACK/NAK/Replay 等 |
| 接收缓存不溢出 | Credit Flow Control |
| 可选端到端错误检测 | ECRC（适用时） |
| 软件按正确顺序访问共享内存 | 内存屏障 / DMA API |
| 刷新之前的 posted MMIO 写 | 合适的 Readback |
| 保证业务处理完毕 | 设备完成记录、Fence、状态、MSI + 驱动处理 |
| 严重错误定位与恢复 | AER、上层超时及恢复协议 |

**Posted Write 不等待事务层 Completion，是性能设计；可靠性来自链路级机制；业务正确性还需要设备协议、顺序和软件共同保证。**

## 参考

- PCI Express Base Specification：Transaction、Data Link、Flow Control、Ordering 和 Error Reporting 章节。
- Linux [Device I/O access](https://docs.kernel.org/driver-api/device-io.html)
- Linux [PCI Error Recovery](https://docs.kernel.org/PCI/pci-error-recovery.html)
- Linux [PCIe AER](https://docs.kernel.org/PCI/pcieaer-howto.html)
