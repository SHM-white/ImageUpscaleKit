# ImageUpscaleKit 交接文档

## Round 1

- Magpie 桥接从 `temp\magpie-job-*` 启动便携副本，生成隔离配置。原配置只用于读取方案，Windows 会话互斥锁串行化快捷键捕获。
- `versions.json` 集中管理四个本地后端的版本、包和 SHA-256。默认 `fixed`，可按后端启用 `latest`。安装入口及校验边界见 [README](README.md#安装版本策略)。
- `Upscale.ps1 -DryRun` 共用五个后端的参数和路径计算，输出 JSON 计划。命令示例见 [README](README.md#离线预览)。

## Magpie 原生快捷键截图更新（2026-10-15）

- 新增 `Setup-Magpie.ps1`，`Setup.cmd -Engine magpie` 可仅升级 Magpie；固定官方 v0.13.0-preview02 x64，校验 SHA-256。替换前完整备份到 `bin/magpie-backup-*`，保留 config 和额外的自定义 HLSL/include。
- 当前本机已升级，旧安装在 `bin/magpie-backup-20261015-223545-14686bf4`。
- `MagpieBridge.ps1` 使用 `Alt+Shift+S`，删除鼠标点击和工具栏坐标逻辑。临时配置写入与启动纳入 try/finally，结束后按字节恢复原配置。
- v0.13 的截图设置改为 profile 级字段：`screenshotsDir` / `screenshotFilenameTemplate`；运行时移除会覆盖它们的旧 overlay 字段。模板 `%WT%` 对应每张图片的唯一窗口标题。
- 每个任务使用独立截图目录，按标题匹配 PNG，等待独占读取、PNG IEND 和解码验证，避免取错图或移动未写完的文件。
- 预览版字符串版本为 `0.13.0-preview02`，但 Win32 数值版本仍为 `0.12.101.0`，版本检查必须解析字符串。
- `tests/Smoke-Magpie.ps1 -Integration` 已实测通过：单图、两张不同内容的批量图片、中文路径、官方配置 mode、损坏输入失败，以及成功/失败后的配置 SHA-256 不变。基础测试另覆盖旧/新 schema、快捷键版本判断和截图不完整/被占用/超时。
- 保留的尺寸限制：原生快捷键保存最后一个渲染 effect（可能包含 Magpie 自动追加的 Bicubic），输出大小受窗口尺寸影响。此次实测 320×240 的 Lanczos x2 预设最终截图为 520×390，并非固定 2×。README 已说明；不要把原生截图成功等同于精确倍率文件超分。

## 补充修复（2026-09-28）

- 修复 Magpie 启动时报 `SelectionType` 收到 `-OutputPath` 的参数校验错误。
- 原因：`Upscale.ps1` 调用 `MagpieBridge.ps1` 时用字符串数组展开参数，PowerShell 将数组元素按位置绑定，而不把其中的 `-名称` 解析为命名参数。
- 改为哈希表命名参数展开，保留未指定参数时读取配置、预设优先的行为。
- 已通过 10 组隔离转发验证：使用真实桥接脚本的参数声明替代后端执行，覆盖 mode/family/effect、preset、默认配置，有/无输出路径，以及中文和空格。`Upscale.ps1` 语法检查通过。
- 本次未运行真实 Magpie 窗口捕获和截图，完整超分链路仍需实机验证。

## 1. 项目目标

做一个 Windows 本地静态图片超分工具，重点服务二次元/AI CG 图片，要求：

- GUI 操作简单。
- 支持单图与文件夹批量处理。
- 参数、模型、效果链能通过 GUI 或配置文件快速调整。
- 同时支持两类后端：
  - Real-ESRGAN / NCNN Vulkan 神经网络模型。
  - MagpieFX / HLSL 效果。
- 尽量复用 Magpie 自己的 HLSL、效果链和配置格式，而不是重新实现一套 shader 解释器。

当前最新版本：**v4.1**。

---

## 2. 当前总体架构

```text
ImageUpscaleKit
│
├─ GUI.ps1                  # WinForms GUI
├─ Upscale.ps1              # 统一 CLI 入口 / 后端分发
├─ Upscale.cmd              # 拖拽/命令行入口
├─ Run-GUI.cmd              # 使用 pwsh -STA 启动 GUI
│
├─ Setup.ps1 / Setup.cmd    # 下载两个后端
│
├─ config.json              # 工具自身配置
│
├─ models\                  # NCNN .param + .bin
│
├─ MagpieBridge.ps1         # MagpieFX 静态图片桥接
├─ MagpieHelpers.ps1        # 扫描 HLSL / 解析 mode / family / tier
├─ ImageHost.ps1            # 把静态图片以 1:1 无边框窗口提供给 Magpie 捕获
│
├─ magpie_modes.json        # 工具自己的备用 Magpie mode 配置
├─ magpie_presets\          # v2 遗留预设，兼容保留
│
└─ bin\
   ├─ realesrgan-ncnn-vulkan.exe
   └─ magpie\
      ├─ Magpie.exe
      ├─ effects\            # 官方全部 HLSL
      └─ config\config.json  # 官方 Magpie 配置，v4 开始优先读取
```

统一入口是：

```text
GUI / Upscale.cmd
      ↓
Upscale.ps1
      ├─ ncnn   → realesrgan-ncnn-vulkan.exe
      └─ magpie → MagpieBridge.ps1
```

---

## 3. NCNN / Real-ESRGAN 当前状态

### 已实现

- 官方 `realesrgan-ncnn-vulkan` Windows 便携版自动下载。
- 自定义模型目录：`models\`。
- 模型格式：同名：

```text
xxx.param
xxx.bin
```

- GUI 可调：
  - model
  - scale: auto / 2 / 3 / 4
  - tile
  - GPU
  - threads
  - TTA
- 支持单图和目录输入。
- 输出可自动生成，也可指定文件/文件夹。
- 默认推荐模型：

```text
realesrgan-x4plus-anime
```

### 当前 `config.json` 默认值

```json
"ncnn": {
  "backend_path": "bin\\realesrgan-ncnn-vulkan.exe",
  "model_dir": "models",
  "model": "realesrgan-x4plus-anime",
  "scale": "auto",
  "tile": 0,
  "gpu": "auto",
  "threads": "1:2:2",
  "format": "png",
  "tta": false,
  "verbose": true
}
```

### 已遇到过的问题

早期 Windows PowerShell 5.1 会把 Real-ESRGAN 正常写入 stderr 的 GPU 信息包装成 `NativeCommandError`，配合 `$ErrorActionPreference='Stop'` 导致脚本中断。

后来明确改成 **PowerShell 7 (`pwsh`)** 为默认环境，不再以 5.1 为兼容目标。

当前仍建议在真实 Windows 环境继续验证 `2>&1 | Tee-Object` 的行为。

---

## 4. MagpieFX 当前设计

### 为什么没有自己重写 HLSL runner

MagpieFX 不只是普通 HLSL 文件，内部可能包含：

- 多 Pass
- FP16
- 中间纹理
- 特殊尺寸表达式
- effect 参数
- include

为了避免“只兼容一部分 MagpieFX”，当前方案直接让 **官方 Magpie 本体执行效果**。

### 当前静态图片处理链

```text
input.png
   ↓
ImageHost.ps1
   ↓
1:1 无边框 WinForms 图片窗口
   ↓ HWND
官方 Magpie
   ↓
MagpieFX / HLSL / effect chain
   ↓
Magpie 原生截图
   ↓
output.png
```

这不是理想的最终后端，但优点是 HLSL 解析和渲染与官方 Magpie 尽可能一致。

---

## 5. Magpie HLSL 支持

### 全量扫描

`MagpieHelpers.ps1` 会递归扫描：

```text
bin\magpie\effects\**\*.hlsl
```

并转换成 Magpie effect name，例如：

```text
bin\magpie\effects\Anime4K\Anime4K_Restore_L.hlsl
```

变成：

```text
Anime4K\Anime4K_Restore_L
```

所以理论上安装包中所有 Magpie 官方 HLSL 都能出现在 GUI 中。

### 三种选择模式

#### `mode`

缩放方案 / effect chain。

v4 开始优先读取官方：

```text
bin\magpie\config\config.json
```

里的：

```text
scalingModes
```

如果官方 config 不存在，则回退到：

```text
magpie_modes.json
```

#### `family`

自动把带档位后缀的 HLSL 归成模型族。

目前识别：

```text
_US
_S
_M
_L
_VL
_UL
```

例如：

```text
Anime4K_Restore_S
Anime4K_Restore_M
Anime4K_Restore_L
```

会归为：

```text
Anime4K_Restore
```

GUI 再单独选择档位。

#### `effect`

直接运行任意一个扫描到的 HLSL。

---

## 6. Magpie 原生 config.json 兼容

这是 v4 的核心改动。

### 当前行为

优先读取：

```text
bin\magpie\config\config.json
```

`config.json` 中对应设置：

```json
"magpie": {
  "exe_path": "bin\\magpie\\Magpie.exe",
  "effects_dir": "bin\\magpie\\effects",
  "config_file": "bin\\magpie\\config\\config.json",
  "mode_file": "magpie_modes.json"
}
```

如果你希望读取另一份 Magpie 配置，可以直接把 `config_file` 改成绝对路径。

### 处理时的逻辑

选择官方 config 中的 mode 时：

1. 读取整个官方 Magpie `config.json`。
2. 找到指定 `scalingModes[index]`。
3. 临时把默认 profile 的 `scalingMode` 指向该 index。
4. 临时修改：
   - 快捷键
   - screenshot directory
   - toolbar state
5. 启动 Magpie 处理。
6. 进程退出后清理隔离运行目录。原配置始终只读。

因此设计目标是：**最大程度保留 Magpie 原有 effect chain 和参数**。

### 注意

当前兼容重点是 `scalingModes`，并不是承诺 Magpie 每个 UI/全局选项都对静态图片有完全相同语义。

尤其：

```text
ScalingType::Fit
```

在 Magpie 中是“相对当前目标窗口/屏幕拟合”，对静态文件而言输出尺寸仍受临时窗口和 Magpie 窗口模式影响。这部分建议后续重点重构。

---

## 7. `magpie_modes.json` 的定位

v3 曾经把它作为主要配置。

v4 后定位改为：

> **备用 / 工具独立模式配置。**

支持额外便捷字段：

- `tiers`
- `autoFamily`

例如：

```json
{
  "name": "Anime4K Restore",
  "autoFamily": "Anime4K\\Anime4K_Restore",
  "defaultTier": "L"
}
```

以及固定倍率：

```json
{
  "name": "Lanczos",
  "tiers": {
    "2x": {
      "effects": [
        {
          "name": "Lanczos",
          "scalingType": 0,
          "scale": { "x": 2.0, "y": 2.0 }
        }
      ]
    }
  }
}
```

---

## 8. GUI 当前状态

技术栈：

```text
PowerShell 7
WinForms
STA thread
```

启动方式：

```bat
pwsh.exe -NoProfile -STA -File GUI.ps1
```

### 已实现

- Engine：NCNN / Magpie
- 输入：
  - 选图片
  - 选文件夹
- 输出：
  - 选文件
  - 选文件夹
  - 自动
- NCNN 参数区域
- MagpieFX 参数区域
- HLSL 刷新
- mode / family / effect
- 档位选择
- 效果链预览
- 打开 Magpie 配置
- 打开 HLSL 目录
- 日志入口

### 最近修复的重要 bug

原 GUI 把输入 TextBox 命名成：

```powershell
$input
```

但 `$input` 是 PowerShell 自动变量。

事件回调执行时 `$input` 被解释成自动变量而不是 TextBox，导致：

```text
The property 'Text' cannot be found on this object.
```

错误位置类似：

```text
GUI.ps1:120
```

v4.1 已改名为：

```text
$inputBox
$outputBox
```

后续开发应避免使用 PowerShell 自动变量名作为控件变量。

---

## 9. 文件夹选择问题

曾经两次出现“选择文件夹坏了”。

确认过的两个原因：

### 原因 1：STA

WinForms 对话框应运行在 STA。

已修复：

```bat
pwsh.exe -NoProfile -STA -File GUI.ps1
```

### 原因 2：`$input` 自动变量冲突

这是最近一次实际报错的根因。

v4.1 已修复。

### 后续建议

本地继续验证四个入口：

```text
选图片
选输入文件夹
选输出文件
选输出文件夹
```

重点测试：

- 路径带空格
- 中文路径
- 网络盘
- 不存在的输出目录
- 输入目录和输出目录相同

---

## 10. MagpieBridge 当前脆弱点

这是目前最值得继续改的部分。

### 10.1 截图按钮使用坐标点击

Magpie v0.12.1 没有适合当前脚本直接调用的“静态图片 CLI 截图接口”，当前通过定位缩放窗口后点击工具栏相机按钮。

配置：

```json
"toolbar_x_offset_dip": -106,
"toolbar_y_dip": 15
```

如果 Magpie UI 布局、DPI 或版本变化，可能失效。

### 10.2 依赖真实前台窗口

处理期间需要：

- ImageHost 成为前台
- 触发 Magpie 快捷键
- Magpie 缩放窗口正常出现

用户操作鼠标/切换窗口可能干扰。

### 10.3 Magpie 单实例

桥接用 Windows 会话互斥锁避免并发捕获。检测到本会话已有 Magpie 时停止本次任务，并仅清理桥接启动的进程。

### 10.4 输出尺寸语义

`ImageHost.ps1` 创建的是：

```powershell
$form.ClientSize = image.Width x image.Height
```

即源窗口 1:1。

但最终输出大小由 Magpie scaling mode 决定。

对于固定 x2/x4 shader 比较明确；对于 `Fit` 类型仍需继续确认静态文件的目标尺寸逻辑。

---

## 11. 长期更理想的架构

最终建议还是做一个真正的：

```text
MagpieFXCLI.exe
```

而不是长期依赖窗口捕获。

目标：

```text
input image
   ↓ WIC
ID3D11Texture2D
   ↓
Magpie EffectCompiler
   ↓
EffectDrawer
   ↓
MagpieFX effect chain
   ↓
ID3D11Texture2D
   ↓ WIC
output image
```

CLI 形式可设计为：

```bat
MagpieFXCLI.exe ^
  -i input.png ^
  -o output.png ^
  --config Magpie\config\config.json ^
  --mode Anime4K
```

或者：

```bat
MagpieFXCLI.exe ^
  -i input.png ^
  -o output.png ^
  -e Anime4K\Anime4K_Restore_L
```

这样可以彻底解决：

- 窗口前台依赖
- 工具栏坐标点击
- 截图 hack
- 批量处理速度
- 输出尺寸控制
- 用户操作干扰

Magpie 源码中真正有价值的部分是：

```text
Magpie.Core
EffectCompiler
EffectDrawer
EffectDesc
DeviceResources
TextureHelper
```

`Magpie.Core` 官方目前是静态库，不是现成 CLI，因此需要自己做一个薄 executable wrapper。

---

## 12. PowerShell / 编码约定

用户本地有 PowerShell 7，因此当前约定：

```text
最低运行环境：PowerShell 7
```

不再为 Windows PowerShell 5.1 做特殊兼容。

`.ps1` 建议统一：

```text
UTF-8 without BOM
```

之前用户提到 ANSI 是因为 PowerShell 5.1 编码问题；切到 pwsh 7 后不必坚持 ANSI。

---

## 13. Setup 当前行为

`Setup.cmd -Engine all` 安装四个本地后端并汇总结果。`versions.json` 中的 `fixed` 与 `latest` 策略共用下载、哈希校验、解压和安装逻辑。

---

## 14. 当前已知风险 / 未充分验证项

以下项目需要在真实 Windows 环境继续验证：

1. **v4.1 文件夹选择**

   - 已修复 `$input` 自动变量冲突，但应本地实际点一遍全部按钮。
2. **Magpie config 原生兼容**

   - 目前主要验证的是数据结构兼容思路。
   - 不同 Magpie 配置版本可能存在 schema 差异。
3. **Magpie 便携目录隔离**

   - 后续实机核对正常结束、捕获失败和 PowerShell 被强制结束时的原配置 SHA-256。
4. **截图坐标 hack**

   - DPI、Magpie 版本、工具栏布局变化都可能影响。
5. **Magpie 批量速度**

   - 每张图片都创建 ImageHost / 开关缩放窗口，开销较大。
6. **超大图片**

   - ImageHost 直接按原图尺寸创建窗口。
   - 超过屏幕或 Windows 最大窗口尺寸时可能影响 Magpie 捕获。
   - 这是当前桥接架构的重要限制。
7. **透明 PNG**

   - WinForms PictureBox + Magpie 捕获不一定能保持 alpha。
   - 当前输出统一更偏向 RGB PNG。
8. **GIF / TIFF**

   - 当前扩展名允许输入，但实际只会按 `System.Drawing.Image` 的默认帧处理，不等价于完整多帧支持。
9. **NCNN 自定义模型兼容**

   - 只适用于 Real-ESRGAN NCNN 后端能识别的模型架构。
   - 不能把任意 OpenModelDB 模型直接丢进去。

---

## 15. 推荐的下一步开发顺序

### P0：先把当前 GUI 跑稳

1. 验证 v4.1 四个文件/文件夹选择按钮。
2. 验证单图 NCNN。
3. 验证目录 NCNN。
4. 验证 Magpie `effect`。
5. 验证 Magpie `mode` 读取官方 config。

### P1：Magpie bridge 去 hack

配置目录隔离已实现。后续可区分正常退出与强制退出后遗留的任务目录，并回收失效目录。

优先解决：

```text
工具栏坐标截图
前台窗口依赖
超大图窗口问题
```

### P2：开发 MagpieFXCLI

从 Magpie.Core 抽最小渲染链，真正实现：

```text
image file → DirectX texture → MagpieFX → image file
```

### P3：GUI 改进

如果 PowerShell GUI 越来越复杂，建议直接换：

```text
C# WinForms / WPF
```

因为当前已经涉及：

- 子进程
- 配置管理
- HLSL 元数据
- 批量任务
- Magpie profile
- 日志

继续用大型 `GUI.ps1` 可维护性会迅速下降。

---

## 16. 本地调试建议

建议先初始化 Git：

```bash
git init
git add .
git commit -m "baseline ImageUpscaleKit v4.1"
```

每修一个功能单独提交：

```text
fix: repair folder picker
feat: load native Magpie config
refactor: isolate Magpie config parser
feat: add MagpieFX native image runner
```

### 调试 GUI

不要双击后直接看闪退，优先从终端运行：

```powershell
cd D:\Desktop\ImageUpscaleKit
pwsh -NoProfile -STA -File .\GUI.ps1
```

### 调试统一 CLI

NCNN：

```powershell
pwsh .\Upscale.ps1 `
  -InputPath .\input `
  -Engine ncnn
```

Magpie：

```powershell
pwsh .\Upscale.ps1 `
  -InputPath .\input `
  -Engine magpie `
  -MagpieSelectionType mode `
  -MagpieMode Anime4K
```

先 CLI 跑通，再回 GUI 调试，定位会简单很多。

---

## 17. 当前版本文件

本轮最终交付版本：

```text
ImageUpscaleKit-v4.1-Windows.zip
```

v4.1 相比 v4 的关键修复：

```text
GUI 控件变量 $input/$output
→ $inputBox/$outputBox
```

这是当前继续开发时应作为 baseline 的版本。

---

## 18. 一句话总结

当前项目已经完成一个**可继续迭代的双后端原型**：NCNN 部分比较直接；MagpieFX 部分已经实现“全量 HLSL 扫描 + Magpie config 方案复用 + 静态图片桥接”，但真正需要继续投入的是把 Magpie 的“窗口捕获桥接”替换成独立的 DirectX 静态图片 runner。

## 补充修复：Magpie Host 变量冲突（2026-09-28）

- MagpieBridge.ps1 的图片宿主进程变量由 `$host` 改为 `$imageHostProcess`，启动与 finally 清理引用同步更新。PowerShell 变量名不区分大小写，原名称与只读自动变量 Host 冲突。
- 已通过脚本语法检查，并确认项目脚本无残留 Host 变量引用；未运行真实 Magpie 渲染截图。

## 补充修复：图片宿主窗口查找（2026-09-28）

- 修复 Wait-Window 中未指定类名/标题时被 PowerShell 转成空字符串的问题。使用 `[System.Management.Automation.Language.NullString]::Value`，确保 FindWindow 收到真正的 null；图片宿主和 Magpie 缩放窗口两种查询均受益。
- 图片宿主改为隐藏控制台并异步捕获 stdout/stderr；进程提前退出时报告退出码和错误详情，窗口等待上限改为 15 秒。
- 已通过语法检查、两种过滤条件的原生调用边界验证、子进程错误捕获验证。使用 input 内含中文和空格路径的真实图片启动 ImageHost，修复后的查询成功取得 HWND，同一窗口用原空字符串查询返回 0。
- 本次未执行完整 Magpie 超分及截图流程。
## 新增 Anime4KCPP 后端（2026-09-28）

- 已安装官方 v3.2.0 x64 CLI 到 bin/anime4kcpp；Setup-Anime4KCPP.ps1 校验固定发布包 SHA-256。Setup.ps1 / Setup.cmd 支持 -Engine anime4kcpp 单独安装，默认安装三个后端。
- 新增 Anime4KCPP.ps1，统一入口支持 -Engine anime4kcpp -Model <name> -Scale 2 -AcProcessor auto|cpu|opencl|cuda -AcDevice <index>。单图、文件夹第一层批处理，固定输出 PNG 2×，防止覆盖原图/已有结果及同名输出冲突。
- GUI 已接入独立 ACNet 面板、动态模型列表、处理器、设备和安装按钮。默认引擎切换为 anime4kcpp，默认模型 acnet-legacy-gan，auto/0。
- 实测官方 CLI 的中文输入路径加载失败且仍返回退出码 0。现使用每张图片独立临时工作目录和英文相对文件名处理，检查输出存在性，成功后再移动结果；stdout/stderr 写入 logs。
- 使用 input 首张图片完成真实 CUDA 测试：1672×941 → 3344×1882；output/acnet-legacy-gan-x2.png 与 output/acnet-legacy-hdn0-x2.png 可供人工比较。本轮不声称与 Magpie shader 完全一致。
- tests/Smoke-Anime4KCPP.ps1 已通过：中文/空格、单图/批量/默认输出、CPU/auto、2× 尺寸、已有文件保护、无效倍率、相同目录、输出名冲突、损坏图片失败检测。GUI 已验证动态模型、切换、临时配置保存及开始按钮参数。所有脚本语法检查通过。
## ACNet 已有输出策略

- GUI 新增“已有文件”选择，配置键 anime4kcpp.existing_output，CLI 参数 -ExistingOutput error|overwrite|rename；默认 error，旧配置自动补默认值。
- overwrite 仅在生成成功后替换旧结果；rename 使用 _1、_2 等编号并预留批内名称。保持原图保护，覆盖模式遇批内重复名称仍提示改用 rename。
- 回归通过：连续编号、批内冲突、覆盖成功、处理失败保留原结果；GUI 三种策略的保存与命令行传参均验证通过。

## Anime4KCPP 全模型下拉列表

- 移除 GUI 的 acnet- 前缀过滤，显示 CLI --lm 返回的所有模型；未安装时的备用列表同步到 v3.2.0 全模型。
- 已验证全部 43 个模型可见，ArtCNN 选择在刷新后保留，离线备用列表一致。

## Anime4KCPP 按数量分批

- 新增 GUI 每批最多图片、配置 anime4kcpp.batch_size（默认 16，1～256）、统一 CLI -AcBatchSize / 后端 -BatchSize。
- 每批一次原生 CLI 调用，多输入/输出列表；指定 -t 1 单图片工作线程。ASCII 临时文件、覆盖/编号和批内名称预留保持兼容。每批所有输出通过存在性检查后才保存，失败保留旧结果及已完成批次。
- 回归测试通过：5 张按 2+2+1 分批、边界校验、混合损坏输入不替换旧结果、既有单图/批量/覆盖/编号测试；GUI 批量大小保存与参数转发通过。
