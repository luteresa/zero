# x86 (RC) + Jetson AGX Orin (EP) PCIe 建链失败排查报告

| 项目 | 内容 |
|---|---|
| 排查日期 | 2026-12-04 |
| 平台 | x86 Meteor Lake（Host / Root Complex） + NVIDIA Jetson AGX Orin 公版（Endpoint） |
| 软件版本 | L4T R36.4.4 / JetPack 6.2.1 / 内核 `5.15.148-tegra` |
| 关键器件 | Host 端口 `00:1c.0`；Orin EP 控制器 `141a0000.pcie-ep`（PCIE_C5）；EP 设备 `02:00.0 [10de:229a]` |

**结论摘要**

1. **Orin 侧的三处缺陷已修复并验证**：驱动不主动建链、initrd 内模块未更新、部署脚本顺序错。修复后 EP 侧 100% 达标（BAR0 发布、LTSSM_EN=1、CBB 零告警）。
2. **但 Host 侧 root port 在链路丢失后 PHY 被硬件门控**，LTSSM 状态机停摆。软件层 14 种手段全部无效，**这是结构性无解，不是缺少某条命令**。
3. **根本原因在于"复位请求的传递路径与故障点重合"**：所有软件复位手段都必须经由链路或经由配置空间驱动 LTSSM 执行，而这两者恰恰都已失效。能绕开链路的只有边带信号 PERST# 和平台复位 PLTRST —— 而 PERST# 在现有接线下由 x86 单向输出，Orin 侧只能读不能驱动。
4. **因此必须改硬件**。推荐载板引入可控 PERST#（或中间加 PCIe switch）；过渡期用"上电时序约束"规避。

---

## 一、现象

### 1.1 系统拓扑与控制关系

```
x86 (Host / RC)                          Orin (Endpoint)
00:1c.0  ──────── PCIe Gen4 x4 ────────  141a0000.pcie-ep  ──  configfs / pci_epf
   │         ▲                                  │
   │         │ PERST#（单向，x86 → Orin）        └─ /dev/orin_ep_uio
   └─ 02:00.0 [10de:229a]
```

**这条单向箭头是整个问题的关键。** PERST# 由 x86 侧产生并输出，Orin 侧只是被动接收方——在 Orin 上这个引脚被配置为 `gpiochip0 line 153`（PAF.01，低有效），驱动**只能读它的电平**，不能驱动它。

Orin 公版开发板**没有**类似「沐曦 PCIe 全局复位」那样的本地链路重建能力。也就是说：链路的建立与拆除，完全由对端（x86）的单方面动作决定，EP 侧没有任何自主权。

### 1.2 两种上电顺序，结果完全相反

**故障时序：x86 先上电，Orin 后启动**

| 观测点 | 表现 |
|---|---|
| Host `00:1c.0` | `LnkSta = 0x1041`，即 2.5GT/s、x4、**DLLLA=0** |
| Host `02:00.0` | 不出现，或残留僵尸条目（取决于 hotplug 配置） |
| Host 内核日志 | hotplug 关闭时**一条都没有**；开启时仅 `Link Down` + `Card not present` |
| EP 配置空间读取 | 返回全 `0xffffffff` |
| Orin dmesg | `LTSSM state: 0x88 timeout: -110`；CBB 报 `Slave: PCIE_C5` 告警 |
| Orin `start` | `0`，EP 未完成 core_init |
| **PERST# 中断计数** | **0** |

**正常时序：Orin 先上电 12 分钟，x86 后上电**

| 观测点 | 表现 |
|---|---|
| Host `00:1c.0` | `LnkSta = 0x3044`，即 **16GT/s、x4、DLLLA=1** |
| Host `02:00.0` | 自动枚举，`229a10de` |
| Orin dmesg | `PERST# already deasserted` → `BAR0 phy_addr: f0000000` → `RC_RX armed` |
| Host 直读 BAR0 | `ep_phy_addr = 0xf0000000`，与 Orin 打印**完全一致** |
| **PERST# 中断计数** | **2** |

同一套硬件、同一个驱动，仅仅是上电先后顺序不同，结果完全相反。**唯一的变量是 PERST# 有没有产生边沿**——这一条直接指向了 A 层的根因。

### 1.3 问题必须分成两层

故障现象看起来是一个「建链失败」，但数据把它切成了性质完全不同的两层：

| | A 层：EP 侧 | B 层：Host 侧 |
|---|---|---|
| 表现 | `start=0`、BAR0 不发布、LTSSM 不启动 | `LnkSta` 卡在 `0x1041`、LTSSM 停摆 |
| 根因 | PERST# 无边沿 → 建链回调永不触发 | 链路丢失后 PHY 被硬件门控 |
| 可控性 | **完全可控**，改驱动即可 | **不可控**，软件无接口 |
| 状态 | ✅ 已修复并验证 | ❌ 软件无解，需硬件方案 |

