# PCIe 开机建链：RC / EP 两端的硬件与软件分工全解

> 环境：x86 Meteor Lake（RC）+ Jetson AGX Orin（EP，`141a0000.pcie-ep` / PCIE_C5）
> 软件：L4T R36.4.4 / JetPack 6.2.1 / 内核 `5.15.148-tegra`
> 本文所有实测数值取自 2026-12-04 现场记录，与《PCIe链路故障排查报告》一致。

---

## 零、一句话结论

**PCIe 建链的硬件部分是"双方对等"的（各自独立跑同一个 LTSSM），软件部分却是"严重不对称"的：EP 侧的软件运行在链路建立之前，RC 侧的软件运行在链路建立之后。**

| 侧 | 软件的时间位置 | 软件的角色 |
|---|---|---|
| EP（Orin） | 链路建立**之前** | **前置条件**（precondition）——不完成，链路根本不会开始 |
| RC（x86） | 链路建立**之后** | **后继消费者**（consumer）——链路没通，它只能扑空 |

这个不对称，是双 SoC 系统（x86 + Orin）和"插一张网卡"最本质的差别。普通 PCIe 设备的"软件"烧在卡的 Flash 里，上电 10ms 就跑完了；Orin 的"软件"是一个完整的 Linux 发行版，要几十秒。**同一套协议，同一个 LTSSM，时序预算差了两个数量级。**

---

## 一、先看全景：四个时间窗口

![开机建链的三个软件窗口](<window.svg>)

把"上电 → 通信"切成四个窗口，后面每一章对应一个窗口：

| 窗口           | 边界                       | 主导者                  | 你在这一窗能看到什么                     |
| ------------ | ------------------------ | -------------------- | ------------------------------ |
| **W1 平台配置**  | 上电前 → BootROM            | 双方的**固件/配置**         | 链路宽度、速率上限、控制器角色在这里被定死          |
| **W2 EP 就绪** | EP 上电 → `LTSSM_EN=1`     | **EP 软件**（绝对主导）      | `start=1`、`BAR0 phy_addr` 打印   |
| **W3 链路训练**  | PERST# 释放 → L0/DL_Active | **先 EP 软件起跑，再双方纯硬件** | `LnkSta` 从 `0x1041` 变 `0x3044` |
| **W4 枚举与驱动** | Link Up → 业务通信           | **RC 软件**（绝对主导）      | `lspci` 出现 `02:00.0`           |

**关键认知：从 `LTSSM_EN` 置位到 Link Up 这一段，双方的操作系统都是"死的"。** RC 侧的 Linux 不知道训练正在进行；EP 侧的 Linux 跑完 `core_init` 就去等中断了，`LTSSM_EN` 之后它插不上手。这段没有任何软件参与，也**不接受**任何软件干预——这正是排查报告 §4 那 14 种手段全部失效的最底层原因。

---

## 二、W1 平台配置：链路还没开始，胜负已定

这一阶段没有一行 Linux 代码在跑，但它决定了后面所有事情的上限。

### 2.1 RC 侧（x86）

**硬件动作（上电即发生）**

- PCH 内部 PCIe 端口上电序列、PHY PLL 初始化
- 从板级时钟源取 100MHz，经缓冲器输出到 **REFCLK**（Common Clock 架构下 RC 是时钟源）
- 按 strap 引脚电平确定端口的初始配置

**软件动作（BIOS/UEFI 在 POST 中写入）**

| 配置项 | 落在哪 | 影响什么 |
|---|---|---|
| 端口使能 / Lane 分配 | PCH 私有寄存器 | 这个端口参不参与训练、用哪几条 lane |
| `LnkCtl2.Target Link Speed` | `CAP_EXP+0x30` | 协商时**要求**跑多快（你的机器 BIOS 默认给的是 Gen1 还是 Auto，差别巨大） |
| Max Link Width | `LnkCtl.Link Mode` | 允许的最大宽度 |
| Max Payload Size | `DevCtl.MPS` | 单个 TLP 的 payload 上限 |
| ASPM / L1 Substates | `LnkCtl` / `LnkCtl2` | 低功耗策略，也间接影响 PHY 是否会被门控 |
| MMIO Window 预留 | Host Bridge 寄存器 | W4 阶段有没有地址可以分给下游设备 |

**这里有个容易被忽略的因果**：BIOS 在 POST 时会做一次完整枚举。如果那一刻 EP 没就绪，BIOS 就认为"这个端口下面没有设备"，**于是不为它预留资源**。等到 W4 你想 `rescan` 补回来，MMIO window 里可能已经没有连续空间了。这是"BIOS 枚举扑空"的长期后遗症，不是一次 rescan 能修的。

### 2.2 EP 侧（Orin）

**硬件动作**

- UPHY（PCIe PHY）按 lane 配置上电，等待 REFCLK
- 控制器复位释放后，`APPL_CTRL.LTSSM_EN` 默认为 **0** —— **Tegra 的 EP 硬件不会自己起跑**

**软件动作（这里有三个层次，缺一层就废）**

| 层次 | 载体 | 具体做什么 |
|---|---|---|
| ① 引导固件 | ODMDATA / MB1 / UEFI | 把 C5 控制器配置成 **EP 模式**（不是 RC）；UPHY lane 归属、PLL 配置、pinmux |
| ② 设备树 | `tegra194-pcie-ep` 节点 | 声明 `nvidia,controller-type = "ep"`、给 `pex_rst` GPIO、给 reset/regulator 句柄 |
| ③ 内核驱动 | `pcie-tegra194.ko` | probe 时拿 GPIO、注册 PERST# 中断、映射 APPL/DBI 寄存器 |

**这一层是 Orin 独有的坑**：`tegra_pcie_5_pex_rst_irq` 这个中断、`gpiochip0 line 153` 这个 GPIO（PAF.01，低有效），都是 ② 和 ③ 配合才存在的。如果 ODMDATA 里 C5 还是 RC 模式，后面全是空谈。

