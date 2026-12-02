# ImageUpscaleKit v5 更新日志

涵盖 `codex/optimize-kit` 相对 v4.1 的变更。v4.1 的 Magpie `mode`、`family`、`effect` 与 PowerShell 7 STA 启动方式继续适用。

## 五个引擎与工具链

- `Upscale.ps1` 统一接入 `anime4kcpp`、`ncnn`、`realcugan`、`magpie` 和 `comfyui`，支持单图和目录输入。Anime4KCPP v3.2.0 提供 ACNet 2× PNG、CPU/CUDA/OpenCL 选择和可调批次。NCNN 使用 Real-ESRGAN 权重对，Real-CUGAN 提供按模型族区分的倍率、降噪和分块同步选项。
- ComfyUI 连接独立的本地或远程实例，可自动识别本机启动入口。内置 SwinIR、HAT、APISR、Real-ESRGAN 和 AnimeSharp 模型超分预设，以及 USDU、SUPIR 精修预设。API 工作流与参数映射可单独指定。CUDA/XPU 设备和节点信息由连接探测提供，CUDA 专用节点错误单独归类。
- WinForms 支持拖放、批量队列、快捷方案、状态日志和结果重跑。主窗口保留在 `GUI.ps1`，配置绑定、预设、后端状态、队列视图与执行、引擎面板和模型管理分到 `gui/`。共享配置使用相对路径，ComfyUI 多实例和本机输出目录保存在 `config.local.json`。
- 新增独立及内嵌 ImageComparator，支持并排、滑块、同步视图、单图预览、ROI 和多结果切换。Benchmark 提供合成或自定义测试集，分开记录冷启动与逐图耗时，导出 CSV、Markdown、逐次日志和对比器清单。
- 模型登记和「权重/模型管理」记录模型来源、目标目录及许可。下载以目标为单位锁定并暂存，校验响应长度和已登记的固定 SHA-256 后才发布。手动下载条目提供来源提示。

## 安装、配置与离线预览

- `Setup.cmd` / `Setup.ps1` 统一安装四个本地后端，分别对应 Real-ESRGAN NCNN v0.2.5.0、Anime4KCPP v3.2.0、Real-CUGAN 20220728 和 Magpie v0.13.0-preview02。`versions.json` 记录版本、下载地址和 SHA-256，默认使用固定版本。选择 `latest` 时按发布资源模式匹配，已固定的包复用清单摘要，其他包要求发布 API 提供摘要。替换前暂存并核验归档，已有安装可按安装报告中的备份路径恢复。
- 五个引擎均支持 `-DryRun`，输出输入枚举、配置来源、预计输出、原生命令参数或 ComfyUI 的 API 工作流与已应用参数。GUI 可生成当前队列项的离线预览命令。
- `Validate-KitConfig.ps1` 离线检查共享和本机配置、版本清单、Magpie 模式及 ComfyUI 预设和映射。`-Json` 输出结构化报告，退出码为 `0` 通过、`1` 有错误、`2` 严格模式下仅有警告。
- 新增 16×16 离线样图和 `examples/Preview-KitDemo.ps1`，可查看全部引擎及常用工作流的计划。中文场景配方覆盖动漫线稿、降噪、照片超分、Magpie 效果链、ComfyUI 分块精修和评测对照。安装、速查和交接文档已同步。参见 [中文场景配方](examples/RECIPES.zh-CN.md)。

## Magpie 便携隔离

- v4 的运行配置回写改为按任务创建独立便携副本。桥接仅读取现有 Magpie 配置和 HLSL 资源，在临时目录生成运行配置，沿用官方 `scalingModes` 或工具自带的备用方案。升级安装保留原配置及额外 HLSL 文件。
- 图片宿主按 1:1 显示，桥接用会话互斥锁串行化运行，并用 `Alt+Shift+Q` 和 `Alt+Shift+S` 获取原生截图。唯一窗口标题用于匹配截图归属，截图写完并通过 PNG 检查后才发布。
- 后续实际运行会按任务所有者、PID 和进程启动时间回收可证实已退出的孤儿目录。可交互桌面、窗口和显示设备仍决定渲染与截图条件。参见 [Magpie 隔离和回收边界](HANDOFF.md#magpie-隔离和回收边界)。

## 输出保护与失败恢复

- Anime4KCPP、NCNN、Real-CUGAN 使用 ASCII 相对路径和独立参数项传递原生输入，在暂存区核对退出码和图片容器完整性。Anime4KCPP 保留 `error`、`overwrite` 和 `rename` 三种策略。Real-CUGAN 在启动前检查倍率和降噪组合，并为 BMP/TIFF 暂存 PNG。
- 五个引擎检查输入与目标冲突，用已核验的暂存文件发布结果。覆盖时先在目标卷写临时文件再重命名，保留失败前已发布的结果。结构化日志记录本次路径和失败原因。
- ComfyUI 按 prompt ID 区分任务错误，WebSocket 连接中断后继续查任务历史。映射指定输出节点时，只下载该节点的结果。下载验证完成后才发布，保留旧目标并清理失败的临时文件。运行日志保留任务 ID 及错误详情。
- Benchmark 的冷启动和逐图尝试各用独立日志和暂存路径，复用评测目录时可区分新运行失败与已存在的输出。对比器支持相对于清单的图片路径，并在加载失败后保留当前可用图像。

## C# 核心加固

- `ImageComparator.cs` 将源图立即复制到自有位图并释放文件流，缩略图构建失败时回收所有已建层级。比较结果缓存最近使用的两个位图金字塔。视口限制平移边界，在极小窗口与极端图幅下保护分割线、滚轮和 ROI 裁剪。绘制按可见范围采样，文字、分割手柄和 ROI 命中范围按控件 DPI 缩放。
- `AsyncProcessRunner.cs` 分别等待 stdout 和 stderr 结束，再用无参 `WaitForExit()` 排空回调。子进程继承管道时，根进程退出后最多等待三秒再结束轮询并报告输出可能不完整。取消优先尝试终止进程树，必要时回退到根进程，并释放事件订阅和句柄。
- `ImageMetrics.cs` 对 BGRA 行和 11×11 高斯 SSIM 使用可复用行缓冲，保护尺寸、步幅、索引和统计累加。尺寸不同时仍双三次对齐至参考图，Benchmark 逐次日志列出两组尺寸和策略。MSE 为零时返回正无穷，评测报告保留 `99.99` dB 的导出约定。