**A 层不修，B 层无从谈起；但 A 层修好，也救不了 B 层。** 下面两章分别讲清这两件事。

---

## 二、寄存器证据

### 2.1 Host 侧（`00:1c.0`）

| 寄存器 | 偏移 | 健康值 | 故障值 | 解读 |
|---|---|---|---|---|
| Link Status | `CAP_EXP+0x12` | `0x3044` | `0x1041` | bit[3:0] 速率：4 (16GT/s) → 1 (2.5GT/s)；bit[9:4] 宽度 x4 不变；bit13 DLLLA：**1 → 0** |
| Link Control | `CAP_EXP+0x10` | `0x0c00` | 写 `0x0c10` 读回 `0x0c10` | 写入**确实生效**，但 bit11 Training 恒为 0 |
| Link Control 2 | `CAP_EXP+0x30` | `0x0004` | 写 `0x0014` 读回 `0x0014` | bit4 Compliance 写入成功，LTSSM 毫无动作 |
| Slot Status | `CAP_EXP+0x1a` | `0x0040`（PresDet=1） | `0x0000`（PresDet=0） | Host 认为**卡已拔出** |
| Slot Capabilities | `CAP_EXP+0x14` | `HotPlug+ Surprise+ LLActRep+` | 同左（hotplug 开）/ `HotPlug- Surprise-`（关） | `PwrCtrl-`：本槽**没有**电源控制器 |
| Bridge Control | `0x3E` | `0x0012` | 同左 | bit6 = SBR 控制位 |
| EP 配置读 | — | `229a10de` | `0xffffffff` | 电气层已断开 |

### 2.2 EP 侧（`141a0000.pcie-ep`）

| 寄存器              | 地址                         | 健康值          | 故障值          | 解读                                   |
| ---------------- | -------------------------- | ------------ | ------------ | ------------------------------------ |
| APPL_CTRL        | `0x141a0004`               | `0x009490E0` | —            | bit7 `LTSSM_EN=1`，EP 链路引擎已使能         |
| APPL_LINK_STATUS | `0x141a00cc`               | —            | `0x00000002` | `RDLH_LINK_UP`（bit0）= **0**，数据链路层未建立 |
| APPL_DEBUG       | `0x141a00d0`               | —            | `0x00002000` | LTSSM 状态 = **Detect.Quiet**          |
| PERST# GPIO 电平   | `gpiochip0 line 153`       | 高（已释放）       | 高（已释放）       | **两种场景电平相同**                         |
| PERST# 中断计数      | `tegra_pcie_5_pex_rst_irq` | 2            | **0**        | 故障场景下**没有任何边沿**                      |

### 2.3 两侧并排：问题定在哪一层

```
EP  : APPL_CTRL       = 0x009490E0  → LTSSM_EN=1，EP 在跑
      APPL_DEBUG      = 0x00002000  → Detect.Quiet，正在发检测序列
      APPL_LINK_STATUS= 0x00000002  → RDLH 未建立

Host: LnkSta          = 0x1041      → 2.5GT/s，DLLLA=0
      LinkCtrl 写入读回 0x0c10      → 寄存器活着
      train 位恒 0 / dllla 恒 0     → 状态机不动
```

**翻译成一句话：EP 在正常发送对端检测信号（TS1/TS2），Host 的 PHY 一个都没发。**

这不是配置不匹配、不是驱动逻辑错、也不是时序竞争——是 Host 侧 PHY 已经停止工作。EP 在「喊」，Host 在「聋」。

### 2.4 最硬的一条判据

> **写入都能读回，但 LTSSM 不动。**

- `Link Control` 写 `0x0c10` → 读回 `0x0c10` ✅
- `Link Control 2` 写 `0x0014`（置 Compliance）→ 读回 `0x0014` ✅
- 与此同时：`Training` 位永远是 0，`DLLLA` 位永远是 0 ❌

如果寄存器写不进去，那可能是权限或保护问题，还有得救；但**写得进去却毫无反应**，说明配置空间这一层是活的，被停掉的是它下面的物理状态机。这一点在第四章展开成完整的机理论证。

---

## 三、Orin 侧的改动

Orin 侧一共三处改动，缺一不可。每一处都对应一个具体的、可独立验证的缺陷。

### 3.1 改动一：驱动主动建链（`pcie-tegra194.c`）

**问题：建链逻辑挂在中断上，而中断不会来**

`tegra_pcie_dw_start_link()` 在 EP 模式下的原始逻辑是：使能 PERST# 中断 → 驱动 PRSNT# 引脚 → `return 0`。

