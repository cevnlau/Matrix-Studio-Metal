import Foundation

// Persist only the identity of the four interfaces. Recheck the graph when it
// changes: a saved table id is never proof that a masking path is still safe.
struct MaskBatchSpec: Codable, Equatable {
    let segment:Int
    let position:Int
    let gate:Int
    let masked:Int

    private struct Path {
        let spec:MaskBatchSpec
        let selector:Tile
        let words:Tile
        let output:Tile
        let eligible:Tile
        let labels:Tile
        let target:Tile
        let loss:Tile
        let neighbors:[Tile]
        let lookups:Set<Int>
        let block:Tile
        let compressed:Int
    }

    // Discover by ports, not names or magic ids. Only the zero-based segmented
    // lookup with one-hot selection and a per-position keep gate is supported.
    private static func path(_ sheet:Sheet,output:Tile)->Path? {
        func source(_ t:Tile,_ slot:Int)->Tile? {
            guard t.wires.indices.contains(slot),let id=t.wires[slot] else{return nil}
            return sheet.at(id)
        }
        let equal="relu(1-relu(A[i,1]-B[1,1])-relu(B[1,1]-A[i,1]))"
        guard output.op == .formula,output.bindings == ["A","B","C"],
              let lookup=source(output,0),lookup.op == .lookupRows,
              let weights=source(lookup,0),weights.op == .weight,
              let words=source(lookup,1),words.op == .input,words.rows==1,words.sampler==nil,
              let selector=source(output,1),selector.op == .formula,selector.cols==1,
              selector.expression==equal,selector.overrides?.isEmpty != false,
              let gate=source(output,2),gate.op == .formula,gate.cols==1,
              gate.expression=="1-"+equal,gate.overrides?.isEmpty != false,
              selector.bindings == ["A","B"],gate.bindings == ["A","B"],
              let axis=source(gate,0),axis.op == .input,axis.cols==1,axis.sampler==nil,
              source(selector,0)?.id==axis.id,
              let segment=source(selector,1),let position=source(gate,1),
              segment.op == .input,position.op == .input,segment.id != position.id,
              let eligible=source(segment,1),
              let loss=sheet.tiles.first(where:{$0.op == .ce}),
              let target=source(loss,1),target.op == .target,let labels=source(target,0)
        else{return nil}
        let width=output.cols,count=selector.rows
        guard (1...4096).contains(width),(1...width).contains(count),
              output.rows==weights.cols,gate.rows==width,axis.data.count==width,
              axis.data.indices.allSatisfy({axis.data[$0]==Float($0)}),
              words.data.count==width*count,eligible.data.count==words.data.count,
              eligible.data.contains(1),eligible.data.allSatisfy({$0==0 || $0==1})
        else{return nil}
        let samples=sheet.tiles.filter{$0.sampler != nil}
        let ids=Set(samples.map(\.id))
        guard ids.count==6,ids.isSuperset(of:[segment.id,position.id,target.id]),
              samples.allSatisfy({ t in
                  t.sampler?.every==1 && t.rows==1 && t.cols==1 && t.wires.count==2 &&
                  t.wires[1]==eligible.id && source(t,0)?.data.count==eligible.data.count
              }) else{return nil}
        var neighbors=[Tile](),indices=Set<Int>(),lookups=Set<Int>()
        var block:Tile?,compressed:Int?
        for t in sheet.tiles where t.op == .lookup {
            guard let index=source(t,1),ids.contains(index.id) else{continue}
            guard let from=source(t,0),index.op == .input,let row=source(index,0),
                  indices.insert(index.id).inserted else{return nil}
            lookups.insert(t.id)
            if from.id==output.id {neighbors.append(row)}
            else {block=row;compressed=from.id}
        }
        guard neighbors.count==2,let block,let compressed,
              indices==ids.subtracting([segment.id,position.id,target.id]) else{return nil}
        let spec=Self(segment:segment.id,position:position.id,gate:gate.id,masked:output.id)
        return Path(spec:spec,selector:selector,words:words,output:output,eligible:eligible,
                    labels:labels,target:target,
                    loss:loss,neighbors:neighbors,lookups:lookups,block:block,compressed:compressed)
    }

