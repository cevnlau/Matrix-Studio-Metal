import Foundation

// Separate numerical CLI. The model can select a strategy but cannot supply
// reconstructed values, run code, or modify the snapshot or version ticket.
@main struct ReconstructCLI {
    static func main() {
        do { try run() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
            exit(1)
        }
    }
    // Re-evaluate only the isolated downstream subgraph. A second independent
    // input makes this optional check unavailable; never substitute its value.
    static func check(_ engine:MetalEngine,_ graph:OutputRoute,_ id:Int,_ x:[Float],_ end:Int,_ y:[Float])throws->Bool?{
        guard let d=graph.plan.shapes[id] else{return nil}
        var need=Set<Int>(),todo=[end]
        while let i=todo.popLast() {
            if !need.insert(i).inserted || i==id {continue}
            guard let t=graph.tiles[i],!t.op.loss,(!t.op.root || t.op == .weight) else{return nil}
            if t.op != .weight {todo+=t.wires.compactMap{$0}}
        }
        guard need.contains(id) else{return nil}
        var p=graph.plan;p.loss=nil;p.active=[]
        p.sequence=p.sequence.filter{need.contains($0.id)}.map{t in
            if t.id==id{return Tile(id,.input,"候选",0,0,[],d.r,d.c,x)}
            if t.op == .weight {var w=t;w.wires=[];w.inputRole=nil;return w}
            return t
        }
        let isolated=Sheet(title:"回代",tiles:p.sequence)
        guard let prediction=try engine.run(isolated,p,lossOnly:true,readout:end).1.values[end],prediction.count==y.count else{return false}
        return zip(prediction,y).allSatisfy{abs($0-$1)<=1e-5*max(1,abs($1))}
    }
    static func run() throws {
        let args=CommandLine.arguments
        guard args.count==3,["next","final"].contains(args[1]),(args[1]=="next" ? ["joint","direct"]:["replay","analytic","checked"]).contains(args[2]) else{throw Issue("msm-reconstruct next|final joint|direct|replay|analytic|checked")}
        let data=FileHandle.standardInput.readDataToEndOfFile()
        guard data.count<=128<<20 else{throw Issue("快照过大")}
        let req=try JSONDecoder().decode(TraceSnapshot.self,from:data)
        let local=args[1]=="next",method=args[2]
        let sheet=req.sheet,plan=try sheet.plan()
        let graph=OutputRoute(sheet,plan,method=="replay" ? try MetalEngine():nil)
        let checker=method=="checked" ? try MetalEngine():nil
        let batch=TraceBatch()
        var report=[ObjectMap]()
        for t in plan.sequence where t.inputRole != .text && t.inputRole != .vocabulary {
            let id=t.id
            guard let d=plan.shapes[id] else{continue}
            var row:ObjectMap=["id":id,"rows":d.r,"cols":d.c,"status":"start"]
            if let cut=graph.compression(t){row["cut"]=cut.port+1}
            let result:TraceResult
            if local || graph.jointTerminals(id) {
                let kids=plan.sequence.filter{!$0.op.root && $0.wires.contains(id)}
                if kids.isEmpty {report.append(row);continue}
                var observed=[Int:[Float]]()
                for k in kids {
                    guard let y=req.values[k.id],y.count==plan.shapes[k.id]?.count else{throw Issue("缺少观测值")}
                    observed[k.id]=y
                }
                // Use an independent exact inverse when possible. If any
                // coordinate is undetermined, combine every observed branch.
                if method=="direct",let hit=kids.lazy.compactMap({ k -> TraceResult? in
                    let trial=graph.solve(from:k.id,output:observed[k.id]!,to:id)
                    guard let last=trial.steps.last,last.id==id,last.values.count==d.count,
                          last.values.allSatisfy(\.isFinite),trial.status(0) == .unique else{return nil}
                    return trial
                }).first {result=hit}
                else {result=graph.nextStep(id,observations:observed,fixedIndices:local)}
            }else if let end=graph.primary(id),end != id,let y=req.values[end],y.count==plan.shapes[end]?.count {
                var candidate=graph.solve(from:end,output:y,to:id,batch:batch)
                if let checker,let last=candidate.steps.last,last.id==id,last.values.count==d.count,
                   last.values.allSatisfy({$0.isFinite && abs($0)<=Double(Float.greatestFiniteMagnitude)}),
                   let pass=try check(checker,graph,id,last.values.map(Float.init),end,y),!pass{
                    candidate=TraceResult(target:id)
                    candidate.stop("回代误差超出容差",.precision)
                }
                result=candidate
            }else{report.append(row);continue}
            var via=[Int]()
            for step in result.steps where step.id != id && !via.contains(step.id){via.append(step.id)}
            row["via"]=via
            var state=result.status(0)
            if let last=result.steps.last,last.id==id,result.steps.count>1,last.values.count==d.count,
               let i=last.values.firstIndex(where:{$0.isFinite}),result.status(i).solved {
                state=result.status(i)
                row["values"]=last.values.map{x -> Any in x.isFinite ? x as Any:NSNull()}
                row["missing"]=result.partial.rawValue
            }
            row["status"]=state.rawValue
            let note=result.failure ?? result.steps.last?.rule ?? state.title
            row["note"]=String((note.isEmpty ? state.title:note).prefix(120))
            report.append(row)
        }
        let output=try JSONSerialization.data(withJSONObject:report)
        guard output.count<=16<<20 else{throw Issue("报告过大")}
        FileHandle.standardOutput.write(output)
    }
}
