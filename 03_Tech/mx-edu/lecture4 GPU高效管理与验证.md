---
title: lecture4 · GPU 高效管理与验证
aliases:
  - mx-smi 与 mxvs 使用
  - 单机工具链
tags:
  - mx-edu
  - GPU
  - mx-smi
  - mxvs
  - 运维
created: 2026-11-27
updated: 2026-11-27
---

# GPU 高效管理与验证

> [!abstract] 这一讲要回答什么
> 一块卡"好不好"靠参数表，"现在怎么样"靠 mx-smi，"到底能跑多快"靠 mxvs。前一半是**读状态、改状态**，后一半是**量性能、压稳定性**——两套工具，一条从"看"到"测"的链路。

## 目录

- [[#0 开场：我们到底关心 GPU 的什么]]
  - [[#0.1 三个维度：配置 / 功耗 / 互连]]
  - [[#0.2 本讲的四个目标]]
- [[#1 掌握 GPU 的实时状态：mx-smi]]
  - [[#1.1 它不是一个命令，而是一条调用链]]
  - [[#1.2 一条输出里的三层信息]]
  - [[#1.3 show 系列：把状态读出来]]
  - [[#1.4 卡为什么慢：--show-clk-tr 与 --show-dpm]]
  - [[#1.5 set 系列：把状态改过来]]
  - [[#1.6 warmreset：软件救不回来时]]
  - [[#1.7 三个通用参数：-i / -l / -o]]
  - [[#1.8 子命令地图]]
  - [[#1.9 topo：看懂卡与卡、卡与网卡的距离]]
- [[#2 探索 GPU 的机制性能：mxvs]]
  - [[#2.1 一张子命令地图]]
  - [[#2.2 算力测试：ops]]
  - [[#2.3 带宽测试：三层链路各测一遍]]
  - [[#2.4 压力测试：XCore 与 MetaXLink]]
  - [[#2.5 三个通用输出参数]]
- [[#3 落地：一次完整的验收流程]]
- [[#附 A：命令速查]]
- [[#附 B：概念速查]]

---

## 0 开场：我们到底关心 GPU 的什么

课件用两个问题开场：**优秀的 GPU 有哪些特性？我们比较关心 GPU 的哪些特性？** 这两个问题的答案不一样——前者是规格书，后者是你每天要盯的指标。

### 0.1 三个维度：配置 / 功耗 / 互连

```mermaid
flowchart LR
  subgraph D1["配置"]
    A1["单卡 64GB 高带宽显存<br/>支持全链路 ECC 保护"]
  end
  subgraph D2["功耗"]
    A2["全高全长双槽位 PCIe 板卡<br/>最大功耗 350W"]
  end
  subgraph D3["互连"]
    A3["MetaXLink 互连<br/>支持 2 卡或 4 卡高速卡间互连"]
  end
  D1 --> K1["高带宽 / 高算力 / 可靠"]
  D2 --> K2["散热 / 电源管理"]
  D3 --> K3["MetaXLink / PCIe"]
```

| 维度 | 规格 | 关心的落地指标 |
| --- | --- | --- |
| 配置 | 64GB 高带宽显存，全链路 ECC | 显存占用率、ECC 错误计数、带宽是否跑满 |
| 功耗 | 全高全长双槽 PCIe 卡，最大 350W | 整板功耗是否撞墙、温度、是否因过热降频 |
| 互连 | MetaXLink 支持 2 卡 / 4 卡互连 | 卡间通信走的是 MetaXLink 还是 PCIe，实际速率多少 |

> [!important] 这三条正好对应工具的分工
> 配置与功耗 → `mx-smi` 读；互连与带宽 → `mx-smi topo` 先看拓扑、`mxvs p2p / metaxlink` 再量实际值。**先知道"应该多少"，再量"实际多少"**，否则测出来的数字没有参照系。

### 0.2 本讲的四个目标

1. 了解 `mx-smi`（System Management Interface）
2. 应用 `mx-smi` 监控、管理 GPU
3. 了解 `mxvs`（Validation Suite）
4. 掌握 GPU 性能测试方法

---

## 1 掌握 GPU 的实时状态：mx-smi

### 1.1 它不是一个命令，而是一条调用链

`mx-smi` 只是最外层。它下面还有三层：库、内核驱动、固件。理解这条链，才知道"查不到 GPU"时该往哪一层找原因。

```mermaid
flowchart TB
  subgraph S["SMI 用户态"]
    CLI["mx-smi 命令行"] -->|Call C API| ML["mxsml 库"]
  end
  EXT["mx-report · mx-dataexporter<br/>第三方工具"] -.->|同样接在 mxsml 上| ML
  ML -->|Sysfs / ioctl| KMD["KMD 内核态驱动"]
  KMD <-->|Mailbox over PCIe| FW["MetaX GPU Firmware"]
  FW --- HW["GPU 硬件"]
```

| 层 | 角色 | 出问题时表现 |
| --- | --- | --- |
| `mx-smi` | 命令行前端，负责格式化输出 | 命令不存在、参数报错 |
| `mxsml` | C API 库，真正去问驱动 | `mx-smi -L` 能跑但没有卡 |
| KMD | 内核态驱动，走 Sysfs / ioctl | 显示 `Not Available (Kernel Driver Not Found)` |
| Firmware | 通过 PCIe Mailbox 通信 | 卡在但读不到温度/功耗，或状态异常 |

> [!tip] 这条链解释了 1.7 里那个报错
> 驱动没装时，`mx-smi` 本身是好的（版本号照常打印），但会输出 `Not Available (MetaX Kernel Driver Not Found)`。所以看到 "Not Available" 不要去查卡，先查 KMD。

### 1.2 一条输出里的三层信息

`mx-smi` 不带参数时打印一份完整快照，结构上是三段：**头部（版本与时间）→ GPU 表 → 进程表**。下面这段按原输出的字段重排了列宽（原片是双行折叠的表格，直接截图可读性差），字段值与数量保持原样：

```text
mx-smi  version: 2.3.1

====================== MetaX System Management Interface Log ======================
Timestamp                                              : Thu Apr 16 14:49:47 2026
Attached GPUs                                          : 3

+--------------------------------------------------------------------------------+
| MX-SMI 2.3.1                    Kernel Mode Driver Version: 3.9.0             |
| MACA Version: 3.0.1110.20260415        BIOS Version: 1.34.0.0                 |
+--------------------------------------------------------------------------------+
|    Board      Name      GPU  Persist-M      Bus-id      |  GPU-Util    sGPU-M  |
| Pwr:Usage/Cap           Temp      Perf       Memory-Usage|  GPU-State          |
+================================================================================+
| 0   MetaX C500    0       Off    0000:0e:00.0         |     1%      Disabled |
| 70W / 350W         41C       P9    1437/65536 MiB      | Available           |
+--------------------------------------------------------------------------------+
| 1   MetaX C500    1       Off    0000:11:00.0         |     0%      Disabled |
| 60W / 350W         38C       P0     861/65536 MiB      | Available           |
+--------------------------------------------------------------------------------+
| 2   MetaX C500    2       Off    0000:32:00.0         |   100%      Disabled |
| 350W / 350W        49C       P7    8670/65536 MiB      | Available           |
+--------------------------------------------------------------------------------+
| Process:                                                                       |
|   GPU          PID              Process Name                  GPU Memory      |
|                                                               Usage(MiB)      |
+================================================================================+
|    0       1405665           NEIGHBORS_ANN_C                       576         |
|    2       1519135           pytest                                1280        |
|    2       1560060           stress_xcore                          6528        |
+--------------------------------------------------------------------------------+
```

把这段输出按字段拆开，每个字段都在回答一个具体问题：

| 字段               | 示例值                    | 回答什么问题                                    |
| ---------------- | ---------------------- | ----------------------------------------- |
| `Board` / `Name` | 0 / MetaX C500         | 第几张卡、什么型号                                 |
| `Bus-id`         | `0000:0e:00.0`         | 卡的 BDF 地址，`-i` 编号就按它排序                    |
| `Perf`           | P9 / P0 / P7           | 当前功耗-性能档位（P-state）                        |
| `Temp`           | 41C / 49C              | 温度，配合降频判断                                 |
| `Pwr:Usage/Cap`  | 70W / 350W、350W / 350W | 当前功耗 / 功耗墙；贴墙说明可能已限频                      |
| `Memory-Usage`   | 8670/65536 MiB         | 显存占用 / 总量                                 |
| `GPU-Util`       | 1% / 100%              | 利用率                                       |
| `Persist-M`      | Off                    | persistence mode，见 [[#1.5 set 系列：把状态改过来]] |
| `sGPU-M`         | Disabled               | 软切分（vGPU）是否启用，颗粒度最小 1%                    |
| `GPU-State`      | Available              | 卡是否可被使用                                   |
| Process 表        | PID + 进程名 + 显存占用       | 谁在占卡、占了多少                                 |

> [!important] 一眼能读出的三件事
> 课件这张快照本身就是个案例：GPU2 利用率 100%、功耗 350W/350W 贴顶、显存 8.6GB，进程表里对应 `pytest` 与 `stress_xcore`——典型的**压力测试正在跑**；GPU0 只有 1% 利用率但占了 1.4GB（`NEIGHBORS_ANN_C` 常驻）；GPU1 空闲。三个卡的 `sGPU-M` 都是 Disabled，说明没做软切分。

### 1.3 show 系列：把状态读出来

所有"读"的操作都是 `--show-xxx`，可以多个叠加。

| 功能 | 参数 | 输出什么 |
| --- | --- | --- |
| 设备列表 | `-L` 或 `--list` | 每张卡的型号、BDF、可用状态、UUID |
| 版本信息 | `--show-version` | mx-smi / 驱动 / MACA / BIOS 版本 |
| 温度信息 | `--show-temperature` | 各卡温度 |
| 使用率信息 | `--show-memory`、`--show-usage`、`--show-core-usage`、`--show-ap-usage` | 显存、整体使用率、core 使用率、AP 使用率 |
| PCIe 相关 | `--show-pcie`、`--show-pcie-bandwidth` | 链路宽度/速率与实际带宽 |
| 硬件信息 | `--show-hwinfo` | 板卡硬件信息 |
| 进程相关 | `--show-process`、`--show-all-process` | 当前/全部占卡进程 |
| 时钟相关 | `--show-clocks all`、`--show-clk-tr` | 各域当前时钟 / **降频原因** |
| 功耗管理 | `--show-board-power`、`--show-dpm cur/all` | 整板功耗、**性能级别** |
| 帮助 | `-h` 或 `--help` | 全部参数 |

> [!note] 课件里黄色高亮的才常用
> 原片把 `--show-clk-tr`、`--show-dpm cur/all` 标成高亮——因为这两个是**回答"为什么慢"**的唯一入口，其余大多是"是什么状态"。下一节单独讲。

### 1.4 卡为什么慢：--show-clk-tr 与 --show-dpm

#### 1.4.1 `--show-clk-tr`：降频原因

利用率不高、算力上不去，先问一句"是不是被限频了"。这条命令把 12 种可能的限频原因逐项列出，只有一项是 `Active`。

```shell
mx-smi --show-clk-tr -t 101
```

```text
mx-smi  version: 2.2.8

====================== MetaX System Management Interface Log ======================
Timestamp                                              : Tue Aug 26 09:56:42 2025
Attached GPUs                                          : 9
GPU#101   MXC500 PF   0000:11:00.0
    Xcore Clocks Throttle Reason
        Idle                              : Active
        Applications Limit                : Not Active
        Over Power                        : Not Active
        Chip Over Temperature              : Not Active
        VR Over Temperature                : Not Active
        Hbm Over Temperature              : Not Active
        Thermal Over Temperature           : Not Active
        Pcc                               : Not Active
        Power Brake                       : Not Active
        Didt                              : Not Active
        Low Usage                         : Not Active
        Other                             : Not Active
End of Log
```

| 原因 | 含义 | 看到 Active 时该怎么办 |
| --- | --- | --- |
| **Idle** | 没有负载，主动降频 | 正常现象，加负载即可；**不要当成故障** |
| Applications Limit | 应用侧设置了时钟上限 | 检查是否有 `--set-clocks` 之类的人为限制 |
| Over Power | 撞功耗墙 | 看 `--show-board-power`，考虑限功耗或多卡分摊 |
| Chip / VR / Hbm / Thermal Over Temperature | 芯片、供电、显存、整板过热 | 查散热（风道、风扇、进风温度） |
| Pcc / Power Brake / Didt | 供电与电流保护机制介入 | 多为瞬态，持续出现要看供电设计 |
| Low Usage | 低负载保护 | 与 Idle 类似 |
| Other | 其它 | 结合 dmesg / 固件日志 |

> [!important] 课件这句结论要记住
> 示例里唯一的 `Active` 是 `Idle`，所以"当前显示时钟慢的原因是 **xcore 状态为 idle**"。这句话的意思是：**大部分"时钟低"不是故障，是没活干**。真正要排查的是 Over Power 与各类 Over Temperature。

#### 1.4.2 `--show-dpm`：性能级别

```shell
mx-smi --show-dpm cur     # 当前级别
mx-smi --show-dpm all     # 所有可用级别
```

`cur` 报的是每个计算域**各自**的当前级：

```text
Timestamp                    : Tue Aug 26 16:25:26 2025
Attached GPUs                : 1
GPU#0  MXC500  0000:01:00.0
    DPM current performance level
        xcore                     : 9
        mc                        : 3
        soc                       : 3
        dnoc                      : 2
        vpue                      : 1
        vpud                      : 0
        ccx                       : 0
```

`all` 报的是级 → 频率/电压的对照表。以 xcore 为例，0→9 级对应 429MHz→1125MHz：

| 域 | 频率档位（MHz，按级从低到高） | 电压档位（mV） |
| --- | --- | --- |
| xcore | 429 / 600 / 686 / 750 / 800 / 900 / 960 / 1000 / 1067 / 1125 | 700 / 700 / 700 / 720 / 740 / 750 / 760 / 780 / 790 / 800 |
| mc | 400 / 514 / 666 / 1600 / 1800 | 700 / 700 / 700 / 700 |
| soc | 514 / 720 / 1200 | 700 / 750 / 800 |
| dnoc | 525 / 1200 / 1400 | 700 / 750 / 800 |
| vpue | 536 / 833 / 1071 | 700 / 750 / 800 |
| vpud | 525 / 840 / 1050 | 700 / 750 / 800 |
| ccx | 536 / 833 / 1250 | 700 / 750 / 800 |

> [!note] 读这张表的两个前提
> 一，**各域的级数不同**：xcore 铺满 0–9 共 10 级，`mc`、`soc` 等域的档位明显更少，所以横向**不能按"同一级"对齐**——要看每个域自己的第 n 级是多少，而不是"第 3 列的频率"。
> 二，`cur` 与 `all` 要对照着看：`cur` 里 xcore=9（顶格 1125MHz）说明算力域已经跑满，此时若还慢，问题不在频率而在别处。
> 三，表中数值取自课件示例输出，**换型号或固件版本后档位会变**，正式报告请以 `--show-dpm all` 的实机结果为准。

### 1.5 set 系列：把状态改过来

写操作分两类：`--set-xxx` 改运行状态，`-u` 刷固件。

| 功能 | 参数 | 说明 |
| --- | --- | --- |
| 固件更新 | `-u xxx.bin` | 作用于所有设备；**带 VF 后缀的 bin 支持虚拟化** |
| persistence mode | `--set-persistence-mode 0/1` | 1 = 持续模式，**关闭设备大部分的动态电源调整** |
| power mode | `--set-power-mode 0/1` | 1 = 高性能模式，设备可以达到更高的功耗 |
| operation mode | `--set-op-mode 0/1` | 0 = normal，1 = maintenance，**维护模式下设备不可用** |
| 设置 ECC | `--set-ecc-state 0/1` | 全链路 ECC 的开关 |
| 帮助 | `-h` / `--help` | — |

> [!warning] 三个容易被误用的开关
> **persistence mode** 关掉动态电源调整后，卡不会因为空闲降频，代价是待机功耗上升——适合"随时要跑"的训练机，不适合大规模共享集群。
> **op-mode 1（maintenance）** 会让设备**不可用**，是给换卡、刷固件前用的，不是性能模式。
> **功耗墙**（`--set-board-power-limit`，属于 `misc` 子命令）不在这一页，但最常改，实际用法见 [[mx-tools]]。

> [!tip] 每个参数到底能设多大
> 这一页只回答了"有哪些开关"，没回答"取值范围是多少"。每个 `--set-` 的取值域、生效与失效时机、怎么验证设成功了、以及可以拿它做哪几组对照实验，整理在 [[mx-smi 功耗相关配置]]。

### 1.6 warmreset：软件救不回来时

`warmreset` 是"热复位"，比重新插拔轻，比重启驱动重。

| 功能 | 参数 |
| --- | --- |
| warmreset | `-r` 或 `--reset`，**需要先停止所有进程** |

适用场景（GPU 已经不能通过软件恢复）：

- 非显存坏页的**不可自动纠正的 RAS 错误**
- **MetaXLink 异常**，比如连接断开或降速
- 其它未知问题引起的卡异常、hang 机、不响应

| 服务器型号 | Warm Reset 功能 | 已知问题 |
| --- | --- | --- |
| H3C UniServer R5300 G6 | 支持 | 无 |

> [!warning] 两个必须知道的行为
> 一，**warmreset 某一张 GPU 时，与它有 MetaXLink 互联的其它 GPU 会自动一起 warmreset**——因为它打断的是链路，不是单卡。
> 二，执行前必须停掉占用该卡的所有进程，否则复位不干净。所以标准动作是：`mx-smi --show-process` 确认无占用 → 复位 → 再 `mx-smi -L` 验证回到 Available。

### 1.7 三个通用参数：-i / -l / -o

这三个参数对几乎所有 `--show-xxx` 都生效，是"把一次性快照变成监控"的关键。

```shell
# 设备列表
mx-smi -L
```

```text
mx-smi  version: 2.3.1
GPU#0    MXC500    0000:0e:00.0    Available (UUID: GPU-2f8ab36b-882a-0248-494e-0da5d8ae9698)
GPU#1    MXC500    0000:11:00.0    Available (UUID: GPU-b07ccec3-877b-2510-5064-a21df11587b0)
GPU#2    MXC500    0000:32:00.0    Available (UUID: GPU-f75d8fdc-cd43-b710-e1cf-a984ff9d21b0)
```

驱动缺失时的样子（同一个命令，不同结果）：

```text
mx-smi  version: 2.2.8
GPU#0    MXC500    0000:01:00.0    Not Available(MetaX Kernel Driver Not Found)
```

| 参数 | 含义 | 支持的写法 |
| --- | --- | --- |
| `-i`, `--index` | 指定卡 | `-i0`、`-i 0,3,5`、`-i 1-3,6`、`-i all`（`--die` 可进一步指定 die，MCM 部分功能支持） |
| `-l`, `--loop` | 持续显示，间隔单位 **ms** | `-l 1000` 表示每 1000ms 刷新一次 |
| `-o`, `--output` | 结果以 **CSV** 写到指定文件 | `-o test.csv` |

组合起来就是一条持续采集命令：

```shell
# 把设备 0、2 的温度和使用率，每 500ms 采一次，写进 test.csv
mx-smi --show-temperature --show-usage -l 500 -i 0,2 -o test.csv
```

> [!important] 编号从哪来
> 卡按 **BDF id**（如 `0000:17:00.0`）的顺序排列，编号 0、1、2……这个编号就是 `-i` 用的编号。所以 `-i` 的稳定前提是 **BDF 不变**——换槽位、换机器后编号可能整体平移，脚本里写死 `-i 0` 是有风险的。

### 1.8 子命令地图

除了 `--show` / `--set`，`mx-smi` 还有一层子命令，按用途分成十类：

```mermaid
flowchart TB
  M["mx-smi"]
  M --> T1["topo<br/>拓扑"]
  M --> T2["mxkl<br/>MetaXLink"]
  M --> T3["vm<br/>硬切分"]
  M --> T4["sgpu<br/>软切分"]
  M --> T5["misc<br/>小工具"]
  M --> T6["om<br/>光模块"]
  M --> T7["eth<br/>以太"]
  M --> T8["cxl"]
  M --> T9["ras<br/>可靠性"]
  M --> T10["dmon<br/>持续监控"]
```

| 子命令 | 中文 | 典型用途 |
| --- | --- | --- |
| `topo` | 拓扑 | 看 GPU 与 GPU、GPU 与网卡之间的链路类型 |
| `mxkl` | MetaXLink | 卡间高速互联的状态与统计 |
| `vm` | 硬切分 | 以整卡/整 die 为单位切分给不同用户 |
| `sgpu` | 软切分 | 以更细颗粒度（最小 1%）切分 |
| `misc` | 小工具 | 功耗墙、风扇、各种零散设置，实例见 [[mx-tools]] |
| `om` | 光模块 | 光模块的型号、温度、收发功率 |
| `eth` | 以太 | 网口状态 |
| `cxl` | CXL | CXL 设备信息 |
| `ras` | 可靠性 | 错误计数与 RAS 事件 |
| `dmon` | 持续监控 | 类似 `nvidia-smi dmon`，按秒滚动输出 |

> [!tip] 硬切分与软切分是两条不同的路
> `vm` 切的是**物理资源**（按 die 分），隔离彻底、不能超卖；`sgpu` 切的是**调度层面**（最小 1% 颗粒度），灵活但依赖上层配合。选哪个取决于你要的是"物理隔离"还是"利用率"。

### 1.9 topo：看懂卡与卡、卡与网卡的距离

带宽测试之前必须先看拓扑，因为**同样两张卡，走 MetaXLink 和走 PCIe 差一个数量级**。

```shell
mx-smi topo -m    # GPU 拓扑
mx-smi topo -n    # GPU + 网卡拓扑
mx-smi topo -h    # 子命令帮助
```

#### 1.9.1 四种距离：PIX / PXB / PHB / SYS

```mermaid
flowchart TB
  CPU["CPU1"] --- RC["Root Complex"]
  RC --- MEM["Memory"]
  RC --- HB["Host Bridge"]
  HB --- SW1["PCIe Switch A"]
  HB --- SW2["PCIe Switch B"]
  SW1 --- G1["GPU1"]
  SW1 --- G2["GPU2"]
  SW1 --- EP1["PCIe Endpoint"]
  SW2 --- G3["GPU3"]
  SW2 --- SW3["PCIe Switch C"]
  SW3 --- G4["GPU4"]
  SW3 --- EP2["PCIe Endpoint"]
  G1 -.->|"PIX：同一 Switch 下"| G2
  G3 -.->|"PXB：跨 Switch，但不过 Host Bridge"| G4
  G1 -.->|"PHB：跨 Host Bridge"| G4
```

| 链路类型 | 全称/含义 | 距离 | 相对带宽 |
| --- | --- | --- | --- |
| `X` | Self，自己到自己 | 0 | — |
| `PIX` | 经过**至多一个** PCIe bridge | 最近 | 最高 |
| `PXB` | 经过**多个** PCIe bridge，但**不跨** Host Bridge | 近 | 高 |
| `PHB` | 经过 PCIe Host Bridge（通常就是 CPU） | 中 | 中 |
| `NODE` | 跨 Host Bridge，但在**同一 NUMA 节点**内 | 较远 | 较低 |
| `SYS` | 跨 NUMA 节点，走 PCIe + SMP 互联（QPI/UPI） | 最远 | 最低 |
| `MX` | 走 **MetaXLink** | 专用高速链路 | 远高于以上 |
| `ETH` | 走以太网 | 网络 | 取决于网卡 |
| `NA` | 未知 | — | — |

#### 1.9.2 SYS：跨 socket 的那一段

```mermaid
flowchart LR
  subgraph S1["Socket 1"]
    C1["CPU1"] --- R1["Root Complex"] --- M1["Memory"]
    R1 --- P1["GPU1 / GPU2 / GPU3 / GPU4"]
  end
  subgraph S2["Socket 2"]
    C2["CPU2"] --- R2["Root Complex"] --- M2["Memory"]
    R2 --- P2["GPU5 / GPU6 / GPU7 / GPU8"]
  end
  C1 <-->|"QPI / UPI（SYS 级的代价所在）"| C2
  P1 -.->|"跨 socket 访问：先过 QPI 再到对端 RC"| P2
```

> [!important] 这张图的三条实用结论
> **一，同 socket 内的卡优先配对**：`PIX`/`PXB` 能做的通信，别让它落到 `SYS`。
> **二，进程要绑 NUMA**：这就是 `mx-smi topo -n` 输出里 `Node Affinity` 与 `CPU Affinity` 两列的意义——告诉你"这张卡属于哪个 NUMA 节点、对应哪些 CPU 核"，绑对了才不会被跨 socket 访问拖慢。
> **三，MetaXLink（`MX`）优先级最高**：输出的矩阵里只要出现 `MX`，这段通信就走专用链路，不该再去优化 PCIe。

#### 1.9.3 怎么读那张矩阵

`mx-smi topo -n` 的输出是一张对称矩阵：**行是源设备，列是目标设备，格子里是两者之间最短路径的类型**；对角线全是 `X`；右侧还有 `Node Affinity` / `CPU Affinity` 两列。

```text
Device  link type matrix
              GPU0    GPU1    GPU2    NIC0    NIC1  ...  Node Affinity  CPU Affinity
GPU0           X      PXB     PXB     PXB     PXB   ...        0          0-39,80-119
GPU1          ...      X      ...     ...     ...   ...        0          0-39,80-119
GPU2          ...     ...      X      ...     ...   ...        0          0-39,80-119
...

Legend:
  X    = Self
  SYS  = Connection traversing PCIe as well as the SMP interconnect between NUMA nodes (e.g., QPI/UPI)
  NODE = Connection traversing PCIe as well as the interconnect between PCIe Host Bridges within a NUMA node
  PHB  = Connection traversing PCIe as well as a PCIe Host Bridge (typically the CPU)
  PXB  = Connection traversing multiple PCIe bridges (without traversing the PCIe Host Bridge)
  PIX  = Connection traversing at most a single PCIe bridge
  MX   = Connection traversing MetaXLink
  ETH  = Connection traversing Eth
  NA   = Connection type is unknown

NIC Legend:
  NIC0: mlx5_0
  NIC1: mlx5_1
  NIC2: bnxt_re0
  NIC3: bnxt_re1
```

> [!note] 关于这张示例矩阵
> 这里只保留一行填了值以示格式，其余用省略号代替——矩阵的实际取值随槽位、交换机、网卡位置而变，实机请直接跑 `mx-smi topo -n`。**图例才是这份输出里最该记住的部分**：`PXB`、`PIX` 这些缩写不查图例基本猜不出，而它们直接决定你该期待多高的带宽。

---

## 2 探索 GPU 的机制性能：mxvs

`mxvs`（Validation Suite）是验证套件，思路是"给硬件出题"：算力题、带宽题、压力题。

### 2.1 一张子命令地图

```mermaid
flowchart LR
  M["mxvs"]
  subgraph CORE["课件红框：常用"]
    direction TB
    C1["ops<br/>算力"]
    C2["pcie<br/>PCIe 带宽"]
    C3["metaxlink<br/>卡间带宽"]
    C4["memory<br/>HBM 带宽"]
    C5["p2p<br/>点对点带宽"]
    C6["stress<br/>压力测试"]
  end
  subgraph AUX["辅助"]
    direction TB
    A1["dashboard<br/>GPU 监控面板"]
    A2["devices<br/>CPU/GPU 信息"]
    A3["eye<br/>PCIe/MetaXLink 眼图"]
    A4["om<br/>光模块测试"]
    A5["ffmpeg<br/>编解码性能"]
  end
  M --> CORE
  M --> AUX
```

| 子命令 | 说明 |
| --- | --- |
| `ops` | MetaX GPU 算力验证（compute power） |
| `pcie` | PCIe 相关验证，含单向带宽 |
| `metaxlink` | MetaXLink 相关验证 |
| `memory` | 显存（HBM）相关验证 |
| `p2p` | 点对点带宽验证 |
| `stress` | MetaXLink / vpud / vpue / xcore 压力验证 |
| `dashboard` | MetaX GPU Monitor |
| `devices` | 显示 CPU 与 GPU 信息 |
| `eye` | PCIe / MetaXLink 眼图 |
| `om` | 光模块测试 |
| `ffmpeg` | 编解码性能测试 |

### 2.2 算力测试：ops

```shell
mxvs ops
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--blas` | 否 | 通过 gemm 矩阵乘的方式计算算力值 |
| `-d`, `--devices` | 否 | 选择测试设备，默认所有设备 |
| `-m`, `--models` | 否 | 选择测试对象精度，**默认测试所有精度** |
| `--mode` | 否 | 选择矩阵填充的数据：`0` 全 0 矩阵（默认）、`1` 随机值 sin/cos 处理、`2` 随机值 |
| `-i`, `--iteration` | 否 | 测试遍历次数，默认 10000 |
| `--bref` | 否 | 仅显示测试结果，不显示 MetaX GPU 基本信息 |
| `--json` | 否 | 结果以 JSON 格式输出到指定文件 |
| `--monitor-log` | 否 | 监控测试期间出现的 kernel 报错 |

> [!important] 课件标注的两个关键点
> **多卡并行计算**：`-d all`（默认）会同时压所有卡，测出来的是整机算力，不是单卡。
> **`--mode` 决定功耗**：`mode=1`（sin/cos）功耗最高，`mode=0`（全 0 矩阵）功耗最低。原因是全 0 矩阵的数据有强规律性，能命中硬件的零值/短路优化，算得快、功放小——所以**测峰值功耗要用 mode=1，测峰值算力要注意 mode 选择**。

`-m` 默认测所有精度，这一点在写报告时很重要：**别只报一个数字**，FP32 / TF32 / FP16 / FP8 各是多少，才说明"这卡在各精度下的真实上限"。

### 2.3 带宽测试：三层链路各测一遍

带宽不是一个数，而是一组数——**HBM、MetaXLink、PCIe 三段各有各的上限**，任何一段不够都会成为瓶颈。

| 测什么 | 命令 | 对应物理链路 | 典型量级关系 |
| --- | --- | --- | --- |
| 显存带宽 | `mxvs memory benchmark` | HBM ↔ 计算单元 | 最高 |
| 卡间带宽 | `mxvs metaxlink benchmark` | GPU ↔ GPU（MetaXLink） | 次高 |
| 点对点带宽 | `mxvs p2p` | 任意 GPU ↔ GPU（可能是 PCIe） | 取决于拓扑 |
| 主机-设备带宽 | `mxvs pcie benchmark unidirection` | GPU ↔ Host（PCIe） | 相对最低 |

#### 2.3.1 PCIe 单向带宽（H2D / D2H）

```shell
mxvs pcie benchmark unidirection
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--pre-malloc` | 否 | 数据搬运前，完成所有设备的显存申请 |
| `--src-devices` | 否 | 选择测试 **D2H** 的 GPU 设备 |
| `--dst-devices` | 否 | 选择测试 **H2D** 的 GPU 设备 |
| `-s`, `--data-sizes` | 否 | 传输数据大小，支持 KB/MB/GB，默认 **7GB** |
| `--cpu-cores` | 否 | 设置 CPU 亲和度 |
| `--no-check` | 否 | 不再检查搬运的数据 |
| `--bref` / `--json` / `--monitor-log` | 否 | 同 ops |

> [!tip] 为什么要 `--cpu-cores`
> PCIe 拷贝是"CPU 侧发起、DMA 执行"。CPU 亲和度没绑好，拷贝线程被调度到远端 NUMA 节点，测出来的就不是链路极限而是内存访问开销。**这和大流量网卡测试绑核是同一个道理。**

#### 2.3.2 MetaXLink 带宽

```shell
mxvs metaxlink benchmark
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--devices` | **是** | 选择测试的设备，默认所有设备 |
| `-s`, `--data-sizes` | 否 | 传输数据大小，默认 7GB |
| `-m`, `--mode` | 否 | 数据搬运算模式：`egress`（默认）、`ingress` |
| `--bref` / `--json` / `--monitor-log` | 否 | 同 ops |

> [!important] egress 与 ingress 不是同一个方向
> **egress（近读远写）**：kernel 的发起者把数据**发送到**远端设备。
> **ingress（远读近写）**：kernel 的发起者**从**远端设备**获取**数据。
> 一个是写出去，一个是读回来。两者带宽通常不对称，报告里要分开写，不能只报"MetaXLink 带宽 = X"。

#### 2.3.3 HBM 显存带宽

```shell
mxvs memory benchmark
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--kernel-copy` | 否 | 通过读写方式计算带宽，**默认为只读** |
| `--devices` | 否 | 选择测试设备，默认所有设备 |
| `--bref` / `--json` / `--monitor-log` | 否 | 同 ops |

只读与读写的差别，是这一节最该记住的对照：

| | 只读 | 读写 |
| --- | --- | --- |
| 做什么 | 只读取设备显存上的数据 | 把设备上一块显存的数据搬运到另一块显存上 |
| 带宽 | **更高** | 约为只读 case 的 **87.95%** |
| 计算公式 | 带宽 = 读取的数据 / 总耗时 | 带宽 = （读取 + 写入）的数据 / 总耗时 |
| 测试数据量 | 10GB | 10GB |

> [!note] 为什么读写一定比只读慢
> 只读是单向流；读写要同时读写 HBM，读写切换与 bank 冲突会吃掉一部分效率，所以 87.95% 这个比例是硬件特性决定的，不是跑分没跑好。**报告里引用 HBM 带宽时必须注明是哪个 case**，否则数字没有可比性。

#### 2.3.4 P2P 带宽与自定义模式

```shell
mxvs p2p
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--src-devices` | 是 | 选择测试源设备 |
| `--dst-devices` | 是 | 选择测试目的设备 |
| `-m`, `--mode` | 否 | 数据搬运模式：`egress`、`ingress` |
| `--unidirection` | 否 | 测试单向带宽 |
| `--no-check` | 否 | 不再检查搬运的数据 |
| `--filter-topo-type` | 否 | 只测指定链路类型：`pcie`、`metaxlink`（`eth` 下个版本支持） |
| `--force` | 否 | 无视链路不通，尝试进行带宽打流 |
| `--bref` / `--json` / `--monitor-log` | 否 | 同 ops |

自定义模式另有一组参数（自定义模式下 `--pre-malloc` 是**必须**的）：

| 参数 | 描述 |
| --- | --- |
| `--pre-malloc` | 自定义测试模式必须，数据搬运前完成所有设备的显存申请 |
| `--parallel` | 进行一对多、多对一、多对多测试（需与 `--unidirection` 组合使用） |
| `-i`, `--iteration` | 设置测试遍历次数 |
| `--link` | 针对 MetaXLink 互联的设备选择链路：`pcie` 只走 PCIe 打流；`all` 同时走 PCIe 与 MetaXLink（该参数在 help 信息中隐藏） |

三种并行模式的命令形态：

```shell
# 一对多：0 号卡发，1/2/3 号卡收
mxvs p2p --src-devices 0 --dst-devices 1,2,3 --pre-malloc --parallel --unidirection

# 多对一：1/2/3 号卡发，0 号卡收
mxvs p2p --src-devices 1,2,3 --dst-devices 0 --pre-malloc --parallel --unidirection

# 多对多：0,1 发，1,2 收
mxvs p2p --src-devices 0,1 --dst-devices 1,2 --pre-malloc --parallel --unidirection
```

> [!important] `--filter-topo-type` 与第 1.9 节是同一件事
> 先用 `mx-smi topo -n` 看出两张卡之间是 `MX` 还是 `PXB`，再用 `--filter-topo-type metaxlink` 只测 MetaXLink，或 `pcie` 只测 PCIe。**拓扑决定"应该走哪条路"，p2p 验证"实际走了哪条、跑多快"**——这两步必须成对做，否则测出来的带宽无法解释。

### 2.4 压力测试：XCore 与 MetaXLink

压力测试回答的不是"多快"，而是"**能扛多久、会不会出错、会不会降频**"。

#### 2.4.1 XCore：算力压力

```shell
mxvs stress --xcore
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--xcore-devices` | 否 | 选择压力测试的设备，默认所有设备 |
| `--duration` | 否 | 压力测试时长，格式 `hh:mm` |
| `--pulse` | 否 | 脉冲测试开关 |
| `--panels` | 否 | 选择展示的仪表盘，默认全部：`0` 设备列表、`1` 板卡功耗、`2` 使用率、`3` metaxlink 实时速率 |
| `--monitor-log` | 否 | 监控期间出现的 kernel 报错 |

> [!note] 压力来源
> 课件注明：XCore 压力通过 **mcblasgemm 持续进行矩阵乘计算**。所以它压的是计算单元与供电，不是访存——要压显存得用 `memory` 相关测试反复跑。

#### 2.4.2 MetaXLink：链路压力

```shell
mxvs stress --metaxlink
```

| 参数 | 必填 | 描述 |
| --- | --- | --- |
| `--metaxlink-mode` | 否 | `0` 使用 xcore 打流；`1` x16 链路用 xcore 打流、x8 链路用 dma 打流（**默认**）；`2` 使用 dma 打流 |
| `--duration` | 否 | 时长，格式 `hh:mm` |
| `--pulse` | 否 | 脉冲测试开关 |
| `--panels` | 否 | 同 XCore |
| `--monitor-log` | 否 | 同 XCore |

> [!tip] mode 的取舍
> `xcore` 打流靠算力生成流量，占用计算单元；`dma` 打流由拷贝引擎生成流量，不占算力但可能压不满链路。默认的 `1` 是折中：宽链路用 xcore 压满，窄链路用 dma 保持稳定。**要测"链路极限"用 `0`，要测"纯链路不干扰计算"用 `2`。**

### 2.5 三个通用输出参数

`mxvs` 各子命令都带这三个参数，写报告时几乎必用：

| 参数 | 作用 | 什么时候用 |
| --- | --- | --- |
| `--bref` | 只显示测试结果，不显示 GPU 基本信息 | 批量跑、结果要贴进表格时 |
| `--json` | 结果以 JSON 输出到指定文件 | 要二次分析、画曲线、做基线比对时 |
| `--monitor-log` | 监控测试期间出现的 kernel 报错 | 压力测试与长时间跑必开 |

---

## 3 落地：一次完整的验收流程

### 3.1 实操材料

课件给出的实操入口：

```text
https://gitee.com/metax-maca/metax-edu/blob/master/Teacher/01_Foundation/01_Common/MU0104A/README.md
```

### 3.2 从开机到出报告

把两章工具串成一条固定动作，顺序不要打乱——**每一步都是下一步的前提**：

```mermaid
flowchart LR
  S1["mx-smi -L<br/>确认卡在线、驱动正常"] --> S2["mx-smi<br/>看功耗温度利用率基线"]
  S2 --> S3["mx-smi topo -n<br/>链路类型与 NUMA 归属"]
  S3 --> S4["mxvs ops<br/>各精度算力"]
  S4 --> S5["mxvs memory / pcie / metaxlink / p2p<br/>各层带宽"]
  S5 --> S6["mxvs stress<br/>压 30~60 分钟"]
  S6 --> S7["mx-smi --show-clk-tr / --show-dpm<br/>复核有无降频"]
  S7 --> S8["报告：算力 / 带宽 / 温度功耗 / 异常项"]
```

| 步骤 | 判据 | 不通过时查什么 |
| --- | --- | --- |
| 1 卡在线 | 全部 `Available` | 驱动（`Not Available`）、`warmreset`、整机 |
| 2 基线状态 | 空闲时利用率≈0、温度正常 | 是否有残留进程（`--show-process`） |
| 3 拓扑 | 卡间出现 `MX`、NUMA 归属合理 | 槽位与网卡配对方式 |
| 4 算力 | 各精度接近规格值 | `--show-clk-tr` 是否 Over Power / Over Temperature |
| 5 带宽 | 各层达到预期量级 | `--filter-topo-type` 确认走的是哪条链路 |
| 6 压力 | 无 kernel 报错、无降频、温度稳定 | 散热、功耗墙、`--monitor-log` |
| 7 复核 | 压测后仍无异常 | RAS 计数、MetaXLink 状态 |

> [!important] 这一讲的真正主线
> `mx-smi` 是**静态读数**，`mxvs` 是**动态出题**，两者必须成对使用：只有在"知道拓扑、知道频率、知道功耗墙"的前提下，测出来的带宽和算力才有解释力。单独给一个 TFLOPS 数字，是没有意义的。

---

## 附 A：命令速查

| 目的 | 命令 |
| --- | --- |
| 看卡与驱动 | `mx-smi -L` |
| 完整快照 | `mx-smi` |
| 温度 + 使用率 | `mx-smi --show-temperature --show-usage` |
| 降频原因 | `mx-smi --show-clk-tr` |
| 性能级别 | `mx-smi --show-dpm cur` / `--show-dpm all` |
| 持续采集到 CSV | `mx-smi --show-temperature --show-usage -l 500 -i 0,2 -o test.csv` |
| 开持续模式 | `mx-smi --set-persistence-mode 1` |
| 热复位 | `mx-smi -r`（先停进程） |
| 拓扑 | `mx-smi topo -m` / `mx-smi topo -n` |
| 算力 | `mxvs ops` |
| HBM 带宽 | `mxvs memory benchmark` |
| PCIe 单向带宽 | `mxvs pcie benchmark unidirection` |
| MetaXLink 带宽 | `mxvs metaxlink benchmark` |
| P2P 带宽 | `mxvs p2p --src-devices 0 --dst-devices 1` |
| 算力压力 | `mxvs stress --xcore --duration 00:30` |
| 链路压力 | `mxvs stress --metaxlink --duration 00:30` |

## 附 B：概念速查

| 术语 | 一句话定义 |
| --- | --- |
| mx-smi | 系统管理接口，读状态（`--show`）、改状态（`--set`）、看拓扑（`topo`） |
| mxsml | mx-smi 底层的 C API 库，向上给命令行、向下问 KMD |
| KMD | 内核态驱动，通过 Sysfs / ioctl 与 mxsml 交互、通过 PCIe Mailbox 与固件交互 |
| BDF | 总线:设备.功能 地址，决定 `-i` 的卡编号顺序 |
| P-state | 功耗-性能档位（Perf 字段，如 P0/P7/P9） |
| persistence mode | 持续模式，关闭大部分动态电源调整，避免空闲降频 |
| DPM | 动态电源管理，按 xcore/mc/soc 等域各自给级，级越高频率越高 |
| clk-tr | clock throttle，降频原因；`Idle` 属正常，`Over Power`/`Over Temperature` 才是故障 |
| warmreset | 热复位，处理 RAS 错误、MetaXLink 异常、hang 机；会连带复位互联的卡 |
| topo | 拓扑；链路类型 X/PIX/PXB/PHB/NODE/SYS/MX/ETH/NA 表示两卡距离 |
| NUMA Affinity | 卡所属 NUMA 节点与对应 CPU 核，决定绑核与内存分配策略 |
| 硬切分 / 软切分 | `vm` 按物理资源切（隔离好）；`sgpu` 按调度切（最小 1%，灵活） |
| mxvs | 验证套件，出算力题（ops）、带宽题（pcie/metaxlink/memory/p2p）、压力题（stress） |
| egress / ingress | 卡间搬运的两个方向：近读远写 / 远读近写，带宽不对称 |
| 只读 / 读写带宽 | HBM 测试的两种 case，读写约为只读的 87.95% |

DPM挡位可调（综合电压和频率）：
mx-smi --set-dpm-max xcore,13 -i 0 
mx-smi --show-dpm-max -i 0 # 回读 
mx-smi --show-dpm cur -i 0 # 看当前是否真停在第 13 级

 ① 功耗墙：唯一能写数字的 
 mx-smi misc --set-board-power-limit 200 -i 0 
 mx-smi misc --show-board-power-limit -i 0 # 回读 current limit ← 确认变 200 
 ② 电源模式：2 档开关，High 会抬高电压 mx-smi --set-power-mode 1 -i 0 mx-smi --show-power-mode -i 0 # 回读 Normal / High # 
 ③ DPM 上限：按 IP 封顶，一次只能写一个 IP，必须带 -i，需 root mx-smi --set-dpm-max xcore,13 -i 0 mx-smi --show-dpm-max -i 0 # 回读上限 mx-smi --show-dpm cur -i 0 # 回读当前落在第几级 # ④ 持久模式：0/1 开关，空闲要不要掉级 mx-smi --set-persistence-mode 1 -i 0 mx-smi --show-persistence-mode -i 0