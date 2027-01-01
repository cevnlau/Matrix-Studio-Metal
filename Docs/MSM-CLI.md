# Matrix Studio Metal 1.6.53 · AI 实时接口

从 MSM 系统菜单「AI → 复制 CLI 命令」取得带进程号和工程标识的命令前缀。应用内置的工具位于 Contents/MacOS/msm。下文的 msm 可替换为该前缀。命令传递 JSON，不在应用中执行脚本。

## 编辑期间的数据一致性

界面修改已有表格并在后台重算时，`state.updating` 和 `state.busy` 同时为真。读取的图结构、表值与梯度仍属于上一次成功计算。导出、执行编辑、写入反推报告和切换工程会返回 `busy`。等 `updating` 变为假后，重新读取状态和版本再提交。重算失败或取消时，状态可能回到原版本。`state.pending` 仍表示缺少输入的表。

## 同一进程的多窗口

先执行 `msm sessions` 确定应用进程，再执行 `msm --pid P windows` 查看工程窗口。列表中的 `window` 是窗口号，`project` 是当前工程 UUID，`active` 标记当前主窗口。窗口类型 `kind` 分为工程 `project`、模型 `model`、启动页 `welcome`。缩小或后台训练的工程仍可通过对应标识访问。

    msm --pid P windows
    msm --pid P --project UUID status
    msm --pid P --window N graph
    msm --pid P --window N --project UUID --revision R --step S validate --strict -

单个窗口仍可省略目标。多窗口时请用 `--project UUID` 或 `--window N`，否则返回 `multiple_windows`。同时给出两个标识时，必须指向同一工程窗口。编辑脚本建议固定工程 UUID 并检查版本和训练步数。窗口号可能被系统复用。窗口关闭或工程切换后收到 `stale_window` 或 `stale_project` 时，请重新查询并核对目标。

CLI 的 `new` 和 `open` 沿用在指定窗口切换工程的操作，完成后请从返回的 `state` 获取新工程 UUID。文件已由另一窗口打开时，`open` 返回 `already_open`，请改用已打开该文件的窗口。GGUF 模型窗口支持查询 `status` 和 `resources`。工程编辑与训练命令请指定 MSM 工程窗口。

## 连接正在运行的项目

    msm sessions
    msm status
    msm graph
    msm table 3 0 100
    msm cell 3 1 1
    msm select 3 1 1
    msm mode gradient
    msm mode none
    msm flow
    msm flow on
    msm flow off

flow 读取当前图的逐端口流量，on 或 off 只切换显示，独立于 mode，不修改项目修订号、模型、步数或存档。返回 enabled、unit（uniqueFloat32PerPort）和 edges。每个已连端口一项，source、target 是表 ID，port 是从 1 起的接收端口。cells 表示单次前向对该线引用的不同源格数，bytes 等于 cells × 4。重复词或公式重复读同一格只计一次，不同端口各计一次。组总览把同一方向的跨组端口相加。kind 为 forward、preparation（输入准备）或 pending（待连线）。后两种不计数值载荷。此统计不包含反向梯度或硬件带宽。

state.running 标记连续训练状态，state.background 标记工作室是否处于隐藏、最小化或收起状态。用 train pause 或 train start 控制连续训练。

普通工程可用 msm mode none 仅显示原值并收起图例，切回 msm mode change 恢复数值变化。显示模式不修改权重或训练进度。

sessions 列出 PID，多窗口进程并存时用 msm --pid 1234 status。返回 ok、state 和命令数据，错误返回非零退出码和 code、error。图结构中的 id、sources 和 ports 给出内部标识、上游来源和端口名称，缺线为 null。id 是稳定的正整数，不代表执行顺序。行列和端口从 1 开始，table 的 offset 从 0 开始，按行展开，每页最多 4096 项。cell 返回本格值、变化、梯度和前 4096 个直接来源。mode 取 change、gradient、recovery。

    msm issues
    msm inspect
    msm reveal 3
    msm fit

issues 列出阻塞表、端口、上游和原因，inspect 同时打开连线检查器。reveal 能直接定位尚未得到结果的表。在「窗口 → 连线检查器」或按 ⌘I 打开检查器。收起时仍会更新待连数量，再次执行 inspect 会展开原窗口。左右吸附不改变工程内容或 inspect 返回的窗口号。

## 新建与重开工程

直接启动时，status 的 state.choosingProject 为 true。先用 new 或 open 选择工程，再读取最新 status 和 graph。主窗口的启动面板显示时可查 status、resources，也可使用 viewer。其他工程操作返回 no_project。成功打开的工程与应用中成功读取的 GGUF 共用本机「最近打开的文件」列表。点模型记录回到推理界面，工程保存位置保持不变。CLI 的 export 导出副本，不切换当前工程，也不清除手动保存提示。应用正在确认关闭或切换工程时，只开放 status 和 resources，其余请求返回 busy。等待用户完成选择，再读取当前工程与版本。

    msm new "字向量试验"
    msm export "字向量试验.msm"
    msm open "字向量试验.msm"

在指定的运行实例中切换工程。连续训练时先用 train pause，忙碌、损坏存档及失效的条件写入都会被拒绝。open 只载入 .msm 副本，后续修改通过自动保存或显式另存。项目标识变更后要重新读 status。切换前若有表格、词表或图表，应用在用户的 Application Support/MSM Personal/Workspace/CLI Backups 内保存一份独立存档，返回 backup 路径。可立即用 undo 返回，也可稍后用 open 打开备份。备份不自动清理。

## 词表和行列名

    msm words
    msm words '["它","是","新","一","代"]'
    msm labels 23 '{"rowNames":["语义","位置"],"columnNames":["它","是","新","一","代"]}'

words 数组从词号 0 开始，顺序决定映射。上例用于新项目，请勿拿五个词替换已有大词表。一至 128 字的词条不重复，最多 4096 项。词表长度需与相应的查表权重词轴、文字模型输出一致。替换不会重排权重或自动改写模型词号，已有原文和词号不匹配会整批失败。只为补中文表头时用 labels，避免改变训练语义。标签按逻辑行列顺序写入，可只传一轴、用空字符串保留自动名称、用空数组清除此轴。词库绑定的词条轴自动显示词号、词名。

自定义词库可包含多字词。输入原文时优先选取能让后文完整切分的较长词。例如词表为「杯子、很、大」时，「杯子很大」会得到 0、1、2。未收录的单字「杯」仍不能独立使用。已有词号能拼回原文时保留原切分。双层示例仍按双字优先匹配。

支持标准输入和多表事务。可在 add 里直接带 rowNames 和 columnNames，也可把下列动作交给 validate -、apply -。ID 来自 graph。

    [{"action":"words","words":["它","是","新"]},
     {"action":"labels","id":23,"columnNames":["它","是","新"]},
     {"action":"labels","id":35,"rowNames":["语义","位置"]}]

## 全表与训练差值

    msm table 23 --all
    msm table 23 --export before.json
    msm train step
    msm table 23 --diff before.json
    msm table 23 --export after.json
    msm table 23 --export after.csv
    msm diff before.json after.json --all

单次请求捕获同一步的完整数据，不按分页拼表。JSON 快照含 format、state、id、op、name、rows、cols、total、行列标题，以及按行排列的 Float32 数值 values。gradients 和 changes 在无数据时省略。Softmax 接概率交叉熵时，若个别概率的梯度超出 Float32，JSON 中对应项为 null，CSV 中该项为空，分数梯度照常提供。CSV 为 UTF-8，列为 step、row、col、rowName、columnName、value、gradient、change，未知量留空。两种导出均是明文数据，不覆盖已有文件。快照与 .msm 工程用途不同，不能用于恢复训练。

