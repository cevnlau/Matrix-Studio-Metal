import AppKit
import Metal
import UniformTypeIdentifiers

struct ModelTensor:Decodable {
    let name:String,type:String,dims:[Int],bytes:Int?
    var shape:String{dims.map(String.init).joined(separator:" × ")}
    var title:String{name.isEmpty ? "—":name}
    var kind:String{type.uppercased()}
    var parameters:Int {dims.reduce(1){a,b in
        let product=a.multipliedReportingOverflow(by:b)
        return product.overflow ? 0:product.partialValue
    }}
    var block:Int? {
        let parts=name.split(separator:".",maxSplits:2)
        guard parts.count>1,parts.first=="blk" else{return nil}
        return Int(parts[1])
    }
    var layer:Int{block ?? (name.hasPrefix("output") ? -2:-1)}
}
struct ModelDirectory:Decodable {
    let name:String,architecture:String
    let blocks:Int,width:Int,heads:Int,context:Int
    let weights:[ModelTensor]
    var summary:String{
        var labels=[architecture]
        if blocks>0{labels.append("\(blocks) 层")}
        if width>0{labels.append("\(width) 维")}
        if heads>0{labels.append("\(heads) 个头")}
        if context>0{labels.append("上下文 \(context.formatted())")}
        labels.append("\(weights.count) 个张量")
        return labels.joined(separator:"   ·   ")
    }
}
struct ModelEvent:Decodable {
    let op:String,out:ModelTensor,inputs:[ModelTensor],values:[Double]
    let sources:[Int]?,offset:Int?,epsilon:Double?
    var cacheSource:Int?,viewSource:Int?
    // llama.cpp names tensors by zero-based block. Some intermediate fused
    // nodes have only an execution index, so keep their position in the block.
    func layer(after previous:Int)->Int{
        let name=out.name.split(separator:" ").first.map(String.init) ?? ""
        if name.hasPrefix("result_") || name=="norm" || name=="output" {return -2}
        if name.hasPrefix("embd") || name=="inp_embd"{return -1}
        if let dash=name.lastIndex(of:"-"),let n=Int(name[name.index(after:dash)...]),n>=0{return n}
        if let n=inputs.compactMap(\.block).first{return n}
        return previous
    }
}
struct ModelToken:Decodable {
    let id:Int,text:String,probability:Double?
    var display:String{text.replacingOccurrences(of:"\n",with:"↵").replacingOccurrences(of:"\t",with:"⇥").replacingOccurrences(of:" ",with:"␣")}
}
struct ModelRun:Decodable {
    let tokens:[ModelToken],top:[ModelToken],events:[ModelEvent],vocabulary:Int,truncated:Bool
    let generated:String?,generatedCount:Int?,finishReason:String?
    var storage:Data?,record:Data?
    var layers:[Int]{
        var last = -1
        return events.map{last=$0.layer(after:last);return last}
    }
}

