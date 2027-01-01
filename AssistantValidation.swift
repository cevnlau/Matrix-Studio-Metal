import Foundation

struct ValidationChoice {
    let spec:ValidationSpec
    let description:String
    static func all(_ sheet:Sheet,_ plan:Plan)->[Self] {
        let sample=sheet.lossState?.sample
        var choices=[Self]()
        func append(_ x:Tile,_ y:Tile,_ target:Int?,_ metric:ValidationSpec.Metric,_ view:ValidationSpec.View,_ words:Bool=false){
            guard let size=plan.shapes[y.id],let input=plan.shapes[x.id],choices.count<16 else{return}
            let available=words ? sample?.tokens != nil:sample?.tables[x.id] != nil && (target==nil || sample?.tables[target!] != nil)
            let b=ValidationSpec(input:x.id,output:y.id,target:target,view:view,metric:metric,labels:words ? .words:.rows,source:available ? .validation:.training)
            guard !choices.contains(where:{$0.spec==b}),(try? b.bind(sheet,plan)) != nil else{return}
            let text="Input \(x.id) \(input.r)x\(input.c) to \(String(describing:y.op)) \(y.id) \(size.r)x\(size.c), \(b.source.rawValue), \(b.metric.rawValue), \(b.view.rawValue)"
            choices.append(Self(spec:b,description:text))
        }
        if let g=sheet.textGraph {
            for metric in [ValidationSpec.Metric.accuracy,.crossEntropy]{
                append(g.input,g.probabilities,g.labels.id,metric,.probability,true)
            }
            return choices
        }
        let tables=plan.sequence
        let used=Set(tables.flatMap{$0.wires.compactMap{$0}})
        var ends=[(Tile,Int?,Op?)]()
        if let loss=plan.loss.flatMap(sheet.at),let output=loss.wires.first.flatMap({$0}).flatMap(sheet.at),!output.op.loss {
            let y=loss.wires.count>1 ? loss.wires[1]:nil
            ends.append((output,y.flatMap{sheet.at($0)?.op == .target ? $0:nil},loss.op))
        }
        for t in tables where (t.op == .output || !used.contains(t.id)) && !t.op.root && !t.op.loss && !ends.contains(where:{$0.0.id==t.id}) {
            ends.append((t,nil,nil))
        }
        for (y,target,op) in ends {
            for x in tables where x.op == .input && x.inputRole != .text && x.inputRole != .vocabulary && choices.count<16 {
                if target != nil && op == .mse {
                    append(x,y,target,.mse,.bars);append(x,y,target,.mae,.heatmap)
                }else if target != nil && (op == .ce || op == .nll) {
                    append(x,y,target,.accuracy,y.op == .softmax ? .probability:.bars)
                    if y.op == .softmax{append(x,y,target,.crossEntropy,.probability)}
                }else {
                    append(x,y,nil,.none,y.op == .softmax ? .probability:.bars)
                    append(x,y,nil,.none,.heatmap)
                }
            }
        }
        return choices
    }

    static func probes(_ sheet:Sheet,_ spec:ValidationSpec)throws->[(String,[Float])]{
        guard let x=sheet.at(spec.input),x.data.count<=256,!x.data.isEmpty else{throw Issue("生成样本支持 1 至 256 个输入值")}
        guard x.sampler==nil else{throw Issue("请先选择未按步取样的验证输入")}
        let data=x.data
        let discrete=sheet.tiles.contains{$0.op.embedding && $0.wires.last==x.id}
        var options=[("Reverse position order",Array(data.reversed())),("Repeat first value",Array(repeating:data[0],count:data.count)),("Zero baseline",Array(repeating:Float(0),count:data.count))]
        if discrete {
            if let lookup=sheet.tiles.first(where:{$0.op.embedding && $0.wires.last==x.id}),let id=lookup.wires[0],let w=sheet.at(id){
                let size=lookup.op == .lookupRows ? w.rows:w.cols
                if size>1 {options.append(("Next valid index",data.map{($0+1).truncatingRemainder(dividingBy:Float(size))}))}
            }
        }else{
            options.append(("Attenuate magnitude",data.map{$0*0.5}))
            options.append(("Unit baseline",Array(repeating:1,count:data.count)))
        }
        var seen=Set<[Float]>([data])
        return options.filter{seen.insert($0.1).inserted}
    }
    static func analysis(_ report:ValidationReport)->String{
        let score=report.score==nil ? "":report.spec.metric.title+" "+report.scoreLabel
        if let classes=report.classes {
            var misses=0
            for c in classes.indices where report.sortedRows(c).first != classes[c] {misses+=1}
            return "\(score)  ·  错误 \(misses) / \(classes.count)"
        }
        if let targets=report.targets,targets.count==report.values.count {
            let errors=zip(report.values,targets).map{abs(Double($0)-Double($1))}
            if let i=errors.indices.max(by:{errors[$0]<errors[$1]}) {
                return score+"  ·  最大偏差 "+String(format:"%.5g",errors[i])+"  ·  第 \(i/report.shape.c+1) 行 \(i%report.shape.c+1) 列"
            }
        }
        return report.output.name+"  ·  \(report.shape.r) × \(report.shape.c)"
    }
}
