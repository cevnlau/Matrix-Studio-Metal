import Foundation

// A project stores a binding, never a copy of the chart or an external script.
// All IDs refer to logical tables, independent of layout and transposed views.
struct ValidationSpec:Codable,Equatable {
    enum View:String,Codable,CaseIterable {
        case bars,heatmap,probability
        var title:String {switch self{case .bars:return "条形图";case .heatmap:return "热力图";case .probability:return "概率分布"}}
    }
    enum Metric:String,Codable,CaseIterable {
        case none,mse,mae,accuracy,crossEntropy
        var title:String {switch self{case .none:return "仅输出";case .mse:return "均方误差";case .mae:return "平均绝对误差";case .accuracy:return "准确率";case .crossEntropy:return "交叉熵"}}
    }
    enum Labels:String,Codable,CaseIterable {
        case rows,words,indices
        var title:String {switch self{case .rows:return "表格行名";case .words:return "项目词库";case .indices:return "行号"}}
    }
    enum Source:String,Codable {case training,validation}
    var input:Int,output:Int,target:Int? = nil
    var view:View = .bars
    var metric:Metric = .none
    var labels:Labels = .rows
    var source:Source = .training
    // These values belong to this observation, never to the optimizer's held-out set.
    var sampleValues:[Float]?=nil,sampleTargets:[Float]?=nil
    var arithmetic:ArithmeticReadout?=nil

    var mode:ValidationMode {source == .validation ? .sample:.training}

    func bind(_ sheet:Sheet,_ plan:Plan)throws->ValidationBinding {
        guard let x=sheet.at(input),x.op == .input,x.inputRole != .text,x.inputRole != .vocabulary,
              let y=sheet.at(output),!y.op.loss,y.op != .input,y.op != .target,y.op != .weight,
              let size=plan.shapes[output] else{throw Issue("请选择有效的输入表和输出表")}
        if let values=sampleValues {
            guard values.count==x.data.count,values.allSatisfy(\.isFinite) else{throw Issue("独立验证输入尺寸不符")}
        }
        if let values=sampleTargets {
            guard sampleValues != nil,target != nil,values.allSatisfy(\.isFinite),
                  values.count==size.count || (values.count==size.c && metric != .mse && metric != .mae)
            else{throw Issue("独立验证目标需要绑定目标表，数量需与输出一致")}
        }
        if sampleValues != nil && target != nil && sampleTargets==nil && metric != .none {
            throw Issue("请填写独立验证目标，或将指标切换为仅输出")
        }
        try arithmetic?.check(input:x.data.count,shape:size)
        var branch=Set<Int>(),stack=[output]
        while let id=stack.popLast() {
            if branch.insert(id).inserted,let tile=sheet.at(id){stack+=tile.wires.compactMap{$0}}
        }
        guard branch.contains(input) else{throw Issue("输出未接入所选输入")}
        if labels == .words && sheet.words.count != size.r {throw Issue("词库数量与输出行数不符")}
        if let target {
            guard let t=sheet.at(target),let d=plan.shapes[target] else{throw Issue("目标表未连接")}
            let shifted=t.op == .formula && sheet.textGraph?.labels.id==target && sheet.textGraph?.probabilities.id==output
            guard (t.op == .target || shifted),!branch.contains(target) else{throw Issue("目标表应独立于输出")}
            guard (metric == .mse || metric == .mae) ? d==size:(d==size || d==Shape(1,size.c)) else{throw Issue("目标表与输出尺寸不符")}
            branch.insert(target)
        }else if metric != .none {throw Issue("该指标需要目标表")}
        // Ignore values, optimizer steps, cosmetic edits and unrelated branches.
        var nodes=sheet.tiles.filter{branch.contains($0.id)}
        for i in nodes.indices {
            nodes[i].data=[]
            nodes[i].sampler=nil
            if nodes[i].id==target {nodes[i].expression=nil;nodes[i].overrides=nil}
        }
        let structural=Sheet(title:"",tiles:nodes,words:labels == .words ? sheet.words:[])
        return ValidationBinding(spec:self,wiring:try structural.traceKey())
    }
}