--diff 比较当前表与之前的 JSON，diff 可以在应用关闭后比较两份 JSON。两者都要求来自同一项目会话、表 ID、运算和尺寸。重开工程会产生新的会话。比较值为后值减前值，所有格都参与统计，返回增加、减少、不变、平均绝对差、最大绝对差和最大位置。cells 默认按行给出前十个变化格，truncated 表示是否截断。附加 --all 输出全部变化格，坐标从 1 起。训练中的实时比较可用 --step 固定观察步数。

## 布局校验

    msm layout
    msm layout --strict
    msm validate
    msm validate --strict '[{"action":"move","id":23,"x":520,"y":335}]'
    msm apply --strict '[{"action":"move","id":23,"x":0,"y":320}]'

layout 检查当前工作区。validate 返回候选图的数值与布局，省略编辑数组可复查原图。layout.clear 表示是否无重叠，count 为重叠对数，overlaps 最多列 256 对，含表 ID、图表 key 或组号，以及交集 x、y、width、height。按明细工作区上的实际卡片边界计算，包含当前折叠状态和显示方向，排除阴影、连线和有意包住成员的组背景。只触边不算遮挡。默认保留允许叠放的工作流，追加 --strict 时重叠返回 layout_overlap 和非零退出码。严格提交失败不改动项目。修复多处遮挡时一次提交所有位置。

## 读取系统资源

    msm resources
    msm watch resources 1000 5

resources 对象包含 cpuPercent、appCPUPercent、gpuPercent、cores、memoryUsedBytes、memoryTotalBytes、appMemoryBytes、metalAllocatedBytes、metalRecommendedBytes、device 和 thermal。watch 的参数依次是毫秒间隔与次数，逐行输出 JSON。两项 CPU 都以所有逻辑核合计为 100%，需要两帧，首帧或读取失败返回 null。gpuPercent 表示当前 Metal 设备的整体使用率，范围为 0 到 100。后台取样，首帧、数据超过两秒或设备不提供读数时返回 null。metalAllocatedBytes 只统计 MSM 的 Metal 分配量。500 毫秒内复用上次采样。thermal 返回 normal、fair、serious、critical 或 unknown。

整机内存估算使用匿名驻留页、有线页和压缩器占用页，扣除可清除页。MSM 使用进程物理占用。Metal 两项分别为已分配字节与建议工作集上限。统一内存下几项会重叠，不可相加，也不能据此推算 GPU 忙碌率。

## 先试算，再整批提交

在「升维与还原」示例中，A 接权重表 2，B 接输入表 1。下面增加一张自定义公式表，并把激活表 4 的输入换成它。

    EDITS='[{"action":"add","id":7,"name":"自定义投影","op":"formula","formula":"sum(A[i,k]*B[k,j])","rows":5,"cols":2,"sources":[2,1],"x":607,"y":570},{"action":"connect","id":4,"port":1,"source":7}]'
    msm validate "$EDITS"
    msm apply "$EDITS"
    msm reveal 7
    msm undo
    msm redo

validate 仅计算候选图，查看 candidate.loss、pending 和 ready。apply 在主线程中统一提交，按整批撤销；也可以将 JSON 数组传入 msm apply - 的标准输入。每批最多 256 项。形状冲突、循环、错误公式和非有限数值会拒绝整批。允许未接完的工作区。更换输入保留历史，改变训练路径或权重会在下一个提交步标出分段。跨进程并发时请使用条件写入。

    msm --pid 1234 --project '<status 返回的 project>' --revision 17 --step 150 set 1 1 1 0.65

project 在切换项目时更新，revision 跟踪编辑，训练步另由 step 计数。如果其他操作已修改目标，重新读取 graph，核对之后再提交。修改训练中的项目会丢弃尚未提交的旧步计算，训练图仍就绪时自动继续。训练步已经合并为单独一次撤销，连续训练重启后如需撤回上一次编辑，先暂停并撤销这段训练。超时不能证明操作未执行，先检查状态和目标值。

## 编辑动作

运行 msm help 读取 JSON 参数示例，msm ops 读取当前支持的运算和端口。msm call - 接受一份原始 JSON 请求，如 {"command":"cell","id":3,"row":1,"col":1}。

| 动作 | 字段 |
| --- | --- |
| add | id、name、op、x、y。起始表可给 rows、cols、values。公式表给 rows、cols、formula。sources 按端口顺序填写来源表的 id或 null |
| transform | id 和 transform 对象，替换窗口、拼接、切片、按轴归约、前 K 项或分批矩阵乘法的配置 |
| set、values | id 和 row、col、value 或完整 values 数组，仅输入、模型参数和目标表 |
| connect、disconnect | id 是接收表，port 是输入端序号，connect 还需 source |
| formula、override | 自定义公式表 id 和 formula。override 另给 row、col，formula 填 null 清除单格覆盖 |
| resize、rename、move、color | id 另配 rows 与 cols、name、x 与 y 或 color。颜色可用 default、gray、purple、blue、cyan、green、yellow、orange、pink |
| group、groupName、groupColor、ungroup | id 为组号。新组需 name 和 members，可选 color。组名与组色分别使用 name 和 color |
| assign、remove | id 为内部标识。assign 用 group 指定组号或 null 移出。remove 移除表和对该表的依赖 |
| schedule | rounds 和 stepsPerRound 设定连续训练更新预算。以 rounds 为 null 清除 |
| rate、goal | 用 value 设置学习率或目标，goal 可用 null 清除 |

## 组合运算与滑动窗口

从 1.6.47 起，可把卷积拆为取窗、矩阵投影、广播、相加和激活。用 `msm ops` 查看当前安装的运算。支持配置的项返回 `transform` 默认值。标有 `requiresSize` 的项在建图时须指定 `rows` 和 `cols`。用 `msm validate` 检查 `candidate.shapes`，键是已计算表的 ID 字符串，值为 `[行数,列数]`。未接通的表查看 `pending`。提交后 `graph` 返回实际尺寸、取值规则 `rule` 和适用的 `transform`。`cell ID 行 列` 里的 `sources` 给出来源格，补零位置没有来源格。

| 运算 | 来源与配置 | 结果 |
| --- | --- | --- |
| `window` | 一张表，按轴取窗 | 行按通道和窗口内位置排列，列按窗口序号和样本排列 |
| `concat` | A、B 和 `axis` | 沿指定轴先 A 后 B，另一轴长度须相同 |
| `reshape` | 一张表，最外层指定 `rows`、`cols` | 按行展开后逐行填入，格数不变。互换行列用已有 `transpose` |
| `broadcast` | 一张表，最外层指定 `rows`、`cols` | 仅长度为 1 的轴可扩展。反传时各副本的梯度求和 |
| `slice` | 一张表，`axis`、`start`、`length` | 从第 `start` 项开始取 `length` 项，位置从 1 起 |
| `sumAxis`、`meanAxis`、`maxAxis` | 一张表和 `axis` | 将该轴压成长度 1，依次求和、平均或最大值。最大值并列时取首个 |
| `batchMat` | A、B 和 `batches` | 两张表各沿行分为等高的批次，逐批做 A × B，再按行堆叠。A 的列数等于每批 B 的行数 |
| `sigmoid` | 一张表 | 逐格计算 1 / (1 + exp(−x)) |
| `topK` | 一张表，`axis` 和 `length` | 沿该轴将每组最大的 `length` 项标为 1，其余为 0，并列优先靠前的项。离散掩码不传梯度 |
| `selectMask` | 三张同形表，依次为掩码、真值、假值 | 1 取真值，0 取假值。掩码可用未取样的普通 0/1 输入或目标表，也可用 `topK` 的输出 |

有轴的运算使用 `"axis":"rows"` 或 `"axis":"columns"`，默认沿行方向。`start`、`length`、`batches` 默认 1。配置必须放进 `transform` 对象。修改已有配置时用 `{"action":"transform","id":2,"transform":{"axis":"rows","width":2,"causal":true}}`，整份替换，未填字段恢复默认值。调整重塑或广播的目标尺寸用 `resize`。新旧形状不相容时，可将相关修改放在同一批次试算。

### 滑动窗口的取值顺序