> **W1 的判定**：`ls /sys/kernel/config/pci_ep/controllers/` 能看到 `141a0000.pcie-ep`，说明 ①②③ 都成立了。看不到，就别往下查了。

---

## 三、EP 侧软件：从 W2 到 W3-a，唯一的主战场

EP 侧软件能把结果改好的窗口，就是从"驱动 probe"到"PERST# 边沿被接住"这一段。你的排查报告里三处改动全部落在这里，不是巧合。

### 3.1 先纠正一个常见误解：`core_init` 是被中断触发的，不是 EP 主动调用的

很多资料会说"EP 在 `start` 时建链"，这句话**在当前代码里是不成立的**。对着 `pcie-tegra194.c` 看调用链（行号为 R36.4.4 源码）：

```
echo 1 > .../controllers/141a0000.pcie-ep/start
  └─ pci_epc_start()                                    ← 已持有 epc->lock
      └─ dw_pcie_ep_start()                             ← pcie-designware-ep.c
          └─ pci->ops->start_link
              = tegra_pcie_dw_start_link()              L1462  EP 分支
                  ├─ enable_irq(pex_rst_irq)            L1470  只是把中断打开
                  ├─ gpiod_set_value(pex_prsnt_gpiod,1) L1475  拉 PRSNT#
                  └─ return 0                           L1497  ★ 出厂代码到此为止
```

**`start` 是主动调用的，但它不建链。** 出厂驱动在这个函数里只做三件事：打开中断、拉 PRSNT#、返回。这是整个缺陷的根——**软件主动调用的那个入口，什么活都没干。**

真正的建链实体只有一个函数，它挂在 PERST# 中断上：

```
PERST# 电平变化（硬件边沿）
  └─ tegra_pcie_ep_pex_rst_irq()                        L2597
      ├─ gpiod_get_value() == 1 → pex_ep_event_pex_rst_assert()    L2277  掉链清理
      └─ gpiod_get_value() == 0 → pex_ep_event_pex_rst_deassert()  L2336  ★ 建链
```

> **GPIO 极性说明**：DT 里 `pex_rst` 声明为 `GPIO_ACTIVE_LOW`，所以 `gpiod_get_value()` 返回的是**逻辑值**——`1` 表示"复位有效（PERST# 断言）"，`0` 表示"已释放"。这就是为什么 `L2601` 那个分支看起来是"高电平走 assert"，和"PERST# 低有效"不矛盾。

所以准确的表述是：

| 说法 | 对不对 |
|---|---|
| "EP 主动调用 `core_init` 建链" | ❌ 出厂代码里没有这条路径 |
| "`core_init` 在 PERST# 中断里被调用" | ✅ 唯一入口 |
| "`start` 主动调用了 `start_link`" | ✅ 但 `start_link` 在 EP 模式下不建链 |
| "补丁新增了一条主动建链路径" | ❌ 补丁调用的是**同一个** `pex_ep_event_pex_rst_deassert()`，只是给它加了个备用触发源 |

**框架层面也是这么设计的**：`L2667: .core_init_notifier = true`。这个标志的语义就是"本控制器的核心初始化由事件通知驱动，**不要**在 probe / start 阶段替它调用"。换句话说，"不主动建链"不是驱动作者的疏忽，而是 DWC 框架的显式约定——Tegra 只是把"事件"选成了 PERST# 边沿。

#### 这个设计带来的致命耦合

把上面两件事放在一起看，会发现一个比"驱动写错了"更根本的问题：

> **出厂架构把"建链"绑定在"对端产生的边沿"上，而不是"自己的状态"上。**

后果是：EP 软件即使 100% 写好了，也**无法主动交货**——交货的凭证是对端发出的一次硬件事件。一旦这个事件发生在 EP 就绪之前（x86 先上电、100ms 就释放了 PERST#），EP 就**永久失去了交付机会**，而且：

- 电平读出来是"已释放"，看起来完全正常；
- 寄存器可读可写，看起来硬件活着；
- 驱动不报任何错，`dmesg` 干净；
- `start` 甚至可能返回成功。

**唯一缺失的东西是"历史上曾经有过一个边沿"。** 这不可观测、不可查询、不可补发——除非软件主动去改写这个约定。这就是为什么这个 bug 藏得住：所有能观测的量都是对的。

补丁值钱的地方不在于"多写了几行代码"，而在于**它把触发条件从"边沿"改成了"状态"**：`start` 时读一次电平，只要当前是"已释放"，就当作事件刚刚发生过，补跑一次。这是个语义层面的修正，不是补丁。

### 3.2 你踩的三个坑，在这个链条上的位置

| 坑 | 在链条哪一步 | 本质 |
|---|---|---|
| ① PERST# 无边沿 → 永不建链 | `tegra_pcie_ep_pex_rst_irq` 没被触发 | 唯一的触发源是硬件边沿，而边沿在 Orin 上电前就发生了 |
| ② initrd 里的 KO 才是真 KO | `probe` 发生的位置在 initrd | 改 `/lib/modules` 无效，因为模块从 initrd 里的副本加载 |
| ③ `start` 早于 EPF 链接 | `pci_epc_start()` 之前 | `notify` 时 configfs 里还没有 function，`set_bar` 无对象可发布 |

三处都是**顺序与位置**问题，不是逻辑问题。

### 3.3 `pex_ep_event_pex_rst_deassert()` 的真实函数体

这是 EP 侧软件对硬件的**全部**实体动作。源码 2336~2552 行，按功能分四段：

**A 段：把控制器"点亮"（电源/时钟/复位）**

| # | 动作 | 代码 | 作用 |
|---|---|---|---|
| 1 | 运行时 PM 上电 | `pm_runtime_resume_and_get()` | 保证控制器域不掉电 |
| 2 | 打开控制器电源域 | `tegra_pcie_bpmp_set_ctrl_state(true)` | 经 BPMP 通知 SPE 上电 |
| 3 | 打开 UPHY PLL | `tegra_pcie_bpmp_set_pll_state(true)` | 仅 `enable_ext_refclk` 时 |
| 4 | 使能核心时钟 | `clk_prepare_enable(core_clk)` | 没有时钟，寄存器都写不进去 |
| 5 | 释放 APB 复位 | `reset_control_deassert(core_apb_rst)` | 让 APPL 寄存器可访问 |
| 6 | 使能 PHY | `tegra_pcie_enable_phy()` | 模拟部分就位 |

