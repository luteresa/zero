# 沐曦 C600-U 矩阵乘精度对比（4096³）

测试环境：`MetaX C600-U` / torch `2.4.0+metax3.9.0.8` / MACA 驱动 `3.9.1.33` / 镜像 `maca-dev:local`
测试条件：M=N=K=4096（137.44 GFLOP），预热 10 次，计时 100 次取平均，空载

## 结果

| 精度路径 | 实际执行的 kernel | 单次耗时 | 算力 | 相对 TF32 | 数值误差（vs float64） |
|---|---|---:|---:|---:|---:|
| **FP16** | `mcblas__Mck_hgemm_nn_256x256x128_8m1n8k_512t` | 0.827 ms | **166.3 TFLOPS** | 2.09× | 3.6e-4 |
| **BF16** | `mcblas__Mck_bf16gemm_nn_256x256x128_8m1n8k_512t` | 0.828 ms | **166.0 TFLOPS** | 2.09× | 2.9e-3 |
| **TF32**（fp32 + allow_tf32） | `mcblas__Mck_tf32gemm_nn_256x256x64_4m1n4k_512t` | 1.728 ms | **79.5 TFLOPS** | 1.00× | 2.9e-4 |
| **FP32**（TF32 关闭） | `gemm_batched_kernel<float, 16, 16, 32, 32, 8, 3>` | 54.662 ms | **2.5 TFLOPS** | 0.03× | 4.1e-7 |

## 三个关键结论

1. **FP16 / BF16 是 TF32 的 2.09 倍**，正好符合 Tensor Core 的位宽比例（16 bit vs 19 bit）。
2. **关掉 TF32 后算力掉 32 倍**，原因不是精度变高了，而是 mcBLAS 没有为这个形状提供优化过的 SGEMM，退回到通用 `gemm_batched_kernel`（16×16 分块），Tensor Core 完全没被用上。
3. **数值误差由输入位宽决定，不由累加精度决定**：fp16 输入 + fp32 累加的误差与纯 fp16 相同（3.595e-4），说明误差来自输入截断；bf16 的误差约为 fp16 的 8 倍，与其 8 位尾数相符。

## 选型建议

| 场景 | 建议 |
|---|---|
| 训练 / 推理默认路径 | **BF16**：与 FP16 同速，动态范围等同 FP32，不需要 loss scaling |
| 追求极限吞吐 | **FP16**：与 BF16 同速，精度略好（尾数 10 vs 8 位） |
| 需要 FP32 级精度 | **不要关 TF32**，改用 BF16/FP16 输入 + FP32 累加；关掉 TF32 得 32 倍性能代价，仅换回 3 个数量级的误差 |
| 必须逐位复现（科学计算、对账） | FP32 + TF32 off，但要接受 2.5 TFLOPS 的现实，或改走 CPU / 双精度路径 |

## 复现命令

```bash
cd ~/leonyu/torch-profiler
D="docker run --rm --user 1000:1000 --group-add 992 --device /dev/mxcd --device /dev/dri \
   -v /opt/mxdriver:/opt/mxdriver:ro -v /home/xilect/leonyu:/work -w /work/torch-profiler \
   -e HOME=/tmp --entrypoint /opt/conda/bin/python maca-dev:local"

$D profiler_bench.py -m 4096 -n 4096 -k 4096 --dtype fp16             --iters 100
$D profiler_bench.py -m 4096 -n 4096 -k 4096 --dtype bf16             --iters 100
$D profiler_bench.py -m 4096 -n 4096 -k 4096 --dtype fp32 --tf32 on   --iters 100
$D profiler_bench.py -m 4096 -n 4096 -k 4096 --dtype fp32 --tf32 off  --iters 100
```
