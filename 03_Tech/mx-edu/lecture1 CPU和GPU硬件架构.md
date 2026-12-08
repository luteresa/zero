---
title: Lecture 1 · CPU 与 GPU 硬件架构
aliases:
  - GPU 硬件与架构
tags:
  - GPU
  - 微架构
  - 沐曦
  - 课程笔记
created: 2026-11-25
updated: 2026-11-25
---

# Lecture 1 · CPU 与 GPU 硬件架构（V2）

> 本版把原始课件截图（39 页）重构为「文字 + Mermaid 图 + 对照表」。
> 纯结构性内容（架构、流程、演进、对比）一律改写为图与表；实物照片、芯片 floorplan、财报曲线等图像信息量更大的页面保留原图，放在折叠的「原始课件页」里。

## 导读：课程目标与收益

| 目标 | 收益 |
| --- | --- |
| 建立硬件思维 | 理解 GPU 吞吐导向 vs CPU 延迟导向，从底层思考性能 |
| 掌握并行约束 | 洞察线程组织、内存层次对并行效率的约束，明确优化上限 |
| 传递产品价值 | 从微架构诠释沐曦 GPU 的技术特性，打通售前与研发协同 |
| 支撑选型决策 | 掌握沐曦 GPU 各代架构演进逻辑，构建竞品分析能力，驱动客户选型 |

---

## 1 GPU 硬件思维基石

### 1.1 GPU vs CPU 架构本质差异

两类芯片的差异不在「谁更强」，而在**设计目标不同**：CPU 为单线程延迟负责，把面积花在缓存与控制逻辑上；GPU 为整体吞吐负责，把面积尽量堆成运算单元。

```mermaid
flowchart TB

  subgraph CPU["CPU · 延迟导向 Latency-Oriented"]
    direction TB
    c1["少量强核（Core）<br/>深流水 · 分支预测 · 乱序执行"]
    c2["大容量多级 Cache<br/>L1 / L2 / L3（L3 可达 8MB）"]
    c3["DRAM<br/>32–128 GB"]
    c1 --- c2 --- c3
  end

  subgraph GPU["GPU · 吞吐导向 Throughput-Oriented"]
    direction TB
    g1["海量 ALU / Core<br/>控制逻辑极少 · 无分支预测"]
    g2["小容量 Cache<br/>为线程服务，而非缓存待复用数据"]
    g3["HBM<br/>带宽极高"]
    g1 --- g2 --- g3
  end
```

| 对比角度 | CPU | GPU |
| --- | --- | --- |
| 计算能力 | 具有强大且较少的 ALU（算术逻辑单元），时钟频率很高 | 有大量的 ALU，可以支持并发的大量计算线程 |
| 存储容量 | 具有容量较大的 Cache，一般包括 L1、L2、L3 三级，L3 Cache 可达到 8MB | Cache 很小，缓存的目的不是保存后面需要访问的数据，而是为线程提供服务 |
| 控制逻辑 | 有辅助的控制逻辑，如复杂的管线（Pipeline）、分支预测（Branch Prediction）、乱序执行（Out-of-Order Execution）等 | 没有复杂的控制逻辑，没有分支预测等组件 |
| 应用领域 | 各种计算任务，如操作系统、应用程序和各种算法 | 图形和图像处理（游戏、视频编辑、计算机视觉）；涉及大量并行运算的领域（AI 训练推理、加密解密、科学计算） |
| 编写程序 | 传统编程模型与软件都为 CPU 顺序执行而写，按特定顺序一步步运行指令 | 需要额外的 GPU 异构编程平台，如 CUDA / MXMACA / OpenCL，把 CPU 功能代码转换为 GPU 功能代码以便并行执行 |

> [!important] 一句话记法
> CPU 是「**让一个线程尽快做完**」，GPU 是「**让一万个线程同时有事做**」。后面所有性能问题——占用率、延迟隐藏、访存合并——都是这句的推论。

### 1.2 GPU 渲染管线与计算管线

#### 1.2.1 一帧画面的五个阶段

以「屏幕上画一个三角形」为例，一帧画面要经过五个阶段：

```mermaid
flowchart LR
  A["① 应用程序阶段<br/>Application"] --> B["② 几何处理阶段<br/>Geometry Processing"]
  B --> C["③ 光栅化阶段<br/>Rasterization"]
  C --> D["④ 像素处理阶段<br/>Pixel Processing"]
  D --> E["⑤ 输出合并阶段<br/>Output Merging"]
```

