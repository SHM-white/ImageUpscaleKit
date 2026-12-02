# 图片超分场景配方

在项目根目录的 PowerShell 7 中复制命令。先把自己的图片放到示例输入位置，或将路径改为现有图片。每个方案写到不同的输出，方便对比。下面各节的处理命令会实际运行所选引擎，需要时先加 `-DryRun`。

## 0. 先看离线计划

由你自己决定何时运行以下命令。脚本默认使用仓库中的 16×16 预览样图，供路径和参数演示。

```powershell
pwsh -NoProfile -File .\examples\Preview-KitDemo.ps1
.\examples\Preview-KitDemo.ps1 -InputPath '.\input\插画 01.png' -OutputDirectory '.\output\离线 计划' -ShowJson
```

它调用 `Validate-KitConfig.ps1 -Json` 和 `Upscale.ps1 -DryRun`，只读取本地配置和输入路径。`-OutputDirectory` 用于拼出计划中的目标，`-ShowJson` 打印完整配置报告和各计划。即使机器未安装模型或断网，仍可查看本机程序路径、预设、参数映射和预计输出。ComfyUI 在计划中使用示例地址 `http://127.0.0.1:8188`。

## 1. 二次元插画和 Galgame CG，快速 2×

```powershell
.\Upscale.ps1 -Engine anime4kcpp -InputPath '.\input\插画 01.png' -OutputPath '.\output\CG_GAN.png' -Model acnet-legacy-gan -Scale 2 -AcProcessor auto -ExistingOutput rename
.\Upscale.ps1 -Engine anime4kcpp -InputPath '.\input\插画 01.png' -OutputPath '.\output\CG_HDN0.png' -Model acnet-legacy-hdn0 -Scale 2 -AcProcessor auto -ExistingOutput rename
```

先看 GAN 对发丝、睫毛和线条交叉处的处理，再比较 HDN0 对压缩色块和渐变的平滑程度。输入干净时从 GAN 开始。目录中图片多时可用 `-AcBatchSize 8` 或 `16`；每批一次调用，仍使用一个原生图片工作线程。

## 2. Real-CUGAN 降噪与倍率权衡

```powershell
.\Upscale.ps1 -Engine realcugan -InputPath '.\input\压缩图 01.png' -OutputPath '.\output\CUGAN_2x_无降噪.png' -Model models-se -Scale 2 -NoiseLevel -1 -SyncGap 3
.\Upscale.ps1 -Engine realcugan -InputPath '.\input\压缩图 01.png' -OutputPath '.\output\CUGAN_2x_轻处理.png' -Model models-se -Scale 2 -NoiseLevel 0 -SyncGap 3
.\Upscale.ps1 -Engine realcugan -InputPath '.\input\压缩图 01.png' -OutputPath '.\output\CUGAN_3x_降噪.png' -Model models-se -Scale 3 -NoiseLevel 3 -SyncGap 3
.\Upscale.ps1 -Engine realcugan -InputPath '.\input\压缩图 01.png' -OutputPath '.\output\CUGAN_4x_小分块.png' -Model models-se -Scale 4 -NoiseLevel 3 -Tile 128 -SyncGap 1
```

| 模型族 | 倍率和降噪等级 |
| --- | --- |
| `models-se` | 2× 可用 `-1/0/1/2/3`。3×、4× 可用 `-1/0/3` |
| `models-pro` | 2×、3× 可用 `-1/0/3` |
| `models-nose` | 仅 2×，使用 `-1` |

`-NoiseLevel -1` 保留更多原图纹理，先用 `0` 对照，明显块状伪影再试 `3`。倍率增大时留意文字笔画和纹理是否变形。`-SyncGap` 是分块同步选项，范围 0–3，默认 3。比较接缝时固定图、模型、倍率、降噪和 `-Tile`，只把 SyncGap 从 3 改到 1，记录耗时和接缝变化。`-Tile 0` 由后端自动选择，显存不足时可试 `128` 或 `64`。

