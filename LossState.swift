import Foundation

struct LossPoint:Codable,Equatable {
    var step:Int
    var train:Float
    var validation:Float?
}

struct ValidationSample:Codable,Equatable {
    var tables:[Int:[Float]] = [:]
    var tokens:[Int]? = nil
}

struct LossState:Codable,Equatable {
    var goal:Float? = nil
    var sample:ValidationSample? = nil
    var points=LossSeries()
    // Edits and reopening evaluate a preview at the same step. Only a completed
    // optimizer step can add to history or consume a pending model change.
    private(set) var preview:LossPoint? = nil
    private(set) var unavailable:Bool? = nil
    private(set) var pending:String? = nil
    var current:LossPoint? { unavailable==true ? nil:(preview ?? points.last) }

    func check(step:Int)throws{
        if let goal=goal,!goal.isFinite || goal<0 {throw Issue("目标 Loss 无效")}
        // The series decoder checks every value, its order and segment starts.
        guard (points.last?.step ?? -1) <= step, (pending?.count ?? 0)<=80 else{throw Issue("Loss 记录无效")}
        if let p=preview {
            guard p.step==step,p.train.isFinite,p.validation?.isFinite != false else{throw Issue("Loss 读数无效")}
        }
    }
    mutating func markChange(_ reason:String){
        guard let last=points.last,last.step>0 else{return}
        if pending==nil || reason=="权重变更" {pending=reason}
    }
    mutating func disconnect(){
        sample=nil;preview=nil;unavailable=true
    }
    mutating func observe(_ item:LossPoint){
        if item.step==0 {
            points=LossSeries([item])
            pending=nil
        }
        unavailable=nil
        preview=item==points.last ? nil:item
    }
    mutating func record(_ item:LossPoint){
        if let last=points.last,item.step<=last.step {observe(item);return}
        points.append(item,boundary:pending)
        pending=nil;preview=nil;unavailable=nil
    }

}

extension Sheet {
    // Presentation edits and layout changes do not start a new experiment.
    func sameExperiment(as other:Sheet,ignoringWeights:Bool=false)->Bool {
        guard batch==other.batch,words==other.words,tiles.count==other.tiles.count else{return false}
        return zip(tiles,other.tiles).allSatisfy{ a,b in
            a.sampler==b.sampler && a.inputRole==b.inputRole && a.id==b.id && a.op==b.op && a.wires==b.wires && a.rows==b.rows && a.cols==b.cols &&
            a.expression==b.expression && a.overrides==b.overrides && a.bindings==b.bindings &&
            a.transform==b.transform && a.maskFuture==b.maskFuture && a.factor==b.factor && ((ignoringWeights && a.op == .weight) || a.data==b.data)
        }
    }

    // Only the graph feeding the loss defines the model for this timeline.
    // Ignore other readouts, validation wiring, presentation and input values.
    func lossBoundary(comparedTo old:Sheet)->String? {
        func path(_ sheet:Sheet)->[Int:Tile] {
            let byID=Dictionary(uniqueKeysWithValues:sheet.tiles.map{($0.id,$0)})
            var todo=sheet.tiles.filter{$0.op.loss}.map{$0.id}
            var found=[Int:Tile]()
            while let id=todo.popLast() {
                guard found[id]==nil,let t=byID[id] else{continue}
                found[id]=t
                todo.append(contentsOf:t.wires.compactMap{$0})
            }
            return found
        }
        let before=path(old),after=path(self)
        guard before.keys==after.keys else{return "模型结构变更"}
        for (id,t) in after where t.op == .weight {
            if let a=before[id],a.op == .weight,a.data != t.data {return "权重变更"}
        }
        // Dual text corpora encode shifted target IDs as formula indices.
        let oldText=old.textGraph,newText=textGraph
        for (id,t) in after {
            guard let a=before[id],a.op==t.op,a.wires==t.wires else{return "模型结构变更"}
            if t.op == .input || t.op == .target {continue}
            if oldText?.task == .dual,newText?.task == .dual,
               oldText?.labels.id==id,newText?.labels.id==id,
               t.rows==a.rows,t.cols==a.cols {continue}
            if t.rows != a.rows || t.cols != a.cols || t.expression != a.expression ||
                t.overrides != a.overrides || t.bindings != a.bindings || a.transform != t.transform ||
                a.maskFuture != t.maskFuture || a.factor != t.factor {return "模型结构变更"}
        }
        return nil
    }