| 阶段 | 具体做什么 |
| --- | --- |
| ① 应用程序阶段 | 粗粒度剔除、渲染设置、准备基本数据、输出到几何阶段 |
| ② 几何处理阶段 | 顶点着色、曲面细分、几何着色、顶点裁剪、屏幕映射 |
| ③ 光栅化阶段 | 三角形设置、三角形遍历、像素着色 |
| ④ 像素处理阶段 | 裁剪测试、透明度测试、深度测试、模板测试、混合测试 |
| ⑤ 输出合并阶段 | 输出屏幕图像 |

#### 1.2.2 早期：固定功能管线（Fixed-Function Pipeline）

早期 GPU 的管线是硬连线的，程序员只能调用预设的图形例程，改不了内部实现：

```mermaid
flowchart TB
  S1["Vertex lists and index lists<br/>顶点列表 / 索引列表"] --> S2["Transform & Lighting<br/>坐标变换 & 光照"]
  S2 --> S3["Assembly of primitives<br/>图元组装"]
  S3 --> S4["Rasterization<br/>光栅化"]
  S4 --> S5["Texture operations<br/>纹理操作"]
  S5 --> S6["Frame buffer<br/>帧缓冲"]
  S6 --> S7["Pixels on the screen<br/>屏幕上的像素点"]
```

- 最初基于图形的固定功能管线（fixed-function pipelines）
- 预设像素 / 顶点函数，可编程选项有限
- 着色器（Shaders）可用 graphics routine 实现自己的功能
- 但编程只能使用像素和顶点操作，而**不是通用代码**——简单粗暴

#### 1.2.3 三个时代：从不可编程到可编程

| 阶段 | 时间 | 形态 | 标志 |
| --- | --- | --- | --- |
| CPU + 加速卡 | 1970–1999 | 渲染 Pipeline 由 CPU 主导，加速卡辅助 | 硬件不可编程 |
| GPU 固定功能渲染 | 1999–2006 | GPU 固定功能管线（fixed function pipeline） | 功能写死，只能调参数 |
| GPU 可编程渲染 | 2006–Now | GPU 可编程管线（programmable pipeline） | OpenGL / DirectX，几何、像素阶段可编程 |

#### 1.2.4 可编程管线的逻辑视图（以 Fermi 为例）

```mermaid
flowchart TB
  L1["逻辑管线<br/>Graphics API → Pushbuffer → Host Interface → Front End → Primitive Distributor"] --> L2["顶点 / 几何阶段<br/>VS · GS · Viewport Transform"]
  L2 --> L3["Work Distribution Crossbar<br/>按三角形覆盖的屏幕矩形分发"]
  L3 --> L4["光栅阶段<br/>Raster Engine · Attribute Setup · PS"]
  L4 --> L5["Crossbar"]
  L5 --> L6["ROP · FB<br/>输出合并与写回"]
```

- 不用曲面细分时，两个主要阶段就够了；每个阶段结束后，工作会在整个 GPU 内**重新分发**
- Work Distribution Crossbar 依据三角形落在哪个屏幕矩形，把它送到对应的光栅引擎
- 多个 GPC（及其中的 SM）可以同时着色同一个三角形的不同像素
- 典型配置示例：4 个 GPC，每个 GPC 4 个 SM

> [!example]- Fermi 逻辑管线示意图（据课件重绘）
> ![[fermi-logical-pipeline.svg]]

#### 1.2.5 GPGPU 的诞生（Mark J. Harris @2002）

当「通用计算任务」跑上「图形管线」，GPU 就从图形处理器变成了通用处理器：

```mermaid
flowchart LR
  T1["通用计算任务<br/>科学计算 · 数据分析"] --> A1["通用算法<br/>标量 / 向量 / 矩阵"]
  T2["图形处理任务"] --> A2["着色语言"]
  A1 --> P["GPU 可编程管线<br/>几何处理 → 光栅化 → 像素处理 → 输出合并"]
  A2 --> P
  P --> G["GPGPU<br/>General Purpose Graphics Processing Unit"]
```

关键机制：写着色器代码去实现矩阵运算——**用图形 API 夹带通用计算**，这就是 GPGPU 的起点。

#### 1.2.6 GPGPU 早期发展的痛点

```mermaid
flowchart LR
  CPU["CPU"] -->|"通用计算任务"| UA["通用算法"]
  UA --> G["GPGPU（Programmable Pipeline）"]
  D1["并行算法"] -.->|"门槛"| G
  D2["GPU 硬件细节"] -.->|"门槛"| G
  D3["图形 API 接口"] -.->|"门槛"| G
```

与传统使用 CPU 相比，用 GPGPU 加速科学计算对研发人员提出了太高的要求：

