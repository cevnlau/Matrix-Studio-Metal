# Matrix Studio Metal

**源码可见 · 仅限受邀个人在本地非商业使用**　[查看完整许可](LICENSE)

如果项目权利人直接发给你这个链接邀请试用，仓库公开期间可直接下载，无需加入协作者。允许个人在本地私下修改，禁止商用或再发布修改版。

**禁止使用 Claude 或 Claude Code 处理源码**，包括通过 API、编辑器插件或第三方工具间接调用 Claude。受邀人可按[许可第二条](LICENSE)使用其他 AI 和云端工具辅助个人非商业开发。GitHub 平台例外见第四条。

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

自行发现仓库或收到他人转发的链接不构成邀请。未经授权不得商业使用或商业修改、推送改动、分发源码或安装包。仓库公开期间，[GitHub 服务条款](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service)授予的站内查看、复刻及平台内容使用等权利仍然适用。具体范围见 [LICENSE](LICENSE)。第三方组件沿用各自的[许可](THIRD_PARTY_NOTICES.md)。

Personal use and private local modifications are limited to individuals directly invited by the rights holder. Commercial use and redistribution of modified versions are prohibited. Do not use Claude or Claude Code to process any source code, including modified code, directly or through third-party tools. Other AI and cloud tools are permitted for personal, noncommercial assistance under Section 2 of the [license](LICENSE). See Section 4 for GitHub platform exceptions.