真正的建链动作 `pex_ep_event_pex_rst_deassert()` **不是在这里调用的**，它是 **PERST# 中断的回调**，只在 PERST# 出现「下降沿（释放）」时才执行。这条路径负责跑 `core_init`：配置 iATU、发布 BAR、启动 LTSSM。

问题在于：**x86 先上电时，PERST# 的释放边沿发生在 Orin 还没上电的时候。** 等 Orin 的驱动初始化完成、把中断使能起来，那个边沿早就过去了。于是：

```
PERST# 早已释放（实测电平为高）
    ↓
但没有任何边沿 → 中断永不触发
    ↓
pex_ep_event_pex_rst_deassert() 永不执行
    ↓
core_init 不跑 → BAR 不发布 → LTSSM 不启动
    ↓
Host 侧看不到任何 receiver，建链失败
```

**实测证据**：故障场景 `tegra_pcie_5_pex_rst_irq` 中断计数 = **0**；正常时序下 = **2**。中断一次都没进，这与「逻辑挂在中断上」完全吻合。

**改动**

在 `tegra_pcie_dw_start_link()` 的 EP 分支 `return 0` 之前，主动读一次 PERST# 电平：

```
读取 gpiod_get_value_cansleep(pex_rst_gpiod)
  └─ 若为「已释放」→ 说明错过了边沿
     → workqueue 延迟 300 ms → pex_ep_event_pex_rst_deassert()
     → 打印 "PERST# already deasserted, bringing up EP link"
```

这样无论边沿什么时候来、有没有来，只要 `start` 被调用时 PERST# 已释放，就主动补一次建链。

**为什么必须用 workqueue 延迟 300 ms**

这一点踩过硬坑。v1 版本直接在原来的上下文里调用 `pex_ep_event_pex_rst_deassert()`，结果部署脚本直接 hang。原因是调用链上有一把锁被重入：

```
pci_epc_start()                     ← 已持有 epc->lock
  └→ tegra_pcie_dw_start_link()
      └→ pex_ep_event_pex_rst_deassert()
          └→ dw_pcie_ep_init_notify()
              └→ pci_epc_write_header()   ← 再次取 epc->lock → 自死锁
```

改为投递到 workqueue 延迟 300 ms 执行，等 `start` 返回、锁释放之后再跑，问题消失。300 ms 是实测的稳妥值（`core_init` 本身在毫秒级完成）。

**验证**

```
18.698  UIO device ready
20.031  PERST# already deasserted, bringing up EP link
20.034  BAR0 phy_addr: f0000000
        APPL_CTRL = 0x009490E0 (LTSSM_EN=1)
        APPL_DEBUG = 0x00002000 (Detect.Quiet)
        CBB 告警：0 条
        start = 1
```

### 3.2 改动二：替换 `/boot/initrd` 内的模块

**问题：改好的 KO 根本没被加载**

这是整轮排查里最隐蔽的一个坑。板子的 `/boot/extlinux.conf` 用的是 `/boot/initrd`，而 L4T 定制的 `/init` 脚本会在**挂载根盘之前**执行 `modprobe pcie-tegra194`——因为 NVMe 根盘挂在 PCIe RC 控制器上，没有这个驱动就找不到根盘。

结果是：`/lib/modules/$(uname -r)/kernel/drivers/pci/controller/dwc/pcie-tegra194.ko` **永远不会被加载**。所有对这个路径的替换都不产生任何效果。

**实测证据**：`/lib/modules` 下确实是补丁版（md5 `63c4fef2`），但

```
/sys/module/pcie_tegra194/notes/.note.gnu.build-id  →  0fa223dd（出厂版）
```

**跑在内存里的还是出厂模块。**

**改动与校验**

解开 initrd，替换其中的 `pcie-tegra194.ko`，重新打包。校验必须做到「只改了目标文件」：

| 校验项 | 结果 |
|---|---|
| initrd 条目数 | 286（改前改后一致） |
| 文件数 | 177（一致） |
| `/init` 的 md5 | `a5555ff2`，19498 B（未变） |

**判据教训**：不能用磁盘文件的 md5 判断模块是否生效，必须用 **build-id**（`readelf -n`，或读 `/sys/module/*/notes/.note.gnu.build-id`）。磁盘上是新版、内存里是旧版，这种情况完全可能长期存在而不报错。

### 3.3 改动三：部署脚本的顺序与幂等

`/usr/local/bin/edma-ep-deploy.sh` 有两个独立缺陷。

**缺陷 a：`start` 早于 EPF 链接**

原脚本先 `echo 1 > start`，再建 EPF 符号链接。而 `start` 会触发 `init_notify` → `write_header`，此时 configfs 里还没有 function，找不到可发布的设备 → **BAR0 不发布**。

改为：**先链接 EPF，再 `echo 1 > start`**。

**缺陷 b：`ln -sfn` 在 configfs 上不生效**

