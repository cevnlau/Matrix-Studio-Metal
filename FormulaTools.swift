import Foundation

// Used by both "msm formula" and the in-app model. Each invocation operates
// on an immutable snapshot. Tools cannot dispatch arbitrary live commands.
struct FormulaCLI {
    let schema:FormulaSchema
    let engine:MetalEngine
    let target:Int

    init(sheet:Sheet,plan:Plan,frame:Frame,engine:MetalEngine,ports:ObjectMap,target:Int)throws {
        guard !ports.isEmpty else{throw Issue("请先选择来源表格")}
        let keys=ExpressionReader.letters
        guard Set(ports.keys).isSubset(of:keys) else{throw Issue("来源端口仅限 A 至 H")}
        var inputs=[FormulaSuggestion.Input]()
        for letter in keys where ports[letter] != nil {
            let id=try ports.int(letter)
            guard id != target,let shape=plan.shapes[id] else{throw Issue(letter+" 来源无效或尚未计算")}
            inputs.append(.init(port:letter,id:id,shape:shape))
        }
        self.engine=engine
        self.target=target
        schema=FormulaSchema(sheet:sheet,plan:plan,frame:frame,inputs:inputs)
    }

    enum Reply {
        case context(String)
        case result(FormulaSuggestion)
        func json() throws -> ObjectMap {
            switch self {
            case .context(let content):
                guard let data=try JSONSerialization.jsonObject(with:Data(content.utf8)) as? ObjectMap else{throw Issue("无法读取表格规范")}
                return data
            case .result(let draft):
                var data:ObjectMap=["op":String(describing:draft.op),"rows":draft.rows,"cols":draft.cols,
                                    "sources":draft.sources,"preview":draft.preview]
                if draft.op.embedding {data["indexBase"]=0}
                else {data["formula"]=draft.formula}
                return data
            }
        }
    }

    func invoke(_ tool:ObjectMap)throws->Reply {
        let call=try tool.text("command")
        let inputs=schema.inputs
        var edit:ObjectMap=["action":"add","id":target,"name":"试算","x":0,"y":0]
        let sources:[Int]
        switch call {
        case "schema":
            try tool.only("command")
            return .context(try schema.describe())
        case "inspect":
            try tool.only("command port row col")
            return .context(try schema.inspect(port:tool.text("port"),row:tool.int("row"),col:tool.int("col")))
        case "formula":
            try tool.only("command rows cols expression")
            let expression=try tool.text("expression",limit:512)
            let term=try ExpressionReader(expression).parse()
            var used=Set<String>()
            term.visit{key,_,_ in used.insert(key)}
            guard used==Set(inputs.map(\.port)) else{throw Issue("公式必须使用全部已连接端口，且只能使用这些端口")}
            guard !term.dividesByZero else{throw Issue("除数不能为零")}
            sources=inputs.map(\.id) // same alphabetic order as Rules.bindings
            edit["op"]="formula";edit["formula"]=expression
            edit["rows"]=try tool.int("rows",1...4096);edit["cols"]=try tool.int("cols",1...4096)
        case "lookup":
            try tool.only("command indices weights axis")
            let index=try tool.text("indices"),weight=try tool.text("weights"),axis=try tool.text("axis")
            guard inputs.count==2,index != weight,let ids=inputs.first(where:{$0.port==index}),
                  let table=inputs.first(where:{$0.port==weight}),["rows","columns"].contains(axis)
            else{throw Issue("查表需要一个索引端口、一个权重端口及明确的行列方向")}
            let byRow=axis=="rows",limit=byRow ? table.shape.r:table.shape.c
            guard schema.canIndex(ids.id,limit:limit) else{
                let unit=byRow ? "行":"列"
                throw Issue("查 \(weight) 的\(unit)时，\(index) 必须是单行输入或目标表，索引为 0 至 \(limit-1) 的整数")
            }
            edit["op"]=byRow ? "lookupRows":"lookup"
            sources=[table.id,ids.id]
        default:throw Issue("不支持的公式工具")
        }
        edit["sources"]=sources
        var copy=schema.sheet
        // Replace only the trial tile. Keep incoming references from other
        // tiles intact so the normal planner also checks cycles and consumers.
        if let i=copy.tiles.firstIndex(where:{$0.id==target}) {copy.tiles.remove(at:i)}
        try copy.applyLiveEdit(edit)
        try copy.resolveSamples(at:copy.step)
        let plan=try copy.plan()
        guard let t=copy.at(target),let shape=plan.shapes[target] else{throw Issue("试算失败，请检查来源和循环引用")}
        let (_,frame)=try engine.run(copy,plan,lossOnly:true,readout:target)
        guard let values=frame.values[target],values.count==shape.count else{throw Issue("试算没有返回完整的结果")}
        return .result(FormulaSuggestion(rows:shape.r,cols:shape.c,formula:t.expression ?? "",op:t.op,
                                         sources:sources,preview:Array(values.prefix(6))))
    }
}

private extension Term {
    var dividesByZero:Bool {
        switch self {
        case .binary(let op,let a,let b):
            if op == .divide,case .literal(0)=b{return true}
            return a.dividesByZero || b.dividesByZero
        case .sum(let t),.unary(_,let t):return t.dividesByZero
        default:return false
        }
    }
}

// A valid explicitly supplied expression is the user's source of truth.
// Keep spelling and spacing intact, and infer only axes that are referenced.
extension FormulaCLI {
    func explicit(_ text:String,hint:Shape)throws->FormulaSuggestion? {
        guard text.contains("["),let expression=try? ExpressionReader(text).parse() else{return nil}
        var rows:Int?,cols:Int?
        func axis(_ axis:Axis,_ size:Int) {
            switch axis {
            case .row:rows=min(rows ?? size,size)
            case .col:cols=min(cols ?? size,size)
            default:break
            }
        }
        try expression.visit { letter,r,c in
            guard let source=schema.inputs.first(where:{$0.port==letter}) else{throw Issue(letter+" 来源未连接")}
            axis(r,source.shape.r);axis(c,source.shape.c)
        }
        let tool:ObjectMap=["command":"formula","expression":text,"rows":rows ?? hint.r,"cols":cols ?? hint.c]
        guard case .result(let result)=try invoke(tool) else{throw Issue("无法验证指定公式")}
        return result
    }

    // A direct copy is valid only for an explicit copy request (or Auto).
    // Inspect the parsed reference, including equivalent singleton axes.
    func guardAgainstCopy(_ call:ObjectMap,intent:String)throws {
        guard schema.inputs.count==1,let source=schema.inputs.first,
              !FormulaIntent(intent).permitsIdentity(source.port),
              call["command"] as? String=="formula",
              let text=call["expression"] as? String,
              case .ref(let key,let r,let c)=try ExpressionReader(text).parse(),key==source.port else{return}
        if case .row=r,case .col=c {throw Issue("描述未要求复制，请按要求重新计算")}
        guard call["rows"] as? Int==source.shape.r,call["cols"] as? Int==source.shape.c else{return}
        func matches(_ index:Axis,_ row:Bool,_ size:Int)->Bool {
            switch index {
            case .row:return row
            case .col:return !row
            case .index(let n):return size==1 && n==0
            case .reduce:return false
            }
        }
        if matches(r,true,source.shape.r),matches(c,false,source.shape.c){
            throw Issue("模型仅复制了原值，请明确需要的运算")
        }
    }
}
