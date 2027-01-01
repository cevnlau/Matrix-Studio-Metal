import Foundation

struct Issue: LocalizedError {
    let message:String
    init(_ m:String){message=m}
    var errorDescription:String? { message }
}
enum Op: Int, Codable, CaseIterable {
    case input, weight, target, mat, add, mul, silu, tanh, relu, transpose, softmax, causal, rms, mse, ce, output, lookup, scale, nll, formula, meanLoss, lookupRows
    case window, concat, reshape, broadcast, sumAxis, meanAxis, maxAxis, slice, batchMat, sigmoid, selectMask, topK
    var name:String { ["输入表","权重表","目标表","线性投影","逐格相加","逐格相乘","SiLU 激活","Tanh 激活","ReLU 激活","转置","Softmax","因果 Softmax","均方根归一化","均方误差","逐词交叉熵","输出表","按列查词向量","缩放","概率交叉熵","自定义公式","平均损失","按行查词向量","滑动窗口","拼接","重塑","广播","按轴求和","按轴平均","按轴最大","切片","分批矩阵乘法","Sigmoid 激活","掩码选择","前 K 项掩码"][rawValue] }
    var ports:[String] {
        switch self {
        case .input,.weight,.target:return []
        case .formula:return ["A"]
        case .mat:return ["权重 W","输入 X"]
        case .lookup,.lookupRows:return ["嵌入 E","词号"]
        case .meanLoss:return ["逐项损失"]
        case .ce:return ["分数","词号"]
        case .nll:return ["概率","词号"]
        case .mse:return ["预测","目标"]
        case .mul,.add,.concat,.batchMat:return ["A","B"]
        case .selectMask:return ["掩码","真值","假值"]
        default:return ["输入"]
        }
    }
    var root:Bool { ports.isEmpty }
    var embedding:Bool { self == .lookup || self == .lookupRows }
    var loss:Bool { self == .meanLoss || self == .ce || self == .mse || self == .nll }
    var rule:String {
        switch self {
        case .mat:return "W × X"
        case .add:return "A + B"
        case .mul:return "A ⊙ B"
        case .mse:return "平均 (预测 − 目标)²"
        case .ce,.nll:return "平均 −ln P(目标)"
        case .rms:return "X ÷ RMS(X)"
        case .causal:return "按列屏蔽未来词"
        case .lookup:return "按词号取列"
        case .lookupRows:return "按词号取行"
        case .meanLoss:return "Σ ÷ 项数"
        default:return name
        }
    }
}
struct Shape:Equatable {
    let r:Int,c:Int
    init(_ r:Int,_ c:Int){self.r=r; self.c=c}
    var count:Int {r*c}
    var info:String {"\(r) × \(c)"}
}
// Discrete preprocessing is attached to real ports, while the trainable table
// remains a normal Metal weight buffer. These keys never depend on display names.
enum InputRole: String, Codable {
    case text, vocabulary, tokens, rowWeights, columnWeights
    var ports:[String] {
        switch self {
        case .tokens: return ["原文","词库"]
        case .rowWeights,.columnWeights: return ["词库"]
        default: return []
        }
    }
    var discrete:Bool {self != .rowWeights && self != .columnWeights}
}
struct Tile:Codable,Equatable {
    var inputRole:InputRole?
    var sampler:StepSample?
    var transform:TensorConfig?
    let id:Int
    var op:Op, name:String, x:Double, y:Double
    var rows=1,cols=1
    var data=[Float]()
    var wires:[Int?]
    var rowNames:[String]?,columnNames:[String]?
    var expression:String?,overrides:[String:String]?,bindings:[String]?
    var ports:[String]{
        if sampler != nil {return (0..<max(0,min(cols,8))).map{"数据 "+String($0+1)}+["掩码"]}
        return inputRole?.ports ?? (op == .formula ? bindings ?? ["A"]:op.ports)
    }
    var factor:Float=1
    var maskFuture:Bool?
    var tintID:String?
    var viewW:Double?,viewH:Double?,axesFlipped:Bool?
    var folded=false
    var parameterCount:Int {op == .weight ? data.count:0}
    // A source selected before its letter occurs in a formula is an editor
    // choice only. Only wires participate in execution and differentiation.
    var reservedSources:[String:Int]?
    var portLabels:[String]?
    var portTitles:[String]{
        if let labels=portLabels,labels.count==ports.count{return labels}
        return ports
    }
    init(_ id:Int,_ op:Op,_ name:String,_ x:Double,_ y:Double,_ wires:[Int?]=[],_ r:Int=1,_ c:Int=1,_ data:[Float]=[]){
        self.id=id; self.op=op; self.name=name; self.x=x; self.y=y
        self.wires=wires.isEmpty ? Array(repeating:nil,count:op.ports.count) : wires
        self.rows=r; self.cols=c; self.data=data
        if op.root && data.isEmpty { self.data=op == .weight ? Self.seed(r,c,id) : Array(repeating:0,count:r*c) }
    }
    static func seed(_ r:Int,_ c:Int,_ id:Int)->[Float]{
        var s=UInt32(truncatingIfNeeded:id &* 39107 &+ 721)
        return (0..<(r*c)).map{_ in s=s &* 1664525 &+ 1013904223;return (Float(s)/2147483648-1)*sqrt(6/Float(r+c))}
    }
}
struct TraceEdition: Codable, Equatable {
    let version:Int,step:Int,scope:String,key:String,report:Data
}
struct Sheet:Codable,Equatable {
    var traceReports:[TraceEdition]?
    var title:String
    var tiles:[Tile]
    var step=0,rate:Float=0.05
    var words:[String]=[]
    var inputText:String?
    var groups:[TileGroup]? = nil
    var plots:[TablePlot]? = nil
    var archiveName:String? = nil
    var lossState:LossState? = nil
    var batch:TrainingBatch?
    var schedule:TrainingSchedule?
    var validationBinding:ValidationBinding?
    func displayName(_ t:Tile)->String{
        guard tiles.contains(where:{$0.id != t.id && $0.name==t.name}) else{return t.name}
        let groupName=group(for:t.id)?.name
        let name=groupName.map{$0+" · "+t.name} ?? t.name
        guard tiles.contains(where:{$0.id != t.id && $0.name==t.name && group(for:$0.id)?.name==groupName}) else{return name}
        return name+String(format:"  (%.0f, %.0f)",t.x,t.y)
    }
    var next:Int {(tiles.map(\.id).max() ?? 0)+1}
    func at(_ id:Int)->Tile? {tiles.first{$0.id==id}}
    mutating func edit(_ id:Int,_ f:(inout Tile)->Void){if let i=tiles.firstIndex(where:{$0.id==id}){f(&tiles[i])}}
    func check() throws {
        try validateGroups()
        try checkPlots()
        if let schedule,!schedule.valid {throw Issue("训练轮次或步数无效")}
        guard tiles.count<=256,Set(tiles.map(\.id)).count==tiles.count,step>=0,step<1_000_000_000,rate>0,rate<=10 else {throw Issue("工程编号、学习率或表格数量异常")}
        var intervals=[Int:Int]()
        for t in tiles {
            if let interval=t.sampler?.every,let mask=t.wires.last ?? nil {
                if let prior=intervals[mask],prior != interval {throw Issue("同一掩码的取样间隔需一致")}
                intervals[mask]=interval
            }
            if let w=t.viewW,!(313...6000).contains(w){throw Issue("表格显示宽度无效")}
            if let h=t.viewH,!(126...6000).contains(h){throw Issue("表格显示高度无效")}
            guard CanvasColors.isValid(t.tintID),t.id>0,t.id<1_000_000,t.wires.count==t.ports.count,t.wires.compactMap({$0}).allSatisfy({at($0) != nil}),t.x.isFinite,t.y.isFinite,abs(t.x)<1e6,abs(t.y)<1e6,t.factor.isFinite,
                (1...4096).contains(t.rows),(1...4096).contains(t.cols),t.data.count==(t.op.root ? t.rows*t.cols : 0),t.data.allSatisfy(\.isFinite)
            else {throw Issue(t.name+" 的尺寸、连线或数值有误")}
            try TensorIndex.validate(t)
            try checkSample(t)
        }
    }
    // A partial graph is editable. Only complete nodes execute. A loss must
    // belong to a complete branch with a trainable ancestor to allow SGD.
    func plan() throws -> Plan {
        try check()
        var budget=4_000_000
        var todo=tiles,done=Set<Int>(),p=Plan()
        while !todo.isEmpty {
            guard let i=todo.firstIndex(where:{Set($0.wires.compactMap{$0}).isSubset(of:done)}) else {throw Issue("出现循环连线。每张表只能依赖自己的上游。")}
            let t=todo.remove(at:i);done.insert(t.id)
            let sources=t.wires.compactMap{$0}
            let inputs=sources.compactMap{p.shapes[$0]}
            if t.inputRole != nil || sources.contains(where:{at($0)?.inputRole == .text || at($0)?.inputRole == .vocabulary}){
                try checkSource(t)
            }
            let rules=t.op == .formula ? try Rules(t):nil
            if let rules=rules,rules.bindings != t.ports {throw Issue(t.name+" 公式与连线不一致")}
            if inputs.count != t.wires.count {p.pending.append(t.name);continue}
            var shape=t.op.root ? Shape(t.rows,t.cols) : inputs.first ?? Shape(t.rows,t.cols)
            if t.inputRole?.discrete == true { p.ids.insert(t.id) }
            func verify(_ condition:Bool,_ message:String)throws {if !condition{throw Issue(t.name+" "+message)}}
            switch t.op {
            case .formula:
                shape=Shape(t.rows,t.cols)
                try verify(shape.count<=2_000_000,"单表超过 200 万格")
                let code=try Program(t,inputs,rules!,budget:budget)
                budget-=code.ops.count;p.programs[t.id]=code
            case .topK,.window,.concat,.reshape,.broadcast,.sumAxis,.meanAxis,.maxAxis,.slice,.batchMat:
                shape=try TensorIndex.shape(t,inputs:inputs)
                if t.op == .topK {p.ids.insert(t.id)}
            case .selectMask:
                try verify(inputs.allSatisfy{$0==inputs[0]},"掩码和两个候选表必须同形")
                guard let mask=at(sources[0]),mask.op == .topK || mask.op == .input || mask.op == .target,
                      mask.sampler==nil,mask.inputRole==nil,mask.data.allSatisfy({$0==0 || $0==1})
                else{throw Issue(t.name+" 掩码应为前 K 项掩码或固定的 0/1 输入、目标表")}
                p.ids.insert(mask.id)
            case .mat:
                try verify(inputs[0].c==inputs[1].r,"矩阵不匹配，左表有 \(inputs[0].c) 列，右表有 \(inputs[1].r) 行。")
                shape=Shape(inputs[0].r,inputs[1].c)
            case .mse,.add,.mul:
                try verify(inputs[0]==inputs[1],"两张输入表必须同形，当前为 "+inputs[0].info+" 和 "+inputs[1].info)
                if t.op == .mse {shape=Shape(1,1)}
            case .transpose: shape=Shape(shape.c,shape.r)
            case .causal:try verify(shape.r==shape.c,"因果注意力需要方阵")
            case .meanLoss:shape=Shape(1,1)
            case .lookup,.lookupRows,.ce,.nll:
                if t.op.embedding,let role=at(sources[0])?.inputRole{
                    try verify(role == (t.op == .lookupRows ? .rowWeights:.columnWeights),"词库方向与查表不一致")
                }
                if t.op == .nll {try verify(at(sources[0])?.op == .softmax,"概率交叉熵的首项应接 Softmax 表")}
                let goal=at(sources[1])!,vocab=t.op == .lookup ? shape.c:shape.r
                try verify((goal.op == .input || goal.op == .target) && inputs[1].r==1 && validIndices(goal,limit:vocab),"词号需要单行输入或目标表，取值 0 至 \(vocab-1)")
                if t.op.loss {try verify(inputs[1].c==shape.c,"每个词位对应一个目标词号");shape=Shape(1,1)}
                else {shape=Shape(t.op == .lookupRows ? shape.c:shape.r,inputs[1].c)}
                p.ids.insert(goal.id)
            default:break
            }
            try verify(shape.count<=2_000_000 && p.count+shape.count<=6_000_000,"超出当前工程的数值容量")
            p.shapes[t.id]=shape;p.sequence.append(t);p.count+=shape.count
            if t.op.loss {
                try verify(p.loss==nil,"每个工程只使用一个训练损失，请移除多余的损失节点")
                p.loss=t.id
            }
        }
        if let k=p.loss {
            p.active.insert(k)
            for t in p.sequence.reversed() where p.active.contains(t.id) && t.op != .topK {p.active.formUnion(t.wires.compactMap{$0})}
        }
        try prepareBatch(&p)
        return p
    }
    static func demo(_ n:Int)->Sheet {
        if n==3 {return Sheet(title:"空白工程",tiles:[])}
        if n==2 {return language("杯子很大。箱子很小。杯子很大。",width:4)}
        let x=Tile(1,.input,"输入特征 X",0,240,[],3,2,[0.72,-0.36,0.35,0.84,-0.58,0.44])
        if n==4{
            return Sheet(title:"降维与多解",tiles:[
                Tile(1,.input,"输入特征 X",0,0,[],3,2,x.data),
                Tile(2,.weight,"降维权重 W",0,240,[],2,3,[1,1,0,0,1,1]),
                Tile(3,.mat,"降维投影 Y",607,0,[2,1]),
                Tile(4,.target,"训练目标",607,240,[],2,2,[0.3,-0.2,0.1,0.8]),
                Tile(5,.mse,"平均损失",1093,98,[3,4])])
        }
        if n==1 {
            return Sheet(title:"双支路门控",tiles:[
                x,Tile(2,.weight,"门控权重 Wg",0,0,[],4,3),Tile(3,.weight,"数值权重 Wu",0,485,[],4,3),
                Tile(4,.mat,"门控投影 G",610,0,[2,1]),Tile(5,.silu,"门控激活 B",610,245,[4]),
                Tile(6,.mat,"数值支路 U",610,607,[3,1]),Tile(7,.mul,"门控输出 H",1098,218,[5,6]),
                Tile(8,.target,"训练目标",1098,486,[],4,2,[0.3,0.4,-0.2,0.5,0.14,0.4,-0.3,0.1]),
                Tile(9,.mse,"平均损失",1580,340,[7,8])])
        }
        return Sheet(title:"升维与还原",tiles:[
            Tile(1,.input,"输入特征 X",0,0,[],3,2,x.data),
            Tile(2,.weight,"投影权重 W",0,246,[],5,3),
            Tile(3,.mat,"升维投影 Y",607,0,[2,1]),
            Tile(4,.tanh,"非线性激活",607,263,[3]),
            Tile(5,.target,"训练目标",1093,0,[],5,2,[0.8,-0.4,-0.7,0.3,0.5,0.6,-0.5,0.7,0.8,0.65]),
            Tile(6,.mse,"平均损失",1093,263,[4,5])])
    }
    static func language(_ text:String,width:Int)->Sheet {
        let chars=text.map(String.init)
        let words=Array(Set(chars)).sorted(),v=words.count
        let lookup=Dictionary(uniqueKeysWithValues:words.enumerated().map{($1,Float($0))})
        let ids=chars.map{lookup[$0]!},m=ids.count-1
        var sheet=Sheet(title:"中文逐字预测",tiles:[
            Tile(1,.input,"前文词号",0,0,[],1,m,Array(ids.dropLast())),
            Tile(2,.weight,"词嵌入权重",0,174,[],width,v),
            Tile(3,.lookup,"词向量 X",612,0,[2,1]),
            Tile(4,.transpose,"转置 Xᵀ",612,290,[3]),
            Tile(5,.mat,"自注意力分数",1224,0,[4,3]),
            Tile(6,.scale,"缩放分数",1224,315,[5]),
            Tile(7,.causal,"因果注意力",1836,315,[6]),
            Tile(8,.mat,"上下文",2448,0,[3,7]),
            Tile(9,.add,"残差",2448,312,[3,8]),
            Tile(10,.weight,"词表权重",3060,0,[],v,width),
            Tile(11,.mat,"词表分数",3060,315,[10,9]),
            Tile(12,.softmax,"下一字概率",3672,0,[11]),
            Tile(13,.target,"下一字词号",3672,308,[],1,m,Array(ids.dropFirst())),
            Tile(14,.nll,"逐词交叉熵",4284,190,[12,13])
        ],words:words,inputText:chars.dropLast().joined())
        sheet.edit(6){$0.factor=1/sqrt(Float(width))}
        return sheet
    }
}
struct Plan {
    let cache=ExecutionCache()
    var shared=Set<Int>(),sharedBoundary=Set<Int>()
    var programs=[Int:Program]()
    var shapes=[Int:Shape](),sequence=[Tile](),pending=[String](),active=Set<Int>(),ids=Set<Int>()
    var loss:Int?,count=0
    var ready:Bool {loss != nil && sequence.contains{$0.op == .weight && active.contains($0.id)}}
}
// Negative log probability from scores, including when Float32 Softmax
// has rounded the selected probability to zero. Keep the shift inside.
func scoreLoss(_ scores:[Float],columns:Int,index:Int)->Double {
    let column=stride(from:index%columns,to:scores.count,by:columns)
    let high=column.reduce(-Double.infinity){max($0,Double(scores[$1]))}
    let sum=column.reduce(0.0){$0+exp(Double(scores[$1])-high)}
    return (high-Double(scores[index]))+log(sum)
}