**B 段：把控制器配置成 "EP 模式"**

| # | 动作 | 寄存器 | 作用 |
|---|---|---|---|
| 7 | 清 16 个中断状态寄存器 | `APPL_INTR_STATUS_L0/L1_*` | 清掉上电残留 |
| 8 | **`APPL_DM_TYPE = EP`** | `APPL_DM_TYPE` | 决定"我是 EP 不是 RC" |
| 9 | 链路控制位 | `APPL_CTRL`：`SYS_PRE_DET_STATE` \| `HW_HOT_RST_EN` \| `HOT_RST_MODE=IMDT_RST_LTSSM_EN` | 掉链后硬件自动回 LTSSM |
| 10 | 从机模式 | `APPL_CFG_MISC`：`SLV_EP_MODE` \| ARCACHE | EP 侧的 AXI 从机通路 |
| 11 | 时钟输出覆盖 | `APPL_PINMUX`：`CLK_OUTPUT_IN_OVERRIDE` | 时钟方向 |
| 12 | DBI 基址 | `APPL_CFG_BASE_ADDR` = `dbi_res->start` | 告诉硬件 config space 在哪 |
| 13 | iATU 基址 | `APPL_CFG_IATU_DMA_BASE_ADDR` = `atu_dma_res->start` | 地址翻译表在哪 |

**C 段：使能中断 + 链路参数**

| # | 动作 | 寄存器 | 作用 |
|---|---|---|---|
| 14 | L0 中断 | `APPL_INTR_EN_L0_0`：`SYS` \| `LINK_STATE` \| `PCI_CMD` \| `INT` | 链路状态变化能报上来 |
| 15 | L1 链路中断 | `APPL_INTR_EN_L1_0_0`：`HOT_RESET_DONE` \| `RDLH_LINK_UP` | **W3 结束的通知源** |
| 16 | EDMA 中断 | `APPL_INTR_EN_L1_8_0` | DMA 通路 |
| 17 | （可选）CDM 校验中断 | `APPL_INTR_EN_L1_18` 等 | 安全平台才有 |
| 18 | LTR 消息 | `APPL_LTR_MSG_1` | 向 Host 报告延迟容忍 |
| 19 | **释放核心复位** | `reset_control_deassert(core_rst)` | ★ 控制器逻辑真正开始工作 |
| 20 | 清速率变更位 | `PORT_LOGIC_SPEED_CHANGE` | 防止误触发 |
| 21 | Gen3/Gen4 EQ Preset | `config_gen3_gen4_eq_presets()` | 均衡参数，决定高速率能否收敛 |
| 22 | ASPM | `init_host_aspm()` / 按需禁 L1.1、L1.2 | 低功耗策略 |
| 23 | 找 PCIe Cap 基址 | `dw_pcie_find_capability()`；SRNS 时清 `SLC` | 后续写 `LnkCtl2` 要用 |
| 24 | **设核心时钟频率** | `clk_set_rate(GEN4_CORE_CLK_FREQ)` | 跑 Gen4 必须提频 |
| 25 | MSI-X 地址匹配 | `MSIX_ADDR_MATCH_LOW/HIGH_OFF` = `msi_mem_phys` | 让硬件认得自己的 MSI 表 |

**D 段：交棒 + 起跑**

| # | 动作 | 代码 | 作用 |
|---|---|---|---|
| 26 | **通知 EPC 框架** | `dw_pcie_ep_init_notify()` | ★ 触发写 header、`set_bar`、配 inbound iATU |
| 27 | LTR 请求修正 | `APPL_LTR_MSG_2`（有 fix 时） | — |
| 28 | **`APPL_CTRL.LTSSM_EN = 1`** | `APPL_CTRL` bit7 | ★★ **最后一个动作** |
| 29 | 置状态 | `ep_state = EP_STATE_ENABLED` | 防重入（函数开头会检查） |

**这里有两个必须记住的事实，之前的资料容易讲错：**

**① `LTSSM_EN` 是第 28 步，不是第 9 步。**

顺序是 `notify`（26）→ `LTSSM_EN`（28）。原因很直接：LTSSM 一起来，Host 几微秒内就会发 CfgRd 读 Vendor ID。**必须先把 config space 写完（26 触发），才允许开门（28）。** 这就是硬件版的"先写完答案再开门"。

**② BAR 发布和 iATU 配置不在这个函数里。**

它们在第 26 步 `dw_pcie_ep_init_notify()` 的**下游**：

```
dw_pcie_ep_init_notify()
  └─ pci_epc_init_notify()          → 触发 notifier 链
      └─ pci_epc_write_header()     ← 写 VID/DID/Class
      └─ pci_epc_set_bar()          ← 写 BAR mask
          └─ dw_pcie_ep_set_bar()
              └─ dw_pcie_prog_inbound_atu()   ← 配 inbound iATU
```

所以严格说：**`pex_ep_event_pex_rst_deassert()` 负责"把控制器点亮并配成 EP"，config space 的内容是 notify 之后由 EPC 框架填的。** 两者合起来才是完整的 EP 就绪。

> **顺带解释 v1 为什么死锁**：第 26 步的这条下游链最终会走到 `pci_epc_write_header()`，而它要取 `epc->lock`——这把锁正被上游的 `pci_epc_start()` 持有。v1 在 `start_link` 里同步调用本函数，于是自己在等自己。v2 改成 workqueue 延迟 300ms，等 `pci_epc_start()` 返回、锁释放后再跑。

### 3.4 为什么 EP 软件能"提前填好答案"

这是理解 EP 侧软硬分工的钥匙。

**Configuration Space 的实际持有者是 EP 控制器硬件，不是 Orin 的 CPU。**