1. 要求深入了解将要实现的科学计算**并行算法**
2. 要求深入了解 **GPU 硬件技术细节**
3. 要求深入了解**图形 API 接口**使用方法

否则难以应对后续的开发调试——「我会画三角形，但我不会算矩阵」。

#### 1.2.7 革命性突破：流式处理器思维

把 GPU 看成一堆「流处理器」，程序员只写核函数，线程调度交给硬件：

```mermaid
flowchart LR
  H["主机（CPU）<br/>主机程序 Programs"] -->|"下发核函数"| D["设备（GPU）<br/>设备核函数 Kernels"]
  D --> S["海量线程由硬件调度<br/>不需要程序员去管大量 GPU 线程"]
```

叙事类比：老师只需「告诉班主任」，不需要逐个点名到每个学生——大幅增加了编程的便捷性和灵活性。

### 1.3 CUDA 的诞生（NVIDIA @2006）

```mermaid
flowchart TB

  subgraph OLD["传统图形接口：困难"]
    direction TB
    o1["Host（CPU）"] --> o2["图形 API<br/>OpenGL / DirectX"] --> o3["GPU"]
  end

  subgraph NEW["GPGPU 编程平台：简单"]
    direction TB
    n1["通用 API（C/C++）"] --> n2["GPGPU Libraries<br/>xxFFT · xxBLAS"] --> n3["GPGPU Runtime"] --> n4["GPGPU Driver"] --> n5["通用计算 Core"]
  end
```

左右对比的落点是同一件事：**同一块硬件，换一层编程抽象**，使用门槛从「懂图形 API」降到「会写 C 代码」，硬件则从图形专用走向通用计算。

---

## 2 GPU 微架构深度剖析

### 2.1 GPU 硬件解剖

#### 2.1.1 一张卡由三部分组成

实体卡上真正重要的只有三块：**GPU 芯片、显存（VRAM）、对外 IO（PCIe 金手指）**。

![[gpu-card-components.jpg]]

- GPU：核心计算芯片，焊在基板上
- VRAM（Video Memory）：显存颗粒环绕在 GPU 四周，容量决定能装下多大的模型 / 特征图
- PCIe 金手指：通往 CPU 的通道，带宽决定了 H2D / D2H 的速度上限

#### 2.1.2 沐曦 GPU 芯片架构

芯片内部是「命令分发 → AP 阵列 → L2 → HBM」的分层结构，对外通过 MetaXLink 与 PCIe 5.0 连接：

```mermaid
flowchart TB
  subgraph SOC["沐曦 GPU SoC"]
    direction TB
    IO["PCIe 5.0 · MetaXLink（多通道）<br/>对外互联"] --> CE["Command Engine<br/>任务分发"]
    CE --> FAB["High Speed Fabric"]
    FAB --> APS["AP 阵列<br/>每个 AP：Registers · ALU · TFU · Matrix(FP32/FP16/BF16/INT8)"]
    APS --> L2["L2 Cache"]
    L2 --> HBM["HBM PHY + HBM2E<br/>4 × 16GB = 64GB"]
    MED["Media Engine · DMA"] --- FAB
  end
```

![[metax-gpu-soc.svg]]

四个技术维度决定了这颗芯片好不好用：

| 维度 | 关键点 |
| --- | --- |
| 指令集 | 多精度 FP32 / BF16 / FP16 / INT8 / FP8；矩阵加速 |
| 多核效率 | 任务下发、任务调度、资源 Scoreboard |
| 数据通道 | 多级缓存、带宽 / 延迟 / 仲裁 / 协议、近存计算 |
| RAS | 可靠性（Reliability）、可用性（Availability）、可服务性（Serviceability） |

#### 2.1.3 软硬件任务交互：Ring Buffer 与生产者 / 消费者

CPU 是生产者，GPU 是消费者，两者通过一块环形队列解耦——这是所有 GPU 驱动提交任务的基本模型：

```mermaid
flowchart LR
  CPU["CPU 组包放置任务<br/>（生产者）"] -->|"PUT → buffer[in]"| RB["Ring Buffer<br/>16 槽环形队列"]
  RB -->|"GET → buffer[out]"| GPU["GPU 取包执行任务<br/>（消费者）"]
  RB -.-> DESC["每槽位 64 bit 描述符<br/>24 bit size + 40 bit offset"]
  CPU -.->|"PCIe"| GPU
```

要点：

- 描述符只有 64 位，靠 `size + offset` 指向真正的命令内容
- 环满则生产者等待，环空则消费者等待——**任务提交的快慢直接决定 GPU 是否饿死**
- 这就是后面「数据加载 / 启动开销」类瓶颈的物理来源

