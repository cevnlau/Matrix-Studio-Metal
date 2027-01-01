import Foundation

// Compile the *wired* subgraph, not a model of the same name. An instruction
// may read a constant, this column, or an already verified prefix. Future
// references, other free roots and unknown operations reject the proof.
private struct ColumnProgram {
    struct Instruction { let op:UInt32,a:Int,b:Int,dst:Int }
    var regs=[Double](),code=[Instruction]()
    var offsets=[Int:[Int]]()
    mutating func literal(_ x:Double)->Int {regs.append(x);return regs.count-1}
    mutating func emit(_ op:UInt32,_ a:Int,_ b:Int=0)->Int{
        let n=literal(0)
        code.append(Instruction(op:op,a:a,b:b,dst:n))
        return n
    }
    mutating func evaluate(){
        for k in code {
            let a=regs[k.a]
            switch k.op {
            case 2:regs[k.dst]=a+regs[k.b]
            case 3:regs[k.dst]=a-regs[k.b]
            case 4:regs[k.dst]=a*regs[k.b]
            case 5:regs[k.dst]=a/regs[k.b]
            case 6:regs[k.dst] = -a
            case 7:regs[k.dst]=max(a,0)
            case 8:regs[k.dst]=a/(1+exp(-a))
            case 9:regs[k.dst]=tanh(a)
            case 10:regs[k.dst]=exp(a)
            case 11:regs[k.dst]=log(a)
            case 12:regs[k.dst]=sqrt(a)
            case 13:regs[k.dst]=max(a,regs[k.b])
            default:regs[k.dst] = .nan
            }
        }
    }
    mutating func column(_ t:Tile,_ j:Int,_ p:Plan)->Bool {
        guard let d=p.shapes[t.id],d.c>j else{return false}
        let ids=t.wires.compactMap{$0}
        let args=ids.compactMap{offsets[$0]}
        guard ids.count==args.count,let a=args.first else{return false}
        var col=[Int]()
        let zero=literal(0)
        switch t.op{
        case .formula:
            guard let pg=p.programs[t.id],pg.ops.count<120_000 else{return false}
            for i in 0..<d.r {
                let range=pg.range(i*d.c+j)
                var out=[Int]()
                for w in pg.ops[range] {
                    switch w.x {
                    case 0:out.append(literal(Double(Float(bitPattern:w.y))))
                    case 1:
                        let q=args[Int(w.y)][Int(w.z)]
                        guard q>=0 else{return false}
                        out.append(q)
                    default:
                        let u=out[Int(w.y)-range.lowerBound]
                        let v=w.x<=5 ? out[Int(w.z)-range.lowerBound]:zero
                        out.append(emit(w.x,u,v))
                    }
                }
                guard let last=out.last else{return false}
                col.append(last)
            }
        case .mat:
            let n=p.shapes[ids[0]]!.c
            guard n*d.r<24000 else{return false}
            for i in 0..<d.r{
                var s=zero
                for k in 0..<n {
                    let u=a[i*n+k],v=args[1][k*d.c+j]
                    guard u>=0,v>=0 else{return false}
                    let prod=emit(4,u,v)
                    s=emit(2,s,prod)
                }
                col.append(s)
            }
        case .causal,.softmax:
            let h=t.op == .causal ? j+1:d.r
            guard h<=d.r else{return false}
            var hi=a[j]
            for i in 0..<h {
                let x=a[i*d.c+j]
                guard x>=0 else{return false}
                hi=emit(13,hi,x)
            }
            var den=zero
            for i in 0..<h {
                let x=emit(3,a[i*d.c+j],hi)
                let e=emit(10,x)
                col.append(e);den=emit(2,den,e)
            }
            for i in 0..<h{col[i]=emit(5,col[i],den)}
            col+=Array(repeating:zero,count:d.r-h)
        case .add,.mul,.scale,.silu,.relu,.tanh,.output:
            let factor=literal(Double(t.factor))
            for i in 0..<d.r{
                let ix=i*d.c+j,u=a[ix]
                guard u>=0 else{return false}
                switch t.op {
                case .add,.mul:
                    guard args[1][ix]>=0 else{return false}
                    col.append(emit(t.op == .add ? 2:4,u,args[1][ix]))
                case .scale:col.append(emit(4,u,factor))
                case .output:col.append(u)
                default:col.append(emit(t.op == .silu ? 8:t.op == .relu ? 7:9,u))
                }
            }
        default:return false
        }
        for i in 0..<d.r {offsets[t.id]![i*d.c+j]=col[i]}
        return true
    }
}

struct BranchTrace {
    var replay=[Int:[Double]]()
    var observed:Int,lookup:Int,tokens:Int,choices:Int
    var maximum=0.0
    var reason:String?
}

extension OutputRoute {
    // Regenerate rotary constants independently, and reject nonstandard
    // replacements. Never use a general input tile as a known operand.
    private func rotary(_ t:Tile,_ n:Int)->[Double]?{
        guard t.op == .input,t.inputRole==nil,t.rows==8,t.cols==n,t.data.count==8*n else{return nil}
        var v=[Double]()
        for i in 0..<8 {
            for j in 0..<n{
                let angle=Double(j)/pow(10.0,Double(i/2))
                let f=Float(i%2==0 ? cos(angle):sin(angle))
                guard abs(f-t.data[i*n+j])<=2e-7 else{return nil}
                v.append(Double(f))
            }
        }
        return v
    }

