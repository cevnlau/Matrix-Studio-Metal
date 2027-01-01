import Foundation

// The inversion receives just one measured output. No intermediate forward buffers,
// gradients, labels or original unknowns are used to compute another step.
final class TraceBatch {
    // Frame-local cache. Only the same observed softmax and independent
    // projection can reuse the expensive overdetermined solve.
    var results=[Int:([Double],[Double],String)]()
    var outputs=[Int:[Double]]()
    var proofs=[Int:BranchTrace]()
    var tried=Set<Int>()
}
struct OutputRoute {
    let plan:Plan,tiles:[Int:Tile],ends:[Int],loss:Int?
    let replayEngine:MetalEngine?
    init(_ sheet:Sheet,_ p:Plan,_ engine:MetalEngine?=nil){
        replayEngine=engine
        plan=p
        let map=Dictionary(uniqueKeysWithValues:p.sequence.map{($0.id,$0)})
        tiles=map;loss=p.loss
        let used=Set(p.sequence.flatMap{$0.wires.compactMap{$0}})
        var choices=[Int]()
        func append(_ id:Int?){
            if let id,let t=map[id],!t.op.root,!choices.contains(id){choices.append(id)}
        }
        if let id=p.loss,let t=map[id]{
            append(sheet.textGraph?.probabilities.id ?? t.wires.first.flatMap{$0})
            append(id)
        }
        for t in p.sequence where t.op == .output || !used.contains(t.id){append(t.id)}
        ends=choices
    }
    func reachable(from target:Int)->Set<Int>{
        var path:Set<Int>=[target]
        for t in plan.sequence where t.wires.contains(where:{$0.map(path.contains)==true}){path.insert(t.id)}
        return path
    }
    func choices(_ target:Int)->[Int]{
        let reach=reachable(from:target)
        let finals=ends.filter{reach.contains($0)}
        let checkpoints=plan.sequence.reversed().filter{reach.contains($0.id) && !ends.contains($0.id) && $0.id != target && !$0.op.root}
        return finals+checkpoints.map(\.id)
    }
    func primary(_ target:Int)->Int?{
        let reach=reachable(from:target)
        return ends.first(where:reach.contains)
    }
    func solve(from end:Int,output:[Float],to target:Int,batch:TraceBatch?=nil)->TraceResult{
        let reach=reachable(from:target)
        var trace=TraceResult(target:target)
        guard reach.contains(end),let shape=plan.shapes[end],output.count==shape.count else{
            trace.stop("未接入结果",.unknown);return trace
        }
        var current=end,values=batch?.outputs[end] ?? output.map(Double.init)
        batch?.outputs[end]=values
        trace.add(end,"起点",values)
        // Restrict known data to independent trainable parameters. In particular
        // the other side of a residual or a gate isn't a free observation.
        func parameter(_ id:Int)->Tile?{
            guard !reach.contains(id),let t=tiles[id],t.op == .weight else{return nil}
            return t
        }
        func failed(_ reason:String,_ state:TraceStatus = .unknown)->TraceResult{
            // A many-to-one operation here need not be ambiguous on an
            // earlier constrained subspace. Do not propagate a proof upstream.
            let direct=tiles[current]?.wires.compactMap{$0}.contains{ id in
                var k=id
                while k != target,let t=tiles[k],t.op == .output || t.op == .transpose || (t.op == .scale && t.factor != 0),let input=t.wires[0] { k=input }
                return k==target
            } ?? false
            trace.stop(reason,state == .many && !direct ? .unknown:state);return trace
        }
        while current != target {
            guard let t=tiles[current],let d=plan.shapes[current],!t.op.root else{
                return failed("离散来源 · 未判定")
            }
            let ids=t.wires.compactMap{$0}
            guard let next=ids.first(where:reach.contains),let dim=plan.shapes[next] else{return failed("连线不完整")}
            guard values.count==d.count,values.count<=300_000 else{return failed("超过反推规模")}
            let common=ids.count==2 && ids[0]==ids[1]
            let other=ids.first{$0 != next}.flatMap(parameter)
            var result=[Double](),rule="",partial:TraceStatus = .many
            switch t.op {
            case .output:result=values;rule="原样传递"
            case .scale:
                guard t.factor != 0 else{return failed("零缩放 · 多解",.many)}
                result=values.map{$0/Double(t.factor)};rule="÷ "+num(t.factor)
            case .transpose:
                result=(0..<d.count).map{values[($0%dim.c)*d.c+$0/dim.c]};rule="转置"
            case .add,.mul:
                if common {
                    if t.op == .add {result=values.map{$0/2};rule="同源相加 ÷ 2"}
                    else {result=values.map{$0==0 ? 0:.nan};rule="平方 · 符号不定"}
                }else{
                    guard let w=other else{return failed("缺少独立支路 · "+(ids.first{$0 != next}.flatMap{tiles[$0]?.name} ?? ""))}
                    if t.op == .add {result=zip(values,w.data).map{$0-Double($1)};rule="减去 "+w.name}
                    else {result=zip(values,w.data).map{$1==0 ? .nan:$0/Double($1)};rule="除以 "+w.name}
                }
            case .tanh:
                result=values.map{abs($0)<1 ? atanh($0):.nan};rule="atanh";partial = .precision
            case .relu:
                result=values.map{$0>0 ? $0:.nan};rule="ReLU · 正值保留"
            case .silu:
                if values.contains(where:{$0==0 && $0.sign == .minus}) {partial = .precision}
                result=values.map{y in
                    guard y>=0 else{return .nan}
                    if y==0{return y.sign == .minus ? .nan:0}
                    var l=y,h=2*y
                    for _ in 0..<60 {let z=(l+h)/2;if z/(1+exp(-z))<y {l=z}else{h=z}}
                    return (l+h)/2
                }
                rule="SiLU · 非负支"
            case .rms:
                result=undoRMS(values,d)
                rule="恢复均方根尺度";partial = .precision;trace.approximate=true
            case .mat:
                guard let w=other,ids.last==next else{return failed("矩阵乘积 · 缺少独立已知项")}
                let solve=TraceLinear.solve(w,values,d)
                guard let x=solve.values else{return failed(solve.rule,solve.status)}
                rule=w.name+" · "+solve.rule;result=x
            case .softmax,.causal:
                // A free logit shift is ambiguous. A known projection can constrain
                // it. Center log probabilities and weight columns before solving.
                guard t.op == .softmax,let projection=tiles[next],projection.op == .mat,
                      let id=projection.wires[0],let w=parameter(id),let source=projection.wires[1],
                      !reach.contains(id),values.allSatisfy({$0>0}) else{
                    if t.op == .softmax && values.contains(0){return failed("概率下溢",.precision)}
                    return failed("Softmax · 整列平移不变",.many)
                }
                let x:[Double],scores:[Double],rankRule:String
                if current==end,let cached=batch?.results[end]{
                    (x,scores,rankRule)=cached
                }else{
                    let solve=TraceLinear.solve(w,values,d,probabilities:true)
                    guard let solved=solve.values else{return failed(solve.rule,solve.status)}
                    x=solved;scores=TraceLinear.project(w,x,d);rankRule=solve.rule
                    if current==end{batch?.results[end]=(x,scores,rankRule)}
                }
                trace.approximate=true
                trace.add(next,"对数概率差 · "+w.name,scores)
                if next==target{return trace}
                guard reach.contains(source) else{return failed("缺少独立权重")}
                trace.add(source,rankRule,x)
                if replayEngine != nil, current==end,source != target,tiles[target]?.op != .weight {
                    let cache=batch ?? TraceBatch()
                    if cache.tried.insert(end).inserted {
                        cache.proofs[end]=proof(from:source,readout:x,projection:w,probabilities:values,end:end)
                    }
                    if let p=cache.proofs[end] {
                        if let solution=p.replay[target]{
                            trace.dictionary=true
                            for branch in plan.sequence.reversed() where reach.contains(branch.id) && branch.id != target {
                                guard let v=p.replay[branch.id],branch.id != source else{continue}
                                if branch.op == .add {
                                    trace.add(branch.id,"残差与支路联合回代",v)
                                    for k in branch.wires.compactMap({$0}) where k != target && k != p.lookup && tiles[k]?.op != .add {
                                        if let part=p.replay[k]{trace.add(k,"支路重算",part)}
                                    }
                                }else if branch.id==p.lookup {
                                    trace.add(branch.id,"逐位匹配 · "+String(p.choices)+" 个候选",v)
                                }
                            }
                            trace.add(target,"全分布复核 Δ "+String(format:"%.2g",p.maximum),solution)
                            return trace
                        }
                        if let message=p.reason,target==p.tokens{return failed(message)}
                    }
                }
                current=source;values=x;continue
            case .formula:
                if batch != nil,let y=composedIntermediate(t,next,values,excluding:reach){
                    trace.approximate=true;result=y;rule="跨表联立 · 回代";break
                }
                // Only recognize the exact unmodified normalization pair.
                if ids.count==3,let gain=parameter(ids[0]),gain.rows==d.r,gain.cols==1,
                   let norm=tiles[ids[2]],norm.op == .formula,norm.wires==[ids[1]],
                   norm.rows==1,norm.cols==d.c,plan.shapes[ids[1]]==d,
                   t.overrides?.isEmpty != false,norm.overrides?.isEmpty != false,
                   t.expression=="A[i,1]*B[i,j]/C[1,j]",
                   norm.expression=="sqrt(sum(A[k,j]*A[k,j])/\(d.r)+0.000001)" {
                    guard gain.data.allSatisfy({$0 != 0}) else{return failed("归一化缩放含零",.precision)}
                    let normalized=values.enumerated().map{$0.element/Double(gain.data[$0.offset/d.c])}
                    let restored=undoRMS(normalized,d)
                    trace.approximate=true;partial = .precision
                    if next==ids[2]{
                        result=(0..<d.c).map{j in
                            var sum=0.0
                            for i in 0..<d.r {let x=restored[i*d.c+j];sum+=x*x}
                            return sqrt(sum/Double(d.r)+1e-6)
                        }
                    }else{result=restored}
                    rule="除以 "+gain.name+" · 恢复尺度"
                }else{
                    guard let code=plan.programs[current],ids.allSatisfy({$0==next || parameter($0) != nil}),
                          d.count<=4096,d.r<=64,d.c<=128,code.ops.count<60000 else{return failed("公式 · 约束未解")}
                    var frame=Frame()
                    for id in ids where id != next {frame.values[id]=parameter(id)?.data}
                    result=Array(repeating:.nan,count:dim.count)
                    partial = .unknown
                    for j in 0..<d.c{
                        let y=(0..<d.r).map{values[$0*d.c+j]}
                        guard y.allSatisfy(\.isFinite) else{continue}
                        let r=invertFormula(code,frame,d,y,j,next)
                        if r.tint==1 {
                            for (i,v) in zip(r.indices,r.values){
                                if result[i].isFinite && abs(result[i]-v)>1e-4*max(1,abs(v)){return failed("公式回代不一致",.precision)}
                                result[i]=v
                            }
                        }
                    }
                    rule="逐列仿射求解"
                }
            case .lookup,.lookupRows:
                guard ids.last==next,let key=ids.first,let w=knownLookup(key,excluding:reach),w.data.count*d.c<5_000_000 else{return failed("查表 · 缺少已知嵌入或超限")}
                let n=t.op == .lookup ? w.cols:w.rows
                for j in 0..<d.c{
                    var matches=[Int]()
                    for id in 0..<n where (0..<d.r).allSatisfy({ i in
                        let value=Double(w.data[t.op == .lookup ? i*w.cols+id:id*w.cols+i])
                        return abs(value-values[i*d.c+j])<1e-6*max(1,abs(value))
                    }) {matches.append(id)}
                    guard !matches.isEmpty else{return failed("词向量未匹配",.precision)}
                    result.append(matches.count==1 ? Double(matches[0]):.nan)
                }
                rule="匹配 "+w.name;trace.dictionary=true
            case .meanLoss:
                guard dim.count==1 else{return failed("平均值 · \(dim.count) 项合为一项",.many)}
                result=values;rule="单项均值"
            case .nll,.ce,.mse:return failed("损失标量 · 缺少逐项约束")
            default:return failed("未支持的反向运算")
            }
            guard result.count==dim.count else{return failed("维度不符")}
            if !result.allSatisfy(\.isFinite){
                if !values.allSatisfy(\.isFinite){partial = .unknown}
                trace.partial=partial
                if !result.contains(where:\.isFinite){return failed(rule+" · "+partial.title,partial)}
            }
            trace.add(next,rule,result)
            current=next;values=result
        }
        return trace
    }
}