    enum TextTask {case character,dual}
    struct TextGraph {
        let task:TextTask
        let input:Tile,lookup:Tile,labels:Tile,probabilities:Tile
    }
    // Trace the actual loss branch. Don't bind a second, unconnected copy of a lookup.
    var textGraph:TextGraph?{
        guard !words.isEmpty else{return nil}
        let outputs=tiles.filter{$0.op.loss}
        guard outputs.count==1,let loss=outputs.first else{return nil}
        let task:TextTask,labels:Tile,probs:Tile
        func upstream(_ t:Tile,_ side:Int)->Tile?{
            guard t.wires.indices.contains(side),let id=t.wires[side] else{return nil}
            return at(id)
        }
        if loss.op == .nll,let y=upstream(loss,1),y.op == .target,let p=upstream(loss,0),p.op == .softmax {
            task = .character;labels=y;probs=p
        }else if loss.op == .meanLoss,let y=upstream(loss,0),y.op == .formula,
                 y.expression?.hasPrefix("-log(A[")==true,y.wires.count==1,
                 let p=upstream(y,0),p.op == .softmax {
            task = .dual;labels=y;probs=p
        }else{return nil}
        var seen=Set<Int>(),stack=[probs],lookups=[Tile]()
        while let t=stack.popLast(){
            guard seen.insert(t.id).inserted else{continue}
            if t.op.embedding{lookups.append(t);continue}
            stack.append(contentsOf:t.wires.compactMap{$0.flatMap(at)})
        }
        guard lookups.count==1,let lookup=lookups.first,upstream(lookup,0) != nil,
              let input=upstream(lookup,1),input.op == .input,input.rows==1,labels.cols==input.cols else{return nil}
        return TextGraph(task:task,input:input,lookup:lookup,labels:labels,probabilities:probs)
    }
    var textTask:TextTask?{textGraph?.task}
    var tokenInput:Tile? {
        guard !words.isEmpty else{return nil}
        let inputs=Set(tiles.filter{$0.op.embedding}.compactMap{$0.wires.indices.contains(1) ? $0.wires[1]:nil})
        if inputs.count==1,let id=inputs.first{return at(id)}
        if inputs.count>1{return textGraph?.input}
        // Disconnected legacy projects still retain their named word-ID input.
        let named=tiles.filter{$0.op == .input && $0.rows==1 && ($0.rowNames==["词号"] || $0.name=="前文词号")}
        return named.count==1 ? named.first:nil
    }
    func vocabularyMember(_ tile:Tile)->Bool{
        if words.isEmpty{return false}
        if tile.op.embedding{return true}
        if tile.op == .input{return tokenInput?.id==tile.id}
        return tile.op == .weight && (tiles.contains{$0.op.embedding && $0.wires.first==tile.id} ||
            (tile.rowNames?.count==words.count && tile.rows==words.count))
    }
    func inputTables(_ p:Plan)->[Tile] {
        tiles.filter{p.active.contains($0.id) && $0.inputRole != .vocabulary && $0.inputRole != .text && ($0.op == .input || $0.op == .target)}
    }
    // Preset experiments have separate, explicitly defined evaluation examples.
    // No automatic split, perturbation or substitution is made for custom graphs.
    func presetValidation()->ValidationSample? {
        if let graph=textGraph,graph.task == .dual,graph.input.data==[258,27,117,51,132],words.count==4096 {
            let ids=["杯子","比","箱子","更","小","。"].compactMap{words.firstIndex(of:$0)}
            if ids.count==6{return ValidationSample(tokens:ids)}
        }
        if sameExperiment(as:Self.demo(2),ignoringWeights:true){
            let ids="箱子很大。杯子很小。".compactMap{words.firstIndex(of:String($0))}
            return ValidationSample(tokens:ids)
        }
        let features:[Float]=[0.21,-0.48,0.57,0.68,-0.29,0.37]
        if sameExperiment(as:Self.demo(0),ignoringWeights:true){
            return ValidationSample(tables:[1:features,5:[0.45,-0.55,-0.35,0.52,0.61,0.49,-0.14,0.79,0.65,0.46]])
        }
        if sameExperiment(as:Self.demo(1),ignoringWeights:true){
            return ValidationSample(tables:[1:features,8:[0.19,0.35,-0.07,0.34,0.09,0.27,-0.34,0.18]])
        }
        return nil
    }

