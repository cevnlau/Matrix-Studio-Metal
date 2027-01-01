import Foundation

struct Operand {
    let ref:Cell?
    let text:String
    let caption:String?
    init(_ cell:Cell){ref=cell;text="";caption=nil}
    init(_ literal:String,caption:String?=nil){ref=nil;text=literal;self.caption=caption}
}
extension MathOp {
    var detailLabel:String? {
        switch self{
        case .number,.source:return nil
        case .plus:return "小计"
        case .minus:return "差"
        case .times:return "乘积"
        case .divide:return "商"
        case .negative:return "相反数"
        default:return sign
        }
    }
}
struct Equation {
    let a:Operand
    let sign:String
    let b:Operand?
    let result:Double
    init(_ a:Operand,_ sign:String,_ b:Operand?,_ result:Double){
        self.a=a;self.sign=sign;self.b=b;self.result=result
    }
}
func precise(_ v:Double)->String{String(format:abs(v)>999 || (abs(v)>0 && abs(v)<1e-6) ? "%.5e":"%.7f",v)}

// Frozen foreground operands. Only one direct source cell varies in a preview.
// The current-value dot always comes from the actual Metal result.
final class Computation {
    let cell:Cell,t:Tile,shape:Shape,r:Int,c:Int,ids:[Int],a:Shape
    let data:[Int:[Float]],code:Program?
    var codeLines=[Int](),intermediate=[Double]()
    var count=1,foot="",aggregate=0.0,hi=0.0
    weak var feed:TableFeed?
    var rule:CellRule?
    var path:TensorPath?
    var total:Double{v(cell)}
    func v(_ k:Cell)->Double{
        if let feed{return Double(feed.value(k) ?? .nan)}
        guard let values=data[k.id],values.indices.contains(k.i) else{return .nan}
        return Double(values[k.i])
    }
    func at(_ j:Int)->Cell{Cell(ids[0],j*a.c+c)}
    func point(_ k:Int,_ j:Int)->Cell{Cell(ids[0],k*a.c+j)}
    func target(_ j:Int)->Int{Int(data[ids[1]]![j])}
    private var probabilityScores:[Float]?
    private func nll(_ at:Cell,change:Cell?=nil,x:Double=0)->Double {
        let original=v(at)
        if change==at && x != original {return -log(x)}
        if original<Double(Float.leastNormalMagnitude),let scores=probabilityScores {
            return scoreLoss(scores,columns:a.c,index:at.i)
        }
        return -log(original)
    }
    func lse(_ j:Int,change:Cell?=nil,x:Double=0)->Double{
        let src=data[ids[0]]!
        func value(_ k:Int)->Double{change == point(k,j) ? x:Double(src[k*a.c+j])}
        var high=value(0),sum=0.0
        for k in 1..<a.r{high=max(high,value(k))}
        for k in 0..<a.r{sum+=exp(value(k)-high)}
        return high+log(sum)
    }
    init(_ studio:Studio,_ dest:Cell){
        cell=dest;t=studio.sheet.at(dest.id)!;shape=studio.plan.shapes[dest.id]!
        data=studio.frame.values;ids=t.wires.compactMap{$0};r=dest.i/shape.c;c=dest.i%shape.c
        a=studio.plan.shapes[ids.first ?? dest.id]!
        code=studio.plan.programs[dest.id]
        if let feed=studio.feed{
            self.feed=feed;rule=feed.rule(dest.id)
            count=rule?.lines ?? 0
            foot=rule?.foot ?? "仅显示表级关系"
            return
        }
        if t.op.tensor {
            let mapping=TensorPath(t,a,shape,dest.i)
            path=mapping;count=mapping.count;foot=t.tensorRule
            if mapping.source()==nil {foot="窗口超出输入范围，补零"}
            return
        }
        switch t.op {
        case .sigmoid,.selectMask:foot=t.tensorRule
        case .mat:count=a.c;foot="\(count) 项    Σ = "+precise(total)
        case .rms:
            count=a.r
            for k in 0..<count{let x=v(at(k));aggregate+=x*x}
            foot=num(v(at(r)))+" ÷ √("+precise(aggregate)+" / \(count) + 10⁻⁶)"
        case .softmax,.causal:
            count=t.op == .causal ? c+1:a.r
            hi=v(at(0))
            for k in 0..<count{hi=max(hi,v(at(k)))}
            for k in 0..<count{aggregate+=exp(v(at(k))-hi)}
            foot=precise(exp(v(at(r))-hi))+" ÷ "+precise(aggregate)
        case .meanLoss:
            count=a.count
            aggregate=data[ids[0]]!.reduce(0.0){$0+Double($1)}
            foot="Σ = "+precise(aggregate)+"   ÷ "+String(count)
        case .mse:
            count=a.count
            for j in 0..<count{let d=v(Cell(ids[0],j))-v(Cell(ids[1],j));aggregate+=d*d}
            foot="Σ = "+precise(aggregate)+"   ÷ \(count)"
        case .nll,.ce:
            if t.op == .nll,let score=studio.sheet.at(ids[0])?.wires.first ?? nil {
                probabilityScores=data[score]
            }
            count=t.op == .ce ? a.c*(a.r+1):a.c
            for j in 0..<a.c{
                let x=v(point(target(j),j))
                aggregate+=t.op == .ce ? lse(j)-x : nll(point(target(j),j))
            }
            foot="Σ = "+precise(aggregate)+"   ÷ \(a.c)"
        case .formula:
            let p=code!
            intermediate=p.evaluate(dest.i,read:v)
            codeLines=p.range(dest.i).filter{p.ops[$0].x>1}
            if codeLines.isEmpty{codeLines=[p.range(dest.i).lowerBound]}
            count=codeLines.count;foot=t.overrides?["\(r),\(c)"] ?? t.expression ?? ""
        default:break
        }
    }
    func line(_ n:Int)->Equation{
        if let rule{return rule.equation(cell,n,read:v)}
        if feed != nil{return Equation(Operand("—"),"",nil,total)}
        let x=ids.first ?? cell.id
        let u=Cell(x,cell.i),w=Cell(ids.last ?? x,cell.i)
        if let path {
            guard let ref=path.source(n) else{return Equation(Operand("0",caption:"边界补零"),"补零",nil,0)}
            let a=Operand(ref)
            switch t.op {
            case .batchMat:
                let b=path.right(n)
                return Equation(a,"×",Operand(b),v(ref)*v(b))
            case .meanAxis:return Equation(a,"÷",Operand(String(count)),v(ref)/Double(count))
            case .sumAxis:return Equation(a,"求和项",nil,v(ref))
            case .maxAxis:return Equation(a,"候选值",nil,v(ref))
            case .topK:return Equation(a,"排序值",nil,v(ref))
            default:return Equation(a,t.op.name,nil,total)
            }
        }
        switch t.op{
        case .selectMask:
            let b=Cell(ids[v(u)==1 ? 1:2],cell.i)
            return Equation(Operand(u),"→",Operand(b),total)
        case .sigmoid:return Equation(Operand(u),"σ(x)",nil,total)
        case .mat:
            let l=Cell(x,r*a.c+n),b=Cell(ids[1],n*shape.c+c)
            return Equation(Operand(l),"×",Operand(b),v(l)*v(b))
        case .meanLoss:
            let k=Cell(x,n)
            return Equation(Operand(k),"÷",Operand(String(count)),v(k)/Double(count))
        case .mse:
            let l=Cell(x,n),b=Cell(ids[1],n),d=v(l)-v(b)
            return Equation(Operand(l),"−",Operand(b),d*d)
        case .ce,.nll:
            let j=t.op == .ce ? n/(a.r+1):n
            if t.op == .ce,n%(a.r+1)<a.r{
                let input=point(n%(a.r+1),j)
                return Equation(Operand(input),"exp(x − \(num(lse(j))))",nil,exp(v(input)-lse(j)))
            }
            let k=point(target(j),j)
            return Equation(Operand(Cell(ids[1],j)),"→",Operand(k),t.op == .ce ? lse(j)-v(k):nll(k))
        case .softmax,.causal:return Equation(Operand(at(n)),"exp(x − \(num(hi)))",nil,exp(v(at(n))-hi))
        case .rms:let k=at(n);return Equation(Operand(k),"x²",nil,v(k)*v(k))
        case .silu:return Equation(Operand(u),"x ÷ (1 + exp(−x))",nil,total)
        case .relu:return Equation(Operand(u),"max(0, x)",nil,total)
        case .tanh:return Equation(Operand(u),"tanh(x)",nil,total)
        case .transpose:return Equation(Operand(atTranspose()),"ᵀ",nil,total)
        case .scale:return Equation(Operand(u),"×",Operand(num(t.factor)),total)
        case .add,.mul:return Equation(Operand(u),t.op == .add ? "+":"×",Operand(w),total)
        case .lookupRows:return Equation(Operand(Cell(ids[1],c)),"→",Operand(Cell(x,target(c)*a.c+r)),total)
        case .lookup:return Equation(Operand(Cell(ids[1],c)),"→",Operand(Cell(x,r*a.c+target(c))),total)
        case .formula:
            let program=code!,start=program.range(cell.i).lowerBound
            let i=codeLines[n],word=program.ops[i],op=MathOp(rawValue:word.x)!
            func operand(_ idx:Int)->Operand{
                let w=program.ops[idx]
                if w.x==1{return Operand(program.source(w))}
                return Operand(precise(intermediate[idx-start]),caption:MathOp(rawValue:w.x)?.detailLabel)
            }
            let l=operand(op.rawValue<=1 ? i:Int(word.y))
            return Equation(l,op.binary ? op.sign:op.rawValue>1 ? op.sign+"(x)":"",op.binary ? operand(Int(word.z)):nil,n==count-1 ? total:intermediate[i-start])
        default:return Equation(Operand(u),"",nil,total)
        }
    }
    func atTranspose()->Cell{Cell(ids[0],c*a.c+r)}
    func rowFor(_ x:Cell)->Int{
        if let rule{return rule.row(cell,x)}
        switch t.op{
        case .mse,.meanLoss:return x.i
        case .ce:return x.id==ids[1] ? x.i*(a.r+1)+a.r:x.i%a.c*(a.r+1)+x.i/a.c
        case .nll:return x.id==ids[1] ? x.i:x.i%a.c
        case .softmax,.causal,.rms:return x.i/a.c
        default:
            return (0..<count).first{let l=line($0);return l.a.ref==x || l.b?.ref==x} ?? 0
        }
    }
    func evaluate(_ key:Cell,_ x:Double)->Double{
        func read(_ k:Cell)->Double{k==key ? x:v(k)}
        if let rule {
            let row=rule.row(cell,key)
            // Vary a single term while anchoring the curve to the recorded output.
            return total + (rule.equation(cell,row,read:read).result-line(row).result)
        }
        func label(_ j:Int)->Int{Int(read(Cell(ids[1],j)))}
        let u=Cell(ids.first ?? cell.id,cell.i)
        if let path {
            switch t.op {
            case .batchMat:
                var y=0.0
                for j in 0..<count {y+=read(path.source(j)!)*read(path.right(j))}
                return y
            case .sumAxis,.meanAxis:return total+(x-v(key))/(t.op == .sumAxis ? 1:Double(count))
            case .maxAxis:
                var y = -Double.infinity
                for j in 0..<count {y=max(y,read(path.source(j)!))}
                return y
            case .topK:
                let candidate=read(u)
                var rank=0
                for j in 0..<count {
                    let ref=path.source(j)!,z=read(ref)
                    if z>candidate || (z==candidate && ref.i<u.i){rank+=1}
                }
                return rank<path.v.length ? 1:0
            default:return path.source().map(read) ?? 0
            }
        }
        switch t.op{
        case .selectMask:return read(Cell(ids[read(u)==1 ? 1:2],cell.i))
        case .sigmoid:return 1/(1+exp(-read(u)))
        case .mat:
            var y=0.0
            for j in 0..<a.c{y+=read(Cell(ids[0],r*a.c+j))*read(Cell(ids[1],j*shape.c+c))}
            return y
        case .mse:
            let j=key.i,l=Cell(ids[0],j),b=Cell(ids[1],j),d=v(l)-v(b),e=read(l)-read(b)
            return (aggregate-d*d+e*e)/Double(a.count)
        case .ce,.nll:
            let j=key.i%a.c
            let old=v(point(target(j),j)),now=read(point(label(j),j))
            if t.op == .nll{
                let before=nll(point(target(j),j))
                return (aggregate-before+nll(point(label(j),j),change:key,x:x))/Double(a.c)
            }
            return (aggregate-lse(j)+old+lse(j,change:key,x:x)-now)/Double(a.c)
        case .rms:return read(at(r))/sqrt((aggregate-v(key)*v(key)+x*x)/Double(count)+1e-6)
        case .softmax,.causal:
            var high=read(at(0)),sum=0.0
            for j in 0..<count{high=max(high,read(at(j)))}
            for j in 0..<count{sum+=exp(read(at(j))-high)}
            return exp(read(at(r))-high)/sum
        case .silu:return x/(1+exp(-x))
        case .relu:return max(0,x)
        case .tanh:return tanh(x)
        case .scale:return x*Double(t.factor)
        case .mul:return read(u)*read(Cell(ids[1],cell.i))
        case .add:return read(u)+read(Cell(ids[1],cell.i))
        case .meanLoss:return (aggregate-v(key)+x)/Double(count)
        case .lookupRows:return read(Cell(ids[0],label(c)*a.c+r))
        case .lookup:return read(Cell(ids[0],r*a.c+label(c)))
        case .formula:return code!.evaluate(cell.i,read:read).last!
        default:return x
        }
    }
}
