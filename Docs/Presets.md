# Matrix Studio Metal · 表格预设库

在画布中创建新表时，可以选用现有运算或自定义预设。应用会复制表格设置并分配独立内部标识，预设不保留来源连接。由端口拖线创建时，画布会接上本次指定的来源。删除预设不会删除已创建的表格，修改表格也不会回写预设。

## 通过 CLI 管理

先启动 MSM 并开启 CLI 连接。多进程时，在命令前添加 `--pid` 选定进程。下列命令的 `ID` 使用 `preset list` 返回的 `presets[].id`。内置项使用稳定的 `builtin.运算名`，自定义项使用 UUID。`TABLE_ID` 始终使用 `graph` 中的整数 ID。

| 命令 | 结果 |
| --- | --- |
| `msm preset list` | 列出内置项和自定义项，含运算、尺寸和端口名称。 |
| `msm preset show ID` | 读取完整预设，含公式和已保存的初始值。 |
| `msm preset create JSON` | 创建自定义预设。也可使用 `-` 从标准输入读取 JSON 对象。 |
| `msm preset from TABLE_ID [NAME]` | 从当前项目复制一张表，可另起名称。权重表会复制此刻的完整权重。 |
| `msm preset insert ID X Y` | 在当前项目的指定画布坐标实例化，并定位新表。 |
| `msm preset delete ID` | 删除一项自定义预设。内置项只读。 |

~~~sh
msm preset create '{"name":"双路门控","op":"formula","rows":3,"cols":2,"formula":"silu(A)*B","ports":["门值","特征"]}'
msm preset create '{"name":"单位矩阵","role":"weight","rows":2,"cols":2,"values":[1,0,0,1]}'
msm preset list
msm preset show builtin.lookupRows
msm preset insert builtin.lookupRows 320 120
~~~

`op` 和 `role` 二选一，取值见 `msm ops`。行列数默认 3 × 2，取值范围 1 至 4096，单表最多 200 万格。对于结构化运算，实际输出尺寸由来源推导。`rowNames` 和 `columnNames` 是可选名称数组。`input`、`target`、`weight` 可用 `values` 按行给出全部有限数值，未指定时输入和目标为零，权重按实例标识初始化。`scale` 接受 `factor`。

自由公式表使用 MSM 表达式解析器。`formula` 默认为 `A[i,j]`，`overrides` 中每个键是从零开始的行列位置，例如 `0,1`。`ports` 必须与实际引用的端口逐个对应且不重复，例如公式引用 A 和 C 时，两个显示名依次代表 A 和 C。端口名只改变显示，`graph` 同时返回 `ports` 与计算绑定 `bindings`。公式不会执行脚本、访问文件或调用外部命令。

## 存储与隔离

应用按当前用户将自定义预设保存在 `~/Library/Application Support/MSM Personal/Presets-v1.json`，最多 256 项、32 MiB。预设库独立于 `.msm` 项目。项目保存实例本身，因此在另一台机器上打开项目无需对应的预设库。

预设库仅使用固定文件名。应用通过目录锁和原子替换避免同时写入，拒绝用户指定的文件路径、符号链接或格式损坏的预设库。测试进程使用 `--verify` 或 `MSM_QA=1` 时，预设库位于该进程专用的临时目录，测试不访问正常预设。
