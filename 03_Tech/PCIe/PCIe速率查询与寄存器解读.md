# PCIe 速率查询与寄存器解读 V2

> 适用：Linux 下查任意 PCIe 链路（RC 根端口 / EP 端点）的能力、目标、实际速度。
> 示例数据取自 `10.16.10.58`（Meteor Lake + 沐曦 N300-U）。

**按需求阅读**：[查当前速率](#3-查询命令三种任选) · [解码十六进制](#5-原始值怎么读) · [看调优实测与回滚](#10-调优改目标速度含实测对照)

---

## 1. 三个速度，先分清

| 名称 | 寄存器 | 偏移 | 含义 | 谁决定 |
|---|---|---|---|---|
| 支持的最大速度 | LnkCap | `CAP_EXP+0x0C` | 硬件能做多快 | 芯片设计，改不了 |
| 目标速度 | LnkCtl2 | `CAP_EXP+0x30` | 协商时要求跑多快 | BIOS / 驱动，**可写** |
| 当前速度 | LnkSta | `CAP_EXP+0x12` | 现在实际跑多快 | 训练结果 |

```mermaid
graph LR
    A["LnkCap<br/>本端能力"] --> D["链路训练"]
    B["LnkCap<br/>对端能力"] --> D
    C["LnkCtl2<br/>下游端口目标"] --> D
    D --> E["LnkSta<br/>当前速度"]
    F["信号质量<br/>转接板/线缆"] --> D
```

先核对同一跳两端的能力和下游端口目标，再看训练结果。经过 Switch 时，每一跳单独判断。

---

## 2. 先定位设备地址

地址格式 `dddd:bb:dd.f`，四段都是十六进制：

```
0000:00:01.0
└──┘ └┤ └┤ └┤
domain bus dev func
```

| 地址 | bus | dev | 是什么 |
|---|---|---|---|
| `00:00.0` | 00 | 00 | Host Bridge |
| `00:01.0` | 00 | 01 | **根端口（RC 侧）**，查主板能力看这里 |
| `01:00.0` | 01 | 00 | 挂在该端口下的 EP（GPU） |

**易错点**：`00:01.0` 的 `01` 是 device 号，`01:00.0` 的 `01` 是 bus 号，不是同一个东西。

用树形结构确认层级，方括号即下游 bus 号：

```
-[0000:00]-+-00.0  Host Bridge
           +-01.0-[01]----00.0  GPU        ← 根端口 00:01.0 → 下游 bus 01 → 设备 01:00.0
           +-06.0-[02]----00.0  NVMe       ← 根端口 00:06.0 → 下游 bus 02 → 设备 02:00.0
```

```bash
lspci -tv                          # 树形，最直观
sudo lspci -vv -s 00:01.0 | grep 'Bus:'   # primary=00, secondary=01
```

---

## 3. 查询命令（三种，任选）

### 3.1 sysfs —— 不用 root，但缺目标速度

```bash
cat /sys/bus/pci/devices/0000:01:00.0/{max_link_speed,max_link_width,current_link_speed,current_link_width}
```

| sysfs 文件 | 对应 |
|---|---|
| `max_link_speed` / `max_link_width` | LnkCap |
| `current_link_speed` / `current_link_width` | LnkSta |
| *(无)* | **LnkCtl2 目标速度没有对应文件** |

### 3.2 lspci —— 需 root，可读性最好

```bash
sudo lspci -vv -s 00:01.0 | grep -E 'LnkCap:|LnkSta:|LnkCtl2:'
```

```
LnkCap : Speed 8GT/s, Width x8
LnkSta : Speed 2.5GT/s, Width x8
LnkCtl2: Target Link Speed: 2.5GT/s
```

建议使用 `-vv`。字段显示取决于设备和配置空间读取权限，信息不全时用 `sudo`。

### 3.3 setpci —— 最准，脚本友好

```bash
sudo setpci -s 00:01.0 CAP_EXP+0x0c.l    # LnkCap   能力（32 bit）
sudo setpci -s 00:01.0 CAP_EXP+0x30.w    # LnkCtl2  目标（16 bit）
sudo setpci -s 00:01.0 CAP_EXP+0x12.w    # LnkSta   当前（16 bit）
```

---

## 4. setpci 命令语法详解

以调优时用的这条命令为例，逐段拆开：

```bash
sudo setpci -s 00:01.0 CAP_EXP+0x30.w=0003:000f
```

### 4.1 六个组成部分

```
sudo  setpci  -s 00:01.0  CAP_EXP+0x30  .w  =0003:000f
 │      │      │              │          │      │
 │      │      │              │          │      └─ 数据:掩码，只更新低 4 位
 │      │      │              │          └──────── 操作宽度：16 位
 │      │      │              └─────────────────── 寄存器位置
 │      │      └────────────────────────────────── 选择设备
 │      └───────────────────────────────────────── PCI 配置空间读写工具
 └──────────────────────────────────────────────── 提权（写 config space 需要 root）
```

| 片段             | 含义                           | 备注                                         |
| -------------- | ---------------------------- | ------------------------------------------ |
| `setpci`       | 直接读写 PCI config space 的命令行工具 | `lspci` 只能读，改必须用它                          |
| `-s 00:01.0`   | slot，选哪个设备                   | 等价 `0000:00:01.0`；也可 `-d 8086:7ecc` 按 ID 选 |
| `CAP_EXP+0x30` | 先定位 PCIe capability，再加偏移     | 见 4.2                                      |
| `.w`           | 按 16 位字操作                    | `.b` 字节 / `.w` 字 / `.l` 双字                 |
| `=0003:000f`   | 按数据:掩码写入；不带 `=` 为读           | 读会打印十六进制                                   |
| 无输出            | 正常写操作通常无输出                   | 看退出状态并读回验证                                 |

### 4.2 CAP_EXP 是什么

PCI Express Capability不在固定位置，而是挂在一条 **capability 链表**上：config space 的 `0x34` 存第一个 capability 的偏移，每个 capability 头部 2 字节含 `ID` 和 `next` 指针，串成链。

`CAP_EXP` 是 `setpci` 的内置符号，它会自己遍历链表找到 `ID = 0x10`（PCI Express capability）的那一项，以它为基址。所以：

```
CAP_EXP + 0x30  =  PCIe capability 起点 + 0x30  =  LnkCtl2
```

```
Config Space 0x34 ──► Cap 链表 ──► PCIe Cap (ID=0x10) ──+0x30──► LnkCtl2
```

**好处**：每台设备的绝对地址不同（本机是 `0x40`，别的板子可能是 `0xA0`），对实现 LnkCtl2 的端口，`CAP_EXP+0x30` 指向该寄存器。

验证基址：

```bash
sudo lspci -vv -s 00:01.0 | grep 'Express'
#   Capabilities: [40] Express (v2) Root Port (Slot+), MSI 00

sudo setpci -s 00:01.0 0x40.w
#   8010        ← 低字节 0x10 即 PCIe capability ID，高字节 0x80 是下一个 cap 的偏移
```

### 4.3 PCIe capability 内部偏移表

已实现的字段采用统一偏移，Slot、Root 和第二组寄存器的可用性取决于端口类型及 capability 版本（对应内核 `pci_regs.h` 的 `PCI_EXP_*` 定义）：

| 偏移 | 寄存器 | 宽度 | 用途 |
|---|---|---|---|
| `0x00` | Cap ID / Next | 2B | ID=0x10，Next 指向下个 cap |
| `0x02` | PCI Express Capabilities | 2B | 设备/端口类型 |
| `0x04` | Device Capabilities | 4B | MaxPayload 等 |
| `0x08` | Device Control | 2B | 错误上报使能等 |
| `0x0A` | Device Status | 2B | 错误状态 |
| **`0x0C`** | **Link Capabilities** | 4B | 最大速度/宽度 |
| **`0x10`** | **Link Control** | 2B | Retrain / Link Disable |
| **`0x12`** | **Link Status** | 2B | 当前速度/宽度 |
| `0x14` | Slot Capabilities | 4B | 插槽能力 |
| `0x18` | Slot Control | 2B | 电源/指示灯控制 |
| `0x1A` | Slot Status | 2B | 在位检测 |
| `0x1C` | Root Control | 2B | 根端口控制 |
| `0x20` | Root Status | 4B | PME 状态 |
| `0x24` | Device Capabilities 2 | 4B | 完成超时等 |
| `0x28` | Device Control 2 | 2B | ARI / AtomicOps |
| `0x2C` | Link Capabilities 2 | 4B | Supported Link Speeds 向量 |
| **`0x30`** | **Link Control 2** | 2B | **目标速度** |
| **`0x32`** | **Link Status 2** | 2B | 均衡完成状态 |

加粗四行就是平时最常用的。

### 4.4 为什么必须加 `.w`

| 后缀 | 宽度 | 适用 |
|---|---|---|
| `.b` | 8 位 | 单字节字段 |
| `.w` | 16 位 | LnkCtl / LnkSta / LnkCtl2 |
| `.l` | 32 位 | LnkCap / LnkCap2 |

LnkCtl2 是 16 位，用 `.w`。若误用 `.l`，会把相邻的 `0x32` LnkSta2（只读）一起写，可能影响相邻状态字段，应按寄存器宽度访问。

### 4.5 0x0003 的含义

```
0x0003 = 0000 0000 0000 0011
                          └┬┘
                     bit0-3 = 3 → 8 GT/s
```

| bit | 字段 | 写入值 | 说明 |
|---|---|---|---|
| 0–3 | **Target Link Speed** | **3** | 目标 8 GT/s（1=2.5, 2=5, 3=8, 4=16, 5=32） |
| 4 | Enter Compliance | 保留 | 合规测试控制 |
| 5 | HW Autonomous Speed Disable | 保留 | 控制硬件自主调速 |
| 6 | Selectable De-emphasis | 保留 | 去加重设置 |
| 7–9 | Transmit Margin | 保留 | 发送余量 |
| 10 | Enter Modified Compliance | 保留 | 合规测试控制 |
| 11 | Compliance SOS | 保留 | 合规测试控制 |
| 12–15 | Compliance Preset / De-emphasis | 保留 | 合规测试控制 |

`0003:000f` 只改目标速度。写前记录原始目标，写后读回验证。

### 4.6 写完为什么没变化

执行完这条命令，`LnkSta` 仍是 2.5 GT/s。因为 **Target Link Speed 只在"下次链路训练"时被读取**，它是意愿声明，不是即时指令。

要验证新目标，可在维护窗口、确认设备空闲且当前训练结束后，从下游端口请求重训（LnkCtl bit 5）。

```bash
sudo setpci -s 00:01.0 CAP_EXP+0x10.w=0020:0020
```

### 4.7 验证与回滚

```bash
# 验证写入
sudo setpci -s 00:01.0 CAP_EXP+0x30.w      # 应回 0003

# 回滚到 Gen1
sudo setpci -s 00:01.0 CAP_EXP+0x30.w=0001:000f &&
  sudo setpci -s 00:01.0 CAP_EXP+0x10.w=0020:0020
```

`0001` 是本例的原目标。现场应换成记录的原目标低四位。等待重训结束后读 `LnkSta`，验证实际速率和宽度。

### 4.8 常见报错

| 报错 | 原因 |
|---|---|
| `Cannot find device` | `-s` 地址写错，或该设备不存在 |
| `no such capability` | 设备没有 PCIe capability（老 PCI 设备） |
| `Permission denied` | 没加 sudo |
| `setpci: Cannot write` | 寄存器只读，或该位被硬件锁定 |

---

## 5. 原始值怎么读

### 5.1 位域布局

LnkCap（32 bit）和 LnkSta（16 bit）字段位置相同：

```
LnkSta = 0x1081
bit  15 14 13 12 11 10 │ 9  8  7  6  5  4 │ 3  2  1  0
      0  0  0  1  0  0 │ 0  0  1  0  0  0 │ 0  0  0  1
      └──── 状态位 ────┘ └─ 宽度 6 bit ──┘ └ 速度 4 bit┘
                              = 8              = 1
                          → x8              → 2.5 GT/s
```

| 字段 | bit | 掩码 | 取值 |
|---|---|---|---|
| 速度 | 0–3 | `v & 0x0F` | 见第 6 节编码表 |
| 宽度 | 4–9 | `(v >> 4) & 0x3F` | 1/2/4/8/16/32 |
| 其余 | 10+ | — | 状态位，一般不关心 |

LnkCtl2 只用低 4 位，取法同上：`v & 0x0F`。

### 5.2 字节序陷阱

`setpci` 输出的是**数值**（左高右低），寄存器在内存里是**小端**（低字节在低地址）：

```
数值  0x1081           内存  81 10
      ↑    ↑                 ↑  ↑
    高位   低位             +0  +1   ← byte0 是 0x81，写在数值右边
```

所以 **byte0 = 数值最右边两位**。宽度字段横跨 byte0 和 byte1（bit4–9），按字节硬切一定错，必须右移后掩码。

---

## 6. 实测算例

`10.16.10.58`，Meteor Lake PEG + 沐曦 N300-U。以下为**调优前快照**（改成 Gen3 后的对照见第 10 节）：

| 对象 | 寄存器 | 原始值 | 解码 | 结论 |
|---|---|---|---|---|
| RC `00:01.0` | LnkCap | `0x0c736083` | `&0xF=3`，`>>4&0x3F=8` | Gen3 x8 |
| RC `00:01.0` | LnkCtl2 | `0x0001` | `&0xF=1` | **目标 Gen1** |
| RC `00:01.0` | LnkSta | `0x3081` | `&0xF=1`，`>>4&0x3F=8` | Gen1 x8 |
| GPU `01:00.0` | LnkCap | `0x00436905` | `&0xF=5`，`>>4&0x3F=16` | Gen5 x16 |
| GPU `01:00.0` | LnkCtl2 | `0x0005` | `&0xF=5` | 目标 Gen5 |
| GPU `01:00.0` | LnkSta | `0x1081` | `&0xF=1`，`>>4&0x3F=8` | Gen1 x8（降级） |

**判读**：根端口支持 Gen3，当时目标为 Gen1。第 10 节改变根端口目标并重训后达到 Gen3 ×8，支持本例的低速与端口目标设置有关。

---

## 7. 编码与带宽速查

### 7.1 速度编码（LnkCap / LnkSta / LnkCtl2 通用）

| 值 | 速率 | 俗称 | 编码方式 |
|---|---|---|---|
| 1 | 2.5 GT/s | Gen1 | 8b/10b |
| 2 | 5.0 GT/s | Gen2 | 8b/10b |
| 3 | 8.0 GT/s | Gen3 | 128b/130b |
| 4 | 16 GT/s | Gen4 | 128b/130b |
| 5 | 32 GT/s | Gen5 | 128b/130b |

### 7.2 单向理论带宽

这里的有效值仅扣除线路编码开销。应用吞吐还受 TLP 等协议开销及负载影响。

| 配置 | 原始 | 有效 | 约 |
|---|---|---|---|
| Gen1 x8 | 20 Gb/s | 16 Gb/s | 2.0 GB/s |
| Gen3 x8 | 64 Gb/s | 63 Gb/s | 7.9 GB/s |
| Gen4 x8 | 128 Gb/s | 126 Gb/s | 15.8 GB/s |
| Gen5 x8 | 256 Gb/s | 252 Gb/s | 31.5 GB/s |
| Gen5 x16 | 512 Gb/s | 504 Gb/s | 63 GB/s |

`dmesg` 里的 `63.008 Gb/s available ... limited by 8.0 GT/s PCIe x8 link` 就是这张表算出来的。

---

## 8. RC 与 EP 的差异

| 项 | RC（根端口） | EP（端点） |
|---|---|---|
| lspci 显示类型 | `PCI bridge` | `Display controller` / `Network controller` … |
| 看哪个地址 | 上游 bridge，如 `00:01.0` | 设备本身，如 `01:00.0` |
| 字段位置 | 相同（PCIe capability） | 相同 |
| LnkCtl2 目标 | 由 BIOS 设，可改 | 由设备固件/驱动设 |
| 谁限制速度 | 常见是 RC 目标设低 | 常见是设备能力不足 |

**判读顺序**：确认这一跳的两端能力、下游端口目标和实际速率。如果能力及目标足够，继续检查固件策略、训练、均衡与 AER。

---

## 9. 无 lspci 时（裸机 EP）

如果 Orin 等设备运行在 EP 模式，优先从枚举它的主机侧读取其直连上游端口的 `LnkSta`。必须在 EP 本机查询时，先确认 SoC、控制器实例和 BSP，再按对应设备树绑定与 TRM 识别寄存器资源。设备树的 `reg` 是大端二进制单元，需结合 `reg-names`、父节点的 `#address-cells`、`#size-cells` 与地址映射解码。

若控制器提供 APPL 寄存器区，按 BSP 与 TRM 核对资源名称和链路状态字段。设备树节点的 unit address 本身不足以确定 APPL 基址。

---

## 10. 调优：改目标速度（含实测对照）

> 环境：`10.16.10.58`，Meteor Lake PEG + 沐曦 N300-U，RC 根端口 `00:01.0`。
> 目标：把卡在 Gen1 的链路拉到硬件上限 Gen3。

### 10.1 改前状态

```bash
sudo lspci -vv -s 00:01.0 | grep -E 'LnkCap:|LnkSta:|LnkCtl2:'
```

```
LnkCap : Port #12, Speed 8GT/s, Width x8        ← 能力 Gen3 x8
LnkSta : Speed 2.5GT/s, Width x8                ← 实际 Gen1 x8
LnkCtl2: Target Link Speed: 2.5GT/s             ← 目标只写了 Gen1
```

| 寄存器 | 原始值 | 解码 |
|---|---|---|
| LnkCap `0x0C` | `0c736083` | `&0xF=3` → **8 GT/s**；`>>4&0x3F=8` → x8 |
| LnkCtl2 `0x30` | `0001` | `&0xF=1` → **2.5 GT/s**（目标） |
| LnkSta `0x12` | `3081` | `&0xF=1` → 2.5 GT/s；`>>4&0x3F=8` → x8 |

判读：能力到 Gen3，目标卡在 Gen1，瓶颈明确。

### 10.2 操作步骤

命令各段的含义见第 4 节，这里只列执行顺序。

```bash
# 1. 记录原值（回滚用）
sudo setpci -s 00:01.0 CAP_EXP+0x30.w      # 0001
sudo setpci -s 00:01.0 CAP_EXP+0x10.w      # LnkCtl 原值

# 2. 目标速度改为 3 = 8GT/s
sudo setpci -s 00:01.0 CAP_EXP+0x30.w=0003:000f

# 3. 触发重训：LnkCtl bit5 Retrain，必须读改写
sudo setpci -s 00:01.0 CAP_EXP+0x10.w=0020:0020

# 4. 复查
sudo setpci -s 00:01.0 CAP_EXP+0x12.w
sudo lspci -vv -s 00:01.0 | grep -E 'LnkCap:|LnkSta:|LnkCtl2:'
```

### 10.3 改后状态（实测）

```
LnkCap : Speed 8GT/s, Width x8                  ← 能力不变
LnkSta : Speed 8GT/s, Width x8                  ← 已是 Gen3 x8
LnkCtl2: Target Link Speed: 8GT/s               ← 目标已生效
```

| 寄存器 | 改前 | 改后 | 变化 |
|---|---|---|---|
| LnkCap `0x0C` | `0c736083` | `0c736083` | 不变（硬件能力） |
| LnkCtl2 `0x30` | `0001` | `0003` | 目标 Gen1 → **Gen3** |
| LnkSta `0x12` | `3081` | `7083` | 实际 Gen1 → **Gen3** |

### 10.4 结果对照

| 项目 | 改前 | 改后 | 提升 |
|---|---|---|---|
| 链路速度 | 2.5 GT/s (Gen1) | 8.0 GT/s (Gen3) | 3.2× |
| 链路宽度 | x8 | x8 | — |
| 有效带宽 | 16 Gb/s ≈ 2.0 GB/s | 63 Gb/s ≈ 7.9 GB/s | **3.9×** |

### 10.5 LnkSta 位变化

```text
改前  0x3081 = 0011 0000 1000 0001
改后  0x7083 = 0111 0000 1000 0011
异或  0x4002 = 0100 0000 0000 0010
```

速率编码从 1 变为 3，宽度保持 ×8。bit 14 新置位，属于带宽管理事件。

| LnkSta 位 | 名称 | 判读 |
| --- | --- | --- |
| 11 | Link Training | 在实现该位的端口上，用于观察训练状态 |
| 12 | Slot Clock Configuration | 反映时钟配置 |
| 13 | Data Link Layer Link Active | 在支持 DLL Link Active Reporting 的端口上反映数据链路层状态 |
| 14 | Link Bandwidth Management Status（LBMS） | 带宽管理事件，软件请求重训也可能置位 |
| 15 | Link Autonomous Bandwidth Status（LABS） | 自主带宽变化事件 |

位域和重训行为可对照 [Linux PCI 寄存器定义](https://github.com/torvalds/linux/blob/master/include/uapi/linux/pci_regs.h) 与 [Linux PCI 重训实现](https://github.com/torvalds/linux/blob/master/drivers/pci/pci.c)。

### 10.6 持久化

运行期写入可能在重启、复位或驱动重新初始化后被覆盖。

1. **BIOS/UEFI**：优先检查 PEG 端口的 Link Speed，常见选项为 `Gen3` 或 `Auto`。菜单因机型而异，设置后冷启动复查。
2. **systemd**：固件没有选项时，可用 oneshot 服务调用第 10.2 节的操作脚本。将设备身份检查、空闲检查、掩码写入、等待训练与结果验证都放进脚本。将服务排在设备可用之后、依赖 GPU 的业务之前。
3. **udev**：可在设备事件到达时触发 systemd 服务，由服务执行检查与重训。

下面是 systemd 单元骨架。`pcie-speed-apply` 由现场部署，封装第 10.2 节的检查、操作和复查。

```ini
# /etc/systemd/system/pcie-speed.service
[Unit]
Description=Apply validated PEG link speed

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/pcie-speed-apply

[Install]
WantedBy=multi-user.target
```

### 10.7 稳定性验证

提速后最先暴露的是信号误码，跑一段时间再查：

```bash
sudo dmesg | grep -iE 'aer|corrected|bad tlp|replay'
sudo lspci -vv -s 01:00.0 | grep -A2 'Correctable'
```

`CESta` 的 `RxErr` / `BadTLP` / `Replay Timer Timeout` 若在变更后持续增长，进一步检查链路与设备，必要时回滚后对照重测。

### 10.8 三个坑

| 坑 | 后果 | 正确做法 |
|---|---|---|
| `LnkCtl` 覆盖写成 `0x0020` | 清掉 ASPM / RCB / Common Clock 等位 | 掩码写 `0020:0020` |
| 目标速度超过 LnkCap | 无效，最多到能力上限 | 先读 LnkCap 确认天花板 |
| retrain 时设备正在跑业务 | 链路瞬断，业务报错 | 先确认无人使用 |

改完顺手确认 `CommClk` 没被写坏：

```bash
sudo lspci -vv -s 00:01.0 | grep 'LnkCtl:'
# 与变更前对照，保持原有 Common Clock 配置
```

**一句话总结**：能力（LnkCap）定天花板，目标（LnkCtl2）定要求，实际（LnkSta）是两者协商的结果。改目标能补齐差距，但跨不过天花板，持久设置优先使用 BIOS 或平台固件。

---

## 11. 批量巡检

批量获取所有可读 PCIe 设备的当前速率和宽度。

```bash
printf '%-13s %-14s %s\n' BDF SPEED WIDTH
for dev in /sys/bus/pci/devices/*; do
    read -r speed < "$dev/current_link_speed" 2>/dev/null || continue
    read -r width < "$dev/current_link_width" 2>/dev/null || continue
    printf '%-13s %-14s x%s\n' "${dev##*/}" "$speed" "$width"
done
```

---

## 附：一页速查

```
能力 = LnkCap  0x0C  & 0x0F      ← 最高能跑多少
目标 = LnkCtl2 0x30  & 0x0F      ← 要求跑多少（可写）
实际 = LnkSta  0x12  & 0x0F      ← 现在跑多少
宽度 = LnkSta  0x12  >>4 & 0x3F  ← 现在几 lane
```

## 参考资料

- [setpci 手册](https://man7.org/linux/man-pages/man8/setpci.8.html)
- [Linux PCI 寄存器定义](https://github.com/torvalds/linux/blob/master/include/uapi/linux/pci_regs.h)
- [Linux PCI 链路重训实现](https://github.com/torvalds/linux/blob/master/drivers/pci/pci.c)
