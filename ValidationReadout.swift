import Foundation

enum ValidationMode:Int {case sample,training,custom}

// One immutable forward pass. A different position reads another column without
// mutating a training input, the optimizer, or the archive's validation sample.
struct TokenReadout {
    let step:Int,words:[String],context:[Int],targets:[Int],matrix:[Float]
    let loss:Float?
    let correct:Int
    let column:Int
    let ranks:[Int]
    var target:Int?{targets.indices.contains(column) ? targets[column]:nil}
    var targetRank:Int?{target.flatMap{ranks.firstIndex(of:$0)}.map{$0+1}}
    func probability(_ id:Int)->Float {matrix[id*context.count+column]}
    func word(_ id:Int)->String{
        let w=words[id]
        return w==" " ? "␣":w.replacingOccurrences(of:"\n",with:"↵").replacingOccurrences(of:"\t",with:"⇥")
    }
    func selecting(_ pos:Int)->Self {
        let k=min(max(0,pos),context.count-1)
        let n=context.count
        let indices=words.indices.sorted{ a,b in
            let x=matrix[a*n+k],y=matrix[b*n+k]
            return x==y ? a<b:x>y
        }
        return Self(step:step,words:words,context:context,targets:targets,matrix:matrix,loss:loss,correct:correct,column:k,ranks:indices)
    }

    static func build(_ s:Sheet,graph g:Sheet.TextGraph,frame f:Frame,engine:MetalEngine,
                      mode:ValidationMode,prompt:String,answer:String,column:Int?)throws->Self {
        let words=s.words
        let ids:[Int],targets:[Int],matrix:[Float]?,loss:Float?
        switch mode {
        case .sample:
            guard let sample=s.lossState?.sample,let tokens=sample.tokens,tokens.count>1 else{throw Issue("未设置验证文本")}
            ids=Array(tokens.dropLast());targets=Array(tokens.dropFirst())
            if let cached=f.validationProbabilities {
                matrix=cached
                loss=s.lossState?.current.flatMap{$0.step==s.step ? $0.validation:nil}
            }else{
                let v=try engine.evaluateSample(s,sample,readout:g.probabilities.id)
                matrix=v.probabilities;loss=v.loss
            }
        case .training:
            let source=TokenSource(s)
            ids=source.ids
            if g.labels.op == .target {
                targets=g.labels.data.compactMap{Int(exactly:$0)}
            }else{targets=source.targets}
            matrix=f.values[g.probabilities.id]
            loss=f.batchLosses.indices.contains(s.batchIndex) ? f.batchLosses[s.batchIndex]:f.loss
        case .custom:
            let source=TokenSource(s)
            ids=try source.parse(prompt)
            guard !ids.isEmpty else{throw Issue("前文为空")}
            if g.task == .dual {
                guard ids.count==g.input.cols else{throw Issue("前文需 \(g.input.cols) 个词 · 当前 \(ids.count)")}
            }else if ids.count>256 {throw Issue("前文最多 256 个字")}
            let last=try source.parse(answer)
            guard last.count<=1 else{throw Issue("目标仅限一个词")}
            targets=Array(ids.dropFirst())+last
            // Evaluate only the ancestors of the real Softmax. There is no
            // artificial target for the final column when the answer is blank.
            var v=s,stack=[g.probabilities.id],keep=Set<Int>()
            while let key=stack.popLast() {
                if keep.insert(key).inserted,let t=s.at(key){stack+=t.wires.compactMap{$0}}
            }
            v.tiles.removeAll{!keep.contains($0.id)}
            v.groups=nil;v.plots=nil;v.lossState=nil;v.schedule=nil;v.batch=nil
            v.edit(g.input.id){$0.clearSample();$0.cols=ids.count;$0.data=ids.map(Float.init)}
            try v.syncSourceText(for:g.input.id)
            let p=try v.plan()
            guard p.shapes[g.probabilities.id]==Shape(words.count,ids.count) else{throw Issue("词表与概率表尺寸不符")}
            matrix=try engine.run(v,p,lossOnly:true,readout:g.probabilities.id).1.values[g.probabilities.id]
            loss=nil
        }
        let n=ids.count
        guard n>0,!words.isEmpty,ids.allSatisfy(words.indices.contains),targets.count<=n,
              targets.allSatisfy(words.indices.contains),let matrix,matrix.count==words.count*n else{
            throw Issue("没有匹配词表的概率输出")
        }
        var hits=0
        for j in ids.indices {
            var top=0,total=0.0
            for i in words.indices {
                let p=matrix[i*n+j]
                guard (0...1).contains(p) else{throw Issue("概率超出范围")}
                total+=Double(p)
                if p>matrix[top*n+j]{top=i}
            }
            guard abs(total-1)<0.001 else{throw Issue("词表概率未归一化")}
            if targets.indices.contains(j),top==targets[j]{hits+=1}
        }
        let result=Self(step:s.step,words:words,context:ids,targets:targets,matrix:matrix,loss:loss,
                        correct:hits,column:0,ranks:[])
        return result.selecting(column ?? n-1)
    }
}