// The same canvas shows the model. Edits are saved as independent GGUF copies.
final class ModelInspector:NSObject,NSTextViewDelegate {
    private unowned let owner:LocalAssistant
    var window:NSWindow{owner.studio.window}
    var isPresented:Bool{view.superview != nil}
    private var canOpen:Bool {
        guard !owner.studio.editPending else{
            owner.studio.tell("表格正在更新，请稍后再打开模型")
            return false
        }
        return true
    }
    private func mount(){
        let s=owner.studio
        if !isPresented {
            s.inspecting?.close()
            s.canvas.stopGroupMotion()
            s.canvas.pulses.stop()
            s.root.enterModel(view)
            s.modelModeChanged?()
        }
        if !s.testing{s.showWorkspace()}
        window.makeFirstResponder(owner.studio.canvas)
    }
    func close(closingWindow:Bool=false){
        guard isPresented || closingWindow else{return}
        pendingOpen=nil;cancel();clearPreview()
        guard isPresented else{return}
        let s=owner.studio
        window.makeFirstResponder(nil)
        view.removeFromSuperview()
        s.root.leaveModel(closingWindow:closingWindow)
        view.reset()
        if closingWindow {return}
        s.modelModeChanged?()
        if s.welcome != nil{s.presentChooserIfNeeded()}
        else{window.makeFirstResponder(s.canvas)}
    }
    let view=ModelHeader()
    private(set) var job:LocalJob?
    private var stream:ModelStream?
    private(set) var url:URL?
    private var identity:Identity?
    private var pendingOpen:((String)->Void)?
    private var preview:LocalJob?
    private var nextPreview=[WeightPage]()
    private var scheduled:DispatchWorkItem?
    private func clearPreview(){
        scheduled?.cancel();scheduled=nil
        preview?.cancel();preview=nil;nextPreview=[]
    }
    private func previewWeights(_ ids:[WeightPage]){
        guard nextPreview != ids else{return}
        nextPreview=ids
        if preview != nil || scheduled != nil{return}
        let work=DispatchWorkItem{[weak self] in self?.fetchPreview()}
        scheduled=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.018,execute:work)
    }
    private func fetchPreview(){
        scheduled=nil
        guard let url,let identity,!nextPreview.isEmpty,preview==nil else{return}
        let ids=nextPreview,task=LocalJob(),exe=owner.executables.appendingPathComponent("msm-model"),res=owner.resources
        preview=task
        DispatchQueue.global(qos:.utility).async{[weak self] in
            var values=[String:Data]()
            do{
                if try Identity(url)==identity {
                    let result=try task.run(exe,args:["slice",url.path],input:JSONEncoder().encode(ids.map{$0.spec}),resources:res)
                    if try Identity(url)==identity {values=try JSONDecoder().decode([String:Data].self,from:result)}
                }
            }catch{}
            let result=Dictionary(uniqueKeysWithValues:ids.map{($0,values[$0.key] ?? Data())})
            DispatchQueue.main.async{
                guard let self,self.preview===task else{return}
                self.preview=nil;self.nextPreview=[]
                self.view.graph.store(result)
            }
        }
    }
    private struct Identity:Equatable {
        let date:Date,size:Int,inode:UInt64
        init(_ url:URL)throws {
            let info:[FileAttributeKey:Any]
            do { info=try FileManager.default.attributesOfItem(atPath:url.path) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                throw Issue("找不到模型文件「\(url.lastPathComponent)」，请重新选择文件")
            }
            guard let d=info[.modificationDate] as? Date,let n=info[.size] as? Int,
                  let id=info[.systemFileNumber] as? NSNumber else{throw Issue("无法读取模型")}
            date=d;size=n;inode=id.uint64Value
        }
    }
    init(_ owner:LocalAssistant){
        self.owner=owner
        super.init()
        view.graph.measurements.inspector=self
        view.graph.request={[weak self] ids in self?.previewWeights(ids)}
        view.go.actionBlock={[weak self] in self?.toggleRun()}
        view.continuous.actionBlock={[weak self] in self?.toggleStream()}
        view.prompt.delegate=self
        view.prompt.submit={ [weak self] in self?.runFromField() }
    }
    func show(){
        guard canOpen else{return}
        if isPresented{mount()}
        else if let url{open(url)}
        else if let model=owner.models.current{open(model)}
        else{choose()}
    }
    func choose(){
        guard owner.studio.windowGroup != nil || canOpen else{return}
        let p=NSOpenPanel()
        p.title="打开模型";p.allowsMultipleSelection=owner.studio.windowGroup != nil
        if let type=UTType(filenameExtension:"gguf"){p.allowedContentTypes=[type]}
        if p.runModal() == .OK {owner.studio.receiveArchives(p.urls)}
    }
    func cancel(){
        view.graph.measurements.cancelStreamGradient()
        stream?.cancel();stream=nil
        job?.cancel();job=nil
        if let pendingOpen{pendingOpen("已停止自动推理，当前显示权重");return}
        let streaming=view.streaming && !view.awaitingFirstFrame
        view.streaming=false
        view.working(nil)
        if streaming,view.output != nil,let run=view.run,let text=run.generated{
            view.presentGenerated(text,count:run.generatedCount ?? 0,reason:"stopped")
        }
    }
    private struct WeightTarget {
        let source:URL,identity:Identity,tensor:ModelTensor,index:Int,row:Int,column:Int
    }
    private func weightTarget(_ k:Cell)throws->WeightTarget {
        guard job==nil else{throw Issue("请先停止当前任务，再修改权重")}
        let graph=view.graph
        guard isPresented,let url,let identity,let folder=view.folder,k.id>0,
              graph.path.nodes.indices.contains(k.id-1),let key=graph.path.nodes[k.id-1].weight,
              folder.weights.indices.contains(key),let d=graph.session?.plan.shapes[k.id],
              d.r>0,d.c>0,(0..<d.count).contains(k.i) else{throw Issue("请选择权重表中的数值")}
        let tensor=folder.weights[key],row=k.i/d.c,column=k.i%d.c
        guard tensor.parameters==d.count,try Identity(url)==identity else{throw Issue("模型文件已变化，请重新打开")}
        return WeightTarget(source:url,identity:identity,tensor:tensor,index:column*d.r+row,row:row,column:column)
    }
    func editWeight(_ k:Cell){
        do {
            let target=try weightTarget(k),graph=view.graph
            guard let s=graph.session,let previous=graph.value(k),previous.isFinite else{
                throw Issue("未读取到该权重，请等待加载完成后再试")
            }
            let title=graph.path.nodes[k.id-1].name+" · "+target.tensor.kind
            let subtitle="第 \(target.row+1) 行，第 \(target.column+1) 列"
            let raw=s.promptValue(title:title,subtitle:subtitle,initial:String(previous),numeric:true,acceptTitle:"存为副本…"){ text in
                guard let value=Float(text),value.isFinite else{throw Issue("请输入有限数值")}
                guard value != previous else{throw Issue("数值未变更")}
            }
            guard let raw,let value=Float(raw) else{return}
            let panel=NSSavePanel()
            panel.title="保存模型副本"
            panel.prompt="保存副本"
            panel.nameFieldStringValue=target.source.deletingPathExtension().lastPathComponent+"-编辑.gguf"
            panel.canCreateDirectories=true
            if let type=UTType(filenameExtension:"gguf"){panel.allowedContentTypes=[type]}
            let quantized = !["F32","F16","BF16"].contains(target.tensor.kind)
            panel.message=quantized ? "保留原模型。量化权重按块重算，实际值可能近似，同一块的其他权重也可能变化。":"保留原模型，保存后打开副本并重新推理。"
            guard panel.runModal() == .OK,let destination=panel.url else{return}
            guard url==target.source,identity==target.identity else{throw Issue("模型已切换，请重新选择权重")}
            writeCopy(k,value:value,destination:destination)
        }catch{owner.studio.root.notice.show(error.localizedDescription,model:view.graph)}
    }
    func writeCopy(_ k:Cell,value:Float,destination:URL){
        do{
            let target=try weightTarget(k),task=LocalJob()
            let bin=owner.executables.appendingPathComponent("msm-model")
            job=task
            view.working("正在保存模型副本")
            Task { @MainActor [weak self] in
                do {
                    let result=try await ModelWeightWriter.write(source:target.source,destination:destination,
                        tensor:target.tensor.name,index:target.index,value:value,executable:bin,job:task)
                    guard let self,self.job===task else{return}
                    guard self.url==target.source,self.identity==target.identity,
                          try Identity(target.source)==target.identity else{throw Issue("模型已变化，已保留副本，未自动切换")}
                    let graph=self.view.graph
                    graph.session?.autosave()
                    var feedback="已保存副本 · 实际值 \(result.actual)"
                    if result.blockSize>1 {feedback+=" · 同块共 \(result.changed) 个值变化"}
                    do{try graph.layout.copy(to:destination)}
                    catch{feedback+=" · 布局未复制"}
                    self.job=nil
                    self.load(destination,autoRun:true,edited:k,feedback:feedback)
                } catch {
                    guard let self,self.job===task else{return}
                    self.job=nil
                    self.view.working(nil,error:error.localizedDescription)
                    self.owner.studio.root.notice.show(error.localizedDescription,model:self.view.graph)
                }
            }
        }catch{owner.studio.root.notice.show(error.localizedDescription,model:view.graph)}
    }
    // Weight IDs remain stable across runs. Decoded operations may change,
    // so only carry positions and selection for weights to the next frame.
    private func retainingWeight(_ cell:Cell?,apply:()->Void) {
        guard let cell,cell.id>0,view.graph.path.nodes.indices.contains(cell.id-1),
              view.graph.path.nodes[cell.id-1].weight != nil else{apply();return}
        let b=owner.studio.canvas
        let position=(b.pan,b.mag,b.offsets,b.detail)
        apply()
        guard let s=view.graph.session,let d=s.plan.shapes[cell.id],(0..<d.count).contains(cell.i) else{return}
        (b.pan,b.mag)=(position.0,position.1)
        b.offsets=position.2.filter{ $0.key>0 && $0.key<=(view.folder?.weights.count ?? 0) }
        if let detail=position.3,detail>0,detail<=(view.folder?.weights.count ?? 0){b.detail=detail}
        s.select(cell)
    }
    func open(_ file:URL,autoRun:Bool?=nil){
        load(file,autoRun:autoRun ?? !owner.studio.testing)
    }
    private func load(_ file:URL,autoRun:Bool,edited:Cell?=nil,feedback:String?=nil){
        guard canOpen else{return}
        pendingOpen=nil
        cancel()
        mount()
        if !owner.studio.root.validationVisible{owner.studio.root.toggleValidation()}
        let path=file.standardizedFileURL.resolvingSymlinksInPath()
        execute("inspect",path,Data(),prepare:{(folder:ModelDirectory) in ModelSnapshot(folder,nil)}){[weak self] weights,key in
            guard let self else{return}
            let folder=weights.directory
            // Stage the new graph while its first evaluation runs. When the
            // user cancels or inference is unsupported, show the weights once.
            let commit:(ModelSnapshot?,String?)->Void={ [weak self] initial,error in
                guard let self else{return}
                self.pendingOpen=nil
                guard (try? Identity(path))==key else{
                    self.view.working(nil,error:"模型文件已变化，请重新打开")
                    return
                }
                self.clearPreview()
                self.url=path;self.identity=key
                self.view.graph.layout.open(path)
                self.retainingWeight(edited){self.view.present(initial ?? weights,file:path,weights:weights)}
                self.owner.studio.recordOpenedModel(path)
                self.window.title="Matrix Studio Metal "+studioVersion+" · "+path.lastPathComponent
                self.window.makeFirstResponder(self.owner.studio.canvas)
                self.view.working(nil,error:error)
                if let feedback{self.owner.studio.root.notice.show(feedback,model:self.view.graph)}
            }
            guard autoRun else{commit(nil,nil);return}
            if view.prompt.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                view.prompt.stringValue="你好"
            }
            // Leave headroom for the context and Metal buffers. A model that
            // exceeds the device recommendation remains open for manual runs.
            let ram=ProcessInfo.processInfo.physicalMemory
            let workingSet=owner.studio.engine.device.recommendedMaxWorkingSetSize
            let budget=min(ram-ram/8,workingSet>0 ? workingSet:ram)
            if UInt64(key.size)+(1<<29)>budget {
                commit(nil,"模型较大，自动推理可能超出内存预算，可手动点「推理一步」")
                return
            }
            pendingOpen={reason in commit(nil,reason)}
            execute("trace",path,Data(view.prompt.stringValue.utf8),identity:key,
                    prepare:{(run:ModelRun) in ModelSnapshot(folder,run)}){initial,_ in
                commit(initial,nil)
            }
        }
    }
    private func runFromField(){if job==nil && view.go.isEnabled{toggleRun()}}
    func textDidChange(_ obj:Notification){
        if view.streaming{cancel()}
        view.clearRun()
        view.working(nil)
    }
    func toggleRun(){
        if job != nil{cancel();return}
        guard let url,let folder=view.folder,!view.prompt.stringValue.isEmpty else{window.makeFirstResponder(view.prompt);return}
        view.prepareRun()
        execute("trace",url,Data(view.prompt.stringValue.utf8),identity:identity,
                prepare:{(run:ModelRun) in ModelSnapshot(folder,run)}){[weak self] snapshot,_ in
            self?.view.present(snapshot)
        }
    }
    func toggleStream(){
        if job != nil{cancel();return}
        guard let url,let expected=identity,let folder=view.folder,!view.prompt.stringValue.isEmpty else{window.makeFirstResponder(view.prompt);return}
        let input=Data(view.prompt.stringValue.utf8)
        let task=LocalJob(),bin=owner.executables.appendingPathComponent("msm-model"),resources=owner.resources
        job=task
        view.prepareRun()
        view.streaming=true
        view.working("连续推理中")
        let delivery=ModelStream(folder)
        stream=delivery
        Task { @MainActor [weak self] in
            var failure:String?
            do {
                for try await frame in delivery.frames {
                    // Cancellation, reopening even the same file and a new run
                    // each invalidate all queued callbacks for the old session.
                    guard let self,self.job===task else{return}
                    let graph=self.view.graph
                    let gradient=await graph.measurements.prepareGradient(frame.snapshot,for:graph,owner:task)
                    guard self.job===task else{return}
                    self.view.present(frame.snapshot,predecessor:frame.previous,prepared:gradient)
                    await Task.yield()
                }
            }catch{failure=error.localizedDescription}
            guard let self,self.job===task else{return}
            self.stream=nil;self.job=nil;self.view.streaming=false
            self.view.working(nil,error:failure)
        }
        DispatchQueue.global(qos:.userInitiated).async{
            let result=Result<Void,Error>{
                guard try Identity(url)==expected else{throw Issue("模型文件已变化，请重新打开")}
                try LocalModel.inspect(url,expected:nil)
                let files=FileManager.default
                let scratch=files.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                try files.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                defer{try? files.removeItem(at:scratch)}
                var frame=0,finished=false,previous:ModelRun?
                let decoder=JSONDecoder()
                _=try task.run(bin,args:["stream",url.path,scratch.path],input:input,resources:resources){line in
                    if line.count<4096,let error=(try? decoder.decode([String:String].self,from:line))?["error"]{throw Issue(error)}
                    var run=try decoder.decode(ModelRun.self,from:line)
                    guard run.generated != nil,run.generatedCount != nil,!finished,frame<128 else{throw Issue("连续推理记录不完整")}
                    guard try Identity(url)==expected else{throw Issue("模型文件已变化，请重新打开")}
                    let file=scratch.appendingPathComponent(String(frame))
                    run.record=line
                    run.storage=try Data(contentsOf:file,options:.alwaysMapped)
                    try files.removeItem(at:file)
                    finished=run.finishReason != nil
                    frame+=1
                    try delivery.send(run,previous:previous)
                    previous=run
                }
                guard finished else{throw Issue("连续推理提前结束")}
            }
            delivery.finish(result)
        }
    }
    private func execute<T:Decodable,Payload>(_ command:String,_ path:URL,_ data:Data,identity expected:Identity?=nil,
                                               prepare:@escaping (T)->Payload,_ apply:@escaping (Payload,Identity)->Void){
        let task=LocalJob(),bin=owner.executables.appendingPathComponent("msm-model"),resources=owner.resources
        job=task
        view.working(command=="trace" ? (pendingOpen != nil ? "正在推理 · "+path.lastPathComponent:"推理中"):"读取中")
        DispatchQueue.global(qos:.userInitiated).async {[weak self] in
            let outcome=Result<(Payload,Identity),Error>{
                let key=try Identity(path)
                guard expected==nil || expected==key else{throw Issue("模型文件已变化，请重新打开")}
                try LocalModel.inspect(path,expected:nil)
                let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                let scratch=temp.appendingPathComponent("events")
                let record=command=="trace"
                if record {try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
                defer{if record{try? FileManager.default.removeItem(at:temp)}}
                let bytes=try task.run(bin,args:[command,path.path]+(record ? [scratch.path]:[]),input:data,resources:resources)
                guard try Identity(path)==key else{throw Issue("模型文件已变化，请重新打开")}
                let value=try JSONDecoder().decode(T.self,from:bytes)
                if var run=value as? ModelRun {
                    run.record=bytes
                    run.storage=try Data(contentsOf:scratch,options:.alwaysMapped)
                    if let ready=run as? T{return (prepare(ready),key)}
                }
                return (prepare(value),key)
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,self.job===task else{return}
                self.job=nil
                switch outcome{
                case .success(let (value,key)):self.view.working(nil);apply(value,key)
                case .failure(let error):
                    if let fallback=self.pendingOpen{fallback(error.localizedDescription)}
                    else{self.view.working(nil,error:error.localizedDescription)}
                }
            }
        }
    }
}

extension ModelInspector {
    func analysisSource()->AnalysisSource?{
        guard let url,let identity else{return nil}
        return AnalysisSource(model:url,executable:owner.executables.appendingPathComponent("msm-model"),
                              resources:owner.resources,unchanged:{try Identity(url)==identity})
    }
}
