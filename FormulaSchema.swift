import Foundation

// A read-only snapshot of the selected ports at one committed step. Tool calls
// cannot address arbitrary project tables, and never serialize a whole tensor.
struct FormulaSchema {
    let sheet:Sheet, plan:Plan, frame:Frame, inputs:[FormulaSuggestion.Input]
    private typealias Input=FormulaSuggestion.Input

    func canIndex(_ id:Int,limit:Int)->Bool {
        guard limit>0,let input=inputs.first(where:{$0.id==id}),let tile=sheet.at(id),
              plan.shapes[id]==input.shape,input.shape.r==1,
              tile.op == .input || tile.op == .target,
              tile.inputRole==nil || tile.inputRole == .tokens,
              let values=frame.values[id],values.count==input.shape.c,values==tile.data
        else{return false}
        // Includes every eligible column of a sampler, not just today's pair.
        return sheet.validIndices(tile,limit:limit)
    }

    private func axes(_ tile:Tile,_ size:Shape)->[String:[Int]] {
        switch tile.inputRole {
        case .rowWeights:return ["rows":[0,size.r-1]]
        case .columnWeights:return ["cols":[0,size.c-1]]
        case nil:return ["rows":[0,size.r-1],"cols":[0,size.c-1]]
        default:return [:]
        }
    }

    // Bound even JSON-escaped control characters. Truncate on Unicode scalars
    // so a long user label cannot consume the context reserved for other ports.
    private func clip(_ value:String,_ limit:Int)->String {
        var remaining=limit
        for i in value.unicodeScalars.indices {
            let c=value.unicodeScalars[i]
            remaining -= c.value<32 ? 6:(c=="\"" || c=="\\" ? 2:c.utf8.count)
            if remaining<0{return String(value.unicodeScalars[..<i])+"…"}
        }
        return value
    }
    private func window(_ input:Input,row:Int,col:Int,height:Int,width:Int,label:Int)throws->ObjectMap {
        let id=input.id,size=input.shape
        guard let t=sheet.at(id),plan.shapes[id]==size,
              let values=frame.values[id],values.count==size.count else{throw Issue(input.port+" 尚无完整计算结果")}
        guard row>0,row<=size.r,col>0,col<=size.c else{throw Issue(input.port+" 的读取位置越界，行列从 1 开始")}
        let rs=(row-1)..<min(size.r,row-1+height),cs=(col-1)..<min(size.c,col-1+width)
        let sample=rs.map{i in cs.map{j in values[i*size.c+j]}}
        return ["port":input.port,"id":id,"name":clip(t.name,label*2),"op":String(describing:t.op),
                "rows":size.r,"cols":size.c,"from":[row,col],
                "rowNames":rs.map{clip(sheet.row(t,$0),label)},
                "columnNames":cs.map{clip(sheet.column(t,$0),label)},"values":sample]
    }

    private func json(_ object:ObjectMap)throws->String {
        let data=try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes])
        return String(decoding:data,as:UTF8.self)
    }

    func inspect(port:String,row:Int,col:Int)throws->String {
        guard let input=inputs.first(where:{$0.port==port.uppercased()}) else{throw Issue("只能查看已选的来源端口")}
        var result=try window(input,row:row,col:col,height:4,width:4,label:64)
        result["coordinateBase"]=1
        result["step"]=sheet.step
        return try json(result)
    }

    // Match labels across the entire axes, including names outside the sampled
    // rectangle. Do not materialize all cell values for a name lookup.
    func references(_ request:String)throws -> String? {
        guard !request.isEmpty else{return nil}
        var matches=ObjectMap()
        for input in inputs {
            guard let tile=sheet.at(input.id) else{continue}
            var labels=ObjectMap()
            for isRow in [true,false] {
                let limit=isRow ? input.shape.r:input.shape.c
                var hits=ObjectMap()
                for i in 0..<limit {
                    let name=isRow ? sheet.row(tile,i):sheet.column(tile,i)
                    guard name.count>0,name.utf8.count<=96,request.contains(name) else{continue}
                    hits[String(i+1)]=name
                    if hits.count==4 {break}
                }
                if !hits.isEmpty {labels[isRow ? "row":"column"]=hits}
            }
            if !labels.isEmpty {matches[input.port]=labels}
        }
        return matches.isEmpty ? nil:try json(matches)
    }

    func describe()throws->String {
        guard (1...8).contains(inputs.count),Set(inputs.map(\.port)).count==inputs.count,
              inputs.allSatisfy({ExpressionReader.letters.contains($0.port)}) else{throw Issue("请选择有效的来源端口")}
        // Keep all selected ports, even under unusually long names and formulas.
        for (height,width,label) in [(2,4,48),(2,2,24),(1,2,12)] {
            var ports=[ObjectMap]()
            for input in inputs {
                var source=try window(input,row:1,col:1,height:height,width:width,label:label)
                guard let t=sheet.at(input.id) else{throw Issue(input.port+" 来源不存在")}
                source["trainable"]=t.op == .weight
                source["inputRole"]=t.inputRole?.rawValue
                source["lookupAxes"]=axes(t,input.shape)
                if t.op == .formula {
                    source["formula"]=clip(t.expression ?? "A[i,j]",label*4)
                    if let overrides=t.overrides {source["overrides"]=overrides.count}
                }
                if let sampler=t.sampler {
                    var rule=["every":sampler.every]
                    if let position=sheet.samplePosition(t){
                        rule["sourceColumn"]=position.column+1
                        rule["eligible"]=position.count
                    }
                    source["sampling"]=rule
                }
                let valid=canIndex(t.id,limit:4096)
                source["canIndex"]=valid
                if valid,let low=t.data.min(),let high=t.data.max(){
                    source["indexRange"]=[Int(low),Int(high)]
                    // Axis permissions and ranges come from the actual source
                    // graph. Do not infer lookup direction from table names.
                    for axis in ["rows","cols"] {
                        source[axis=="rows" ? "legalRows":"legalCols"]=inputs.compactMap{other -> String? in
                            guard other.port != input.port,let table=sheet.at(other.id),
                                  let maxID=axes(table,other.shape)[axis]?.last,
                                  canIndex(t.id,limit:maxID+1) else{return nil}
                            return other.port
                        }
                    }
                }
                ports.append(source)
            }
            let result=try json(["step":sheet.step,"dtype":"Float32","storage":"row-major","coordinateBase":1,"lookupBase":0,
                                 "lookupRows":"weights.cols x indices.cols","lookup":"weights.rows x indices.cols",
                                 "ports":ports])
            if result.utf8.count<6000{return result}
        }
        throw Issue("来源表格的说明超出本地模型上下文")
    }
}
