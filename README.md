# Image Upscale Kit

Windows 便携图片超分工具，支持四个本地后端和 ComfyUI：

- **Anime4KCPP / ACNet**：直接读取图片并输出 2× PNG，支持单图、批处理、CPU / CUDA / OpenCL。
- **NCNN / Real-ESRGAN**：`.param + .bin` 模型。
- **MagpieFX**：直接调用官方 Magpie v0.13.0-preview02（预览版），通过 `Alt+Shift+S` 保存原生超分截图，动态扫描全部 HLSL，并且**优先直接兼容 Magpie 自己的 `config.json`**。
- **Real-CUGAN / NCNN Vulkan**：支持多种降噪档位和 2×、3×、4× 模型。
- **ComfyUI**：通过单独配置的服务执行工作流。

## Magpie 快捷键截图流程（2026-10-15）

仅升级 Magpie：`Setup.cmd -Engine magpie`，或 `pwsh -NoProfile -File .\Setup-Magpie.ps1`。安装器固定下载官方 v0.13.0-preview02 并校验 SHA-256，原安装完整备份到 `bin\magpie-backup-*`，保留配置和额外的自定义 effect/include 文件。官方同名文件使用新版，本地修改可从备份取回。升级前关闭正在运行的便携 Magpie。

GUI 选择 `magpie` 后，单图和文件夹批量处理均使用以下流程：

1. 以 1:1 图片窗口交给 Magpie，`Alt+Shift+Q` 启动窗口化缩放。
2. 等待渲染，通过 `Alt+Shift+S` 保存最后一个 effect 的输出；无需移动鼠标或校准工具栏位置。
3. 根据本张图片的唯一窗口标题匹配截图，等待 PNG 写完且可读取后保存到输出路径。
4. 关闭缩放并处理下一张。每次运行从独立的便携目录启动，进程退出后清理该目录。

尺寸限制：原生快捷键截取的是 Magpie 最终渲染结果，包含其为适配缩放窗口追加的重采样。因此选择名称含 `2x` / `4x` 的 effect 或预设不保证输出文件恰好为对应倍数；窗口大小和显示环境仍会影响最终尺寸。需要固定 2× 文件输出时可使用 Anime4KCPP 后端。

运行时适配 0.13 的 profile 级截图目录和文件名模板，并移除临时配置中会覆盖它们的旧 overlay 字段。截图、配置和日志位于同一个 `temp\magpie-job-*` 目录内，失败时终端会显示可读取的日志末尾。强制结束 PowerShell 后，如果有残留的 Magpie 或 ImageHost 进程，结束对应进程后可手动删除该任务目录。

