# ImageUpscaleKit 开发交接

## 当前状态

当前工作树以 `preview/all-prs` 的五引擎功能为基线。CLI 统一走 `Upscale.ps1`，GUI 维护在 `GUI.ps1` 和 `gui/`。可用引擎包括 Anime4KCPP、Real-ESRGAN NCNN、Real-CUGAN、MagpieFX、ComfyUI。附带批量队列、ImageComparator、ModelManager、Benchmark 和离线配置校验。

| 轮次 | 已完成 |
| --- | --- |
| Round 1 · `6ff7dfe` | Magpie 临时便携隔离，`versions.json` 统一 Setup，五引擎 `-DryRun` |
| Round 2 · `ab1dd7b` | `Validate-KitConfig.ps1`，WinForms 脚本拆到 `gui/`，共享设置保存限制与本机输出目录迁移 |
| Round 3 · `39dc99d` | 原生后端暂存、退出码和图片完整性检查，ComfyUI 进度和历史查询分离，Magpie 陈旧任务回收，Benchmark 逐次日志、对比器和模型下载加固，中文文档与离线配方 |
| Round 4 | C# 对比器资源与绘图、异步进程退出和句柄、图像指标逐行计算加固，补齐 v5 更新日志并核对文档和示例 |

Round 4 已核对修改文件的 UTF-8 无 BOM 编码，以及本地文档链接、示例参数和预设。当前环境无法启动 `pwsh.exe`，39 个 PowerShell 文件的临时兼容副本均通过 Windows PowerShell 5.1 AST 解析。兼容副本只作语法辅助检查，原文件的 PowerShell 7 AST 和三份 C# 源码的 `Add-Type -OutputAssembly` 编译仍待确认。下面的真机验收由用户自行安排。完整的版本变更见 [v5 更新日志](CHANGELOG-v5.md)。

## 真机手工验收清单

- **路径及失败边界**：把仓库、输入、输出分别放在含中文、空格和方括号的路径下，并测试跨盘输出。用损坏图片、缺失模型和已存在的目标验证错误包含输入及本次日志。验证 Anime4KCPP 和 NCNN 某张生成失败时未发布该批结果，检查覆盖与编号策略。
- **本地 GPU**：分别确认 Anime4KCPP 的 CPU/auto 和实际 GPU，NCNN 目录输入与 `realesr-animevideov3` 倍率权重，Real-CUGAN 的 `models-se` 2×/3×/4× 及合法降噪组合。核对 PNG/JPEG/WebP 容器、可解码性及实际像素尺寸。
- **Magpie**：用单图和两张内容不同的批量图验证截图归属。检查 `mode`、`family`、`effect`、截图超时及其日志；对比运行前后的原配置 SHA-256。构造已退出 owner、PID 复用、仍有 Magpie 或图片宿主、旧目录无 owner、待登记启动标记及目录连接的情况，确认只回收可证明为孤儿的任务。
- **ComfyUI**：在 CUDA 和 XPU 验证连接、手工及托管启动、含空格的 Python 和 .bat 路径。检查错误节点、缺失模型、显存不足、WebSocket 中断及下载中断。确认广播的其他任务消息不会被当成本任务失败。检查指定输出节点缺图时源文件和旧输出保留。
- **GUI 与配套工具**：验证四种文件和目录对话框、队列停止/继续、重新排队和离线命令。对比器加载中文路径、相对路径清单和损坏图。权重管理分别验证安装成功、SHA-256 不符、HTTP 中断、取消和关闭窗口。Benchmark 复用输出目录时确认失败尝试不会读取旧输出，冷启动失败单独记录。
- **C# 边界**：对比器加载后尝试重命名源文件，重复切换结果并查看进程内存和 GDI 对象数。用单像素图、极窄图和大图检查适应窗口、分割线、ROI 与平移，再在常用 DPI 下检查文字和命中区域。队列检查快速退出进程的末行 stdout/stderr、继承管道的子进程和连续取消。评测检查相同图、尺寸不同的输出及大图，核对 PSNR 正无穷的导出值、SSIM 和尺寸对齐日志。
- **纯离线**：用全新副本执行 `-DryRun`、严格配置校验和离线演示，确认没有引擎进程或 HTTP 请求，且文件系统无新增输出。已有 `tests/Smoke-*.ps1` 可在明确安排的回归轮次使用。

## 运行约定与日志