private func undoRMS(_ values:[Double],_ d:Shape)->[Double]{
    var result=values
    for j in 0..<d.c {
        var ss=0.0
        for i in 0..<d.r {let x=values[i*d.c+j];ss+=x*x}
        let remainder=1-ss/Double(d.r)
        let scale=remainder>0.000002 ? sqrt(1e-6/remainder):.nan
        for i in 0..<d.r {result[i*d.c+j]*=scale}
    }
    return result
}

struct TraceResult {
    struct Step {let id:Int,rule:String,values:[Double]}
    let target:Int
    var steps=[Step](),approximate=false,dictionary=false,partial=TraceStatus.unknown
    var failure:String?
    mutating func stop(_ message:String,_ reason:TraceStatus){failure=message;partial=reason}
    mutating func add(_ id:Int,_ rule:String,_ values:[Double]){steps.append(Step(id:id,rule:rule,values:values))}
    func status(_ i:Int)->TraceStatus{
        guard let step=steps.last,step.id==target,step.values.indices.contains(i),step.values[i].isFinite else{return partial}
        return steps.count==1 ? .start:dictionary ? .dictionary:approximate ? .approximate:.unique
    }
    func restored(_ i:Int)->Double?{status(i).solved ? steps.last?.values[i]:nil}
}