版本依据：[官方预览版发布页](https://github.com/Blinue/Magpie/releases/tag/v0.13.0-preview02)、[快捷键更新说明](https://github.com/Blinue/Magpie/releases/tag/v0.13.0-preview01)。

基础回归：`pwsh -NoProfile -File .\tests\Smoke-Magpie.ps1`。
真实窗口/GPU 测试：追加 `-Integration`（会短暂显示图片与缩放窗口，请保持桌面解锁且避免操作测试窗口）。


## ACNet 2×（新增，当前默认）

双击 `Run-GUI.cmd`，引擎选择 `anime4kcpp`。`config.json` 默认使用模型 `acnet-legacy-gan`、处理器 `cuda` 和设备 `0`。模型下拉框从已安装 CLI 扫描全部内置模型，包括 ACNet、ARNet、ArtCNN、FSRCNNX，刷新时保留当前选择。

- `acnet-legacy-gan`：细节增强，先用它比较线条表现。
- `acnet-legacy-hdn0`：中等降噪；HDN1～3 降噪逐步增强。
- 新版 `acnet-f8b*` 也可选择。它们与 Magpie 的 ACNet shader 不保证逐像素一致。
- 直接 2× 输出，无需先做邻近采样放大，也无需窗口捕获/截图。
- 输入支持 PNG/JPEG/BMP/WebP/TIFF 静态图片；目录只处理第一层，TIFF 按默认帧处理。输出固定 PNG。
- 自动输出为 `原文件名_acnet_x2.png` 或 `原目录_acnet_x2`。GUI 的“已有文件”可选：停止并提示（默认）、覆盖已有文件、自动加序号（如 image_1.png、image_2.png）。自动编号也解决批内同名冲突；覆盖模式在成功生成新图后才替换旧结果，仍禁止覆盖输入原图。

仅安装 ACNet（不重新安装或修改 Magpie）：

```powershell
pwsh -NoProfile -File .\Setup-Anime4KCPP.ps1
# 或：Setup.cmd -Engine anime4kcpp
```

默认策略固定安装官方 v3.2.0 Windows x64 CLI 并校验 SHA-256。模型已内置。

```powershell
pwsh -NoProfile -File .\Upscale.ps1 -Engine anime4kcpp -InputPath .\input -Model acnet-legacy-gan -Scale 2 -AcProcessor auto -AcDevice 0
```

运行日志在 `logs/acnet-*.log`。为绕过官方图片加载器的中文路径问题，脚本按批次在独立临时目录中使用英文文件名，同批全部生成成功后再移动到目标路径；检查退出码及输出存在性，因为部分原生加载错误仍返回 0。

回归测试：`pwsh -NoProfile -File .\tests\Smoke-Anime4KCPP.ps1`。

参考：[官方发布包](https://github.com/TianZerL/Anime4KCPP/releases/tag/v3.2.0)、[CLI 文档](https://github.com/TianZerL/Anime4KCPP/wiki/CLI)、[模型说明](https://github.com/TianZerL/Anime4KCPP/wiki/Model)。
## 首次使用

1. 安装 PowerShell 7。
2. 双击 `Setup.cmd`，安装 Real-ESRGAN NCNN、Anime4KCPP、Magpie 和 Real-CUGAN。
3. 双击 `Run-GUI.cmd`。

> GUI 使用 `pwsh -STA`，输入/输出文件夹选择器已修复。

### 安装版本策略

`Setup.cmd -Engine all` 会逐一安装四个本地后端并汇总结果。也可指定 `ncnn`、`anime4kcpp`、`magpie` 或 `realcugan`。找到的旧安装会备份到 `bin` 内，NCNN 备份被替换的程序、DLL 和模型，Magpie 升级会保留原配置和额外的 HLSL 文件。

- `versions.json` 默认使用 `fixed`。更新固定版本时同步修改 `version`、`url`、`archive` 和经独立核对的 `sha256`。下载或本地 ZIP 都先校验，再解压和替换。NCNN 的固定摘要可追溯到两个发布构建清单。[Coccinelle Player](https://github.com/TermWay/coccinelle-player/blob/main/install-realesrgan.bat) · [Takedawn](https://github.com/xenophobentx/takedawn/blob/main/tools/release/pins.env)
- 将某一项的 `strategy` 改为 `latest` 后，安装器从 GitHub Releases 中查找首个匹配 `asset_pattern` 的 Windows 包。只有已发布版本参与选择，Magpie 项默认允许预览版。已固定的同名同版本包继续使用本地 SHA-256，新包要求 GitHub API 提供 SHA-256；缺少摘要、匹配多个包或校验不符都会中止。新包的摘要与下载地址同由 GitHub 提供，固定策略更适合需要可复现安装或独立验证的环境。
- 已下载 Real-CUGAN 固定版 ZIP 可用 `pwsh -NoProfile -File .\Setup-RealCUGAN.ps1 -LocalArchive "D:\下载\realcugan.zip"` 安装，并沿用清单中的固定摘要。

### 离线预览

给 `Upscale.ps1` 加 `-DryRun` 可读取配置、枚举已有输入并以 JSON 输出计划。计划列出每张图的预计输出、原生命令的参数数组或 ComfyUI 的工作流映射。预览期间只读本地信息，后端程序、ImageHost 和 ComfyUI 请求均留到实际运行。缺少输入时会提示路径不存在。Magpie 若尚未安装 effects，预览会标记需要延后解析的效果族和自动倍率。

GUI 中导入图片后，点击右侧「预览离线命令」可在左侧状态区查看并复制带 `-DryRun` 的命令。预览取选中的队列项（未选中时取第一项），使用当前控件的参数和队列的命名规则。需要查看完整 JSON 计划时，可在 PowerShell 7 中手动运行该命令。未显式传入的参数沿用磁盘上的配置。

```powershell
pwsh -NoProfile -File .\Upscale.ps1 -DryRun -Engine ncnn -InputPath ".\样图\示例 01.png"
pwsh -NoProfile -File .\Upscale.ps1 -DryRun -Engine anime4kcpp -InputPath ".\样图" -AcBatchSize 8 -ExistingOutput rename
pwsh -NoProfile -File .\Upscale.ps1 -DryRun -Engine magpie -InputPath ".\样图" -MagpiePreset "Lanczos x2"
pwsh -NoProfile -File .\Upscale.ps1 -DryRun -Engine realcugan -InputPath ".\样图" -Model models-se -Scale 2 -NoiseLevel 0
pwsh -NoProfile -File .\Upscale.ps1 -DryRun -Engine comfyui -InputPath ".\样图" -ComfyPreset realesrgan_anime_x4
```

`-AcProcessor`、`-AcDevice`、`-AcBatchSize` 和 `-ExistingOutput` 仅用于 Anime4KCPP。`-NoiseLevel` 和 `-SyncGap` 仅用于 Real-CUGAN。`-Tile`、`-Gpu`、`-Threads`、`-Format`、`-Tta`、`-NoTta` 和 `-VerboseLog` 适用于两个 NCNN Vulkan 后端。Magpie 使用 `-Magpie*`，ComfyUI 使用 `-Comfy*`；如需指定 ComfyUI 模型或倍率，请使用工作流映射接受的参数。

### 离线配置校验

```powershell
pwsh -NoProfile -File .\Validate-KitConfig.ps1
pwsh -NoProfile -File .\Validate-KitConfig.ps1 -Json -Strict
```

校验器读取共享配置、本机配置（缺失时读取示例）、版本清单、Magpie 模式、ComfyUI 预设及其模板和映射。报告标明文件、字段、严重级别和问题代码。工作流映射须指向模板中实际存在的节点和输入。按目录扫描时，`foo.map.json` 对应同目录的 `foo.json`。检查只依赖仓库 JSON，后端安装、权重和 ComfyUI 服务可用性由实际运行确认。

退出码 `0` 表示通过，`1` 表示存在错误，`2` 表示 `-Strict` 下只有警告。JSON 报告包含 `valid`、`strict`、`errorCount`、`warningCount`、`filesChecked` 和 `issues`。

共享 `config.json` 中的路径应相对于仓库。ComfyUI 实例和自定义输出目录保存在 Git 忽略的 `config.local.json` 中。GUI 优先读取本机的 `ui.output_dir`，并在保存设置时迁移共享配置中遗留的输出目录。对于共享配置里的其他绝对路径，保存时会指出具体字段，便于手动改为相对路径。

---

## v4 重点：直接兼容 Magpie 配置

MagpieFX 的 **mode** 选择现在优先读取：

```text
bin\magpie\config\config.json
```

也就是官方 Magpie 自己的配置文件。只要你在 Magpie 里：

- 新建 / 修改缩放方案
- 调整 effect chain
- 修改参数

本工具刷新后就会直接读到这些 `scalingModes`，不需要再维护第二套重复配置。

### 读取优先级

1. `bin\magpie\config\config.json`（官方 Magpie 配置）
2. `magpie_modes.json`（备用/兼容方案）

也就是说：

- **mode**：优先走 Magpie 原生 `config.json`
- **family**：自动扫描全部 HLSL，按 `_US/_S/_M/_L/_VL/_UL` 归族
- **effect**：直接选择任意单个 HLSL

### 重要说明

处理时，工具会：

1. 只读加载你的 Magpie `config.json`，取出选中的缩放方案。
2. 把执行文件和所需资源复制到独立目录，在其中生成 UTF-8 无 BOM 的 `config\config.json`。Magpie 使用该文件识别便携模式。[Magpie v0.13.0-preview02 配置源码](https://github.com/Blinue/Magpie/blob/v0.13.0-preview02/src/Magpie/AppSettings.cpp#L218)
3. 只清理本次启动的进程和临时目录。Windows 会话内的互斥锁防止多个桥接任务争用 Magpie 快捷键。

---

## MagpieFX：全部 HLSL

安装完成后，GUI 的 **全部 HLSL** 下拉框会递归扫描：

```text
bin\magpie\effects\**\*.hlsl
```

因此官方 Magpie 内带的 HLSL 都可以直接选；以后你自己往 `effects` 里增加 `.hlsl`，点击“刷新 HLSL”即可出现。

---

## Magpie 的 `config.json` 结构

本工具主要读取其中的：

```json
{
  "scalingModes": [
    {
      "name": "FSR",
      "effects": [
        {
          "name": "FSR\\FSR_EASU",
          "scalingType": 1
        },
        {
          "name": "FSR\\FSR_RCAS",
          "parameters": {
            "sharpness": 0.87
          }
        }
      ]
    }
  ]
}
```

如果你本来就在 Magpie 里维护这些方案，这版就能直接复用。

---

## 备用：magpie_modes.json

如果官方 `config.json` 还不存在，或者你想保留一套仅供本工具使用的模式，也可以继续用：

```text
magpie_modes.json
```

它支持：

- `scalingModes -> effects`
- `tiers`
- `autoFamily`

这套是备用机制，**不是默认首选**。

---

## 文件夹批量处理

点击“选文件夹”作为输入，再点击输出侧的“选文件夹”。如果不手动选输出，点“自动”会生成：

```text
输入目录: D:\Pictures\input
输出目录: D:\Pictures\input_upscaled
```

当前批量模式处理输入目录第一层中的 PNG/JPG/JPEG/BMP/GIF/TIF/TIFF。

---

## 目录说明

```text
ImageUpscaleKit-v4
├─ Run-GUI.cmd
├─ Setup.cmd
├─ Upscale.cmd
├─ GUI.ps1
├─ Upscale.ps1
├─ MagpieBridge.ps1
├─ MagpieHelpers.ps1
├─ config.json
├─ magpie_modes.json          # 备用 mode 配置
├─ models\
└─ bin\magpie\config\config.json   # Setup 后生成，优先读取
```

---

## 注意

- MagpieFX 后端目前通过 **官方 Magpie 的窗口捕获 + 原生 Effect 渲染 + 原生截图** 完成，所以 HLSL 兼容性尽量与官方保持一致。
- 处理期间不要主动操作 Magpie 缩放窗口。
- 截图快捷键固定使用 `Alt+Shift+S`，请避免被其他程序占用。`screenshot_wait_ms` 控制截图等待上限；较慢的 shader 可增加 `scale_wait_ms`。旧的工具栏坐标设置已不再使用。

ACNet 命令行输出策略：`-ExistingOutput error|overwrite|rename`；省略时读取 `config.json` 的 `anime4kcpp.existing_output`。此选项仅用于 Anime4KCPP。

### Anime4KCPP 分批处理

GUI 的“每批最多图片”可设为 1～256，默认 16；配置键为 `anime4kcpp.batch_size`，命令行参数为 `-AcBatchSize`。

```powershell
.\Upscale.ps1 -Engine anime4kcpp -InputPath .\input -AcBatchSize 16 -ExistingOutput rename
```

每批启动一次 CLI，一次传入该批的所有图片，并指定 `-t 1` 使用一个图片工作线程，减少反复启动及初始化开销。例如 11 张、每批 4 张，会分为 4+4+3，共启动 3 次。设为 1 则恢复逐图启动。

这个设置限制每次交给 CLI 的图片数量，不是同时处理数或显存硬上限。日志记录批次和临时文件与原图的对应关系。批内任一图片未生成时，该批不会保存结果；此前已完成的批次保留。