`window` 默认 `channels=1`、`width=2`、`stride=1`、`dilation=1`、`left=0`、`right=0`、`causal=false`。正整数配置为 1 到 4096，显式补零为 0 到 4096。因果模式 `causal=true` 自动在左侧补 `(width−1)×dilation` 个零，不能再设非零的左右补零。需要双侧补零时用非因果模式设置 `left` 与 `right`。

沿所选轴将输入均分成连续的 `channels` 段，每段长度为 L。另一轴的 B 项是独立样本。有效跨度为 `(width−1)×dilation+1`。窗口数 P 为 `floor((L+左补零+右补零−有效跨度)/stride)+1`，至少要放下一个窗口。输出为 `(channels×width) × (P×B)`。同一位置的 B 个样本相邻，重叠窗口的梯度会累加回同一个源格。用同一张权重表左乘这个输出，所有位置和样本共用权重。

### 可以直接试算的两列样本

以下示例使用空白工程。每列是一条独立序列。运行前用 `msm windows` 确认窗口，多开时为每条命令指定 `--pid P --project UUID`。

    EDITS='[
      {"action":"add","id":1,"name":"输入","op":"input","rows":3,"cols":2,"values":[1,4,2,5,3,6],"x":0,"y":0},
      {"action":"add","id":2,"name":"宽二窗口","op":"window","sources":[1],"transform":{"width":2,"causal":true},"x":0,"y":320},
      {"action":"add","id":3,"name":"共享卷积核","op":"weight","rows":1,"cols":2,"values":[0.25,0.5],"x":760,"y":320},
      {"action":"add","id":4,"name":"投影","op":"mat","sources":[3,2],"x":0,"y":640},
      {"action":"add","id":5,"name":"按样本还原","op":"reshape","rows":3,"cols":2,"sources":[4],"x":0,"y":960},
      {"action":"add","id":6,"name":"目标","op":"target","rows":3,"cols":2,"values":[1,4,2,5,3,6],"x":760,"y":960},
      {"action":"add","id":7,"name":"损失","op":"mse","sources":[5,6],"x":0,"y":1280}
    ]'
    msm validate "$EDITS"
    msm apply "$EDITS"
    msm table 2
    msm cell 2 1 4
    msm table 3
    msm train step
    msm table 3

第 2 张表的第一行为 `[0,0,1,4,2,5]`，第二行为 `[1,4,2,5,3,6]`。第一行第 4 列取输入第 1 行第 2 列。训练前的第 5 张表按行读作 `[0.5,2,1.25,3.5,2,4.25]`。核对训练前后的第 3 张表，可以看到两个共享参数的梯度和更新。

## 公共验证组件

在「窗口 → 实时验证」点滑杆按钮可以编辑同一份配置。先执行 graph 读取当前项目的表 ID。以下示例使用「升维与还原」，其他项目按实际连线指定 ID。

    msm validation show
    msm validation preview '{"input":1,"output":4,"target":5,"source":"training","labels":"rows","metric":"mse","view":"bars"}'
    msm validation set '{"input":1,"output":4,"target":5,"source":"training","labels":"rows","metric":"mse","view":"bars"}'
    msm validation open
    msm validation read '{"column":1}'
    msm validation read '{"source":"validation"}'
    msm validation read '{"source":"custom","values":[0,0,0,0,0,0],"targets":[1,1,1,1,1,1,1,1,1,1]}'
    msm validation close
    msm validation reset

preview 只试算，set 校验通过后写入当前项目，可撤销。保存或导出 .msm 会带上配置。show 返回 binding、stale、open、hasSample 和可用时的 config。reset 清除自定义绑定，恢复自动识别。open 和 close 只控制浮窗。preview、set 和 read 可用 - 从标准输入读 JSON。写入时可加 --project 和 --revision 防止改错窗口。

| 字段 | 取值 |
| --- | --- |
| input、output | 必填。输入为数值或词号表，输出为它下游的计算表。 |
| target | 可选。独立目标表，双层文字模型也可使用自动配置给出的逐词标签表。 |
| source | 默认 training。提供 sampleValues 时默认 validation，优先取绑定的固定输入，未配置时沿用训练设置的验证样本。仅 read 可用 custom，按行给 values 及可选 targets，不写回。 |
| labels | rows 使用行名，缺失时用行号。indices 固定行号。words 使用行数相符的项目词库。 |
| view | 默认 bars。heatmap 显示全表。probability 按列降序，要求各项在 0 到 1 之间，列和与 1 的差小于 0.001。 |
| metric | 默认 none。mse、mae 需要同尺寸目标。accuracy、crossEntropy 接受每列一个从 0 开始的类别号或独热目标。交叉熵使用概率和自然对数。 |

read 默认返回最后一列，column 从 1 起。report.values 和 labels 保持原始行序，order 为显示顺序中的行号，从 1 起。分类的 targetID 从 0 起。score 覆盖整张输出，准确率范围为 0 到 1。无指标或自定义试算省略目标时 score 为 null。loss 为模型本身的损失，只运行输出支路时可为空。自动模式下，词模型可直接读概率和准确率，其他模型返回训练和验证损失。

只需在绑定变化时重新配置。训练更新、表格改名和拖动保持有效。相关结构变化时 stale 为真，此时 read 拒绝使用旧绑定。请重新执行 graph、preview 和 set。验证和训练共用应用内的前向计算，CLI 不接收代码，也不需要由外部模型逐步写入预测值。

### 独立试算输入与算式直读

按 ⌘J 打开实时验证设置。先在「表格绑定」选择实际试算输入及下游输出。「固定样本」保存独立输入，选填对应目标，默认显示「验证样本」。若训练的 Loss 支路没有经过这张输入表，无需为验证修改连线。需要评分时绑定目标表、选择指标并填写固定目标。临时试算缺省目标时不算分。

下例假设试算输入是表 6，有左数、右数、运算编号三个值。输出 7 有答案或商、余数、无效三项。请先按当前图调整 ID。仅输出时可以省略目标、指标与 sampleTargets。

    msm validation preview '{"input":6,"output":7,"sampleValues":[8,4,3],"arithmetic":{"mode":"values","operators":[0,1,2,3],"answer":1,"quotient":1,"remainder":2,"invalid":3}}'
    msm validation set '{"input":6,"output":7,"target":8,"metric":"mse","sampleValues":[8,4,3],"sampleTargets":[2,0,0],"arithmetic":{}}'
    msm validation read '{"source":"validation"}'
    msm validation read '{"source":"custom","values":[8,0,3]}'

operators 按加减乘除顺序列出四个不同整数，默认 0 到 3。values 模式按行从 1 数输出格，classes 模式从 1 数列，返回该列最大值对应的行号（从 0 起）。默认第 1 项为答案或商，第 2 项为余数。可选的 invalid 必须是独立输出项，值达到 0.5、未知操作或除零都单列无效。省略 arithmetic 关闭算式读数。

report.equation 显示模型实际预测，包含 text、invalid 和适用的 answer 或 quotient、remainder。report.fixedLoss 是训练设置的固定验证 Loss，report.score 是本次试算评分，独立只读支路的 report.loss 为空。结果来自只读快照，训练期间 report.step 可能早于响应的 state.step。按 report.step 查对应历史。指定 --step 或提交 set 时，若计算期间训练步改变则拒绝写入并提示重试。

## 训练与导出

    msm rate 0.01
    msm schedule 3 50
    msm goal 0.1
    msm train step
    msm train start
    msm watch 500 6
    msm train pause
    msm loss
    msm loss --offset 0 --limit 1024
    msm loss --from 1000 --to 1999
    msm loss export "/本机路径/完整损失.csv"
    msm export 试验副本.msm

### 按步查阅 Loss

