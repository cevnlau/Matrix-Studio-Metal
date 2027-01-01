import Foundation

extension ModelGraph {
    // A detached, editable experiment. The original GGUF and the source logits
    // remain untouched. Only the new per-row biases participate in SGD.
    func editableOutput() throws -> Sheet {
        guard let a=outputAnalysis,let run,let output=run.events.last,
              let data=run.storage,let start=output.offset,
              let goal=a.top[a.topIndex].probability,goal>Double(Float.leastNormalMagnitude) else{
            throw Issue("需要一次完整推理，并选择一个有有效概率的目标词")
        }
        var scores=[Float](),labels=[String]()
        for (i,token) in a.top.enumerated() {
            guard let score=run.read(output,token.id),score.isFinite else{throw Issue("候选分数无法用有限数值表示")}
            scores.append(score)
            let word=token.display.replacingOccurrences(of:"\0",with:"")
            labels.append("\(i) · "+(word.isEmpty ? "#\(token.id)":String(word.prefix(64))))
        }
        let remaining=a.count-a.top.count
        if remaining>0 {
            // logsumexp over every *other* token, not 1-sum(top), which
            // would lose small tails to cancellation. O(1) extra storage.
            let ids=Set(a.top.map(\.id))
            var maximum = -Double.infinity,weight=0.0
            data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                for i in 0..<a.count where !ids.contains(i) {
                    let z=Double(raw.loadUnaligned(fromByteOffset:start+i*4,as:Float.self))
                    if z == -.infinity {continue}
                    if z>maximum {weight=weight*exp(maximum-z)+1;maximum=z}
                    else{weight+=exp(z-maximum)}
                }
            }
            if weight>0 {
                labels.append("\(labels.count) · 其余\(remaining)项")
                scores.append(Float(maximum+log(weight)))
            }
        }
        // Verify representability after converting the aggregate score to MSM's Float32.
        guard let maximum=scores.max() else{throw Issue("没有可用的候选词")}
        let peak=Double(maximum)
        let expScores=scores.map{exp(Double($0)-peak)}
        let total=expScores.reduce(0,+)
        guard a.top.indices.allSatisfy({abs(expScores[$0]/total-(a.top[$0].probability ?? .nan))<=2e-6}) else{
            throw Issue("合并其余词后精度不足，未生成工程")
        }
        let n=scores.count
        func table(_ id:Int,_ op:Op,_ name:String,_ x:Double,_ y:Double,_ inputs:[Int?],_ values:[Float],_ column:String)->Tile{
            var t=Tile(id,op,name,x,y,inputs,n,1,values)
            t.viewH=Double(n*25+101);t.rowNames=labels;t.columnNames=[column]
            return t
        }
        let logits=table(1,.input,"候选与其余合计",0,0,[],scores,"分数")
        let bias=table(2,.weight,"可训练偏置",0,405,[],Array(repeating:0,count:n),"偏置")
        var adjusted=table(3,.formula,"调整后分数",408,202,[1,2],[],"分数")
        adjusted.bindings=["A","B"];adjusted.expression="A[i,j]+B[i,j]"
        let probabilities=table(4,.softmax,"下一词概率",816,202,[3],[],"概率")
        var target=Tile(5,.target,"目标候选",816,610,[],1,1,[Float(a.topIndex)])
        target.columnNames=["编号 0–\(n-1)"];target.rowNames=["目标"]
        var loss=Tile(6,.nll,"交叉熵",1224,420,[4,5])
        loss.columnNames=["−ln p"];loss.rowNames=["损失"]
        let name=String((folder?.name ?? "").prefix(64))
        let result=Sheet(title:(name.isEmpty ? "模型":name)+" · 输出层实验",tiles:[logits,bias,adjusted,probabilities,target,loss])
        _=try result.plan()
        return result
    }
}
