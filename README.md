# ImageUpscaleKit

ImageUpscaleKit 是面向 Windows 的便携图片超分工具。一个 GUI 和一套 CLI 可驱动五个引擎，处理单图或文件夹，并在同一张原图上比较多个结果。

## 选择引擎

| GUI / CLI 引擎 | 适合的素材 | 倍率与运行环境 |
| --- | --- | --- |
| `anime4kcpp` · Anime4KCPP / ACNet | 二次元插画、Galgame CG、线稿 | 固定 2× PNG。CPU、CUDA 或 OpenCL，模型随 CLI 提供 |
| `ncnn` · Real-ESRGAN NCNN | 动漫及通用照片的快速本地超分 | Vulkan。常用 `realesrgan-x4plus-anime`、`realesrgan-x4plus` 为 4×，`realesr-animevideov3` 有 2×/3×/4× 权重 |
| `realcugan` · Real-CUGAN | 动漫压缩图、线条清理、轻度至强降噪 | Vulkan。模型族决定可用的 2×/3×/4× 与降噪组合 |
| `magpie` · MagpieFX | 比较 Lanczos、FSR、Anime4K、ACNet 等 HLSL 效果 | 使用本机可交互桌面和 Magpie 原生窗口渲染。输出尺寸由缩放窗口及最后一段重采样共同决定 |
| `comfyui` · ComfyUI | SwinIR、HAT、APISR 模型超分，USDU 或 SUPIR 精修 | 对接独立的本地或远程 ComfyUI。倍率由预设、权重和映射参数决定 |

首次比较建议固定同一张原图与同一目标倍率，分别观察线条、色块、肤质及接缝。各引擎的完整命令和参数搭配见 [中文场景配方](examples/RECIPES.zh-CN.md)。

## 安装与配置

1. 在 Windows 安装 PowerShell 7。随当前便携包使用对应 GPU 驱动，两个 NCNN 后端需要 Vulkan。
2. 双击 `Setup.cmd` 安装四个本地后端，或在项目根目录选择一个后端安装。
3. 双击 `Run-GUI.cmd` 启动。终端入口为 `pwsh -NoProfile -STA -File .\GUI.ps1`。

```powershell
.\Setup.cmd -Engine all
.\Setup.cmd -Engine anime4kcpp
.\Setup.cmd -Engine realcugan
```

### 安装版本策略

`versions.json` 记录四个本地安装包的版本、下载地址和 SHA-256。默认 `fixed`，固定版本的下载包和本地 ZIP 都要通过清单校验。更新固定版本时同步更新 `version`、`url`、`archive` 和经过核对的 `sha256`。选择 `latest` 时，从 GitHub Releases 按 `asset_pattern` 找包。匹配固定包时复用清单摘要，其他包须有发布 API 提供的 SHA-256。匹配不唯一或摘要不符会终止该后端的安装。仅 Magpie 项默认允许预览版。

安装器在替换已有包时保留备份。Magpie 会保留原配置和额外 HLSL 文件。升级 Magpie 前关闭正在使用的便携实例。已持有固定版 ZIP 时，可运行 `pwsh -NoProfile -File .\Setup-RealCUGAN.ps1 -LocalArchive 'D:\下载\realcugan.zip'`。

### 共享配置和本机配置

| 文件 | 内容 |
| --- | --- |
| `config.json` | 默认引擎、通用参数及相对仓库的路径。当前默认是 Anime4KCPP、`acnet-legacy-gan`、`cuda`、设备 0；无 CUDA 时在界面选择 `auto`、`cpu` 或适用的处理器 |
| `config.local.json` | 本机 ComfyUI 实例、API 地址、安装目录、Python 或启动脚本，以及 `ui.output_dir`。Git 已忽略 |
| `config.local.example.json` | CUDA、XPU、局域网实例模板。按需复制为本机配置，再替换路径、端口和 `active_instance` |
| `magpie_modes.json` / `magpie_presets/` | Magpie 备用缩放方案与工具内置预设 |
| `workflows/` / `models/registry.json` | ComfyUI API 工作流、参数映射、预设，以及模型来源、目标路径、许可和摘要 |

ComfyUI 需独立安装。GUI 中切换到 `comfyui`，输入已运行实例的 API 地址并点「测试连接」，或通过本机安装目录识别入口后选择「启动本地」。共享配置以相对路径携带。GUI 保存时会将旧的本机输出目录迁移到 `config.local.json`，并提示共享配置中其余需要改为相对路径的字段。[ComfyUI 安装与 CUDA/XPU 适配](docs/ComfyUI-Setup-CUDA-XPU.md)

