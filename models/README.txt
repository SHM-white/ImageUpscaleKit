把 NCNN 模型放到这个目录。
每个模型必须至少有一对同名文件，例如：

  4x_MyModel.param
  4x_MyModel.bin

GUI 会自动扫描并显示模型名 4x_MyModel。

建议模型名中包含倍率：2x / x2 / 3x / x3 / 4x / x4。
这样“倍率=auto”时可以自动判断。

这里的权重供 Real-ESRGAN NCNN Vulkan 后端使用，模型架构需要兼容该程序。
realesr-animevideov3 按倍率查找带 -x2、-x3 或 -x4 后缀的权重对。
其他后端的权重位置和来源见 models/registry.json 及 README.md。