configfs 的符号链接语义与普通文件系统不同，`ln -sfn` 不会覆盖已存在的链接，报：

```
rc_rx/rc_rx: Device or resource busy
```

脚本 `exit 1`，服务一直起不来。改为 `readlink` 判等 + `rm -f` 后重建，做到幂等。

同时修掉一个假阳性：BAR0 检测原来是 `dmesg | grep 'BAR0 phy_addr' | tail -1`，会 grep 到**历史行**，即使本次没发布 BAR0 也能"检测成功"。改为只看本次 `start` 之后新增的 dmesg 行。

**验证**：`start=1`、`/dev/orin_ep_uio` 存在、`RC_RX armed`、CBB 告警 0 条。

### 3.4 改动的能力边界

这三处改动让 EP 侧从「完全不建链」变成「100% 达标」。但必须明确一句：

> **这些改动的作用范围止于 EP 控制器。EP 侧做得再正确，也无法让 Host 的 PHY 重新启动。**

因为 EP 侧能做的只有「把自己准备好、然后开始发检测序列」——它不能替 Host 做任何事。PERST# 是单向的，Orin 没有能力对 Host 施加复位。

---

## 四、Host 侧软件手段为什么全部无效

这是本报告的核心。前面列了 14 种手段都失败，但「失败」本身不是结论，**为什么必然失败才是**。

### 4.1 先看一条软件复位请求是怎么走完的

在 PCIe 体系里，软件想让链路重新训练，请求的传递路径是固定的：

```
CPU 写配置空间寄存器（设置"意图位"）
    ↓  PCI 配置空间由 PCH 内 always-on 逻辑维持，可达
PCH 内的 LTSSM 状态机读到意图位
    ↓  需要 PHY 的 PLL / 时钟在运行才能执行状态转换
LTSSM 驱动 PHY 发出 TS1/TS2
    ↓
对端响应，链路重新训练
```

**这条链上，第 2 步是必经环节。** 配置空间只是一个「请求登记处」——`Link Control` 的 Retrain 位、Disable 位，`Link Control 2` 的 Compliance 位，都是**请求位**，真正的执行者是 LTSSM。

### 4.2 于是「写入能读回、状态机不动」就有了解释

这两个现象同时出现，恰好说明断点在第 2 步：

| 观察 | 说明什么 |
|---|---|
| 写 `0x0c10` 读回 `0x0c10` | 配置空间活着，请求位被成功锁存 |
| `Link Status` 的 Training 位恒 0 | 状态机没有执行，请求位无人消费 |
| `DLLLA` 恒 0 | 物理层没有产生任何链路活动 |

用一句话概括：**请求被登记了，但执行者已经停工。**

而执行者为什么停工？因为 PCH 的 PCIe 端口有一个硬件自主行为：**链路断开后，硬件判定该端口无设备，进入低功耗状态，关掉 PHY 的 PLL 和主时钟。** 这一步不经过操作系统，不受驱动控制，OS 全程无感（hotplug 关闭时连日志都没有）。

PLL 一关，LTSSM 就失去了时钟源，停在原地。配置空间因为挂在 always-on 电源上，仍然可读写——**这就是「活着但不能动」的成因。**

### 4.3 逐族分析：为什么每一类手段都注定失败

把 14 种手段按**传递路径**归类，失败原因就清楚了：

| 手段族 | 具体手段 | 传递路径 | 为什么无效 |
|---|---|---|---|
| **链路内请求** | Link Retrain、Link Disable 翻转、Enter Compliance | 配置空间 → LTSSM → PHY | 请求位被锁存，但 LTSSM 已停工，无人执行 |
| **下游复位** | Secondary Bus Reset | 配置空间 → 下游总线复位 | 只复位 **downstream**（EP），不复位 upstream 的 root port PHY；且 SBR 也需经 LTSSM 下达 |
| **纯软件枚举** | 端口 rescan、全局 rescan、remove + rescan | 内核枚举逻辑 | 只重建软件数据结构，不改变任何电气状态 |
| **驱动层重建** | `pcieport` 重绑、`pciehp` 重绑 | 驱动 probe/remove | 驱动不控制 PHY 的电源与时钟，只管理软件对象 |
| **PCI PM 状态** | D3hot → D0（两轮） | PM 状态机 | D3hot 下 PHY 本就关闭，回 D0 需要平台电源序列配合；即使回到 D0，PHY 也不会自动重新初始化 |
| **阻止低功耗** | 掉链前钉 D0（`power/control=on`、`d3cold_allowed=0`） | runtime PM | **关键**：runtime PM 只控制设备可见的 D-state，PHY 门控是链路层的硬件自主决策，**两者不在同一控制平面** |
| **槽位电源** | `slot/0/power` 0→1 | 槽位电源控制器 | `rc=1`，`Already disabled` —— 本槽 `PwrCtrl-`，**根本没有电源控制器** |
| **平台电源序列** | D3cold | ACPI `_PR3` → `_PS0` | 端口没有 `_PR3`，最多到 D3hot，**进不去 D3cold** |