// Eliminate all RHS columns together. A pivot coordinate is still unknown if
// its row contains any free variable. Do not display a minimum-norm guess.
struct TraceLinear {
    let values:[Double]?,rule:String,status:TraceStatus
    var rank:Int?
    static func project(_ w:Tile,_ x:[Double],_ d:Shape)->[Double]{
        var y=[Double](repeating:0,count:d.count)
        for r in 0..<d.r {
            for k in 0..<w.cols {
                let a=Double(w.data[r*w.cols+k])
                if a != 0 {for j in 0..<d.c {y[r*d.c+j]+=a*x[k*d.c+j]}}
            }
        }
        return y
    }
    static func solve(_ w:Tile,_ y:[Double],_ d:Shape,probabilities:Bool=false,exact:[Double]?=nil)->Self {
        let n=w.cols,m=w.rows,c=d.c,b=n+c
        func fail(_ message:String,_ kind:TraceStatus)->Self {Self(values:nil,rule:message,status:kind)}
        guard m==d.r,m*b<=900_000,m*b*n<=12_000_000,n<=512 else{return fail("线性系统超限",.unknown)}
        guard y.allSatisfy(\.isFinite) else{return fail("部分方程缺失",.unknown)}
        var a=[Double](repeating:0,count:b*m),center=[Double](repeating:0,count:b)
        for i in 0..<m {
            for k in 0..<b {
                let v:Double
                if k<n{v=exact?[i*n+k] ?? Double(w.data[i*n+k])}
                else{let x=y[i*c+k-n];v=probabilities ? log(x):x}
                a[i*b+k]=v
                if probabilities{center[k]+=v/Double(m)}
            }
        }
        var peak=0.0
        for i in 0..<m {
            for k in 0..<b {
                a[i*b+k]-=center[k]
                if k<n {peak=max(peak,abs(a[i*b+k]))}
            }
        }
        var pivots=[Int](),free=[Int]()
        for k in 0..<n{
            let row=pivots.count
            var best=0.0,pick=row
            for i in row..<m where abs(a[i*b+k])>best{best=abs(a[i*b+k]);pick=i}
            if best<=max(peak*1e-12,1e-30){free.append(k);continue}
            if best<peak*1e-6{return fail("矩阵病态",.precision)}
            for j in 0..<b where row != pick {a.swapAt(pick*b+j,row*b+j)}
            let pivot=a[row*b+k]
            for j in 0..<b{a[row*b+j]/=pivot}
            for i in 0..<m where i != row {
                let factor=a[i*b+k]
                if factor==0{continue}
                for j in 0..<b{a[i*b+j]-=factor*a[row*b+j]}
            }
            pivots.append(k)
        }
        let rule="秩 \(pivots.count) / \(n)"
        var x=[Double](repeating:0,count:n*c)
        for (i,k) in pivots.enumerated(){for j in 0..<c{x[k*c+j]=a[i*b+n+j]}}
        var predicted=project(w,x,d)
        if let exact {
            for r in 0..<m{
                predicted[r]=(0..<n).reduce(0.0){$0+exact[r*n+$1]*x[$1]}
            }
        }
        for j in 0..<c{
            var shift=0.0
            if probabilities{for i in 0..<m{shift+=predicted[i*c+j]/Double(m)}}
            for i in 0..<m {
                let value=y[i*c+j]
                let desired=probabilities ? log(value)-center[n+j]:value
                let error=abs(predicted[i*c+j]-shift-desired)
                if !(error<=0.0001*max(1,abs(desired))){return fail("回代误差过大",.precision)}
            }
        }
        if !free.isEmpty{
            if probabilities{return fail(rule+" · 分数平移未消除",.many)}
            var missing=Set(free)
            for (i,key) in pivots.enumerated() where free.contains(where:{abs(a[i*b+$0])>1e-12}){missing.insert(key)}
            for k in missing {for j in 0..<c{x[k*c+j] = .nan}}
        }
        return Self(values:x,rule:rule,status:free.isEmpty ? .unique:.many,rank:pivots.count)
    }
}

