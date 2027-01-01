import Foundation

struct ModelOutputReading {
    let tokenID:Int,probability:Double,isTarget:Bool
    let gradient:Double,relative:Double?
}

// Only the terminal Softmax is common to the observed decoders. Candidate
// probabilities are a cross-check, never a substitute for complete logits.
struct ModelOutputAnalysis {
    let scoreID:Int,probabilityID:Int,top:[ModelToken]
    private let probabilities:[Double]
    private(set) var topIndex=0
    var count:Int{probabilities.count}
    var targetID:Int{top[topIndex].id}
    func quotedTarget(limit:Int)->String {
        let text=top[topIndex].display
        // A model can select punctuation, a line break, or an invisible token.
        // Keep the closing quote visible and never put raw controls in the strip.
        guard !text.isEmpty,!text.unicodeScalars.contains(where:{
            $0.properties.generalCategory == .control || $0.properties.isBidiControl ||
            CharacterSet.newlines.contains($0)
        }) else{return "#\(targetID)"}
        let prefix=text.prefix(limit)
        let suffix=prefix.endIndex==text.endIndex ? "":"…"
        return "「\(prefix)\(suffix)」"
    }
    init?(run:ModelRun,path:ModelPath){
        let n=run.vocabulary
        guard !run.truncated,(1...2_097_152).contains(n),run.top.count==min(8,n),
              let index=path.probabilities,path.nodes.indices.contains(index),
              let score=path.nodes[index].sources.first,path.nodes.indices.contains(score),
              path.nodes[score].event==run.events.count-1,let e=run.events.last,
              e.out.parameters==n,["F32","F16"].contains(e.out.kind),
              let data=run.storage,let start=e.offset,start>=0,start<=data.count,(data.count-start)/4>=n,
              let first=run.top.first,let best=run.read(e,first.id),best.isFinite,
              let last=run.top.last,let cutoff=run.read(e,last.id) else{return nil}
        let ids=Set(run.top.map(\.id))
        guard ids.count==run.top.count,ids.allSatisfy({(0..<n).contains($0)}) else{return nil}
        var p=[Double](repeating:0,count:n)
        let sum=data.withUnsafeBytes { (raw:UnsafeRawBufferPointer)->Double in
            var total=0.0
            for i in p.indices {
                let z=raw.loadUnaligned(fromByteOffset:start+i*4,as:Float.self)
                guard z<=best,z<=cutoff || ids.contains(i) else{return .nan}
                p[i]=exp(Double(z)-Double(best));total+=p[i]
            }
            return total
        }
        guard sum.isFinite,sum>0 else{return nil}
        for i in p.indices{p[i] /= sum}
        var previous=1.0
        for token in run.top {
            guard let value=token.probability,value>=0,value<=previous,
                  abs(value-p[token.id])<=1e-8*max(value,p[token.id]) else{return nil}
            previous=value
        }
        scoreID=score+1;probabilityID=index+1;top=run.top;probabilities=p
    }
    @discardableResult mutating func select(_ index:Int)->Bool{
        guard top.indices.contains(index),probabilities[top[index].id]>0 else{return false}
        topIndex=index;return true
    }
    func reading(_ id:Int)->ModelOutputReading?{
        guard probabilities.indices.contains(id) else{return nil}
        let p=probabilities[id],target=id==targetID
        // A zero probability can be masking or underflow. In either case
        // the observed probability cannot identify a finite score difference.
        return ModelOutputReading(tokenID:id,probability:p,isTarget:target,
            gradient:target ? 1-p : -p,relative:p>0 ? log(p)-log(probabilities[targetID]):nil)
    }
}