**第 6 行需要特别强调**，因为它是"看起来最应该有效"的一条。之前一度以为「钉住 D0 就能阻止端口进入省电状态」，实测证明不能：

```
power/control = on          → 确认设备不进 D3
power_state  = D0           → 确认当前就在 D0
d3cold_allowed = 0          → 确认禁用了 D3cold
        ↓  此时制造掉链
LnkSta 仍然 = 0x1041        → 链路依旧不恢复
```

原因就是上面那句：**runtime PM 管的是"设备",PHY 门控管的是"链路"。** 前者是操作系统可写的策略，后者是 PCH 硬件在检测到链路丢失后的自主行为。钉住 D0 相当于「我声明这台设备要保持工作」，但硬件回答的是「这个端口已经没有设备了，我把它关掉省电」——两条逻辑各走各的。

### 4.4 核心论证：复位通道悖论

把 4.1 到 4.3 归结起来，是一个结构性的自锁：

```
要让链路重新训练
  → 必须让 LTSSM 执行状态转换
    → 必须让 PHY 有时钟
      → 必须让 PCH 重新给这个端口上电 / 释放门控
        → 需要一次"平台级复位"或"端口级电源循环"
          → 而软件能触发的所有复位，都需要经由 LTSSM 或经由链路
            ↑                                    ↓
            └────────── 回到起点（自锁）──────────┘
```

**换句话说：复位命令的传递路径，与已经失效的环节，是同一段。**

这不是"还没找到正确的命令"，而是**命令通道本身就在故障区域内**。这解释了为什么 14 种手段无一例外：它们全都属于"通过链路/通过 LTSSM 下达"这一类，注定撞上同一堵墙。

### 4.5 理论上能绕开链路的两条路，为什么都够不着

PCIe 规范里只有两类复位不依赖链路：

**① PLTRST（平台复位 / BIOS POST）**

走边带信号，复位整个 PCIe 域，强制 PCH 重新初始化所有 root port 的 PHY。

- 可行性：**确定有效**，实测重启 x86 后链路立刻恢复（`0x3044`、16GT/s x4）
- 问题：它是**平台级**的，软件层面没有"只复位一个 PCIe 域"的接口。`echo 1 > .../reset` 走的是 `reset_method=pm`，只作用于设备，不碰上游 PHY——实测无效，正是这个原因

**② PERST#（端点复位）**

走边带信号，不依赖链路，是规范里唯一能让 LTSSM 回到 Detect 的复位信号。

- 问题一：PERST# 是 **x86 单向输出给 Orin** 的信号。Orin 侧只能读电平，**不能驱动**。所以 Orin 无法用这个信号自救。
- 问题二：即使 Orin 能驱动，PERST# 复位的是**对端设备**。要救的是 Host 自己的 PHY，需要的是 Host 侧主动拉 PERST#（并且 PCH 要能感知这次断言）。
- 问题三：在现有接线下，PERST# 由 x86 平台产生，**软件没有控制权**——它没有暴露成可控的 GPIO/CPLD 通道。

**这两条路的共同点：都需要一个"物理层可控的复位源"。而在当前硬件上，这个复位源要么粒度太粗（PLTRST 是整机）、要么根本不可控（PERST# 由平台单向产生）。**

这就是「必须改硬件」的直接理由——不是不想在软件里解决，是软件层缺少一个物理抓手。

---

## 五、结论与硬件方案

### 5.1 结论

| 层 | 结论 | 状态 |
|---|---|---|
| A 层：EP 建链 | PERST# 无边沿导致建链回调永不触发，BAR 不发布、LTSSM 不启动 | ✅ 已修复（三处改动，见第三章） |
| B 层：Host 恢复 | 链路丢失后 PCH 门控 root port PHY，LTSSM 停摆；软件复位请求与故障点在同一通道内，自锁 | ❌ 软件无解（论证见第四章） |
| 整体 | **当前硬件形态下，运行中掉链不可恢复** | 需硬件方案 |

### 5.2 硬件方案及其有效性机理

四个方案，按「为什么不改硬件就做不到」的强度排序。

---

#### 方案 ①：载板引入可控 PERST#

**做法**：把 PERST# 的驱动源从平台固定输出改为可控源（CPLD 或 x86 GPIO → 缓冲器 → PERST# 网络），使 host 侧软件（或 CPLD 逻辑）能在任意时刻主动断言并释放一次 PERST#。

**为什么有效**——它精确补上了第四章缺失的那个抓手：