```
Host 发 CfgRd TLP
    ↓ 经过链路
EP 控制器收到 → 硬件查自己的 config space 镜像 → 自动组 CplD 返回
    ↓
Orin 的 ARM CPU 全程不知道这件事
```

所以：

- EP 软件**只需要写一次**，硬件此后**永久自动应答**；
- 枚举期间，EP 侧的 Linux **完全静默**（如图 1 阶段③所示）——它没有任何活要干；
- 这也是为什么"Host 读配置空间"和"Host 读 BAR"是两个完全不同的路径：前者走 DBI 镜像，后者走 iATU。

### 3.5 BAR 的两阶段协商：EP 说"多大"，RC 说"在哪"

这个机制值得单独说，因为它解释了为什么 EP 软件不需要知道自己的地址。

```
第一阶段（EP 侧，W2 完成）
    EP 软件告诉硬件：BAR0 = 64KB
    硬件生成 mask = 0xFFFF0000

第二阶段（RC 侧，W4 完成）
    Host 写 BAR0 = 0xFFFFFFFF
    EP 硬件返回  0xFFFF0000        ← 硬件按 mask 屏蔽低位
    Host 取反+1  = 0x00010000 = 64KB
    Host 从 MMIO window 切一块，写回 BAR0 = 0xD0000000
```

**双方从头到尾没有协商过地址。** EP 只声明容量，Host 单方面分配。这就是 PCIe 能做到"即插即用"的机制基础。

反过来说：**如果 EP 侧没写 BAR mask（size=0），Host 探测会读回全 0，判定这个 BAR 未实现，直接跳过。** 这就是你报告里"BAR0 不发布"的直接后果。

### 3.6 W2 的完成判据

```bash
# 1. 软件链条跑通了吗
cat /sys/kernel/config/pci_ep/controllers/141a0000.pcie-ep/start    # 必须 = 1

# 2. BAR 发布了吗
dmesg | grep 'BAR0 phy_addr'                                        # 必须有输出

# 3. 硬件起跑许可给了吗
devmem 0x141a0004                                                   # bit7 必须 = 1
# 你的实测值：0x009490E0 → 0xE0 = 1110_0000 → bit5/6/7 = 1 ✓

# 4. 硬件现在在干什么
devmem 0x141a00d0                                                   # APPL_DEBUG
# 健康值：进 L0 后不是 0x2000；故障值：0x2000 = Detect.Quiet

# 5. 链路层通了吗
devmem 0x141a00cc                                                   # APPL_LINK_STATUS bit0 = RDLH_LINK_UP
```

五条全绿，EP 侧就算"完全就绪"。**注意这五条全绿也不代表能建链**——还得看 RC 侧那个窗口开没开。

---

## 四、W3 链路训练：起跑那一下是软件，之后全是硬件

这一窗里要分清两件先后发生的事：

| 子阶段 | 触发 | 谁在动 |
|---|---|---|
| **W3-a 起跑** | PERST# 释放边沿 | **EP 软件**：`core_init` 跑完 → 写 `LTSSM_EN` |
| **W3-b 训练** | `LTSSM_EN=1` 之后 | **双方纯硬件**：同一个 LTSSM，对称动作，角色不同 |

`LTSSM_EN` 是这两段的分界线。**在它被置位之前，EP 的 PHY 是静止的**——这也是为什么 x86 先上电时，Host 侧的接收器检测永远失败。

W3-b 这一段里，RC 和 EP 跑的是**同一个状态机**，做的是**对称的事**，只是角色不同（下游端口 vs 上游端口）。

### 4.1 完整时序一张图

```mermaid
sequenceDiagram
    autonumber
    participant RS as RC 软件
    participant RH as RC 硬件
    participant EH as EP 硬件
    participant ES as EP 软件

    Note over RS,ES: W1 平台配置（上电前已定）
    RS->>RH: BIOS 写端口使能 / Target Speed / MMIO Window
    ES->>EH: ODMDATA 定 EP 模式 / UPHY / pinmux

    Note over RS,ES: W2 EP 软件就绪（但还交不了货）
    ES->>EH: ODMDATA 定 EP 模式 / UPHY / pinmux
    ES->>EH: configfs: 建 EPF → start → start_link
    ES->>EH: 只做 enable_irq + 拉 PRSNT#
    Note over RH: PERST# 仍有效，EP PHY 保持 inactive

    Note over RS,ES: W3 建链：软件起跑 + 纯硬件训练
    RH->>EH: PERST# 释放（边沿）
    EH-->>ES: 中断 pex_rst_deassert
    ES->>EH: core_init: 点亮控制器 → notify 写 config space → LTSSM_EN
    RH->>EH: Detect：接收器检测
    EH->>RH: Detect：接收器检测
    RH->>EH: TS1 → TS2（Polling）
    EH->>RH: TS1 → TS2
    RH->>EH: Configuration：定 Lane 号 / Link 宽度
    RH->>EH: Recovery：Gen1 → Gen4 + EQ
    Note over RH,EH: L0 + DL_Active

    Note over RS,ES: W4 枚举（RC 软件主导）
    RS->>RH: CfgRd(Vendor ID)
    RH->>EH: CfgRd TLP
    EH-->>RS: 0x229a10de（硬件自动应答，EP 软件不参与）
    RS->>RH: 分配 Bus 号 / BAR 基址 / Command
    RS->>EH: MWr 写 BAR0 基址
    RS->>RS: pci_driver probe → 业务就绪
```

### 4.2 逐状态：两端分别做什么

#### Detect

| | RC（下游端口） | EP（上游端口） |
|---|---|---|
| 硬件 | `Detect.Quiet` 等 12ms → `Detect.Active` 在 TX 对上施加共模变化，测充电时间判断是否有 50Ω 终端 | 同样做 |
| 软件 | **不参与** | **不参与** |
| 失败症状 | 停在 `0x2000`，Host `LnkSta=0x1041` | `APPL_LINK_STATUS.RDLH_LINK_UP=0` |