## 3. Real-ESRGAN NCNN，动漫、照片和 2× 对照

```powershell
.\Upscale.ps1 -Engine ncnn -InputPath '.\input\插画 01.png' -OutputPath '.\output\ESRGAN_动漫4x.png' -Model realesrgan-x4plus-anime -Scale 4 -Tile 0
.\Upscale.ps1 -Engine ncnn -InputPath '.\input\照片 01.jpg' -OutputPath '.\output\ESRGAN_通用4x.png' -Model realesrgan-x4plus -Scale 4 -Tile 128
.\Upscale.ps1 -Engine ncnn -InputPath '.\input\插画 01.png' -OutputPath '.\output\ESRGAN_动漫2x.png' -Model realesr-animevideov3 -Scale 2 -NoTta
```

使用 `models/` 中真正存在的 `.param` 与 `.bin` 权重对。`realesr-animevideov3` 按倍率查找带 `-x2`、`-x3` 或 `-x4` 后缀的文件。比较 TTA 时维持相同权重、输入和分块，分别跑 `-NoTta` 和 `-Tta`，检查边缘是否改善及实际耗时。

## 4. MagpieFX，把实时着色器用于本地图片

```powershell
.\Upscale.ps1 -Engine magpie -InputPath '.\input\插画 01.png' -OutputPath '.\output\Magpie_Lanczos.png' -MagpiePreset 'Lanczos x2'
.\Upscale.ps1 -Engine magpie -InputPath '.\input\插画 01.png' -OutputPath '.\output\Magpie_Mode.png' -MagpieSelectionType mode -MagpieMode 'Anime4K'
.\Upscale.ps1 -Engine magpie -InputPath '.\input\插画 01.png' -OutputPath '.\output\Magpie_Family.png' -MagpieSelectionType family -MagpieFamily 'ACNet' -Scale 2
.\Upscale.ps1 -Engine magpie -InputPath '.\input\插画 01.png' -OutputPath '.\output\Magpie_Effect.png' -MagpieSelectionType effect -MagpieEffect 'Anime4K\Anime4K_Upscale_Denoise_L' -Scale 2
```

`mode` 适合复用完整效果链，优先读取本机 Magpie 原方案。`family` 可追加 `-MagpieTier` 比较同一族的档位。`effect` 接受从 GUI 效果列表复制的不带 `.hlsl` 的名称。安装包和本机方案可能不同，找不到示例条目时用 GUI 中实际列出的名称。

Magpie 安装完成后渲染可离线进行，需要可交互 Windows 桌面。桥接复制资源到独立便携目录，原配置只读，Windows 会话锁串行化快捷键。运行前关闭同会话中的另一个 Magpie，保持桌面解锁。最终截图还受窗口尺寸和重采样影响，比较前先看结果的实际分辨率。

## 5. ComfyUI 的模型超分与分块精修

ComfyUI 预设 ID 是 `workflows/presets/` 中文件的基本名称。下面用本机 API。多实例环境可去掉 `-ComfyEndpoint`，改用配置中实际存在的 `-ComfyInstance`。

```powershell
$img = '.\input\插画 01.png'
$api = 'http://127.0.0.1:8188'
.\Upscale.ps1 -Engine comfyui -InputPath $img -ComfyEndpoint $api -ComfyPreset swinir_classical_x2 -OutputPath '.\output\SwinIR_2x.png'
.\Upscale.ps1 -Engine comfyui -InputPath $img -ComfyEndpoint $api -ComfyPreset hat_real_x4 -OutputPath '.\output\HAT_4x.png'
.\Upscale.ps1 -Engine comfyui -InputPath $img -ComfyEndpoint $api -ComfyPreset apisr_2x -OutputPath '.\output\APISR_2x.png'
.\Upscale.ps1 -Engine comfyui -InputPath $img -ComfyEndpoint $api -ComfyPreset usdu_anime_2x -ComfyParamsJson '{"denoise":0.18,"tile_width":384,"tile_height":384}' -OutputPath '.\output\USDU_2x.png'
.\Upscale.ps1 -Engine comfyui -InputPath $img -ComfyEndpoint $api -ComfyPreset supir_lowvram_12gb -ComfyParamsJson '{"steps":24,"scale_by":2}' -OutputPath '.\output\SUPIR_2x.png'
```

