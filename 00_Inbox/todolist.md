20261218 W51:
1.学习沐曦大学课程：前课程进度24/24；
2.深圳优必选出差：
（1）实机调试：优必选实机ORIN，网线接X86，基础通信功能OK；
（2）跟优必选BSP负责人沟通学习机器人BSP部分，包括启动，安全，通用外设等；

20261211 W50:
1.学习沐曦大学课程：前课程进度20/24；
2.X500项目：
调试PCIe建链失败问题，详细梳理PCIe开机时序要求；
https://xixuanchuangzhi.feishu.cn/wiki/JnMewRLhMiUu8vkP7oectJQ4nbh
目前最佳方案还是采取X86 BIOS重启方案；

下一步优化方向：压测BIOS重启方案稳定满足需求后，优化X86/ORIN开机时间；

下周计划：
1.PCIe


20261204:
1.学习沐曦大学课程：完成在沐曦实验室环境下，小模型的部署和推理实操，目前课程进度12/24；
2.X500项目：
(1)X86网卡满足优必选需求调研；
(2)支持C600-u功耗性能测试，dpm配置；
(3)X86/ORIN PCIe建链失败问题分析排查；
参考连接：https://xixuanchuangzhi.feishu.cn/wiki/PlYRwbddgi5Mtzkvl94cLTLznog
结论：
a.软件改造适配方案，皆失败；
b.参考友商成熟做法（类似应用场景，踩过坑后方案），通过独立MCU管控SOC(EP)和X86(RC)启动时序，以保证PCIe稳定建链；

方案b和振华提出来的，在orin增加ready信号线，引入X86电源管控模块方案，本质上都是管控SOC/X86启动时序。因此我认为，orin增加ready信号线方案，可行。

3.参加培训：cache缓存一致性等；


功耗挡位配置方法： # 1 电源模式：2 档开关，High 会抬高电压；设置为1 mx-smi --set-power-mode 1 -i 0 mx-smi --show-power-mode -i 0 # 回读 # 2 持久模式：0/1 开关，空闲要不要掉级；设置为1 mx-smi --set-persistence-mode 1 -i 0 mx-smi --show-persistence-mode -i 0 # 3 DPM 配置上限：按 IP 封顶，只设置XCORE mx-smi --set-dpm-max xcore,13 -i 0 mx-smi --show-dpm-max -i 0 mx-smi --show-dpm cur -i 0 # 4 功耗墙：配置功耗上限，步长1W，范围60~250W mx-smi misc --set-board-power-limit 200 -i 0 mx-smi misc --show-board-power-limit -i 0 step1/2/3设置一次，step4设置不同功耗跑测试实例

20261127：
1.学习沐曦大学课程，熟悉沐曦GPU工具mx-smi,mxvs常用用法, 运行验证小模型推理等，目前进度10/24；
2.在N300卡实体机，编译跑通kmd驱动代码：加调试信息，重新编译替换ko测试，对照阅读kmd源码；
3.其他外部培训：EDA工具，IP核介绍等；



set
USB, PCIe, LPDDR
![[IMG-20261118111528075.jpg]]


![[IMG-20261118112637198.png]]

Hi 云波，你联系李家松，借他的平台运行Intel Core Ultra 125H CPU + x86主板平台，运行高带宽图形测试，Intel的CPU里有Arc集成显卡
[https://blog.csdn.net/inteldevzone/article/details/130241925](https://blog.csdn.net/inteldevzone/article/details/130241925)

  
[https://www.toutiao.com/article/7520105161188999706/?wid=1794902811739](https://www.toutiao.com/article/7520105161188999706/?wid=1794902811739)
  

Ubuntu系统下使用Unigine Heaven Benchmark加压GPU测试

  尽量不要修改BIOS的配置，免得把环境弄出问题
家松的平台主要用来做AI模型开发

这个任务不急，这周慢慢做
以学习视频和看KMD代码为主

C600 12月 5~10台
N300 5月，x86，单芯片，量产200台

X1000，
ARM a700,
GPU 
ISP/VPU 芯原
27年底流片；
FPGA 验证