> **这里要精确一下**：`Detect.Quiet` 状态下发送器处于 electrical idle，**不发任何东西**。所以"EP 在发 TS1"是错的——EP 是在**反复做接收器检测**，等一个不存在的对端。这个区别很重要：如果 EP 真的在发 TS1（`Polling.Active`），说明对端接收器检测成功了，问题在更后面（REFCLK/CDR/极性）；而停在 `Detect` 说明对端**连终端都没有**——这正是 PHY 被断电/门控的电气特征。

#### Polling

| | RC | EP |
|---|---|---|
| 硬件 | 发 TS1（`Polling.Active`），收满 8 个连续 TS1/TS2 → 进 `Polling.Configuration`，改发 TS2 | 同样 |
| 完成什么 | CDR 锁定、bit lock、symbol lock、**lane 极性反转**（TX+/− 接反也能救） | 同样 |
| 软件 | 不参与 | 不参与 |
| 失败症状 | 一直发 TS1 不前进 | 同样 |

#### Configuration

|      | RC（发起方）                                                                                                              | EP（响应方）        |     |
| ---- | -------------------------------------------------------------------------------------------------------------------- | -------------- | --- |
| 硬件   | `Linkwidth.Start` 发 TS1 带 Link#/Lane# → `Linkwidth.Accept` → `Lanenum.Wait` → `Lanenum.Accept` → `Complete` → `Idle` | 跟随 RC 的提议，回应确认 |     |
| 决定什么 | **Link 宽度**（取双方 LnkCap 与物理连线的最小值）、Lane 编号映射                                                                          | 接受             |     |
| 软件   | 不参与（BIOS 定的 Max Width 是上限，不是指令）                                                                                      | 不参与            |     |
| 你的结果 | `0x3044` 里 width=4 → **x4**                                                                                          | 一致             |     |

> **x4 不是故障**。`LnkSta=0x3044` 的 `Training` 位已经落定、`DLLLA=1`，说明协商正常完成，x4 是板级只连了 4 条 lane（或 LnkCap 限制）的结果。真正的故障特征是 `DLLLA=0`。

#### Recovery：速率升级与均衡

这是 W3 里唯一"看起来像软件"的阶段，其实还是纯硬件。

```
Configuration 完成 → 以 Gen1 (2.5GT/s) 进 L0
    ↓ 双方在 TS1/TS2 里看到对端支持更高，且自己 Target 更高
Recovery.RcvrLock → 双方确认能重新同步
    ↓
Recovery.Speed  ← Gen3+ 在这里做 EQ（Phase 0/1/2/3）
    ↓                      下游发 Preset，上游反馈，最多 4 轮
Recovery.RcvrCfg → 回到 L0，此时速率已提升
```

**速率是"双方 Target 的最小值"，任何一端设低都会拖住整条链路。**

| 谁设 Target | 在哪设 | 你的值 |
|---|---|---|
| RC | `LnkCtl2`（BIOS 写，Linux 可改） | 若 BIOS 给 Gen1，链路就卡 Gen1 |
| EP | DBI `LnkCtl2`（由 EP 侧固件/EPF 配置） | 若没设，会卡在最低 |

这解释了一个常见困惑：**RC 侧 `LnkCap` 明明写着 Gen4，实际却跑 Gen1**。不是硬件不行，是某一端的 `LnkCtl2` 只要求 Gen1。查法见《PCIe速率查询与寄存器解读》§10。

#### L0 之后：Data Link 初始化

物理层进 L0 只是"电线通了"，还不能传 TLP。

| 步骤 | 谁做 | 内容 |
|---|---|---|
| InitFC1 | DLL 硬件 | 双方交换 `InitFC1-P/NP/Cpl` DLLP，声明各自的接收 buffer 有多少 credit |
| InitFC2 | DLL 硬件 | 确认 |
| `DL_Up` | DLL 硬件 | 数据链路层可用 |
| `DL_Active` | DLL 硬件 | 可以传 TLP 了 |

对应到你板子上的两个位：

- `APPL_LINK_STATUS.RDLH_LINK_UP`（bit0）—— 物理层
- Host `LnkSta.DLLLA`（bit13）—— 数据链路层

`0x3044` 里 bit13=1，`0x1041` 里 bit13=0。**这两个位的差异，就是"训练成功"和"训练失败"的分界线。**

---

## 五、W4 枚举：RC 软件的主战场

链路一通，主动权立刻换手。**这一阶段 EP 侧软件完全静默**——它的活（写 config space）在 W2 就干完了，现在硬件替它应答。

### 5.1 枚举到底做了什么

| 步骤 | RC 软件动作 | EP 侧谁应答 |
|---|---|---|
| 1 | 从 Host Bridge 的 Secondary Bus 开始，逐 Bus/Dev/Func 读 `0x00` | EP 硬件（DBI 镜像） |
| 2 | 读到非 `0xFFFF` → 判定设备存在，读 Header Type | 硬件 |
| 3 | 若是 Bridge（Type 1），分配 Bus 号：写 `Primary/Secondary/Subordinate` | 硬件 |
| 4 | BAR 探测：写全 1 读回掩码 → 算 size → 恢复原值 | **硬件按 mask 应答** |
| 5 | 从 MMIO window 切地址，写回 BAR | 硬件 |
| 6 | 写 `Command`：`Memory Space Enable`(bit1)、`Bus Master Enable`(bit2) | 硬件 |
| 7 | 配 `DevCtl.MPS` / `MRRS`，统一到最小公共值 | 硬件 |
| 8 | 分配 MSI/MSI-X 向量，写 `Message Address` / `Data` | 硬件 |

**注意第 6 步**：`Memory Space Enable` 和 `Bus Master Enable` 是两道闸门。前者不开，Host 访问 BAR 无效；后者不开，EP 发起的 DMA 会被 RC 丢弃。这两个位是 RC 软件对 EP 的"授权"，也是 `pci_enable_device()` / `pci_set_master()` 的实质。

### 5.2 谁分配 Bus 号

Bus 号**只由 RC 分配**，EP 没有话语权。你的 `lspci -t`：