    static func detect(_ sheet:Sheet)->MaskBatchSpec? {
        for t in sheet.tiles where t.op == .formula && t.wires.count==3 {
            if let path=path(sheet,output:t) {return path.spec}
        }
        return nil
    }

    private func checkedPath(_ sheet:Sheet)throws->Path {
        guard let output=sheet.at(masked),let p=Self.path(sheet,output:output),p.spec==self else{
            throw Issue("同段多空需要同步取样的段号、位置、原字和经过遮盖的邻字路径")
        }
        return p
    }

    // Training advances this cursor often. Inspect only the three immutable
    // rows defining the schedule here. Full graph checks live in shared().
    private struct Schedule {
        let width:Int,count:Int
        let eligible:[Float],segments:[Float],positions:[Float]
        func coordinate(_ column:Int)throws->(Int,Int) {
            guard let s=Int(exactly:segments[column]),(0..<count).contains(s),
                  let j=Int(exactly:positions[column]),(0..<width).contains(j)
            else{throw Issue("同段多空的第 \(column+1) 列段号或位置越界")}
            return (s,j)
        }
    }

    private func schedule(_ sheet:Sheet)throws->Schedule {
        guard let s=sheet.at(segment),let j=sheet.at(position),
              s.wires.count==2,j.wires.count==2,s.wires[1]==j.wires[1],
              let a=s.wires[0],let b=j.wires[0],let id=s.wires[1],
              let segments=sheet.at(a)?.data,let positions=sheet.at(b)?.data,
              let eligible=sheet.at(id)?.data,!eligible.isEmpty,
              segments.count==eligible.count,positions.count==eligible.count,
              let width=sheet.at(masked)?.cols,width>0,eligible.count%width==0
        else{throw Issue("同段多空的段号、位置或掩码行无效")}
        return Schedule(width:width,count:eligible.count/width,eligible:eligible,
                        segments:segments,positions:positions)
    }

    // The cursor addresses StepSample's filtered sequence, not physical columns.
    // Give the first remainder bands one extra position. Preserve physical gaps
    // so disabling a padded position cannot shift the rest of a segment.
    func groups(_ sheet:Sheet,size:Int)throws->[[Int]] {
        let p=try schedule(sheet),width=p.width
        guard size>0 else{throw Issue("每段空位数需要大于零")}
        let bands=min(width,size),stride=width/bands,remainder=width%bands
        var samples=Array(repeating:-1,count:p.eligible.count),ordinal=0
        for column in p.eligible.indices where p.eligible[column] != 0 {
            guard p.eligible[column]==1 else{throw Issue("取样掩码仅支持 0 和 1")}
            let (s,j)=try p.coordinate(column)
            let address=s*width+j
            guard samples[address]<0 else{throw Issue("同段多空的段号和位置重复")}
            samples[address]=ordinal
            ordinal+=1
        }
        guard ordinal>0 else{throw Issue("没有可用的遮盖位置")}
        var result=[[Int]]()
        let steps=stride+(remainder>0 ? 1:0)
        result.reserveCapacity(p.count*steps)
        for s in 0..<p.count {
            for offset in 0..<steps {
                var row=[Int]()
                row.reserveCapacity(bands)
                for band in 0..<bands where offset<stride || band<remainder {
                    let start=band*stride+min(band,remainder)
                    let index=samples[s*width+start+offset]
                    if index>=0 {row.append(index)}
                }
                if !row.isEmpty {result.append(row)}
            }
        }
        return result
    }

    // Ordinal is a filtered sample id, including when inspecting another lane.
    // The exclusive end of its segment also bounds the shared keep gate.
    func validLength(_ sheet:Sheet,ordinal:Int)throws->Int {
        let p=try schedule(sheet)
        var ends=Array(repeating:0,count:p.count),selected:Int?,n=0
        for column in p.eligible.indices where p.eligible[column]==1 {
            let (s,j)=try p.coordinate(column)
            if n==ordinal {selected=s}
            ends[s]=max(ends[s],j+1)
            n+=1
        }
        guard let selected else{throw Issue("同段多空的样本序号越界")}
        return ends[selected]
    }

