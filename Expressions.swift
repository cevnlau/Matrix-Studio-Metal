import Foundation

// Table expressions are parsed into a restricted arithmetic tree. Neither
// document text nor UI input is compiled as executable Swift or Metal code.
enum MathOp:UInt32 {
    case number,source,plus,minus,times,divide,negative,relu,silu,tanh,exp,log,sqrt
    var sign:String{["","","+","−","×","÷","−","ReLU","SiLU","tanh","exp","ln","√"][Int(rawValue)]}
    var binary:Bool{rawValue>=2 && rawValue<=5}
    func value(_ x:Double,_ y:Double=0)->Double{
        switch self {
        case .plus:return x+y
        case .minus:return x-y
        case .times:return x*y
        case .divide:return x/y
        case .negative:return -x
        case .relu:return max(0,x)
        case .silu:return x/(1+Foundation.exp(-x))
        case .tanh:return Foundation.tanh(x)
        case .exp:return Foundation.exp(x)
        case .log:return Foundation.log(x)
        case .sqrt:return Foundation.sqrt(x)
        default:return x
        }
    }
}
enum Axis:Equatable {
    case row,col,reduce,index(Int)
    func offset(_ row:Int,_ col:Int,_ k:Int)->Int{
        switch self{case .row:return row;case .col:return col;case .reduce:return k;case let .index(i):return i}
    }
    var reduced:Bool {if case .reduce=self{return true};return false}
}
indirect enum Term:Equatable {
    case literal(Float),ref(String,Axis,Axis),unary(MathOp,Term),binary(MathOp,Term,Term),sum(Term)
    func visit(_ f:(String,Axis,Axis)throws->Void) rethrows {
        switch self{
        case let .ref(s,i,j):try f(s,i,j)
        case let .unary(_,a),let .sum(a):try a.visit(f)
        case let .binary(_,a,b):try a.visit(f);try b.visit(f)
        case .literal:break
        }
    }
}
final class ExpressionReader {
    private static let binary:[Character:MathOp]=["+":.plus,"-":.minus,"*":.times,"/":.divide]
    private var a:[Character],pos=0,depth=0
    static let letters=Array("ABCDEFGH").map(String.init)
    init(_ text:String){
        a=Array(text.replacingOccurrences(of:"×",with:"*").replacingOccurrences(of:"÷",with:"/").replacingOccurrences(of:"−",with:"-").filter{!$0.isWhitespace})
    }
    var c:Character{pos<a.count ? a[pos]:"\0"}
    func accept(_ v:Character)->Bool{if c != v{return false};pos+=1;return true}
    func expect(_ v:Character)throws{if !accept(v){throw Issue("第 \(pos+1) 位缺少 \(v)")}}
    func parse()throws->Term{
        guard a.count<=512 else{throw Issue("公式超过 512 字符")}
        _=accept("=")
        let x=try expression()
        guard pos==a.count else{throw Issue("第 \(pos+1) 位无法解析")}
        return x
    }
    func expression(_ level:Int=0)throws->Term{
        guard depth<48 else{throw Issue("公式嵌套过深")}
        depth+=1;defer{depth-=1}
        var lhs=try atom()
        while let op=Self.binary[c]{
            let prec=op == .plus || op == .minus ? 1:2
            if prec<=level{break}
            pos+=1
            lhs = .binary(op,lhs,try expression(prec))
        }
        return lhs
    }
    func axis()throws->Axis{
        if accept("i"){return .row}
        if accept("j"){return .col}
        if accept("k"){return .reduce}
        let start=pos
        while c.isNumber{pos+=1}
        guard let n=Int(String(a[start..<pos])),(1...4096).contains(n) else{throw Issue("第 \(start+1) 位下标无效")}
        return .index(n-1)
    }
    func atom()throws->Term{
        if accept("-"){return .unary(.negative,try expression(3))}
        if accept("("){let v=try expression();try expect(")");return v}
        let start=pos
        if c.isNumber || c=="."{
            while c.isNumber || c=="."{pos+=1}
            if accept("e") || accept("E"){if !accept("+"){_=accept("-")};while c.isNumber{pos+=1}}
            guard let v=Float(String(a[start..<pos])),v.isFinite else{throw Issue("数字无效")}
            return .literal(v)
        }
        while c.isLetter{pos+=1}
        let name=String(a[start..<pos])
        if Self.letters.contains(name){
            if !accept("["){return .ref(name,.row,.col)}
            let i=try axis();try expect(",");let j=try axis();try expect("]")
            return .ref(name,i,j)
        }
        guard !name.isEmpty else{throw Issue("第 \(pos+1) 位缺少运算项")}
        try expect("(")
        let x=try expression()
        try expect(")")
        if name.lowercased()=="sum"{return .sum(x)}
        let ops:[String:MathOp]=["relu":.relu,"silu":.silu,"tanh":.tanh,"exp":.exp,"log":.log,"ln":.log,"sqrt":.sqrt]
        guard let op=ops[name.lowercased()] else{throw Issue("未知函数 "+name)}
        return .unary(op,x)
    }
}
struct Rules {
    let base:Term
    var special=[Int:Term]()
    var bindings=[String]()
    init(_ tile:Tile)throws{
        base=try ExpressionReader(tile.expression ?? "A[i,j]").parse()
        var names=Set<String>()
        if (tile.overrides?.count ?? 0)<tile.rows*tile.cols{base.visit{s,_,_ in names.insert(s)}}
        for (position,text) in tile.overrides ?? [:]{
            let pair=position.split(separator:",").compactMap{Int($0)}
            guard pair.count==2,(0..<tile.rows).contains(pair[0]),(0..<tile.cols).contains(pair[1]) else{throw Issue("单格坐标越界")}
            let term=try ExpressionReader(text).parse()
            special[pair[0]*tile.cols+pair[1]]=term
            term.visit{s,_,_ in names.insert(s)}
        }
        bindings=names.sorted()
    }
}
// Instructions are packed as uint4 (op, operand 1, operand 2, reserved).
// Each output owns a contiguous range, including every term of a sum.
struct Program {
    typealias Word=SIMD4<UInt32>
    var ops=[Word](),starts=[UInt32](arrayLiteral:0)
    var gather=[[UInt32]]()
    let inputs:[Int]
    init(_ t:Tile,_ shapes:[Shape],_ rules:Rules,budget:Int)throws{
        inputs=t.wires.compactMap{$0}
        let names=Dictionary(uniqueKeysWithValues:rules.bindings.enumerated().map{($1,$0)})
        var ops=[Word](),bounds=[UInt32](arrayLiteral:0)
        func emit(_ op:MathOp,_ l:UInt32,_ r:UInt32=0)throws->UInt32{
            if ops.count>=budget {throw Issue("自定义公式计算量过大")}
            ops.append(Word(op.rawValue,l,r,0));return UInt32(ops.count-1)
        }
        func compile(_ x:Term,_ r:Int,_ c:Int,_ k:Int = -1)throws->UInt32{
            switch x {
            case let .literal(v):return try emit(.number,v.bitPattern)
            case let .ref(s,u,v):
                let index=names[s]!,shape=shapes[index]
                let i=u.offset(r,c,k),j=v.offset(r,c,k)
                guard i>=0,j>=0,i<shape.r,j<shape.c else{throw Issue("\(t.name) · \(s)[\(i+1),\(j+1)] 越界")}
                return try emit(.source,UInt32(index),UInt32(i*shape.c+j))
            case let .unary(op,a):return try emit(op,compile(a,r,c,k))
            case let .binary(op,a,b):return try emit(op,compile(a,r,c,k),compile(b,r,c,k))
            case let .sum(a):
                guard k<0 else{throw Issue("sum 不可嵌套")}
                var n=0
                try a.visit{s,i,j in
                    let d=shapes[names[s]!]
                    for size in [i.reduced ? d.r:0,j.reduced ? d.c:0] where size>0{
                        if n>0 && n != size{throw Issue("求和维度不一致")};n=size
                    }
                }
                guard n>0 else{throw Issue("sum 缺少下标 k")}
                var total=try compile(a,r,c,0)
                for term in 1..<n{total=try emit(.plus,total,compile(a,r,c,term))}
                return total
            }
        }
        for i in 0..<(t.rows*t.cols){
            _=try compile(rules.special[i] ?? rules.base,i/t.cols,i%t.cols)
            bounds.append(UInt32(ops.count))
        }
        self.ops=ops;starts=bounds
        // Pack a reverse index per edge so repeated references accumulate
        // deterministically without writes racing between GPU threads.
        for (slot,d) in shapes.enumerated(){
            var rows=[UInt32](repeating:UInt32(d.count+1),count:d.count+1)
            for op in ops where op.x==1 && op.y==slot{rows[Int(op.z)+1]+=1}
            for i in 1...d.count{rows[i]+=rows[i-1]-UInt32(d.count+1)}
            var tails=rows
            rows += [UInt32](repeating:0,count:Int(tails.last!)-tails.count)
            for (idx,op) in ops.enumerated() where op.x==1 && op.y==slot {
                let j=Int(op.z)
                rows[Int(tails[j])]=UInt32(idx);tails[j]+=1
            }
            gather.append(rows)
        }
    }
    func range(_ i:Int)->Range<Int>{Int(starts[i])..<Int(starts[i+1])}
    func source(_ op:Word)->Cell {Cell(inputs[Int(op.y)],Int(op.z))}
    func references(_ i:Int)->[Cell]{ops[range(i)].compactMap{$0.x==1 ? source($0):nil}}
    func evaluate(_ i:Int,read:(Cell)->Double)->[Double]{
        let bounds=range(i),base=bounds.lowerBound
        var values=[Double]()
        for w in ops[bounds]{
            let op=MathOp(rawValue:w.x)!
            switch op{
            case .number:values.append(Double(Float(bitPattern:w.y)))
            case .source:values.append(read(source(w)))
            default:values.append(op.value(values[Int(w.y)-base],op.binary ? values[Int(w.z)-base]:0))
            }
        }
        return values
    }
}
