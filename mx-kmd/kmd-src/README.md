# 沐曦 GPU KMD 源码研读路线

**先打开 `metaxgpu/metax_kms.c`，从第 151 行的 `metax_driver_open_kms()` 读到第 169 行的 `return 0`。** 带着这个问题读下去。应用打开沐曦的 `/dev/dri/renderD*` 时，为什么先打开 `/dev/mxcd` 会影响结果？ [打开第一个函数](../../metaxgpu/metax_kms.c#L151)

## 第一遍只读两个函数

1. **先看谁检查。** 在 `metax_driver_open_kms()` 里，第 155 行从 `ddev->dev_private` 取出这张卡的驱动对象。假设对象有效，设备也没有在 reset，就走到第 163 行的 `mxcd_get_process(current)`。`current` 是发起这次 open 的线程。若查询返回空指针或错误指针，第 166 行返回 `-EINVAL`。若得到有效对象，第 169 行返回 0。读到这里，下一问就是“谁为当前进程建立了这个对象？” [第 163 行的判断](../../metaxgpu/metax_kms.c#L163)
2. **再看谁创建。** 打开 `mxcd/mxcd_cdev.c` 第 41 行的 `mxcd_open()`。这是打开 `/dev/mxcd` 时执行的回调。跟到第 63 行的 `proc = mxcd_create_process()`，创建报错就把错误返回给应用，通过检查后返回 0。留意第 67 行存进文件的指针是 `mxcd_priv`。随后打开 render 节点时，驱动会用 `current` 重新查询进程对象。这就把同一进程的两次 open 连起来了。 [mxcd_open](../../mxcd/mxcd_cdev.c#L41) · [创建进程对象的调用点](../../mxcd/mxcd_cdev.c#L63)

在设备正常、节点权限足够的前提下，拿一个新的 Python 进程在纸上走两遍。直接开 render，且查询不到上下文，应用预期得到 `errno=22`。先成功打开 MXCD 并保持 fd，再在同一进程开 render，查询到上下文时这个驱动回调预期返回 0。能指出**哪一行改变了第二次查询的前提，哪一行决定返回值**，就可以去实体机跑这两组操作。 [对照实验](03-构建与调试1.md#一个小的-open-实验)

想确认 Linux 怎样找到这两个函数，再看回调表。字符设备的 `mxcd_fops.open` 指向 `mxcd_open`。render 节点的文件操作指向 Linux 的 `drm_open`，DRM 驱动表的 `.open` 指向 `metax_driver_open_kms`。继续跳转 `mxcd_create_process` 或 `mxcd_get_process` 时，当前仓库能看到接口声明，两者的函数体位于预编译目标 `metaxobj/out/metax_obj.o_binary`。 [MXCD 回调](../../mxcd/mxcd_cdev.c#L200) · [DRM 文件操作](../../metaxgpu/metax_driver.c#L1263) · [驱动回调](../../metaxgpu/metax_driver.c#L1284) · [进程接口](../../interface/metax/mxcd_priv.h#L296)

## 接下来读哪条主线

接下来跟三个问题。**一张卡怎么变成一个可用设备？一块内存怎么变成 GPU 可访问的地址？一次提交怎么变成应用可以等待的完成？** 第一问从 `metaxgpu/metax_driver.c` 第 1327 行的 `metax_init()` 开始。看到 `init_funcs[i].init()` 时回到同文件第 1303 行的表，沿 `metax_register_pci_driver` 追到 Linux 为匹配设备调用的 `metax_pci_probe()`。 [metax_init](../../metaxgpu/metax_driver.c#L1327) · [初始化表](../../metaxgpu/metax_driver.c#L1303) · [PCI 注册](../../metaxgpu/metax_pci.c#L211) · [metax_pci_probe](../../metaxgpu/metax_pci.c#L54)

这组笔记以仓库提交 `03217ff` 为基线。首轮默认读 **单 PCI function、单可用 die、native 模式、非 VF** 的普通路径，内核兼容分支先按本机已构建的 6.8 系列 DRM 展开。这样可以先掌握对象和调用关系，再比较实际卡型、VF、SGPU 或多 die 引入的差异。每个实验都先识别目标机器的配置。

带着现场问题查源码时，直接从表里的问题进入。

| 手头的问题 | 读哪一章 | 读完能拿出什么 |
| --- | --- | --- |
| 模块、PCI function、die 和进程是什么关系？ | [01 架构与启动](01-架构与启动.md) | 一张对象图，标出成功、回滚和卸载入口 |
| 一块显存如何供 CPU 和 GPU 使用？一次计算如何完成？ | [02 内存与提交流程](02-内存与提交流程.md) | 一个手算的 BO 和一个能校验结果的 MACA 样例 |
| 如何在 GPU 机证明走了这条路径？ | [03 构建与调试](03-构建与调试1.md) | 当前版本、实际 fd、用户阶段和内核事件组成的时间线 |
| 换成共享内存、sGPU、设备复位或另一个内核，会改变哪里？ | [04 设计推演与专题实战](04-设计推演与专题实战.md) | 分支选择条件、资源寿命、可验证的预期和定位方法 |

遇到缩写，先把它放回调用链。KMD 是内核态驱动，UMD 是应用一侧的用户态驱动。PCI BDF 标识一个 PCI function，die 是芯片中的裸片。DRM 是 Linux 的图形设备框架。GEM 提供可引用、可共享的内存对象。TTM 管理 BO（buffer object）的放置、资源和迁移。GPU VM 给 BO 建立设备侧虚拟地址映射。队列描述待执行的工作，doorbell 用于通知硬件，fence 表示可等待的工作进度。这些概念在第 2 章的同一个实例里相遇。

## 阅读顺序和验收

| 阶段 | 优先做什么 | 做到什么算通过 |
| --- | --- | --- |
| 现在，20 分钟 | 按[两个 open 函数的读法](#第一遍只读两个函数)读源码，写下两种打开顺序的预期结果 | 能指出 MXCD 上下文的创建点和检查点，解释直接开 render 时出现的 `EINVAL` |
| 第一次，1–2 小时 | 精读 `metax_init → metax_pci_probe → metax_driver_load_kms → metax_device_init`，反向读 remove | 能在纸上画出 `pci_dev → drm_device → master mdev → socket/die`，能解释模块已加载但 GPU 未就绪的几种情况 |
| 第二次，2–3 小时 | 做[实例 A](02-内存与提交流程.md#实例-a-从-sbp-读懂一个-vram-bo)，手算一个 BO 的 placement 和地址单位，再读构造与销毁 | 能区分 domain、TTM resource、GPU VA、CPU VA 和 mmap offset，能定位 `-ENOMEM` 或 `-ENOSPC` 出自哪层 |
| 第三次，半天 | 做[实例 B、C](02-内存与提交流程.md#实例-b-从应用的显存申请追到-gpu-va)，把一次申请、一次运行和一次同步放在同一时间线上 | 能通过 fd、BDF、BO、队列任务 ID 或 PASID 找到对应证据，能说清事件在哪个上下文发生、哪里是预编译实现边界 |
| 后续，每题半天起 | 按[专题入口](#专题入口)扩展，每次只改一个条件 | 能独立解释新分支的选择条件、资源所有权、异常回收和验证点 |

两台机器配合时，本地完成阅读、IDE 索引、符号归属和实例 A 的手推。在有沐曦 GPU 和 MACA SDK 的开发机做[第一次真卡验证](03-构建与调试1.md#双机流程与第一次真卡验证)，带回 BDF、驱动版本、应用返回值和 trace，逐条核对本地画出的调用链。

第一次在实体机改源码时，从 render open 的两个日志点开始。用原驱动和加入日志的模块各跑一遍相同操作，把源码差异、应用结果和带 PID/BDF 的内核行反馈给 Codex。 [实体机加日志与反馈模板](03-构建与调试1.md#实体机加日志并把结果带回-codex)

## 每条路径只记六件事

1. **入口**。从 Linux 回调、真实 fd 或一条日志找到第一行。
2. **身份**。当下用的是 BDF、die ID、MXCD GPU ID、进程、PASID、BO 还是队列 ID？找负责转换的字段或函数。
3. **所有权**。谁分配，谁持有引用和锁，谁最后释放？把失败出口和正常销毁放在一起看。
4. **分支条件**。记录编译宏、型号能力位、运行时模式和本次命中的值。
5. **完成条件**。返回 0 时具体完成了哪一步？如果有异步工作，谁发信号，谁等待？
6. **证据**。给每条关键箭头附上 C 函数名、接口声明、ELF 符号或一次实测 trace。相邻的 trace 需要共同 ID 才能关联。

把下面的记录格式复制到个人笔记。

```text
场景 / commit / kernel / KMD / UMD / BDF / die / 模式 =
入口与输入 =
对象与所有权 =
正常路径与完成条件 =
错误出口与清理 =
编译分支 / 运行时分支 =
证据与下一条要验证的箭头 =
```

## 专题入口

| 读完主线后想解决的问题 | 源码入口 | 用它验证什么 |
| --- | --- | --- |
| 同机换一种卡型或多 die 后行为不同 | [型号与 PCI ID](../../common/mx_devinfo.c#L29)、[die 分配](../../metaxgpu/metax_kms.c#L72)、[多 GPU](../../mxcd/mxcd_mgpu.c) | 从 BDF 追到 `card_info`、能力位和选中的 die |
| VF 与 native/SGPU 分支分别改变了什么 | [虚拟化接口](../../interface/metax/metax_vf.h)、[模型选择](../../metaxgpu/metax_model.c#L38)、[native](../../metaxgpu/metax_native.c)、[SGPU](../../metaxgpu/metax_sgpu.c) | 分别画出 PF/VF 授权状态和模型函数表，两者各有自己的选择条件 |
| CPU 访问、userptr、dma-buf、P2P 的生命周期 | [TTM](../../metaxgpu/metax_ttm.c#L776)、[dma-buf](../../metaxgpu/metax_dma_buf.c#L149)、[P2P](../../metaxgpu/metax_p2p.c#L42)、[peer memory](../../mxcd/mxcd_peer_mem.c) | 对每种来源画出引用、页面 pin、DMA 地址和回收顺序 |
| 应用已退出，设备仍 busy | [remove 等待](../../metaxgpu/metax_pci.c#L120)、[卸载等待](../../metaxgpu/metax_kms.c#L26)、[进程对象](../../interface/metax/mxcd_priv.h#L219) | 区分 `process_count`、device ref、GEM/TTM ref，找本次仍持有资源的对象 |
| 温度、ECC、链路告警如何到日志 | [监控](../../metaxgpu/metax_mon.c)、[RAS 公共层](../../common/mx_ras.c)、[PCI error handlers](../../metaxgpu/metax_pci.c#L1222) | 用已有日志关联 BDF、告警来源、回调和恢复阶段 |
| 系统休眠或空闲后首次使用失败 | [PM 回调](../../metaxgpu/metax_driver.c#L1249)、[设备 suspend](../../metaxgpu/metax_device.c#L871)、[平台与固件](../../metaxgpu/metax_platform.c)、[固件 PM](../../metaxgpu/metax_fw_pm.c) | 画出系统 suspend/resume 与 runtime PM 的两组入口，再用日志定位失败阶段 |

## 最后用一项工作检验掌握程度

选第 2 章的 `run` 样例，从应用的 `value=42` 逆向解释这次执行。在一页纸上写出目标 BDF 和节点、进程设备上下文、BO 的实际域和 GPU VA、提交与完成的观测、释放时仍可能持有引用的一方。每一步附一个源码锚点或一条本次 trace。对于预编译核心中的间隔，标明接口输入、输出以及真卡能观测到的两端。

再选第 4 章的一种变化，先写预测，再用源码或正常工作负载验证。例如，同一大小的申请在 sGPU 上还要通过哪项额度检查？设备正在 FLR 时是哪一行拒绝 render open？能独立回答这类变化，就可以把这套方法迁移到下一条业务路径。 [设计推演与专题实战](04-设计推演与专题实战.md)