#### 2.1.4 存算任务图（Graph）：从动态并行到条件节点

| CUDA 版本 | 演进内容 |
| --- | --- |
| CUDA 5.0（2012） | 动态并行（Dynamic Parallelism）萌芽；CUDA 7.0（2015）图形-计算互操作增强（GPU 接管、降 CPU 开销） |
| CUDA 10.0–11.2 | 「预定义静态图」正式发布：系列 GPU 计算组成 DAG、批量提交、流捕获 / 显式 API 构建 |
| CUDA 11.3–12.2 | 从单设备到分布式：支持更新节点、支持 NCCL 多 GPU 通信、性能优化 |
| CUDA 12.3–12.6 | 从静态到动态：条件节点支持（IF 与 WHILE）、持续性能改进（动态控制流方向） |
| CUDA 12.8 | 新增条件节点的支持（IF/ELSE 组合节点、SWITCH 节点）、持续性能改进（运行时内核选择） |

沐曦 MACA Graph 的同构演进（CN116841739B 等发明专利）：

| 时间 | 能力 |
| --- | --- |
| 2022/09 | 动态并行 |
| 2023/06 | 流捕获、显式 API 构建 |
| 2024/03 | 更新节点、性能优化 |
| 2024/10 | 支持 MCCL 多 GPU 训练优化 |
| 2025/04 | 支持 vLLM & SGLang 多 GPU 推理优化 |
| 2025/12 | 支持条件节点、动态控制增强 |

> [!success] 客户侧实测
> 某银行国产 CPU 服务器开启 MACA Graph 后反馈：给客户模型带来 **30%–45%** 性能提升。

#### 2.1.5 曦云 C500 芯片整体体系结构

![[c500-chip-architecture.svg]]

- Command Engine：**16 个队列**，负责把命令分发给各计算簇
- 8 组资源管理（RSRC / RRSC Mgmt），每组下挂 AP00–AP13
- 片上多块 L2，横向铺开保证带宽
- 对外：PCIe 5.0、多路 MetaXLink
- 片上：HBM2E 控制器、Video Enc / Dec、DMA 5Q

#### 2.1.6 AP 体系结构：一个 AP 里有什么

![[ap-microarchitecture.svg]]

一个 AP（Accelerator Processor）内部：

- 4 个并行运算象限，每个象限含 Registers + ALU + 4 个 TFU + 4 个 Matrix 单元（FP32 / FP16 / BF16 / INT8）
- 右侧：Inst Schedule（指令调度）、SThread Reg、SThread ALU、VL1 TLB、VL1
- 底部：Workgroup Shared Memory（工作组共享内存）

用一句话概括：**标量 / 向量 / 张量三类单元同驻一个 AP**，所以既能跑图形与通用计算，也能跑矩阵密集的 AI 负载——这正是「通用易用」在微架构层面的依据。

### 2.2 GPU 编程模型

#### 2.2.1 KISS 编程模型：三步走

```mermaid
flowchart LR
  A["① H2D<br/>输入数据拷到显存"] --> B["② Kernel<br/>启动核函数计算"] --> C["③ D2H<br/>结果拷回系统内存"]
  C -.->|"按业务需要重复多次"| A
```

异构图景：

```mermaid
flowchart LR
  H["Host<br/>CPU + MMU + System Memory"] ---|"PCIe"| D["Device（C500 / C600 …）<br/>Command Engine + DMA + AP 阵列 + L2"]
  D --- DM["Device Memory"]
```

- 输入数据用 `H2D` 送到显存，核函数在 GPU 上算，结果用 `D2H` 取回
- 多条 stream 可以重叠：`stream0` 与 `stream1` 各自 `H2D → Kernel → D2H` 交错执行
- 一次同步点（Sync）意味着 CPU 等 GPU——这一等，就是流水线断点

#### 2.2.2 线程层次：软件抽象与硬件结构的对应

```mermaid
flowchart TB
  G["Grid 网格<br/>一次 Kernel 启动"] --> B1["Block(0,0)"]
  G --> B2["Block(1,0)"]
  G --> BN["Block(m-1,n-1)"]
  B2 --> T["Thread(0,0) … Thread(j,k)<br/>Block 内线程按三维编号"]
```

| 软件抽象 | 硬件对应 |
| --- | --- |
| Thread（线程） | Scalar Processor（work-item） |
| Thread Block（线程块） | Accelerator Processor（up to 1024 work-items per AP） |
| Grid（网格） | Device |

> [!note] 记住这条对应关系
> 写代码时看到的是 Grid / Block / Thread，硬件上落到的是 Device / AP / 标量处理器。**Block 是调度的最小单位**，也是共享内存的边界。