`msm loss` 返回最近最多 4096 个实测点，`historyCount` 表示当前工程的完整条数。指定 `--offset 0` 从最早一条开始，下一页沿用返回的 `nextOffset`，为 null 时读完。`--limit` 可取 1 至 4096。单独给 limit 返回最近 N 条。`--from` 和 `--to` 按真实步号筛选，含两端，从区间首条开始。`total` 是筛选范围内条数，`offset` 是该范围内从零计的记录序号。旧档可能缺步，不能把序号当作步号。

`points` 的 step 对应累计优化步，0 为初始观测。train 与 validation 保留原始测量值，未验证时为 null。更换训练或验证样本只更新当前试算，下一次提交才入历史。重新接入损失计算路径或手动修改权重后，`boundaries` 给出首个生效步号和变更原因。`gaps` 给出本页缺失步号的闭区间。CLI 的 state 仍然返回当前读数，编辑后可能与同一步的历史值不同。

`msm loss export FILE.csv` 用首个响应锁定工程、修订号和最后步号，在 CLI 端分页导出。新产生的训练步不加入本次文件。切换工程或修改配置时停止，拒绝覆盖。列为 step、train、validation、boundary、gapFrom、gapTo。无验证值保留空列。分段写在生效的首条，缺口写在其后第一条记录。末尾缺口见导出响应 trailingGap。存档兼容性见「MSM 存档 v2」。

msm schedule 3 50 表示 3 轮，每轮在当前项目上提交 50 次参数更新。msm schedule off 恢复不限步数。每项范围 1 至 999999，总步数小于十亿。status 的 state.schedule 包含 rounds、stepsPerRound、round、completed、total，不限时为空。未完成可暂停续训，完成后重新开始会重新计数。单独执行 train step 只增加全局步数。

watch 按毫秒轮询同一个进程，每行一个 JSON；去掉次数会持续输出。loss 返回历史步号、训练和验证损失。目标值仅作参考。export 从运行内存生成含权重、连线和训练记录的快照，由 CLI 写入指定新文件，拒绝覆盖。

## 语料、查看器和当前选择

    msm corpus pack corpus-demo/manifest.json 实验.msmc
    msm corpus check 实验.msmc
    msm corpus list 实验.msmc
    msm corpus get 实验.msmc train-001
    msm corpus unpack 实验.msmc 素材副本
    msm viewer open 实验.msmc train-001
    msm viewer status
    msm viewer play
    msm viewer pause
    msm viewer select validation-001
    msm viewer close
    msm viewer show

打包、校验、列举、读取和解包均可离线进行。打开语料库后，查看器按 ID、正文或向量名称筛选。status 包含文件、选中 ID、分区、记录数、向量名和播放状态。切换样本会停播。浏览和预览不会写入训练项目。

在升维示例中让输入表 1 接收 3×2 输入，目标表 5 接收 5×2 标签。

    msm corpus preview @ '{"1":"vector:input","5":"vector:label"}'
    msm corpus use @ '{"1":"vector:input","5":"vector:label"}'
    msm corpus use 实验.msmc train-001 '{"1":"vector:input","5":"vector:label"}'

@ 读取查看器选中的记录，并核对文件内容与选中 ID。文件已替换时需重新打开。train 只替换指定输入和目标，未指定的表保持原样；validation 需要整套输入和目标，使用独立验证通道，不参与梯度。test 只允许 preview。use 完成后用 train step 做一次更新，连续训练中会自动接续。一次 use 只送入一条样本。

vector:名称 按行展开，元素数需等于目标格数。image 取首帧、按方向校正，调整为目标尺寸的灰度值。audio 取单声道波形并重采样至目标长度。text 按当前项目词表编码，双层示例优先匹配双字词，text.input 和 text.target 分别去掉末字和首字。双层示例用 {"1":"text.input"} 或 {"1":"vector:tokens"} 给出 N+1 个词号的对应文本或向量，自动同步交叉熵所连接的右移目标。语料结构参见《MSM 语料格式 v1》。

## 插件和内置运算

    msm plugin list
    msm plugin enable ID
    msm plugin disable ID
    msm plugin reload

先在可编辑的工程窗口执行 `plugin list`。将 `ID` 换成返回的 `plugins[].id`。插件可提供连接组和网络示例。启用或重载后用 `skill list` 查可用的条目，再用 `skill show ID` 查看具体表格和连接。算子随应用编译，使用 `ops` 查询本版本的端口与配置。

`plugins` 中每项含 `id`、`name`、`version`、`api`、`enabled`、`loaded`、`diagnostic`、`skills` 和 `dependencies`。`enabled` 表示启用设置，`loaded` 表示实际装载状态。无法加载时核对单项的 `diagnostic`、依赖列表和顶层 `diagnostics`。顶层 `operators` 列出当前算子。

## SD 1.5 工程画板

使用当前版本自带的 msm 和独立工程的进程号。多窗口时附加 `--project UUID`。在可编辑工程内确认 `msm.diffusion` 已加载，`capabilities` 包含 `sd15.diffusers.v1`。打开路径后，`state.kind` 为 `diffusion`。原工程处于保护状态。返回后再执行工程编辑、插件启停和训练。

    msm plugin list
    msm diffusion open
    msm diffusion load "/本机路径/SD-1.5-fp16"
    msm diffusion status
    msm diffusion run "A lighthouse on a rocky island" --steps 20 --seed 2026 --guidance 7.5 --negative "text, watermark"
    msm diffusion status
    msm diffusion show 10 estimate
    msm diffusion save "/本机路径/第10步估计.png"
    msm diffusion show 20 final
    msm diffusion save "/本机路径/灯塔.png"
    msm diffusion input "/本机路径/灯塔.png"
    msm diffusion status
    msm diffusion run "A lighthouse at sunset" --steps 12 --strength 0.5 --seed 2026
    msm diffusion status
    msm diffusion show 6 final
    msm diffusion save "/本机路径/黄昏.png"
    msm diffusion noise --steps 3 --seed 42
    msm diffusion status
    msm diffusion show 2 noise
    msm diffusion clear-input
    msm diffusion hide

`load / input / run / noise` 为异步操作。上面每个 status 都要轮询到 `diffusion.busy=false`，确认 `failed=false` 后再继续。用 `diffusion stop` 取消任务，已完成的步骤保留。hide 仅返回工程。下一次打开同一会话可继续回看。切换工程或开始新一轮生成会清空结果，先导出所需 PNG。路径必须以 .png 结尾，CLI 不覆盖已有文件。

`configured` 表示已选择解释器，`ready` 表示权重检查通过，`device` 是 MPS 或 CPU。使用本地标准 SD 1.5 的 Diffusers 目录、CLIP 分词器、文本编码器、U-Net、VAE 和调度配置，权重仅接受 safetensors。解释器由界面选择或自动检测，命令不能指定脚本。模型和环境不随应用分发。

`step` 是正在查看的步号，`latest` 是最新可用步，`total` 是本轮实际步数，`timestep` 是所选帧的扩散时间。使用 `frames[].kinds` 选择已生成的帧。第 0 步有初始潜变量和解码图，有原图时可选 input。decoded 表示当前 VAE 解码，estimate 为预计干净图，latent 为特征热图，final 为最后一次解码。noise 是独立像素加噪演示。每轮 DDIM 1 至 50 步，图生图强度 0.01 至 1，实际步数为 max(1, floor(steps × strength))。引导强度 0 至 20，种子 0 至 2147483647，正负各最多 75 个 CLIP 正文词元。clear-input 后回到文生图。

路径显示时 `diffusion.nodes` 给出节点 id、name、inputs、shape、values 和可选 image。values 为当前步实测样本，最多八项，按行排列。词号含起始符，文本编码取正向第一个正文词元，其余取对应张量展平后前八项。shape 是整张量形状。没有采集的值为空，不能当作零。一次显示一轮去噪，后续步骤复用节点，前一步更新的潜变量进入下一步。

## 连接组 Skill

自动化请优先传入 `skill list` 返回的唯一 ID。查找先匹配 ID，再匹配名称。如果启用插件后与已有本机条目同名，按名称查看和插入都会报错，并列出可选 ID。两者均保留。库菜单以「插件」和「本机」区分来源。

