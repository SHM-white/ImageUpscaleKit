# 超分测试集与性能/画质评测指南

---

## 一、标准测试集（`tests/benchmark/Generate-TestSet.ps1`）

为了确保测试集可再分发、可复现，脚本自动合成 6 类标准测试图（512×512 高清参考图 `hr/` 及对应的 2×/4× 退化输入 `lr_x2/`、`lr_x4/`）：

| 编号 | 类别 | 主要检查内容 | 退化方式 |
|---|---|---|---|
| `01_anime_character` | 动漫人物 | 五官、眼睛高光、发丝、五指手部与服装边界一致性 | Bicubic 下采样 |
| `02_illustration_lineart` | 插画/线稿 | 曲线连续性、交叉排线、锯齿与色块溢色 | Bicubic 下采样 |
| `03_realistic_portrait` | 真实人像 | 皮肤光照过渡、微纹理、眉眼真实性 | Bicubic 下采样 |
| `04_nature_landscape` | 自然风景 | 树叶高频纹理、砖墙窗格几何、天空渐变 | Bicubic 下采样 |
| `05_text_screenshot` | 文字/截图 | 中英混排文字笔画清晰度、1px UI 边框 | Bicubic 下采样 |
| `06_blur_compressed` | 模糊和压缩图 | JPEG Q35 块状伪影去除、振铃消除与锐度恢复 | 模糊 + JPEG Q35 重压缩 |

> 支持把自己的公开/个人参考原图放入 `hr/` 后再次运行 `Generate-TestSet.ps1`，会自动生成对应低分辨率测试对。

---

## 二、运行基准评测（`Benchmark.ps1`）

```powershell
# 运行 2x 全量评测（自动跳过未安装或离线的后端并记录原因）
pwsh -NoProfile -File .\Benchmark.ps1 -Scale 2

# 指定部分后端运行
& .\Benchmark.ps1 -Scale 2 -Backends anime4kcpp,realcugan,ncnn -OutputDir '.\temp\对比 2x'

# 在对比器中一键加载生成的多算法对比清单
pwsh -NoProfile -STA -File .\ImageComparator.ps1 -ManifestPath '.\temp\对比 2x\comparison_manifest.json'
```

评测目录包含 `benchmark_results.csv`、`benchmark_report.md`、对比清单和逐次日志。未安装、离线或不支持所选倍率的后端会记录跳过原因。默认 2× 的 NCNN 评测会将内置 4× 模型切换为 `realesr-animevideov3`，HAT 内置预设需用 4×。Magpie 需显式传 `-IncludeMagpie` 并保持桌面解锁。各类命令见 [中文场景配方](../examples/RECIPES.zh-CN.md#6-批量队列画质对比和-benchmark)。

---

## 三、指标口径与公平性说明

1. **统一色彩空间与尺寸对齐（`src/ImageMetrics.cs`）**
   - 所有 PSNR_Y 与 Wang et al. (2004) 11×11 高斯窗 SSIM_Y 均在 **sRGB BT.601 Y 分量**上计算。
   - 输出与参考图尺寸不一致时，指标计算前用 `HighQualityBicubic` 将输出对齐至参考图。CSV 将 `ExactSizeMatch` 标为 `False`，将 `AlignmentPolicy` 标为 `bicubic_aligned_to_hr`。逐次日志记录参考图和输出的实际尺寸。
   - MSE 为零的通道返回正无穷 PSNR，CSV 和 Markdown 沿用 99.99 dB 的导出约定。Y 通道完全相同时 SSIM 为 1。
2. **冷启动与连续推理耗时分离**：
   - 每个可用后端先执行第 1 张图像作为 **`ColdStartMs`**。失败时记录 `ColdStartError` 和 `ColdStartLog`，仍可继续评测。随后从第 1 张开始记录逐图耗时，**`WarmAvgMs`** 只汇总成功样本。本地 CLI 每张仍启动独立进程，ComfyUI 服务可能已加载权重。耗时包含入口和暂存开销。
3. **生成式超分（USDU / SUPIR）评价提示**：
   - PSNR / SSIM 仅衡量像素级保真度；对于具备重绘生成能力的 Ultimate SD Upscale 与 SUPIR，必须结合对比器的 **局部放大（ROI）**、**滑块对比** 与人工五官/纹理一致性检查，不能仅凭 PSNR/SSIM 数值高低评判画质优劣。