#### 2.2.3 线程组织：warp 与 wave 的差别

| 概念 | CUDA | MACA（沐曦） |
| --- | --- | --- |
| 线程束单位 | warp = **32** 线程 | wave = **64** 线程 |
| 一个 64 线程的 Block | 2 个 warp | 1 个 wave |

- 逻辑视图：`float x = input[threadIdx]; float y = func(x); output[threadIdx] = y;`
- 硬件视图：线程按 64 个一组打包成 wave，交给 Accelerator Processor 执行
- 线程束是**指令发射的最小粒度**：束内线程执行同一条指令，走不同分支就会串行化（warp divergence）

#### 2.2.4 存储结构：金字塔与归属

```mermaid
flowchart TB
  R["寄存器 Register / 线程私有 Private Memory<br/>每线程独享"] --> SM["Workgroup Shared Resources<br/>SMEM + L1 Cache · Block 内共享"]
  SM --> L2["L2 Cache（SRAM）<br/>全设备共享"]
  L2 --> HBM["Global Memory / Constant Memory（HBM）"]
  HBM --- SYS["Host System Memory"]
```

| 归属 | 存储类型 |
| --- | --- |
| 线程私有 | 寄存器、本地内存（Local / Private Memory） |
| Block 内共享 | 共享内存（SMEM）、L1 Cache |
| 全设备共享 | 全局内存、常量内存、纹理内存、L2 Cache |
| 主机侧 | 系统内存（System Memory） |

> [!important] 可编程 vs 不可编程
> 可编程存储单元：全局存储、常量存储、共享存储、本地存储、寄存器。
> 不可编程存储单元：一级缓存、二级缓存——**它们由硬件管理，你能影响的只有访问模式**。

#### 2.2.5 CPU 与 GPU 的内存层次对比

| 层级 | CPU | GPU |
| --- | --- | --- |
| 主存 / 设备内存 | DRAM 32–128 GB，2 GHz DDR4<br/>200+ cycles，60–120 GB/s | HBM 4–80 GB，5 GHz GDDR5<br/>200–300 cycles，250–500 GB/s |
| 末级缓存 | L3 12–24 MB，2 GHz SRAM<br/>25–35 cycles，200–400 GB/s | L2 4–12 MB<br/>200–300 cycles，500–1000 GB/s |
| 一级缓存 | L1 / L2 32 KB + 512 KB，3 GHz SRAM<br/>5–12 cycles | L1 16 / 32 / 48 KB<br/>80 cycles |
| 寄存器 | 寄存器 | 寄存器 |

读法：GPU 的显存延迟比 CPU 更高（200–300 cycles vs 200+），但它靠**海量并发线程**把延迟盖住；带宽则是 CPU 的数倍。所以 GPU 的优化重点永远是「**让访问连续、能合并、可隐藏**」，而不是「降低单次延迟」。

---

## 3 GPU 产品演进与选型

### 3.1 英伟达产品架构演进

从行业领导者的路径看架构演进，三条主线一直并行：**顺应时代需求的芯片架构迭代**、**软硬协同的典范（算法硬件化、硬件通用化）**、**从摩尔定律到黄氏定律**。

| 年份 | 架构 | 关键特性 |
| --- | --- | --- |
| 2006 | Tesla | CUDA 发布，GPU 开始可编程 |
| 2010 | Fermi | 16 SM，512 CUDA Cores；首次引入完整缓存体系与 ECC |
| 2012 | Kepler | 动态并行，Hyper-Q，GPUDirect |
| 2014 | Maxwell | 每瓦性能大幅提升，GM204 / GTX 980 |
| 2016 | Pascal | 首次支持 NVLink、HBM2、FP16；P100 |
| 2017 | Volta | 第一代 Tensor Core，NVLink 2.0，TSMC 12nm |
| 2018 | Turing | 第一代 RT Core，Tensor Core 增强，图灵架构面向实时光追 |
| 2020 | Ampere | 第三代 Tensor Core，MIG 多实例，A100 |
| 2022 | Hopper | Transformer Engine，TMA 张量内存加速；H100 |
| 2022 | Ada Lovelace | 第四代 Tensor Core，第三代 RT Core，4N |
| 2024 | Blackwell | 第二代 Transformer Engine，FP4，B200 / GB200 |
| 2026 | 下一代 | 第二代 Transformer Engine，CPO，NVL144 / NVL576 |

工艺与封装的分段演进：

