import AppKit
import Accelerate

// Both operations consume the immutable recording of this particular decoding
// step. The helper streams its result to disk. No full-size parameter tensors
// are ever constructed in the application.
struct ModelMeasurementFile {
    struct Weight:Decodable {let mode:String,offset:Int?,rows:[Int]?}
    struct Index:Decodable {
        let offsets:[Int],unsupported:[String],promptOffset:Int?
        let weights:[String:Weight]?,auxiliary:[String:[Float]]?
    }
    let index:Index,data:Data,counts:[Int],peaks:[Float],weights:ModelWeightGradient?
    let solved:[Int],many:[Int]
    init(index:Index,data:Data,run:ModelRun,folder:ModelDirectory,path:ModelPath,gradient:Bool)throws{
        self.index=index;self.data=data
        counts=run.events.map{$0.out.parameters}
        guard index.offsets.count==counts.count else{throw Issue("分析记录与运算图不匹配")}
        var p=[Float](repeating:0,count:counts.count)
        var known=[Int](repeating:0,count:counts.count),ambiguous=known
        let sizes=counts
        try data.withUnsafeBytes{(raw:UnsafeRawBufferPointer) in
            for (i,offset) in index.offsets.enumerated() where offset != -1 {
                let n=sizes[i]
                guard offset>=0,offset%4==0,offset<=raw.count,n>0,n<=(raw.count-offset)/4,
                      let base=raw.baseAddress else{throw Issue("分析结果不完整")}
                let a=base.advanced(by:offset).assumingMemoryBound(to:Float.self)
                if gradient {vDSP_maxmgv(a,1,&p[i],vDSP_Length(n))}
                else {
                    var k=0,m=0
                    for j in 0..<n {
                        if a[j].isFinite {k+=1}
                        else if a[j] == .infinity {m+=1}
                    }
                    known[i]=k;ambiguous[i]=m
                }
            }
        }
        peaks=p;solved=known;many=ambiguous
        weights=gradient ? ModelWeightGradient(run:run,folder:folder,path:path):nil
    }
    fileprivate func load(_ start:Int,_ at:Int)->Float?{
        guard start>=0,at>=0,start<=data.count,at<(data.count-start)/4 else{return nil}
        return data.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:start+4*at,as:Float.self)}
    }
    func event(_ i:Int,_ at:Int)->Float?{
        guard counts.indices.contains(i),at>=0,at<counts[i] else{return nil}
        return load(index.offsets[i],at)
    }
    func weight(_ i:Int,_ tensor:ModelTensor,_ at:Int)->Float? {
        if let aux=index.auxiliary?[tensor.name],aux.indices.contains(at){return aux[at]}
        if let weights {return weights.value(i,at,gradient:event)}
        guard let spec=index.weights?[tensor.name] else{return nil}
        switch spec.mode {
        case "multiple":return .infinity
        case "dense":return load(spec.offset ?? -1,at)
        case "rows":
            guard let w=tensor.dims.first,w>0,let keys=spec.rows else{return nil}
            guard let row=keys.firstIndex(of:at/w) else{return .infinity}
            return load(spec.offset ?? -1,row*w+at%w)
        default:return nil
        }
    }
}

final class ModelMeasurements {
    weak var inspector:ModelInspector?
    private var job:LocalJob?
    private var streamTask:LocalJob?
    var updatingGradient:Bool{streamTask != nil}
    struct PreparedGradient {
        let target:Int
        let result:Result<ModelMeasurementFile,Error>
    }

    func cancelStreamGradient(){
        streamTask?.cancel()
        streamTask=nil
    }

