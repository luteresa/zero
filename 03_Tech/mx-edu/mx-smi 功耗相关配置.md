---
title: mx-smi 可配置参数手册
aliases:
  - mx-smi set 参数
  - 功耗墙与 DPM 级别
tags:
  - mx-edu
  - GPU
  - mx-smi
  - 运维
created: 2026-12-01
updated: 2026-12-01
---

# mx-smi 可配置参数手册

> [!abstract] 这份笔记解决什么问题
> `mx-smi --help` 里几十个 `--set-`，真正能动的其实只有十几个，而且**大多数不是"设成某个值"，而是"设一个上限"**。这份手册按"能不能数值化设置"把参数分成四类，每一类给出：语法、取值域、取值范围怎么查、生效与失效时机、怎么验证设成功了、以及可以做哪种对照实验。

## 目录

- [[#0 先读再设：范围不在这份文档里，在你的卡上]]
- [[#1 功耗类：唯一能写数字的一类]]
  - [[#功耗参数的三层结构]]
  - [[#1.1 功耗墙：misc --set-board-power-limit]]
  - [[#1.2 电源模式：--set-power-mode]]
- [[#2 频率类：只能封顶级数，不能写 MHz]]
  - [[#2.1 DPM 上限：--set-dpm-max]]
    - [[#各 IP 要不要一个个设？——要分开设，但只有 xcore 有得设]]
    - [[#为什么 soc / dnoc / vpue / vpud / ccx 的频率在变、电压不变]]
    - [[#读 cur 的正确姿势：它报的是瞬时工作点，不是你的配置]]
  - [[#2.2 持久模式：--set-persistence-mode]]
- [[#3 运维与诊断开关]]
  - [[#3.1 运维模式：misc --set-op-mode]]
  - [[#3.2 固件日志：misc --set-fw-loglevel]]
  - [[#3.3 其它三个开关]]
  - [[#3.4 MetaXLink 复位：mxlk --set-state]]
- [[#4 资源切分类：改的是"谁能用多少"，不是"跑多快"]]
  - [[#4.1 sGPU 软切分]]
  - [[#4.2 VM 虚拟化]]
- [[#5 破坏性操作：能不用就不用]]
- [[#6 全参数范围总表]]
- [[#7 四组对照实验：怎么测出参数的影响]]
  - [[#7.1 实验设计的三条铁律]]
  - [[#7.2 实验 A：功耗墙扫描]]
  - [[#7.3 实验 B：DPM 上限扫描]]
  - [[#7.4 实验 C：电源模式 × 持久模式]]
  - [[#7.5 实验 D：数据模式对测量的污染]]
  - [[#7.6 一键扫描脚本]]
- [[#8 记录模板]]
- [[#9 九条坑]]
- [[#10 实测记录：MXN300-U]]
  - [[#10.1 先说结论：这张卡现在被压着跑]]
  - [[#10.2 真实可设范围]]
  - [[#10.3 一个要现场确认的矛盾：max 是 13，表里有 14]]
  - [[#10.4 mc 只有一档，意味着什么]]
  - [[#10.5 这张卡的效率拐点]]
  - [[#10.6 本机推荐的起步动作]]

---

## 0 先读再设：范围不在这份文档里，在你的卡上

同一个参数在不同型号、不同固件版本上的取值范围是不一样的。**任何"最大能设多少"的答案，都必须从机器上读出来**，手册只负责告诉你"去哪儿读"。

```shell
# ① 功耗墙的默认值 / 当前值 / 上限 / 下限（这四个数就是取值范围）
mx-smi misc --show-board-power-limit -i 0

# ② 哪些 IP 可以设性能级别、各自最高几级
mx-smi --show-dpm-max -i 0

# ③ 每一级对应多少频率、多少电压（这才是"级别"的实际含义）
mx-smi --show-dpm all -i 0

# ④ 当前停在哪一级
mx-smi --show-dpm cur -i 0
```

这三条命令的关系是：

```mermaid
flowchart LR
  P["misc --show-board-power-limit<br/>min / max / default"] --> W["功耗墙可设区间"]
  D["--show-dpm-max<br/>每个 IP 的最高级"] --> L["级别可设区间 0 ~ N"]
  A["--show-dpm all<br/>每级 → 频率 + 电压"] --> M["级别 → 物理量的映射"]
  W --> S["一次 set 的合法输入"]
  L --> S
  M --> S
```

> [!important] 一个必须先建立的概念
> `--set-dpm-max xcore,7` 的意思是"**最高只准到 7 级**"，不是说"锁死在 7 级"。空闲时它照样会掉到最低档（MXN300-U 上是 **0 级 / 528MHz**，不是 1 级）。想要"一直顶着"，需要同时满足三件事：`--set-power-mode 1`、`--set-dpm-max` 放到最高、`--set-persistence-mode 1`，**并且有持续负载**。四条缺一条，`--show-dpm cur` 就不会停在你想要的级别上。

---

## 1 功耗类：唯一能写数字的一类

### 功耗参数的三层结构

在逐个看命令之前，先把"功耗相关"拆成三层，就不会再混：

| 层 | 作用 | 对应参数 | 取值性质 |
| --- | --- | --- | --- |
| **预算层** | 允许多少瓦 | `misc --set-board-power-limit` | **连续数值**（本机 60–250W，整数） |
| **工作点层** | 用多大的电压、多高的频率、空闲怎么办 | `--set-power-mode`、`--set-dpm-max`、`--set-persistence-mode` | 离散挡位 / 开关 |
| **观测层** | 现在多少伏、多少安、多少瓦 | `--show-board-power`、`--show-pmbus-power`、`--show-dpm cur/all`、`--show-clocks all`、`--show-clk-tr` | 只读，写不了 |

**所以"只能设挡位"这个说法只对了一半**：

- **功耗**：能写数字。可以设 187W 这种任意整数，不必是 200 / 210 这种跳档。
- **频率**：只能选挡。没有 `--set-clocks 1500` 这种写法，只有"最高到第几级"。
- **电压**：既不能写数字，也没有专门挡位。它跟着 DPM 级别走，唯一能整体抬一档的是 `--set-power-mode 1`。
- **电流**：写完就没有。它由电压和负载共同算出，没有任何入口。

功耗相关的**可写参数一共 4 个**：功耗墙 1 个（数值型）+ 电源模式、DPM 上限、持久模式 3 个（挡位型）。其余全是只读。

> [!warning] 最容易踩的误解：功耗墙不是"设定功率"
> 设成 250W 不代表卡会跑 250W，而是"最多允许 250W"。实际功耗仍由负载决定——空载时可能只有 40W。
> 它更像**断路器额定值**，不是**油门**。想让它多吃电，只能加负载或提高频率上限。

#### 四个参数一句话对照

| 参数 | 管什么 | 完整命令（本机 `-i 0`） | 本机合法值 | 读回命令 | 需 root | 失效时机 |
| --- | --- | --- | --- | --- | --- | --- |
| `misc --set-board-power-limit` | 允许多少瓦（预算） | `mx-smi misc --set-board-power-limit 200 -i 0` | 60–250，整数 1W 步进 | `mx-smi misc --show-board-power-limit -i 0` | 手册未注明，按 root 准备 | warm reset / 重启 |
| `--set-power-mode` | 电压档位 + 允许的功耗上限 | `mx-smi --set-power-mode 1 -i 0` | `0` Normal / `1` High | `mx-smi --show-power-mode -i 0` | 否 | warm reset / 重启 → Normal |
| `--set-dpm-max` | 某 IP 最高能到第几级 | `mx-smi --set-dpm-max xcore,13 -i 0` | xcore 0–13；soc/dnoc/vpue/vpud/ccx 0–2；mc 只有 0 | `mx-smi --show-dpm-max -i 0`、`--show-dpm cur -i 0` | **是**（手册明确） | warm reset / 重启 |
| `--set-persistence-mode` | 空闲要不要掉级 | `mx-smi --set-persistence-mode 1 -i 0` | `0` 关 / `1` 开 | `mx-smi --show-persistence-mode -i 0` | 否 | warm reset / 重启 → Disable |

> [!warning] 一个极易踩空的读回
> `mx-smi misc --show-power-state` **不是**电源模式的回读。官方说明是"显示设备各 IP 电源状态，如 Xcore、显存、DMA 及 PCIe 等"。要看 Normal/High，用 `--show-power-mode`。

#### 设置的推荐顺序

四个参数互不覆盖，但顺序影响**中间态是否可解释**：

1. `--set-power-mode 1` —— 先解锁高压工作点，后面的级别才有意义；
2. `--set-dpm-max <IP>,<level>` —— 再定"最高到第几级"；
3. `misc --set-board-power-limit <W>` —— 最后设预算，避免前面两步的瞬时拉高被误判为超墙；
4. `--set-persistence-mode 1` —— 只在需要"空闲也不掉级"时加，否则会抬高待机功耗；
5. 复核：`--show-power-mode` / `--show-dpm-max` / `misc --show-board-power-limit` 三条读回，再看 `--show-dpm cur` 是否落在预期级别。

反向操作（全部回默认）时，**一条 `mx-smi -r -i 0`（warm reset）最干净**，四个参数一起复位；但 warm reset 需要 root，且只在部分机型验证过，量产环境更稳妥的做法是逐条设回默认值。

### 1.1 功耗墙：misc --set-board-power-limit

> [!info] 先对齐术语：TBP 就是"整板功耗"
> **TBP = Total Board Power**，直译整板功耗，指**整张板卡**从供电接口吃进来的总功率，包含 GPU 芯片 + HBM 显存 + VR 供电转换损耗 + 板载器件。厂商文档里常和 TGP（Total Graphics Power）、TDP（Thermal Design Power）混着用，同一个数在 `mx-smi` 里的字段名是 `Board power limit`。
>
> | 术语 | 覆盖范围 | 在 `mx-smi` 里对应 |
> | --- | --- | --- |
> | **TBP / TGP / 整板功耗** | 整张卡（芯片 + 显存 + VR 损耗 + 板载） | `misc --set-board-power-limit` 设的就是它；`--show-board-power` 读的也是它 |
> | 芯片功耗（die / ASIC power） | 只有 GPU 芯片本身 | `--show-pmbus-power` 更接近这个口径 |
> | TDP | 散热设计功耗，是**散热方案**要满足的指标，通常按 TBP 定 | 不直接对应某条命令 |
>
> 所以"设置 TBP"就是**设功耗墙**——本书其余部分统一叫"功耗墙"，指的都是同一件事：`mx-smi misc --set-board-power-limit <W>`。
>
> 三条推论：
> - **TBP 是上限不是实际值。** 你的卡 default 250W、current 200W、lower 60W，设 250 只表示"最多允许 250W"，空载照样只有几十瓦。
> - **TBP ≠ 芯片拿到的功率。** 中间有 VR 转换损耗（一般 5–10%），芯片侧永远小于 TBP。所以拿 TBP 去反推芯片功耗会系统性偏高。
> - **多卡要按 TBP 算总账。** 8 卡 × 250W = 2kW，这是选电源、算风道的口径；按芯片功耗算会低估。

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi misc --set-board-power-limit <瓦数> -i <GPU-ID>` |
| 单位 | W（整数） |
| 取值域 | `--show-board-power-limit` 报的 **下限 ~ 上限** |
| C500 参考上限 | 350W（整板） |
| 默认值 | 由 BIOS/固件给定，`--show-board-power-limit` 的 `default` 字段 |
| 权限 | 手册未注明需 root（改硬件预算，建议以 root 执行） |
| 生效 | 立即 |
| 失效 | **warm reset 或重启后恢复默认** |
| 影响面 | 整板功耗预算，进而影响能维持的 DPM 级别 |

```shell
# 先看
mx-smi misc --show-board-power-limit -i 0
```

输出里会有四类值，对应关系是：

| 字段 | 含义 | 怎么用 |
| --- | --- | --- |
| default | 出厂默认功耗 | 实验结束复位用这个值 |
| current | 当前生效值 | 判断是不是被人改过 |
| min | 可设下限 | 扫描实验的左边界 |
| max | 可设上限 | 扫描实验的右边界；超过直接被拒 |

```shell
# 再设：把 0 号卡压到 300W
mx-smi misc --set-board-power-limit 300 -i 0

# 验证：看 Cap 是否变成 300W
mx-smi --show-board-power -i 0
mx-smi -i 0 | grep -i pwr
```

> [!warning] 三个反直觉的点
> **一，压低了不一定更稳，可能更慢。** 功耗墙是硬预算，压到 300W 后满载会先撞墙，`--show-clk-tr` 里 `Over Power` 变 `Active`，频率被反复拉低，算力可能掉得比功耗还多。
> **二，设高了不会超频。** 超过 `max` 会被拒绝；即使设到 `max`，能不能跑满还取决于供电与散热。
> **三，它不持久。** 重启就没了。所有依赖它的脚本，必须在开机流程里重设一次。

> [!note] 系列差异
> 手册标注该选项"**仅部分系列支持**"。如果你的 `--show-board-power-limit` 报错或没有输出，说明这张卡不支持软设功耗墙，只能靠 BIOS 或整机供电策略。先跑 `mx-smi misc --help | grep power` 确认本机固件有没有这个子项。

### 1.2 电源模式：--set-power-mode

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi --set-power-mode {0\|1} -i <GPU-ID>` |
| 取值域 | `0` = Normal，`1` = High |
| 默认 | `Normal` |
| 权限 | 手册未注明需 root（`--set-dpm-max` 才是明确标注的） |
| 生效 | 立即 |
| 失效 | warm reset / 重启后回 `Normal` |
| 影响面 | High 模式**抬高电压**，允许设备跑到更高功耗 |

这是 `mx-smi` 里**唯一会直接影响电压的开关**。官方对 `--show-power-mode` 的描述是"分为普通模式和高功耗模式（**增加电压**）"，所以它不给你写 mV，但确实改了工作点。

```shell
mx-smi --set-power-mode 1 -i 0
mx-smi --show-power-mode -i 0      # 确认输出 High
```

> [!tip] 什么时候值得开 High
> 需要跑满峰值性能的验收、跑分、长稳测试时开。日常共享集群不建议常开——空闲功耗会上去，机柜整体 PUE 变差。

---

## 2 频率类：只能封顶级数，不能写 MHz

`mx-smi` **没有** `--set-clocks 1500` 这种写法。频率的控制粒度是"性能级别（DPM level）"，而级别与频率、电压是固件里写死的一张表，你只能选级别，不能改表。

### 2.1 DPM 上限：--set-dpm-max

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi --set-dpm-max <IP>,<级别> -i <GPU-ID>` |
| 取值域 | 级别 `0 ~ N`，N 由 `--show-dpm-max` 给出 |
| 常见上限 | MXC500 xcore 到 9 级；曦云 C600U 最高 8 级 |
| 权限 | **root** |
| 生效 | 立即（下一调度周期） |
| 失效 | warm reset / 重启后恢复默认 |
| 影响面 | 该 IP 的最高工作点，间接决定频率与电压上限 |

**可设的 IP**（每个域一条命令，不支持一次设多个）：

| IP | 管什么 | 调它的典型目的 |
| --- | --- | --- |
| `xcore` | 计算核心 | 限算力、降温、省电，最常调 |
| `mc` | 显存控制器 | 限显存带宽，测"算力够但带宽不够"的场景 |
| `soc` | 片上系统总线 | 一般不动 |
| `dnoc` | 数据网络 | 多卡通信相关，排查链路瓶颈时可试 |
| `vpue` / `vpud` | 编解码 | 视频转码场景限功耗 |
| `ccx` | CPU 侧互连 | 一般不动 |

```shell
# 看有哪些 IP、各自最高几级
mx-smi --show-dpm-max -i 1

# 把 1 号卡的 xcore 封到 7 级（root）
mx-smi --set-dpm-max xcore,7 -i 1

# 要把多个域都限住，就多跑几条——但每个域要按自己的档位数另给值
mx-smi --set-dpm-max xcore,7 -i 1
mx-smi --set-dpm-max soc,1   -i 1
mx-smi --set-dpm-max dnoc,1  -i 1

# 验证：cur 的 xcore 不应超过 7
mx-smi --show-dpm cur -i 1
```

#### 各 IP 要不要一个个设？——要分开设，但只有 xcore 有得设

七个域是七个**互相独立**的旋钮，一条命令只写一个域。但它们并不都需要动。以实测机 MXN300-U 为例，把 `--show-dpm-max` 和 `--show-dpm all` 对起来看：

| IP | 本机上限 | 表里档位数 | 能调吗 | 什么时候才动它 |
| --- | --- | --- | --- | --- |
| `xcore` | 13 | 15（0–14，528–1900MHz） | **能，唯一真正该动的** | 限算力、卡能效拐点 |
| `mc` | 0 | **只有 1 个**（8000Mbps / 820mV） | **调不了** | 无档位可选，写 `mc,0` 等于没改 |
| `soc` | 2 | 3（0–2） | 形式上调得了 | 已经顶格，只能往下降，没理由降 |
| `dnoc` | 2 | 3（0–2） | 形式上调得了 | 同上；排查多卡链路时才考虑 |
| `vpue` / `vpud` | 2 | 3（0–2） | 形式上调得了 | 同上；只在纯视频转码场景才值得动 |
| `ccx` | 2 | 3（0–2） | 形式上调得了 | 同上，一般不动 |

结论一句话：**七个域都要单独设，但除了 `xcore`，其余六个的"设置"就是把它们维持在出厂上限 2，不需要你做任何事。** 真正会让性能变化的只有 `xcore` 那一条。

> [!warning] "不设它"和"设成 0"是两件事，别混
> 空载时 `--show-dpm cur` 报 `soc: 0`，那是**自动降下来的**——一旦有活，它会自己爬回 2。这是"不设"，是你要的状态。
>
> 而 `mx-smi --set-dpm-max soc,0` 是把**天花板钉死在 0**，从此它永远上不去。这两者读数在空载时看起来一模一样，后果却完全不同。
>
> | 做法 | 命令 | 空载 cur | 满载能不能升 | 结论 |
> | --- | --- | --- | --- | --- |
> | 保持默认（推荐） | 什么都不做 | 0 | ✅ 能升到 2 | 正确 |
> | 压到 0 | `--set-dpm-max soc,0` | 0 | ❌ 永远 0 | 不要做 |
> | 压到 1 | `--set-dpm-max soc,1` | 0 | ⚠️ 只到 1 | 仅在确有必要时 |
>
> 判断"要不要限某个域"的依据不是它现在读数是多少，而是**满载时它会不会顶到 2**。空载读数不能作为限流的理由。

> [!warning] 别用 `for ip in xcore mc soc; do --set-dpm-max "$ip",7; done` 这种循环
> 各域的**级别号是各自独立的编号**，不是同一套工作点：`xcore` 的 7 级是 1414MHz，`soc` 只有 0–2 三个档位，给它传 7 直接越界。想让多个域都限住，必须按各自的档位数分别给值。
>
> 另一个后果是：`--show-dpm all` 那张表把七个域排在同一行水平上，容易误读成"同一列 = 同一工作点"。实际上第 7 列的 `xcore` 是 1414MHz@760mV，而 `mc` 那一列根本不参与列对齐（它只有一格）。横向不可比，纵向才是同一个域。

#### 为什么 soc / dnoc / vpue / vpud / ccx 的频率在变、电压不变

从 MXN300-U 的表里能看出一个规律：这五个域各自有 3 个频率点，但**电压全都钉在 820mV**。xcore 那行才是"频率涨、电压跟着涨"（750 → 910mV）。这不是数据缺失，是两类域的调压方式不同：

| | 调频 | 调压 | 功耗随档位怎么变 |
| --- | --- | --- | --- |
| `xcore` | ✅ 15 档 | ✅ 750–910mV，8 个台阶 | 动态功耗 ≈ `C·V²·f`，**V 和 f 同时变，是平方级** |
| 其余五个域 | ✅ 3 档 | ❌ 固定 820mV | V 固定 → `P ∝ f`，**线性**，且基数很小 |

> 上面第二行说的是**这台 MXN300-U** 的固件策略。C500 上这几个域是分档调压的（700/750/800mV，见紧随其后的表），所以"电压分不分档"取决于型号与固件，不取决于域本身。但下面三条结论两种情况都成立：省的电少、压了可能更糟、多数时候它们本来就停在 0 档。

这两行的差别决定了"值不值得调"：

- **省不下多少电。** 这些域本身只有几瓦到十几瓦的量级，而 xcore 是几百瓦。就算把它们从 2 档压到 0 档，全板功耗的变化通常落在测量噪声里，救不了散热。
- **压了可能更糟。** `soc` 是片上总线，`dnoc` 是数据网络（多卡通信走的路径）。把它们封低之后，算力侧可能一点不掉，但带宽相关负载会变慢——表现为"`xcore` 还在 13 级，吞吐却掉了"，这种故障极难归因。
- **多数时候它们在 0 档待着。** 这三个档位是按**该单元自己的活动量**自动爬的，不是跟你跑什么 kernel 走。纯计算负载（`mxvs ops`、矩阵乘）基本不驱动 `vpue`/`vpud`（那是编解码域），它们常年停在 0。

所以答案是：**不需要单独设，设 `xcore` 就够了。** 真要裁功耗，裁预算（功耗墙）比裁这些域有效得多，而且不会被负载绕过。

> [!tip] 判断某个域到底要不要管的唯一方法
> 加载状态下看每个域的**当前**级别，而不是看上限：
> ```bash
> mx-smi --show-dpm cur -i 0
> ```
> 如果 `soc`/`dnoc` 在负载下仍然停在 0–1 档，说明它们本来就是闲置的，**给它设上限等于什么都没做**；只有当某个域长期顶在 2 档、并且你确实在跑依赖它的负载（比如多卡通信打满 dnoc）时，才值得考虑单独限一限。

#### 读 cur 的正确姿势：它报的是瞬时工作点，不是你的配置

刚上手最容易误判的一条命令。空载时它长这样：

```text
DPM current performance level
    xcore                                     : 0
    mc                                        : 0
    soc                                       : 0
    dnoc                                      : 0
    vpue                                      : 0
    vpud                                      : 0
    ccx                                       : 0
```

**七个 0 不代表设置失败**，只代表这张卡此刻没活干（xcore 停在 0 级 = 528MHz@750mV，整板功耗约几十瓦）。`cur` 回答的是"现在停在哪一级"，`--show-dpm-max` 回答的才是"允许到哪一级"，两个命令问的不是同一件事。

验证是否真能升档，必须**一边加载一边采**：

```bash
mxvs ops --mode 1 -d 0 -i 600 &
PID=$!
for t in 5 10 20 30; do
  sleep 5
  printf "t=%2ss  " "$t"
  mx-smi --show-dpm cur -i 0 | awk '/xcore|soc|dnoc/{printf "%s=%s ",$1,$3}'
  echo
done
wait $PID
```

读数怎么解读：

| 看到的现象 | 含义 | 下一步 |
| --- | --- | --- |
| 全 0，且 `--show-board-power` 只有几十瓦 | 真空载 | 起负载再测 |
| 已加载，xcore 仍为 0 | 负载没打到这张卡 | 核对 `-d` 编号（`mx-smi -L` 拿 UUID 对应） |
| 升到 10 级以上又回落 | 撞功耗墙或温度墙 | `--show-clk-tr` 看 `Over Power` / `Over Temperature` 是否 Active |
| 稳定停在 6–7 级，未撞墙 | 上限被压低了 | 读回 `--show-dpm-max`，或 `--set-persistence-mode` 没开 |
| 一直停在最高级但频率仍偏低 | 正常——级别只是允许值，实际频率还受温度/功耗调节 | 对比 `--show-clock` 与 `--show-dpm all` 同档标称值 |

最后一行是这张表的重点：**级别到了 ≠ 频率到了**。`cur` 说 13 级，`--show-clock` 可能只报 1720MHz 而不是标称的 1800MHz，那是热或电在起作用，不是设置没生效。

级别与物理量的对应，用 `--show-dpm all` 读（下表为 C500 课件示例值，**换型号/固件会变**）：

| 域 | 级数 | 频率（MHz，级 0 → 最高） | 电压（mV） |
| --- | --- | --- | --- |
| xcore | 0–9 | 429 / 600 / 686 / 750 / 800 / 900 / 960 / 1000 / 1067 / 1125 | 700 → 800 |
| mc | 0–4 | 400 / 514 / 666 / 1600 / 1800 | 700 恒定 |
| soc | 0–2 | 514 / 720 / 1200 | 700 / 750 / 800 |
| dnoc | 0–2 | 525 / 1200 / 1400 | 700 / 750 / 800 |
| vpue | 0–2 | 536 / 833 / 1071 | 700 / 750 / 800 |
| vpud | 0–2 | 525 / 840 / 1050 | 700 / 750 / 800 |
| ccx | 0–2 | 536 / 833 / 1250 | 700 / 750 / 800 |

> [!important] 这张表解释了"为什么我只能设级别"
> 频率与电压是**成对**给出的：想上 1125MHz 就必须给 800mV，没有"高频低压"这种组合可选。所以设级别 = 同时设了频率和电压，这也是 `mx-smi` 不提供独立电压接口的原因。

> [!info] 上面是 C500 课件值，你的卡不一样
> 实测机 MXN300-U 是另一套档位：xcore 有 **15 档（0–14）**、528–1900MHz、750–910mV，而且 `mc` **只有一个档位**、根本调不动。逐项对照见 [[#10 实测记录：MXN300-U]]。别把 C500 的数字套到这张卡上。


### 2.2 持久模式：--set-persistence-mode

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi --set-persistence-mode {0\|1} -i <GPU-ID>` |
| 取值域 | `0` = 关闭，`1` = 打开 |
| 默认 | `Disable` |
| 权限 | 手册未注明需 root |
| 生效 | 立即 |
| 失效 | warm reset / 重启后回 `Disable` |
| 影响面 | 空闲时是否掉到低级别 |

打开后，没有活动进程时也保持高性能状态，不自动切低功耗。代价是**待机功耗上升**。

```shell
mx-smi --set-persistence-mode 1 -i 0
mx-smi --show-persistence-mode -i 0
```

> [!tip] 什么时候该开
> "随时要跑"的单机训练、跑分基准、需要稳定延迟的推理服务 → 开。
> 多人共享、按卡计费的集群 → 不开，否则空转也在耗电。

---

## 3 运维与诊断开关

### 3.1 运维模式：misc --set-op-mode

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi misc --set-op-mode {0\|1} -i <GPU-ID>` |
| 取值域 | `0` = Normal，`1` = Maintenance |
| 默认 | `Normal` |
| 失效 | 重启后恢复；**warm reset 不影响**（这点与其它参数不同） |
| 影响面 | 维护模式下**设备不可运行任何程序** |

这是给换卡、刷固件前用的，**不是性能模式**，别和 `--set-power-mode 1` 搞混。

```shell
mx-smi misc --set-op-mode 1 -i 0    # 进入维护，卡不可用
mx-smi misc --set-op-mode 0 -i 0    # 退出维护
mx-smi misc --show-op-mode -i 0
```

### 3.2 固件日志：misc --set-fw-loglevel

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi misc --set-fw-loglevel <ip>,<级别> -i <GPU-ID>` |
| 可设 IP | MXC500：`smp0` `smp1` `ccx0` `ccx1` `ccx2` `xcore`；MXC600：`smp0` `smp1` `xcore` `eth` |
| 级别 | `5` debug / `4` info / `3` warn / `2` error / `1` fatal / `0` none |
| 失效 | warm reset / 重启后恢复默认 |

```shell
mx-smi misc --show-fw-loglevel -i 0
mx-smi misc --set-fw-loglevel xcore,5 -i 0    # 开 debug
# 复现问题后立刻降回来，避免日志把盘写满
mx-smi misc --set-fw-loglevel xcore,3 -i 0
```

> [!warning] debug 级别要当临时手段
> 5 级日志会大量刷屏，可能拖慢固件响应、也会占磁盘。只在复现窗口内开，抓完马上降回 3（warn）。

### 3.3 其它三个开关

| 参数 | 取值 | 作用 | 什么时候用 |
| --- | --- | --- | --- |
| `misc --set-mma-usage-toggle` | `0` / `1` | XCORE MMA 使用率统计开关 | 需要按矩阵单元粒度看利用率时打开 |
| `misc --set-update-toggle` | `0` / `1` | 是否允许在虚机/容器内刷 VBIOS | 批量运维时关掉，防止误刷 |
| `pcie --clear-event` | `-e <eventId>` 可选 | 清除 PCIe 历史事件计数 | 换件/修复后重新计数，便于验收 |

### 3.4 MetaXLink 复位：mxlk --set-state

| 项目 | 内容 |
| --- | --- |
| 语法 | `mx-smi mxlk --set-state {0\|1}` |
| 取值域 | `0` = 禁用，`1` = 启用 |
| 用途 | 修复训练失败导致的端口 `down` |

```shell
mx-smi mxlk --show-state           # 先确认哪个口 down
mx-smi mxlk --set-state 0
sleep 2
mx-smi mxlk --set-state 1          # 先禁再启，顺序不能反
mx-smi mxlk --show-state           # 复核是否回到 up
```

---

## 4 资源切分类：改的是"谁能用多少"，不是"跑多快"

### 4.1 sGPU 软切分

把一个物理父设备切成多个子设备，各自有显存和算力配额。

| 参数 | 取值域 | 默认 | 说明 |
| --- | --- | --- | --- |
| `sgpu --enable` / `--disable` | — | 禁用 | 需 root，`-i` 指定父设备 |
| `sgpu --create -n <数量>` | 每父设备最多 16 个 | 1 个 | 显存限制会导致实际建不满 16 |
| `--vram` | 最小 1M 粒度，可写 `128M` / `8G` / `5%` | 4G | 子设备显存配额 |
| `--compute` | `0`–`100`，粒度 1% | 5 | 父设备算力百分比 |
| `--alias` | ≤ 31 字节 | 无 | 超长会被截断 |
| `--set-timeslice <ms>` | 毫秒 | 10ms | 父设备时间片，影响切换频率 |
| `--set-sched-class` | `0` 争抢 / `1` 固定配额 / `2` 保底+弹性 | 0 | 调度策略 |
| `--set-queue-priority` | `0` Normal / `1` High | 0 | 子设备优先级 |

```shell
mx-smi sgpu --enable -i 0
mx-smi sgpu -i 0 --create --vram 8G --compute 25 --alias test
mx-smi sgpu --show-remain -i 0      # 还剩多少可分配
mx-smi sgpu --set-timeslice 20 -i 0
mx-smi sgpu --set-sched-class 2 -i 0
mx-smi sgpu --remove 0 -i 0
```

> [!note] 两条硬限制
> **C588 不支持 sGPU**；**虚拟化模式开启时也不能用 sGPU**。两者互斥。

### 4.2 VM 虚拟化

| 参数 | 取值域 | 说明 |
| --- | --- | --- |
| `vm --enable-vf <n>` | MXC500：1 / 2 / 4 / 8；MXC600、X302：1 / 2 / 4 | 单机总计最多 64 个 VF |
| `vm --set-vf-num <n> -i <PF-ID>` | 同上 | 开启后调整某个 PF 的 VF 数 |
| `vm --disable-vf` | — | 关闭虚拟化 |

仅物理机可操作，虚机里执行会失败。

---

## 5 破坏性操作：能不用就不用

| 操作 | 命令 | 后果 | 前置条件 |
| --- | --- | --- | --- |
| warm reset | `mx-smi -r -i 0` | 复位该卡，**同 MetaXLink 组的卡会一起复位** | 停掉所有占卡进程；root |
| 刷 VBIOS | `mx-smi -u xxx.bin` | 刷完必须 reboot 或 warm reset | 断电风险；root；确认 bin 与型号匹配 |
| 注错 | `mx-smi ras --inject MCCTL0 -i 0` | 模拟卡不可用，用于验证 RAS 告警 | 测完需 reboot 或 warm reset 恢复 |
| 杀进程 | `mx-smi --kill-all-process` | 试验性命令，多级进程可能杀不干净 | 慎用 |

```shell
# warm reset 的标准动作
mx-smi --show-process -i 0     # 确认无占用
mx-smi -r -i 0
mx-smi -L                      # 复核回到 Available
```

---

## 6 全参数范围总表

| 参数 | 取值域 | 默认 | root | 失效时机 | 改的是什么 |
| --- | --- | --- | --- | --- | --- |
| `misc --set-board-power-limit` | min ~ max（读出来） | 固件默认 | 是 | reset / 重启 | 整板功耗预算 |
| `--set-power-mode` | 0 / 1 | Normal | 否 | reset / 重启 | 电压档（Normal / High） |
| `--set-dpm-max` | 0 ~ N（按 IP） | 最高级 | **是** | reset / 重启 | 各域性能上限 |
| `--set-persistence-mode` | 0 / 1 | Disable | 否 | reset / 重启 | 空闲是否降级 |
| `misc --set-op-mode` | 0 / 1 | Normal | — | **仅重启** | 可用 / 不可用 |
| `misc --set-mma-usage-toggle` | 0 / 1 | Disable | — | reset / 重启 | 统计开关 |
| `misc --set-fw-loglevel` | 0–5 | info | — | reset / 重启 | 日志详细度 |
| `misc --set-update-toggle` | 0 / 1 | Enable | — | reset / 重启 | 能否刷 BIOS |
| `mxlk --set-state` | 0 / 1 | 启用 | — | — | 链路通断 |
| `sgpu --set-timeslice` | ms | 10 | 否 | — | 切分时间片 |
| `sgpu --set-sched-class` | 0 / 1 / 2 | 0 | 是 | — | 切分调度策略 |
| `sgpu --set-queue-priority` | 0 / 1 | 0 | 是 | — | 子设备优先级 |
| `vm --enable-vf` | 1 / 2 / 4 / 8 | 关闭 | — | — | 虚拟化粒度 |

---

## 7 四组对照实验：怎么测出参数的影响

### 7.1 实验设计的三条铁律

1. **一次只改一个变量**。同时改功耗墙和 DPM 上限，出来的曲线无法归因。
2. **每档之间等稳态**。改完参数后至少等 20–30 秒，让频率、温度、功耗都稳定下来再采样，否则采到的是过渡态。
3. **每档都要留证据**。功耗、频率、降频原因、算力四样一起存，只记一个 TFLOPS 等于没测。

每组实验的固定观测项：

```shell
mx-smi --show-board-power -i 0    # 电压 / 电流 / 功耗
mx-smi --show-clocks all -i 0     # 各域当前频率
mx-smi --show-clk-tr -i 0         # 有没有被限频，被什么限的
mx-smi --show-dpm cur -i 0        # 实际停在哪一级
```

### 7.2 实验 A：功耗墙扫描

**目的**：搞清这张卡在你的散热条件下，多少瓦才不撞墙。

| 项 | 内容 |
| --- | --- |
| 变量 | 功耗墙 = 300 / 320 / 350 |
| 固定 | `--set-power-mode 1`、`--set-dpm-max xcore,9`、`--set-persistence-mode 1` |
| 负载 | `mxvs ops --mode 1 -d 0 -i 3000`（mode 1 功耗最高） |
| 观测 | 功耗、xcore 频率、`Over Power` 是否 Active、算力值、温度 |
| 判据 | 350 档若 `Over Power` 仍 Active，说明供电或散热先于功耗墙成为瓶颈；300 档算力跌幅明显大于功耗跌幅，说明压得太狠 |

预期形态大致是这样，可以用来判断数据是否合理：

```mermaid
flowchart LR
  A["功耗墙 350W<br/>频率顶格"] -->|压低预算| B["功耗墙 320W<br/>频率略降"]
  B -->|继续压低| C["功耗墙 300W<br/>Over Power 频繁"]
  C --> D["算力跌幅 > 功耗跌幅<br/>不划算"]
```

### 7.3 实验 B：DPM 上限扫描

**目的**：验证"频率 → 算力"是不是线性，找出拐点。

| 项 | 内容 |
| --- | --- |
| 变量 | `xcore` 上限 = 4 / 6 / 8 / 9 |
| 固定 | 功耗墙设满、power-mode 1、persistence 1 |
| 负载 | 同一份 `mxvs ops`，同一精度（建议只测 FP16，减少变量） |
| 观测 | `--show-dpm cur` 是否真停在该级、xcore 实际频率、算力 |
| 判据 | 8 级与 9 级算力几乎相同 → 瓶颈已不在 xcore，转去查 `mc`（显存带宽） |

> [!tip] 顺手找出带宽瓶颈
> 把 `xcore` 固定在 9 级不动，只改 `mc` 的级别（例如 2 / 3 / 4），如果算力随 `mc` 变化，就证明这类负载吃带宽而不是吃算力。做选型报告时，这一条比单个 TFLOPS 数字有用得多。

### 7.4 实验 C：电源模式 × 持久模式

**目的**：搞清空闲时频率为什么会掉，以及怎么让它不掉。

| 组 | power-mode | persistence | 空闲 60s 后 `--show-dpm cur` 的 xcore | 预期 |
| --- | --- | --- | --- | --- |
| 1 | 0 | 0 | 掉到 0–1 级 | 默认行为 |
| 2 | 0 | 1 | 保持较高级 | 不掉级，但上限受 Normal 限制 |
| 3 | 1 | 0 | 掉级，但回升更快 | 抬压带来的响应差异 |
| 4 | 1 | 1 | 保持最高级 | 常用"随时能跑"配置 |

观测重点是**空闲 → 加负载 → 再空闲**这三个阶段的级别变化，而不是只看某一时刻的数值。

### 7.5 实验 D：数据模式对测量的污染

严格说这不是"设置参数"，但它会直接改变你测出来的功耗与算力，必须一起控制。

| `--mode` | 矩阵填充 | 功耗 | 适用 |
| --- | --- | --- | --- |
| `0` | 全 0 | **最低** | 只想要算力峰值，不看功耗 |
| `1` | sin/cos 随机 | **最高** | 测峰值功耗、做散热与功耗墙验证 |
| `2` | 随机值 | 居中 | 最接近真实负载 |

用 `mode 0` 测出来的算力会因零值/短路优化而虚高，**报告里必须注明用的哪个 mode**，否则两组数据无法比较。

### 7.6 一键扫描脚本

```bash
#!/usr/bin/env bash
# 功耗墙扫描：一次只改一个变量，每档留四份证据
set -u
DEV=${DEV:-0}
OUT=${OUT:-./bench_$(date +%Y%m%d_%H%M%S)}
mkdir -p "$OUT"

# 固定其它变量
mx-smi --set-power-mode 1 -i "$DEV"
mx-smi --set-persistence-mode 1 -i "$DEV"
mx-smi --set-dpm-max xcore,9 -i "$DEV"

for W in 300 320 350; do
  echo "=== power limit: ${W}W ==="
  mx-smi misc --set-board-power-limit "$W" -i "$DEV" || { echo "skip $W"; continue; }
  sleep 25                                   # 等稳态
  mx-smi --show-board-power  -i "$DEV" > "$OUT/pwr_${W}.txt"
  mx-smi --show-clocks all   -i "$DEV" > "$OUT/clk_${W}.txt"
  mx-smi --show-clk-tr       -i "$DEV" > "$OUT/tr_${W}.txt"
  mx-smi --show-dpm cur      -i "$DEV" > "$OUT/dpm_${W}.txt"
  mxvs ops --mode 1 -d "$DEV" -i 3000 | tee "$OUT/ops_${W}.txt"
done

# 复位到默认功耗
mx-smi misc --set-board-power-limit "$(mx-smi misc --show-board-power-limit -i "$DEV" | awk '/default/{print $NF}' | tr -dc 0-9)" -i "$DEV"
```

> [!warning] 跑之前确认两件事
> 一，`mx-smi misc --set-board-power-limit` 的参数形式以本机 `--help` 为准，有的固件要求 `--power-limit 300` 而不是位置参数。
> 二，脚本里 `mxvs ops` 会把卡打满几十秒，**别在生产机上跑**，也不要在多卡共享时跑——会拖慢别人的任务。

---

## 8 记录模板

每组数据至少记这几列，事后画图或写报告都能直接用：

| 组 | 参数值 | 设置后 cur 级别 | xcore 频率 | 电压 | 功耗 | 温度 | Over Power | 算力 (TFLOPS) | 备注 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| A-1 | 350W | 9 | | | | | | | |
| A-2 | 320W | | | | | | | | |
| A-3 | 300W | | | | | | | | |

---

## 9 九条坑

1. **所有 set 都不持久**（除 `op-mode` 是"仅重启复位"）。开机脚本里必须重设，否则你以为改了、其实没改。
2. **`-i` 的编号按 BDF 排序**，换槽位会整体平移。脚本里写死 `-i 0` 有风险，先用 `-L` 对 UUID。
3. **功耗墙设超上限会被直接拒绝**，但错误提示不一定明显，设完必须回读 `current`。
4. **`--set-dpm-max` 是封顶不是锁定**，空闲仍会掉级，别拿它当"锁频"用。
5. **`xcore` 到顶不代表卡到顶**，先看 `--show-clk-tr` 有没有 `Over Power`，再看 `mc` 是不是瓶颈。
6. **`op-mode 1` 会让卡不可用**，且 warm reset 不能恢复，只能重启。别在远程无带外管理的机器上试。
7. **warm reset 会带走同 MetaXLink 组的其它卡**，多卡机上一次只动一组。
8. **改完立刻测，数据是错的**。频率爬升、温度平衡都需要时间，至少等 20–30 秒。
9. **`mode 0` 的算力数字不能进报告**，除非同时注明填充模式，否则和别人的数据没法比。

---

## 10 实测记录：MXN300-U

> [!info] 采集条件
> 主机 `xilect-Default-string`，`mx-smi 2.3.4`，单卡 `GPU#0 MXN300-U 0000:01:00.0`，采集时间 2026-12-01 17:24–17:26。

### 10.1 先说结论：这张卡现在被压着跑

```
default limit : 250 W
current limit : 200 W      ← 比默认低 50W
lower limit   :  60 W
upper limit   : 250 W
```

**current 200W ≠ default 250W**，说明之前有人（或某个部署脚本）主动降过功耗墙。你在这个状态下测出来的任何算力，都是"200W 下的算力"，不是这张卡的上限。做基线测试前，先决定要不要恢复：

```bash
mx-smi misc --set-board-power-limit 250 -i 0
mx-smi misc --show-board-power-limit -i 0    # 回读，确认 current 变 250 W
```

另外，`--help` 里确认了本机固件的参数形式是**位置参数**：

```
--set-board-power-limit <powerLimitValue>
    Set board power limit, unit: W
```

所以 `mx-smi misc --set-board-power-limit 250 -i 0` 可以直接用，不需要 `--power-limit`。

### 10.2 真实可设范围

| 参数 | 本机实测值 | 说明 |
| --- | --- | --- |
| 功耗墙 | **60 – 250 W**，默认 250 W，当前 200 W | 整数 W，位置参数 |
| `xcore` 级别 | 0 – **13**（`--show-dpm-max` 报的） | 但档位表列到 14，见 10.3 |
| `mc` 级别 | **只有 0** | 单档，调不动，见 10.4 |
| `soc` / `dnoc` / `vpue` / `vpud` / `ccx` | 各 0 – 2 | 三个档位，可调但一般不动 |
| 电压 | 750 – 910 mV，共 **8 个台阶** | 不是每级一个电压 |

`xcore` 的完整档位表（本机）：

| 级 | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| MHz | 528 | 900 | 1100 | 1188 | 1267 | 1320 | 1357 | 1414 | 1462 | 1523 | 1583 | 1650 | 1727 | 1800 | 1900 |
| mV | 750 | 750 | 750 | 750 | 750 | 750 | 750 | 760 | 780 | 800 | 830 | 840 | 850 | 870 | 910 |

### 10.3 一个要现场确认的矛盾：max 是 13，表里有 14

`--show-dpm-max` 报 `xcore: 13`，但 `--show-dpm all` 明明列了 0–14 共 15 档，第 14 档是 1900MHz@910mV。两种可能：

- **A：14 档在本 SKU 上不可用**（被固件屏蔽），13 就是硬上限；
- **B：13 是"当前配置的上限"**，有人已经设过 `--set-dpm-max xcore,13`。

一条命令就能区分：

```bash
mx-smi --set-dpm-max xcore,14 -i 0
mx-smi --show-dpm-max -i 0
```

- 若报错、或回读仍是 13 → 走 A，13 是真上限，别再纠结；
- 若回读变 14 → 走 B，说明这张卡之前被人限过，恢复时要显式设回 14。

> [!note] 为什么这张卡可能"故意"停在 13
> 13 → 14 是 1800MHz@870mV 到 1900MHz@910mV：频率 +5.6%，电压 +4.6%，而动态功耗大致正比于 V²f，**功耗约涨 15% 换 5.6% 性能**，边际收益很差。加上 250W 的整板预算，14 档很容易撞墙后又被拉回来，反而抖动。这一条是推断，不是手册结论——但如果你测出 13 与 14 算力只差 5% 而功耗差 15%，就印证了它。

### 10.4 mc 只有一档，意味着什么

```
rate(Mbps) mc   8000
voltage(mV) mc   820
```

`mc` 的 `--show-dpm-max` 是 0，`all` 里也只给了一个值。也就是说**这张卡不能调显存频率**，`mx-smi --set-dpm-max mc,2` 这类操作在本机没有意义。

直接后果：手册 [[#7.3 实验 B：DPM 上限扫描]] 里"固定 xcore、只改 mc 找带宽瓶颈"的做法，在这张卡上做不了。替代方案是**反向验证**——用两个不同算术强度的负载对比（如大矩阵乘 vs 纯访存拷贝），如果后者随 xcore 提频几乎不涨，就说明它是带宽受限：

```bash
mxvs memory benchmark -d 0    # 纯显存带宽
mxvs ops --blas -d 0          # 矩阵乘，偏算力
```

### 10.5 这张卡的效率拐点

看电压列会发现一个很关键的事实：**0–6 级电压全是 750mV**，从 528MHz 到 1357MHz 电压一点没涨。也就是说：

- **0 → 6 级是"免费提速"区间**，只加频率不加电压；
- 从 7 级起才开始抬压（760 → 910mV），功耗曲线在这里变陡。

工程含义：如果目标是"多快好省"，**6 级（1357MHz@750mV）是性价比拐点**；如果要冲峰值，直接上 13 级（1800MHz@870mV），14 级的收益要看实测。

### 10.6 本机推荐的起步动作

```bash
# ① 恢复默认功耗墙，拿到真实基线
mx-smi misc --set-board-power-limit 250 -i 0

# ② 确认真实可设上限（10.3 的判定）
mx-smi --set-dpm-max xcore,14 -i 0; mx-smi --show-dpm-max -i 0

# ③ 开高性能 + 持久，避免空闲掉级干扰测试
mx-smi --set-power-mode 1 -i 0
mx-smi --set-persistence-mode 1 -i 0

# ④ 满载后再采样，别在过渡态取数
mxvs ops --mode 1 -d 0 -i 3000 &
sleep 25
mx-smi --show-board-power -i 0
mx-smi --show-clocks all -i 0
mx-smi --show-clk-tr -i 0
mx-smi --show-dpm cur -i 0
```

做完记得复位：功耗墙回 250W（或原来的 200W），`--set-dpm-max` 回 13 或 14（按 10.3 的结论），`--set-persistence-mode 0`。

---

> [!note] 相关笔记
> 读写命令的完整清单见 [[lecture4 GPU高效管理与验证]]；`misc` 的实战用例见 [[mx-tools]]。