| 阶段 | 工艺节点 | 主题 | 封装形态 |
| --- | --- | --- | --- |
| 图形处理 | < 50nm | 图形渲染 | 单 Die |
| 图形 + 通用计算 | 50–12nm | GPU 通用化 | 单 Die |
| GPGPU：图形 + 通用 + 传统 AI | 16–7nm | CUDA 生态成型，Tensor Core 出现 | 超级芯片（如 GH200） |
| 大算力 GPGPU：图形 + 通用 + 生成式 AI | 5–4nm | 大模型训练 | 双 Die（如 B200）→ Super Pod |

> [!example]- GPU 架构演进时间轴（据课件重绘）
> ![[nvidia-gpu-evolution.svg]]

#### 3.1.1 规模法则的不断突破：四条腿

| 手段 | 具体表现 |
| --- | --- |
| 工艺制程演进 | 32nm Planar → 5nm FinFET |
| 面向 AI 优化架构 | 大缓存 + 高带宽内存（HBM）围绕 GPU 模块布局 |
| 领域定制加速单元 | 传统 GPU（P100）→ GPGPU + Tensor Core（A100） |
| 高带宽宽域 GPU 互联 | Spine Switches 组网，多级 Scale-up / Scale-out |

算力增长的曲线（图中标注：M40 6.84 → V100 1248 → H100 4000）同时被三层力量推动：底层是工艺制程，中层是架构创新（学习 CPU 的架构创新），顶层是面向大模型训练的专用设计（引领大模型训练）。

> [!example]- GPU 算力扩展示意图（据课件重绘）
> ![[gpu-compute-scaling.svg]]

#### 3.1.2 飞轮效应：模型—硬件—软件的三角循环

```mermaid
flowchart LR
  M["模型<br/>GPT-3 / GPT-4"] -->|"应用向硬件提出新需求"| H["硬件<br/>HGX-A100 → HGX-H100 → B200 NVL72"]
  H -->|"新硬件需要软件适配"| S["软件<br/>CUDA · PyTorch"]
  S -->|"新软件催生新应用"| M
```

| 环节 | 时间常数 |
| --- | --- |
| 大芯片从立项到量产 | 2–3 年 |
| 软件开发者熟悉硬件新特性 | 1–2 年 |
| 精度演进节奏 | BF16 MMA、LDGSTS → FP8 MMA、异步编程 → FP4、??? |

这个飞轮解释了为什么领先者难以被追上：**硬件、软件、模型三条时间线必须同时对齐**，任何一环慢一拍，下一代需求就对不上。

### 3.2 沐曦通用 GPU 产品矩阵

统一架构下的完整产品矩阵，按场景分工：

| 系列      | 型号                                          | 定位            | 典型场景                                          |
| ------- | ------------------------------------------- | ------------- | --------------------------------------------- |
| 曦思 N 系列 | N100 / N260 / N300                          | 大模型推理         | 智慧城市、视频安防、自然语言处理、大模型推理和微调                     |
| 曦云 C 系列 | C500 / C500X / C550 / C550-PL / C588 / C600 | AI 训练 + AI 推理 | 大模型训练、强化学习、推荐、自动驾驶；大模型推理、多模态、智能视频分析、MaaS 与智能体 |
| 曦彩 G 系列 | 27 年推出                                      | 云游戏 / 元宇宙     | 端游手游、内容生成、渲染与计算融合、数字孪生                        |
| 曦索 X 系列 | X206 / X301 / X302                          | 科学计算          | AI4S、气候气象、生命科学、海洋科学、材料科学、能源勘探                 |

### 3.3 GPU 竞品分析

#### 3.3.1 两种工程目标：求极致与求通用

```mermaid
flowchart LR
  A["求极致<br/>在特定维度突破「高、大、快」极限"] --> A2["超级计算机 · 高速赛车<br/>早期重型火箭 · 最大飞机"]
  B["求通用<br/>设计约束多、可快速迭代、打破垄断"] --> B2["手机 · 汽车工业<br/>客机 · 高性能计算机 · 可复用火箭"]
```

> 「我们做工程有两个大目标，一个叫求极致，在特定维度或者核心技术上突破技术极限，比如最快的超级计算机；另一个叫求通用，这类系统的设计要求约束多，可快速迭代，使用范围广，比如高性能计算机。这两类系统在相互促进和相互转换的过程中，存在一些内在规律。」
> —— 孙凝晖院士，CNCC 2021

#### 3.3.2 从求极致到求通用，再到求普惠

工程科学的规律牵引了计算系统的发展：

- 跨越求极致的顶点，迎来繁荣时代，需要求通用的工程
- 工程科学的关键是搞清楚在**概念性、关键性、共同性**上的规律

