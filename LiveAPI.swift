import AppKit

private func nullable<T>(_ v:T?)->Any {
    if let v {return v}
    return NSNull()
}

extension Studio {
    private var liveKind:String {
        if sd?.visible==true {return "diffusion"}
        if root.modelView != nil {return "model"}
        return welcome==nil ? "project":"welcome"
    }
    private var liveStatus:ObjectMap {
        let state=sheet.lossState
        return ["pid":getpid(),"project":liveProject,"revision":liveRevision,"step":sheet.step,
                "kind":liveKind,"windowTitle":window.title,
                "title":sheet.title,"archive":nullable(sheet.archiveName),"version":studioVersion,
                "window":window.windowNumber,"choosingProject":welcome != nil,"background":workspaceInBackground,"running":running,"busy":busy || editPending,"updating":editPending,"ready":plan.ready,
                "pending":plan.pending,"schedule":nullable(sheet.schedule?.status),"rate":sheet.rate,"loss":nullable(frame.loss),
                "validation":nullable(state?.current?.validation),"goal":nullable(state?.goal),
                "batch":liveBatch,"performance":frame.timing,"trainingRun":runStats,
                "mode":String(describing:mode),"tables":sheet.tiles.count,"groups":sheet.groups?.count ?? 0,
                "selected":selectedTiles.sorted(),"canUndo":!history.isEmpty,"canRedo":!future.isEmpty]
    }
    private var liveBatch:ObjectMap {
        let b=sheet.batch
        let order=sheet.sampleCycle == nil ? []:sheet.batchOrdinals
        var details:ObjectMap=["mode":sheet.multiMask ? "mask":"independent","size":sheet.batchSize,
                "count":frame.batchLosses.count,"index":sheet.batchIndex+1,
                "sampleCursor":sheet.sampleCursor,"cycle":nullable(sheet.sampleCycle),
                "indices":order.map{$0+1},
                "losses":frame.batchLosses,"lastCount":b?.last ?? (sheet.step>0 ? 1:0),
                "lastMean":nullable(b?.lastMean),"sharedTables":plan.shared.count]
        if let spec=b?.mask,let rows=try? sheet.sampleValues(order) {
            details["mask"]=["gate":spec.gate,"masked":spec.masked,
                "segment":rows[spec.segment]?.first ?? 0,"positions":rows[spec.position] ?? []] as ObjectMap
        }
        return details
    }
    func liveReply(_ data:Data)->Data {
        Self.routeLive(data,studios:[self],active:self)
    }
    // A socket belongs to the process. Resolve the destination and execute the
    // command together on the main thread, without consulting the key window.
    static func routeLive(_ data:Data,studios:[Studio],active:Studio?)->Data {
        switch planLive(data,studios:studios,active:active) {
        case .ready(let answer):return answer
        case .deferred(let work):return work()()
        }
    }
    static func planLive(_ data:Data,studios:[Studio],active:Studio?)->LiveTransport.Response {
        precondition(Thread.isMainThread)
        let open=studios.filter{$0.window != nil && !$0.projectChanges.closed}
        var target:Studio?=open.count==1 ? open.first:nil
        var reply:ObjectMap
        do{
            guard var q=try JSONSerialization.jsonObject(with:data) as? ObjectMap else{throw LiveFault("需要 JSON 对象")}
            let command=try q.text("command")
            var matches=open
            if q["window"] != nil {
                let number=try q.int("window",1...Int.max)
                matches=matches.filter{$0.window.windowNumber==number}
                guard !matches.isEmpty else{throw LiveFault("窗口已关闭，请重新查询 windows","stale_window")}
                q.removeValue(forKey:"window")
            }
            if q["project"] != nil {
                let project=try q.text("project")
                matches=matches.filter{$0.liveProject==project}
                guard !matches.isEmpty else{throw LiveFault("工程已切换或关闭，请重新查询 windows","stale_project")}
            }
            if command=="windows" {
                try q.only("command project")
                target=nil
                let windows:[ObjectMap]=matches.map{s in
                    var state=s.liveStatus
                    state["active"]=s===active
                    return state
                }
                reply=["pid":getpid(),"windows":windows]
            }else{
                guard let s=matches.first else{throw LiveFault("没有打开的工程窗口","no_window")}
                guard matches.count==1 else{throw LiveFault("已打开多个窗口，请先查询 windows，再指定 --project 或 --window","multiple_windows")}
                target=s
                // A GGUF window's backing Sheet is not its inference graph.
                if s.root.modelView != nil && !["status","resources"].contains(command) && !(s.sd?.visible==true && command=="diffusion") {
                    throw LiveFault("当前窗口为模型，请选择可编辑的 MSM 工程窗口","model_window")
                }
                var snapshot:ValidationComponent?
                reply=try s.liveCommand(q,prepareValidation:{snapshot=$0})
                if let snapshot {return s.validationResponse(q,snapshot)}
            }
            reply["ok"]=reply["error"]==nil
        }catch{
            reply=["ok":false,"error":error.localizedDescription,"code":(error as? LiveFault)?.code ?? "rejected"]
        }
        return .ready(liveData(reply,target:target))
    }
    private static func liveData(_ message:ObjectMap,target:Studio?)->Data {
        var reply=message
        if let target {reply["state"]=target.liveStatus}
        if JSONSerialization.isValidJSONObject(reply),let result=try? JSONSerialization.data(withJSONObject:reply,options:[.withoutEscapingSlashes]){return result}
        return Data(#"{"ok":false,"code":"encoding","error":"结果无法序列化"}"#.utf8)
    }
    private func validationResponse(_ request:ObjectMap,_ snapshot:ValidationComponent)->LiveTransport.Response {
        let project=liveProject,revision=liveRevision,step=snapshot.sheet.step
        return .deferred { [weak self] in
            let evaluation=Result {try snapshot.evaluateRequest(request)}
            return { [weak self] in
                precondition(Thread.isMainThread)
                do {
                    guard let self,self.window != nil,!self.projectChanges.closed,self.liveProject==project else{
                        throw LiveFault("工程已切换或关闭，请重新读取","stale_project")
                    }
                    guard self.liveRevision==revision else{throw LiveFault("工程已修改，请重新读取","stale_revision")}
                    guard self.root.modelView==nil,self.welcome==nil,!self.projectChanges.reviewing else{
                        throw LiveFault("正在切换工程","busy")
                    }
                    // A read may finish after another optimizer step. report.step
                    // always identifies the evaluated snapshot, state.step is live.
                    let writing=request["value"] as? String=="set"
                    guard self.sheet.step==step || (!writing && request["step"]==nil && self.sheet.step>step) else{
                        throw LiveFault("训练步已变化，请重新试算","stale_step")
                    }
                    let result=try evaluation.get()
                    if let binding=result.apply {
                        try self.ensureLiveEditable()
                        self.configureValidation(binding)
                    }
                    var reply=result.response
                    reply["ok"]=true
                    return Self.liveData(reply,target:self)
                }catch{
                    let reply:ObjectMap=["ok":false,"error":error.localizedDescription,"code":(error as? LiveFault)?.code ?? "rejected"]
                    let valid=self?.liveProject==project && self?.window != nil && self?.projectChanges.closed==false
                    return Self.liveData(reply,target:valid ? self:nil)
                }
            }
        }
    }
    private func ensureLiveEditable()throws{
        guard !editPending else{throw LiveFault("表格正在更新，请稍后重试","busy")}
        guard NSApp.modalWindow==nil,canvas.drag==nil,window.attachedSheet==nil,!busy || running
        else{throw LiveFault("请等待当前操作完成","busy")}
    }
    func liveCommand(_ q:ObjectMap,prepareValidation:((ValidationComponent)->Void)?=nil)throws->ObjectMap {
        let cmd=try q.text("command")
        if (projectChanges.reviewing || projectChanges.closed) && !["status","resources"].contains(cmd) {
            throw LiveFault("正在关闭或切换工程","busy")
        }
        if welcome != nil && !["status","resources","new","open","viewer"].contains(cmd) {
            throw LiveFault("请先新建或打开工程","no_project")
        }
        if q["project"] != nil,try q.text("project") != liveProject {throw LiveFault("已切换项目","stale_project")}
        if q["revision"] != nil,try q.int("revision",0...Int.max) != liveRevision {throw LiveFault("工程已修改","stale_revision")}
        if q["step"] != nil,try q.int("step",0...1_000_000_000) != sheet.step {throw LiveFault("训练步已变化","stale_step")}
        func fields(_ args:String="")throws {try q.only("command project revision step "+args)}
        func editable()throws{try ensureLiveEditable()}
        switch cmd {
        case "new","open":
            try fields(cmd=="open" ? "path":"title");try editable()
            return try switchLiveProject(q,open:cmd=="open")
        case "words":
            try fields();return ["words":sheet.words]
        case "formula":
            try fields("request")
            guard !editPending,!busy,!running,let request=q["request"] as? ObjectMap else{throw LiveFault("请先暂停训练并提供公式工具请求")}
            try request.only("ports target tool")
            guard let ports=request["ports"] as? ObjectMap,let tool=request["tool"] as? ObjectMap else{throw LiveFault("请提供 ports 和 tool")}
            let target=try request["target"]==nil ? sheet.next:request.int("target")
            let cli=try FormulaCLI(sheet:sheet,plan:plan,frame:frame,engine:engine,ports:ports,target:target)
            return ["result":try cli.invoke(tool).json()]
        case "snapshot":
            try fields("id");return try liveSnapshot(q.int("id"))
        case "layout":
            try fields("strict")
            return try checkedLayout(liveLayout(sheet,plan),query:q)
        case "diffusion":return try diffusionCommand(q)
        case "plugin":return try pluginCommand(q)
        case "skill":
            let action=try q.text("value")
            if !["list","show"].contains(action) {
                try editable()
                guard !running else{throw LiveFault("请先暂停连续训练","busy")}
            }
            return try skillCommand(action,q)
        case "validation":
            if let op=q["value"] as? String,["set","reset","open","close"].contains(op){try editable()}
            if let prepareValidation,let op=q["value"] as? String,["set","preview","read"].contains(op) {
                prepareValidation(validationComponent)
                return [:]
            }
            return try validationCommand(q)
        case "trace":
            if q["value"] as? String == "write" {try editable()}
            return try traceCommand(q)
        case "resources":try fields();return ["resources":resources.sampler.sample()]
        case "batch":
            try fields("size mode index")
            if q["size"] != nil || q["index"] != nil || q["mode"] != nil {
                try editable()
                guard !running else{throw LiveFault("请先暂停训练","busy")}
                if q["index"] != nil {
                    try fields("index")
                    try showBatchSample(q.int("index",1...16)-1)
                } else {
                    let mode=try q.text("mode")
                    guard mode=="mask" || mode=="independent" else{throw LiveFault("批次模式须为 independent 或 mask")}
                    try configureTraining(rate:sheet.rate,goal:sheet.lossState?.goal,schedule:sheet.schedule,
                        sample:sheet.lossState?.sample,batchSize:q.int("size",1...16),multiMask:mode=="mask")
                }
            }
            return ["batch":liveBatch]
        case "status":try fields();return [:]
        case "flow":
            try fields("value")
            if q["value"] != nil {
                let value=try q.text("value")
                guard ["on","off"].contains(value) else{throw LiveFault("流量开关仅接受 on 或 off")}
                setTraffic(value=="on")
            }
            let profile=forwardTraffic
            var links=[ObjectMap]()
            for tile in sheet.tiles {
                for (i,source) in tile.wires.enumerated() {
                    guard let source,let v=profile.ports[Cell(tile.id,i)] else{continue}
                    links.append(["source":source,"target":tile.id,"port":i+1,"kind":v.kind,
                                  "cells":v.cells,"bytes":v.bytes])
                }
            }
            return ["enabled":showsTraffic,"unit":"uniqueFloat32PerPort","edges":links]
        case "ops":
            try fields()
            let ops:[ObjectMap]=Op.allCases.map{op in
                var item:ObjectMap=["op":String(describing:op),"name":op.name,"ports":op.ports]
                if op.tensorOptions {item["transform"]=TensorConfig().liveConfig(op)}
                if op == .reshape || op == .broadcast {item["requiresSize"]=true}
                return item
            }
            return ["operations":ops]
        case "preset":
            let action=try q.text("value")
            switch action {
            case "list":
                try fields("value")
                return ["presets":try presets.list().map(\.summary)]
            case "show":
                try fields("value id")
                return ["preset":try presets.show(id:q.text("id")).object]
            case "create":
                try fields("value preset")
                guard let fields=q["preset"] as? ObjectMap else{throw LiveFault("需要预设 JSON 对象")}
                return ["preset":try presets.create(fields).summary]
            case "from":
                try fields("value id name")
                guard let t=sheet.at(try q.int("id")) else{throw LiveFault("找不到表","not_found")}
                return ["preset":try presets.create(from:t,name:q["name"]==nil ? t.name:q.text("name")).summary]
            case "delete":
                try fields("value id")
                let id=try q.text("id")
                try presets.delete(id:id)
                return ["deleted":id]
            case "insert":
                try fields("value id x y");try editable()
                let preset=try presets.show(id:q.text("id"))
                let position=Pt(x:try q.number("x"),y:try q.number("y"))
                let tile=try preset.makeTile(id:sheet.next,at:position)
                var next=sheet
                next.tiles.append(tile)
                try commitLive(next)
                locateTable(tile.id)
                return ["id":tile.id,"preset":preset.summary]
            default:throw LiveFault("未知预设动作")
            }
        case "reveal":
            try fields("id");try editable()
            let id=try q.int("id")
            guard sheet.at(id) != nil else{throw LiveFault("找不到表","not_found")}
            locateTable(id);return ["id":id]
        case "issues","inspect":
            try fields()
            if cmd=="inspect" {try editable();showPending()}
            let pending:[ObjectMap]=sheet.tiles.filter{plan.shapes[$0.id]==nil}.map{t in
                var ports=[ObjectMap]()
                for (index,id) in t.wires.enumerated() where id.flatMap({plan.shapes[$0]})==nil {
                    ports.append(["port":index+1,"name":t.portTitles[index],"source":nullable(id),"reason":id==nil ? "missing":"upstream"])
                }
                return ["id":t.id,"name":t.name,"ports":ports]
            }
            return ["issues":pending,"inspectorWindow":nullable(pendingInspector?.window?.windowNumber)]
        case "graph":
            try fields()
            let tables:[ObjectMap]=sheet.tiles.map{t in
                let d=plan.shapes[t.id] ?? Shape(t.rows,t.cols)
                var table:ObjectMap=["sampleEvery":nullable(t.sampler?.every),"sampleColumn":nullable(sheet.samplePosition(t).map{$0.column+1}),
                        "inputRole":nullable(t.inputRole?.rawValue),"text":nullable(t.sourceString),"id":t.id,"name":t.name,"op":String(describing:t.op),"rows":d.r,"cols":d.c,"x":t.x,"y":t.y,
                        "rowNames":t.rowNames ?? [],"columnNames":t.columnNames ?? [],"sources":t.wires.map(nullable),
                        "ports":t.portTitles,"bindings":t.ports,"reservedSources":t.reservedSources ?? [:],"formula":nullable(t.expression),"overrides":t.overrides ?? [:],"factor":t.factor,
                        "color":nullable(t.tintID),"group":nullable(sheet.group(for:t.id)?.id),"parameters":t.parameterCount,
                        "active":plan.active.contains(t.id),"computed":plan.shapes[t.id] != nil]
                t.describeLiveTensor(&table)
                return table
            }
            let groups:[ObjectMap]=(sheet.groups ?? []).map{g in
                var group:ObjectMap=["id":g.id,"name":g.name,"members":g.members,"color":nullable(g.tintID),"parameters":sheet.parameterCount(in:g)]
                if let skill=g.skill {group["skill"]=skill.liveBindings(g,sheet,plan)}
                return group
            }
            let graph=sheet.textGraph
            let plots:[ObjectMap]=(sheet.plots ?? []).map{p in
                ["key":p.id.uuidString,"kind":p.kind.rawValue,"sources":p.sources,"data":p.data.rawValue,
                 "slice":p.slice.rawValue,"index":p.index,"x":p.x,"y":p.y,"width":p.width,"height":p.height]
            }
            return ["tables":tables,"groups":groups,"plots":plots,"words":sheet.words,"textTask":nullable(sheet.textTask.map{String(describing:$0)}),
                    "textInput":nullable(graph?.input.id),"textLabels":nullable(graph?.labels.id),
                    "textProbabilities":nullable(graph?.probabilities.id)]
        case "loss":
            try fields("offset limit from to")
            return try lossPage(q)
        case "cell","select","table":
            let id=try q.int("id")
            guard let d=plan.shapes[id],let values=frame.values[id] else{throw LiveFault("表不存在或尚未计算","not_found")}
            if cmd=="table" {
                try fields("id offset limit")
                let offset=try q["offset"]==nil ? 0:q.int("offset",0...values.count)
                let count=try q["limit"]==nil ? 1024:q.int("limit",1...4096)
                let range=offset..<min(offset+count,values.count)
                return ["id":id,"rows":d.r,"cols":d.c,"offset":offset,"total":values.count,"values":Array(values[range]),
                        "gradients":frame.partialProbability?.id==id ? range.map{nullable(frame.gradient(id,$0))}:nullable(frame.grads[id].map{Array($0[range])}),"changes":nullable(changes[id].map{Array($0[range])})]
            }
            try fields("id row col")
            let index=try q.cellIndex(d),cell=Cell(id,index)
            if cmd=="select"{try editable();canvas.locate(cell)}
            let links=sources(cell,limit:4096)
            let upstream:[ObjectMap]=links.compactMap{c in
                guard let shape=plan.shapes[c.id],let data=frame.values[c.id],data.indices.contains(c.i) else{return nil}
                return ["id":c.id,"row":c.i/shape.c+1,"col":c.i%shape.c+1,"value":data[c.i]]
            }
            return ["id":id,"row":index/d.c+1,"col":index%d.c+1,"value":values[index],"gradient":nullable(frame.gradient(id,index)),
                    "change":nullable(changes[id]?[index]),"sources":upstream,"sourceLimit":4096]
        case "export":
            guard !editPending else{throw LiveFault("表格正在更新，请稍后再导出","busy")}
            try fields()
            return ["archive":try MSMArchive.encode(sheet).base64EncodedString()]
        case "viewer":
            let action=try q.text("value")
            if action=="open" {
                try fields("value path id")
                let path=try q.text("path",limit:4096)
                guard path.hasPrefix("/"),path.lowercased().hasSuffix(".msmc") else{throw LiveFault("需要 MSMC 绝对路径")}
                try viewer.open(URL(fileURLWithPath:path),id:q["id"]==nil ? nil:try q.text("id",limit:1024))
            }else if action=="select"{
                try fields("value id");try viewer.select(q.text("id",limit:1024))
            }else{
                try fields("value")
                switch action{
                case "status":break
                case "show":guard viewer.state["path"] != nil else{throw LiveFault("未打开语料")};viewer.show()
                case "close":viewer.close()
                case "play":try viewer.play()
                case "pause":viewer.pause()
                default:throw LiveFault("未知查看器动作")
                }
            }
            return ["viewer":viewer.state]
        case "train":
            try fields("value")
            let action=try q.text("value")
            if action=="pause"{stop();return [:]}
            try editable()
            guard plan.ready else{throw LiveFault("请连接可训练权重与损失表","not_ready")}
            if action=="start" {if !running{train(true)}}
            else if action=="step"{
                guard !running else{throw LiveFault("请先暂停连续训练","busy")}
                let pair=try engine.trainingStep(sheet,plan,previous:frame,captureValidation:root.validation?.readsSample == true)
                remember();canvas.pulses.single();update(pair.0,plan,pair.1,true,rate:sheet.rate);autosave()
            }else{throw LiveFault("未知训练动作")}
            return [:]
        case "mode":
            try fields("value");try editable()
            let value=try q.text("value")
            guard let mode=DisplayMode.allCases.first(where:{String(describing:$0)==value}) else{throw LiveFault("未知显示模式")}
            chooseMode(mode);return [:]
        case "fit":try fields();try editable();canvas.resetView();return [:]
        case "undo","redo":
            try fields();try editable()
            guard !(cmd=="redo" ? future:history).isEmpty else{throw LiveFault("没有可撤销或重做的改动")}
            let before=liveRevision
            undo(cmd=="redo")
            guard before != liveRevision else{throw LiveFault(note)}
            autosave();return [:]
        case "apply","validate","feed":
            try fields(cmd=="feed" ? "edits split tokens viewerDigest viewerID":"edits strict")
            if cmd != "validate"{try editable()}
            guard let edits=q["edits"] as? [ObjectMap],edits.count<=256,cmd=="validate" || !edits.isEmpty else{throw LiveFault("每批最多 256 个操作，写入不能为空")}
            if cmd=="feed"{return try feed(q,edits)}
            var next=sheet
            for (i,edit) in edits.enumerated(){
                do{
                    try next.applyLiveEdit(edit)
                    guard next.tiles.reduce(0,{$0+$1.data.count})<=6_000_000 else{throw LiveFault("数据超过工程容量")}
                }catch{throw LiveFault("第 \(i+1) 项 · "+error.localizedDescription,(error as? LiveFault)?.code ?? "invalid_edit")}
            }
            try next.resolveSamples(at:next.step)
            let p=try next.plan()
            try next.checkNames(edits,plan:p)
            let layout=liveLayout(next,p)
            var result=try checkedLayout(layout,query:q)
            if cmd=="validate" {
                let f=try engine.run(next,p).1
                var shapes=ObjectMap()
                for (id,d) in p.shapes {shapes[String(id)]=[d.r,d.c]}
                result["candidate"]=["loss":nullable(f.loss),"pending":p.pending,"ready":p.ready,"tables":next.tiles.count,"shapes":shapes] as ObjectMap
            }
            if cmd=="apply",result["error"]==nil {try commitLive(next,prepared:p,changingInterval:edits.allSatisfy{$0["action"] as? String=="sampleInterval"});result["applied"]=edits.count}
            return result
        default:throw LiveFault("未知命令")
        }
    }

    // A single main-thread commit invalidates any in-flight training result by generation.
    private func commitLive(_ next:Sheet,prepared:Plan?=nil,changingInterval:Bool=false)throws {
        let training=running
        if next==sheet{return}
        if sheet.sameExperiment(as:next) {
            let p=try prepared ?? next.plan()
            try next.lossState?.check(step:next.step)
            stop();remember();sheet=next;plan=p;clearSelection();refresh()
        }else{try apply(next,changingInterval:changingInterval)}
        autosave()
        if training && plan.ready{train(true)}
    }

    private func feed(_ q:ObjectMap,_ edits:[ObjectMap])throws->ObjectMap{
        let split=try q.text("split"),training=running
        guard ["train","validation"].contains(split) else{throw LiveFault("测试样本仅可预览")}
        if q["viewerDigest"] != nil || q["viewerID"] != nil {
            let selection=viewer.state
            guard try q.text("viewerDigest")==selection["digest"] as? String,
                  try q.text("viewerID",limit:256)==selection["id"] as? String,
                  split==selection["split"] as? String else{throw LiveFault("已切换语料或样本","stale_corpus")}
        }
        var sample=ValidationSample()
        for edit in edits {
            try edit.only("action id values")
            let id=try edit.int("id")
            guard try edit.text("action")=="values",sample.tables[id]==nil,let t=sheet.at(id),t.op == .input || t.op == .target
            else{throw LiveFault("仅能映射到输入表和目标表")}
            if split=="train",t.sampler != nil {throw LiveFault("请向取样来源表写入数据")}
            sample.tables[id]=try edit.floats(t.data.count)
        }
        var next=sheet
        if sheet.textTask == .dual{
            guard let graph=sheet.textGraph else{throw LiveFault("无法确定文字输入与监督表")}
            guard sample.tables.count==1,let input=sample.tables[graph.input.id],!input.isEmpty,let tokens=q["tokens"] as? [Any],tokens.count==input.count+1,
                  !sheet.words.isEmpty else{throw LiveFault("双层词表需要 N+1 个词号")}
            let ids=try tokens.map{try ["token":$0].int("token",0...(sheet.words.count-1))}
            guard ids.dropLast().map(Float.init)==input else{throw LiveFault("输入与词号不一致")}
            sample=ValidationSample(tokens:ids)
            if split=="train" {
                let names=ids.dropLast().enumerated().map{"\($0.offset+1)·"+sheet.words[$0.element]}
                next.edit(graph.input.id){$0.data=input;$0.columnNames=names}
                next.edit(graph.labels.id){t in
                    t.expression="-log(A[\(ids[1]+1),j])"
                    t.overrides=Dictionary(uniqueKeysWithValues:(1..<input.count).map{("0,\($0)","-log(A[\(ids[$0+1]+1),j])")})
                    t.columnNames=names.enumerated().map{$0.element+" → "+sheet.words[ids[$0.offset+1]]}
                }
                let prior=graph.input.columnNames
                for i in next.tiles.indices where prior != nil && next.tiles[i].columnNames==prior &&
                    plan.active.contains(next.tiles[i].id) && next.tiles[i].id != graph.labels.id {
                    next.tiles[i].columnNames=names
                    if next.tiles[i].rowNames==prior{next.tiles[i].rowNames=names}
                }
            }
        }else{
            guard q["tokens"]==nil else{throw LiveFault("该项目不使用单独词号")}
            for (id,values) in sample.tables {next.edit(id){$0.data=values}}
        }
        if split=="validation" {
            try setLoss(goal:sheet.lossState?.goal,sample:sample)
            if training && !running{train(true)}
        }else{
            for id in sample.tables.keys {try next.syncSourceText(for:id)}
            try next.resolveSamples(at:next.step)
            try commitLive(next)
        }
        return ["split":split,"applied":edits.count]
    }
}