```
-[0000:00]-+-1c.0-[02]----00.0     ← 00:1c.0 这个 bridge 的下游 bus = 02
```

`02` 是 BIOS/内核写进 `00:1c.0` 的 `Secondary Bus Number` 后才出现的。EP 只是"在 bus 02 上、device 00、func 0 被找到"。

这也解释了为什么 **EP 不可能自己决定自己的 BDF**。它只能决定"我在这条 bus 上占 device 0"（硬件固定），bus 号完全被动。

### 5.3 枚举期间 EP 侧为什么不干活

这是 Fig.1 阶段③那个"静默应答"的含义。EP 侧的 Linux 此时只做一件事：

**等 link up 通知，然后告诉上层"可以开始收发了"。**

在 Tegra 上这个等待体现在 `core_init` 之后使能的 link-up 中断，或者应用层轮询 `APPL_LINK_STATUS`。**它不影响枚举，只影响业务启动时机。**

### 5.4 W4 的失败症状与定位

| 症状                               | 卡在哪                    | 查什么                                |
| -------------------------------- | ---------------------- | ---------------------------------- |
| `lspci` 完全看不到 `02:00.0`          | 枚举没走到 / bus 号没分        | `00:1c.0` 的 `Secondary Bus` 是否为 02 |
| 看得到设备，但配置读返回 `0xffffffff`        | **物理层已断**              | 回到 W3，看 `LnkSta` 的 DLLLA           |
| 看得到，但 BAR 全 0                    | EP 侧 BAR mask 没写       | 回到 W2，看 `start` 和 `BAR0 phy_addr`  |
| BAR 有地址，但读就挂死/超时                 | **iATU inbound 没配或配错** | EP 侧 iATU 寄存器                      |
| 读 BAR 返回 UR（Unsupported Request） | iATU 地址段不匹配            | 同上，检查 base/limit 覆盖范围              |

> **一个高价值判据**：CfgRd 成功但 Memory Read 挂死 = **iATU 问题**。
> 因为 config space 走 DBI 镜像（不需要 iATU），而 BAR 访问必须过 iATU。两条路径分开，症状就能分开。

---

## 六、全景矩阵：四象限职责表

把前面五章压成一张表。**这是本文的核心产出**，建议打印出来对着看。

| 阶段                     | RC 硬件（PCH）                         | RC 软件（BIOS/Linux）                                                | EP 硬件（Orin C5）                     | EP 软件（Orin Linux）                                   |
| ---------------------- | ---------------------------------- | ---------------------------------------------------------------- | ---------------------------------- | --------------------------------------------------- |
| **W1 平台配置**            | 端口上电、PHY PLL、输出 REFCLK、按 strap 定初值 | 端口使能、Lane 分配、Target Speed、MPS、MMIO Window 预留                     | UPHY 上电、等 REFCLK、`LTSSM_EN=0` 保持静默 | ODMDATA 定 EP 模式、UPHY lane、pinmux、DT 节点              |
| **W2 EP 就绪**           | 保持 PERST# 有效（拉低）                   | —（此时 x86 可能还在 POST，枚举扑空）                                         | 复位保持、PHY 未使能                       | configfs 建 EPF → `start`；`start_link` 只打开中断，**不建链** |
| **W3-a PERST# 释放**     | 释放 PERST#（上升沿）                     | 无控制权（平台逻辑产生）                                                     | 检测边沿 → 触发中断                        | 中断回调跑 `core_init` 全流程 → `LTSSM_EN=1`（补丁另加一个主动入口）    |
| **W3-b Detect**        | 接收器检测                              | **不参与**                                                          | 接收器检测（循环）                          | **不参与**                                             |
| **W3-c Polling**       | 发/收 TS1/TS2、CDR、极性纠正               | **不参与**                                                          | 发/收 TS1/TS2                        | **不参与**                                             |
| **W3-d Configuration** | 主导 Lane 号与宽度协商                     | **不参与**                                                          | 响应                                 | **不参与**                                             |
| **W3-e Recovery**      | 提速 + EQ（Gen3+）                     | **不参与**                                                          | 提速 + EQ                            | **不参与**                                             |
| **W3-f DLL 初始化**       | InitFC / ACK / NAK / Replay        | **不参与**                                                          | 同                                  | **不参与**                                             |
| **W4-a 枚举**            | 生成 CfgRd/CfgWr TLP、地址路由            | **主导**：发现、Bus 号、BAR 分配、Cmd 使能                                    | 硬件自动应答 config space                | 静默（等 link up 通知）                                    |
| **W4-b 驱动**            | 转发 MMIO/DMA TLP、MSI 转中断            | `pci_driver.probe`、`enable_device`、`set_master`、MSI 申请、`ioremap` | iATU 翻译、DMA 引擎、MSI 触发              | 业务线程启动、`pci_epc_raise_irq`                          |

**读这张表的三个要点：**

1. **W3-b 到 W3-f 是 RC 软件和 EP 软件的共同空白区。** 两列都是"不参与"。这就是为什么建链失败时，两边的 `dmesg` 都可能"什么都没有"——因为失败发生在一个没有软件参与的地方。**唯一有软件动作的是 W3-a**，而它只发生在边沿那一瞬间。
2. **EP 软件集中在 W3-a 那一下爆发，RC 软件集中在 W4 一个点爆发。** 中间隔着整段训练，互不相见。
3. **W2 必须早于 W3-a 的那个边沿。** 注意不是"早于 W3"，而是"早于边沿"——边沿一过，机会就没了，且不会再来。这个不等式不成立，后面全是零。

---

## 七、你的环境：为什么"x86 先上电"必然失败

现在可以用前面的框架，把 12-04 的现象解释成一条因果链，而不是一堆症状。

### 7.1 时序预算的根本冲突

| 角色 | 从"电源好"到"我准备好了"需要多久 | 依据 |
|---|---|---|
| 普通 PCIe 卡（网卡/SSD） | < 100ms | Flash 里的固件跑完即可，CEM 规范就是按这个设计的 |
| **Orin** | **数十秒到分钟级** | BootROM → MB1 → UEFI → Kernel → initrd → modprobe → configfs → `start` → core_init |