| 历史阶段 | 标志性产物 | 普惠形态 |
| --- | --- | --- |
| 算盘时代 | 机械计算工具 | 通用电子计算机 |
| 电子计算机繁荣时代 | 超级计算机 | 通用电子计算机 |
| HPC 繁荣时代 | Z 级计算机 | 通用高性能计算机 |
| 未来 | — | 通用智能算力 |

#### 3.3.3 数据中心 GPU 正成为大模型时代最好的 AI 算力选择

| 观察 | 数据 |
| --- | --- |
| 计算市场巨变 | NVIDIA 和 AMD 在近五年内相继超越 Intel 市值，计算范式正在发生转移，GPU 时代彻底到来 |
| 智算中心主导 | NVIDIA 数据中心收入凭借并行计算浪潮一骑绝尘 |
| 数据中心业务占比 | 24Q1 为 **83%**，19Q1 为 40% |
| 数据中心业务增长 | 24Q1 相对 19Q1 增长 **37 倍** |
| 时间锚点 | 2018.06 GPT 发布，成为曲线拐点 |

> [!example]- 原始课件页（营收与市值曲线）
> ![[data-center-gpu-trends.jpg]]

#### 3.3.4 人工智能的四要素

```mermaid
flowchart LR
  D["数据<br/>智能蕴含在大数据中，数据量越大智能程度越高"] --> V["AI 的实际价值"]
  P["算力<br/>为 AI 提供基本计算能力支撑"] --> V
  A["算法<br/>实现 AI 的根本途径，是挖掘数据智能的有效方法"] --> V
  S["场景<br/>大数据、算力、算法作为输入，只有在实际场景中输出才体现价值"] --> V
```

#### 3.3.5 通用 GPU 与 AI 专用芯片的差别

| 指标 | GPU | TPU / DSA / NPU |
| --- | --- | --- |
| 计算类型 | AI 计算、通用计算、高性能计算 | 仅 AI 计算 |
| 性能表现 | 通过优化库实现高性能，适用于各类模型 | 批处理性能优异，但对 TensorFlow 等特定架构及特定类型模型的表现突出 |
| 扩展能力 | 通过多 GPU 配置实现动态伸缩扩展 | 专为特定工作流的集群扩展设计 |
| 能效比 | 新一代产品持续提升能效 | 专为数据中心能效优化设计 |
| 适用性成本（灵活性） | 开源框架广泛支持，无需重构 | 需适配 TensorFlow，优化复杂 |
| 隐性成本（软件生态） | 生态成熟，开发者资源丰富 | 算法和框架经常更新，难以把主流框架完全并且长期地映射到特定 DSA 架构 |
| 总结 | 通用性护城河（GPGPU 软件生态 + 全精度支持）+ 灵活部署，覆盖 80%+ AI 场景 | 领域生态内推理任务最优解，但硬件-软件-云服务强绑定限制跨平台应用 |

从架构融合性看，差异更直观：

```mermaid
flowchart TB
  U["通用架构"] --> G["GPGPU"]
  G --> G1["支持大规模矩阵算法"] --> G2["支持所有算子融合"]

  S["卷积定制架构"] --> S1["面向大规模矩阵定制"] --> S2["支持大规模矩阵算法"]
  S --> S3["面向小规模矩阵定制"] --> S4["难支持大规模矩阵算法"]
```

定制架构的问题不在「跑某个模型不快」，而在**算子融合受限**：一旦算法形态变化（如从卷积转向注意力），专用数据通路就用不上了。

#### 3.3.6 沐曦的定位：性能与通用性的双高象限

| 象限 | 代表 | 特征 |
| --- | --- | --- |
| 高性能 + 高通用性 | 沐曦产品、国际主流 GPU | 同一产品象限，兼具高性能与高通用性 |
| 高性能 + 低通用性 | ASIC、DSA | AI 加速芯片众多，缺少通用性、利用率低 |
| 低性能 + 低通用性 | ARM、IMG | 非自研 IP，通用性和性能都受限 |

四条产品特性支撑这个定位：

1. 与国际主流 GPU 处在同一产品象限，同时具有高性能和高通用性
2. 全自研 GPGPU 架构及指令集，在功能层面实现对国际主流 GPU 指令集的**全覆盖**
3. 全栈精度算力单元，可广泛支持智算和通用计算场景需求
4. 可适应各种大模型和算法的变化，保持生态追踪力

#### 3.3.7 木桶原理：能力下限 = 综合性能水平

```mermaid
flowchart LR
  A["短板方案<br/>某几项突出、其余明显偏低"] --> A2["无法对上层业务形成有效支撑<br/>最终变为数字烂尾楼"]
  B["均衡方案<br/>八项能力齐平"] --> B2["综合性能水平 = 能力下限<br/>可对上层业务提供有效支撑"]
```