| 第四章的缺口 | 本方案如何补上 |
|---|---|
| 软件复位必须经 LTSSM 执行 | PERST# 是**边带信号**，不经过 LTSSM，不需要 PHY 时钟 |
| 复位通道与故障点重合 | PERST# 走**独立物理通路**，绕开了失效区域 |
| 需要一个物理层可控的复位源 | 可控 CPLD/GPIO 正是这个源 |

PERST# 断言时，按规范 root port 的 LTSSM 会回到 Detect 状态、PHY 重新上电；释放后重新走一遍完整的链路训练。**这正是软件手段做不到、而 PLTRST 能做到的那件事——本方案把它缩小到单个端口、并且变成可按需触发。**

**改板前必须确认的一点（重要）**

PERST# 复位的是**端点**。要让 Host 的 PHY 也重启，PERST# 的断言必须能被 **PCH 感知**。落地时要确认：

- 载板的 PERST# 是否由 PCH 的 `PERST#` 输出脚经缓冲器驱动？（大多数 x86 载板是）
- 如果是：把**缓冲器的输入侧**改为可控 CPLD/GPIO，PCH 就会随断言走一次规范定义的复位序列 → 方案成立
- 如果 PERST# 完全由外部独立产生、PCH 不感知：只能复位 EP，救不了 host PHY → 需要改用「端口电源循环」（下方备选）

**这个确认动作成本极低（看原理图即可），务必先做，避免改完板才发现复位不了上游。**

**备选强化**：若 PCH 不感知 PERST#，可由 CPLD 控制该端口的 3.3V 辅助电源做一次**端口级电源循环**，等效于给 PHY 断电再上电，效果等价于 PLTRST 但范围只限该端口。

---

#### 方案 ②：中间加 PCIe switch

**做法**：x86 与 Orin 之间插入一颗 PCIe switch，x86 接 switch 上游，Orin 接 switch 下游。

**为什么有效**——这是**换掉故障的拓扑位置**：

| 现状 | 加 switch 后 |
|---|---|
| x86 root port 直接连一个会消失的 EP | x86 root port 连一个**永不消失**的 switch |
| EP 一掉，root port 立刻感知 link down → 触发门控 | 上游链路两端都是常驻设备，**永远不会 link down**，门控永不触发 |
| 恢复需要 host 侧复位 PHY | EP 的掉线与重建，只影响 **switch 下游端口**，由 switch 自己的 LTSSM 处理 |

关键在于：**switch 的上游端口是 always-on 设备，不会掉线。** 于是"会掉链的那一段"从「PCH ↔ 设备」变成了「switch ↔ 设备」，而 switch 的下游端口不像 PCH 那样激进地门控 PHY——它本身就为热插拔场景设计，支持标准的下游端口重训练。

一句话：**把易失的链路挪到不受门控影响的那一段去。**

**代价**：BOM 成本、板上空间、额外的 PCIe 延迟（通常 <100ns，可忽略）、多一层配置与固件复杂度。是四个方案里最彻底、也最贵的。

---

#### 方案 ③：BIOS / 平台配置关闭 PHY 门控

**做法**：在 BIOS 中找到并关闭该端口的 RTD3 / D3Cold / L1 Substates / PHY 时钟门控选项。

**为什么有效**：如果门控行为来源于 BIOS 配置的电源策略，关掉它，PHY 就会保持供电与时钟，链路丢失后 LTSSM 仍在运行——此时 Retrain 这类软件手段就**能生效了**。

**现状**：已排查过 `PCIe Power Gating`、`Link Down power saving` 两个显式名称，未找到。Meteor Lake 平台上这类选项常见的实际名称：

- `RTD3` / `Runtime D3 Support`
- `D3Cold Support`
- `L1 Substates`（尤其 `L1.2`）
- `PCIe Root Port Power Gating`
- `PCIe Clock Gating`
- `ASPM` 相关子项

位置通常在 **PCH-IO → PCI Express Configuration → 具体端口子菜单** 里，需要按端口逐个展开。

**这是四个方案里唯一不用改板的**，所以值得在联系 BIOS 厂商时作为第一个问题提出来。但不能把它当作主要方案——它依赖厂商是否暴露这个选项，不可控。

---

#### 方案 ④：上电时序约束（过渡方案）

**做法**：保证 Orin 永远先于 x86 上电完成。靠 PSU 时序、延时上电模块、或操作规范约束。

**为什么有效**：绕开触发条件。Orin 先起 → x86 上电时 PERST# 正常产生边沿（实测中断计数 2）→ 建链回调正常触发 → 链路一次建好。

**局限，必须说清楚**：这是**规避**，不是**修复**。

- 它解决"开机建链失败"
- 它**不解决**"运行中掉链"——一旦 EP 因任何原因掉线（Orin 重启、误 unbind、供电抖动），仍然不可恢复

**定位**：零成本、已验证、立刻可用。作为过渡方案和兜底约束是合格的，但不能作为最终方案提交。