PCIe CEM 规定：电源稳定后 100ms 内必须释放 PERST#。

**于是"x86 先上电"这个顺序，在数学上就不可能成功**：x86 在 100ms 时就释放了 PERST#，而那会儿 Orin 连 BootROM 都还没跑完。

### 7.2 失败链（对应你的实测值）

```
x86 上电
  └─ 100ms 后 PERST# 释放 ← 边沿发生在这里
      └─ 此时 Orin 还没上电，没有任何人接收这个边沿
          └─ BIOS 枚举 → 扑空 → 不为该端口预留资源

Orin 上电（几分钟后）
  └─ 驱动 probe，注册 PERST# 中断
      └─ 读 GPIO：电平已经是高（已释放）
          └─ 但没有边沿 → 中断永不触发          ← tegra_pcie_5_pex_rst_irq 计数 = 0
              └─ pex_ep_event_pex_rst_deassert() 永不执行
                  └─ core_init 不跑
                      └─ BAR 不发布、LTSSM_EN 不置位  ← start = 0
                          └─ EP PHY 保持 inactive

x86 侧 Root Port
  └─ LTSSM 在 Detect 里反复做接收器检测
      └─ EP 侧没有终端 → 检测失败
          └─ 硬件判定"端口无设备" → 门控 PHY（关 PLL / 主时钟）
              └─ LTSSM 失去时钟源，停在原地
                  └─ LnkSta = 0x1041（Gen1 / x4 / DLLLA=0）
```

**这条链上有两个独立的失败点，而且有先后依赖**：EP 侧不建链（A 层）导致 RC 侧门控（B 层）。A 层修好了，B 层依然是死的——因为 B 层的门控一旦触发，就不会自动解除。这就是排查报告 §4 那个"复位通道悖论"。

### 7.3 反过来：为什么"Orin 先上电"就成功

```
Orin 先上电（留足 12 分钟余量）
  └─ W1 + W2 全部完成：start=1、BAR0 = 0xf0000000、LTSSM_EN=1
      └─ EP 在 Detect 里循环等着

x86 上电
  └─ 100ms 后 PERST# 释放 → 边沿被 EP 捕获      ← 中断计数 = 2
      └─ core_init 补完（或已经完成，直接起跑）
          └─ 双方 receiver detection 都成功     ← 关键：EP 的终端已经在位
              └─ Polling → Configuration → Recovery → L0 → DL_Active
                  └─ LnkSta = 0x3044（Gen4 / x4 / DLLLA=1）
                      └─ BIOS 枚举成功 → 02:00.0 = 229a10de
```

**同一套硬件、同一个驱动、同一个内核，唯一的变量是"W2 有没有在 W3-a 之前完成"。**

### 7.4 四个陷阱的共同点

你排查报告里的三处改动，现在可以用这个框架统一解释——**它们全都是"W2 窗口内部的排序错误"**：

| 陷阱                  | 表层现象                  | 本质                                                      |
| ------------------- | --------------------- | ------------------------------------------------------- |
| ① 建链挂在 PERST# 中断上   | 中断计数 0，`start=0`      | 触发源（边沿）在 W3-a，而准备工作在 W2。把 W2 的工作绑在 W3-a 的事件上，等于把因果顺序颠倒了 |
| ② initrd 里的模块才是真模块  | 磁盘 md5 变了，build-id 没变 | W2 的起点在 initrd，不在根文件系统。改错位置等于没改                         |
| ③ `start` 早于 EPF 链接 | BAR0 不发布              | W2 内部的顺序：先有 function，`notify` 才有对象可发布                              |
| ④ 补丁直接调 `core_init` | 部署脚本 hang            | `pci_epc_start()` 持 `epc->lock`，而 `core_init` 末段的 `notify` 要再取同一把锁     |

四条都是"顺序与位置"问题，不是"逻辑"问题。这也说明：**EP 侧的正确性 = 每一步都做对 + 顺序全对 + 触发时机对**，缺一不可。

---

## 八、判定树：建链失败时按这个顺序查

```
Step 0  先确认失败在哪一窗
        └─ Host: setpci -s 00:1c.0 CAP_EXP+0x12.w
            ├─ 0x3044 (DLLLA=1) → W3 已过，问题在 W4 → 跳 Step 4
            └─ 0x1041 (DLLLA=0) → W3 未过 → 跳 Step 1

Step 1  EP 侧准备好没有（W2）
        ├─ cat .../controllers/141a0000.pcie-ep/start
        │   ├─ 0 → EP 软件没跑完。查 dmesg、查 initrd build-id、查 EPF 链接顺序
        │   └─ 1 → 继续
        ├─ devmem 0x141a0004  → bit7 (LTSSM_EN) 是否为 1
        │   └─ 0 → 驱动没给起跑许可，core_init 没执行
        └─ devmem 0x141a00cc  → bit0 (RDLH_LINK_UP)
            └─ 0 → 正常（W3 还没完成）。继续 Step 2

Step 2  EP 在哪个 LTSSM 状态（W3）
        └─ devmem 0x141a00d0   (APPL_DEBUG)
            ├─ Detect (0x2000)     → 对端没终端。Host PHY 可能被门控 → Step 3
            ├─ Polling             → 对端有终端但同步不上 → 查 REFCLK / 信号质量
            └─ Configuration       → 宽度协商失败 → 查 lane 连线 / LnkCap

Step 3  Host 侧 PHY 还活着吗
        ├─ setpci -s 00:1c.0 CAP_EXP+0x10.w=0020:0020   (Retrain)
        └─ 读回 LnkSta
            ├─ 变化 → PHY 活着，可恢复
            └─ 无变化 + 写寄存器能读回 → PHY 已门控，软件无解
                → 只能平台复位（重启 x86），或改硬件

Step 4  W4 枚举问题
        ├─ lspci 看不到 → 查 Secondary Bus Number
        ├─ 看到但读 ffffffff → 回 Step 0（物理层已断）
        ├─ BAR 全 0 → 回 Step 1（BAR mask 没写）
        └─ 读 BAR 挂死/UR → 查 EP 侧 iATU inbound
```