评估一颗 AI 芯片，要同时看八个维度：**算力、存储、数据通道、互联、通用、兼容、安全稳定、供应链**。短板决定的不是某一项跑分，而是整个项目能不能交付。

#### 3.3.8 核心诉求小结：算力不是单一竞赛

- 峰值算力 ≠ 有效算力，能效、生态、易用性同样关键
- 技术、生态、供应链、市场、人才缺一不可
- 自主可控需求、场景适配空间、成本优势潜力
- 短期兼容 CUDA 解决「可用」，长期构建差异化生态实现「好用」

```mermaid
flowchart TB
  P["峰值算力<br/>只是入场券"] --> Q1["有效算力<br/>实际能跑出多少"]
  P --> Q2["易用性<br/>迁移与调优成本"]
  P --> Q3["自主生态 & 成果复用"]
  P --> Q4["供应链 & 能效"]
```

---

## 4 总结：GPU 硬件与架构

四章内容最终收敛成一张能力地图：

```mermaid
flowchart LR
  ROOT["GPU 硬件与架构"] --> A["建立硬件思维"]
  ROOT --> B["掌握并行约束"]
  ROOT --> C["传递产品价值"]
  ROOT --> D["支撑选型决策"]

  A --> A1["控制逻辑 vs 计算单元的面积配比"]
  A --> A2["GPU 吞吐导向 vs CPU 延迟导向"]
  A --> A3["为什么 90% 的峰值算力难以触及"]

  B --> B1["SIMT 执行模型<br/>Grid→Block→Thread · 线程束调度"]
  B --> B2["存储金字塔<br/>寄存器→共享内存→L1→L2→HBM"]
  B --> B3["占用率与延迟隐藏<br/>寄存器压力 · 共享内存约束"]

  C --> C1["对标领导者架构设计<br/>硬件 · 指令级 · 软件全栈兼容"]
  C --> C2["对标技术指标矩阵<br/>全精度算力 · 互联带宽"]
  C --> C3["场景预算导向的代际组合<br/>曦思 N → 曦云 C → 曦索 X"]

  D --> D1["通用 GPU vs AI 专用芯片<br/>算法迭代不确定性 · 迁移成本 · 时间成本"]
  D --> D2["自主可控 + 生态复用<br/>有效算力利用率 · TCO · 供应链安全"]
  D --> D3["竞争沙盘场景化演练<br/>综合能力选型 · 正确决策能力培养"]
```

### 4.1 四层递进

| 层次 | 要回答的问题 | 落点 |
| --- | --- | --- |
| 建立硬件思维 | 为什么 GPU 长这样？ | 面积配比决定它是吞吐机器；峰值算力的 90% 卡在访存与调度上 |
| 掌握并行约束 | 为什么我的代码只能跑到峰值的一小部分？ | SIMT 执行、存储金字塔、占用率与延迟隐藏三条硬约束 |
| 传递产品价值 | 沐曦凭什么和国际品牌同台？ | 架构与指令级对标、全精度算力、场景化产品组合 |
| 支撑选型决策 | 客户该买什么？ | 通用 vs 专用、自主可控 + 生态复用、沙盘演练 |

---

## 附录：概念速查

| 概念 | 一句话定义 |
| --- | --- |
| 延迟导向 / 吞吐导向 | CPU 优化单线程完成时间；GPU 优化单位时间完成的任务总量 |
| 固定功能管线 | 硬连线的图形流水线，只能调参数，不能改逻辑 |
| 可编程管线 | 几何、像素阶段可由着色器程序定义，2006 年后的主流形态 |
| GPGPU | 用图形管线夹带通用计算，是 CUDA 之前的技术路径 |
| KISS 模型 | H2D → Kernel → D2H 三步，按需重复 |
| warp / wave | 指令发射与调度的线程束，CUDA 为 32，MACA 为 64 |
| 共享内存 | Block 内共享、可编程、延迟低，是访存优化的主要抓手 |
| 占用率 | 活跃线程束数 / 硬件上限，决定延迟隐藏能力 |
| 木桶原理 | 芯片综合能力由最短的那一板决定，而非最高分项 |

> [!note] 版本说明
> V2 由原始课件截图（39 页）重构而来，原始文件 `lecture1 CPU和GPU硬件架构.md` 未改动。
> 保留原图的 8 处：实体卡、沐曦芯片架构、C500 体系结构、AP 体系结构、Fermi 逻辑管线、NVIDIA 演进时间轴、算力增长曲线、营收市值曲线；其余均转为文字与 Mermaid 图。