### 5.3 方案对比与推荐

| 方案 | 有效性 | 成本 | 解决"运行中掉链" | 推荐度 |
|---|---|---|---|---|
| ① 可控 PERST# | 高（需确认 PCH 感知） | 中（载板改版一轮） | ✅ | **★★★ 首选** |
| ② 加 PCIe switch | 最高（拓扑级） | 高（BOM + 空间 + 复杂度） | ✅ | ★★☆ 彻底但贵 |
| ③ BIOS 关门控 | 不确定（依赖厂商） | 零（若选项存在） | 部分 | ★★☆ 先问，别指望 |
| ④ 时序约束 | 确定（仅开机场景） | 零 | ❌ | ★☆☆ 过渡用 |

**推荐路径**

1. **立刻**：落地方案 ④ 作为过渡，现场不再出现开机建链失败。
2. **并行**：向 BIOS 厂商确认方案 ③ 的选项是否存在（零成本，问一句的事）。
3. **主线**：推进方案 ① —— 先看原理图确认 PERST# 的驱动源与 PCH 感知关系（一天内可确认），确认可行后改板。
4. **若 ① 的前提不成立**（PCH 不感知 PERST#，或载板无改版窗口）：直接上方案 ②，用 switch 一劳永逸。

### 5.4 过渡期的运维约束

在硬件方案落地前，必须把边界划清楚，避免现场误触发不可恢复的故障：

1. **允许** `systemctl restart edma-ep`
   实测**不会断链**（`start 0→1` 不重跑 `core_init`，Host 全程 `0x3044` 无感），常规 EP 服务重载是安全的。
2. **禁止**对 `141a0000.pcie-ep` 做 unbind / rebind
3. **禁止** Orin 整机重启或掉电

一句话：**Orin 的软件栈可以随便重启，Orin 的机器不能重启。**

另外：**BAR4 地址随 BIOS 资源分配变化**（本次 `0x80000000`，上次 `0x80600000`）。程序必须运行时从 `/sys/bus/pci/devices/0000:02:00.0/resource4` 读取，**不得硬编码**。

### 5.5 遗留项

| 项 | 说明 |
|---|---|
| `systemctl start` 陷阱 | 对已 active 的单元是**空操作**，必须用 `restart`。否则会出现「服务显示 active、但 `start=0`、EP 根本没建链」的假象，且不报错 |
| restart 后 function 是否真正重发布 | 已验证不断链，但新 function 有没有真正重新发布，尚未单独验证 |
| 完整 DMA 压测 | 未做。已验证到「BAR0 读通路 + 中断武装」这一层；x86 侧缺 `gcc`/`make`，无法编译测试程序 |
| 方案 ① 的 PCH 感知确认 | 需查载板原理图，是改板前的前置条件 |

---

## 六、复现与验证步骤

为了在不重启 x86 的前提下反复复现「EP 掉链 → 重新出现」，采用**单独重新绑定平台设备**的方式，只影响 EP 控制器，不碰 NVMe 与 WiFi 所在的 RC 控制器。

**拆链（约 8 秒）**

```bash
C=/sys/kernel/config/pci_ep/controllers/141a0000.pcie-ep
echo 0 > $C/start
sleep 2
rm -f $C/rc_rx
rmdir /sys/kernel/config/pci_ep/functions/tegra_pcie_dma_epf/rc_rx 2>/dev/null
rmmod pci_epf_dma_test 2>/dev/null
echo 141a0000.pcie-ep > /sys/bus/platform/drivers/tegra194-pcie/unbind
```

此时 Host 侧应立刻观测到 `LnkSta` 从 `0x3044` 掉到 `0x1041`。

**重新建链（约 15 秒）**

```bash
echo 141a0000.pcie-ep > /sys/bus/platform/drivers/tegra194-pcie/bind
# 等 CTRL 目录回来（最多 20 秒）
systemctl restart edma-ep.service     # 注意必须是 restart，不是 start
```

**判定标准**

| 侧 | 达标条件 |
|---|---|
| Orin | `start=1`、dmesg 有 `BAR0 phy_addr`、CBB 告警 0 条 |
| Host | `LnkSta=0x3044`、`SltSta` PresDet=1、`02:00.0` 出现、配置读非 `ffffffff` |

按上述步骤复现，**Orin 侧每次都能达标，Host 侧每次都不达标** —— 这组对照本身就是第四章结论的直接证据：EP 侧已经修好了，剩下的全部卡在 Host。

> ⚠️ **该操作会断链，断链后只能重启 x86**。仅在允许重启 x86 的窗口内执行。

---

## 七、排查过程中的误判与纠正

