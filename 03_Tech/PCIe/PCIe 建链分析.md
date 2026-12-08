# PCIe 从上电到正常通信：硬件、时序、协议及 Linux 驱动全流程解析

本文以 **X86 + Linux 作为 RC（Root Complex），NVIDIA Orin 作为 EP（Endpoint）** 为实际案例，从最基础的物理管脚开始，一直讲到双方如何建立 Link、完成设备枚举、配置地址空间，以及最终通过 MMIO、DMA、中断实现数据通信。

为了便于理解，主要以传统 PCIe Gen1～Gen5、直连、Common Clock 架构为例。不引入复杂的 Switch、多主机、虚拟化等场景，但会保留正常通信所必需的知识。

---

## 一、首先建立 PCIe 的整体概念

### 1.1 PCIe 系统的硬件架构

![X86 RC + Orin EP 硬件架构](<architecture.svg>)

PCIe 是一种高速、串行、点对点、全双工的通信总线。

对于这个系统：

| 名称 | 对应实例 | 主要职责 |
|---|---|---|
| RC | X86 Root Complex | 管理 PCIe 总线体系、连接 CPU 和设备 |
| RP | X86 Root Port | RC 对外连接 EP 的具体端口 |
| EP | NVIDIA Orin | 向主机提供 PCIe 设备功能 |
| PHY | 双方物理层模块 | 实现高速电信号收发 |
| Controller | PCIe 控制器 | 实现 PCIe 协议处理 |
| Link | 双方物理连接 | 承载 PCIe 数据包 |
| Lane | 单条双向传输通道 | 承载高速串行信号 |

特别注意：**RC 和 EP 是 PCIe 控制器的角色，不是 CPU 的类型。**

Orin 本身是一台完整的 ARM 计算机，既有 CPU，也有 DDR 和操作系统。它的部分 PCIe 控制器既可以配置为 RC，也可以配置为 EP。

RC 并不意味着只能发送数据，EP 也不意味着只能接收数据。完成必要配置后，双方都可以主动发起 PCIe 数据传输。

### 1.2 从上电到通信的完整流程

先记住这张总流程图，后面的所有内容都围绕它展开。

![从上电到通信的完整流程|287](<boot-flow.svg>)

这个过程可以归纳成三个阶段：

| 阶段 | 解决的问题 |
|---|---|
| Link 建立 | 两个 PCIe 控制器能不能互相传输数据包？ |
| 设备枚举 | 主机是否认识这个设备，是否分配了资源？ |
| 业务通信 | 双方的软件能否利用 PCIe 完成实际业务？ |

**Link Up ≠ 枚举成功 ≠ 驱动正常 ≠ 业务通信成功。**

这四个状态必须严格区分。后续分析 PCIe 故障时，这也是最重要的分层思想。

---

## 二、PCIe 有哪些管脚？分别有什么作用？

### 2.1 PCIe 接口的物理形态
![PCIe 插槽形态与核心信号示意](<slots.svg>)

无论 PCIe 使用标准插槽、板对板连接器，还是 SoC 芯片之间直接走 PCB 线路，核心信号基本是相通的。

管脚可以划分为五大类：

- 电源信号
- 高速数据传输信号
- 参考时钟信号
- 复位信号
- 辅助及管理信号

### 2.2 管脚功能总表

| 分类 | 管脚名称 | 方向 | 功能 |
|---|---|---|---|
| 电源 | 12V | Host → Card | 板卡主电源 |
| 电源 | 3.3V | Host → Card | 板卡电源 |
| 电源 | 3.3Vaux | Host → Card | 可选辅助供电 |
| 地 | GND | 公共 | 电气参考地、信号回流 |
| 数据 | TXP / TXN | 双方各自输出 | 高速差分发送 |
| 数据 | RXP / RXN | 双方各自输入 | 高速差分接收 |
| 时钟 | REFCLK+ / - | 通常 Host → EP | 100MHz 参考时钟 |
| 复位 | PERST# | 通常 Host → EP | PCIe 基础复位 |
| 时钟管理 | CLKREQ# | 通常 EP 发起 | 请求参考时钟 |
| 唤醒 | WAKE# | 通常 EP → Host | 请求系统唤醒 |
| 在位检测 | PRSNT1# / PRSNT2# | 插槽检测 | 判断板卡是否插入 |
| 管理 | SMBCLK / SMBDAT | 双向管理总线 | 板卡带外管理 |
| 测试 | JTAG | 依实现而定 | 芯片测试与调试 |

这里使用标准 PCIe CEM 插卡接口作为参考。Orin 自定义载板可能使用独立电源、GPIO 复位和不同的连接器，不一定包含以上全部管脚。

信号名称末尾的 `#` 表示低电平有效，例如：

`PERST# = 0` 表示复位有效，`PERST# = 1` 表示解除复位。

### 2.3 TX / RX：高速数据传输管脚

PCIe 最核心的管脚就是 TX 和 RX。

![一条 PCIe Lane 的物理连接](<lane.svg>)

一条 Lane 包含：

- 一组 TX 差分对：TX+、TX-。
- 一组 RX 差分对：RX+、RX-。

因此，一条 Lane 有四根高速信号线，可以同时发送和接收数据。

![Lane 数量与高速信号线数量](<lane-count.svg>)

PCIe x4 表示有 4 条 Lane，而 PCIe Gen4 表示第四代传输速率。这两个概念没有直接关系。

### 2.4 PCIe 速率和带宽

![PCIe x4 不同代际的理论单向带宽](<bandwidth.svg>)

已扣除线路编码开销，尚未扣除 TLP、DLLP 等协议开销。
 以 Gen3 ×4 为例，8 GT/s 怎么算出 3.94 GB/s？