## GUI 与批量队列

1. 拖入图片或文件夹，或从顶部导入。队列可逐项查看待处理、完成、失败和取消状态。
2. 在右侧选择引擎、模型或预设。设置自动命名或输出目录，并按需选择失败处理策略。Anime4KCPP 另有已有文件策略 `error`、`overwrite`、`rename`，当前共享配置为 `rename`。
3. 点击「开始处理」逐项执行。状态区显示当前步骤和错误，完成的结果可在内嵌对比器切换。调整参数后可重新排队，继续在同一张图上比较结果。
4. 点击「预览离线命令」可复制当前参数与目标路径的 `-DryRun` 命令。预览以当前选中项为准，未选时取第一项。
5. 点击「监视预览」查看文件夹监视计划。用「导出队列清单」保存当前队列，用「导入队列清单」载入已保存的任务。

## CLI

下面的命令在项目根目录的 **PowerShell 7** 中执行。将路径换为实际存在的文件或只包含待处理静态图片的目录。目录输入处理第一层。

```powershell
.\Upscale.ps1 -Engine anime4kcpp -InputPath '.\input\插画 01.png' -Scale 2 -AcProcessor auto
.\Upscale.ps1 -Engine ncnn -InputPath '.\input' -OutputPath '.\output\动漫 4x' -Model realesrgan-x4plus-anime -Scale 4
.\Upscale.ps1 -Engine realcugan -InputPath '.\input\插画 01.png' -Model models-se -Scale 2 -NoiseLevel 0 -SyncGap 3
.\Upscale.ps1 -Engine magpie -InputPath '.\input\插画 01.png' -MagpiePreset 'Lanczos x2'
.\Upscale.ps1 -Engine comfyui -InputPath '.\input\插画 01.png' -ComfyPreset apisr_2x -ComfyEndpoint 'http://127.0.0.1:8188'
```

`-OutputPath` 省略时按引擎生成相邻的输出文件或目录。Anime4KCPP 的 `-AcBatchSize` 为 1–256，控制每个原生进程收到的图数。两个 Vulkan 后端可用 `-Tile`、`-Gpu`、`-Threads`、`-Format` 和 `-Tta`，NCNN 另支持 `-NoTta`。ComfyUI 的倍率、自定义节点参数和权重名称通过映射支持的 `-ComfyParamsJson` 键传入。使用本机配置中的实例时，可用 `-ComfyInstance` 选取实例。

- `-Preset <Name>` 加载命名预设，为未显式传入的引擎、倍率、模型和降噪参数提供默认值。
- `-AutoTile` 在运行前显示建议分块大小和预估峰值显存，支持 NCNN、Anime4KCPP、Real-CUGAN 和 ComfyUI。显存预算默认为 4 GB，可用 `-VramGB <GB>` 指定。目录输入按 1920×1080 估算。
- `Watch-Folder.ps1` 支持 `-MdOut <path>` 和 `-JsonOut <path>`，分别以 Markdown 和 JSON 保存文件夹监视摘要。
- GUI 工具按钮包括「VRAM 分块估算」、「日志分析」、「画质对比」、「任务清单」和「预设导出」。顶部工具栏的「打开日志」和「打开输出」分别在文件资源管理器中打开对应目录，「打开配置」选中 `config.json`（文件不存在时打开工具包根目录）。

### 预设管理

`-ExportJson <path>` 将自定义预设库导出为无 BOM 的 UTF-8 JSON，并按需创建目录。`-ImportJson <path>` 将该文件合并到当前预设库，更新同名预设并显示导入数量。

```powershell
.\Manage-Presets.ps1 -ExportJson '.\backup\presets.json'
.\Manage-Presets.ps1 -ImportJson '.\backup\presets.json'
```

### Magpie 模式与隔离

`mode` 优先从 `bin\magpie\config\config.json` 读取缩放方案，也可读取 `magpie_modes.json` 的备用方案。 `family` 对 `effects\**\*.hlsl` 按 `_US/_S/_M/_L/_VL/_UL` 等档位归类。 `effect` 直接选单个 HLSL。修改 Magpie 方案或增加 HLSL 后，在 GUI 刷新列表。

