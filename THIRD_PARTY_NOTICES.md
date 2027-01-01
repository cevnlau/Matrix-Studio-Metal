# 第三方组件

| 组件 | 范围 | 许可 |
| --- | --- | --- |
| [llama.cpp b13810](https://github.com/ggml-org/llama.cpp/releases/tag/b13810) | 本地 GGUF 推理与模型读取使用的 macOS 框架。仓库中的 `LocalAI/Vendor/mac.zip` 保留上游二进制和头文件，去除 macOS 的文件元数据。 | [MIT 许可全文](LocalAI/Vendor/LICENSE.llama) |

MSM 的个人许可不改变上述组件的独立授权。随应用分发的框架许可由构建脚本复制到应用资源中。

[扩散推理依赖](LocalAI/Diffusion/requirements.txt)须另行安装，遵循各自许可。项目不附带外部语言模型或 Stable Diffusion 模型文件。使用者自行选择获得授权的模型，遵守其模型卡和许可条件。示例中的小规模教学参数不代表任何同名商业模型的权重。