    // Validate the compiled expression of every cell, including overrides.
    // A correct keep gate alone cannot prevent an override from reading a
    // different word, ignoring the gate, or combining unselected segments.
    private func checkCells(_ p:Path,_ code:Program)throws {
        let width=p.output.cols,count=p.selector.rows
        guard code.starts.count==width*p.output.rows+1,
              code.inputs==p.output.wires.compactMap({$0}) else{throw Issue("遮盖表结构已变化")}
        for cell in 0..<(width*p.output.rows) {
            let row=cell/width,col=cell%width,range=code.range(cell)
            var cursor=range.lowerBound
            func expect(_ op:MathOp,_ a:Int,_ b:Int)throws {
                guard cursor<range.upperBound,
                      code.ops[cursor]==Program.Word(op.rawValue,UInt32(a),UInt32(b),0) else{
                    throw Issue("第 \(row+1) 行第 \(col+1) 列未按段和位置遮盖原字")
                }
                cursor+=1
            }
            for s in 0..<count {
                let last=cursor-1
                try expect(.source,0,row*p.words.cols+s*width+col)
                try expect(.source,1,s)
                try expect(.times,cursor-2,cursor-1)
                if s>0 {try expect(.plus,last,cursor-1)}
            }
            try expect(.source,2,col)
            try expect(.times,cursor-2,cursor-1)
            guard cursor==range.upperBound else{throw Issue("遮盖后的单格公式含额外运算")}
        }
    }

    func shared(_ sheet:Sheet,_ plan:Plan)throws->Set<Int> {
        let p=try checkedPath(sheet)
        guard plan.loss==p.loss.id,plan.active.contains(masked),plan.active.contains(gate),
              p.lookups.isSubset(of:plan.active),let code=plan.programs[masked],
              let blocks=plan.shapes[p.compressed]?.c,blocks>0,p.output.cols%blocks==0
        else{throw Issue("同段多空需要完整的遮盖、区间读出、邻字和交叉熵路径")}
        try checkCells(p,code)
        let rows=try schedule(sheet),width=p.output.cols
        var forward=true,reverse=true
        for column in p.eligible.data.indices where p.eligible.data[column]==1 {
            let (s,j)=try rows.coordinate(column)
            guard p.words.data[s*width+j]==p.labels.data[column] else{
                throw Issue("第 \(column+1) 列目标与遮盖位置的原字不一致")
            }
            guard p.block.data[column]==Float(j/(width/blocks)) else{
                throw Issue("第 \(column+1) 列读出区间与遮盖位置不符")
            }
            let a=p.neighbors[0].data[column],b=p.neighbors[1].data[column]
            let left=Float(max(j-1,0)),right=Float(min(j+1,width-1))
            forward = forward && a==left && b==right
            reverse = reverse && a==right && b==left
            guard forward || reverse else{throw Issue("第 \(column+1) 列邻字索引越界或跨段")}
        }
        var shared=Set<Int>(),trained=Set<Int>(),downstream=Set<Int>()
        var exposed:Set<Int>=[p.words.id,p.labels.id,p.target.id]
        for t in plan.sequence {
            let sources=t.wires.compactMap{$0}
            if t.op == .weight || sources.contains(where:trained.contains) {trained.insert(t.id)}
            if t.id==masked || sources.contains(where:downstream.contains) {downstream.insert(t.id)}
            if t.id != masked && sources.contains(where:exposed.contains) {exposed.insert(t.id)}
            if t.id==gate {
                guard !trained.contains(gate) else{throw Issue("遮盖门不能依赖可训练权重")}
                // Metal evaluates one gate per position, then broadcasts the
                // product. The shared suffix starts at that reduced gate.
                shared.insert(t.id)
            } else if t.sampler != nil {
                if t.id==segment {shared.insert(t.id)}
            } else if sources.allSatisfy(shared.contains) {shared.insert(t.id)}
        }
        guard let scores=p.loss.wires.first ?? nil,!exposed.contains(scores),
              downstream.contains(p.compressed),downstream.contains(scores),
              shared.contains(masked),shared.contains(p.compressed),!shared.contains(scores)
        else{throw Issue("原文和邻字须经过统一遮盖，原字目标只能用于计算损失")}
        return shared
    }
}