实际渲染时，桥接在 Windows 会话互斥锁内启动独立的便携副本，经 1:1 图片窗口和 `Alt+Shift+Q` / `Alt+Shift+S` 获取原生截图。原便携配置只读。桌面需保持解锁并避免切换前台窗口。截图按唯一窗口标题匹配并等待写入完成。下次实际启动时会保守回收带有效归属记录的陈旧任务目录，详见 [交接文档](HANDOFF.md#magpie-隔离和回收边界)。

## 离线预览与配置校验

```powershell
.\Upscale.ps1 -DryRun -Engine anime4kcpp -InputPath '.\examples\预览 样图.png' -AcProcessor auto
.\Upscale.ps1 -ConfigCheck
pwsh -NoProfile -File .\Validate-KitConfig.ps1 -Json -Strict
pwsh -NoProfile -File .\examples\Preview-KitDemo.ps1
```

- **`-ConfigCheck`** 检查 `config.json` 及配置引用的文件，显示校验结果、错误和警告，然后直接退出。通过时退出码为 `0`，失败时为 `1`。
- **`-DryRun`** 枚举现有输入，输出 JSON 计划。计划包括配置来源、目标文件、原生参数或 ComfyUI 工作流映射。可以在未安装引擎时使用，运行时才启动程序、建目录或请求服务。
- **`Validate-KitConfig.ps1`** 检查共享配置、可用的本机配置或模板、版本清单、Magpie 模式、ComfyUI 预设、工作流及映射。报告包含文件、字段、严重级别和问题代码。退出码 `0` 表示通过，`1` 表示有错误，`2` 表示严格模式下仅有警告。用 `pwsh -File` 可独立获取退出码。
- **`Validate-Config.ps1`** 和 **`Validate-KitConfig.ps1`** 均支持 `-MdOut <path>`，用于保存 Markdown 校验报告。
- **`examples/Preview-KitDemo.ps1`** 用仓库自带的样图展示全部引擎和多个预设。可用 `-InputPath` 指定图片或目录，用 `-OutputDirectory` 指定计划中的目标根目录，用 `-ShowJson` 打印完整配置报告和计划。

## 对比器、基准评测与模型管理

| 工具 | 入口与产物 |
| --- | --- |
| ImageComparator | GUI 内嵌对比器，或 `pwsh -NoProfile -STA -File .\ImageComparator.ps1`。支持并排、分割线、同步视图、100%/200%/400% 与局部 ROI，可导入 Benchmark 清单。脚本支持 `-MdOut <path>` 和 `-JsonOut <path>`，分别将对比摘要保存为 Markdown 和 JSON |
| Benchmark | `& .\Benchmark.ps1 -Scale 2 -Backends anime4kcpp,realcugan,ncnn`。输出 CSV、Markdown、对比清单和每次尝试的日志。Magpie 需显式传入 `-IncludeMagpie` |
| ModelManager | GUI 的「权重/模型管理」入口，或在 PowerShell 7 中 `. .\ModelManager.ps1` 后使用 `Get-IUKModelStatus` / `Install-IUKModel`。脚本支持 `-MdOut <path>`，用于保存模型状态报告。有固定 SHA-256 的模型校验通过后才安装，需手动下载的条目展示来源和许可 |

- `-CompareWith <path>` 指定同倍率上次评测的 `benchmark_results.csv`，在控制台显示改善和退化数量，并在输出目录保存 `benchmark_diff.md`。
- Benchmark 的 `-MdOut <path>` 将差异报告另存至指定路径。未指定 `-CompareWith` 时，保存本次评测的后端汇总表。缺少的父目录会自动创建，文件使用 UTF-8 无 BOM。 `-JsonOut <path>` 可将评测汇总和可选的基准差异导出为 UTF-8 无 BOM 的 JSON。

```powershell
pwsh -NoProfile -STA -File .\ImageComparator.ps1 -ManifestPath '.\temp\比较 2x\comparison_manifest.json' -MdOut '.\reports\comparison.md'
. .\ModelManager.ps1
Get-IUKModelStatus -ComfyInstallDir 'D:\AI\ComfyUI XPU'
```

运行日志通常位于 `logs/`，脚本日志采用 UTC 时间、级别和组件前缀，使用 UTF-8 无 BOM。Benchmark 的逐次日志位于评测目录的 `logs/`。结果与参考图尺寸不一致时，日志会记录两组尺寸和对齐方式。若出现非零退出码、缺失或不完整的图片，先查看报错标出的日志与输入路径。输出经临时路径核验后发布，按图保存已完成结果。

## 目录

```text
ImageUpscaleKit/
├─ Setup.cmd / Setup*.ps1 / versions.json    四个本地后端的安装入口与版本清单
├─ Run-GUI.cmd / GUI.ps1 / gui/               WinForms、批量队列和引擎面板
├─ Upscale.cmd / Upscale.ps1                  统一 CLI、NCNN 分支和离线计划
├─ Anime4KCPP.ps1 / RealCUGAN.ps1              独立本地 CLI 适配
├─ MagpieBridge.ps1 / MagpieHelpers.ps1       MagpieFX 方案解析和截图隔离
├─ ImageHost.ps1 / magpie_presets/            1:1 图片宿主和内置效果链
├─ ComfyUI.ps1 / ComfyUI-Manager.ps1           API 适配和实例管理
├─ ImageComparator.ps1 / Benchmark.ps1       对比器和评测入口
├─ ModelManager.ps1 / Validate-KitConfig.ps1  模型管理和离线校验
├─ ConfigHelpers.ps1 / config*.json           共享路径、日志及配置
├─ src/ / workflows/ / models/                控件与指标、工作流、模型登记
├─ bin/ / input/ / output/ / logs/ / temp/    后端、素材、结果与运行文件
└─ docs/ / examples/ / HANDOFF.md             进阶指南、场景配方和开发交接
```

[三分钟速查](QUICKSTART.txt) · [场景配方](examples/RECIPES.zh-CN.md) · [Benchmark 指南](docs/Benchmark-Guide.md) · [SwinIR、HAT 和 Real-CUGAN 指南](docs/SwinIR-HAT-RealCUGAN-Guide.md) · [USDU 与 SUPIR 指南](docs/USDU-SUPIR-Guide.md) · [v5 更新日志](CHANGELOG-v5.md)

## Markdown 报告

- `.\ImageComparator.ps1 ... -CsvOut <path>` 将图片对比指标导出为 UTF-8 无 BOM CSV。
- `.\ModelManager.ps1 -CsvOut <path>` 将模型状态导出为 UTF-8 无 BOM CSV。 也可用 `-JsonOut <path>` 导出 UTF-8 无 BOM JSON（无需 `-Json`）。
- `.\Plan-Upscale.ps1 -Path <image> -MdOut <path>` 保存批量放大计划和逐图建议。也可用 `-CsvOut <path>` 导出 UTF-8 CSV，或用 `-JsonOut <path>` 导出 UTF-8 JSON（无需 `-Json`）。
- `.\Evaluate-Quality.ps1 -ReferenceDir <dir> -UpscaledDir <dir> -MdOut <path>` 保存质量评估报告。 可用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON（无需 `-Json`）。
- `.\Run-JobManifest.ps1 -ManifestPath <file> -MdOut <path>` 保存任务统计和错误信息。可用 `-CsvOut <path>` 导出逐任务 CSV，或用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON（无需 `-Json`）。
- `.\Analyze-RunLogs.ps1 -Path <file> -CsvOut <path>` 将运行日志导出为 UTF-8 无 BOM CSV。 可用 `-MdOut <path>` 保存 Markdown 摘要，或用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON 摘要（无需指定 `-Json`）。
- `.\Validate-KitConfig.ps1 -CsvOut <path>` 将配置检查发现的问题导出为 UTF-8 无 BOM CSV。可用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON 报告（无需指定 `-Json`）。
- `.\Validate-Config.ps1 -CsvOut <path>` 将配置验证的错误和警告导出为 UTF-8 无 BOM CSV。可用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON 报告（无需指定 `-Json`）。
- `.\Manage-Presets.ps1 -Action list -MdOut <path>` 保存预设列表。可用 `-Action show -Name <name>` 保存单个预设的详情。使用 `-Action list -CsvOut <path>` 可导出 UTF-8 CSV。两种操作均可用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON（无需 `-Json`）。
- `.\Manage-Presets.ps1 -Action diff -Name <A> -CompareTo <B> -MdOut <path>` 并排比较两个预设的配置并保存报告，也可用 `-CsvOut <path>` 将比较结果导出为 UTF-8 CSV，或用 `-JsonOut <path>` 保存 UTF-8 无 BOM JSON（无需 `-Json`）。

`-MdOut` 可与 `-Json` 一起使用。脚本会创建缺少的父目录，并以 UTF-8 无 BOM 写入报告。