| 显存和用途 | 可尝试的预设与对照 |
| --- | --- |
| 显存紧张或先筛查，约 4–8 GB | 从小图与 `swinir_classical_x2` 或 `apisr_2x` 起步。需要 4× 时单独试 `swinir_real_x4`、`hat_sr_x4`、`hat_real_x4` 或 `apisr_4x` |
| 需要分块精修，约 8–12 GB | USDU 先选 `usdu_anime_2x` 或 `usdu_fidelity`，用小图、较小的 `tile_width`、`tile_height` 和较低的 `denoise` 开始。需要更多细节时对照 `usdu_detail` |
| 约 12 GB 或更多，照片修复 | 比较 `supir_lowvram_12gb` / `supir_fidelity_12gb`。先保留预设的分块 VAE 和采样器；显存仍不足时缩小输入，再按映射调整 `encoder_tile_size`、`decoder_tile_size` 或 `sampler_tile_size` |

显存档位是选方案的起点，实际用量受图片尺寸、底模、设备和节点版本影响。SwinIR、HAT、APISR 的 `upscale_model` 用服务列出的实际文件名。USDU、SUPIR 的节点和权重各自安装，SUPIR 还需核查权重许可和 XPU 兼容性。用 `-DryRun` 查看 `appliedParameters`，确认修改的参数确实出现在对应 `.map.json`。从 ComfyUI 导出的自定义 API 格式 JSON 可用 `-ComfyWorkflow` 和 `-ComfyWorkflowMap` 指定。

[本地 ComfyUI 与 CUDA/XPU](../docs/ComfyUI-Setup-CUDA-XPU.md) · [USDU 与 SUPIR](../docs/USDU-SUPIR-Guide.md)

## 6. 批量队列、画质对比和 Benchmark

```powershell
.\Upscale.ps1 -Engine anime4kcpp -InputPath '.\input' -OutputPath '.\output\批量 2x' -AcProcessor auto -AcBatchSize 8 -ExistingOutput rename

# 在同一个 PowerShell 7 会话中传递数组参数
& .\Benchmark.ps1 -Scale 2 -Backends anime4kcpp,realcugan,ncnn -OutputDir '.\temp\对比 2x'
pwsh -NoProfile -STA -File .\ImageComparator.ps1 -ManifestPath '.\temp\对比 2x\comparison_manifest.json'
```

GUI 可把不同目录的图加入同一队列。先以 2× 跑一轮，再改模型并重新排队。比较线稿用分割线和 200%/400%，比较人物用 ROI 放大发丝和眼睛。独立对比器也可启动后用按钮选原图和添加结果。

Benchmark 会生成合成测试集或读取 `-TestSetDir` 中已有清单。查看 CSV 中的 `Status`、`ExactSizeMatch` 和 `AlignmentPolicy`，尺寸不一致时可从该样本的 `LogFile` 查看参考尺寸和实际输出尺寸，再用对比器选相同样本。Magpie 默认跳过，加 `-IncludeMagpie` 后需要桌面从头到尾保持可交互。ComfyUI 可以在 `-Backends` 中加入 `comfyui_swinir`、`comfyui_hat`（4×）、`comfyui_apisr`、`comfyui_usdu` 和 `comfyui_supir`。生成式精修要结合脸部、文字和纹理对照理解 PSNR/SSIM。[Benchmark 指南](../docs/Benchmark-Guide.md)
