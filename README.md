# Matrix Studio Metal

**邀请制私有仓库** · 仅限获邀者本人在本地非商业使用。请勿复刻、推送或再分发。

**在 Mac 上用表格搭建神经网络，沿连线查看每一步的计算。**

MSM 把输入、权重、运算和输出放在同一个工作区。选中一个单元格可以查看它的来源、参与的公式和下游影响。训练时可以同时观察权重、梯度与 Loss，也能用另一组固定输入检查模型的预测。

**Personal · 1.6.53**　[个人非商业许可](LICENSE) · [操作说明](README.txt) · [CLI 手册](Docs/MSM-CLI.md) · [网络插件](Docs/神经网络插件.md)

## 从一个例子开始

1. 在「文件 → 示例工程」中打开「升维与还原」。选中结果格，沿连线检查输入和权重。
2. 点「训练 1 步」，切换数值变化、梯度强度和反推来源，观察同一个格子。
3. 用 ⌘L 查看完整训练历史，滚轮缩放、拖动平移、悬停查原值。按 ⌘J 可在实时验证中单独设置试算输入。
4. 在「表格 → 连接组 Skill 库」查看一维卷积、门控循环、交叉注意力、图消息传递或扩散单步示例。

## 本地构建

需要 Apple Silicon、macOS 15 或更高版本和 Apple 开发工具。建议安装完整 Xcode。原生界面使用 AppKit，计算使用 Metal。仓库含本地推理框架，构建无需下载大模型。

```sh
zsh build.sh
open "dist/Matrix Studio Metal Personal.app"
```

首次构建会生成本地文件 `.local/ArchiveMaterial.swift`。**请将它和自己的工程分别妥善备份，不要提交到版本库。** 同一个目录内再次构建会继续使用它。丢失此文件会影响后续重新构建的应用读取已有的受保护存档。程序内置的格式保护不能替代个人加密或访问控制。

此源码版单独使用自己的应用标识、恢复目录及 CLI 通道。可打开随附的教学示例和旧版 v1 / JSON 工程。正式版、预览版和独立构建的 v2 受保护工程不能直接互读。请用工程副本操作，勿覆盖原件。个人开发环境不包含内部的验收档案及截图，部分开发自检依赖这些材料。

## 可选功能

- [本地语言模型](LocalAI/README.md)使用兼容的 GGUF 模型。模型文件需自行准备。打开大模型时只读取画面需要显示的切片。
- [扩散推理](LocalAI/Diffusion/requirements.txt)需本机 Python 环境及兼容的 SD 1.5 模型。在扩散预览中选择安装了[依赖项](LocalAI/Diffusion/requirements.txt)的 Python 解释器，再加载模型目录。可选的默认解释器位于 `~/Library/Application Support/MSM Personal/DiffusionRuntime/bin/python3`。
- 从应用「AI」菜单复制 CLI 命令前缀，关联对应的进程和工程。用 `loss --offset 0 --limit 1024` 读取首批记录，或用 `loss export` 导出全程 CSV。

## 使用许可

本项目仅授权受邀且仍有访问权限的个人在本地非商业使用和私下修改。禁止商业使用、商业修改、再发布修改版，以及将源码交给第三方云端服务处理。平台已有授权与适用法律的例外见 [LICENSE](LICENSE)。第三方组件沿用各自的[许可](THIRD_PARTY_NOTICES.md)。

Access is by individual invitation only. Personal, local, noncommercial use and private modification are allowed while authorized. No forks or pushes without written permission. No commercial use, redistribution of modified versions or third-party cloud processing of source code. See the [license](LICENSE) for scope and platform exceptions.
