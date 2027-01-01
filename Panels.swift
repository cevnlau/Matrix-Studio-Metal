import AppKit

func editor(_ value:String)->(NSScrollView,NSTextView) {
    let v=NSTextView(frame:Rect(x:0,y:0,width:456,height:112))
    v.isRichText=false;v.isAutomaticQuoteSubstitutionEnabled=false;v.isAutomaticDashSubstitutionEnabled=false
    v.font=mono(12);v.backgroundColor=color(0x171717);v.textColor=white
    v.isVerticallyResizable=true;v.autoresizingMask = [.width];v.textContainerInset=NSSize(width:7,height:6)
    v.string=value
    let sc=NSScrollView(frame:v.frame);sc.hasVerticalScroller=true;sc.documentView=v;sc.borderType = .lineBorder
    return (sc,v)
}
private func dialog(_ title:String,_ hint:String,_ view:NSView,_ focus:NSView,_ ok:String="确定")->Bool{
    let a=NSAlert();a.messageText=title;a.informativeText=hint;a.accessoryView=view
    a.addButton(withTitle:ok);a.addButton(withTitle:"取消");a.window.initialFirstResponder=focus
    if NSWindow.isVerification {a.window.prepareVerificationModal()}
    return a.runModal() == .alertFirstButtonReturn
}
class Form:NSView {override var isFlipped:Bool{true}}
extension Studio {
    func askNumber(_ title:String,hint:String,value:Int,zero:Bool=false)->Int?{
        let v=field(String(value));v.frame=Rect(x:0,y:0,width:325,height:28)
        guard dialog(title,hint,v,v) else{return nil}
        guard let n=Int(v.stringValue),n>=(zero ? 0:1),n<=4096 else{tell("维数需为整数，最大 4096");return nil}
        return n
    }
    func textDemo(){
        let box=Form(frame:Rect(x:0,y:0,width:456,height:162))
        let (sc,v)=editor("它是新一代应用。它是新一代应用。")
        let width=field("8")
        box.put(sc,0,0,456,112);box.put(label("词向量维度"),0,127,94,24);box.put(width,102,125,110,28)
        guard dialog("用自己的文本训练","输入 2 至 256 个字符。每个位置预测下一字，词表按文本生成。",box,v,"生成工程") else{return}
        guard (2...256).contains(v.string.count),let w=Int(width.stringValue),(1...128).contains(w) else{tell("文本需 2 至 256 个字符，维度需 1 至 128");return}
        do{try createProject(Sheet.language(v.string,width:w))}catch is CancellationError{return}catch{tell(error.localizedDescription)}
    }
    func sources(_ cell:Cell,limit:Int=16384)->[Cell]{
        guard let t=sheet.at(cell.id),let shape=plan.shapes[cell.id] else{return []}
        if let feed {
            guard let rule=feed.rule(cell.id) else{return []}
            return Array((0..<min(rule.lines,limit)).lazy.flatMap{rule.operands(cell,$0)}.prefix(limit))
        }
        if t.op.root{return Array(discreteParents(t,cell.i).prefix(limit))}
        if let program=plan.programs[cell.id]{return Array(program.references(cell.i).prefix(limit))}
        let ids=t.wires.compactMap{$0},a=ids[0],d=plan.shapes[a]!,i=cell.i,r=i/shape.c,c=i%shape.c
        if t.op.tensor {return TensorPath(t,d,shape,i).direct(limit)}
        switch t.op{
        case .selectMask:
            let branch=frame.values[a]![i]==1 ? 1:2
            return [Cell(a,i),Cell(ids[branch],i)]
        case .mat:return (0..<min(limit/2,d.c)).flatMap{j in [Cell(a,r*d.c+j),Cell(ids[1],j*shape.c+c)]}
        case .transpose:return [Cell(a,c*d.c+r)]
        case .lookupRows:return [Cell(ids[1],c),Cell(a,Int(frame.values[ids[1]]![c])*d.c+r)]
        case .meanLoss:return (0..<min(limit,d.count)).map{Cell(a,$0)}
        case .lookup:return [Cell(ids[1],c),Cell(a,r*d.c+Int(frame.values[ids[1]]![c]))]
        case .causal,.softmax,.rms:return (0..<min(limit,t.op == .causal ? c+1:d.r)).map{Cell(a,$0*d.c+c)}
        case .mse:return (0..<min(limit/2,d.count)).flatMap{j in [Cell(a,j),Cell(ids[1],j)]}
        case .ce,.nll:
            var items=[Cell]()
            for j in 0..<d.c{
                items.append(Cell(ids[1],j))
                if t.op == .nll{items.append(Cell(a,Int(frame.values[ids[1]]![j])*d.c+j));if items.count>=limit{break};continue}
                for k in 0..<d.r{items.append(Cell(a,k*d.c+j));if items.count>=limit{return items}}
            }
            return items
        default:return ids.map{Cell($0,i)}
        }
    }
    func select(_ cell:Cell){
        guard let d=plan.shapes[cell.id] else{return}
        clearSelection();focus=cell.id;selected=cell;note=""
        refreshLinks(cell,d)
        refresh()
    }
    func refreshLinks(_ cell:Cell,_ d:Shape){
        highlightedIndices.removeAll()
        parents=Set(sources(cell));children=[]
        let r=cell.i/d.c,c=cell.i%d.c
        for t in plan.sequence where t.wires.contains(cell.id){
            if let feed {
                if let rule=feed.rule(t.id){children.formUnion(rule.uses(cell,in:t.id,limit:16384))}
                continue
            }
            let dst=plan.shapes[t.id]!
            func mark(_ i:Int){children.insert(Cell(t.id,i))}
            for (side,v) in t.wires.enumerated() where v==cell.id {
                if t.sampler != nil {
                    if sheet.samplePosition(t)?.column==cell.i {
                        if side==t.cols{for j in 0..<t.cols{mark(j)}}else{mark(side)}
                    }
                    continue
                }
                if let role=t.inputRole {
                    switch role {
                    case .tokens:
                        for j in t.data.indices where side==0 || Int(t.data[j])==cell.i {mark(j)}
                    case .rowWeights:for j in 0..<dst.c {mark(cell.i*dst.c+j)}
                    case .columnWeights:for j in 0..<dst.r {mark(j*dst.c+cell.i)}
                    default:break
                    }
                    continue
                }
                if t.op.tensor {
                    TensorPath.uses(t,source:cell.i,side:side,shape:d,first:plan.shapes[t.wires[0]!]!,dst:dst,mark)
                    continue
                }
                switch t.op{
                case .selectMask:
                    if side==0 || (frame.values[t.wires[0]!]![cell.i]==1 ? 1:2)==side{mark(cell.i)}
                case .formula:
                    if let program=plan.programs[t.id]{
                        for j in 0..<dst.count where program.ops[program.range(j)].contains(where:{$0.x==1 && program.source($0)==cell}){mark(j)}
                    }
                case .mat:
                    if side==0 {for j in 0..<dst.c{mark(r*dst.c+j)}}else{for j in 0..<dst.r{mark(j*dst.c+c)}}
                case .lookupRows:
                    if side==1{for j in 0..<dst.r{mark(j*dst.c+c)}}
                    else{for (j,id) in frame.values[t.wires[1]!]!.enumerated() where Int(id)==r {mark(c*dst.c+j)}}
                case .lookup:
                    if side==1{for j in 0..<dst.r{mark(j*dst.c+c)}}
                    else{for (j,id) in frame.values[t.wires[1]!]!.enumerated() where Int(id)==c {mark(r*dst.c+j)}}
                case .transpose:mark(c*dst.c+r)
                case .mse,.ce,.meanLoss:mark(0)
                case .nll:if side==1 || r==Int(frame.values[t.wires[1]!]![c]){mark(0)}
                case .softmax,.causal,.rms:
                    if t.op != .causal || r<=c {for j in 0..<(t.op == .causal ? c+1:d.r) {mark(j*dst.c+c)}}
                default:mark(cell.i)
                }
            }
        }
        // Build once per selection. Scrolling only changes the projection.
        highlightedIndices[cell.id]=[cell.i]
        for k in parents {highlightedIndices[k.id,default:[]].append(k.i)}
        for k in children {highlightedIndices[k.id,default:[]].append(k.i)}
    }
    func address(_ k:Cell)->String{
        let c=plan.shapes[k.id]!.c
        return sheet.at(k.id)!.name+" · \(k.i/c+1) 行 \(k.i%c+1) 列"
    }
}