struct Frame {
    var batchLosses=[Float]()
    var timing=[String:Double]()
    // A probability derivative may exceed Float32 even when dL/dScore is
    // small. Never expose its empty slot as a zero or as an SGD gradient.
    var partialProbability:(id:Int,values:[Float],missing:Set<Int>)?
    func gradient(_ id:Int,_ i:Int)->Float? {
        if let g=grads[id]{return g[i]}
        guard let partialProbability,partialProbability.id==id,
              !partialProbability.missing.contains(i) else{return nil}
        return partialProbability.values[i]
    }
    // Optional validation readback belongs to this committed step, never to the archive.
    var validationProbabilities:[Float]?
    var values=[Int:[Float]](),grads=[Int:[Float]]()
    var loss:Float?
}


// A round is a configurable number of committed SGD steps on the current
// project. The canvas does not imply a corpus traversal or a batch sampler.
struct TrainingSchedule:Codable,Equatable {
    var rounds:Int
    var stepsPerRound:Int
    var completed=0
    var valid:Bool {
        (1...999_999).contains(rounds) && (1...999_999).contains(stepsPerRound)
            && total<1_000_000_000 && (0...total).contains(completed)
    }
    var total:Int {rounds*stepsPerRound}
    var round:Int {min(rounds,completed/stepsPerRound+1)}
    var status:[String:Int] {
        ["rounds":rounds,"stepsPerRound":stepsPerRound,"completed":completed,"total":total,"round":round]
    }
    mutating func advance(){
        completed=completed==total ? 1:completed+1
    }
}
