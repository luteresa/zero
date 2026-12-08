---
title: lecture2 · 并行计算平台与软件开发生态
aliases:
  - MXMACA 生态与软件栈
  - 并行计算平台
tags:
  - mx-edu
  - GPU
  - MACA
  - 并行计算
  - 算子库
  - Profiler
created: 2026-11-25
updated: 2026-11-25
---

# 并行计算平台与软件开发生态

> [!abstract] 这一讲要回答什么
> 一块 GPU 芯片凭什么变成"一个平台"？答案是芯片之外的那五层软件。这一讲先看清硬件版图与两条生态路线，再逐层拆开 MXMACA 的全栈、工具链与算子库，最后落到 PyTorch 上跑一次真实的 `torch.matmul`，看它从 Python 一路掉到 mcBLAS 内核的全过程。

**学习目标**

1. 洞察并行计算与开发生态的演进脉络和核心痛点
2. 掌握 MACA 计算生态软件栈的关键组件与协同机制
3. 具备 CUDA 应用向 MACA 平台迁移的工程化实操能力
4. 建立从开发者视角解读生态兼容性优势的技术沟通力

## 目录

- [[#1 并行计算平台：芯片之外的五层软件]]
  - [[#1.1 平台到底由什么构成]]
  - [[#1.2 主流并行计算硬件版图]]
  - [[#1.3 两条生态路线：算力优先 vs 通用优先]]
- [[#2 MXMACA 计算生态、软件栈与工具链]]
  - [[#2.1 沐曦 GPU 全栈解决方案]]
  - [[#2.2 沐曦 GPU 产品矩阵]]
  - [[#2.3 开发运维工具链全景]]
  - [[#2.4 cu-bridge：API 与编程模型双向兼容]]
  - [[#2.5 mcTracer：先看清"运行过程"]]
  - [[#2.6 mcTracer 与 Nsight Systems 对照]]
- [[#3 核心 AI 框架与算子库]]
  - [[#3.1 现代 AI 框架全景：四个分工]]
  - [[#3.2 从基础线性代数到 FlashAttention 的三级跃迁]]
  - [[#3.3 mcBLAS：驱动 AI 的加速引擎]]
  - [[#3.4 mcDNN：深度学习的 GPU 加速库]]
  - [[#3.5 FlashAttention V2：突破 Attention 瓶颈]]
  - [[#3.6 为什么 PyTorch 主导了 LLM 时代]]
  - [[#3.7 大模型执行栈的四层分工]]
- [[#4 MXMACA PyTorch 实操]]
  - [[#4.1 MXMACA PyTorch 分层视图]]
  - [[#4.2 torch.matmul 的真实生命周期]]
  - [[#4.3 性能测试实战：C600 上的矩阵乘法]]
  - [[#4.4 结果解读：先分清是 CPU 慢还是 GPU 慢]]
  - [[#4.5 进阶调优：AMP 与 torch.compile]]
- [[#附：概念速查]]

---

## 1 并行计算平台：芯片之外的五层软件

**并行计算平台**：不仅是芯片，它是「硬件架构 + 编程模型 + 工具链 + 运行时 + 加速库 + 分发/部署」的系统组合。

**核心目标**：用更高吞吐与更低延迟，支撑 AI 训练与推理、HPC（高性能计算）、复杂图形渲染、大规模数据分析及科学仿真。

**真正的护城河**：平台间的差异与壁垒往往在软件层——向下屏蔽硬件复杂度，向上提供极致的优化深度与生态兼容性。

### 1.1 平台到底由什么构成

```mermaid
flowchart TB
  subgraph P["平台 = 硬件 + 五层软件"]
    direction LR
    HW["硬件架构<br/>算力 · 显存 · 互联"] --> PM["编程模型<br/>线程层次 · 内存模型"]
    PM --> TL["工具链<br/>编译器 · 调试器 · Profiler"]
    TL --> RT["运行时<br/>驱动 · 通信库"]
    RT --> LIB["加速库<br/>BLAS · DNN · Attention"]
    LIB --> DEP["分发 / 部署<br/>容器 · 集群 · 监控"]
  end
  P --> USE["目标场景<br/>AI 训练与推理 · HPC<br/>图形渲染 · 大数据 · 科学仿真"]
  USE -.->|负载反馈倒逼每一层演进| HW
```

这条链条解释了为什么"换一块芯片"远比"换一张卡"难：上层每一环都要重新落一遍。也解释了 3.2 节里 `torch.matmul` 为什么要穿过四层才能落到硬件。

### 1.2 主流并行计算硬件版图

课件给的判断是「异构常态化」——CPU、GPU、专用加速器、FPGA 四类器件各守一段场景，不再是谁替代谁。

| 器件 | 架构特征 | 主战场 | 软件生态 |
| --- | --- | --- | --- |
| **CPU** | 多核 + SIMD 架构 | 通用计算底座，负责调度、控制与标量逻辑 | OpenMP / TBB / oneDNN |
| **GPU** | 极高吞吐量（SIMT） | AI 训练/推理与 HPC 的绝对主战场 | CUDA / MXMACA / ROCm |
| **专用加速器** | 云厂商与初创定制，特定场景极优 TCO 与延迟 | 单一负载做深做透（推理、训练专用） | TPU / Trainium / LPU |
| **FPGA** | 极低确定性延迟 + 硬件级可编程 | 网络、金融等对抖动极度敏感的领域 | Vitis / Vivado |

> [!important] 一句话区分
> CPU 让**一个线程尽快做完**，GPU 让**一万个线程同时有事做**，专用加速器让**一类算子只做这一件事**，FPGA 让**延迟可被精确预测**。四者的软件生态也因此分裂成四套互不通用的语言。

### 1.3 两条生态路线：算力优先 vs 通用优先

主流并行计算编程生态只有两条路线，课件用一张表把差异压到了五个维度：

| 维度 | 算力优先异构计算生态 | 通用优先异构计算生态 |
| --- | --- | --- |
| **代表平台** | CUDA、MXMACA | SYCL（oneAPI）、OpenCL |
| **核心差异** | **极致性能**：峰值算力即有效算力，底层 API 暴露，手工榨干硬件算力 | **通用折衷**：跨厂商 / 开放标准，抽象层高，较难在所有硬件达最优 |
| **行业地位** | CUDA 是事实上的行业标准编程生态 | 跨厂商推进缓慢，事实行业逐渐边缘化 |
| **开发体验** | **工具成熟**：极强的剖析器（如 Nsight）与加速库 | **生态追赶**：调试工具与基础库不够丰富；理论上一份代码兼容多硬件（CPU/GPU/FPGA），但框架跟进依赖硬件厂商的插件 / 后端适配，跨厂商工具链推进缓慢 |
| **战略价值** | **生态上游**：能效、生态、易用性加持，框架首发支持，开发路径阻力最小 | **战略选项**：成为规避锁定、实现供应链多元的抓手，但商业化推进缓慢 |

> [!note] 这张表其实是全讲的前提
> 沐曦选择加入"算力优先"这一侧（兼容 CUDA 语义），因为这一侧的开发路径阻力最小；但要在这个生态里被接受，就必须自证"工具链不弱于 Nsight、加速库不弱于 cuBLAS"。第 2、3 章基本都是在补这两块证据。

---

## 2 MXMACA 计算生态、软件栈与工具链

### 2.1 沐曦 GPU 全栈解决方案

课件把全栈画成五层，自下而上是硬件、驱动、语言/编译、加速库、应用层——这正是 [[#1.1 平台到底由什么构成]] 那条链的具体实现。

```mermaid
flowchart TB
  A["应用层 Application Layer<br/>PyTorch · TensorFlow · PaddlePaddle · Megatron-LM · DeepSpeed · vLLM · Diffusers · Flux<br/>行业生态：智算 / 通用计算 / 数据处理"]
  B["MXMACA 加速库<br/>mcDNN · MCCL · MPI · Converter / Quantizer<br/>BLAS · FFT · Sparse · Solver · Random · Eigen · Thrust · CUB · XFormers · FlashAttention"]
  C["MXMACA 语言与编译<br/>LLVM · C++（MACA C++）· Fortran · OpenMP · OpenACC · Python · mcTriton"]
  D["MXMACA 驱动<br/>Profiler · UMD · KMD · RDMA · Virtualization · Docker · sGPU · SMI"]
  E["硬件<br/>MetaX C500 / C550 / C600 / C700 · CPU · MEM · DPU/NIC · SSD · BMC"]
  A --> B --> C --> D --> E
```

| 层 | 职责 | 判断依据 |
| --- | --- | --- |
| 应用层 | 承接框架与行业负载 | 框架能否开箱跑通，决定生态的第一道门槛 |
| 加速库 | 把数学问题变成高效内核 | 与 cuBLAS / cuDNN / NCCL 一一对位，是性能上限所在 |
| 语言与编译 | 让 CUDA 源码与 C/C++/Fortran 代码能编译下来 | 兼容性的入口，cu-bridge 与 mxcc 都挂在这层 |
| 驱动 | 资源管理、虚拟化、监控 | 决定能不能多租户、能不能容器化、能不能被运维看见 |
| 硬件 | 算力、显存、互联 | OAM/PCIe 形态与多卡互联能力 |

> [!note] 命名提醒
> 课件在同一套栈里混用了两种写法：`MACA DNN` / `mcDNN`、`MACA-RT` / `macart`。本文统一采用文档其余部分使用的 `mc` 前缀，遇到课件截图里的旧写法按同一组件理解即可。

### 2.2 沐曦 GPU 产品矩阵

从上往下看，行业应用使用模型，模型依赖训练框架、分布式加速组件和推理引擎，框架与引擎再通过 MXMACA 调用 GPU。集群运维平台横跨这些层级，负责监控、设备管理与编排。

| 层级 | 代表内容 | 说明 |
| --- | --- | --- |
| 行业应用层 | 医疗健康、金融、交通、大文娱、能源、教科研 …… | 国产 GPU 支撑应用蓬勃发展，赋能千行百业 |
| 模型层 | LLaMA 1/2/3、CodeLLaMA、GLM/ChatGLM、Qwen/Qwen1.5、Baichuan 2/4、InternLM 1/2、Mistral/Mixtral、GPT-3 175B、LLaVA、Aquila、Ziya、DeepSeek 33B/V3、Yi、Stable Diffusion 1.5/2.1/XL | 发挥 GPGPU 优势，快速支持更多、更新的大模型 |
| 基础软件层 · 训练平台与集群管理 | 基础训练框架：PyTorch、TensorFlow、MindSpore、PaddlePaddle<br/>分布式加速：DeepSpeed、Megatron-LM、Colossal-AI、Llama Factory、Diffusers、FlagScale、InternEvo、BMTrain<br/>推理引擎：vLLM、PPL、LmDeploy | 框架原生兼容，极速适配调优，加速大模型落地 |
| 基础软件层 · MXMACA 异构计算软件栈 | mcDNN、mcBLAS、MCCL、macaRT、Converter/Quantizer、mxcc、Python、C++（MXMACA C++）、Triton、KMD、UMD、RDMA、Virtualization、Docker、Profiler、SMI | 自研软件栈，实现国产 GPU 零成本迁移 |
| 基础软件层 · 硬件 | 曦云 / 曦思系列（OAM 模组、PCIe 卡、整机、集群） | 丰富的 GPGPU 产品矩阵，夯实算力底座 |
| 集群运维管理平台（右侧独立一列） | Prometheus/Grafana、mx-exporter、mx-dcm、mx-report、mx-smi、Kubernetes | 覆盖监控、报表、设备管理与容器编排 |

### 2.3 开发运维工具链全景

课件的 18 个工具（开发侧 9 + 运维侧 9）可以按"开发 / 运维"两类、"系统—核函数—指令"三个粒度归位：

| 分类 | 子类 | 工具 | 用来回答什么问题 |
| --- | --- | --- | --- |
| 应用开发 · 调试调优 | GPU 异构系统 | `cu-bridge` | CUDA 程序怎么不改代码就跑起来 |
| | | `mcTracer` | 程序什么时候在做什么，CPU 与 GPU 谁在等谁 |
| | | `mcLog` | 运行时日志与错误现场 |
| | GPU 核函数性能 | `mcProfiler` | 哪个 kernel 最耗时、访存效率如何 |
| | | `MCPTI Libs` | 在核函数里手工打点，测指定代码段 |
| | | `kernel selection` | 同一算子多个实现，为何选了这一个 |
| | GPU 核函数功能 | `GPU printf` | 核函数内部打印调试 |
| | | `GPU Trap Handler` | 非法访存等异常的现场捕获 |
| | GPU 核函数指令 | `cycle-trace` | 逐 cycle 的指令级执行细节 |
| 应用运维 · 系统管理 | 集群管理 | `mx-dcm` | 集群资源与作业编排 |
| | 集群调优 | `autoTuner` | 参数自动搜索 |
| | 慢节点检测 | `mx-brain` | 哪个节点拖慢了整体 |
| | 集群故障自愈 | `DLRover` | 训练任务故障后自动恢复 |
| | GPU 管理 | `mx-smi` | 卡的状态、利用率、显存 |
| | 日志管理 | `mx-report` | 日志归集与报表 |
| | 性能测试 | `mx-vs` | 基准跑分与对比 |
| | 数据采集 | `mx-exporter` | 指标导出到 Prometheus |
| | 故障诊断 | `mx-digease` | 一键诊断与建议 |

> [!tip] 顺序建议
> 集群侧先检查节点健康与指标，再用 `mx-smi` 确认设备状态。到了单节点，用 `mcTracer` 看 CPU、GPU 和 API 在时间线上的关系。锁定热点 kernel 后，用 `mcProfiler` 查看性能指标，遇到需要解释的指令级行为再用 `cycle-trace`。

### 2.4 cu-bridge：API 与编程模型双向兼容

课件标题是"遵从 GPU 编程事实行业标准"，核心是两条并行的兼容路径——一条管源码，一条管已编译好的二进制。

```mermaid
flowchart LR
  SRC["CUDA 源码<br/>.cu / .cpp"] -->|路径 A：源码级| MXCC["mxcc<br/>MACA 编译器"]
  MXCC --> K1["MXMACA 内核<br/>运行于 MetaX GPU"]
  BIN["已编译的 CUDA 程序<br/>链接 libcudart / libcuda"] -->|路径 B：二进制级| CB["cu-bridge<br/>符号替换 + API 拦截"]
  CB -->|i.e._cudaMalloc → i.e._mcMalloc| RT["MXMACA Runtime / Driver"]
  RT --> K1
  K1 --> OUT["同一份 CUDA 代码<br/>在沐曦 GPU 上跑通"]
```

| 路径 | 触发条件 | 机制 | 代价 |
| --- | --- | --- | --- |
| A · 源码级 | 手上有源码，愿意重编译 | `mxcc` 直接编译成 MetaX GPU 指令 | 需处理少量不支持的扩展与内联 PTX |
| B · 二进制级 | 只有编译产物，或不想改构建流程 | cu-bridge 做**符号替换**（`i.e._cudaMalloc` ↔ `i.e._mcMalloc`）与 **API 拦截**（API interpret），把 CUDA Runtime/Driver 调用转接到 MXMACA | 多一层转接，个别 API 语义需适配 |

> [!important] 为什么这件事决定生态成败
> 课件把结果标成两句话——**开放兼容（复用全球生态）** 与 **自主创新（信创可控生态）**。前者靠 cu-bridge 把存量 CUDA 资产搬过来，后者靠 MXMACA 自己的编译与库往上长。两边都要，才既能"零成本迁移"，又不被 CUDA 的版本节奏牵着走。

下面两段环境变量配置，就是让编译与运行都指向正确位置的最小集合：

```shell
# 1) 基础 MACA 环境：编译器、命令行工具、动态库
export MACA_PATH=/opt/maca
export PATH=${MACA_PATH}/mxgpu_llvm/bin:${MACA_PATH}/bin:$PATH
export LD_LIBRARY_PATH=${MACA_PATH}/lib:$LD_LIBRARY_PATH
```

```shell
# 2) cu-bridge 环境：CUCC_PATH 指向 cu-bridge，CUDA_PATH 也随之指向它
export CUCC_PATH=/opt/maca/tools/cu-bridge
export PATH=${CUCC_PATH}/bin:${CUCC_PATH}/tools:${PATH}
export MACA_PATH=/opt/maca
export CUDA_PATH=${CUCC_PATH}
```

> [!tip] 两段的关系
> 第一段装的是 **MACA 原生工具链**（`mxcc`、`mxgpu_llvm`）；第二段把 `CUDA_PATH` 指向 cu-bridge，等于告诉所有"找 CUDA 头文件和库"的构建脚本：CUDA 就在这儿。所以第二段要在第一段之后执行，否则 `PATH` 会被覆盖。

### 2.5 mcTracer：先看清"运行过程"

`mcTracer` 是系统级工具，它不对单个 kernel 做深入分析，而是回答"这段时间里发生了什么、谁在等谁"。

> [!quote] 适用场景
> 关注 MACA 程序的"运行过程"：
> - 探查同步 / 协同问题
> - 探查程序活动何时发生
> - 探查程序活动彼此的关联性
>
> 适合初步的性能瓶颈分析：
> - 快速摸底最耗时的程序活动
> - 快速**定位**优化对象

它要回答的其实就是这五个问题，也正是所有人排查性能时的第一反应：

```text
Kernel 什么时候开始运行的？
两个 Kernel 之间间隔了多久？
是 Kernel 在 GPU 上花了太多时间拖慢了程序？
还是我的 APP 在 CPU 上的调度花的时间太久？
我该优化 CPU 的业务逻辑还是 GPU 上的 Kernel？
```

跑一个最小示例，输出里已经包含了判断所需的关键信息（示例命令用的是短名 `mcTrace`，与 `mcTracer` 等价）：

```shell
mcTrace ./vectorAdd
```

```text
[Vector addition of 50000 elements]
mctxAutoStart called!
mcToolsExtPid_UsedPort: 133758-32775
Interact with tools, pid: 133758
Tracer client send Connect Ack: 0, pid: 133758
(Tracer): 14:25:59 [INFO] Rpc connection established!
(Tracer): 14:25:59 [INFO] Successfully sent file info for pid: 133758
Copy input data from the host memory to the MACA device
MACA kernel launch with 196 blocks of 256 threads
Copy output data from the MACA device to the host memory
Test PASSED
MACA Sample Done
(Tracer): 14:25:59 [INFO] Collected all subprocess info
(Tracer): 14:25:59 [INFO] PID: 133758 | Output Path: .../tracer_out-133758.json
(Tracer): 14:25:59 [INFO] Tracer ends execution.
```

三个信息点值得注意：`Rpc connection established` 说明 tracer 是通过 RPC 挂到目标进程上的（所以能 attach 已在跑的进程）；`MACA kernel launch with 196 blocks of 256 threads` 是网格配置，直接对应占用率；最后落地的 `tracer_out_${pid}.json` 就是能在 mcTracer Viewer 里打开的时间线。

> [!note] 粗粒度与深度的分工
> 课件明确写了：`mcTracer` 只负责粗粒度定位，**深度优化**要交给 `mcprofile` 与 `MCPTI Libs`。实操中的推荐路径是——先用 `mcTracer` 看一个总览，再用更细粒度的工具看 kernel 调度。

### 2.6 mcTracer 与 Nsight Systems 对照

同一件事，两套工具的分层逻辑几乎同构：**系统级看全局 → 核函数级看热点 → 指令级看细节**。

```mermaid
flowchart TB
  T1["mcTracer<br/>系统级 · 基于过程<br/>时间线海量采样 · 中等负载<br/>输出：全局优化方向"]
  T2["mcProfiler<br/>核函数级 · 基于统计<br/>整体度量 · 低负载<br/>输出：核函数优化方向"]
  T3["cycle-trace<br/>指令级 · 基于过程<br/>每 cycle 指令执行细节 · 低负载<br/>输出：精细优化方向"]
  T1 -->|耗时不符合预期的核函数| T2
  T1 -->|想看指令执行细节| T3
  T2 --> T3
  DONE["功能与性能符合预期<br/>结束调试"]
  T1 -.->|整体负载行为正常| DONE
  T2 -.-> DONE
  T3 -.-> DONE
```

| 功能维度 | Nsight Systems | MACA mcTracer |
| --- | --- | --- |
| 抓取数据类型 | CPU/GPU 活动、CUDA API、GPU 核函数、NVTX 标签等 | CPU/GPU 活动、CUDA/MACA API、GPU 核函数、NVTX/MCTX 标签等 |
| 标记能力 | 支持 NVTX 自定义标签段 | 支持 NVTX / MCTX 自定义标签段 |
| 多 GPU / 集群支持 | 有限支持（单机为主） | 支持单机，也支持多机 |
| Attach 模式 | 支持 GUI 和 CLI attach | 支持 attach 模式（`-attach` 参数） |
| 命令行采集 | `nsys profile [options] ./app` | `mcTracer [options] ./user_program` |
| 结果文件格式 | `.nsys-rep`（可导入 GUI 分析） | `tracer_out_${pid}.json` |
| 可视化工具 | Nsight Systems GUI | mcTracer Viewer |

> [!tip] 迁移时的对照关系
> 写过 `nsys profile ./app` 的人，把命令换成 `mcTracer ./app`、把 `.nsys-rep` 换成 `tracer_out_*.json` 就够了；多机支持反而是 mcTracer 相对宽松的一点，因为 Nsight Systems 在多机场景下支持有限。

课件把性能分析分成三个粒度。已有的采集格式与命令对照适用于第一步，确认热点后再切换到核函数或指令级工具。

| 分析粒度 | NVIDIA 工具 | MXMACA 工具 | 观察重点 |
| --- | --- | --- | --- |
| 系统时间线 | Nsight Systems | `mcTracer` | CPU 与 GPU 活动、API 调用、同步等待与核函数排布 |
| 核函数性能 | Nsight Compute | `mcProfiler` | 热点核函数的性能指标，定位访存或计算瓶颈 |
| GPU 指令执行 | | `cycle-trace` | 查看指令执行时序，分析已定位到指令层的问题 |

---

## 3 核心 AI 框架与算子库

这一章把"框架 → 算子库 → 内核"这条竖线具体化：先看框架的分工，再看算子库如何三级递进，最后落到 FlashAttention 这个把算法与硬件绑在一起设计的例子。

### 3.1 现代 AI 框架全景：四个分工

课件把生态切成四块。我按实际流水线顺序重排了它们——训练底座 → 分布式训练 → 后训练对齐 → 推理部署，因为课件上的原顺序把"推理部署"放在"后训练"之前，读起来会跳。

```mermaid
flowchart TB
  subgraph G1["① 基础训练底座"]
    A1["PyTorch<br/>AI 研究与工程标准"]
    A2["TensorFlow<br/>成熟的工业级生态"]
    A3["飞桨 Paddle<br/>百度开源产业级平台"]
  end
  subgraph G2["② 分布式训练"]
    B1["DeepSpeed<br/>微软 · ZeRO 显存优化<br/>低成本训千亿参数"]
    B2["Megatron-LM<br/>英伟达主导<br/>Transformer 3D 并行"]
  end
  subgraph G3["③ 后训练与对齐"]
    C1["veRL<br/>字节开源<br/>生产级 RLHF / PPO"]
  end
  subgraph G4["④ 推理与部署"]
    D1["vLLM<br/>高吞吐 · PagedAttention"]
    D2["SGLang<br/>复杂提示词与多模优化"]
    D3["ONNX Runtime<br/>跨硬件高性能推理"]
  end
  G1 --> G2 --> G3 --> G4
```

| 环节 | 代表 | 它解决的问题 |
| --- | --- | --- |
| 基础训练底座 | PyTorch / TensorFlow / Paddle | 提供张量、自动微分与模型描述能力 |
| 分布式训练 | DeepSpeed / Megatron-LM | 把单卡放不下的模型与批量摊到多卡多机 |
| 后训练与对齐 | veRL | 用强化学习（RLHF/PPO）把基座模型调成可用助手 |
| 推理与部署 | vLLM / SGLang / ONNX Runtime | 把训练好的权重变成低延迟、高吞吐的服务 |

### 3.2 从基础线性代数到 FlashAttention 的三级跃迁

这一页是全讲的骨架：三个库不是并列关系，而是**一层盖一层**的递进。

```mermaid
flowchart LR
  A["cuBLAS / mcBLAS<br/>基础线性代数库<br/>GEMM · AXPY · 向量运算"]
  B["cuDNN / mcDNN<br/>深度神经网络原语库<br/>卷积 · 池化 · 归一化 · 激活"]
  C["FlashAttention<br/>注意力算法 + 算子融合<br/>O(N²) 显存 → 线性"]
  A -->|"被更高层调用：算子拼装"| B
  B -->|"瓶颈转移：注意力成为主开销"| C
```

| | cuBLAS / mcBLAS | cuDNN / mcDNN | FlashAttention |
| --- | --- | --- | --- |
| **定位** | 基础线性代数库 | 深度神经网络原语库 | 革命性的注意力优化算法 |
| **核心问题** | 高效执行标准矩阵乘法（GEMM）与向量运算 | 高度优化 CNN/RNN 算子（卷积、池化、归一化、激活） | 突破标准 Attention 中 O(N²) 的内存读写（HBM）瓶颈 |
| **典型场景** | 全连接层、基础数学计算；通用性极强，所有框架的底层基石 | 构建各种神经网络架构，利用启发式搜索寻找最优算法 | 大语言模型（LLM）、长上下文（Long Context）训练与推理 |
| **关系 / 局限** | 不感知复杂的神经网络结构，单纯执行数学运算 | 属于更高层抽象，内部常常调用 cuBLAS 完成基础运算 | 算子融合（Kernel Fusion），将多步运算合一，极大提速并节省显存 |

> [!important] 课件 Note
> 经典卷积神经网络模型开发，底层框架选 **mcDNN / mcBLAS**；部署或训练现代大语言模型，**FlashAttention 是必选标配**。

### 3.3 mcBLAS：驱动 AI 的加速引擎

为 AI 与 HPC 打造的 GPU 加速基础线性代数计算库，能力分四块：

| 能力 | 具体内容 |
| --- | --- |
| **丰富的 API 生态** | `mcBLAS` 提供标准 BLAS Level 1–3 接口；`mcBLASLt` 是更灵活的 GEMM 接口，支持参数可编程；`mcBLASXt` 支持单节点多 GPU 自动分发与扩展 |
| **Tensor Core 与混合精度** | 全面支持 Tensor Core 加速矩阵乘法（GEMM）；支持 FP16、BF16、TF32 等混合精度计算；C600U 架构可用 FP8（E4M3/E5M2）矩阵乘 |
| **算子融合（Operator Fusion）** | Epilogue 融合：把 Bias + 激活（如 GELU）与 GEMM 合并；减少读写与带宽开销，提升 Transformer 前向/反向吞吐 |
| **并行与极致性能** | 支持 MACA Streams，实现多任务并行与计算重叠；提供 Batched 接口，高效处理海量小矩阵；内置启发式与调优选项，为不同规模选择最优实现 |

> [!note] 三个 API 后缀怎么记
> 基础版 `mcBLAS` 对齐 cuBLAS；`Lt`（Lightweight）给你更大的 GEMM 参数自由度，适合自定义 epilogue；`Xt`（eXtended）解决"一张卡放不下/算不快"的多卡切分。**先能用，再可控，最后能扩。**

### 3.4 mcDNN：深度学习的 GPU 加速库

面向 DNN 高频算子的高性能 GPU 内核，支持 Tensor Core 加速与多框架无缝集成：

| 能力 | 具体内容 |
| --- | --- |
| **核心算子加速** | 为神经网络基础操作提供高度调优的实现：卷积（前向与反向）、RNN（前向与反向）、矩阵乘与池化、归一化与激活函数 |
| **融合优化与调度** | 利用架构级特性榨取硬件极限性能：Tensor Core 自动适配并加速计算密集型操作；图融合优化减少显存读写开销；启发式算法为特定输入规模自动选择最优实现 |
| **多框架生态集成** | 作为底层引擎支撑主流深度学习工具链：广泛支持 PyTorch、JAX、TensorFlow 等；提供易用的 C++ 前端 API；无缝衔接 ONNX-RT 进行高性能推理 |

### 3.5 FlashAttention V2：突破 Attention 瓶颈

它同时做了三件事：改算法、改并行、改硬件利用。

```mermaid
flowchart LR
  S["标准 Attention<br/>QK^T 生成 N×N 中间矩阵<br/>写回 HBM 再读回"]
  S -->|"O(N²) 读写"| X["长序列显存爆炸<br/>SM 大量空转"]
  T["FlashAttention V2<br/>分块 Tiling + 重计算<br/>中间结果留在 SRAM"]
  T -->|"O(N) 占用"| Y["显存随序列长度线性增长<br/>GEMM 吞吐达理论峰值 73%"]
  X -.->|同等精度下改写实现| T
```

| 优化方向 | 做法 | 效果 |
| --- | --- | --- |
| **算法重构：IO 感知计算** | 通过分块（Tiling）和重计算（Recomputation），把中间结果留在片上 SRAM，避免写回 HBM | 显存占用从序列长度的二次方降为线性，极大减少 HBM 与 SRAM 间的数据搬运 |
| **并行化策略：多维度并行** | 在传统 Batch / Head 维度之外，引入**序列长度维度**并行 | 长序列、小 Batch 场景下能充分激活 GPU 所有 SM，消除算力闲置 |
| **硬件利用率：Tensor Core 深度优化** | 针对现代 GPU 架构，消除冗余的归一化操作 | 计算密集型 GEMM 吞吐达理论峰值的 **73%**，远超传统实现 |

**性能数字（vs 标准实现）**

| 指标 | 数值 | 含义 |
| --- | --- | --- |
| 综合提速倍数 | **5–9×** | 端到端训练/推理加速 |
| GPU 理论吞吐率 | **73%** | 接近硬件理论上限 |
| 显存增长复杂度 | **Linear** | 随序列长度线性，而非平方 |
| 训练效率 | **225 TFLOPS/s** | 实测吞吐 |

> [!tip] 为什么"消除冗余归一化"能提速这么多
> 标准实现里每算完一块就要做一次 softmax 归一化，而 softmax 的 max/sum 需要遍历整行才能确定。分块之后无法一次拿到全行统计量，FlashAttention 用**在线 softmax**（running max / running sum）边算边修正，把多次全行归一化压成一次递增修正——省下的是 HBM 往返，不是 FLOPs。

### 3.6 为什么 PyTorch 主导了 LLM 时代

| 原因 | 事实 |
| --- | --- |
| **1. AI 研究的事实标准** | Hugging Face Transformers 等核心生态原生基于 PyTorch 构建；超过 **100 万个模型**依赖其 Pythonic 的动态计算图，实现快速的原型设计与迭代 |
| **2. 为超大规模训练而生** | 原生内置 **FSDP**（完全分片数据并行），可将千亿级参数模型无缝分片至数千张 GPU，从根本上解决显存溢出难题 |
| **3. PyTorch 2.0 编译器飞跃** | 仅需一行 `torch.compile` 即可作为 JIT 编译器，将 Python 代码优化为高效的 GPU 底层内核，性能可媲美原生机器码 |
| **4. 产业界全面整合** | 由 Linux 基金会治理；Meta、OpenAI 以及几乎所有头部 AI 实验室均采用 PyTorch 作为训练前沿基础模型的底层框架 |

> [!note] 这四条对国产 GPU 意味着什么
> 生态赢家通吃。既然研究和产业都压在 PyTorch 上，那么"能不能跑 PyTorch、跑得好不好"就成了硬件厂商的生死线——这也解释了下一章为什么要专门拆 MXMACA 版 PyTorch 的分层结构。

### 3.7 大模型执行栈的四层分工

把上面几节串起来，一次 LLM 前向实际穿过四层，每层只负责一件事：

```mermaid
flowchart TB
  L1["大语言模型 LLM<br/>Transformer 结构定义 · 参数权重存储与加载"]
  L2["AI 框架<br/>PyTorch · SGLang<br/>计算图构建与自动微分 · 模型编译与调度"]
  L3["加速算子库<br/>mcBLAS · mcDNN · FlashAttention<br/>高度优化的矩阵乘法 · 显存级内核融合"]
  L4["GPU 硬件<br/>AP · Tensor Core · HBM<br/>提供极高并发算力与显存数据吞吐"]
  L1 --> L2 --> L3 --> L4
```

| 层 | 上一层交给它的任务 | 它向下承诺什么 |
| --- | --- | --- |
| LLM | — | 结构与权重 |
| AI 框架 | 把模型变成可执行的计算图 | 正确的梯度、可调度的算子序列 |
| 加速算子库 | 把算子变成高效内核 | 接近峰值的 GEMM、融合后的访存 |
| GPU 硬件 | 执行内核 | 算力与带宽的物理上限 |

> [!important] 优化只能在自己的层内做
> 这条栈也说明了性能优化的边界：框架层能做的是减少算子数量与调度开销（`torch.compile`），算子库层能做的是融合与选优（mcBLAS/mcDNN），硬件层能做的是提高占用率。**指望在框架层解决 HBM 带宽问题是不现实的**，反之亦然。

---

## 4 MXMACA PyTorch 实操

### 4.1 MXMACA PyTorch 分层视图

PyTorch 在沐曦上的实现分三层，中间由 `pybind` 这个跨语言桥接层连接：

```mermaid
flowchart TB
  subgraph HI["High-level：Python 前端"]
    direction LR
    T1["torch<br/>张量与基础 API"]
    T2["torch.nn<br/>模型层与核心算子"]
    T3["torch.autograd<br/>求导 Python 接口"]
    T4["torch.compile<br/>编译加速入口"]
  end
  PB["pybind<br/>跨语言调用桥"]
  subgraph MID["Mid-level：C++ 引擎"]
    direction LR
    M1["Autograd C++<br/>动态图与反向引擎"]
    M2["ATEN C++<br/>核心张量运算库"]
    M3["memory allocator<br/>显存缓存分配池"]
    M4["Dynamo + Inductor<br/>计算图捕获与优化"]
  end
  subgraph LOW["Low-level：内核实现"]
    direction LR
    K1["maca_kernels<br/>MX 定制内核"]
    K2["origin kernels<br/>原生 CUDA 实现"]
    K3["mcTriton<br/>编译生成高效内核"]
  end
  HI --> PB --> MID
  M2 --> K1
  M2 --> K2
  M4 --> K3
```

| 层 | 组件 | 作用 |
| --- | --- | --- |
| High-level | `torch` / `torch.nn` / `torch.autograd` / `torch.compile` | 用户可见的 Python API；`torch.compile` 是 2.0 之后的编译入口 |
| 桥接 | `pybind` | Python 与 C++ 之间的参数转换与调用派发 |
| Mid-level | `Autograd C++`、`ATEN C++`、`memory allocator`、`Dynamo+Inductor` | 反向引擎、算子注册表、显存池、图捕获与代码生成 |
| Low-level | `maca_kernels`、`origin kernels`、`mcTriton` | 真正跑在 GPU 上的内核：沐曦定制版、原生 CUDA 实现、Triton 生成版 |

> [!tip] 两个"内核来源"并存是刻意的
> `maca_kernels` 是沐曦针对自家架构手工调优的版本，`origin kernels` 是上游 PyTorch 的原生 CUDA 实现。前者追性能、后者保正确性与覆盖率——新算子先走 origin，验证后再逐步替换成 maca 版本。`memory allocator` 不产出内核，它为上面两层提供显存缓存池。

### 4.2 torch.matmul 的真实生命周期

一行 `C = torch.matmul(A, B)`，实际要穿过四个阶段才落到硬件：

```mermaid
flowchart LR
  S1["① Python 层调用<br/>C = torch.matmul A, B<br/>PyBind 解析参数 · 释放 GIL · 转入 C++"]
  S2["② Dispatcher 路由分发<br/>提取 Dispatch Key：CUDA · Float32<br/>在注册表查找 aten::matmul 的底层入口"]
  S3["③ ATen 算子层降解<br/>进入 at::matmul_maca<br/>检查连续性与矩阵维度 · 拆成 bmm 或 mm"]
  S4["④ 加速库与 Kernel Launch<br/>稠密矩阵调用 mcBLAS::mcblasSgemm<br/>内核下发到 GPU"]
  S1 --> S2 --> S3 --> S4
```

| 阶段 | 关键动作 | 出问题时看什么 |
| --- | --- | --- |
| ① Python 调用 | PyBind 解析参数、释放 GIL | Python 侧 profiling 里的 `aten::matmul` 自身耗时 |
| ② Dispatcher | 用 Dispatch Key（后端 + dtype）选实现 | 是否走到了意外的后端（如 fallback 到 CPU） |
| ③ ATen 降解 | 检查内存连续性，按维度拆成 `bmm`/`mm` | 非连续张量会触发隐式拷贝，表现为莫名的 `copy_` |
| ④ 加速库 | 调 `mcblasSgemm` 等优化实现并下发内核 | kernel 名字与耗时，是否选中了 TF32/FP16 版本 |

> [!important] 这四步就是"性能问题定位图"
> 后面 4.4 节看到的 `mcblas_Mck_tf32gemm_nn_...`，正是第 ④ 步选中的内核；而 `aten::matmul` 与 `aten::mm` 的耗时出现在第 ③ 步。能在这四步之间对上号，profiler 的输出才读得懂。

### 4.3 性能测试实战：C600 上的矩阵乘法

**测试流程**

```mermaid
flowchart LR
  A["写 profile.py<br/>activities = CPU + CUDA"] --> B["maca.sh 进容器<br/>python profile.py"]
  B --> C["控制台统计表<br/>key_averages 按 cuda_time_total 排序"]
  B --> D["trace.json<br/>export_chrome_trace"]
  D --> E["Perfetto / chrome://tracing<br/>看时间轴与 kernel 调度"]
  C --> F["判断瓶颈在 CPU 还是 GPU"]
  E --> F
  F -->|核函数仍不达标| G["mcTracer 看更细粒度调度"]
```

课件的三个实操要点，本质是"先确认测的是 GPU、再圈住要测的代码、最后按耗时排序"：

| 要点 | 做法 | 为什么 |
| --- | --- | --- |
| **确认设备** | 用 `ProfilerActivity.CUDA` 记录 GPU 耗时 | 只开 CPU 会得到一张"全是 Python 开销"的假表 |
| **包住关键路径** | 用 `record_function()` 标记关注的代码段 | 否则结果里混着框架启动、显存分配等噪声 |
| **导出分析表** | 按 `cuda_time_total` 排序打印 | 快速定界到最耗时的算子 |

**最小可运行脚本**

```python
import torch
import torch.nn as nn
from torch.profiler import profile, record_function, ProfilerActivity

# 准备数据
device = "cuda" if torch.cuda.is_available() else "cpu"
A = torch.randn(1024, 512, device=device)
B = torch.randn(512, 2048, device=device)

# 定义 Profiler
with profile(
    activities=[ProfilerActivity.CPU, ProfilerActivity.CUDA],
    record_shapes=True,
    with_stack=True
) as prof:
    with record_function("model_inference"):
        # 执行矩阵乘法
        res = torch.matmul(A, B)

# 打印结果表
print(prof.key_averages().table(sort_by="cuda_time_total", row_limit=10))
# 导出供 Chrome 查看 (chrome://tracing)
prof.export_chrome_trace("trace.json")
```

```shell
./maca.sh          # 进入测试容器
python profile.py  # 跑一次 profile
```

**三个关键观察点**

| 观察点 | 怎么看 | 能发现什么 |
| --- | --- | --- |
| `cuda_time_total` vs `cpu_time_total` | 两列对比 | 瓶颈在 GPU 执行，还是 CPU 调度与数据准备 |
| `record_shapes=True` | 看算子的输入形状 | 意外的巨大 Tensor（如某层 batch 被放大） |
| `with_stack=True` | 回溯 Python 调用栈 | 把底层 C++ 算子耗时对应回业务代码行 |

**两种输出产物**

| 产物 | 内容 | 用途 |
| --- | --- | --- |
| 控制台统计表 | 按耗时排序的 Top N 算子，含 CPU/CUDA 时间与调用次数 | 快速定界"谁最贵" |
| Chrome Trace（`trace.json`） | 完整时间轴 | 拖进 `chrome://tracing` 或 Perfetto 看并发与间隙 |

**容器脚本 `maca.sh`**

课件提供的这个脚本解决的问题比它看起来多——它不是简单 `docker run`，而是把沐曦环境下的四个常见坑都填了：

| 它处理的问题 | 做法 |
| --- | --- |
| 宿主 `/dev/mxcd` 属组是 `render(992)`，镜像里没这个 gid，`id` 会报 "cannot find name for group ID 992" | 首次在基础镜像上补一行 `groupadd -g 992 render`，构建出 `maca-dev:local` |
| 非交互场景（ssh 直接执行）报 "input device is not a TTY" | 检测 `[ -t 0 ] && [ -t 1 ]`，否则降级为 `-i` |
| 容器里生成的文件归 root 所有 | 以 `--user $(id -u):$(id -g) --group-add render` 运行 |
| 容器已在跑、又开一个终端 | 用 `docker exec` 进入，退出不会停掉容器 |

```shell
#!/usr/bin/env bash
# maca.sh —— 一条命令进出沐曦 MACA 测试容器，exit 即停止
#
#   ./maca.sh            进入容器（不存在则自动创建），在里面 exit 容器随即停止
#   ./maca.sh status     查看容器状态
#   ./maca.sh stop       手动停止容器
#   ./maca.sh reset      删除并重建（容器层改动会丢，/work 里的文件不受影响）
#
# 可用环境变量覆盖默认值：
#   MACA_IMAGE / MACA_BASE_IMAGE / MACA_NAME / MACA_HOSTDIR / MACA_DRIVER / MACA_SHM
set -uo pipefail

IMAGE="${MACA_IMAGE:-maca-dev:local}"
BASE_IMAGE="${MACA_BASE_IMAGE:-maca-base:3.9}"
NAME="${MACA_NAME:-maca-$(id -un)}"
HOSTDIR="${MACA_HOSTDIR:-$HOME/leonyu}"
DRIVER="${MACA_DRIVER:-/opt/mxdriver}"
SHM="${MACA_SHM:-8g}"

c_info() { printf '\033[36m[maca]\033[0m %s\n' "$*"; }
c_warn() { printf '\033[33m[maca]\033[0m %s\n' "$*"; }
c_die()  { printf '\033[31m[maca]\033[0m %s\n' "$*" >&2; exit 1; }

exists()     { docker inspect -f '{{.Id}}' "$NAME" >/dev/null 2>&1; }
is_running() { [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = "true" ]; }

show_status() {
  if exists; then
    docker ps -a --filter "name=^${NAME}$" --format '  容器  {{.Names}}  {{.Status}}'
  else
    printf '  容器  %s（尚未创建）\n' "$NAME"
  fi
}

case "${1:-}" in
  -h|--help)
    sed -n '2,10p' "$0"; exit 0 ;;
  status)
    exists || c_die "容器 $NAME 还没创建过，先运行 ./maca.sh"
    show_status; exit 0 ;;
  stop)
    if is_running; then docker stop "$NAME" >/dev/null && c_info "已停止 $NAME"
    else c_info "$NAME 本来就没在运行"; fi
    exit 0 ;;
  reset)
    if exists; then docker rm -f "$NAME" >/dev/null && c_info "已删除 $NAME，下次运行会按当前配置重建"
    else c_info "$NAME 不存在，无需处理"; fi
    exit 0 ;;
  "")
    : ;;
  *)
    c_die "未知参数：$1（用 --help 查看用法）" ;;
esac

# ---------- 前置检查 ----------
command -v docker >/dev/null || c_die "找不到 docker 命令"
docker info >/dev/null 2>&1 || c_die "docker 守护进程不可用（检查 systemctl status docker，或当前用户是否在 docker 组）"
[ -e /dev/mxcd ]  || c_die "/dev/mxcd 不存在：metax 驱动未加载？试 lsmod | grep metax"
[ -d "$DRIVER" ]  || c_die "$DRIVER 不存在：驱动用户态没装或路径不同"
[ -d "$HOSTDIR" ] || mkdir -p "$HOSTDIR" || c_die "无法创建 $HOSTDIR"

GID_RENDER="$(getent group render | cut -d: -f3)"
[ -n "${GID_RENDER:-}" ] || c_warn "本机没有 render 组，容器以当前用户身份运行，可能读不到 /dev/mxcd"

# ---------- 准备镜像：在基础镜像上补一个 render 组 ----------
# 宿主 /dev/mxcd 属组是 render(992)，但基础镜像的 /etc/group 里没有这个 gid，
# 于是 id/groups 会报 "cannot find name for group ID 992"。补一行消除该提示。
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  if ! docker image inspect "$BASE_IMAGE" >/dev/null 2>&1; then
    FOUND="$(docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep -m1 'torch2\.4.*py310' || true)"
    if [ -n "$FOUND" ] && docker image inspect "$FOUND" >/dev/null 2>&1; then
      docker tag "$FOUND" "$BASE_IMAGE"
    else
      c_die "找不到基础镜像，请用 MACA_BASE_IMAGE=<镜像tag> 指定"
    fi
  fi
  c_info "首次准备镜像 $IMAGE（在 $BASE_IMAGE 上补 render 组，几秒完成）..."
  BUILD_DIR="$HOME/.maca-build"
  mkdir -p "$BUILD_DIR"
  printf 'FROM %s\nRUN groupadd -g %s render 2>/dev/null || true\n' \
    "$BASE_IMAGE" "${GID_RENDER:-992}" > "$BUILD_DIR/Dockerfile"
  DOCKER_BUILDKIT=0 docker build -q -t "$IMAGE" "$BUILD_DIR" >/dev/null 2>&1 \
    || c_die "镜像构建失败，可手动执行：cd $BUILD_DIR && docker build -t $IMAGE ."
fi

# 没有终端时（比如 ssh 直接执行命令）降级为 -i，避免 "input device is not a TTY"
if [ -t 0 ] && [ -t 1 ]; then TTY=(-it); else TTY=(-i); fi

RUN_ARGS=(
  --device /dev/mxcd
  --device /dev/dri
  -v "$DRIVER:$DRIVER:ro"
  -v "$HOSTDIR:/work"
  -w /work
  --shm-size "$SHM"
  -e HOME=/work/.maca-home
)
if [ -n "${GID_RENDER:-}" ]; then
  RUN_ARGS+=( --user "$(id -u):$(id -g)" --group-add "$GID_RENDER" )
fi
mkdir -p "$HOSTDIR/.maca-home"

# ---------- 进入容器 ----------
if exists; then
  OLD_USER="$(docker inspect -f '{{.Config.User}}' "$NAME" 2>/dev/null)"
  if [ -z "$OLD_USER" ] && [ -n "${GID_RENDER:-}" ]; then
    c_warn "该容器是早期以 root 身份创建的，里面生成的文件会归 root。"
    c_warn "想让文件归属自己，退出后执行：./maca.sh reset"
  fi

  CUR_IMG="$(docker inspect -f '{{.Image}}' "$NAME" 2>/dev/null)"
  NEW_IMG="$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null)"
  if [ -n "$CUR_IMG" ] && [ -n "$NEW_IMG" ] && [ "$CUR_IMG" != "$NEW_IMG" ]; then
    c_warn "该容器基于旧镜像创建，执行 ./maca.sh reset 可切换到 $IMAGE"
  fi

  if is_running; then
    c_warn "容器已在运行（可能另有终端在里面）。本次以 exec 方式进入，退出不会停止容器。"
    docker exec "${TTY[@]}" -w /work "$NAME" bash
    exit $?
  fi

  c_info "容器已存在但处于停止状态，启动并附加..."
  c_info "在里面执行 exit 或 Ctrl-D，容器随即停止（数据在 $HOSTDIR 下，不会丢）。"
  docker start -ai "$NAME"
else
  c_info "首次创建容器 $NAME"
  c_info "宿主目录 $HOSTDIR 挂载到容器 /work；在里面 exit 即停止容器。"
  docker run "${TTY[@]}" --name "$NAME" "${RUN_ARGS[@]}" "$IMAGE" bash
fi

echo
c_info "已退出容器。"
show_status
c_info "文件都在 $HOSTDIR 下，容器停止不影响；下次直接 ./maca.sh 再进。"
```

### 4.4 结果解读：先分清是 CPU 慢还是 GPU 慢

粗粒度打印的结果是这样一张表（节选关键行）：

```text
--------------------------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------
                            Name    Self CPU %      Self CPU   CPU total %     CPU total  CPU time avg     Self CUDA   Self CUDA %    CUDA total  CUDA time avg    # of Calls
--------------------------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------
                  model_inference         0.00%       0.000us        99.98%     214.976ms     214.976ms      29.290ms        99.71%      29.290ms      29.290ms             1
                     aten::matmul         0.01%      28.580us        99.83%     214.639ms     214.639ms      85.248us        99.81%      85.248us      85.248us             1
  mcblas_Mck_tf32gemm_nn_256x256x64_4m1n4k_512t_stage...      61.94%     133.185ms        99.81%     214.611ms     214.611ms      85.248us         0.29%      85.248us      85.248us             1
                         aten::mm         0.00%      28.610us        99.83%     214.611ms     214.611ms       0.000us         0.00%       0.000us       0.000us             1
                Memset (Device)         0.00%       0.000us         0.00%       0.000us       0.000us      65.024us         0.22%      65.024us      65.024us             1
               mcCtxGetCurrent         0.00%       4.725us         0.00%       4.725us       4.725us       0.000us         0.00%       0.000us       0.000us             2
                mcDeviceGetCount         0.00%       0.282us         0.00%       0.282us       0.282us       0.000us         0.00%       0.000us       0.000us             1
     mcMemGetAllocationGranularity   0.00%       0.709us         0.00%       0.709us       0.709us       0.000us         0.00%       0.000us       0.000us             1
           mcGetDeviceProperties      0.00%       0.466us         0.00%       0.466us       0.466us       0.000us         0.00%       0.000us       0.000us             1
--------------------------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------  ------------
Self CPU time total: 215.014ms
Self CUDA time total: 29.375ms
```
![[IMG-20261125180121165.png]]
> [!important] 这张表最关键的一行是底部的两个 total
> `Self CPU time total: 215.014ms` 对 `Self CUDA time total: 29.375ms`——**CPU 侧花了 GPU 的 7 倍多时间**。所以这一次运行的瓶颈根本不在 GPU 算力，而在 CPU 侧的调度与首次调用开销（`mcCtxGetCurrent`、`mcDeviceGetCount`、`mcGetDeviceProperties` 这些初始化调用就是证据）。这也说明为什么真实基准必须**先预热**再计时，否则测到的是初始化成本。

从表里还能读出三件事：

| 现象 | 解读 |
| --- | --- |
| 内核名含 `tf32gemm` | 走的是 TF32 路径，不是 FP32 全精度；对比精度时要注意 `allow_tf32` 的开关 |
| `mcblas_...` 的 Self CUDA 只有 **85.248us**，但 Self CPU 高达 **133.185ms** | 这 133ms 是内核**选择**（启发式搜索）与下发的时间，不是计算时间 |
| `aten::matmul` CPU total 214.639ms ≈ `mcblas` CPU total 214.611ms | 说明几乎全部 CPU 时间都耗在进入 mcBLAS 这一层，Python 与 dispatcher 只占几微秒 |

**更详细的测试脚本**

需要扫不同形状、对比精度、批量出表时，课件提供了 `profiler_bench.py`。它的设计要点值得单独记一下：

| 设计 | 实现 | 解决什么 |
| --- | --- | --- |
| 三种测量 | 预热 / 事件计时（`cuda.Event`）/ 墙钟（`perf_counter`） | 区分"GPU 真实执行时间"与"调用者体感时间" |
| 预热 | `--warmup` 默认 10 次后才计时 | 消除首次调用的模块加载与启发式选择开销 |
| 扫描 | `--scan` 从 1024³ 到 8192³ 逐级放大 | 看算力随规模爬升、何时接近峰值 |
| 可选 TF32 | `--tf32 on/off/default` | 对比精度与吞吐的取舍 |
| 结果落地 | `--csv` 写 CSV、`--trace` 导 trace | 便于画曲线与二次分析 |

```py
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
profiler_bench.py —— 沐曦 MACA 上的矩阵乘基准 + profiler 分析

三种测量：
  1) 预热      消除首次调用的模块加载 / 启发式选择开销
  2) 墙钟      perf_counter + cuda.synchronize，反映真实吞吐
  3) profiler  看时间花在哪、kernel 叫什么、CPU/GPU 比例

常用用法：
  python profiler_bench.py                              # 默认 1024x512x2048 单次
  python profiler_bench.py -m 4096 -n 4096 -k 4096      # 指定形状
  python profiler_bench.py --scan                       # 扫一组预设尺寸，出算力曲线表
  python profiler_bench.py --scan 1024,2048,4096        # 只扫方阵
  python profiler_bench.py --scan 1024x512x2048,2048x2048x2048
  python profiler_bench.py --dtype fp16 --scan
  python profiler_bench.py --no-tf32                    # 强制 FP32 全精度（默认跟环境走）
  python profiler_bench.py --trace trace.json           # 额外导出 Chrome tracing 文件
  python profiler_bench.py --scan --csv result.csv      # 结果落成 CSV
"""
import argparse
import csv
import sys
import time

import torch

# 预设扫描尺寸：第一个是你的原始用例，其余是逐级放大的方阵
DEFAULT_SIZES = [
    (1024, 512, 2048),
    (1024, 1024, 1024),
    (2048, 2048, 2048),
    (4096, 4096, 4096),
    (8192, 8192, 8192),
]


def parse_sizes(spec):
    """'1024,2048' 或 '1024x512x2048,4096x4096x4096' -> [(m,n,k), ...]"""
    sizes = []
    for item in spec.split(","):
        item = item.strip().lower().replace("*", "x").replace(" ", "")
        if not item:
            continue
        parts = item.split("x")
        if len(parts) == 1:
            n = int(parts[0])
            sizes.append((n, n, n))
        elif len(parts) == 3:
            sizes.append(tuple(int(p) for p in parts))
        else:
            raise ValueError(f"尺寸格式不对：{item}（应为 N 或 MxNxK）")
    return sizes


def human(n):
    for unit in ("", "K", "M", "G", "T"):
        if abs(n) < 1000:
            return f"{n:.1f}{unit}" if unit else f"{int(n)}"
        n /= 1000.0
    return f"{n:.1f}P"


def setup(args):
    if not torch.cuda.is_available():
        sys.exit("GPU 不可用：检查驱动挂载与 --device，或 torch 是否带 MACA 后端")

    if args.tf32 == "on":
        torch.backends.cuda.matmul.allow_tf32 = True
    elif args.tf32 == "off":
        torch.backends.cuda.matmul.allow_tf32 = False

    dtype = {"fp32": torch.float32, "fp16": torch.float16, "bf16": torch.bfloat16}[args.dtype]

    print(f"torch      : {torch.__version__}")
    print(f"device     : {torch.cuda.get_device_name(0)}")
    print(f"dtype      : {args.dtype}   tf32={torch.backends.cuda.matmul.allow_tf32}")
    print(f"warmup/iter: {args.warmup} / {args.iters}")
    print()


def benchmark(m, n, k, dtype, args):
    """返回 (event_ms, wall_ms, tflops_event, tflops_wall)"""
    device = "cuda"
    a = torch.randn(m, k, device=device, dtype=dtype)
    b = torch.randn(k, n, device=device, dtype=dtype)
    flops = 2.0 * m * n * k

    for _ in range(args.warmup):
        torch.matmul(a, b)
    torch.cuda.synchronize()

    # 事件计时：只统计 GPU 侧真正执行的时间
    event_ms = float("nan")
    try:
        start = torch.cuda.Event(enable_timing=True)
        end = torch.cuda.Event(enable_timing=True)
        start.record()
        for _ in range(args.iters):
            torch.matmul(a, b)
        end.record()
        torch.cuda.synchronize()
        event_ms = start.elapsed_time(end) / args.iters
    except Exception as exc:  # 某些后端不支持 Event
        print(f"  [warn] Event 计时不可用：{exc}")

    # 墙钟：包含启动开销，最贴近实际调用者的体感
    t0 = time.perf_counter()
    for _ in range(args.iters):
        torch.matmul(a, b)
    torch.cuda.synchronize()
    wall_ms = (time.perf_counter() - t0) / args.iters * 1000.0

    tflops_event = flops / (event_ms * 1e-3) / 1e12 if event_ms == event_ms and event_ms > 0 else float("nan")
    tflops_wall = flops / (wall_ms * 1e-3) / 1e12 if wall_ms > 0 else float("nan")

    del a, b
    return event_ms, wall_ms, tflops_event, tflops_wall


def run_profile(m, n, k, dtype, args):
    """预热后做一次 profiler 采样，打印热点表，可选导出 trace"""
    from torch.profiler import profile, record_function, ProfilerActivity

    a = torch.randn(m, k, device="cuda", dtype=dtype)
    b = torch.randn(k, n, device="cuda", dtype=dtype)
    for _ in range(args.warmup):
        torch.matmul(a, b)
    torch.cuda.synchronize()

    activities = [ProfilerActivity.CPU]
    try:
        activities.append(ProfilerActivity.CUDA)
    except Exception:
        pass

    with profile(activities=activities, record_shapes=True, with_stack=False) as prof:
        with record_function(f"matmul_{m}x{n}x{k}"):
            torch.matmul(a, b)
        torch.cuda.synchronize()

    print(prof.key_averages().table(sort_by="cuda_time_total", row_limit=args.top))
    if args.trace:
        prof.export_chrome_trace(args.trace)
        print(f"trace 已导出：{args.trace}（拖进 chrome://tracing 看时间轴）")


def write_csv(path, rows):
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["M", "N", "K", "dtype", "event_ms", "wall_ms", "tflops_event", "tflops_wall"])
        w.writerows(rows)
    print(f"\nCSV 已写入：{path}")


def bar(value, vmax, width=28):
    if not (vmax > 0) or value != value:
        return ""
    filled = int(round(width * value / vmax))
    return "#" * max(filled, 0)


def main():
    p = argparse.ArgumentParser(
        description="MACA 矩阵乘基准（预热 + 墙钟 + profiler）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="示例：\n  python profiler_bench.py --scan\n  python profiler_bench.py -m 4096 -n 4096 -k 4096 --trace t.json",
    )
    p.add_argument("-m", type=int, default=1024, help="矩阵 A 的行数（默认 1024）")
    p.add_argument("-n", type=int, default=2048, help="矩阵 B 的列数（默认 2048）")
    p.add_argument("-k", type=int, default=512, help="公共维度（默认 512）")
    p.add_argument("--dtype", choices=["fp32", "fp16", "bf16"], default="fp32")
    p.add_argument("--warmup", type=int, default=10, help="预热次数（默认 10）")
    p.add_argument("--iters", type=int, default=50, help="计时迭代次数（默认 50）")
    p.add_argument("--tf32", choices=["on", "off", "default"], default="default",
                   help="是否允许 TF32；default 表示跟随环境变量")
    p.add_argument("--scan", nargs="?", const="auto", default=None,
                   help="扫描模式：不带值用预设尺寸，或给 1024,2048 / 1024x512x2048")
    p.add_argument("--profile", action="store_true", help="跑一次 profiler 热点表")
    p.add_argument("--trace", default=None, help="导出 Chrome tracing 的 json 路径")
    p.add_argument("--top", type=int, default=12, help="热点表行数（默认 12）")
    p.add_argument("--csv", default=None, help="把扫描结果写入 CSV")
    args = p.parse_args()

    setup(args)

    if args.scan:
        sizes = DEFAULT_SIZES if args.scan == "auto" else parse_sizes(args.scan)
        results = []
        print(f"{'M':>6} {'N':>6} {'K':>6} {'GFLOP':>8} {'event_ms':>10} {'wall_ms':>9} "
              f"{'TFLOPS(ev)':>11} {'TFLOPS(wall)':>12}")
        print("-" * 84)
        for (m, n, k) in sizes:
            try:
                ev, wall, te, tw = benchmark(m, n, k, {"fp32": torch.float32, "fp16": torch.float16,
                                                       "bf16": torch.bfloat16}[args.dtype], args)
            except RuntimeError as exc:
                print(f"{m:>6} {n:>6} {k:>6}  跳过：{str(exc).splitlines()[0][:40]}")
                continue
            gflop = 2.0 * m * n * k / 1e9
            print(f"{m:>6} {n:>6} {k:>6} {gflop:>8.1f} {ev:>10.4f} {wall:>9.4f} "
                  f"{te:>11.2f} {tw:>12.2f}")
            results.append([m, n, k, args.dtype, f"{ev:.4f}", f"{wall:.4f}", f"{te:.2f}", f"{tw:.2f}"])

        if results:
            vmax = max(float(r[7]) for r in results)
            print("\n算力对比（按墙钟）：")
            for r in results:
                v = float(r[7])
                print(f"  {r[0]:>5}x{r[1]:<5}x{r[2]:<5} {v:>7.2f} TFLOPS  {bar(v, vmax)}")
        if args.csv and results:
            write_csv(args.csv, results)
    else:
        dt = {"fp32": torch.float32, "fp16": torch.float16, "bf16": torch.bfloat16}[args.dtype]
        ev, wall, te, tw = benchmark(args.m, args.n, args.k, dt, args)
        print(f"形状        : {args.m} x {args.n} x {args.k}")
        print(f"计算量      : {2.0 * args.m * args.n * args.k / 1e9:.2f} GFLOP")
        print(f"event 计时  : {ev:.4f} ms  ->  {te:.2f} TFLOPS")
        print(f"墙钟计时    : {wall:.4f} ms  ->  {tw:.2f} TFLOPS")
        print(f"启动开销    : {wall - ev:.4f} ms（{(wall - ev) / wall * 100:.1f}%）\n")

    if args.profile or args.trace:
        dt = {"fp32": torch.float32, "fp16": torch.float16, "bf16": torch.bfloat16}[args.dtype]
        run_profile(args.m, args.n, args.k, dt, args)


if __name__ == "__main__":
    main()
```

> [!note] 关联笔记
> 精度对比的实验结果记录在 [[precision_compare]]。

### 4.5 进阶调优：AMP 与 torch.compile

矩阵乘法还能再快，靠的是两个上层手段，而不是改 kernel：

| 手段 | 原理 | 代码要点 | 代价 |
| --- | --- | --- | --- |
| **混合精度（AMP）** | 在现代 GPU 上用 float16 或 bfloat16 配合 Tensor Core 获得数倍性能加速；开启 AMP（Automatic Mixed Precision）让引擎在计算安全的前提下自动选择低精度格式 | `with torch.autocast(device_type="cuda", dtype=torch.bfloat16):` | 需关注数值稳定性；对比精度实验见 [[precision_compare]] |
| **编译加速（torch.compile）** | PyTorch 2.0+ 核心特性，将多个细碎算子融合（Operator Fusion）进单个 CUDA Kernel，显著减少内核启动开销与显存搬运（Memory Bandwidth） | `torch.compile(torch.matmul)` 预编译被频繁调用的操作 | 首次编译有开销，动态形状会触发重编译 |

```python
# 1) 混合精度：让引擎自动在安全前提下选低精度
with torch.autocast(device_type="cuda", dtype=torch.bfloat16):
    res = torch.matmul(A, B)
```

```python
# 2) 编译加速：预编译被频繁调用的操作
optimized_matmul = torch.compile(torch.matmul)
res = optimized_matmul(A, B)
```

> [!tip] 两者可以叠加，但要分开测
> AMP 改的是**数据类型**（同样的 kernel 跑更低的精度），`torch.compile` 改的是**调用图**（减少 kernel 数量）。叠加时加速比不是简单相乘，因为编译后的 kernel 可能已经吃掉了 AMP 的一部分收益。评估时建议四组对照：基线 / 仅 AMP / 仅 compile / 两者叠加。

---

## 附：概念速查

| 术语 | 一句话定义 |
| --- | --- |
| 并行计算平台 | 硬件 + 编程模型 + 工具链 + 运行时 + 加速库 + 分发部署的系统组合，壁垒在软件层 |
| 算力优先生态 | 以 CUDA / MXMACA 为代表，暴露底层 API，牺牲通用性换极致性能 |
| 通用优先生态 | 以 SYCL / OpenCL 为代表，跨厂商抽象，兼容性好但难达各硬件最优 |
| MXMACA | 沐曦的异构计算软件栈，覆盖语言、编译、加速库、驱动与工具链 |
| cu-bridge | 二进制级兼容层，通过符号替换与 API 拦截把 CUDA 调用转接到 MXMACA |
| mcTracer | 系统级时间线工具，回答"何时发生、谁在等谁"，用于粗粒度定位 |
| mcProfiler | 核函数级统计工具，给单个 kernel 的性能度量与优化方向 |
| cycle-trace | 指令级工具，逐 cycle 展开 GPU 指令执行细节 |
| mcBLAS | 基础线性代数库，标准 BLAS 1–3 接口 + `Lt`（可编程 GEMM）+ `Xt`（多卡） |
| mcDNN | 深度神经网络原语库，卷积/RNN/池化/归一化/激活的高度调优实现 |
| FlashAttention | 通过分块与重计算把 Attention 显存从 O(N²) 降到 O(N) 的算法级优化 |
| Dispatch Key | PyTorch Dispatcher 用来选择算子实现的路由键（后端 + dtype） |
| ATen | PyTorch 的 C++ 张量运算库，`torch.matmul` 最终在此降解为具体算子 |
| FSDP | 完全分片数据并行，把参数、梯度、优化器状态切分到多卡 |
| AMP | 自动混合精度，在安全前提下自动使用 FP16/BF16 提升吞吐 |

### 四层递进（全讲回顾）

| 层 | 这一讲对应的内容 | 核心问题 |
| --- | --- | --- |
| 生态 | 1.2 / 1.3 的两条路线 | 站哪一边，凭什么被接受 |
| 平台 | 2.1 全栈五层、2.2 产品矩阵 | 五层是否齐全、能否零成本迁移 |
| 工具 | 2.3–2.6 工具链与 cu-bridge | 出了问题能不能看见、能不能定位 |
| 算子与运行时 | 3.x 框架与算子库、4.x PyTorch 实操 | 同样的硬件，能跑出多少峰值 |