1. **看一条 Lane。** `8 GT/s` 表示每秒 **80 亿次传输**。图中的 Gen1～Gen5 都采用 NRZ 信号，每次传输承载 1 个线路比特，所以 Gen3 一条 Lane 在一个方向上的原始比特率为 **8 Gb/s**。小写 `b` 表示 bit，大写 `B` 表示 Byte，**1 Byte = 8 bit**。[PCI-SIG](https://pcisig.com/how-does-pcie-30-8gts-double-pcie-20-5gts-bit-rate?utm_source=chatgpt.com)
2. **扣除编码开销。** Gen3 采用 `128b/130b` 编码。线路上每传 130 bit，其中 2 bit 是同步头，剩下 128 bit 是块内容。所以每条 Lane 的理论带宽为 `8 × 128/130 ÷ 8 ≈ 0.985 GB/s`。[PCI-SIG](https://pcisig.com/how-does-pcie-30-8gts-double-pcie-20-5gts-bit-rate?utm_source=chatgpt.com)
3. **乘以 Lane 数。** `×4` 表示 4 条 Lane 并行工作，合起来就是 `0.985 × 4 ≈ 3.94 GB/s`。这也解释了为什么从 Gen2 到 Gen3，左列只从 5 增加到 8，右列却几乎翻倍：**传输速率提高了，编码效率也从 80% 提高到了约 98.46%。**

例如 X86 支持 Gen5 x16，而 Orin 支持 Gen4 x8，在双方正确连接并且信号质量满足要求时，最终可以协商为 Gen4 x8，也可能因为硬件设计或信号质量原因降速、降宽。

这项协商主要由双方 PCIe 控制器硬件完成。

### 2.5 REFCLK：参考时钟

REFCLK 通常为 100MHz 差分参考时钟，主要用于 PCIe PHY 内部 PLL 等时钟电路。

![Common Clock：RC 和 EP 使用同源参考时钟](<refclk.svg>)

这里需要区分：

| 时钟类型 | 作用 |
|---|---|
| REFCLK | 为 PHY 提供参考时钟 |
| PHY PLL | 产生内部高速工作时钟 |
| CDR | 从接收到的高速串行信号中恢复时钟 |
| CPU Clock | CPU 自身工作时钟，与 PCIe REFCLK 不是一回事 |

为什么参考时钟只有 100MHz，而 PCIe Gen4 却能达到 16GT/s？

因为 PHY 内部通过 PLL 和高速 SerDes 实现高速串行传输。

PCIe 也支持独立参考时钟架构，如 SRNS、SRIS。但双方必须支持并正确配置对应时钟模式，并不是给两边随便接一个 100MHz 时钟就可以通信。

### 2.6 PERST#：PCIe 复位信号

这是 PCIe 上电时序中最重要的控制信号之一。

![PERST# 的有效与解除状态](<perst.svg>)

通常由 Host 主板上的电源管理电路、CPLD、GPIO 或平台控制逻辑控制。

对于 Orin EP，需要特别注意：

**PERST# 通常复位的是 PCIe 功能，并不等同于复位整个 Orin SoC 或重启 Orin Linux。**

但它具体影响哪些硬件模块，要看 Orin 控制器、载板和复位电路的设计。

### 2.7 其他辅助信号

- 🕒 **CLKREQ# — 请求时钟**：用于 PCIe 时钟电源管理。例如 EP 从低功耗状态恢复时，请求重新提供参考时钟。
- 🔔 **WAKE# — 唤醒主机**：例如 PCIe 网卡在主机低功耗状态下，检测到需要唤醒系统的事件。
- 🔌 **PRSNT# — 板卡在位检测**：用于标准插槽检测卡是否插入。它不代表 Link Up，也不代表 EP 初始化完成。
- ⚙️ **SMBus — 带外管理**：可以用于读取板卡信息、温度、电源状态等。它独立于 PCIe 高速数据链路。

还有一个容易产生误解的地方：PCIe 没有专门用于正常 MSI/MSI-X 中断的物理管脚，也没有像传统并行总线那样独立的地址线、读写控制线。

这些信息都被封装为数据包，通过 TX/RX 传输。

---

## 三、PCIe 开机上电时序

### 3.1 标准上电时序

以标准 PCIe CEM 插卡、Common Clock 场景为例，最重要的是两个时间约束：

![上电时序两个核心约束|315](<timing-requirements.svg>)

这两个数值针对标准 CEM 上电要求，不应直接套用到所有 M.2、嵌入式连接器和自定义 SoC 板级设计。

![PCIe 上电时序图](<power-on.svg>)

*T4 只是链路训练成功的示意时刻，并不是固定延时。*

| 时刻 | 发生的事情 | 执行者 |
|---|---|---|
| T0 | 系统开始上电，PERST# 保持有效 | 板级硬件 |
| T1 | 电源达到规定工作范围 | PMIC、电源电路 |
| T2 | REFCLK 稳定 | 时钟电路 |
| T3 | 满足时序后解除 PERST# | 硬件或固件控制 |
| T3 之后 | PCIe 控制器开始或继续初始化、训练 | 软硬件 |
| T4 | 物理链路进入 L0 | PCIe 硬件 |

### 3.2 为什么不能电源一起来就解除复位？

因为此时可能存在如下问题：

| 未准备好的模块 | 可能导致的结果 |
|---|---|
| 电源未稳定 | PCIe PHY 工作异常 |
| REFCLK 未稳定 | PLL 无法正常锁定 |
| PHY 未初始化 | 无法检测对端 |
| Controller 未初始化 | 无法正确处理训练序列 |
| RC/EP 角色错误 | 无法正常建立 RC-EP 链路 |
| EP Function 未准备完成 | Link 可能已建立，但主机无法正常枚举 |

因此，上电时序实际上是在给电源、时钟以及硬件初始化提供必要条件。

但是，**100ms 只是标准电气时序的最低要求，不代表任何 EP 都能在 100ms 内准备就绪。**

这正是 X86 + Orin 这种双 SoC 系统与普通 PCIe 网卡、SSD 不同的地方。

普通 PCIe 设备可能在很短时间内通过硬件或固件完成初始化，而 Orin 可能需要经过 BootROM、Bootloader、Linux Kernel 和 EP Controller Driver 初始化后，才真正具备 EP 功能。

### 3.3 X86 RC 与 Orin EP 的理想启动时序

![X86 RC 与 Orin EP 的理想启动时序](<orin-start.svg>)

*EP Ready 是逻辑上的准备状态，不是 PCIe 标准定义的物理管脚。*

对于独立供电的 Orin 开发板，最容易验证的启动顺序是：

1. Orin 上电。
2. Orin 启动 Linux。
3. 配置 PCIe Controller 为 EP。
4. 初始化 EP Function、BAR、Device ID 等。
5. 启用 EP Link。
6. X86 上电，提供所需 REFCLK、PERST# 时序。
7. 双方进行 Link Training。
8. X86 BIOS/Linux 枚举设备。

[NVIDIA 官方 Jetson Linux R36.5 的 EP 测试流程](https://docs.nvidia.com/jetson/archives/r36.5/DeveloperGuide/SD/Communications/PcieEndpointMode.html) 也采用先启动 EP、配置 Endpoint Function，再启动 Root Port 系统的方式。

工程上也可以双方同时上电，通过 CPLD、MCU、GPIO 或平台固件协调启动，但必须保证控制器角色、时钟、复位以及设备就绪条件正确。

---

## 四、PCIe Controller 内部到底有什么？

理解控制器内部结构，才能真正搞清楚硬件和软件的分工。

PCIe 协议主要分为三层。

![PCIe 三层协议结构|640](<layers.svg>)

*虚线表示同层协议逻辑关系，实际数据最终都经过物理层发送。*

| 层级 | 主要职责 | 典型内容 |
|---|---|---|
| Transaction Layer | 定义要做什么 | Memory Read、Memory Write、Configuration Read |
| Data Link Layer | 保证相邻设备之间可靠传输 | CRC、ACK、NAK、Replay、Flow Control |
| Physical Layer | 将数据变成高速电信号 | LTSSM、SerDes、编码、Lane、时钟恢复 |

可以类比成快递系统：

- **事务层**：决定寄什么东西、寄给谁。
- **数据链路层**：检查快递是否正确送达、丢失是否重发。
- **物理层**：实际负责运输的道路和车辆。

这三层协议的大部分工作都由 PCIe Controller 和 PHY 硬件自动完成。

Linux 驱动不会逐个比特发送数据，也不会自己构造 TS1、TS2，更不会在每次传输时手动计算链路 CRC。

---

## 五、Link Training：RC 和 EP 如何建立物理连接？

这是从上电到 PCIe 通信过程中最核心的硬件阶段。

### 5.1 Link Training 要解决什么问题？

刚刚解除复位时，RC 和 EP 并不知道对端链路的实际状态，因此需要确定：

| 协商事项 | 目的 |
|---|---|
| Receiver Detection | 对端接收器是否存在 |
| Bit/Symbol Lock | 能否正确识别对端发送的数据 |
| Polarity | 差分信号极性是否需要纠正 |
| Lane Number | 每条 Lane 的编号 |
| Link Width | 最终使用 x1、x4、x8 还是 x16 |
| Link Speed | 最终使用 Gen1、Gen2、Gen3 等哪种速率 |
| Equalization | 高速信号质量能否满足要求 |

所有这些过程由一个硬件状态机控制：

**LTSSM：Link Training and Status State Machine。**

即链路训练和状态管理状态机。

### 5.2 LTSSM 核心状态机

![LTSSM 核心状态机](<ltssm.svg>)

*简化的正常训练路径。完整 LTSSM 还包含 Disabled、Hot Reset、Loopback、L0s、L1、L2 等状态。*

正常情况下，初始链路训练从 Gen1 的 2.5GT/s 开始，随后根据双方能力和平台配置进入更高速率。

下面逐步拆解。

### 5.3 Detect：检测对端是否存在

![Receiver Detection](<detect.svg>)

主要包含两个子状态：

| 子状态 | 功能 |
|---|---|
| Detect.Quiet | 等待并保持电气空闲 |
| Detect.Active | 执行接收器检测 |

发送端 PHY 通过检测线路的电气响应，判断对端是否存在有效的接收端终端。

RC 和 EP 双方都需要执行接收器检测。

这个阶段：

- 不传输业务数据。
- 不读取 Vendor ID。
- 不需要主机设备驱动。
- 不需要访问 BAR。
- 不依赖 Linux PCI 枚举。

如果 Orin 没有配置好 PHY、仍处于复位或者 RX 终端没有正确启用，RC 就可能持续停留在 Detect 阶段。

**执行者：PCIe PHY 硬件。**

### 5.4 Polling：双方开始交换训练序列

检测到对端后，双方开始发送特殊训练序列，即 TS1 和 TS2。

TS = Training Sequence。

![TS1 和 TS2 交换](<polling.svg>)

TS1 和 TS2 是物理层定义的 Ordered Set（有序集），不是普通的业务 TLP。

它们携带训练过程中需要的信息：

| 字段 | 作用 |
|---|---|
| Link Number | Link 编号 |
| Lane Number | Lane 编号 |
| N_FTS | 与快速训练序列相关的参数 |
| Data Rate Identifier | 支持的数据速率信息 |
| Training Control | 训练、复位等控制信息 |
| 特定同步符号 | 用于识别训练序列 |

初始 Polling 阶段，Link Number 和 Lane Number 等字段尚未完成分配，可以使用 PAD 等规定值。

通俗地理解双方正在进行下面这种硬件级对话：

RC：“我正在发送规定格式的训练数据，你能正确识别吗？”

EP：“我也在发送训练数据，正在同步你的信号。”

RC 与 EP 在满足规定的接收和发送条件后，继续进入下一阶段。

Polling 主要完成：

- CDR 时钟恢复。
- 比特和符号同步。
- 必要的极性纠正。
- 确认双方具备可靠交换训练序列的能力。

**执行者：PCIe Controller 的 LTSSM 和 PHY 硬件。**

### 5.5 Configuration：协商 Lane 和 Link Width

假设物理上连接了 8 条 Lane。

![Lane 宽度协商示例](<width.svg>)

*假设 Lane 0～3 正常、其他 Lane 无法使用，且双方支持对应降宽模式，则可能建立 x4 Link。*

Configuration 阶段主要完成：

| 子状态 | 作用 |
|---|---|
| Linkwidth.Start | 开始确定 Link 宽度 |
| Linkwidth.Accept | 接受有效 Lane 组合 |
| Lanenum.Wait | 交换 Lane 编号信息 |
| Lanenum.Accept | 确认 Lane 编号 |
| Complete | 完成链路参数确认 |
| Idle | 准备进入 L0 |

此时，双方已经确定了哪些 Lane 组成同一个 Link，并完成必要的多 Lane 对齐。

需要注意的是，硬件支持降宽并不意味着任意一条 Lane 都可以坏，也不保证任意连接组合都能训练成功。

**执行者：PCIe Controller 硬件。**

这里的 Configuration 和后面 Linux 访问的 PCI Configuration Space 是两个完全不同的概念。

### 5.6 Recovery：提升速率和高速均衡

为什么不直接使用 Gen4 的 16GT/s 建立链路？

因为越高的速率，对 PCB 走线、连接器、信号质量和均衡参数的要求越高。首先以基础速率建立连接，有利于双方完成初始同步和参数协商。

![速率切换与高速均衡](<recovery.svg>)

*高速信号均衡原理示意，非实际示波器测量眼图。速率升级路径也可能包含多个中间阶段。*

Recovery 状态可能用于完成：

- Link Speed 切换。
- 接收端重新同步。
- Gen3 及以上速率的 Equalization。
- 链路错误后的恢复或重新训练。

对于 Gen3～Gen5，高速均衡涉及发送端去加重、预设参数和接收端均衡等，使接收端能够正确识别高速数据。

如果目标速率训练不成功，硬件可能重新训练或降至较低速率。

软件可以配置目标速率、部分 PHY 参数，也可以请求 Retrain Link，但真正执行 Recovery 和均衡过程的是硬件。

### 5.7 L0：物理链路建立成功

L0 表示 PCIe 物理链路处于正常活动状态。

但这里仍然不能直接认为完整 PCIe 通信已准备完成，还需要数据链路层初始化。

---

## 六、Data Link 初始化：让 PCIe 数据包可以可靠传输

### 6.1 Flow Control 流控初始化

假设 RC 的发送能力很强，但 EP 内部的接收 Buffer 只有有限容量。

如果 RC 不停发送数据，就可能造成 EP 接收 Buffer 溢出。

PCIe 使用 Credit（信用额度）机制解决这个问题。

![PCIe Credit 流控](<flow-control.svg>)

简化模型：假设 EP 有 8 个接收单元，RC 每发送一个单元就消耗一个 Credit，额度耗尽时必须等待 EP 消费数据、释放 Buffer。实际 PCIe 按不同事务类别、Header 和 Data 分别管理 Credit。

PCIe 链路双方通过 InitFC 等 DLLP 初始化流控信息，并通过 UpdateFC 更新可用额度。

数据链路层完成必要的初始化后，进入 DL_Active 状态，此时才具备正常传输事务层数据包的条件。

### 6.2 ACK、NAK 与 Replay

![ACK、NAK 与 Replay](<ack-replay.svg>)

在本文讨论的非 FLIT 模式下，发送端给 TLP 添加 Sequence Number、LCRC，并将尚未确认的数据包保存在 Replay Buffer 中。

接收端检查数据包的完整性，如果正确则进行 ACK 确认，检测到特定错误则通过 NAK 等机制触发重传。

实际 ACK 可以累计确认多个 TLP，并不一定每个 TLP 对应一个 ACK。

这些工作全部由数据链路层硬件完成。

至此，PCIe 的物理通道和可靠传输机制已经建立。

> [!success] 链路就绪
> ✅ **Physical Layer：L0**
>
> ✅ **Data Link Layer：DL_Active**
>
> ➡️ 接下来 Host 软件可以正常进行设备枚举。

这里还有一个非常重要的区别：**链路层 ACK 仅表示数据包在相邻链路上的可靠接收，不代表 DMA 已经完成，也不代表对方软件已经处理完业务数据。**

---

## 七、PCIe Enumeration：X86 如何识别 Orin EP？

前面讲的 Link Training 主要由硬件完成。

从 Enumeration 开始，BIOS、UEFI 和 Linux PCI Core 等软件开始发挥主要作用。

### 7.1 什么是 PCIe 枚举？

假设 X86 有多个 PCIe 设备，CPU 必须知道：

- 系统中有哪些 PCIe 设备？
- 每个设备是什么型号？
- 每个设备需要多少地址空间？
- 每个设备应该使用哪个驱动？
- 如何访问设备寄存器和内存？

PCIe Enumeration 就是发现设备、建立拓扑、识别功能以及配置资源的过程。

![PCIe 拓扑及 BDF 编号](<topology.svg>)

Linux 中使用：

```bash
lspci -D
lspci -t
```

就可以看到相应设备和拓扑。

### 7.2 BDF 是什么？

例如：

![BDF 示例](<bdf.svg>)

| 字段 | 位数 | 数量 |
|---|---:|---:|
| Bus | 8 bit | 256 |
| Device | 5 bit | 32 |
| Function | 3 bit | 8 |

以上是传统 BDF 编址方式，不考虑 ARI 扩展。

BDF 相当于一个 PCIe Function 的身份地址。

其中 Bus 编号由 Host 枚举软件配置，Device、Function 的呈现则与 PCIe 拓扑和设备硬件实现有关，并不是 Host 可以任意给设备分配三个数字。
```shell
xilect@xilect-SBCMTLER100:~$ lspci -D
0000:00:00.0 Host bridge: Intel Corporation Device 7d01 (rev 04)
...
0000:00:1c.0 PCI bridge: Intel Corporation Device 7e38 (rev 20)
0000:00:1c.4 PCI bridge: Intel Corporation Device 7e3c (rev 20)
0000:00:1c.5 PCI bridge: Intel Corporation Device 7e3d (rev 20)
0000:00:1f.0 ISA bridge: Intel Corporation Device 7e02 (rev 20)
0000:00:1f.3 Audio device: Intel Corporation Meteor Lake-P HD Audio Controller (rev 20)
0000:00:1f.4 SMBus: Intel Corporation Meteor Lake-P SMBus Controller (rev 20)
0000:00:1f.5 Serial bus controller: Intel Corporation Meteor Lake-P SPI Controller (rev 20)
0000:01:00.0 Non-Volatile memory controller: Device 1f99:1202 (rev 01)
0000:02:00.0 RAM memory: NVIDIA Corporation Device 229a
0000:03:00.0 Ethernet controller: Intel Corporation Ethernet Controller I226-V (rev 04)
0000:04:00.0 Ethernet controller: Intel Corporation Ethernet Controller I226-V (rev 04)
xilect@xilect-SBCMTLER100:~$ lspci -t
-[0000:00]-+-00.0
           +-02.0
           +-06.0-[01]----00.0
           +-1c.0-[02]----00.0
           +-1c.4-[03]----00.0
           +-1c.5-[04]----00.0
           +-1f.0
           +-1f.3
           +-1f.4
           \-1f.5
```
使用 `lspci -D` 查看设备的完整地址 `Domain:Bus:Device.Function`，用 `lspci -t` 查看设备与上游桥的连接关系。以本机的 `1c.0-[02]----00.0` 为例，从左到右读：根总线 `00` 上的桥 `0000:00:1c.0` 连接下游总线 `02`，该总线上的 `00.0` 就是 NVIDIA 设备 `0000:02:00.0`。其中 `0000` 是主机平台定义的 PCI Domain，`02` 是 Host 为桥下游配置的 Bus 号，`00` 是 EP 在该总线上的 Device 号，`.0` 是 EP 暴露的 Function 0。不同总线可以各有一个 `00.0`，因此要结合 Bus 号识别设备。同一插槽在拓扑和固件配置不变时，BDF 通常稳定。可用 `readlink -f /sys/bus/pci/devices/0000:02:00.0` 核对从根总线经上游桥到 EP 的完整路径。
### 7.3 Configuration Space：设备的身份证

每个 PCIe Function 都有独立的 Configuration Space，最大为 4KB。

![Type 0 Endpoint Configuration Space](<config-space.svg>)

*结构简图，部分字段省略。0x08 实际为 24-bit Class Code + 8-bit Revision ID。*

关键字段：

| 字段 | 作用 |
|---|---|
| Vendor ID | 厂商 ID，例如 NVIDIA 是 0x10de |
| Device ID | 具体设备型号或功能 ID |
| Class Code | 网卡、GPU、存储控制器等设备类型 |
| Command | 控制 Memory Space、Bus Master 等功能 |
| BAR | 描述设备需要映射的地址空间 |
| Capabilities | 描述 PCIe、MSI、MSI-X、电源管理等能力 |
| Extended Capabilities | 描述 AER、ATS、PASID 等扩展能力 |

对于 Orin EP，这些字段有相当一部分需要 EP Controller Driver 和 EP Function Driver 在主机枚举前完成设置。

### 7.4 Host 如何读取 EP Configuration Space？

以读取 Vendor ID 为例。

![读取 Vendor ID 的通信时序](<config-read.svg>)

这个过程的软硬件分工是：

| 操作 | 执行者 |
|---|---|
| 决定读取哪个 BDF、哪个寄存器 | BIOS / Linux |
| 发起配置空间访问 | CPU |
| 生成 Configuration Read TLP | RC 硬件 |
| 接收 TLP 并访问 EP 配置空间 | EP Controller |
| 生成 Completion with Data | EP Controller |
| 将结果返回 CPU | RC 硬件 |

在现代 X86 平台，配置空间通常通过 ECAM/MMCONFIG 等机制访问，具体也可能使用平台支持的其他配置访问方式。

注意，通常不需要 Orin ARM CPU 参与每一次 Configuration Read。EP Controller 已经拥有相应的配置空间寄存器，可以自动响应。

主机如果读到有效 Vendor ID，就能识别该 Function 的存在。如果读到 `0xffff`，通常表示当前访问没有发现有效设备，可能是设备不存在，也可能是链路、复位或者设备就绪出现问题。

### 7.5 BAR：Host 如何访问 EP 内部资源？

这是 PCIe 正常通信最重要的知识点之一。

BAR = Base Address Register。

它用于向 Host 描述 Endpoint 的可映射地址资源。

例如 Orin 希望暴露：

| BAR | 大小（假设） | 用途 |
|---|---:|---|
| BAR0 | 64KB | 控制寄存器 |
| BAR2 | 16MB | Orin DDR 共享内存 |

Host 枚举过程中可以通过标准 BAR 探测方式（例如写全 1 再读取掩码），确定所需地址空间的大小和类型。

随后从可用的 PCIe MMIO 地址空间中分配资源，并将地址写回 BAR。

举例：

![BAR 地址映射示意图](<bar.svg>)

*所有地址均为教学示例，假设 X86 CPU MMIO 与 PCIe Bus Address 在此处一致。*

此时，X86 访问：

```text
0xD000_1000
```

通过 RC 转换成 PCIe Memory Read/Write TLP。

Orin EP Controller 根据 BAR 匹配和 Inbound 地址转换配置，把它映射到：

```text
0x9000_1000
```

从而访问 Orin 内部 DDR。

**BAR 并不是 DDR 内存本身，而是对外暴露的地址窗口。**

Host 分配 BAR 资源，也不意味着 Host 分配了同样大小的系统 DDR 给设备。

### 7.6 Inbound 和 Outbound 是什么？

这是 Orin、ARM SoC、GPU 等 PCIe 控制器驱动中经常出现的概念。

![Inbound 和 Outbound 地址转换](<atu.svg>)

| 类型 | 方向（以 EP 为视角） | 作用 |
|---|---|---|
| Inbound | PCIe → Orin 内部总线 | Host 访问 Orin BAR 对应资源 |
| Outbound | Orin 内部总线 → PCIe | Orin 主动访问 Host 地址空间 |

许多 DesignWare PCIe Controller 使用 iATU（Internal Address Translation Unit）完成这类地址转换。

其他控制器可能使用不同名称，但基本原理相似。

[Linux PCI Endpoint Framework](https://docs.kernel.org/PCI/endpoint/pci-endpoint.html) 提供 `pci_epc_set_bar()`、`pci_epc_map_addr()` 等接口，帮助 EP Function Driver 配置相关资源。

---

## 八、Linux Driver：设备如何真正进入可使用状态？

### 8.1 RC 端和 EP 端分别有哪些驱动？

![RC 与 EP 的驱动软件栈](<driver-stack.svg>)

*软件层次示意，不代表每一次数据访问都需要经过所有软件层。*

Orin EP 端存在两个非常重要的驱动概念。

| 驱动              | 职责                                                |
| --------------- | ------------------------------------------------- |
| EPC&nbsp;Driver | Endpoint Controller Driver，负责控制器、PHY、地址转换及底层硬件    |
| EPF&nbsp;Driver | Endpoint Function Driver，负责对外暴露什么设备、BAR、IRQ 和业务功能 |

同一个 Orin EP Controller，可以根据硬件能力和 EPF 的不同实现，提供不同的 PCIe 功能，例如共享内存设备、网络设备或者自定义计算设备。

### 8.2 X86 设备驱动 probe 的过程

当 Linux PCI Core 枚举出 Orin 的 PCI Function 后，会建立 `struct pci_dev`。

随后根据 Vendor ID、Device ID、Class 等信息匹配注册的 `struct pci_driver`，匹配成功后调用对应的 `probe()`。

典型的初始化流程如下：

![PCI 设备驱动 probe 的过程|417](<probe.svg>)

具体驱动中的顺序可能有所调整，例如在设备开始产生中断或执行 DMA 之前，必须确保相应的 DMA Buffer 和中断处理机制已经准备好。

[Linux PCI Driver 官方文档](https://docs.kernel.org/PCI/pci.html) 也包含设备启用、资源申请、DMA 配置及中断注册等标准操作。

### 8.3 Command Register 的关键控制位

PCIe Configuration Space 的 `0x04` 位置有 Command Register。

| Bit | 名称 | 功能 |
|---|---|---|
| Bit 0 | I/O Space Enable | 启用 I/O 地址空间 |
| Bit 1 | Memory Space Enable | 启用 Memory BAR 访问 |
| Bit 2 | Bus Master Enable | 允许设备主动发起 Memory/I/O Request |

这两个位尤其重要：

- **Memory Space Enable**：允许 Host 正常访问 EP 的 Memory BAR。
- **Bus Master Enable**：允许 EP 主动向 Host 发起 DMA 等 Memory Request。

执行 `pci_set_master()` 本质上就是配置 Bus Master Enable 等相关设备状态。

---

## 九、PCIe 数据通信：底层到底传输了什么？

### 9.1 什么是 TLP？

TLP = Transaction Layer Packet。

PCIe 不像传统并行总线那样拥有独立的地址线、数据线和读写控制线，而是将这些信息封装到 TLP 中。

![PCIe 数据包封装结构](<tlp.svg>)

*非 FLIT 模式简化示意。Payload 依事务类型而定，ECRC 为可选字段。*

主要 TLP 类型如下：

| TLP | 缩写 | 功能 |
|---|---|---|
| Memory Read | MRd | 读取内存或 MMIO |
| Memory Write | MWr | 写入内存或 MMIO |
| Configuration Read | CfgRd | 读取 PCI 配置空间 |
| Configuration Write | CfgWr | 写入 PCI 配置空间 |
| Completion | Cpl | 返回事务完成状态 |
| Completion with Data | CplD | 返回完成状态及读取数据 |
| Message | Msg | 传输协议定义的消息 |

上层软件访问 BAR、执行 DMA 或触发 MSI，最终都要转换为相应的 PCIe 事务。

### 9.2 Posted 和 Non-Posted 请求

PCIe 中有两种非常重要的请求类型。

![Posted 和 Non-Posted 请求](<posted-read.svg>)

Memory Write 不需要事务层 Completion，所以可以连续提交多个写请求。

Memory Read 必须等待对端返回读取结果，因此读取操作通常更容易受到 PCIe 往返延迟的影响。

这里的 Completion 和前面数据链路层的 ACK 也是完全不同的概念。

| 类型 | 层级 | 表示什么 |
|---|---|---|
| ACK | 数据链路层 | 链路上的数据包被正确接收 |
| Completion | 事务层 | 某个 Non-Posted 请求的处理结果 |
| DMA Done | 设备业务层 | DMA Engine 按其定义完成操作 |

---

## 十、实际数据传输方式一：CPU MMIO

假设 X86 驱动已经通过 `pci_iomap()` 将 Orin BAR0 映射为内核虚拟地址 `bar0`。

### 10.1 X86 CPU 写 Orin 寄存器

```c
writel(0x12345678, bar0 + 0x100);
```

![MMIO Write 的完整路径](<mmio-write.svg>)

如果目标是普通的硬件寄存器，通常整个写入过程不需要 Orin ARM CPU 参与。

但如果该地址被约定为共享内存中的软件命令，则 Orin 软件仍需通过轮询或硬件通知机制来消费它。

此外，`writel()` 返回不一定意味着数据已经到达 Orin，因为 PCIe Memory Write 是 Posted Write。在需要确保写入到达的场景，驱动可以按设备规范使用安全的同设备寄存器读取等方法刷新 Posted Write。

### 10.2 X86 CPU 读取 Orin 寄存器

```c
u32 value = readl(bar0 + 0x100);
```

![MMIO Read 请求与 Completion](<mmio-read.svg>)

与写入不同，CPU 的这次读取需要等待对应的 Completion 返回。

因此 MMIO 适合小量、低频的设备控制，不适合让 CPU 逐个寄存器搬运大量数据。

大量数据传输一般使用 DMA。

---

## 十一、实际数据传输方式二：DMA

### 11.1 为什么需要 DMA？

例如 Orin 需要向 X86 传输 100MB 的 AI 推理结果。

如果由 CPU 每次读写 4 字节，会消耗大量 CPU 时间，并且难以发挥 PCIe 带宽。

DMA Engine 可以由软件提前配置，然后硬件自动发起大量 PCIe Memory Read/Write 请求。

![DMA Engine 自动搬运](<dma.svg>)

注意：DMA Engine 是设备内部的功能模块，并不是所有 PCIe Controller 都必然自带通用 DMA Engine。

### 11.2 Orin EP 向 X86 Host DDR 写入数据

完整流程如下。

| 步骤 | 操作 | 执行者 |
|---|---|---|
| 1 | 分配 Host DMA Buffer | X86 Driver |
| 2 | 获取设备可用 DMA Address | Linux DMA API / IOMMU |
| 3 | 将地址、长度通知 Orin | X86 Driver / 业务协议 |
| 4 | 配置 Orin DMA Descriptor | Orin Driver 或远程控制逻辑 |
| 5 | 启动 DMA Engine | 软件 |
| 6 | 从 Orin DDR 读取数据 | DMA 硬件 |
| 7 | 生成 PCIe Memory Write TLP | DMA / EP Controller |
| 8 | 经过 PCIe Link | PHY |
| 9 | Host 地址转换并写入 DDR | RC / IOMMU 等硬件 |
| 10 | 更新 DMA 完成状态、通知 Host | DMA 硬件 / EP 软件 |
| 11 | 处理中断并消费数据 | X86 Driver / Application |

Host 端可以使用：

```c
cpu_addr = dma_alloc_coherent(dev,
                              size,
                              &dma_addr,
                              GFP_KERNEL);
```

其中：

- `cpu_addr`：X86 CPU 可访问的内核虚拟地址。
- `dma_addr`：提供给 PCIe 设备使用的 DMA 地址。

不能直接将 `cpu_addr` 告诉 Orin 作为 PCIe DMA 目标地址。

### 11.3 EP DMA 与 IOMMU 的关系

![EP DMA 与 IOMMU 的地址转换](<iommu.svg>)

*假设 Host 启用了 DMA 地址重映射，且此事务经过相应 IOMMU。*

对于开启 IOMMU 的 X86：

![DMA Address 到 Host DDR 的转换](<iommu-path.svg>)

如果没有启用 DMA 地址重映射，设备使用的 DMA 地址通常对应系统的 Bus Address，但也不应该在驱动中无条件假设它等于 CPU Physical Address。

另外，Orin DMA Engine 的本地地址也可能受到 Orin 自身 SMMU 或地址转换机制影响。

### 11.4 EP DMA Read：Orin 读取 X86 内存

与 DMA Write 不同，DMA Read 需要发出 Memory Read Request，并等待 Host 返回 CplD。

![EP DMA Read 的时序](<dma-read.svg>)

为了提高 DMA Read 性能，PCIe Controller 通常允许多个 Outstanding Request 同时存在，并通过 Tag 区分每个请求对应的 Completion。

两个常见性能参数：

| 参数 | 全称 | 作用 |
|---|---|---|
| MPS | Max Payload Size | 限制单个数据 TLP 的最大 Payload |
| MRRS | Max Read Request Size | 限制单个 Memory Read Request 的请求大小 |

例如 DMA 读取 1MB 数据，并不是发送一个 1MB 的 TLP，而是根据 MRRS、MPS、地址边界等规则拆分为多个请求和 Completion。

这一拆分及匹配过程主要由硬件完成。

---

## 十二、MSI / MSI-X：Orin 如何通知 X86？

DMA 传输完成后，X86 如何知道数据已经准备好了？

通常有两种方式：

| 方式 | 原理 | 特点 |
|---|---|---|
| Polling | CPU 不断读取设备状态 | 简单，但消耗 CPU |
| Interrupt | EP 主动通知 Host | 更适合异步处理 |

PCIe 常用 MSI 和 MSI-X 中断机制。

### 12.1 MSI 的本质

**MSI 本质上是一笔特殊地址的 PCIe Memory Write。**

并没有额外的中断信号线。

![MSI 的硬件传输路径](<msi.svg>)

Host Linux 在配置 MSI 时，将对应的 Message Address 和 Message Data 等信息配置到设备中。

当 Orin 需要产生中断时，EP Controller 发起对应的 Memory Write 请求，X86 平台的中断处理硬件将其转换为 CPU 中断。

随后 Linux 执行对应的 IRQ Handler。

### 12.2 MSI 和 MSI-X 的区别

| 特性 | MSI | MSI-X |
|---|---|---|
| 最大支持向量数量 | 32 | 2048 |
| Message Address/Data | 主要位于 MSI Capability | 位于 BAR 中的 MSI-X Table |
| 每个向量独立配置 | 相对受限 | 支持 |
| 向量独立屏蔽 | 可选支持 | 支持 |
| 典型场景 | 普通设备 | GPU、高速网卡、多队列设备 |

表中是协议支持的最大能力，实际 Orin Controller 或 EP Function 支持多少向量，需要根据硬件和驱动配置确认。

EP 发送 MSI 通常可以通过硬件自动触发，或者由 EP 软件调用类似下面的接口：

```c
pci_epc_raise_irq(...);
```

需要注意：设备必须按照正确的数据传输顺序和 DMA 完成语义发出中断，才能保证 Host 收到中断后安全地读取数据。

---

## 十三、完整业务通信案例：X86 向 Orin 提交 AI 计算任务

把前面所有知识串起来。

假设我们设计一套简单的 PCIe AI 加速设备协议：

| 资源              | 功能                               |
| --------------- | -------------------------------- |
| BAR0            | Control Register、Status、Doorbell |
| BAR2            | Orin DDR 共享内存                    |
| Host DMA Buffer | 存放输入和输出数据                        |
| DMA Engine      | 双向数据搬运                           |
| MSI             | 通知 X86 任务完成                      |

这些是我们为教学案例设计的业务接口，不代表 Orin 默认就提供这些寄存器或功能。

### 13.1 整体数据流

![AI 计算任务的整体数据流|452](<ai-flow.svg>)

### 13.2 完整通信时序

![AI 任务提交、计算、DMA 与中断时序|472](<ai-sequence.svg>)

从这里可以看到，PCIe 只是提供底层通信能力。

至于任务怎么定义、数据放在哪、Doorbell 有什么含义、何时发送中断，都需要 RC 和 EP 双方的软件共同约定。

**PCIe 标准并没有定义一个通用的 GPU 或 NPU 任务提交协议。**

GPU 中经常见到的 Command Queue、Ring Buffer、RPTR、WPTR、Doorbell、Fence，本质上就是建立在 PCIe MMIO、DMA、中断等基础能力上的设备业务协议。

### 13.3 Cache 一致性和 Memory Barrier

数据传输过程中，还有三个不能忽略的问题。

| 问题 | 需要保证的事情 |
|---|---|
| Cache Coherency | CPU 和 DMA Engine 看到正确的数据 |
| Memory Ordering | Descriptor 必须先准备好，再通知设备 |
| Buffer Lifetime | DMA 未完成时不能释放或复用 Buffer |

例如 Host 提交任务的典型逻辑：

```c
/* 1. 准备 DMA Descriptor */
desc->addr = dma_addr;
desc->len  = size;

/* 2. 保证 Descriptor 对设备可见 */
dma_wmb();

/* 3. 通知设备执行任务 */
writel(new_wptr, doorbell);
```

即使使用 `dma_alloc_coherent()`，也不能认为完全不需要内存屏障。

如果使用 Streaming DMA Mapping，还需要根据 DMA API 的规则进行相应的同步、映射和解除映射操作。

---

## 十四、结合实际问题：X86 已经启动，Orin 后进入 EP 模式

结合你之前描述的实验环境：

- X86 + Linux 作为 RC。
- Orin 默认配置为 RC。
- Orin 启动 Linux 后，再配置为 EP。
- 初始 PCIe Link Training 未成功。
- 希望不重启 X86，通过软件恢复 PCIe 通信。

现在就可以用前面建立的知识体系来分析了。

### 14.1 现有系统的启动问题

![Orin 晚进入 EP 模式的时序](<late-start.svg>)

这个问题需要分成两个层次。

第一层：初始启动时，双方并不是正确的 RC-EP 角色组合，因此无法建立符合预期的 PCIe 连接。

第二层：Orin 切换为 EP 后，X86 Root Port 是否仍然能够重新启动 Link Training，以及系统是否允许重新发现和分配设备资源。

所以问题不只是枚举时序，还涉及控制器角色配置、PHY、REFCLK、PERST# 和 LTSSM 的恢复机制。

尤其在 RC-RC 状态下，如果双方都按照 Host 角色驱动某些辅助信号，还可能存在时钟、复位等信号方向不匹配的问题，需要检查原理图和板级设计。

### 14.2 能不能通过 rescan 恢复？

**可以尝试，但 rescan 本身不能保证恢复一个尚未建立的 PCIe Link。**

```bash
echo 1 | sudo tee /sys/bus/pci/rescan
```

这个命令主要做的是 PCIe 设备重新扫描。

它不是通用的 PHY Reset，也不是通用的 LTSSM Restart 指令。

![Link 与重新枚举的排查流程](<rescan.svg>)

### 14.3 推荐排查步骤

#### Step 1：确认 Orin 的 PCIe Controller 真正进入 EP 模式

在 Orin 上检查：

```bash
dmesg | grep -Ei 'pcie|endpoint|phy|link'

ls /sys/kernel/config/pci_ep/

ls /sys/kernel/config/pci_ep/controllers/
```

以 Jetson Linux R36.5、AGX Orin C5 为例，在已经按照官方方式完成 EP 模式平台配置的前提下，可以执行：

```bash
modprobe pci-epf-dma-test

cd /sys/kernel/config/pci_ep/

mkdir functions/tegra_pcie_dma_epf/func1

echo 0x10de > functions/tegra_pcie_dma_epf/func1/vendorid
echo 0x229a > functions/tegra_pcie_dma_epf/func1/deviceid
echo 16 > functions/tegra_pcie_dma_epf/func1/msi_interrupts

ln -s functions/tegra_pcie_dma_epf/func1 \
      controllers/141a0000.pcie-ep/

echo 1 > controllers/141a0000.pcie-ep/start
```

上述命令来自 [NVIDIA R36.5 官方 EP 配置流程](https://docs.nvidia.com/jetson/archives/r36.5/DeveloperGuide/SD/Communications/PcieEndpointMode.html)。需要 root 权限，并且不同 L4T/BSP 版本的 Function 名称、Controller 地址可能不同。

特别注意，configfs 中创建 Function 和执行 `start`，不等同于把一个正在运行的 RC Controller 动态切换为 EP。

NVIDIA 官方方案还涉及启动阶段的 UPHY、ODMDATA 等平台配置。因此，需要先确认你们所谓的运行时 RC → EP 切换，是否已经在硬件、Firmware、Device Tree 和驱动层面完整支持。

#### Step 2：在 X86 上检查 Root Port 的 Link Status

```bash
lspci -t

lspci -D | grep -i 'PCI bridge'
```

找到连接 Orin 的 Root Port，假设为 `0000:00:01.0`：

```bash
RP=0000:00:01.0

sudo lspci -s "$RP" -vv
```

重点观察：

```text
LnkCap:
LnkCtl:
LnkSta:
LnkCap2:
LnkCtl2:
LnkSta2:
```

例如正常情况下，可能看到：

```text
LnkSta: Speed 16GT/s, Width x8,
        Train-, DLActive+
```

其中：

| 字段 | 含义 |
|---|---|
| Speed | 当前链路速率 |
| Width | 当前 Lane 宽度 |
| Train | Link Training 状态 |
| DLActive | Data Link Layer Active |

`DLActive` 的有效判读需要 Root Port 支持 Data Link Layer Link Active Reporting。

#### Step 3：根据 Link 状态尝试恢复

如果 EP 已准备好，Root Port 仍在自动执行 Detect 和训练，则链路可能自行建立。

如果没有自动建立，可以进一步确认是否支持软件请求重新训练。

以下是针对 Root Port 的示例操作：

```bash
# 读取 Link Control
sudo setpci -s "$RP" CAP_EXP+10.w

# 设置 Retrain Link bit，保留其他位
sudo setpci -s "$RP" CAP_EXP+10.w=0020:0020

# 重新检查状态
sudo lspci -s "$RP" -vv
```

Retrain Link 主要用于控制链路重新训练，尤其是已经建立过的链路。它并不是对所有 Link Down、Disabled 或 PHY 未初始化状态都有效的通用恢复方法。

如果依然不能 Link Up，可能需要：

| 恢复手段 | 适用性 |
|---|---|
| Root Port Link Disable / Enable | 取决于控制器及平台支持 |
| PERST# 重新拉低再释放 | 需要平台提供复位控制能力 |
| EP Controller Reset | 依赖 Orin 驱动和硬件实现 |
| Root Port / PHY Reset | 依赖 X86 平台控制接口 |
| PCIe Hotplug | 依赖插槽、固件、内核及资源支持 |

这些操作可能导致下游设备断开，应仅针对确认独立连接 Orin 的实验 Root Port 执行。不要误操作系统盘、网卡或其他正在工作的设备所在端口。

#### Step 4：Link Up 后重新枚举

```bash
echo 1 | sudo tee /sys/bus/pci/rescan

lspci -Dnn

dmesg | tail -100
```

如果成功，可能看到类似：

```text
01:00.0 ... NVIDIA Corporation Device 229a
```

如果 Link Up 后仍然枚举失败，则进一步检查：

- EP Configuration Space 是否有效。
- EP Function 是否正确绑定并启动。
- Vendor ID 是否正常。
- Root Port Secondary Bus 是否有效。
- BIOS/Linux 是否为该端口保留足够的 MMIO 和 Bus Number 资源。

如果主机启动时认为该 Root Port 下没有设备，平台可能没有为后续设备出现保留充分资源，这种情况下即使 Link Up，普通 rescan 也可能不足以完成资源分配。

---

## 十五、PCIe 故障定位：如何快速判断卡在哪个阶段？

下面这张表可以作为实际工程中的排障指南。

| 故障现象                   | 所在阶段          | 优先检查                                  |
| ---------------------- | ------------- | ------------------------------------- |
| PHY 无法检测对端             | Detect        | 电源、PERST#、PHY、RX 终端、走线                |
| 一直发送 TS1               | Polling       | REFCLK、CDR、信号质量、角色配置                  |
| TS1/TS2 正常但无法进入 L0     | Configuration | Lane 编号、连接方式、Link Width               |
| Gen1 正常，Gen4 不正常       | Recovery      | 信号完整性、Equalization、时钟质量               |
| L0 正常但 DL 不 Active     | Data Link     | Flow Control 初始化及协议错误                 |
| Link Up，但 lspci 找不到 EP | Enumeration   | 配置空间、EP 就绪状态、Bus Number               |
| lspci 找到设备但 BAR 未分配    | Resource      | MMIO Window、BIOS 资源分配                 |
| BAR 有效但读写异常            | MMIO          | Memory Enable、Inbound ATU、地址转换        |
| MMIO 正常但 DMA 失败        | DMA           | Bus Master、DMA Address、IOMMU、Outbound |
| DMA 正常但没有中断            | MSI           | MSI Enable、Message Address/Data、IRQ   |
| DMA 数据内容错误             | 数据一致性         | Cache、Memory Barrier、Buffer 生命周期      |
| 底层正常但业务失败              | 软件协议          | Queue、Descriptor、Doorbell、状态机         |

### 15.1 常用调试命令

| 命令                           | 用途                                |
| ---------------------------- | --------------------------------- |
| `lspci -t`                   | 查看 PCIe 拓扑                        |
| `lspci -Dnn`                 | 查看 BDF、Vendor ID、Device ID        |
| `lspci -vv`                  | 查看 PCIe Link、BAR、MSI、Capabilities |
| `lspci -xxxx`                | 读取扩展配置空间，需设备允许                    |
| `setpci`                     | 读写 PCI 配置空间寄存器                    |
| `dmesg`                      | 查看 PCI Core、驱动、AER 日志             |
| `/proc/interrupts`           | 查看中断是否到达                          |
| `/sys/bus/pci/devices/`      | 查看设备、资源、驱动信息                      |
| `/sys/kernel/config/pci_ep/` | 配置 EP Function                    |
| `/sys/kernel/iommu_groups/`  | 查看 IOMMU Group                    |

### 15.2 软硬件调试工具的适用范围

![软硬件调试工具](<debug-tools.svg>)

- **示波器**：检查电源、PERST#、REFCLK、时序和高速信号质量。适合定位上电和电气问题。
- **PCIe Protocol Analyzer**：捕获训练序列、LTSSM 状态变化、TLP、DLLP、Completion 等，适合协议层定位。
- **Linux 软件调试**：利用 PCI 配置空间、驱动日志、控制器 Debug Register、AER 等信息定位枚举和通信问题。

特别是 LTSSM 的具体子状态，通常需要查看控制器厂商提供的 Debug Register，而不能只依靠标准 `lspci` 获得。

---

## 十六、最终总结：从上电到通信的软硬件职责全景图

![PCIe 全生命周期](<lifecycle.svg>)

### 16.1 十个核心概念

| 概念 | 一句话理解 |
|---|---|
| PHY | 负责实际的高速电信号收发 |
| PERST# | 控制 PCIe 功能基础复位 |
| REFCLK | PHY 的参考时钟 |
| LTSSM | 硬件自动建立及维护 Link 的状态机 |
| TLP | 真正承载读写请求和数据的数据包 |
| DLLP | 维护链路可靠性和流控的协议包 |
| BDF | PCIe Function 的身份地址 |
| BAR | Host 访问设备内部资源的地址窗口 |
| DMA | 硬件自动发起数据搬运 |
| MSI | 通过特殊 Memory Write 实现的中断 |

### 16.2 自测：检查是否真正理解 PCIe

> [!question]- 1. PCIe Link Training 需要 Linux PCI Device Driver 参与 TS1/TS2 的发送吗？
> - A. 需要
> - B. 不需要
>
> **答案：B。** TS1/TS2 的发送与接收由 PCIe Controller 和 PHY 的硬件状态机完成。

> [!question]- 2. Link 已经进入 L0，是否一定能够通过 lspci 发现设备？
> - A. 是
> - B. 否
>
> **答案：B。** 还需要数据链路层就绪、EP 配置空间有效以及 Host 执行枚举。

> [!question]- 3. BAR0 分配了 16MB 地址空间，是否意味着 X86 分配了 16MB DDR？
> - A. 是
> - B. 否
>
> **答案：B。** BAR 描述的是设备地址窗口，不是 Host DDR 分配。

> [!question]- 4. EP 主动访问 Host DDR，需要使用什么地址？
> - A. Host CPU 虚拟地址
> - B. Linux DMA API 提供的 DMA 地址
>
> **答案：B。** 设备应使用 DMA API 返回的 DMA Address，而不是直接使用 CPU 虚拟地址。

> [!question]- 5. PCIe Memory Write 必须等待事务层 Completion 吗？
> - A. 必须
> - B. 不需要
>
> **答案：B。** Memory Write 属于 Posted Request，但仍然受链路层可靠传输机制保护。

> [!question]- 6. MSI 中断通过什么方式传输？
> - A. 独立的物理 IRQ 管脚
> - B. PCIe Memory Write TLP
>
> **答案：B。** MSI 使用特定的 Message Address 和 Message Data 发起 Memory Write。

> [!question]- 7. PCIe Link Down 时，执行 rescan 一定能恢复通信吗？
> - A. 能
> - B. 不能保证
>
> **答案：B。** rescan 主要负责设备重新枚举，链路恢复还需要控制器、PHY 和 LTSSM 满足条件。

---

## 十七、推荐参考资料

以下资料可以结合 Linux 内核源码进一步深入理解。

| 资料 | 建议阅读内容 |
|---|---|
| [PCI-SIG 官网](https://pcisig.com/) | Base Specification、CEM、协议标准 |
| [NVIDIA Orin PCIe Endpoint Mode](https://docs.nvidia.com/jetson/archives/r36.5/DeveloperGuide/SD/Communications/PcieEndpointMode.html) | Orin EP 配置与 DMA 测试 |
| [Linux PCI Endpoint Framework](https://www.kernel.org/doc/html/latest/PCI/endpoint/pci-endpoint.html) | EPC、EPF、BAR、地址转换 |
| [Linux PCI Driver Guide](https://docs.kernel.org/PCI/pci.html) | 枚举后的驱动初始化 |
| [Linux PCI Controller 源码](https://github.com/torvalds/linux/tree/master/drivers/pci/controller/dwc) | DesignWare RC/EP Controller 实现 |
| [Linux PCI Core 源码](https://github.com/torvalds/linux/tree/master/drivers/pci) | Bus Scan、资源分配、设备管理 |

结合你的 Linux Kernel、驱动、IOMMU 和 GPU 系统软件背景，后续最值得重点阅读的源码是：

```text
drivers/pci/
├── probe.c                  # 设备发现、枚举
├── setup-bus.c              # Bus 资源分配
├── setup-res.c              # 设备资源分配
├── pci.c                    # PCI 设备控制接口
├── pci-driver.c             # Device / Driver 匹配
├── access.c                 # 配置空间访问
├── msi/                     # MSI / MSI-X
├── controller/
│   └── dwc/
│       ├── pcie-designware.c
│       ├── pcie-designware-host.c
│       ├── pcie-designware-ep.c
│       └── pcie-tegra194.c
└── endpoint/
    ├── pci-epc-core.c
    ├── pci-epf-core.c
    ├── pci-ep-cfs.c
    └── functions/
```

本文采用的是直连、Common Clock、传统非 FLIT 模式的 PCIe 架构。Orin 示例采用 Jetson Linux R36.5 作为参考，尚未验证你实际板卡的原理图、控制器寄存器、BSP 版本和动态 RC/EP 切换实现，所以具体复位和重训练操作需要结合实际硬件确认。

最后，记住下面这个核心公式，基本就能够建立完整的 PCIe 系统认知。

![PCIe 核心公式](<final-formula.svg>)

**硬件负责建立通道、执行协议和搬运数据；软件负责初始化硬件、发现设备、分配资源、管理任务以及定义通信业务。**

这就是 PCIe 从上电到正常数据通信的完整过程。