// These are local non-injectivity tests on the input of a specific port.
// A separate path may still carry the same information to a final output.
extension OutputRoute {
    func compression(_ t:Tile)->RecoveryMap.Cut?{
        guard let a=t.wires.first ?? nil,let d=plan.shapes[a] else{return nil}
        switch t.op{
        case .mat:
            guard let w=tiles[a],w.op == .weight,let x=t.wires[1],x != a else{return nil}
            let zero=Array(repeating:Double.zero,count:w.rows)
            guard let r=TraceLinear.solve(w,zero,Shape(w.rows,1)).rank,r<w.cols else{return nil}
            return .init(port:1,label:"秩 \(r) / \(w.cols)")
        case .formula:
            // A strict cell slice omits at least one coordinate on this edge.
            // The complement may still be carried by another branch.
            guard let q=plan.shapes[t.id],q.count<d.count,let code=plan.programs[t.id],
                  code.ops.count==q.count,code.ops.allSatisfy({$0.x==MathOp.source.rawValue && code.source($0).id==a}) else{return nil}
            return .init(port:0,label:"取部分单元格")
        case .meanLoss where d.count>1:
            return .init(port:0,label:"均值 \(d.count) → 1")
        case .scale where t.factor==0:
            return .init(port:0,label:"零缩放")
        case .nll where d.r>2:
            return .init(port:0,label:"每列取 1 项")
        case .causal:
            return .init(port:0,label:"掩码 · 平移不变")
        case .softmax where tiles[a]?.op != .mat:
            return .init(port:0,label:"列平移不变")
        default:return nil
        }
    }
}