    func validationSheet(_ sample:ValidationSample,using known:Plan?=nil)throws->Sheet {
        var v=self
        v.lossState=nil;v.batch=nil
        if let ids=sample.tokens {
            guard let graph=textGraph,sample.tables.isEmpty,(2...257).contains(ids.count),
                  ids.allSatisfy({words.indices.contains($0)}) else{throw Issue("验证词号无效")}
            let x=ids.dropLast().map(Float.init),y=ids.dropFirst().map(Float.init)
            guard x != graph.input.data else{throw Issue("验证输入与训练输入相同")}
            v.edit(graph.input.id){$0.clearSample();$0.cols=x.count;$0.data=x}
            try v.syncSourceText(for:graph.input.id)
            switch graph.task {
            case .character:
                v.edit(graph.labels.id){$0.clearSample();$0.cols=y.count;$0.data=y}
            case .dual:
                guard x.count==graph.input.cols else{throw Issue("验证样本需要 \((graph.input.cols)+1) 个词")}
                // The formula stores shifted labels in formula references, with one-based row numbers.
                v.edit(graph.labels.id){ t in
                    t.expression="-log(A[\(ids[1]+1),j])"
                    t.overrides=Dictionary(uniqueKeysWithValues:(1..<x.count).map{("0,\($0)","-log(A[\(ids[$0+1]+1),j])")})
                }
            }
        }else{
            let roots=inputTables(try known ?? plan())
            guard !roots.isEmpty,Set(sample.tables.keys)==Set(roots.map(\.id)) else{throw Issue("验证表与当前输入不匹配")}
            for t in roots {
                guard let data=sample.tables[t.id],data.count==t.data.count,data.allSatisfy(\.isFinite) else{throw Issue(t.name+" 验证尺寸不符")}
                v.edit(t.id){$0.data=data}
                try v.syncSourceText(for:t.id)
            }
            guard roots.contains(where:{$0.op == .input && $0.data != sample.tables[$0.id]}) else{throw Issue("验证输入与训练输入相同")}
        }
        return v
    }
}

extension MetalEngine {
    func validationLoss(_ sheet:Sheet,_ sample:ValidationSample)throws->Float {
        try evaluateSample(sheet,sample,readout:nil).loss
    }
    func evaluateSample(_ sheet:Sheet,_ sample:ValidationSample,readout:Int?,using known:Plan?=nil)throws->(loss:Float,probabilities:[Float]?,timing:[String:Double]) {
        let test=try sheet.validationSheet(sample,using:known)
        // Reuse only the program within this exact training plan. Always
        // substitute the current weights and the fixed validation sample.
        let plan=try known?.cache.testPlan(sample){try test.plan()} ?? test.plan()
        let result=try run(test,plan,lossOnly:true,readout:readout).1
        guard let value=result.loss else{throw Issue("验证样本缺少损失输出")}
        return (value,readout.flatMap{result.values[$0]},result.timing)
    }
    func measured(_ source:Sheet,frame:Frame,using known:Plan?=nil,trained:Bool=false,metrics:(([String:Double])->Void)?=nil,capture:(([Float])->Void)?=nil)throws->Sheet {
        var sheet=source
        guard let loss=frame.loss else{sheet.lossState?.disconnect();return sheet}
        var state=source.lossState ?? LossState(sample:source.presetValidation())
        var validation:Float?
        if let sample=state.sample {
            let key=capture == nil ? nil:source.textGraph?.probabilities.id
            let f=try evaluateSample(source,sample,readout:key,using:known)
            metrics?(f.timing)
            if let probabilities=f.probabilities {capture?(probabilities)}
            validation=f.loss
        }
        let reading=LossPoint(step:source.step,train:loss,validation:validation)
        if trained {state.record(reading)}else{state.observe(reading)}
        sheet.lossState=state
        return sheet
    }
    func trainingStep(_ source:Sheet,_ p:Plan,previous:Frame,captureValidation:Bool=false)throws->(Sheet,Frame){
        guard source.step<999_999_999 else{throw Issue("训练步数超出存档范围")}
        let start=ProcessInfo.processInfo.systemUptime
        let (s,f)=try run(source,p,previous:previous)
        let measuredAt=ProcessInfo.processInfo.systemUptime
        var shown=f
        let result=try measured(s,frame:f,using:p,trained:true,metrics:{ times in
            for (key,ms) in times {shown.timing["validation."+key]=ms}
        },capture:captureValidation ? {shown.validationProbabilities=$0}:nil)
        let end=ProcessInfo.processInfo.systemUptime
        shown.timing["measurementMs"]=(end-measuredAt)*1000
        shown.timing["workerMs"]=(end-start)*1000
        return (result,shown)
    }
}
