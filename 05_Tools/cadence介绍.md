# Cadence 硬件仿真与原型验证

原课件以 **Palladium Z3** 硬件仿真平台和 **Protium X3** FPGA 原型验证平台为主，介绍两者在流片前验证中的分工，以及如何通过物理桥接、虚拟接口和存储器模型为待测设计（DUT）接入外部环境。

## 1. Palladium Z3 的调试能力与配套组件

课件将模块化编译、可扩展容量和 FullVision 波形可见性列为 Palladium Z3 的主要能力。课件标称，在运行速度下调试（at-speed debug）的场景中，Z3 相对 Z2 可达到 **1.5 倍速度**。截图未给出测量负载与配置。

| 组件 | 用途 |
| --- | --- |
| Modular Compiler | 编译大规模 RTL 设计，支持企业级容量扩展 |
| FullVision At-Speed Debug | 捕获波形，定位功能问题 |
| Memory Model Portfolio（MMP） | 为仿真与原型验证提供预制存储器模型 |
| SpeedBridge 与 EDK | 将 DUT 接入实物接口或设备，例如 PCIe、USB |
| Accelerated VIP 与 Virtual Bridge | 为 IP、子系统或整芯片提供虚拟协议环境 |
| Physical / Virtual Debug | 接入第三方软件调试器，辅助软硬件联合调试 |

## 2. 物理接口与虚拟验证

### 2.1 实物接入

| 场景 | 课件列出的物理接口实例 |
| --- | --- |
| AI 与 HPC | PCIe Gen7 EDK、CXL 3.2 EDK |
| 网络与互联 | 1.6 TbE SpeedBridge、RapidIO SpeedBridge |
| 存储 | UFS 4.0、SAS、Fibre Channel、SATA SpeedBridge |
| 汽车与多媒体 | MIPI CSI-2 C-PHY 视频采集 EDK |
| 消费电子与无线 | USB 主机或设备 EDK、5G 和 WLAN SpeedBridge |

SpeedBridge 可用性表按协议变体、速率、接口、端口数以及 Palladium / Protium 平台分别列项。截图中可辨认的条目如下。

| 类别 | 可辨认的条目与参数 |
| --- | --- |
| 以太网 | 涵盖 10G / 25G、40G / 50G、100G / 120G、200G / 400G / 800G 等档位。接口列包括 MII/RMII、GMII/RGMII、XGMII、XLGMII、CGMII |
| PCIe / CXL | CXL 2.0、PCIe 5.0、PCIe 6.0 条目均列出了最多 16 条 lane |
| 存储 | SATA Host / Disk 覆盖 1.5/3/6 Gb/s，SAS 表还列出 12 Gb/s 条目 |
| USB | 区分 Host / Device，表中列出 USB 3.2 Gen 2×1、Gen 2×2，以及 PIPE、UTMI、ULPI 接口 |
| 其他互联 | Serial RapidIO、Fibre Channel、5G、Wi‑Fi |
| 视频与音频 | YCrCb、RGB、CCIR 656、SMPTE 274、HDMI 1.4 / 2.0、DisplayPort Capture、MIPI CSI-2 / DSI、I²S、S/PDIF |

课件区分 Available、Beta 和 Planning。各平台的逐项状态、端口数与频率在截图中辨识不全。选型时应按协议版本、主机或设备角色、速率和平台逐项核对。

### 2.2 虚拟接口和模型

在无需连入真实外设的场景，可以用加速验证 IP（AVIP）、虚拟桥或模型构造验证环境。

| 对象 | 课件列出的验证方式 |
| --- | --- |
| PCIe / CXL | PCIe Gen7 / Gen8 与 CXL 3.2 / 4.0 AVIP，及 Virtual Bridge |
| 芯粒互联 | UCIe AVIP、Die-to-Die Bridge、UCIe Virtual Bridge |
| 高带宽内存 | HBM4 / HBM5 存储器模型，以及 DFI 类 PHY 模型 |
| AI 与数据中心网络 | 1.6T Ethernet、UALink、UEC Virtual Bridge，以及以太网合作伙伴方案 |