extension OutputRoute {
    // Observe only the next outputs. Independent branch equations are
    // stacked before elimination; determined coordinates survive free ones.
    func nextStep(_ id:Int,observations:[Int:[Float]],fixedIndices:Bool=false)->TraceResult {
        var result=TraceResult(target:id)
        let kids=plan.sequence.filter{$0.wires.contains(id) && !$0.op.root}
        guard let shape=plan.shapes[id],!kids.isEmpty else{
            result.stop("没有下一步",.unknown);return result
        }
        let projections=kids.filter{$0.op == .mat && $0.wires[1]==id && $0.wires[0] != id && tiles[$0.wires[0]!]!.op == .weight}
        var merged=Array(repeating:Double.nan,count:shape.count)
        var raw=[Float](),y=[Double](),used=0,rule="",certain=true,conflict=false
        var outcomes=[TraceStatus]()
        func take(_ i:Int,_ x:Double){
            guard x.isFinite else{return}
            if merged[i].isFinite && abs(x-merged[i])>0.0001*max(1,abs(x)){conflict=true}
            else{merged[i]=x}
        }
        var constants=Frame()
        for k in kids {constants.values[k.id]=observations[k.id]}
        let direct=Set(kids.map(\.id))
        var equations=[Double](),rhs=[Double]()
        var folded=0,lookups=0
        for k in kids {
            guard let out=observations[k.id],let d=plan.shapes[k.id],out.count==d.count else{
                result.stop("缺少支路输出",.unknown);return result
            }
            let measured=out.map(Double.init)
            var detail="已知输出"
            if projections.contains(where:{$0.id==k.id}) {
                let w=tiles[k.wires[0]!]!
                raw+=w.data;y+=measured
                detail=compression(k)?.label ?? "投影 · "+w.name
            }else if fixedIndices,k.op.embedding,k.wires[0]==id,let index=k.wires[1],index != id,
                     let codes=tiles[index],codes.op == .input,codes.sampler==nil,codes.inputRole==nil,
                     codes.wires.isEmpty,codes.data.count==d.c {
                // Condition on the independent, fixed lookup indices only in local mode.
                // Never read the candidate table or propagate this assumption to final output.
                let rows=k.op == .lookupRows,limit=rows ? shape.r:shape.c
                for (col,value) in codes.data.enumerated() {
                    guard value.isFinite,value>=0,value<Float(limit),value.rounded()==value else{
                        result.stop("查表索引无效",.unknown);return result
                    }
                    let n=Int(value)
                    for r in 0..<d.r {
                        take(rows ? n*shape.c+r:r*shape.c+n,measured[r*d.c+col])
                    }
                }
                detail=rows ? "固定行号取回":"固定列号取回"
                used+=1;lookups+=1;outcomes.append(.many)
                rule="已知固定查表索引"
            }else if k.op == .formula,shape.count<=128,d.count<=512,
                     let program=plan.programs[k.id],program.ops.count<60000,
                     k.wires.compactMap({$0}).allSatisfy({$0==id || direct.contains($0) || tiles[$0]?.op == .weight}){
                for other in program.inputs where other != id && tiles[other]?.op == .weight {
                    constants.values[other]=tiles[other]!.data
                }
                let start=rhs.count
                var complete=true
                for col in 0..<d.c {
                    guard let (rows,_)=affineRows(program,constants,d,col,id) else{complete=false;continue}
                    for (r,row) in rows.enumerated(){
                        if (rhs.count+1)*shape.count>300000 {complete=false;break}
                        for j in 0..<shape.count{equations.append(row.parts[j] ?? 0)}
                        rhs.append(measured[r*d.c+col]-row.base)
                    }
                }
                if complete {folded+=1}
                else {outcomes.append(.unknown)}
                detail=rhs.count>start ? "联立公式":"非线性约束"
            }else{
                let branch=solve(from:k.id,output:out,to:id)
                detail=branch.failure ?? branch.steps.last?.rule ?? "未判定"
                if let step=branch.steps.last,step.id==id,step.values.count==merged.count{
                    for (i,x) in step.values.enumerated(){take(i,x)}
                    used+=1;certain = certain && !branch.approximate
                    if step.values.contains(where:{!$0.isFinite}){outcomes.append(branch.partial)}
                }else{outcomes.append(branch.partial)}
            }
            result.add(k.id,detail,measured)
        }
        // Mixed affine tables and projection rows use one flattened system.
        if !rhs.isEmpty,!y.isEmpty,(rhs.count+y.count)*shape.count<=300000 {
            for r in y.indices{
                for i in merged.indices {
                    equations.append(i%shape.c==r%shape.c ? Double(raw[(r/shape.c)*shape.r+i/shape.c]):0)
                }
            }
            rhs+=y;y=[];folded+=projections.count
        }
        func combine(_ solved:TraceLinear,_ n:Int){
            rule=solved.rule
            guard let xs=solved.values else{outcomes.append(solved.status);return}
            used+=n
            for (i,x) in xs.enumerated(){take(i,x)}
            if solved.status == .many{outcomes.append(.many)}
        }
        if !y.isEmpty {
            let m=y.count/shape.c
            let w=Tile(0,.weight,"",0,0,[],m,shape.r,raw)
            combine(TraceLinear.solve(w,y,Shape(m,shape.c)),projections.count)
        }
        if !rhs.isEmpty {
            let m=rhs.count
            let w=Tile(0,.weight,"",0,0,[],m,shape.count,equations.map(Float.init))
            combine(TraceLinear.solve(w,rhs,Shape(m,1),exact:equations),folded)
        }
        if conflict {result.stop("分支回代不一致",.precision);return result}
        let many=outcomes.allSatisfy{$0 == .many} && !outcomes.isEmpty
        let reason:TraceStatus=many && (kids.count==1 || projections.count==kids.count || folded==kids.count || lookups==kids.count) ? .many:outcomes.contains(.precision) ? .precision:.unknown
        let name=used>1 ? "\(used) 路联立 · ":kids.count>1 ? "单路已足够 · ":""
        result.partial=reason;result.approximate = !certain
        guard merged.contains(where:{$0.isFinite}) else{
            result.stop((rule.isEmpty ? "":rule+" · ")+reason.title,reason);return result
        }
        result.add(id,name+(rule.isEmpty ? "逐格还原":rule),merged)
        return result
    }
}

extension OutputRoute {
    // Multiple independent terminals directly expose the same branch set.
    // A training loss is not an additional observation of a prediction.
    func jointTerminals(_ id:Int)->Bool{
        guard ends.count>1 else{return false}
        let kids=plan.sequence.filter{$0.wires.contains(id) && !$0.op.root}
        return kids.count>1 && kids.allSatisfy{ends.contains($0.id) && !$0.op.loss}
    }
}
