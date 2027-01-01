import Foundation

// Value-only handoff between the inference reader, projection worker and AppKit.
// A snapshot never owns a view, mutable layout or camera. Keep weight tensors
// virtual, even when their logical size is larger than physical memory.
struct ModelSnapshot {
    let directory:ModelDirectory
    let trace:ModelRun?
    let path:ModelPath
    let analysis:ModelOutputAnalysis?
    let connectedOutputs:Set<Int>
    let navigationBounds:Rect
    let roles,dimensions,captions:[Int:String]
    let sheet:Sheet
    let plan:Plan
    let frame:Frame

    init(_ directory:ModelDirectory,_ trace:ModelRun?) {
        self.directory=directory
        self.trace=trace
        let path=ModelPath.build(directory,trace)
        self.path=path
        analysis=trace.flatMap{ModelOutputAnalysis(run:$0,path:path)}
        connectedOutputs=Set(path.nodes.lazy.flatMap{ $0.sources.map { $0+1 } })
        var members=[Int:[Int]]()
        for (i,n) in path.nodes.enumerated(){
            let key=n.block == -1 ? 0:n.block == -2 ? max(0,directory.blocks-1):n.block
            members[key,default:[]].append(i+1)
        }
        var groups=[TileGroup](),origins=[Int:Pt]()
        // The grid depends only on the directory. Tokens and execution
        // events must not change layer origins or the order of the rows.
        let count=max(min(512,directory.blocks),(members.keys.max() ?? 0)+1)
        let columns=max(1,Int(sqrt(Double(count)*2.5).rounded()))
        let weightRows=path.nodes.lazy.filter{$0.weight != nil}.map(\.row).max() ?? 0
        let spacingX=ModelPath.lanes*760+200,spacingY=(weightRows+13)*235+230
        navigationBounds=Rect(x:-14,y:-44,width:max(1,min(count,columns))*spacingX-135,
                                     height:max(1,(count+columns-1)/columns)*spacingY-135)
        for k in members.keys.sorted(){
            let y=k/columns,x=y%2==0 ? k%columns:columns-1-k%columns
            let title="第 \(k+1) 层"+(trace != nil && k==0 ? " · 输入":"")+(path.probabilities != nil && k==directory.blocks-1 ? " · 输出":"")
            groups.append(TileGroup(id:k+1,name:title,members:members[k]!))
            origins[k]=Pt(x:x*spacingX,y:y*spacingY)
        }
        var tiles=[Tile](),plan=Plan(),frame=Frame()
        var roles=[Int:String](),dimensions=[Int:String](),captions=[Int:String]()
        tiles.reserveCapacity(path.nodes.count)
        for (i,n) in path.nodes.enumerated(){
            let id=i+1,key=n.block == -1 ? 0:n.block == -2 ? max(0,directory.blocks-1):n.block
            let origin=origins[key]!
            let weight=n.weight.map{directory.weights[$0]},event=n.event.flatMap{trace?.events[$0]}
            let inputs=n.sources.map{Optional($0+1)}
            let isInput=i==path.prompt,isOutput=i==path.probabilities
            let tensor=weight ?? event?.out
            let seq=(isInput ? trace?.tokens:isOutput ? trace?.top:nil) ?? []
            let rows=max(1,tensor?.dims.first ?? 1),cols=max(1,(tensor?.parameters ?? seq.count)/rows)
            var t=Tile(id,.formula,n.name,origin.x+CGFloat(n.lane*760),origin.y+CGFloat(n.row*235),inputs,rows,cols)
            if weight != nil{t.op = .weight}else if isInput{t.op = .input}
            t.wires=inputs;t.viewW=668;t.viewH=209
            t.bindings=inputs.indices.map{"输入 \($0+1)"}
            if isInput || isOutput {
                t.rowNames=[isInput ? "词号":"概率"]
                t.columnNames=seq.map{$0.display.isEmpty ? "#\($0.id)":$0.display}
                roles[id]=isInput ? "分词":"Softmax"
                dimensions[id]=isInput ? "\(seq.count) 词元":"前 \(seq.count) 项"
                captions[id]=isInput ? "按模型词表分词":"全词表 \(trace!.vocabulary.formatted()) 项归一化"
            }else{
                roles[id]=weight?.kind ?? event?.op
                dimensions[id]=tensor?.shape
                let tag=event.map{$0.offset==nil ? "未采集数值":$0.op} ?? "权重"
                let axes=(tensor?.dims.count ?? 0)>2 ? "其余维展为列":nil
                captions[id]=[tag,tensor?.name,axes].compactMap{$0}.joined(separator:"   ·   ")
            }
            tiles.append(t);plan.shapes[id]=Shape(rows,cols)
            frame.values[id]=seq.map{isInput ? Float($0.id):Float($0.probability ?? .nan)}
        }
        plan.sequence=tiles
        self.roles=roles
        self.dimensions=dimensions
        self.captions=captions
        sheet=Sheet(title:directory.name,tiles:tiles,groups:groups)
        self.plan=plan
        self.frame=frame
    }
}