| 误判 | 事实 | 纠正方式 |
|---|---|---|
| 平台是 JetPack 5.1.3 / L4T 35.5.0 | 实际 R36.4.4 / JP 6.2.1 / 内核 `5.15.148-tegra` | 以 `/etc/nv_tegra_release` 为准 |
| Host 端口有热插拔能力就能救回来 | `HotPlug+` 只代表能感知事件，`PwrCtrl-` 代表**不能拉 PERST#** | 分清「能感知」与「能控制」 |
| 磁盘上 KO 的 md5 变了就等于模块生效 | 模块由 `/boot/initrd` 内的副本决定 | 用 **build-id** 判定实际加载的模块 |
| 用 `modprobe -r pcie_tegra194` 重载驱动 | 会同时卸掉 WiFi 与 NVMe，直接失联 | 只通过重启生效 |
| 链路死了以后钉 `power/control=on` 能唤醒 | 那是无效对照，必须在**链路健康时**先钉住 | 重做实验，结论仍失败，但排除法才成立 |
| 钉住 D0 就能阻止 PHY 门控 | runtime PM 与 PHY 门控不在同一控制平面 | 见 §4.3 第 6 行 |
| `lspci -s XX:XX.X` 可用退出码判断存在 | lspci 无匹配也返回 0 | 看输出内容，或查 `/sys/bus/pci/devices/` |
| `systemctl start` 能重启服务 | 对已 active 的单元是空操作 | 一律用 `restart` |

---

## 附录 A：环境与关键文件

**主机**

| 角色 | 地址 | 账号 |
|---|---|---|
| x86 (RC) | `10.16.10.106` | `xilect` |
| Orin (EP) | `10.16.10.21` | `nvidia` |

**源码与产物（Orin 侧）**

| 项 | 路径 |
|---|---|
| 内核源码树（R36.4.4，SUBLEVEL=148） | `/home/nvidia/leonyu/r3644_src/Linux_for_Tegra/source/kernel/kernel-jammy-src/` |
| 补丁文件 | `drivers/pci/controller/dwc/pcie-tegra194.c` |
| 补丁版 KO（276816 B，md5 `63c4fef2…`） | `/home/nvidia/leonyu/ko_r3644_patched/pcie-tegra194.ko` |
| initrd 备份 | `/boot/initrd.bak-20261204-101047` |
| 部署脚本 | `/usr/local/bin/edma-ep-deploy.sh`（备份 `.bak-20261204`、`.bak-105027`） |

**编译命令（外部模块方式）**

```bash
B=/tmp/tegbuild_r3644
cp $DWC/pcie-tegra194.c $B/
printf 'obj-m := pcie-tegra194.o\nccflags-y += -I%s\n' "$DWC" > $B/Makefile
make -C /usr/src/linux-headers-5.15.148-tegra-ubuntu22.04_aarch64/3rdparty/canonical/linux-jammy/kernel-source \
     M=$B ARCH=arm64 modules -j12
```

## 附录 B：回滚方式

```bash
# 驱动回滚
D=/lib/modules/$(uname -r)/kernel/drivers/pci/controller/dwc
cp -f $D/pcie-tegra194.ko.pre-patch-1446 $D/pcie-tegra194.ko && depmod -a && reboot

# initrd 回滚
cp -f /boot/initrd.bak-20261204-101047 /boot/initrd

# 部署脚本回滚
cp -f /usr/local/bin/edma-ep-deploy.sh.bak-20261204 /usr/local/bin/edma-ep-deploy.sh
```

## 附录 C：关键判据速查

判定「链路是否真的通了」，看这几个数就够，不要被 `lspci` 的退出码误导（无匹配也返回 0）：

```bash
# Host：DLLLA 必须在
setpci -s 00:1c.0 CAP_EXP+0x12.w     # 期望 0x3044；故障为 0x1041
setpci -s 00:1c.0 CAP_EXP+0x1a.w     # 期望 0x0040（PresDet=1）
setpci -s 02:00.0 0x00.l             # 期望 229a10de；链路断为 ffffffff

# Orin：EP 是否真的建链
cat /sys/kernel/config/pci_ep/controllers/141a0000.pcie-ep/start   # 期望 1
dmesg | grep 'BAR0 phy_addr'         # 期望有输出，且与 Host 读到的 ep_phy_addr 一致

# 确认实际加载的模块版本（不是磁盘上的）
cat /sys/module/pcie_tegra194/notes/.note.gnu.build-id | xxd | head -1
```

---

*本报告基于 2026-12-04 的实测数据整理，所有寄存器值均来自现场读取，未做推测性填充。方案 ① 的有效性前提已在 §5.2 中明确标注为"待确认项"。*


# pcie调试方法：
1.测试X86和ORIN通信正常:0000:02:00.0为orin的bdf，对应值`10de:229a`
```shell
sudo setpci -s 0000:02:00.0 VENDOR_ID DEVICE_ID
```