连接组保留多张表的运算、当前权重、内部连线、共享引用和相对位置。请指定可编辑的 MSM 工程窗口。查看库可用 `list` 和 `show`。预览、实验、提取或插入前，先暂停连续训练并等表格更新完成。自动化时建议指定 `--pid P --project UUID --revision R --step S`，每次修改后从返回的 `state` 更新版本和步数。下列 JSON 参数也可以用 `-` 从标准输入读取。

### 查看与复现实验

    msm skill list
    msm skill show carry
    msm skill show carry-example
    msm skill demo

`list` 返回 `skills`，可按 ID 或完整名称查看和插入。`show` 的 `skill` 包含说明、分析证据、输入输出和表格清单。清单的 `sources` 按接收槽排列，断开或等待外部绑定的位置为 `null`。各表显示尺寸、运算、相对坐标和参数量，已存数据只预览前 8 个值。保存和插入仍使用完整权重。

- `carry` 是自学进位的单个数位。输入为左数字、右数字、旧状态，均为 1 × 2。输出 `out1` 为新状态，`out2` 为本位读数。
- `carry-example` 是四位联算。七个输入包含三对左右数字和旧状态。四个数位共用同一套权重。`out1` 到 `out3` 分别给出个、十、百位传出的状态，`out4` 给出 4 × 2 的预测读数。
- `demo` 也可带以上任一内置 ID，均在独立副本运行完整的四位联算。返回 `text` 与 `details`。两列样本分别是 497 + 202 和 498 + 202。保持高位 49 + 20 不变，交换个位状态，再比较 `highBefore` 与 `highAfter`。高位读数 69 和 70 随之互换，这条证据只涵盖这两道题。

### 一维因果卷积示例

    msm skill show conv1d
    msm skill demo conv1d
    msm skill insert conv1d-train
    msm train step

在空白工程中试用。`conv1d` 保留 20 张表和两个输出，`out1` 为逐位预测，`out2` 为第一层特征。`conv1d-train` 另有答案表和均方误差，可直接训练。前两张输入表都是 3 × 2，三行依次代表个位、十位、百位，两列是独立样本。两层宽 2 因果窗口均复用普通矩阵投影与共享权重。第 5 张表读取两个通道，第 14 张表读取数字与第一层特征共四个通道。示例以连续值输出，初值未经训练。

`skill demo conv1d` 在独立副本里复算两次，第二次只把第一列左十位从 4 改为 3。`details.before` 与 `details.after` 是按行排列的 6 个读数。检查 `unchangedPast` 与 `unchangedBatch` 可确认本次干预没有改变第一列个位或第二列任一读数。插入后在工程里逐格核对时，用 `mapping["5"]` 和 `mapping["14"]` 取得实际表号。

### 测量信号对下游的影响

    msm skill insert carry-example
    msm skill probe '{"tables":[33],"observe":70,"mode":"swap"}'
    msm skill probe '{"tables":[33]}'

`probe` 使用当前工程表号。上例的 33、70 为示意，插入后请分别换成返回结果中的 `mapping["33"]` 和 `mapping["70"]`。在计算副本中，`zero` 默认将所选信号全部置零，`swap` 对每行交换前两列。`tables` 可以指定多个连续数值表，`observe` 必须是它们共同的下游表。省略时，优先选可达的 Loss，否则选计算顺序最后的下游表。词号、语料、目标和损失表不能作为干预信号。

`text` 给出当前步数与实验结论，可作为提取时的证据。`details` 含全表最大绝对差 `maxAbs`、平均绝对差 `meanAbs`、最大差所在的 `row` 和 `column`、该格的 `peakBefore` 和 `peakAfter`。`before`、`after` 只预览前 8 个值。实验不改变当前权重、工程内容、训练进度或撤销记录。

### 从现有工程提取

    msm graph
    msm skill preview '{"tables":[10,11]}'
    msm skill preview '{"groups":[2]}'
    msm skill extract '{"name":"门控组合","groups":[2],"inputs":{"in1":"特征"},"outputs":{"out1":"读数"}}' --description-file 说明.txt --evidence-file 分析.md

表号、组号取自 `graph`。可合并 `tables` 和 `groups`，同时省略时使用当前选中的表。至少选择两张表。`preview` 不写库，返回的 `skill.id` 为临时编号。先看 `skill.inputs` 和 `skill.outputs`，再按 `in1`、`out1` 等编号给端口命名。同一组外来源的多条连线共用一个输入，`pins` 列出所有接收位置。组外使用的表和组内末端表成为输出。

`extract` 与 `save` 均在应用库新建一项，返回 `saved: true` 与 `skill`，同名项不会被覆盖。名称和同类端口名各限 1 至 48 字，同类端口名须唯一。可直接在 JSON 写入 `description`（最多 2,000 字）和 `evidence`（最多 16,000 字），也可用上述选项读取普通 UTF-8 文本文件。同一字段只能指定一次。

### 整组插入并接线

    msm skill insert 门控组合
    msm skill insert 门控组合 120 340 '{"inputs":{"特征":7},"outputs":{"读数":{"id":8,"port":1}}}'
    msm skill insert carry '{"inputs":{"in1":7},"outputs":{"out1":[{"id":8,"port":1},{"id":9,"port":2}]}}'

省略坐标时自动寻找空位。端口可用编号或名称绑定。`inputs` 的值为工程中已有的来源表号，已知尺寸必须一致。未绑定的输入若标记 `embedded: true` 则使用组内默认数据，否则留待接线。`outputs` 的值可以是一个接收位置或多个位置的数组，`id` 为已有的下游表号，`port` 从 1 起。已占用的接收端口拒绝写入。

返回的 `group` 是新组号，`mapping` 将库中表号映射为工程表号，`outputs` 按 `out1` 等编号给出对应表号。每次插入独立分配组内表号，显式绑定的外部来源除外。一次 `msm undo` 可撤销整次插入及接线。用 `msm export 新工程.msm` 保存工程，重开后无需读取原库即可运行。

`msm graph` 的 `groups[].skill` 可查询已插入实例。输入的 `pins[].source` 是各槽当前来源，未连接为 `null`。只有各槽仍共用同一来源时才提供 `table`。输出的 `targets` 列出当前组外接收表和端口。已删除或移出组的接收槽与输出表从实例信息中移除。

## 连接范围

本机同一登录用户的程序可通过 Unix 域套接字读写正在运行的项目。系统菜单「AI → 允许本机 CLI 连接」可关闭并记住设置。默认启用，不监听网络端口。请求上限 16 MiB，响应上限 128 MiB，连接时限 15 秒。查看器首次打开时校验整份语料，较大文件建议从窗口打开。


# Matrix Studio Metal · 表格预设库

在工作区中创建新表时，可以选用现有运算或自定义预设。应用会复制表格设置并分配独立内部标识，预设不保留来源连接。由端口拖线创建时，工作区会接上本次指定的来源。删除预设不会删除已创建的表格，修改表格也不会回写预设。

## 通过 CLI 管理

先启动 MSM 并开启 CLI 连接。多进程时，在命令前添加 `--pid` 选定进程。下列命令的 `ID` 使用 `preset list` 返回的 `presets[].id`。内置项使用稳定的 `builtin.运算名`，自定义项使用 UUID。`TABLE_ID` 始终使用 `graph` 中的整数 ID。

| 命令 | 结果 |
| --- | --- |
| `msm preset list` | 列出内置项和自定义项，含运算、尺寸和端口名称。 |
| `msm preset show ID` | 读取完整预设，含公式和已保存的初始值。 |
| `msm preset create JSON` | 创建自定义预设。也可使用 `-` 从标准输入读取 JSON 对象。 |
| `msm preset from TABLE_ID [NAME]` | 从当前项目复制一张表，可另起名称。权重表会复制此刻的完整权重。 |
| `msm preset insert ID X Y` | 在当前项目的指定工作区坐标实例化，并定位新表。 |
| `msm preset delete ID` | 删除一项自定义预设。内置项只读。 |

