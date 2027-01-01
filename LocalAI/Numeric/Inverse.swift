import Foundation
struct Recovery {
    var title:String, note:String
    var source:Int?=nil, values:[Double]=[], alternative:[Double]=[], indices:[Int]=[]
    var residual:Double?=nil
    var tint:Int {values.isEmpty ? 0 : alternative.isEmpty ? 1:2}
}
// Independent from gradient propagation. Source values are retrieved only by
// the comparison view. Linear solves accept rectangular and dependent matrices.
func linearSolve(_ matrix:[[Double]],_ y:[Double],_ source:Int,_ indices:[Int])->Recovery {
    let n=matrix[0].count,m=y.count
    guard max(n,m)<=512 else{return Recovery(title:"未判定",note:"当前反算窗口支持最大 512 × 512 的系数矩阵。")}
    var a=(0..<m).map{matrix[$0]+[y[$0]]},pivots=[Int]()
    let peak=matrix.flatMap{$0}.map(abs).max() ?? 0
    for j in 0..<n {
        let r=pivots.count
        guard r<m else {break}
        let pick=(r..<m).max {abs(a[$0][j]) < abs(a[$1][j])}!
        if abs(a[pick][j])<=peak*1e-9 {continue}
        a.swapAt(r,pick)
        let v=a[r][j]
        for k in j...n {a[r][k]/=v}
        let row=a[r]
        for i in 0..<m where i != r {
            let v=a[i][j]
            if v != 0 {for k in j...n {a[i][k]-=row[k]*v}}
        }
        pivots.append(j)
    }
    var x=[Double](repeating:0,count:n),alt=[Double]()
    for (i,p) in pivots.enumerated(){x[p]=a[i][n]}
    if let f=(0..<n).first(where:{!pivots.contains($0)}){
        alt=x;alt[f]=1
        for (i,p) in pivots.enumerated(){alt[p]-=a[i][f]}
    }
    func residual(_ v:[Double])->Double{
        zip(matrix,y).map{row,b in abs(zip(row,v).reduce(0){$0+$1.0*$1.1}-b)}.max() ?? 0
    }
    let err=max(residual(x),alt.isEmpty ? 0:residual(alt))
    guard err.isFinite,err<1e-4*max(1,y.map(abs).max() ?? 0) else {return Recovery(title:"精度不足",note:"回代误差过大，不能可靠判定。")}
    let tail=alt.isEmpty ? "当前权重下，全部分量可以反算。":"缺少 \(n-pivots.count) 个独立约束。两组解回代都成立。"
    return Recovery(title:alt.isEmpty ? "可唯一反推":"不唯一",note:"\(m) 条方程 · \(pivots.count) 个独立约束 · \(n) 个未知数。"+tail,source:source,values:x,alternative:alt,indices:indices,residual:err)
}
struct AffineTerm {
    var base:Double
    var parts=[Int:Double]()
    func scaled(_ by:Double)->AffineTerm{
        AffineTerm(base:base*by,parts:parts.mapValues{$0*by})
    }
}
func affineRows(_ code:Program,_ frame:Frame,_ shape:Shape,_ col:Int,_ id:Int)->([AffineTerm],Set<Int>)?{
    guard shape.r<=512 else{return nil}
    var indices=Set<Int>(),rows=[AffineTerm]()
    for row in 0..<shape.r{
        let range=code.range(row*shape.c+col)
        if range.count>16384{return nil}
        var stack=[AffineTerm]()
        for w in code.ops[range]{
            let op=MathOp(rawValue:w.x)!
            if op == .number{stack.append(AffineTerm(base:Double(Float(bitPattern:w.y))));continue}
            if op == .source{
                let ref=code.source(w)
                if ref.id==id {
                    indices.insert(ref.i)
                    if indices.count>512{return nil}
                    stack.append(AffineTerm(base:0,parts:[ref.i:1]))
                }else{stack.append(AffineTerm(base:Double(frame.values[ref.id]![ref.i])))}
                continue
            }
            let b=op.binary ? stack.removeLast():AffineTerm(base:0)
            var a=stack.removeLast()
            switch op{
            case .plus,.minus:
                let sign=op == .plus ? 1.0:-1.0
                a.base+=sign*b.base
                for (key,x) in b.parts{a.parts[key,default:0]+=sign*x}
                stack.append(a)
            case .negative:stack.append(a.scaled(-1))
            case .times:
                guard a.parts.isEmpty || b.parts.isEmpty else{return nil}
                stack.append(a.parts.isEmpty ? b.scaled(a.base):a.scaled(b.base))
            case .divide:
                guard b.parts.isEmpty,b.base != 0 else{return nil}
                stack.append(a.scaled(1/b.base))
            default:
                guard a.parts.isEmpty else{return nil}
                stack.append(AffineTerm(base:op.value(a.base)))
            }
        }
        rows.append(stack.last!)
    }
    return (rows,indices)
}
func invertFormula(_ code:Program,_ frame:Frame,_ shape:Shape,_ y:[Double],_ col:Int,_ id:Int)->Recovery{
    guard let (rows,indices)=affineRows(code,frame,shape,col,id) else{return Recovery(title:"未判定",note:"")}
    let order=indices.sorted()
    guard !order.isEmpty else{return Recovery(title:"未引用",note:"")}
    let matrix=rows.map{r in order.map{r.parts[$0] ?? 0}}
    var result=linearSolve(matrix,zip(y,rows).map{$0-$1.base},id,order)
    if result.tint==1{result.title="引用格可反推"}
    result.note="\(shape.r) × \(order.count)"
    return result
}