extension ModelGraph {
    func outputReading(_ k:Cell)->ModelOutputReading?{
        guard let a=outputAnalysis else{return nil}
        if k.id==a.probabilityID,a.top.indices.contains(k.i){return a.reading(a.top[k.i].id)}
        guard k.id==a.scoreID,let d=session?.plan.shapes[k.id],(0..<d.count).contains(k.i) else{return nil}
        return a.reading((k.i%d.c)*d.r+k.i/d.c)
    }
    func markedCandidate(_ id:Int)->Int?{
        guard outputMode == .gradient || outputMode == .recovery,
              let a=outputAnalysis,id==a.probabilityID else{return nil}
        return a.topIndex
    }
    func gradient(_ k:Cell)->Float?{
        guard outputMode == .gradient else{return nil}
        if let x=outputReading(k) {
            // This table contains probabilities. Logits live on the preceding table.
            let v=Float(k.id==outputAnalysis?.probabilityID ? (x.isTarget ? 1/x.probability:0):x.gradient)
            return v.isFinite ? v:nil
        }
        guard let v=measurements.value(k,graph:self),v.isFinite else{return nil}
        return v
    }
    func reconstruction(_ k:Cell)->Float?{
        guard outputMode == .recovery,k.id != outputAnalysis?.probabilityID else{return nil}
        if outputReading(k) != nil {return .infinity}
        return measurements.value(k,graph:self)
    }
    func measurementPaint(_ k:Cell)->(C,C)?{
        let unknown=(color(0x272729),muted)
        switch outputMode{
        case .none:return nil
        case .change:
            guard let (delta,peak)=measurements.delta(k,graph:self) else{return nil}
            return paint(delta,peak:peak,grad:nil,heat:false)
        case .gradient:
            guard let v=gradient(k) else{return unknown}
            return paint(nil,peak:0,grad:v,heat:true)
        case .recovery:
            if k.id==outputAnalysis?.probabilityID{return (color(0x414147),white)}
            guard let v=reconstruction(k) else{return unknown}
            if v == .infinity{return (Chrome.multiCell,color(0xffe6b7))}
            return v.isFinite ? (Chrome.recoveredCell,.white):unknown
        }
    }
    private func analysisStatus(_ k:Cell)->String{
        if let e=measurements.failure{return e}
        if measurements.computing{return outputMode == .gradient ? "正在计算梯度…":"正在反推…"}
        return outputMode == .gradient ? "无可用梯度":"未判定"
    }
    func outputCaption(_ id:Int)->String?{
        guard outputMode != .none else{return nil}
        let key=session?.selected.flatMap{$0.id==id ? $0:nil}
        if outputMode == .change{
            if let key,let (v,_)=measurements.delta(key,graph:self){return String(format:"与上次推理相比  Δ %+.6g",v)}
            return measurements.previous==nil && run != nil ? "暂无上次推理记录":nil
        }
        guard let a=outputAnalysis else{return "待推理"}
        if outputMode == .gradient {
            if let key{
                guard let v=gradient(key) else{return analysisStatus(key)}
                return "目标词\(a.quotedTarget(limit:8)) · 梯度 "+String(format:"%+.6g",v)
            }
            if id==a.scoreID || id==a.probabilityID{return "目标词\(a.quotedTarget(limit:12)) · 对数概率梯度"}
            if path.prompt==id-1{return "离散词号 · 无梯度"}
            return nil
        }
        if id==a.probabilityID{return "参照词\(a.quotedTarget(limit:12)) · 观测概率"}
        if id==a.scoreID{return "参照词\(a.quotedTarget(limit:8)) · 绝对分数多解"}
        if let key {
            guard let v=reconstruction(key),!v.isNaN else{return analysisStatus(key)}
            guard v.isFinite else{return "多解"}
            guard let x=value(key),x.isFinite else{return "可还原"}
            return String(format:"反推 %.6g  ·  Δ %.3g",v,abs(x-v))
        }
        if let r=measurements.report,let i=path.nodes[id-1].event{
            let n=r.solved[i]
            return n>0 ? "可还原 \(n) / \(r.counts[i])":r.many[i]>0 ? "多解":"未判定"
        }
        return nil
    }
    func outputDetail(_ k:Cell)->String?{
        guard outputMode != .none else{return nil}
        if outputMode == .change{
            guard let (d,_)=measurements.delta(k,graph:self) else{return "没有可比较的上次推理值"}
            return String(format:"相对上次同一位置  Δ %+.8g",d)
        }
        guard let a=outputAnalysis else{return outputCaption(k.id)}
        if outputMode == .gradient{
            guard let v=gradient(k) else{return analysisStatus(k)}
            let name=k.id==a.probabilityID ? "概率":k.id==a.scoreID ? "分数":"当前值"
            return "目标 #\(a.targetID)  ·  ∂ln p目标 / ∂\(name) = "+String(format:"%+.8g",v)
        }
        if let x=outputReading(k){
            guard let delta=x.relative else{return "概率为 0 · 无法从概率还原有限分数差"}
            return "ln(p\(x.tokenID)/p\(a.targetID)) = "+String(format:"%+.7g",delta)+"  ·  全部分数同时 +1，概率不变"
        }
        guard let v=reconstruction(k),!v.isNaN else{return analysisStatus(k)}
        guard v.isFinite else{return "多解 · 不能唯一确定原值"}
        guard let x=value(k) else{return String(format:"反推 %.8g",v)}
        return String(format:"原值 %.8g  ·  反推 %.8g  ·  |Δ| %.4g",x,v,abs(x-v))
    }
    func focusOutput(){
        guard let a=outputAnalysis,let b=session?.canvas else{return}
        b.stopGroupMotion();b.detail=nil
        b.locate(Cell(a.probabilityID,a.topIndex))
    }
    func refreshOutput(){
        measurements.refresh(self)
        session?.inspecting?.close()
        session?.canvas.needsDisplay=true
        session?.root.modelValidation?.sync()
        outputChanged?()
    }
}