    func proof(from observed:Int,readout:[Double],projection:Tile,probabilities:[Double],end:Int)->BranchTrace? {
        var required:Set<Int>=[observed]
        for t in plan.sequence.reversed() where required.contains(t.id) && !t.op.embedding && !t.op.root{
            required.formUnion(t.wires.compactMap{$0})
        }
        let nodes=plan.sequence.filter{required.contains($0.id)}
        guard let src=nodes.first(where:{$0.op.embedding}),let wi=src.wires[0],let token=src.wires[1],
              let w=tiles[wi],w.op == .weight,tiles[token]?.op == .input,
              let dims=plan.shapes[src.id],let d=plan.shapes[observed],
              d.c==dims.c,d.count==readout.count,d.c<=64,projection.cols==d.r,
              probabilities.count==projection.rows*d.c,projection.rows*d.count<3_000_000,
              nodes.reduce(0,{$0+(plan.shapes[$1.id]?.count ?? 0)})<120_000 else{return nil}
        let n=d.c,v=src.op == .lookupRows ? w.rows:w.cols
        guard v*n<=100_000 else{return nil}
        var proof=BranchTrace(observed:observed,lookup:src.id,tokens:token,choices:v)
        var tape=ColumnProgram(),work=0
        for t in nodes {
            let count=plan.shapes[t.id]!.count
            if t.op.root {
                guard let values=t.op == .weight ? t.data.map(Double.init):rotary(t,n) else{return nil}
                let base=tape.regs.count
                tape.regs+=values
                tape.offsets[t.id]=Array(base..<base+count)
            }else{
                guard plan.shapes[t.id]?.c==n else{return nil}
                tape.offsets[t.id]=Array(repeating:-1,count:count)
            }
        }
        var prefix=[Double]()
        for j in 0..<n {
            tape.code.removeAll(keepingCapacity:true)
            let x=(0..<dims.r).map{_ in tape.literal(0)}
            for i in x.indices{tape.offsets[src.id]![i*n+j]=x[i]}
            for t in nodes where !t.op.root && t.id != src.id {
                guard tape.column(t,j,plan),tape.regs.count<550_000 else{return nil}
            }
            work+=v*tape.code.count
            guard work<=120_000_000 else{return nil}
            let check=(0..<d.r).map{tape.offsets[observed]![$0*n+j]}
            func load(_ id:Int,_ machine:inout ColumnProgram){
                for i in x.indices {machine.regs[x[i]]=Double(w.data[src.op == .lookupRows ? id*dims.r+i:i*v+id])}
                machine.evaluate()
            }
            var match:Int?
            for id in 0..<v{
                if id%32==0 && Task.isCancelled{return nil}
                load(id,&tape)
                var ok=true
                for i in check.indices {
                    let y=readout[i*n+j],z=tape.regs[check[i]]
                    if !z.isFinite || abs(z-y)>0.0001*max(1,abs(y)){ok=false;break}
                }
                if ok{
                    if match != nil {proof.reason="第 \(j+1) 位 · 多个词条吻合";return proof}
                    match=id
                }
            }
            guard let id=match else{proof.reason="第 \(j+1) 位 · 无匹配词条";return proof}
            load(id,&tape)
            prefix.append(Double(id))
        }
        guard !Task.isCancelled,let engine=replayEngine,let terminal=tiles[end],
              let score=terminal.wires[0],let proj=tiles[score],proj.op == .mat,
              proj.wires == [projection.id,observed] else{return nil}
        let keep=required.union([wi,token,projection.id,score,end])
        var verify=plan
        verify.sequence=[]
        verify.active=[];verify.loss=nil
        for var t in plan.sequence where keep.contains(t.id){
            if t.id==token{
                t=Tile(token,.input,"候选",0,0,[],1,n,prefix.map(Float.init))
            }else if t.op == .weight{
                t.wires=[];t.inputRole=nil
            }else if t.op.root{
                guard let generated=rotary(t,n) else{return nil}
                t=Tile(t.id,.input,"位置系数",0,0,[],t.rows,t.cols,generated.map(Float.init))
            }else{
                guard t.wires.compactMap({$0}).allSatisfy(keep.contains),!t.op.loss else{return nil}
            }
            verify.sequence.append(t)
        }
        let isolated=Sheet(title:"候选复核",tiles:verify.sequence)
        guard let actual=try? engine.run(isolated,verify).1.values,let checked=actual[end],
              checked.count==probabilities.count else{return nil}
        proof.maximum=zip(checked,probabilities).reduce(0){max($0,abs(Double($1.0)-$1.1))}
        guard proof.maximum<=0.00001 else{proof.reason="整列概率回代误差过大";return proof}
        for t in nodes where !t.op.root {
            guard let data=actual[t.id] else{return nil}
            proof.replay[t.id]=data.map(Double.init)
        }
        proof.replay[token]=prefix
        return proof
    }
}
