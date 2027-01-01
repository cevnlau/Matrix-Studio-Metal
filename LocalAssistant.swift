import AppKit

final class LocalAssistant {
    unowned let studio:Studio
    let models:ModelStore
    var executables:URL
    var resources:URL
    private(set) var job:LocalJob?
    private(set) var activity=""
    private(set) var result=""
    private(set) var failure=""
    private(set) var method=""
    var active:Bool {job != nil}
    var automatic:Bool{models.automatic && models.selected != nil}
    private var presentedPanel:AssistantWindow?
    var panel:AssistantWindow {
        if let presentedPanel{return presentedPanel}
        let panel=AssistantWindow(self)
        presentedPanel=panel
        return panel
    }
    private(set) var viewer:ModelInspector?
    var inspector:ModelInspector {
        if let viewer{return viewer}
        let v=ModelInspector(self);viewer=v;return v
    }
    init(_ s:Studio){
        studio=s
        models=ModelStore(directory:s.testing ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString):nil)
        executables=Bundle.main.executableURL!.deletingLastPathComponent()
        resources=Bundle.main.resourceURL ?? executables
        models.update={[weak self] in
            guard let self else{return}
            if self.studio.inverse && !self.models.importing {self.scheduleTrace()}
            self.update()
        }
    }
    func present(){panel.show()}
    // Closing a document must not open the model panel or deliver a pending
    // inference frame after its host Studio has gone away.
    func dispose(){
        clearTraceQueue()
        models.update=nil
        if models.importing {models.cancel()}
        job?.cancel();job=nil;traceJob=nil
        viewer?.close(closingWindow:true)
        viewer=nil
        if let window=presentedPanel?.window {
            if let sheet=window.attachedSheet {window.endSheet(sheet,returnCode:.cancel)}
            window.close()
        }
        presentedPanel=nil
    }
    func cancel(){
        clearTraceQueue()
        job?.cancel();job=nil;activity="";result="已取消";failure="";update()
    }
    func update(){
        panel.sync();studio.refresh()
        if traceAfterJob && !active {scheduleTrace()}
    }
    func fail(_ error:Error){
        failure=error.localizedDescription;activity="";job=nil;result=""
        studio.tell(failure);update()
    }
    private var followingTrace:Bool?
    private var traceJob:LocalJob?
    private var pendingTrace:DispatchWorkItem?
    private var traceAfterJob=false
    var tracing:Bool{active && job===traceJob}
    private func clearTraceQueue(){
        pendingTrace?.cancel();pendingTrace=nil;traceAfterJob=false
    }
    func suspendTrace(){
        clearTraceQueue()
        if tracing && followingTrace != nil {cancel()}
    }
    // Only computation commits and changes in model settings enqueue a refresh.
    // Repainting, selecting cells and importing a CLI report cannot feed back here.
    func scheduleTrace(){
        suspendTrace()
        guard automatic,studio.inverse,!studio.running,!studio.busy,
              studio.recoveryMap.edition==nil,!studio.plan.sequence.isEmpty else{return}
        let work=DispatchWorkItem{[weak self] in
            self?.pendingTrace=nil
            self?.automaticTrace()
        }
        pendingTrace=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35,execute:work)
    }
    func modeChanged(){
        clearTraceQueue()
        if active,let local=followingTrace,(!studio.inverse || studio.localRecovery != local){cancel()}
        automaticTrace()
    }
    func automaticTrace(){
        guard automatic,!models.importing,studio.inverse,!studio.running,!studio.busy,studio.welcome==nil,
              !studio.projectChanges.closed,!studio.projectChanges.reviewing,viewer?.isPresented != true,
              studio.recoveryMap.edition==nil,!studio.plan.sequence.isEmpty,models.current != nil else{return}
        if active {traceAfterJob=followingTrace==nil;return}
        trace(studio.localRecovery)
        if active {followingTrace=studio.localRecovery}
    }
    func automaticValidation(){
        guard automatic,!active,!studio.running,!studio.busy,studio.sheet.validationBinding==nil else{return}
        validate(auto:true)
    }

    private func begin(_ label:String,isTrace:Bool=false,_ action:(LocalJob,URL)throws->Void){
        guard !active else{return}
        guard let url=models.current else{present();return}
        guard !models.importing,studio.welcome==nil,!studio.running,!studio.busy else{fail(Issue("请先打开工程并暂停训练"));return}
        let task=LocalJob()
        followingTrace=nil;job=task;traceJob=isTrace ? task:nil;activity=label;failure="";result="";method=""
        update()
        do{try action(task,url)}catch{fail(error)}
    }
    // Only a pre-selected, typed command can reach the same checked handlers as
    // the CLI. The LLM never sees the socket, project ticket, or custom text.
    private func work<T>(_ task:LocalJob,_ operation:@escaping ()throws->T,_ apply:@escaping (T)throws->String){
        let s=studio,project=s.liveProject,step=s.sheet.step,revision=s.liveRevision
        let base=s.sheet.traceReports?.count ?? 0
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            let outcome=Result{try operation()}
            let cutoff=DispatchTime.now()+30
            func finish(){
                guard self.job===task else{return}
                if self.followingTrace != nil && ((s.sheet.traceReports?.count ?? 0) != base || self.viewer?.isPresented==true){
                    self.cancel();return
                }
                // Keep the completed result while the user drags. A later edit
                // can still cancel it, and the CLI rechecks the ticket at commit.
                if self.tracing && DispatchTime.now()<cutoff && !s.projectChanges.closed &&
                    (s.canvas.drag != nil || s.window.attachedSheet != nil || NSApp.modalWindow != nil){
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.15,execute:finish)
                    return
                }
                do{
                    // The trace ticket checks the exact computation, independently
                    // of layout and colour edits. Validation still needs its revision.
                    guard s.liveProject==project,(self.tracing || s.liveRevision==revision),s.sheet.step==step,!s.busy,!s.running,
                          !s.projectChanges.closed,!s.projectChanges.reviewing,s.welcome==nil
                    else{throw Issue("工程已变化，未写入本次结果")}
                    self.result=try apply(outcome.get())
                    self.job=nil;self.activity="";self.update()
                    if !self.panel.window.isVisible && !s.inverse{s.tell(self.result)}
                }catch{self.fail(error)}
            }
            DispatchQueue.main.async(execute:finish)
        }
    }
    func trace(_ local:Bool) {
        if !active {clearTraceQueue()}
        begin(local ? "正在从相邻下游表反推":"正在从模型输出反推",isTrace:true){task,model in
            let s=studio,bin=executables,res=resources,scope=local ? "next":"final"
            let response=try s.liveCommand(["command":"trace","value":"request","scope":scope])
            guard let ticket=response["ticket"] as? ObjectMap,!s.plan.sequence.isEmpty else{throw Issue("没有可反推的表格")}
            let snapshot=TraceSnapshot(s.sheet,s.frame)
            let tables=s.plan.sequence
            let fork=Dictionary(grouping:tables.flatMap{$0.wires.compactMap{$0}},by:{$0}).values.filter{$0.count>1}.count
            let lookup=tables.contains{$0.op.embedding}
            let summary="Scope \(scope). Nodes \(tables.count). Forks \(fork). Lookup \(lookup). Probability output \(tables.contains{$0.op == .softmax}). Matrices \(tables.filter{$0.op == .mat}.count)."
            let canReplay=lookup && tables.contains{$0.op == .softmax}
            let options=local ? ["Joint equations for all branches","Direct exact inverse first, then joint fallback"]:
                ["Analytic inversion of continuous operations",canReplay ? "Analytic plus vocabulary search and full Metal replay":"Analytic inversion and Metal forward check on independent paths"]
            let names=local ? ["joint","direct"]:["analytic",canReplay ? "replay":"checked"]
            let labels=local ? ["多路联立","直接求逆与联立"]:["解析求逆",canReplay ? "词库检索与回代":"解析求逆与回代"]
            work(task,{
                let index=try task.select(model,"trace",summary,options,bin,res)
                let bytes=try JSONEncoder().encode(snapshot)
                let report=try task.run(bin.appendingPathComponent("msm-reconstruct"),args:[scope,names[index]],input:bytes,resources:res)
                guard let rows=try JSONSerialization.jsonObject(with:report) as? [ObjectMap],!rows.isEmpty else{throw Issue("未生成有效报告")}
                return (index,rows)
            }){[self] index,rows in
                let author=String(model.deletingPathExtension().lastPathComponent.prefix(42))+" / "+names[index]
                let report:ObjectMap=["ticket":ticket,"author":author,"tables":rows]
                _=try s.liveCommand(["command":"trace","value":"write","report":report])
                method=labels[index]
                s.localRecovery=local
                if !s.inverse{s.chooseMode(.recovery)}else{s.updateBadges()}
                let solved=rows.filter{TraceStatus(rawValue:$0["status"] as? String ?? "")?.solved==true}
                let complete=solved.filter{row in
                    guard let values=row["values"] as? [Any] else{return false}
                    return !values.contains(where:{$0 is NSNull})
                }.count
                let some=solved.count-complete
                let parts=some==0 ? "":"  ·  部分 \(some)"
                return "\(local ? "从相邻下游表反推":"从模型输出反推")  ·  已还原 \(complete) 张表\(parts)  ·  v\(s.sheet.traceReports?.last?.version ?? 0)"
            }
        }
    }
    func validate(auto:Bool=false,probe:Bool=false){
        begin(probe ? "正在生成验证样本":"正在配置实时验证"){task,model in
            let s=studio,bin=executables,res=resources,c=s.validationComponent
            let panelAtStart=s.root.validation
            let candidates=ValidationChoice.all(s.sheet,s.plan)
            let manual=probe ? s.sheet.validationBinding:nil
            if let manual{try manual.check(s.sheet,s.plan)}
            guard !candidates.isEmpty || manual != nil else{throw Issue("找不到已连接的输入表和输出表")}
            work(task,{
                let binding:ValidationBinding
                if let manual{binding=manual}
                else {
                    let i=try task.select(model,"validation","Choose a validation binding. Language model: \(c.sheet.textGraph != nil).",candidates.map(\.description),bin,res)
                    binding=try candidates[i].spec.bind(c.sheet,c.plan)
                }
                let spec=binding.spec
                let original=try c.evaluate(binding,mode:spec.mode)
                var test:[Float]?
                if probe{
                    let choices=try ValidationChoice.probes(c.sheet,spec)
                    let i=try task.select(model,"validation","Choose a probe transformation for \(spec.view.rawValue), \(spec.metric.rawValue).",choices.map{$0.0},bin,res)
                    let data=choices[i].1
                    _=try c.evaluate(binding,mode:.custom,values:data)
                    test=data
                }
                return (binding,ValidationChoice.analysis(original),test)
            }){[self] binding,summary,test in
                guard (!auto || (s.root.validation != nil && panelAtStart===s.root.validation && s.sheet.validationBinding==nil)),s.root.validation?.editor==nil else{throw Issue("验证窗口已变化，未修改配置")}
                let b=binding.spec
                if s.sheet.validationBinding != binding {
                    _=try s.liveCommand(["command":"validation","value":"set","config":b.object])
                }
                if s.root.validation==nil{s.root.toggleProjectValidation()}
                method=b.metric.title
                if let test{
                    s.root.validation?.useProbe(test)
                    return "自定义试算  ·  \(test.count) 个输入值  ·  未设目标"
                }
                return summary
            }
        }
    }
}