**Step 3 那个"写寄存器能读回、但状态机不动"的判据，是整个判定树里最硬的一条。** 它一次性排除掉"权限问题""保护问题""写错寄存器"所有可能性，把结论锁定在物理层。

---

## 九、边界：软件能改变什么，不能改变什么

搞清楚这个边界，比记住任何一条命令都有用。

### 9.1 软件**能**改变的

| 能力                     | 在哪      | 手段                   |
| ---------------------- | ------- | -------------------- |
| 控制器角色（RC/EP）           | W1      | ODMDATA / DT / strap |
| 是否起跑                   | W2      | `LTSSM_EN`           |
| 自己的身份（VID/DID/Class）   | W2      | DBI 写                |
| 自己的窗口大小（BAR）           | W2      | BAR mask             |
| 地址翻译关系                 | W2      | iATU                 |
| **要求**多快（Target Speed） | W1 / W3 | `LnkCtl2`            |
| 资源分配（Bus/MMIO/IRQ）     | W4      | 枚举 + 驱动              |
| 请求重新训练                 | W3 之后   | `LnkCtl.Retrain`     |

### 9.2 软件**不能**改变的

| 做不到 | 为什么 |
|---|---|
| 代替 LTSSM 执行状态转换 | LTSSM 是纯硬件状态机，软件只能"登记意图"（写请求位），执行者是它 |
| 在 PHY 被门控后把它叫醒 | 门控发生在 PHY 电源/时钟域，软件没有那个域的抓手 |
| 让 PHY 在没有 REFCLK 时工作 | PLL 没参考时钟就锁不住，没有软件替代品 |
| 超过 `LnkCap` 的速率 | 硬件能力是天花板 |
| 超过物理连线的宽度 | x4 的板子协商不出 x8 |
| 跳过 W3 直接进 W4 | 枚举的每一个 CfgRd 都要走链路 |
| 让 PERST# 这个单向信号反向 | 边带信号的物理方向是硬件定的 |

### 9.3 一句话记忆

> **硬件是协议引擎，软件是"填参数 + 给许可"。**
> 参数填错，引擎空转；许可不给，引擎不启动；但引擎一旦被断电，软件既不能替它转，也不能给它通电。

---

## 十、速查卡

```
【四窗】
W1 平台配置   上电前      固件/BIOS      定上限
W2 EP 就绪    EP 上电后   EP 软件        configfs + 打开中断（不建链）
W3 建链       PERST# 释放 EP 软件 + 硬件  core_init 起跑 → 纯硬件训练
W4 枚举驱动   Link Up 后  RC 软件        资源分配

【core_init 四段（pex_ep_event_pex_rst_deassert）】
A 点亮     PM/BPMP 上电 → core_clk → APB 复位 → PHY
B 配 EP    DM_TYPE=EP → APPL_CTRL → CFG_MISC → DBI/IATU 基址
C 中断参数 中断使能(L0/L1) → core_rst 释放 → EQ preset → ASPM → clk 提频
D 交棒起跑 notify() 写 header/BAR/配 iATU → LTSSM_EN=1   ← 最后一步

【触发源】
出厂   只有 1 个：PERST# 中断 deassert 回调
补丁   2 个：中断 + start_link 读电平补发（v2 用 workqueue 300ms 避死锁）

【判据】
EP 就绪   start=1 + BAR0 phy_addr 打印 + APPL_CTRL.bit7=1
物理层    Host LnkSta.bit13 (DLLLA) = 1
数据链路  APPL_LINK_STATUS.bit0 (RDLH_LINK_UP) = 1
枚举      setpci -s 02:00.0 0x00.l = 229a10de
翻译      CfgRd 成功但 MemRd 挂死 = iATU 问题

【你的实测】
健康  0x3044 = Gen4 / x4 / DLLLA=1
故障  0x1041 = Gen1 / x4 / DLLLA=0
失败  0x2000 = Detect.Quiet（EP 在等一个没有终端的对端）
```

---

## 十一、一句话收尾

**开机建链是一个一次性窗口。**

PERST# 的释放边沿只会来一次。EP 软件的全部工作，就是赶在那个边沿到来之前把自己武装好——驱动加载完、中断注册完、EPF 建好、config space 的答案想清楚——因为接住它需要提前就位。抢到了，链路在 100ms 内建成，之后一切都顺；抢不到，Host 的 PHY 会在几百毫秒内被硬件门控，而门控之后，软件世界里**没有任何一条命令**能把它叫回来——因为所有命令都得走那条已经断掉的路。

这就是为什么这件事值得单独研究：它不是"驱动写得对不对"的问题，是**一个在时间上只有一次机会、且失败后不可重试**的过程。

---

## 参考

| 资料 | 对应本文 |
|---|---|
| 《PCIe 建链分析》 | 协议与分层总览 |
| 《PCIe链路故障排查报告》 | W2 三处改动、W3 失败机理、硬件方案 |
| 《PCIe速率查询与寄存器解读》 | W3-e 速率协商、`LnkCap`/`LnkCtl2`/`LnkSta` 三者关系 |
| PCIe Base Spec §4.2 | LTSSM 状态机 |
| PCIe CEM Spec | 100ms 上电时序约束 |
| `drivers/pci/controller/dwc/pcie-designware-ep.c` | EP 侧 `dw_pcie_ep_start` / `set_bar` / inbound ATU 的实现 |
| `drivers/pci/controller/dwc/pcie-tegra194.c` L1462/2336/2597/2667 | 本文 §3.1~3.3 的全部行号依据 |
| `drivers/pci/controller/dwc/pcie-tegra194.c` | Tegra 特有的 `APPL_CTRL` / PERST# 中断 |
| `drivers/pci/probe.c` / `setup-bus.c` | W4 枚举与资源分配 |
