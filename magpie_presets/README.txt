此目录保留旧版 CLI 预设。使用 Upscale.ps1 -Engine magpie -MagpiePreset 'Lanczos x2' 时，
桥接按预设名称读取本目录中同名的 JSON。

GUI 和 CLI 的 mode 选择优先读取本机 Magpie 原配置中的缩放方案，备用方案见
magpie_modes.json。family 和 effect 从本机 Magpie 的 effects 目录解析。
命令示例见 examples/RECIPES.zh-CN.md。