~~~sh
msm preset create '{"name":"双路门控","op":"formula","rows":3,"cols":2,"formula":"silu(A)*B","ports":["门值","特征"]}'
msm preset create '{"name":"单位矩阵","role":"weight","rows":2,"cols":2,"values":[1,0,0,1]}'
msm preset list
msm preset show builtin.lookupRows
msm preset insert builtin.lookupRows 320 120
~~~

`op` 和 `role` 二选一，取值见 `msm ops`。行列数默认 3 × 2，取值范围 1 至 4096，单表最多 200 万格。对于结构化运算，实际输出尺寸由来源推导。`rowNames` 和 `columnNames` 是可选名称数组。`input`、`target`、`weight` 可用 `values` 按行给出全部有限数值，未指定时输入和目标为零，权重按实例标识初始化。`scale` 接受 `factor`。

支持参数的预设沿用上文的 transform 格式。例如可执行 `msm preset create '{"name":"因果取窗","op":"window","transform":{"width":2,"causal":true}}'`。

自由公式表使用 MSM 表达式解析器。`formula` 默认为 `A[i,j]`，`overrides` 中每个键是从零开始的行列位置，例如 `0,1`。`ports` 必须与实际引用的端口逐个对应且不重复，例如公式引用 A 和 C 时，两个显示名依次代表 A 和 C。端口名只改变显示，`graph` 同时返回 `ports` 与计算绑定 `bindings`。公式不会执行脚本、访问文件或调用外部命令。

## 存储与隔离

应用按当前用户将自定义预设保存在 `~/Library/Application Support/MSM Personal/Presets-v1.json`，最多 256 项、32 MiB。预设库独立于 `.msm` 项目。项目保存实例本身，因此在另一台机器上打开项目无需对应的预设库。

预设库仅使用固定文件名。应用通过目录锁和原子替换避免同时写入，拒绝用户指定的文件路径、符号链接或格式损坏的预设库。测试进程使用 `--verify` 或 `MSM_QA=1` 时，预设库位于该进程专用的临时目录，测试不访问正常预设。


文字训练优先读取 graph 返回的 textInput、textLabels 和 textProbabilities。通过这些标识与 sources 找到实际输入、目标和概率表。自定义端口的绑定字段为 bindings。

## 在工作区展开原文与词库（1.6.2）

先从 graph 选取待处理的 lookupRows 或 lookup 节点，其两个来源须为词嵌入权重与一行词号，权重的词表轴长度与项目词库一致。用 validate 后再 apply。下列 id 只是示例，取值来自当前项目。

```json
[{"action":"inputSources","id":3,"text":"它是新一代"}]
```

省略 text 时优先使用匹配的原文，否则由已有词号还原。提供原文时分词结果必须和当前输入一致。展开后再读 graph，按 inputRole 找 text、vocabulary、tokens、rowWeights 或 columnWeights。text 表的 text 字段即当前原文，其数值缓冲为 Unicode 标量。词库内容取有序的 words，编号从零开始。一次修改原文用以下操作。

```json
[{"action":"text","id":4,"value":"杯子比箱子更小"}]
```

原文及词库连接到 tokens，词库也接入对应的权重轴。直接 set 或 resize 不能绕过原文。完整训练图保持既有长度，重建右移标签并沿用最后一个目标，修改前可检查末位目标是否适用。未登录词、错误词库轴、循环或过期修订拒绝提交。原文和词库不接收梯度。表格索引继续从一开始。

## 只读数据图表

从 graph 取表的 id 和 plots。每张图用独立的 UUID 作为 key。将以下 JSON 数组交给 validate 或 apply。同一个 key 再次提交会整张替换，未传的可选字段恢复默认。先取得当前项目实际存在的表标识，示例对应「表格可视化」存档。

    [{"action":"plot","key":"B87646F5-E770-48BC-88FA-94C5189B01C2","kind":"line","sources":[11,17],"data":"value","slice":"all","index":1,"x":1360,"y":0,"width":490,"height":300}]

kind 可取 line、bar、scatter、heat。data 默认 value，另有 gradient、change。slice 默认 all，row 与 column 使用从 1 开始的 index。sources 允许 0–8 张不同数值表。宽高默认为 490 × 300。图表从当前帧取数，不进入 Metal 计算关系，也不计为流量。删除图表的操作如下。

    [{"action":"unplot","key":"B87646F5-E770-48BC-88FA-94C5189B01C2"}]

## 外部反推报告

外部 AI 仍可通过原本机接口读写。每次先向当前暂停工程索取 ticket。本地模型也使用这组接口，数值工具在主程序之外运行。

    msm --pid PID trace request next
    msm --pid PID trace request final
    msm --pid PID trace write - < report.json
    msm --pid PID trace list
    msm --pid PID trace read 1
    msm --pid PID mode recovery

next 对应「从相邻下游表反推」，联合所有直接分支。final 对应「从模型输出反推」，从末端结果回溯。用相同的 --project、--revision 和 --step 约束 graph 及 table ID OFFSET LIMIT，按行读取，一页最多 4096 项。原始未知量只可用于独立复核。JSON 根对象包含原样的 ticket、author 字符串和 tables 数组。表项示意

    {"id":17,"rows":2,"cols":2,"status":"unique","values":[2,3,3,5],"via":[23,41],"note":"和与差联立"}

status 为 unique、approximate 或 dictionary 时，values 必须按行填满，至少有一个有效数字。缺失用 null，missing 可用 many、unknown 或 precision。其他状态 many、unknown、precision 和 start 不附 values。via 为路径表号列表，不含自身。cut 为压缩入口的端口号，从 1 开始，note 不超过 120 字。只传报告数据，不传可执行代码。应用验证结构、版本和尺寸，只计算已提供结果与原值的差值。判定和数值的真实性由写入方负责。

项目、计算指纹、训练步和报告基线需要与 ticket 对齐，过期需重新取数并计算，不要替旧报告换票。所有范围共用递增版本，按范围独立展示，未列明的表不沿用上次结果。trace list 或 trace status 查版本，trace read N 取对应数据，current 仅表示计算内容相符。单次请求上限 16 MiB，所有版本累计上限 64 MiB 和 2048 版，超限拒绝，旧版不自动丢弃。报告沿用项目保存及撤销路径。保存、自动保存和 export 都输出压缩保护的 MSM v2。CLI 可读取已打开项目，若不需要可在 AI 菜单关闭本机连接。

## Metal 并行训练

先固定目标进程和工程。`batch` 仅读取当前状态。调整批量、切换模式和查看样本前暂停训练。

    msm batch
    msm batch 8 independent
    msm batch show 2
    msm schedule 1 64
    msm train start
    msm status
    msm train pause
    msm batch 1

每步 1 至 16 个样本，省略模式时为 independent。批量大于 1 时所有取样表须共用一个掩码，间隔均为 1。每项有独立的表格、注意力、归一化和卷积计算。所有项从相同权重出发，对每项的 Loss 和权重梯度取平均，再执行一次 SGD。末批只使用剩余有效项。每轮的步数仍按权重更新次数计，单步不推进连续计划。例中 512 个有效样本用 64 步走完。

    msm batch 8 mask

同段多空只适用于程序能够核对的分段逐字遮盖图。每段均分区间，同一轮从各区间取相同偏移，跳过无效列和尾部填充。先合并遮盖，再共享上下文编码。原字目标只接交叉熵，邻字也从已遮盖的表读取。末尾从最后一个有效位置起算，内部无效列只跳过监督。段长 128、每步 8 空时，第一批位置为 0、16、32、48、64、80、96、112。16 批覆盖一段。该模式减少可见上下文，不能和独立批量当作同一个训练任务。请在整轮有效样本交界处切换多空模式或改变空位数。