## 3. 存储器模型目录（MMP）

课件为 Palladium 与 Protium 列出以下模型族。原表用黄色标出部分或全部成员具备 MMP Plus 模型的家族。

| 模型族 | 代表条目 |
| --- | --- |
| 通用 DRAM 与 DIMM | SDRAM、DDR2/3/4、DDRx DIMM、DDR4 LRDIMM、DDR5 / DDR5 DIMM、DDR5 MRDIMM、合并建模的 DDR5 RDIMM + PHY |
| 低功耗、图形与堆叠内存 | LPDDR2/3/4、LPDDR5/5X/6、GDDR6/7、HBM2E/3/4、Wide I/O |
| NAND 与串行闪存 | NAND、ONFI 2 至 5 系列、Toggle DDR/DDR2/DDR3、OneNAND、ClearNAND、NOR、Quad / Octal SPI、xSPI、SPI NAND |
| SRAM 与其他存储器 | Syncburst、DDR / DDR II / DDR II+、QDR / QDR II / QDR II+、多种 PSRAM、RLDRAM2、UTRAM、UT2RAM、MRAM、HyperRAM |
| PHY 与存储接口 | DFI PHY 4.0 / 5.0 / 5.1、GDDR6 PHY、HBM / HBM3 PHY、SD Card、eMMC 5.0 / 5.1、UFS 4 + RMMI 或 M-PHY |
| 串行器件 | I²C、Microwire、SPI |

## 4. Palladium Z3 与 ZeBu 5 对照

以下为课件对比页中可以辨认的项目。数字反映课件采用的测试或估算口径。

| 维度 | Cadence Palladium Z3 | Synopsys ZeBu 5 |
| --- | --- | --- |
| 硬件与编译 | Cadence 自研 ASIC 多核处理器，配套自研编译器。课件将流程描述为全自动 | Xilinx FPGA，使用自研工具及 Vivado，课件将流程描述为半自动或自动 |
| 编译与首次 bring-up | 课件给出首次 bring-up 约 2 周，30 亿门级设计编译约 20 小时 | 课件给出首次 bring-up 约 2–4 周，30 亿门级设计编译超过 30 小时 |
| 系统频率 | 课件所列十亿门级同步时钟约 1–2 MHz | 同一行列出的频率约 1–2 MHz |
| 波形调试 | 支持 FullVision，课件强调捕获波形时可保持运行速度 | 支持波形捕获，课件指出部分触发条件需提前编译 |
| Record / Replay | 支持 | 支持 |

原表还对比了最小分配粒度、并发用户数、机架容量、级联、可用存储与调试资源。截图中的部分数值和单位无法可靠辨认，选型比较时需要回到原表核对。

## 5. 从 RTL 到流片后验证的分工

```mermaid
flowchart LR
    A["RTL 逐步就绪"] --> B["RTL Freeze"] --> C["Tape-out"] --> D["首片回片"] --> E["产品发布"]
    A -.-> P["Palladium Z3<br/>仿真加速、RTL 验证、调试"]
    B -.-> P2["Palladium Z3<br/>硬件回归、网表验证"]
    A -.-> X["Protium X3<br/>固件、裸机软件与 OS 启动"]
    B -.-> X2["Protium X3<br/>全芯片软件验证、基准测试"]
    D -.-> S["实硅<br/>功能与性能验证"]
```

| 平台 | 更适合的任务 | 课件强调的特点 |
| --- | --- | --- |
| Palladium Z3 | RTL 验证、软硬件协同验证、性能与功耗分析、回归加速、网表验证 | 构建时间可预测、调试可见性高、可扩展到多芯片 |
| Protium X3 | 固件验证、裸机测试、OS 启动、全芯片软件开发与基准测试 | 运行速度、可扩展容量和较低的单周期成本 |
| 首片实硅 | 验证芯片功能，跑实际性能和系统测试 | 为发布前的验证提供实硅结果 |