    // The consumer awaits just one preview. The decoder and projection worker
    // both keep running and retain only their newest undelivered frame.
    @MainActor func prepareGradient(_ snapshot:ModelSnapshot,for graph:ModelGraph,owner:LocalJob)async->PreparedGradient? {
        guard let run=snapshot.trace,let inspector,let source=inspector.analysisSource() else{return nil}
        while inspector.job===owner,graph.outputMode == .gradient,
              let target=graph.streamTarget(snapshot) {
            let task=LocalJob()
            streamTask=task
            inspector.view.validation?.sync()
            let result=await Task.detached(priority:.userInitiated){
                Result{try source.calculate(run:run,folder:snapshot.directory,path:snapshot.path,
                                            task:task,target:target,gradient:true,scope:"g\(target)")}
            }.value
            // A mode or target change cancels this candidate, never the
            // decoded text. Re-evaluate the selection before committing it.
            guard streamTask===task else{continue}
            streamTask=nil
            guard inspector.job===owner,graph.outputMode == .gradient else{return nil}
            if graph.streamTarget(snapshot)==target{return PreparedGradient(target:target,result:result)}
        }
        return nil
    }
    private var pending:DispatchWorkItem?
    private var cache=[String:ModelMeasurementFile]()
    private(set) var report:ModelMeasurementFile?
    private(set) var failure:String?
    private(set) var previous:ModelRun?
    private var memo=[Cell:Float]()
    private var peaks=[Int:Float]()
    private var inks=[Int:C]()
    var computing:Bool{job != nil}
    func cancel(){
        cancelStreamGradient()
        pending?.cancel();pending=nil
        job?.cancel();job=nil
        report=nil;failure=nil;memo.removeAll();inks.removeAll()
    }
    func reset(){
        cancel();previous=nil;peaks.removeAll();cache.removeAll()
    }
    func replace(previous old:ModelRun?,reset:Bool){
        let saved=reset ? nil:(old ?? previous)
        self.reset()
        previous=saved
    }
    func refresh(_ graph:ModelGraph,prepared:PreparedGradient?=nil){
        cancel()
        guard let analysis=graph.outputAnalysis,let run=graph.run,let directory=graph.folder,
              let inspector,let source=inspector.analysisSource() else{return}
        let mode=graph.outputMode
        guard mode == .gradient || mode == .recovery else{return}
        let gradient=mode == .gradient
        let key=gradient ? "g\(analysis.targetID)":(graph.localRecovery ? "next":"final")
        if gradient,let prepared,prepared.target==analysis.targetID {
            switch prepared.result {
            case .success(let value):cache[key]=value;report=value
            case .failure(let error):failure=error.localizedDescription
            }
            return
        }
        if let value=cache[key]{report=value;return}
        let task=LocalJob(),path=graph.path,target=analysis.targetID
        job=task
        let start=DispatchWorkItem{[weak self,weak graph] in
            guard let self,let graph,self.job===task else{return}
            self.pending=nil
            DispatchQueue.global(qos:.userInitiated).async{[weak self,weak graph] in
                let outcome=Result{
                    try source.calculate(run:run,folder:directory,path:path,task:task,target:target,gradient:gradient,scope:key)
                }
                DispatchQueue.main.async{[weak self,weak graph] in
                    guard let self,let graph,self.job===task else{return}
                    self.job=nil
                    switch outcome {
                    case .success(let value):
                        if gradient {self.cache=self.cache.filter{!$0.key.hasPrefix("g")}}
                        self.cache[key]=value;self.report=value
                    case .failure(let e):self.failure=e.localizedDescription
                    }
                    self.inks.removeAll()
                    graph.session?.canvas.needsDisplay=true
                    graph.session?.root.modelValidation?.sync()
                    graph.session?.inspecting?.contentViewController?.view.subviews.compactMap{$0 as? Detail}.first?.refreshValues()
                    graph.outputChanged?()
                }
            }
        }
        // Debounce manual changes. Prepared streaming gradients return above.
        pending=start
        DispatchQueue.main.asyncAfter(deadline:.now()+(inspector.view.streaming && !gradient ? 0.35:0.04),execute:start)
    }
    func value(_ k:Cell,graph g:ModelGraph)->Float? {
        guard let report,let session=g.session,g.path.nodes.indices.contains(k.id-1),
              let shape=session.plan.shapes[k.id],(0..<shape.count).contains(k.i) else{return nil}
        let stage=g.path.nodes[k.id-1],index=k.i%shape.c*shape.r+k.i/shape.c
        if g.path.prompt==k.id-1,let offset=report.index.promptOffset{return report.load(offset,index)}
        if let e=stage.event{return report.event(e,index)}
        if let w=stage.weight,let folder=g.folder {
            if let v=memo[k]{return v}
            let v=report.weight(w,folder.weights[w],index)
            if memo.count>32768 {memo.removeAll(keepingCapacity:true)}
            memo[k]=v
            return v
        }
        return nil
    }
    // Changes compare like-for-like executions. The top-eight table is joined
    // by vocabulary ID rather than rank, which may change at every token.
    func delta(_ k:Cell,graph g:ModelGraph)->(Float,Float)?{
        guard let previous,let run=g.run,let d=g.session?.plan.shapes[k.id],
              g.path.nodes.indices.contains(k.id-1) else{return nil}
        if let x=g.outputReading(k),k.id==g.outputAnalysis?.probabilityID {
            guard let old=previous.top.first(where:{$0.id==x.tokenID})?.probability else{return nil}
            let peak=run.top.compactMap{new->Double? in
                guard let p=new.probability,let q=previous.top.first(where:{$0.id==new.id})?.probability else{return nil}
                return abs(p-q)
            }.max() ?? 0
            return (Float(x.probability-old),Float(peak))
        }
        guard let i=g.path.nodes[k.id-1].event,previous.events.indices.contains(i) else{return nil}
        let now=run.events[i],old=previous.events[i],j=k.i%d.c*d.r+k.i/d.c
        guard old.out.name==now.out.name,old.op==now.op,old.out.dims==now.out.dims,old.sources==now.sources,
              let a=run.read(now,j),let b=previous.read(old,j),a.isFinite,b.isFinite else{return nil}
        if peaks[i]==nil,let first=run.storage,let second=previous.storage,let x=now.offset,let y=old.offset,
           d.count<=(first.count-x)/4,d.count<=(second.count-y)/4 {
            var peak:Float=0
            first.withUnsafeBytes{(one:UnsafeRawBufferPointer) in
                second.withUnsafeBytes{(two:UnsafeRawBufferPointer) in
                    let u=one.baseAddress!.advanced(by:x).assumingMemoryBound(to:Float.self)
                    let v=two.baseAddress!.advanced(by:y).assumingMemoryBound(to:Float.self)
                    var work=[Float](repeating:0,count:4096)
                    for pos in stride(from:0,to:d.count,by:4096){
                        let n=vDSP_Length(min(4096,d.count-pos))
                        vDSP_vsub(v+pos,1,u+pos,1,&work,1,n)
                        var m:Float=0;vDSP_maxmgv(work,1,&m,n)
                        if m.isFinite {peak=max(peak,m)}
                    }
                }
            }
            peaks[i]=peak
        }
        return (a-b,peaks[i] ?? abs(a-b))
    }
    func overview(_ id:Int,_ graph:ModelGraph)->C?{
        guard graph.outputMode == .gradient || graph.outputMode == .recovery else{return nil}
        if let ink=inks[id]{return ink}
        var ink=color(0x67676b)
        if let report,graph.path.nodes.indices.contains(id-1){
            let node=graph.path.nodes[id-1]
            if let e=node.event,report.index.offsets[e]>=0 {
                if graph.outputMode == .gradient{
                    ink=paint(nil,peak:0,grad:report.peaks[e],heat:true).0
                }else if report.solved[e]>0{ink=Chrome.traceSolved}
                else if report.many[e]>0{ink=Chrome.traceMany}
            }else if let w=node.weight,let name=graph.folder?.weights[w].name,
                     let mode=report.index.weights?[name]?.mode {
                ink=mode=="multiple" ? Chrome.traceMany:Chrome.traceSolved
            }
        }
        inks[id]=ink
        return ink
    }
}