struct ValidationBinding:Codable,Equatable {
    let spec:ValidationSpec,wiring:String
    func check(_ sheet:Sheet,_ plan:Plan)throws {
        guard (try? spec.bind(sheet,plan))==self else{throw Issue("验证绑定已变化，请重新配置")}
    }
}

struct ValidationReport {
    let step:Int,spec:ValidationSpec,output:Tile,shape:Shape,values:[Float],names:[String]
    let targets:[Float]?,classes:[Int]?,score:Double?,loss:Float?
    let source:ValidationMode
    var fixedLoss:Float?=nil
    var equation:EquationResult?=nil
    func sortedRows(_ col:Int)->[Int] {
        let rows=Array(0..<shape.r)
        guard spec.view == .probability else{return rows}
        return rows.sorted{a,b in
            let x=values[a*shape.c+col],y=values[b*shape.c+col]
            return x==y ? a<b:x>y
        }
    }
    func targetValue(_ row:Int,_ col:Int)->Float? {
        guard let targets,targets.count==shape.count else{return nil}
        return targets[row*shape.c+col]
    }
    var scoreLabel:String {
        guard let score else{return "—"}
        return spec.metric == .accuracy ? String(format:"%.2f%%",score*100):String(format:"%.6g",score)
    }
}

// The same API backs the native panel, the CLI and isolated component tests.
// A custom observation only reads a private forward pass. No optimizer is called.
struct ValidationComponent {
    let sheet:Sheet,plan:Plan,frame:Frame,engine:MetalEngine
    func evaluate(_ binding:ValidationBinding,mode:ValidationMode,values:[Float]?=nil,targets:[Float]?=nil)throws->ValidationReport {
        try binding.check(sheet,plan)
        let b=binding.spec
        var data=sheet,p=plan
        let result:Frame
        let isolated=mode == .custom || (mode == .sample && b.sampleValues != nil)
        switch mode {
        case .training:result=frame
        case .sample where !isolated:
            guard let sample=sheet.lossState?.sample else{throw Issue("未设置验证样本")}
            guard sample.tables[b.input] != nil || (sample.tokens != nil && sheet.textGraph?.input.id==b.input)
                else{throw Issue("验证样本未包含所选输入")}
            if let target=b.target,sample.tables[target]==nil && (sample.tokens==nil || sheet.textGraph?.labels.id != target) {throw Issue("验证样本缺少目标")}
            data=try sheet.validationSheet(sample,using:plan)
            p=try plan.cache.testPlan(sample){try data.plan()}
            result=try engine.run(data,p,lossOnly:true,readout:b.output).1
        case .sample,.custom:
            let proposed=mode == .sample ? b.sampleValues:values
            guard let t=data.at(b.input),let values=proposed,values.count==t.data.count,values.allSatisfy(\.isFinite) else{throw Issue("自定义输入尺寸不符")}
            data.edit(b.input){$0.clearSample();$0.data=values}
            try data.syncSourceText(for:b.input)
            var stack=[b.output],keep=Set<Int>()
            while let id=stack.popLast(){
                if keep.insert(id).inserted,let node=data.at(id){stack+=node.wires.compactMap{$0}}
            }
            data.tiles.removeAll{!keep.contains($0.id)}
            data.validationBinding=nil;data.traceReports=nil
            data.groups=nil;data.plots=nil;data.schedule=nil;data.lossState=nil;data.batch=nil
            p=try data.plan()
            result=try engine.run(data,p,lossOnly:true,readout:b.output).1
        }
        guard let d=p.shapes[b.output],let output=data.at(b.output),let matrix=result.values[b.output],
              matrix.count==d.count,matrix.allSatisfy(\.isFinite) else{throw Issue("输出表没有完整读数")}
        var target:[Float]?
        if isolated {target=mode == .custom ? targets:b.sampleTargets}
        else if let id=b.target,let t=data.at(id) {
            if t.op == .formula {target=TokenSource(data).targets.map(Float.init)}
            else {target=t.data}
        }
        let names:[String]
        if b.labels == .words {
            guard d.r==data.words.count else{throw Issue("词库与输出行数不符")}
            names=data.words
        }else{
            names=(0..<d.r).map{ i in
                if b.labels == .rows,let rows=output.rowNames,rows.indices.contains(i),!rows[i].isEmpty{return rows[i]}
                return "行 \(i+1)"
            }
        }
        var score:Double?,classes:[Int]?
        let classification=b.metric == .accuracy || b.metric == .crossEntropy
        if b.view == .probability || b.metric == .crossEntropy {
            for j in 0..<d.c {
                var sum=0.0
                for i in 0..<d.r {
                    let x=matrix[i*d.c+j]
                    guard (0...1).contains(x) else{throw Issue("输出超出概率范围")}
                    sum+=Double(x)
                }
                guard abs(1-sum)<0.001 else{throw Issue("输出列的概率和不为 1")}
            }
        }
        if let target {
            guard target.allSatisfy(\.isFinite),target.count==d.count || target.count==d.c else{throw Issue("目标数量与输出不符")}
            if classification || target.count != d.count {
                var ids=[Int](),hits=0,entropy=0.0
                for j in 0..<d.c {
                    let id:Int
                    if target.count==d.c && !(d.r==1 && target[j]==1) {
                        guard let k=Int(exactly:target[j]),(0..<d.r).contains(k) else{throw Issue("目标类别超出范围")}
                        id=k
                    }else{
                        var active:Int?
                        for i in 0..<d.r {
                            let x=target[i*d.c+j]
                            if x==1 && active==nil {active=i}
                            else if x != 0 {throw Issue("分类目标需要词号或独热列")}
                        }
                        guard let k=active else{throw Issue("目标列未指定类别")}
                        id=k
                    }
                    ids.append(id)
                    var best=0
                    for i in 1..<d.r where matrix[i*d.c+j]>matrix[best*d.c+j]{best=i}
                    if best==id{hits+=1}
                    if b.metric == .crossEntropy {
                        let prob=Double(matrix[id*d.c+j])
                        guard prob>0 else{throw Issue("目标概率为零，交叉熵无穷大")}
                        entropy-=log(prob)
                    }
                }
                classes=ids
                if b.metric == .accuracy {score=Double(hits)/Double(d.c)}
                if b.metric == .crossEntropy {score=entropy/Double(d.c)}
            }
            if b.metric == .mse || b.metric == .mae {
                guard matrix.count==target.count else{throw Issue("误差指标需要同尺寸目标")}
                var total=0.0
                for i in matrix.indices {
                    let delta=Double(matrix[i])-Double(target[i])
                    total += b.metric == .mse ? delta*delta:abs(delta)
                }
                score=total/Double(matrix.count)
            }
        }else if mode != .custom && b.target != nil && (!isolated || b.metric != .none) {throw Issue("缺少目标数据")}
        let equation=try b.arithmetic?.read(data.at(b.input)?.data ?? [],matrix,shape:d)
        return ValidationReport(step:sheet.step,spec:b,output:output,shape:d,values:matrix,names:names,
            targets:target,classes:classes,score:score,loss:isolated ? nil:result.loss,source:mode,
            fixedLoss:sheet.lossState?.current?.validation,equation:equation)
    }
}

extension Studio {
    var validationComponent:ValidationComponent {ValidationComponent(sheet:sheet,plan:plan,frame:frame,engine:engine)}
    func configureValidation(_ new:ValidationBinding?) {
        guard sheet.validationBinding != new else{return}
        remember()
        sheet.validationBinding=new
        refresh();autosave()
    }
}