`config.json` 记录共享通用参数和相对路径；机器路径、ComfyUI 多实例以及 `ui.output_dir` 存在 Git 忽略的 `config.local.json`。默认配置及文件角色见 [README](README.md#共享配置和本机配置)。`versions.json` 默认 `fixed`，安装包必须先通过 SHA-256 再解压。Magpie 原包升级备份在 `bin/magpie-backup-*`，额外 HLSL/include 及配置保留。

Anime4KCPP、NCNN、Real-CUGAN 向原生程序传递独立的参数项和 ASCII 相对图片路径。Real-CUGAN 从安装目录运行并使用 ASCII 相对模型路径。模型需满足相应原生程序的架构、命名与倍率约定。自定义 NCNN 模型保持同名 `.param` + `.bin`。图片结果通过 PNG/JPEG/WebP 容器边界检查后从同卷临时文件发布。格式检查与真机解码、倍率验证各有用途。

工具运行日志统一记录 UTC 时间、级别和组件，并使用 UTF-8 无 BOM；ComfyUI 启动 stdout/stderr 是独立进程的原始流。Benchmark 把每次日志和失败详情写入评测目录。逐图处理或发布发生错误时，之前已成功发布的结果保留。模型管理对登记有固定摘要的权重做 SHA-256 比对，缺少固定值时仅记录下载摘要与长度。强制终止导致的权重 `.part` 可由下次对同一目标的安装在取得互斥锁后清理。

## Magpie 隔离和回收边界

桥接顺序是 `ImageHost.ps1` 加载 1:1 静态图片窗口 → 按进程 PID 定位 HWND → 官方 Magpie 执行 HLSL 链 → 原生截图输出 PNG。原生 `scalingModes` 及 effect 参数可直接复用；备用 `magpie_modes.json` 另外支持 `tiers` 和 `autoFamily`。HLSL effect 名称是相对于 `effects/` 的路径，例如 `Anime4K\Anime4K_Restore_L`。

隔离目录作为便携 Magpie 根目录，内含复制的资源、生成的 `config/config.json`、截图和运行日志。v0.13 的 `screenshotsDir` 与 `screenshotFilenameTemplate` 在 profile 上设置，旧 overlay 字段需移除，避免迁移覆盖。模板 `%WT%` 使用每张图的唯一窗口标题。截图须通过独占读取、PNG IEND 和解码检查。

真实运行取得会话互斥锁后，才检查本仓库 `temp/magpie-job-<GUID>`。候选至少十分钟未更新，且 `owner.json` 可按 PID 与进程启动时间确认桥接、Magpie 和 ImageHost 均已结束。启动登记不完整、元数据缺失或异常、进程状态不明及含重解析点的路径保留。升级前留下的无 owner 目录可在人工确认进程退出后另行处理。 `-DryRun` 只读，不触发回收。

Magpie 的输出受目标窗口、显示环境和 `Fit` 重采样影响；大图可能超过窗口限制。透明 PNG、GIF 或 TIFF 多帧结果仍需按实际源窗口验证。长期可研究直接复用 Magpie.Core 的 `EffectCompiler`、`EffectDrawer` 和 D3D11 纹理资源，形成 `WIC → D3D11 → MagpieFX → WIC` 的静态图片 CLI，从此链路验证输出尺寸和透明度。

## 历史技术记录

- **早期 v4/v4.1**：Magpie v0.12 的工具栏截图曾依赖 DPI 与坐标。WinForms 文件选择器要求 STA，`Run-GUI.cmd` 负责启动；回调避免使用 `$input` 和 `$host` 等 PowerShell 自动变量。早期发布包名为 `ImageUpscaleKit-v4.1-Windows.zip`。
- **2026-09-28**：修复 `Upscale.ps1` 用数组传命名参数导致 Magpie 将 `-OutputPath` 绑定为 `SelectionType`，改为哈希表展开。修复 FindWindow 接收空字符串与 null 的差异，后改为按宿主进程查窗；图片宿主错误流与退出码可用于诊断。中文加空格路径的窗口查找和十组参数绑定曾做过隔离验证。
- **Anime4KCPP v3.2.0**：实测原生 CLI 读中文图片路径失败时仍可能返回 0，因此使用 ASCII 文件名并检查输出。历史 CUDA 单图从 1672×941 到 3344×1882，另曾验收输出编号、覆盖失败保护、43 个内置模型和按 2+2+1 分批。批次限制管控每次启动接收的图片数，`-t 1` 避免为多图片线程重复初始化。
- **2026-10-15**：Magpie 固定为 v0.13.0-preview02，改用 `Alt+Shift+S` 原生截图。该包的字符串版本为 `0.13.0-preview02`，Win32 数值版本仍为 `0.12.101.0`，因此版本判断读取字符串。迁移当时用 SHA-256 核对成功和失败后的原配置；一次 320×240 Lanczos x2 得到 520×390。之后 Round 1 使用便携副本，避免写入原配置。
- **ComfyUI 与指标**：SwinIR、HAT、APISR 使用 `spandrel` 架构的模型加载，USDU、SUPIR 依赖定制节点。XPU 不能保证执行 CUDA 专用节点。Benchmark 的 Y 通道依照 sRGB BT.601，尺寸不同先双三次对齐并记录。LPIPS 与峰值显存仍是预留字段。

[主文档](README.md) · [中文场景配方](examples/RECIPES.zh-CN.md) · [性能与画质指标口径](docs/Benchmark-Guide.md)