| 字段 | 含义 |
|---|---|
| state.batch.sampleCursor、cycle | 累计已训练项数、每个样本周期的有效项数。未启用批量的旧工程沿用步数计数 |
| size、count、index、indices | 配置批大小、当前待训项数、所选项、有效样本序号列表。后两项从 1 开始 |
| mask.segment、mask.positions | 同段多空的段号及段内位置，从 0 开始。gate 和 masked 为遮盖门与遮盖后表号 |
| losses、state.loss | 各项 Loss 与待训平均值。step 提交后已切换到下一批 |
| lastCount、lastMean | 上次实际更新用的项数和均值。旧单样本模式没有 lastMean |
| state.performance | 最近一帧的编码、命令提交至完成、GPU 执行、读回毫秒数及新分配的 Metal 缓冲数。validation. 为固定验证路径 |
| state.trainingRun | 最近一段连续训练已提交的步数、样本数、累计耗时和计时分项。elapsedMs 截止最后一次前端提交，包含期间的调度开销。直接 CLI 单步不计入 |

`batch show I` 只切换正在查看的项。表格显示该项的值和单项分支梯度，权重梯度为整批均值，共享编码表显示合并后的平均梯度。固定验证样本不跟随训练游标。存档保留游标、批量、模式和所选项，含批量配置的工程请在 1.6.48 或更高版本续训。GPU 执行时间包含在等待区间内，不能相加。resources.gpuPercent 是整机负载。

## 按步取样

用 graph 确认当前表号。下例的 1 和 2 是两行加数，3 是单行二值掩码，4 是一行答案。四张表的列数相同。5 是 1 × 2 的输入，6 是 1 × 1 的目标。将下列数组传给 validate，再用 apply 提交。

    [{"action":"sample","id":5,"sources":[1,2],"mask":3,"every":1},
     {"action":"sample","id":6,"sources":[4],"mask":3,"every":1}]

取样表支持 1 至 8 列，每列连接一张普通单行 input 或 target，最后一个端口接掩码。按源列顺序遍历掩码为 1 的列，至少保留一列。来源不能嵌套取样。未用过批量模式时，实际取样索引为 floor(step / every) 对有效列数取余，从 0 开始。只有训练更新成功才前进一步。graph 中 sampleEvery 是间隔，sampleColumn 是从 1 开始的源列号，未取样时为 null。

    [{"action":"sampleInterval","id":5,"every":10}]
    [{"action":"sampleInterval","id":5,"every":0}]
    [{"action":"unsample","id":5},{"action":"unsample","id":6}]

同一掩码的间隔必须一致。sampleInterval 联动该掩码的所有取样表，支持 1 至 999999 步，0 恢复绑定前的固定值并保留连线。unsample 只解除指定表的取样。调间隔保留历史。新接线、解除取样或修改来源只更新当前读数，已提交的 Loss 记录保留。set、values、resize 应用于来源表。验证样本仍按其明确提供的独立数值计算。接线前确认取样表是否参与损失。只需观察时保留原批量支路，不把单题误差并入损失。

## 公式输入

graph 中的 bindings 和 sources 只列参与计算的端口。reservedSources 记录已选择、尚未被整表或单格公式引用的来源，按 A 至 H 映射到表 ID。公式引用后自动转为实际连线。设为「未连接」或删除来源可清除待用项。仅变更待用项不会使反推报告失效。

## 本地模型与公式、反推和验证

多选 2 至 8 张表，从其中一张的输出端拖到空白处，选择「自由表格…」。起拖表为 A，其余来源按工程内的表格顺序绑定。输入「把 A、B、C 三张表逐格取平均」等要求，点「生成公式」。本地模型通过内嵌的 msm formula 读取所选端口的表格规范，按需补读数据，然后生成整表公式或按编号查表的指令。模型只接收当前快照中的端口信息、有限样本和编辑器里的草稿提示。模型不能运行 shell、写文件或直接提交工程。检查结果后再点「应用」。

### 按表格规范试算

msm formula JSON|- 和编辑器使用同一个处理器。ports 将 A 到 H 绑定到来源表号，target 可指定正在编辑的表号，省略时试建新表。所有调用都只读，返回 result，建议配合 --project、--revision、--step 锁定同一工程和训练进度。以下假定表 1 是索引，表 2 是权重。

    msm formula '{"ports":{"A":1,"B":2},"tool":{"command":"schema"}}'
    msm formula '{"ports":{"B":2},"tool":{"command":"inspect","port":"B","row":1,"col":1}}'
    msm formula '{"ports":{"A":1,"B":2},"tool":{"command":"lookup","indices":"A","weights":"B","axis":"rows"}}'
    msm formula '{"ports":{"B":2},"tool":{"command":"formula","rows":1,"cols":1,"expression":"B[1,1]+1"}}'

schema 返回表名、类型、行列数、行列名样本、当前值样本、训练属性、取样规则、公式和可查表的方向。inspect 从指定位置读取至多 4 × 4 个值和对应表头。表格坐标从 1 开始。lookup 的编号从 0 开始，必须来自单行输入或目标表，按步取样时所有有效样本都必须合法。rows 按行取值，输出为权重列数 × 编号个数。columns 按列取值，输出为权重行数 × 编号个数。sources 按引擎顺序返回，权重在前、编号在后。

formula 和 lookup 在工程副本上编译、检查依赖并执行 Metal 前向计算，只返回结果尺寸和按行排列的前六项 preview。确认后可用独立的 apply 命令提交。单格覆盖仍需在编辑器中核对。试算通过只说明指令能执行，请确认公式确实符合意图。

下载列表只收录 Hugging Face 上的 Coder 单文件 GGUF。选定型号后可查看许可、复制下载链接或直接下载。已安装的同名文件会保留。

在「AI → 本地模型…」点顶部模型名切换、导入、下载或移除受管副本。首次未指定时优先选用本机已有的 Coder 模型，用户手选优先。目录为 ~/Library/Application Support/MSM Personal/Models。模型独立于应用更新和工程存档。移除只处理该目录下的副本。未选模型时可继续用 msm 命令。下载须联网并同意对应许可，本地推理不需要服务器或 API 密钥。推理框架为 llama.cpp b13810，支持的 GGUF 架构及对话模板以实际加载为准。

- 「从相邻下游表反推」与「从模型输出反推」按工程结构列出适用方法。模型接收算子统计和候选项，受限解码仅返回选项索引。msm-reconstruct 独立进程按范围计算，从直接去向的观测或最终结果出发，已知权重限定在不依赖待求值的支路。支持用独立权重的行列引用作为查表字典。仅在 next 范围中，查表的索引若来自独立、未轮换的固定输入表，按已知索引反查被读取的权重。缺少可用索引仍为未判定，final 不使用这项局部条件。最终输出范围对两级仿射公式尝试联立并回代，下一步仅考察直接去向。未接通的输出不构成预测。多解和未判定均保留，不作零值处理。词库候选需通过概率回代。通过与 CLI 共用的 trace request 和 trace write 处理器追加版本，沿用 ticket 校验。可用 msm trace list、msm trace read N 查看。
- 「配置实时验证」从连线和损失分支选出允许的输入、输出和目标，模型在有效候选间选择。先在副本试算，再用 validation set 处理器提交，支持撤销。用 msm validation show 或 msm validation read 查看。生成样本只作用于自定义验证，不生成真值。最多 256 个输入值，暂不直接替换按步采样的输入表。误差按当前绑定的参照目标计算。
- 「自动运行」默认关闭。开启后，进入没有有效报告的反推范围时，优先调用已选本地模型。改动计算输入、公式、连线或训练步后自动刷新当前范围，连续编辑合并为最后一次变更，连续训练暂停或结束后再计算。移动、缩放或改色不触发计算。CLI 的 trace request、write、list、read 保留，自动刷新使用同一套版本校验。暂停时打开未绑定的验证窗口会触发配置。已有验证绑定只在显式重新配置时替换。训练中验证读数仍由计算引擎更新。关闭本机 CLI 连接会停用外部命令通道，应用内操作仍可使用共用的命令处理器。切换工程、改动计算内容或改变训练步会拒绝旧反推结果，验证任务还会核对修订。取消不会写入未完成的报告。

