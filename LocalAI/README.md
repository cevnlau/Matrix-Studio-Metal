# MSM 本地模型

应用包含 llama.cpp 的推理框架和两个独立的命令行程序。工程档案不保存模型文件。离线构建使用本目录的 Vendor/mac.zip，包含 macOS 通用框架并保留符号链接。包的 SHA-256 为 `6d0926a6684649db785268dfb855dc7ce4b9451f8f9b3a5826edc654d6e09b42`。

上游采用 [llama.cpp b13810](https://github.com/ggml-org/llama.cpp/releases/tag/b13810) 的 llama-b13810-xcframework.zip，原始压缩包 SHA-256 为 `5992300c92f78d69cf1c05494ae493a94dbf2fe27c8d2be98c5ba4be109385be`。仅提取 macos-arm64_x86_64 下的 llama.framework，使用 ditto 保留框架结构。许可见 Vendor/LICENSE.llama。

## 数据流

1. 选择可信 GGUF 指令模型。使用 macOS AppKit 的「AI → 本地模型…」下载、导入、切换或移除本机副本。模型存放目录为 ~/Library/Application Support/MSM Personal/Models。启动应用不加载模型，用户触发任务时才启动推理进程。
2. 反推和验证保留单字母工具选择。建表使用 msm-infer 的 formula-tool 模式，模型按受限 JSON 语法发出指令。FormulaCLI 与 msm formula 共用端口快照、局部读取、CLI 建表和 Metal 试算。模型收到部分表格数据，最多调用四轮，无法执行 Shell 或写入工程。输入变更时丢弃旧结果。新建表格需要用户点击「应用」。
3. 反推通过共用的 trace request 处理器发出版本凭据。msm-reconstruct 是独立数值工具，读取管道中的只读计算快照。next 可选 direct 或 joint，final 可选 analytic、checked 或 replay。返回的表格数组经 trace write 处理器校验。分析对象是局部直接去向或模型输出。词库范围内的匹配需要最终概率一致。未识别结构保留未判定。
4. 实时验证使用 ValidationComponent。验证配置经副本试算和 validation set 处理器绑定。默认关闭自动运行。自动运行只在暂停时触发，手动绑定优先。生成样本通过输入变换探测输出，标签需由用户提供。无参照时不报告准确率。