extension ModelInspector {
    struct AnalysisSource {
        let model:URL,executable:URL,resources:URL
        let unchanged:()throws->Bool
        func calculate(run:ModelRun,folder:ModelDirectory,path:ModelPath,task:LocalJob,target:Int,
                       gradient:Bool,scope:String)throws->ModelMeasurementFile{
            guard let raw=run.record,let storage=run.storage,try unchanged() else{throw Issue("推理记录已变化，请重新推理")}
            let fm=FileManager.default,dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer{try? fm.removeItem(at:dir)}
            let source=dir.appendingPathComponent("frame"),dest=dir.appendingPathComponent("result")
            try storage.write(to:source)
            var data=try JSONSerialization.data(withJSONObject:["storage":source.path,"target":target,"scope":scope] as [String:Any])
            data.removeLast();data.append(contentsOf:",\"run\":".utf8);data.append(raw);data.append(125)
            let result=try task.run(executable,args:[gradient ? "gradient":"recovery",model.path,dest.path],input:data,resources:resources)
            guard try unchanged() else{throw Issue("模型文件已变化，请重新打开")}
            let index=try JSONDecoder().decode(ModelMeasurementFile.Index.self,from:result)
            let bytes=try Data(contentsOf:dest,options:.alwaysMapped)
            return try ModelMeasurementFile(index:index,data:bytes,run:run,folder:folder,path:path,gradient:gradient)
        }
    }
}
