import Foundation

// An alternate backing store for the standard Sheet/Plan table interface.
// Native training projects keep their dense Frame. A read-only feed may page
// values and supply lazy equations without allocating a dense array.
protocol TableFeed:AnyObject {
    func value(_ key:Cell)->Float?
    func display(_ key:Cell)->String
    func rule(_ id:Int)->CellRule?
    func caption(_ id:Int)->String
}

extension Studio {
    func reading(_ k:Cell)->Float {
        if let feed{return feed.value(k) ?? .nan}
        guard let row=frame.values[k.id],row.indices.contains(k.i) else{return .nan}
        return row[k.i]
    }
    func dependency(_ key:Cell)->Bool {
        guard let selected,let rule=feed?.rule(key.id) else{return false}
        return rule.includes(selected,in:key)
    }
}

// Coordinates are logical rows and columns, independent of the on-screen axes.
// Generate individual operand references on demand, even for very large dots.
struct CellRule {
    enum Operation {
        case dot,add,mul,reshape,lookup([Int]),rms(Double),silu
    }
    let op:Operation,d:Shape,inputs:[Int],shapes:[Shape]
    var a:Shape{shapes[0]}
    var lines:Int {
        switch op{case .dot,.rms:return a.r;default:return 1}
    }
    func operands(_ k:Cell,_ j:Int)->[Cell]{
        let r=k.i/d.c,c=k.i%d.c,x=inputs[0]
        switch op{
        case .dot:return [Cell(x,j*a.c+r),Cell(inputs[1],j*d.c+c)]
        case .add,.mul:
            return inputs.indices.map{Cell(inputs[$0],r*shapes[$0].c+c%shapes[$0].c)}
        case .reshape:
            let flat=c*d.r+r
            return [Cell(x,flat%a.r*a.c+flat/a.r)]
        case .lookup(let indices):return [Cell(inputs[1],c),Cell(x,r*a.c+indices[c])]
        case .rms:return [Cell(x,j*a.c+c)]
        case .silu:return [Cell(x,k.i)]
        }
    }
    func includes(_ source:Cell,in k:Cell)->Bool {
        guard inputs.contains(source.id) else{return false}
        switch op{
        case .dot:return (source.id==inputs[0] && source.i%a.c==k.i/d.c) || (source.id==inputs[1] && source.i%d.c==k.i%d.c)
        case .rms:return source.i%a.c==k.i%d.c
        default:return operands(k,0).contains(source)
        }
    }
    func uses(_ k:Cell,in id:Int,limit:Int)->[Cell]{
        guard limit>0,inputs.contains(k.id) else{return []}
        var result=[Cell]()
        func put(_ i:Int){if result.count<limit && i>=0 && i<d.count{result.append(Cell(id,i))}}
        func column(_ c:Int){for j in 0..<min(d.r,limit){put(j*d.c+c)}}
        switch op {
        case .dot:
            if k.id==inputs[0]{for c in 0..<min(d.c,limit){put(k.i%a.c*d.c+c)}}
            if k.id==inputs[1]{column(k.i%d.c)}
        case .rms:column(k.i%a.c)
        case .reshape:
            let flat=k.i%a.c*a.r+k.i/a.c
            put(flat%d.r*d.c+flat/d.r)
        case .add,.mul:
            for j in inputs.indices where inputs[j]==k.id {
                let n=shapes[j].c
                for c in stride(from:k.i%n,to:d.c,by:n){put(k.i/n*d.c+c);if result.count>=limit{break}}
            }
        case .lookup(let indices):
            if k.id==inputs[1] {column(k.i)}
            else{for (c,n) in indices.enumerated() where n==k.i%a.c{put(k.i/a.c*d.c+c)}}
        case .silu:put(k.i)
        }
        return result
    }
    var foot:String{
        switch op{
        case .dot:return "Σ  ·  \(a.r) 项  ·  后端实测"
        case .rms(let e):return "x / √(Σx² / \(a.r) + \(e))"
        case .lookup:return "按索引取列"
        case .reshape:return "重排 · 值不变"
        case .silu:return "x · σ(x)"
        case .add:return "逐格相加"
        case .mul:return "逐格相乘"
        }
    }
    func equation(_ cell:Cell,_ j:Int,read:(Cell)->Double)->Equation{
        let refs=operands(cell,j),lhs=Operand(refs[0]),v=read(refs[0])
        switch op{
        case .dot,.mul:return Equation(lhs,"×",Operand(refs[1]),v*read(refs[1]))
        case .add:return Equation(lhs,"+",Operand(refs[1]),v+read(refs[1]))
        case .lookup:return Equation(lhs,"→",Operand(refs[1]),read(refs[1]))
        case .rms:return Equation(lhs,"x²",nil,v*v)
        case .silu:return Equation(lhs,"SiLU",nil,v/(1+exp(-v)))
        case .reshape:return Equation(lhs,"",nil,v)
        }
    }
    func row(_ cell:Cell,_ ref:Cell)->Int{
        guard let j=inputs.firstIndex(of:ref.id),lines>1 else{return 0}
        return ref.i/shapes[j].c
    }
    func canVary(_ cell:Cell,_ key:Cell,read:(Cell)->Double)->Bool{
        guard read(cell).isFinite,read(key).isFinite,includes(key,in:cell) else{return false}
        switch op {
        case .lookup,.rms:return false
        default:return operands(cell,row(cell,key)).allSatisfy{read($0).isFinite}
        }
    }
}

extension ModelGraph:TableFeed {
    // Accept only an observed operator with all of its inputs, in their
    // original order, and consistent shapes. No inference from layer names.
    func rule(_ id:Int)->CellRule? {
        guard let session,let run,path.nodes.indices.contains(id-1),let index=path.nodes[id-1].event,
              let d=session.plan.shapes[id] else{return nil}
        let e=run.events[index],ports=path.nodes[id-1].ports
        let ids=ports.compactMap{$0.map{$0+1}},shapes=ids.compactMap{session.plan.shapes[$0]}
        guard !ids.isEmpty,ids.count==ports.count,ids.count==shapes.count,e.offset != nil else{return nil}
        let a=shapes[0],op:CellRule.Operation
        switch e.op {
        case "MUL_MAT" where ids.count==2 && e.inputs.allSatisfy({$0.dims.count<=2}) && a.r==shapes[1].r && d.r==a.c && d.c==shapes[1].c:op = .dot
        case "ADD","MUL":
            guard ids.count==2,e.inputs.allSatisfy({$0.dims.count<=2}),shapes.allSatisfy({$0.r==d.r && d.c%$0.c==0}) else{return nil}
            op=e.op=="ADD" ? .add:.mul
        case "RMS_NORM" where ids.count==1 && a==d:
            guard let eps=e.epsilon else{return nil}
            op = .rms(eps)
        case "GET_ROWS" where ids.count==2 && ids[1]-1==path.prompt && a.r==d.r && d.c==run.tokens.count:
            let tokenIDs=run.tokens.map(\.id)
            guard tokenIDs.allSatisfy({$0>=0 && $0<a.c}) else{return nil}
            op = .lookup(tokenIDs)
        case "RESHAPE","DUP","CONT":
            guard ids.count==1,d.count==a.count else{return nil}
            op = .reshape
        case "SILU" where ids.count==1 && a==d:op = .silu
        default:return nil
        }
        return CellRule(op:op,d:d,inputs:ids,shapes:shapes)
    }
}