Built with Llama

Llama 3.2 is licensed under the Llama 3.2 Community License, Copyright © Meta Platforms, Inc. All Rights Reserved.

### Coder 模型下载

在「AI → 本地模型…」点模型名，选择「下载模型」。确认窗可查看许可、复制 Hugging Face 链接或直接下载。若已手动下载，可导入本地 GGUF。应用内下载会核对文件大小与 SHA-256。

#### Qwen2.5 Coder 0.5B · 0.49 GB

[下载 Q4_K_M 单文件](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/resolve/ebb2015119c907b064c512bf053e945850b5875f/qwen2.5-coder-0.5b-instruct-q4_k_m.gguf) · [模型许可](https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct/blob/main/LICENSE)

SHA-256 `1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32`

#### Qwen2.5 Coder 1.5B · 1.12 GB

[下载 Q4_K_M 单文件](https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF/resolve/f86cb2c1fa58255f8052cc32aeede1b7482d4361/qwen2.5-coder-1.5b-instruct-q4_k_m.gguf) · [模型许可](https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct/blob/main/LICENSE)

SHA-256 `cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046`

#### Qwen2.5 Coder 3B · 2.10 GB

[下载 Q4_K_M 单文件](https://huggingface.co/Qwen/Qwen2.5-Coder-3B-Instruct-GGUF/resolve/f74adce6aa16316c625447af059dbebe4983757c/qwen2.5-coder-3b-instruct-q4_k_m.gguf) · [模型许可](https://huggingface.co/Qwen/Qwen2.5-Coder-3B-Instruct/blob/main/LICENSE)

SHA-256 `724fb256bec1ff062b2f65e4569e871ad2e95ab2a3989723d1769c54294730b7`

#### Qwen2.5 Coder 7B · 4.68 GB

[下载 Q4_K_M 单文件](https://huggingface.co/Qwen/Qwen2.5-Coder-7B-Instruct-GGUF/resolve/13fb94bfda8c8cf22497dc57b78f391a9acb426a/qwen2.5-coder-7b-instruct-q4_k_m.gguf) · [模型许可](https://huggingface.co/Qwen/Qwen2.5-Coder-7B-Instruct/blob/main/LICENSE)

SHA-256 `509287f78cb4d4cf6b3843734733b914b2c158e43e22a7f4bf5e963800894d3c`

#### Qwen2.5 Coder 14B · 8.99 GB

[下载 Q4_K_M 单文件](https://huggingface.co/Qwen/Qwen2.5-Coder-14B-Instruct-GGUF/resolve/d0a692ef765eefbf2fabb130b3cb2e8917e3d225/qwen2.5-coder-14b-instruct-q4_k_m.gguf) · [模型许可](https://huggingface.co/Qwen/Qwen2.5-Coder-14B-Instruct/blob/main/LICENSE)

SHA-256 `c1e659736d89ac1065fb495330fb824d94001974a4bfa78e7270e43476a8d940`

#### Qwen3 Coder 30B A3B · 18.56 GB

[下载 Q4_K_M 单文件](https://huggingface.co/unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF/resolve/b17cb02dd882d5b6ab62fc777ad2995f19668350/Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf) · [模型许可](https://huggingface.co/Qwen/Qwen3-Coder-30B-A3B-Instruct/blob/main/LICENSE)

SHA-256 `fadc3e5f8d42bf7e894a785b05082e47daee4df26680389817e2093056f088ad`

[llama.cpp](https://github.com/ggml-org/llama.cpp/releases/tag/b13810)


## GGUF 推理表格与分块读取

独立只读命令随应用安装，无需连接工程进程。标准输出为 JSON。路径指向本机已有的单文件 GGUF。

    tool="/Applications/Matrix Studio Metal.app/Contents/MacOS/msm-model"
    "$tool" inspect "$model"
    printf '[[0,0,0]]' | "$tool" slice "$model"
    printf '[0,1]' | "$tool" peek "$model"
    printf '%s' '北京是中国的' | "$tool" trace "$model"

inspect 读取元数据和张量目录，返回 architecture、blocks、heads、width、context 和 weights。每个张量记录名称、GGML 原生维序 dims、类型及存储字节。块名从 blk.0 起，界面按第 1 层起显示。

slice 接收最多 64 组 [张量下标, 起始行, 起始列]，下标从 0 开始，返回以三个下标用半角冒号连接为键、Base64 数据为值的 JSON。每页 32 行 × 8 列，列主序的 256 个小端 Float32。边缘超出真实尺寸的位置用零填充，读取失败为一段空数据。第一维为行，其余维依原生顺序展成列。peek 仍按目录下标读取最多 32 个张量开头的前八项。

trace 读取最多 32 KiB、256 个词元的原文，使用模型分词器，不套用对话模板。tokens 为输入词元，events 按回调顺序列出 op、inputs、out、sources 和开头最多八项 values。sources 中非负数是当前运行的上游事件下标，−1 表示没有事件编号，可对应外部参数或输入。top 是最后位置全词表归一化的前八项。vocabulary 是词表长度。记录上限为 10,000 条，截断时 truncated 为真。

可在 trace 命令的模型路径后追加一个不存在的临时文件路径。助手程序以独占创建方式写入最多 1 GiB 的只读推理快照，事件的 offset 是该文件内的起始字节，维序同权重，数值为小端 Float32。没有 offset 时不得用零替代。调用者负责清理该文件。应用内使用独立私有临时目录，映射后即删除。未填满的缓存不采集。只支持运行库可加载的单文件文本解码模型，失败时返回非零退出码。

stream 接受模型文件和一个由调用方新建、仅当前用户可访问的空目录。标准输入与 trace 相同。每行输出一帧 JSON，包含该步的 trace 字段、累计续写 generated、生成词元数 generatedCount。首帧 tokens 为提示词，之后每帧只输入上一步选出的最高概率词元，复用 KV 缓存。遇到结束标记或达到 128 个新词元时，末帧 finishReason 分别为 eos 或 limit。出错时检查 error。

调用格式为 `"$tool" stream "$model" "$scratch"`。调用方须边读边处理。按行从 0 编号，映射或读完同名快照文件后立即移除该文件，避免阻塞下一帧。只保留当前所需的映射。中断时先终止子进程，再清理自己的临时目录。单帧的 offset 仅用于对应文件。

在 App 内打开模型后，使用「窗口 → 实时验证」（⌘J）访问输入、单步、连续推理和当前步前八个候选的概率。关闭浮窗会停止生成并保留当前结果。原工程的 validation 命令仍只处理工程验证，打开模型不会覆盖原来的验证配置。

### 对推理记录计算梯度与反推

调用 msm-model gradient MODEL.gguf RESULT 或 msm-model recovery MODEL.gguf RESULT。通过标准输入发送 JSON 对象，run 为 trace 带快照路径时的完整记录，storage 为该帧快照的绝对路径，target 为目标词号，scope 取 next（相邻下游）或 final（从完整词表概率回溯）。模型、运行记录和快照必须来自同一次推理。为 RESULT 使用私有空目录下的新文件。结束后清理快照和结果。

标准输出 JSON 中 offsets 按事件编号给出 RESULT 中 Float32 数组的字节位置，布局同原张量，−1 表示没有结果。unsupported 列出未覆盖的运算。梯度以目标词对数概率为目标，连续权重按解量化值求导，界面按需读取。离散输入、历史缓存不跨帧求导。反推的有限值为还原值，正无穷为多解，NaN 为未判定。promptOffset 指向词号结果。weights 按名列出 multiple、dense 或 rows，rows 只存命中的行。该记录独立于普通工程反推报告，不会改写模型或工程。
