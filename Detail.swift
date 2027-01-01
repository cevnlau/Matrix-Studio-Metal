import AppKit

private func contact(_ s:Studio,_ k:Cell)->String{
    let t=s.sheet.at(k.id)!,n=s.plan.shapes[k.id]!.c
    return t.name+" · "+s.row(t,k.i/n)+" · "+s.column(t,k.i%n)
}
// Token IDs index from zero. Table coordinates and component numbers index
// from one, regardless of the vocabulary direction or custom axis titles.
struct LookupAddress {
    let source:Cell
    let row:Int,column:Int
    let tokenLine:String,componentLine:String
    init?(_ model:Computation) {
        guard model.t.op.embedding,let key=model.line(0).b?.ref else{return nil}
        source=key
        row=key.i/model.a.c+1;column=key.i%model.a.c+1
        let across=model.t.op == .lookupRows
        tokenLine="词号 \(model.target(model.c))  →  "+(across ? "第 \(row) 行":"第 \(column) 列")
        componentLine="分量 \(model.r+1)  →  "+(across ? "第 \(column) 列":"第 \(row) 行")
    }
}
private func mini(_ s:Studio,_ key:Cell,_ rect:Rect,_ focus:Bool=false,lookup:LookupAddress?=nil,expandedPrecision:Bool=false){
    let t=s.sheet.at(key.id)!,n=s.plan.shapes[key.id]!.c
    let hot=s.canvas.hoveredSource==key
    let w=floor((rect.width-6)/2),h=(rect.height-26)/2
    let v=s.reading(key),tag=s.plan.ids.contains(key.id)
    let value=tag ? String(Int(v))+(s.sheet.words.indices.contains(Int(v)) ? " · "+s.sheet.words[Int(v)]:""):(expandedPrecision ? precise(Double(v)):num(v))
    let kind=tag ? "索引":t.op == .weight ? "权重":t.op == .target ? "目标":t.op.loss ? "损失":"分量"
    var texts=[kind,s.column(t,key.i%n),s.row(t,key.i/n),s.feed?.display(key) ?? value]
    let mapped=lookup?.source==key
    if let address=lookup, mapped {
        texts[1]="第 \(address.column) 列"
        texts[2]="第 \(address.row) 行"
    }
    let (fill,ink)=(s.feed as? ModelGraph)?.measurementPaint(key) ?? paint(s.showChange ? s.changes[key.id]?[key.i]:nil,peak:s.peaks[key.id] ?? 0,grad:s.frame.gradient(key.id,key.i),heat:s.heat)
    roundBox(rect,7,hot ? Chrome.pausedAction:Chrome.background,hot ? Chrome.focus:mapped ? Chrome.focus:nil,hot ? 2:1)
    let title=Rect(x:rect.minX+2,y:rect.minY+1,width:rect.width-4,height:20)
    roundBox(title,5,hot ? Chrome.action:color(0x303030))
    txt(t.name,title.insetBy(dx:7,dy:0),ui(11,.semibold),hot ? .white:white)
    if hot {roundBox(Rect(x:title.maxX-12,y:title.midY-3,width:6,height:6),3,.white)}
    for i in 0..<4{
        let slot=Rect(x:rect.minX+2+CGFloat(i%2)*(w+2),y:rect.minY+22+CGFloat(i/2)*(h+2),width:w,height:h)
        roundBox(slot,4,i==3 ? fill:i==0 && focus ? Chrome.pausedAction:color(0x3b3b3b))
        if i==3 && (hot || focus || t.op == .weight){roundBox(slot.insetBy(dx:0.6,dy:0.6),3,.clear,hot || focus ? .white:Chrome.keyline,hot ? 2:1.2)}
        let tint=i==3 ? ink:focus && i==0 ? white:mapped ? Chrome.link:muted
        txt(texts[i],slot.insetBy(dx:2,dy:0),i==3 || i==0 ? mono(11,true):ui(11,.semibold),tint,.center)
    }
}

final class EquationList:Overlay {
    unowned let s:Studio
    let model:Computation
    let lookup:LookupAddress?
    var variable:Cell?
    weak var owner:Detail?
    let strideY=80.0
    let addition:AdditionStrip?
    var rowCount:Int {addition?.rows ?? model.count}
    var rowHeight:Double {Double(rowCount)*strideY-7}
    init(_ s:Studio,_ model:Computation,width:CGFloat){
        addition=AdditionStrip(model,studio:s,width:width)
        self.s=s;self.model=model;lookup=LookupAddress(model);super.init(frame:.zero)
    }
    required init?(coder:NSCoder){fatalError()}
    func cards(_ n:Int)->[(Rect,Operand)]{
        if let addition{return sourceBoxes(addition,n)}
        let item=model.line(n),width=floor((bounds.width-150)/2),y=Double(n)*strideY+2
        let a=Rect(x:2,y:y,width:width,height:69)
        if let b=item.b{return [(a,item.a),(a.offsetBy(dx:width+21,dy:0),b)]}
        return [(a,item.a)]
    }
    func interval(_ rect:Rect)->Range<Int>{
        let start=max(0,min(rowCount,Int(rect.minY/strideY)))
        return start..<max(start,min(rowCount,Int(rect.maxY/strideY)+1))
    }
    override func resetCursorRects(){
        super.resetCursorRects()
        for n in interval(visibleRect){for (rect,operand) in cards(n) where operand.ref != nil{addCursorRect(rect,cursor:.pointingHand)}}
    }
    override func mouseDown(with e:NSEvent){
        let p=convert(e.locationInWindow,from:nil),n=Int(p.y/strideY)
        guard n>=0 && n<rowCount else{return}
        for (rect,operand) in cards(n) where rect.contains(p){
            guard let ref=operand.ref else{continue}
            if e.modifierFlags.contains(.option){owner?.choose(ref)}
            else{owner?.jump(ref)}
        }
    }
    override func draw(_ dirty:Rect){
        for n in interval(dirty){
            if let addition {drawAddition(addition,n);continue}
            let pair=cards(n),l=model.line(n),left=pair.first!.0
            for (box,op) in pair{
                if let k=op.ref{mini(s,k,box,variable==k,lookup:lookup,expandedPrecision:model.code != nil)}
                else if model.code != nil{
                    if let label=op.caption{
                        txt(label,Rect(x:box.minX,y:box.midY-23,width:box.width,height:18),ui(11,.medium),muted,.center)
                    }
                    txt(op.text,box.offsetBy(dx:0,dy:op.caption==nil ? 0:8),mono(12),white,.center)
                }else{roundBox(box.insetBy(dx:2,dy:2),4,color(0x343434));txt(op.text,box,mono(12),white,.center)}
            }
            let columns=pair.count==2
            let y=left.midY-12
            let opBox=Rect(x:left.maxX,y:y,width:columns ? 21:left.width+21,height:24)
            txt(l.sign,opBox,columns ? ui(15,.semibold):mono(12),white,.center)
            let end=left.maxX+21+left.width
            txt("=",Rect(x:end+1,y:y,width:22,height:24),ui(13,.semibold),muted,.center)
            let isCE=model.t.op == .nll || (model.t.op == .ce && columns)
            if isCE || model.t.op == .mse {
                let operation=isCE ? "−ln P":"(A − B)²"
                txt(operation,Rect(x:end+21,y:y-12,width:99,height:18),mono(10),muted,.center)
            }
            var two=isCE || model.t.op == .mse
            if let code=model.code,n+1<model.count,let name=MathOp(rawValue:code.ops[model.codeLines[n]].x)?.detailLabel {
                txt(name,Rect(x:end+19,y:y-12,width:100,height:18),ui(11,.medium),muted,.center)
                two=true
            }
            metricText(l.result.isFinite ? precise(l.result):"—",Rect(x:end+19,y:y+(two ? 7:0),width:100,height:24),mono(12),white,.center)
            if n+1<model.count && [.mat,.rms,.mse,.meanLoss,.nll,.softmax,.causal].contains(model.t.op){
                txt("+",Rect(x:end+50,y:y+40,width:38,height:24),ui(16,.bold),Chrome.focus,.center)
            }
        }
    }
}
final class Detail:Overlay,NSPopoverDelegate {
    private var hoverArea:NSTrackingArea?
    private var stillTracking=false
    private var singleRect:Rect {Rect(x:20,y:stepLine==nil ? 95:121,width:bounds.width-40,height:69)}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let old=hoverArea{removeTrackingArea(old)}
        let area=NSTrackingArea(rect:.zero,options:[.activeAlways,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area);hoverArea=area
    }
    func setHover(_ k:Cell?){
        guard s.canvas.hoveredSource != k else{return}
        s.canvas.hoveredSource=k
        needsDisplay=true;list?.needsDisplay=true
    }
    func hoverAt(_ p:Pt){
        guard let list else{setHover(singleRect.contains(p) ? inspected:nil);return}
        if resultRect.contains(p) {setHover(model.cell);return}
        let point=list.convert(p,from:self)
        if list.visibleRect.contains(point),point.y>=0 {
            let row=Int(point.y/list.strideY)
            if row<list.rowCount,let pair=list.cards(row).first(where:{$0.0.contains(point)}) {
                setHover(pair.1.ref);return
            }
        }
        setHover(nil)
    }
    override func mouseMoved(with event:NSEvent){hoverAt(convert(event.locationInWindow,from:nil))}
    override func mouseEntered(with event:NSEvent){stillTracking=true;mouseMoved(with:event)}
    override func mouseExited(with event:NSEvent){stillTracking=false;setHover(nil)}
    @objc private func contentMoved(_ note:Notification){
        guard stillTracking,let window else{return}
        hoverAt(convert(window.mouseLocationOutsideOfEventStream,from:nil))
    }
    func clearHover(){stillTracking=false;setHover(nil)}
    func popoverWillClose(_ note:Notification) {clearHover();panel?.anchorClosed()}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{
        if let event,dragRegion.contains(convert(event.locationInWindow,from:nil)){return true}
        return super.acceptsFirstMouse(for:event)
    }
    var dragRegion:Rect {Rect(x:4,y:4,width:bounds.width-titleReserve+18,height:39)}
    override func resetCursorRects(){
        super.resetCursorRects()
        addCursorRect(dragRegion,cursor:.openHand)
    }

    unowned let s:Studio
    weak var panel:DetailPresentation?
    let inspected:Cell
    let outputs:[Cell]
    var which=0
    let sc=NSScrollView()
    var model:Computation!
    var list:EquationList!
    var graph:Curve?
    private var variableControl:NSView?
    var chooseButton:Tool? {variableControl as? Tool}
    var resultRect=Rect.zero
    var stepLine:String?
    private var barY=0.0
    private let titleReserve:CGFloat
    private let hasModelPath:Bool
    private let fields:[String]
    private let fieldWidths:[CGFloat]
    private static func fieldFont(_ index:Int)->NSFont{index==0 ? ui(12,.medium):mono(12)}
    private static func measure(_ string:String,_ font:NSFont)->CGFloat{
        ceil((string as NSString).size(withAttributes:[.font:font]).width)+1
    }
    init(_ studio:Studio,_ k:Cell){
        s=studio;inspected=k
        let tile=studio.sheet.at(k.id)!,root=tile.op.root
        let d=studio.plan.shapes[k.id]!
        let grad=(studio.frame.gradient(k.id,k.i)).map{num($0)} ?? "—"
        let change=(studio.changes[k.id]?[k.i]).map{($0>0 ? "+":"")+num($0)} ?? "—"
        let value=studio.reading(k)
        let numeric=tile.op == .formula ? precise(Double(value)):num(value)
        let valueText=studio.plan.ids.contains(k.id) ? "词号  "+String(Int(value)):"值  "+numeric
        let address="\(k.i/d.c+1) 行  \(k.i%d.c+1) 列"
        if let feed=studio.feed{
            let downstream=studio.plan.sequence.filter{$0.wires.contains(k.id)}.count
            let upstream=Set(tile.wires.compactMap{$0}).count
            hasModelPath=upstream>0 || downstream>0
            fields=[address,"值  "+feed.display(k)]
                + (upstream>0 ? ["来源  \(upstream) 张"]:[])
                + (downstream>0 ? ["去向  \(downstream) 张"]:[])
        }else{
            hasModelPath=false
            fields=[address,valueText,"梯度  "+grad,"变化  "+change]
        }
        fieldWidths=fields.enumerated().map{max(studio.feed != nil && $0.offset==1 ? 130:0,metricWidth($0.element,Self.fieldFont($0.offset)))}
        if let feed=studio.feed {
            outputs=root ? studio.children.sorted{($0.id,$0.i)<($1.id,$1.i)}:(feed.rule(k.id)==nil ? []:[k])
            let summary=feed.caption(k.id)
            stepLine=(feed as? ModelGraph)?.outputDetail(k) ?? (summary+(hasModelPath && outputs.isEmpty && !root ? "   ·   仅表级关系":""))
        }else{outputs=root ? studio.children.filter{studio.sheet.at($0.id)?.op.root==false}.sorted{($0.id,$0.i)<($1.id,$1.i)}:[k]}
        let screen=studio.window.screen?.visibleFrame ?? studio.window.frame
        let first=outputs.first.map{Computation(studio,$0)}
        let n=first?.count ?? 0
        titleReserve=studio.feed != nil ? (hasModelPath ? 196:72):outputs.isEmpty ? 256:(root ? 394:351)
        if let lr=studio.updateRate,studio.sheet.at(k.id)?.op == .weight,let old=studio.prior?.values[k.id]?[k.i],let g=studio.prior?.grads[k.id]?[k.i] {
            stepLine="W′  =  "+num(old)+"  −  "+num(lr)+" × ("+num(g)+")  =  "+num(studio.frame.values[k.id]![k.i])
        }
        let header=Self.measure(tile.name,ui(16,.semibold))+titleReserve
        let metrics=fieldWidths.reduce(0,+)+40+3*14
        let update=stepLine.map{Self.measure($0,mono(12))+40} ?? 0
        let cellText=max(Self.measure(studio.row(tile,k.i/d.c),ui(11,.semibold)),Self.measure(studio.column(tile,k.i%d.c),ui(11,.semibold)))
        let single=max(308,2*cellText+60)
        let wide=outputs.count>1 || first?.t.op == .formula || (n>0 && first?.line(0).b != nil)
        let natural=max(header,metrics,update,outputs.isEmpty ? single:(wide ? 712:618))
        let width=min(screen.width-48,max(510,studio.window.frame.width-66),712,ceil(natural/2)*2)
        let noGraph=outputs.count==1 && first.map{$0.code?.references($0.cell.i).isEmpty==true}==true
        let rows=first.flatMap{AdditionStrip($0,studio:studio,width:width-42)?.rows} ?? n
        let wanted=(outputs.isEmpty ? 184.0:Double(min(rows,5))*80+(noGraph ? 234:448))+(stepLine==nil ? 0:26)
        let height=min(wanted,screen.height-78,max(468,studio.window.frame.height-45))
        super.init(frame:Rect(x:0,y:0,width:width,height:height))
        reload()
        sc.contentView.postsBoundsChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(contentMoved(_:)),name:NSView.boundsDidChangeNotification,object:sc.contentView)
    }
    required init?(coder:NSCoder){fatalError()}
    func jump(_ k:Cell){panel?.close();s.canvas.locate(k)}
    func control(_ title:String,_ icon:String?,_ x:Double,_ width:Double,_ action:@escaping ()->Void){
        let b=Tool(title,icon,action)
        if title.isEmpty,let icon,let name=["xmark":"关闭","gearshape":"表格设置","pencil":"修改数值"][icon] {
            b.setAccessibilityLabel(name);b.toolTip=name
        }
        b.font=ui(12,.medium);put(b,x,12,width,30)
    }
    func refreshValues(){
        list?.needsDisplay=true;needsDisplay=true
        guard let model,graph==nil,let rule=model.rule else{return}
        let ref=s.sheet.at(inspected.id)?.op.root==true ? inspected:model.line(0).a.ref
        if let ref,rule.canVary(model.cell,ref,read:model.v){choose(ref)}
    }
    func reload(){
        setHover(nil)
        subviews.forEach{$0.removeFromSuperview()}
        let w=bounds.width,h=bounds.height,k=inspected,t=s.sheet.at(k.id)!
        graph=nil;variableControl=nil
        control("","xmark",w-52,32){[weak self] in self?.panel?.close()}
        if s.feed != nil {
            if hasModelPath {
                control("查看计算路径","point.3.connected.trianglepath.dotted",w-188,128){[weak self] in self?.pathMenu()}
            }
        }else{
        control("","gearshape",w-92,32){[weak self] in guard let self else{return};self.panel?.close();self.s.configure(k.id,cell:k)}
        if t.op.root{control("","pencil",w-132,32){[weak self] in guard let self else{return};self.panel?.close();self.s.editCell(k)}}
        control("反推来源",nil,w-(t.op.root ? 226:186),86){[weak self] in
            guard let self else{return}
            self.panel?.close();self.s.select(k);self.s.tracePanel(k.id)
        }
        if !outputs.isEmpty{
            control("查看计算路径","point.3.connected.trianglepath.dotted",w-(t.op.root ? 362:322),128){[weak self] in self?.pathMenu()}
        }
        }
        if let text=stepLine{
            let l=label(text,12,white);l.font=mono(12)
            put(l,20,82,w-40,24)
        }
        let padding=stepLine==nil ? 0.0:26.0
        guard !outputs.isEmpty else{return}
        let output=outputs[which]
        model=Computation(s,output)
        let to=s.sheet.at(output.id)!
        let conn=label((t.op.root ? "→   ":"")+contact(s,output),12,Chrome.link)
        conn.toolTip=conn.stringValue
        put(conn,20,85+padding,w-(outputs.count>1 ? 146:40),24)
        if outputs.count>1 {
            let choose=Tool("\(which+1) / \(outputs.count)","chevron.up.chevron.down"){[weak self] in self?.outputMenu()}
            choose.font=mono(11);put(choose,w-126,83+padding,106,28)
        }
        list=EquationList(s,model,width:w-42);list.owner=self
        let hasCurve:Bool
        if let rule=model.rule{
            switch rule.op{case .lookup,.rms:hasCurve=false;default:hasCurve=true}
        }else if let path=model.path{hasCurve=path.source() != nil && model.t.op != .topK}
        else{hasCurve=model.code?.references(output.i).isEmpty != true}
        let chartH=hasCurve ? min(214.0,h-308-padding,max(170,h-234-padding-Double(list.rowCount)*80)):0
        barY=h-chartH-18
        let listHeight=max(73,barY-216-padding)
        sc.borderType = .noBorder;sc.drawsBackground=false;sc.hasVerticalScroller=true;sc.autohidesScrollers=true
        sc.scrollerStyle = .overlay
        put(sc,18,117+padding,w-36,listHeight)
        sc.documentView=list
        list.frame=Rect(x:0,y:0,width:sc.contentSize.width-6,height:max(listHeight,list.rowHeight))
        list.autoresizingMask=[.width];list.scroll(.zero)
        resultRect=Rect(x:100,y:barY-84,width:floor((w-192)/2),height:69)
        if hasCurve{
            let first=model.line(0)
            var x=t.op.root ? k:first.a.ref ?? first.b?.ref
            if !t.op.root && [Op.rms,.causal,.softmax].contains(to.op){x=model.at(model.r)}
            if !t.op.root && (to.op.embedding || to.op == .nll || to.op == .selectMask){x=first.b?.ref}
            if x==nil{x=model.code?.references(output.i).first}
            if let x=x{choose(x)}
        }
        needsDisplay=true
    }
    func choose(_ ref:Cell){
        if let rule=model.rule,!rule.canVary(model.cell,ref,read:model.v){return}
        list.variable=ref;list.needsDisplay=true
        let index:Int
        if let strip=list.addition,let pos=strip.cells.firstIndex(of:ref){index=pos/strip.columns}
        else{index=model.rowFor(ref)}
        list.scrollToVisible(Rect(x:0,y:Double(index)*list.strideY,width:1,height:72))
        graph?.removeFromSuperview();variableControl?.removeFromSuperview()
        let c=Curve(model,ref)
        graph=c;put(c,20,barY,bounds.width-40,bounds.height-barY-18)
        var caption=contact(s,ref)
        if list.addition != nil,let tile=s.sheet.at(ref.id),let d=s.plan.shapes[ref.id] {
            caption=s.row(tile,ref.i/d.c)+" · "+s.column(tile,ref.i%d.c)
        }
        if let address=list.lookup,address.source==ref,let tag=s.sheet.at(ref.id)?.name {
            caption="\(tag) · \(address.row) 行 · \(address.column) 列"
        }
        let b:NSControl
        if let rule=model.rule,rule.lines==1,rule.operands(model.cell,0).allSatisfy({$0==ref}) {
            b=label(caption,11,Chrome.link)
        }else{
            b=Tool(caption,"chevron.up.chevron.down"){[weak self] in self?.variableMenu()}
        }
        b.font=ui(11,.semibold);b.toolTip=contact(s,ref);b.lineBreakMode = .byTruncatingTail
        variableControl=b;put(b,20,barY+1,c.variableWidth,28)
    }
    func menu(_ cells:[Cell],_ m:NSMenu,_ action:@escaping (Int,Cell)->Void){
        func populate(_ dst:NSMenu,_ region:Range<Int>){
            if region.count>40{
                let step=(region.count+29)/30
                for start in stride(from:region.lowerBound,to:region.upperBound,by:step){
                    let end=min(region.upperBound,start+step)
                    let sub=NSMenu()
                    dst.addItem(withTitle:"\(start+1) – \(end)",action:nil,keyEquivalent:"").submenu=sub
                    populate(sub,start..<end)
                }
            }else{
                for i in region{
                    let v=cells[i]
                    dst.act(contact(s,v)+"    "+(s.feed?.display(v) ?? num(s.reading(v)))){action(i,v)}
                }
            }
        }
        populate(m,cells.indices)
    }
    func variableMenu(){
        let m=NSMenu()
        var refs=[Cell](),used=Set<Cell>()
        let range=list.rowCount<512 ? 0..<list.rowCount:list.interval(list.visibleRect)
        for n in range {
            for k in list.cards(n).compactMap({$0.1.ref}) where used.insert(k).inserted{refs.append(k)}
        }
        if let rule=model.rule {
            refs.removeAll{!rule.canVary(model.cell,$0,read:model.v)}
            guard !refs.isEmpty else{return}
        }
        menu(refs,m){[weak self] _,ref in self?.choose(ref)}
        m.popUp(positioning:nil,at:Pt(x:16,y:barY+30),in:self)
    }
    func outputMenu(){
        let m=NSMenu()
        menu(outputs,m){[weak self] i,_ in self?.which=i;self?.reload()}
        m.popUp(positioning:nil,at:Pt(x:bounds.width-120,y:100),in:self)
    }
    func pathMenu(){
        let menu=NSMenu()
        func visit(_ key:Cell,_ m:NSMenu){
            m.act(contact(s,key)+"    "+num(s.frame.values[key.id]![key.i])){[weak self] in self?.jump(key)}
            let parent=s.sources(key)
            if !parent.isEmpty{
                m.addItem(.separator())
                var seen=Set<Cell>()
                for k in parent where seen.insert(k).inserted{
                    if s.sheet.at(k.id)!.op.root{
                        m.act(contact(s,k)+"    "+num(s.frame.values[k.id]![k.i])){[weak self] in self?.jump(k)}
                    }else{
                        let sub=DrillMenu()
                        sub.fill={[weak self] view in if self != nil{visit(k,view)}}
                        m.addItem(withTitle:contact(s,k)+"    "+num(s.frame.values[k.id]![k.i]),action:nil,keyEquivalent:"").submenu=sub
                    }
                }
            }
        }
        if s.feed != nil{
            // Use the same path menu and locate action for exact cells and
            // whole-table edges. Never assign a made-up source coordinate.
            let k=inspected
            func section(_ title:String,_ tables:[Tile],_ cells:Set<Cell>){
                guard !tables.isEmpty else{return}
                if !menu.items.isEmpty{menu.addItem(.separator())}
                menu.addItem(withTitle:title,action:nil,keyEquivalent:"").isEnabled=false
                var seen=Set<Int>()
                for t in tables where seen.insert(t.id).inserted {
                    let refs=cells.filter{$0.id==t.id}.sorted{$0.i<$1.i}
                    if refs.isEmpty{
                        menu.act(t.name+"  ·  表级"){[weak self] in
                            guard let self else{return}
                            self.panel?.close()
                            self.s.canvas.inspect(t.id);self.s.clearSelection()
                            self.s.focus=t.id;self.s.refresh()
                        }
                    }else{
                        let m=NSMenu()
                        self.menu(refs,m){[weak self] _,key in self?.jump(key)}
                        menu.addItem(withTitle:t.name,action:nil,keyEquivalent:"").submenu=m
                    }
                }
                if cells.count>=16384 {menu.addItem(withTitle:"单表最多列出 16,384 个关联格",action:nil,keyEquivalent:"").isEnabled=false}
            }
            section("数据来源",s.sheet.at(k.id)!.wires.compactMap{$0.flatMap{s.sheet.at($0)}},s.parents)
            section("影响去向",s.plan.sequence.filter{$0.wires.contains(k.id)},s.children)
        }else{visit(model.cell,menu)}
        menu.popUp(positioning:nil,at:Pt(x:bounds.width-284,y:40),in:self)
    }
    override func mouseDown(with e:NSEvent){
        let p=convert(e.locationInWindow,from:nil)
        if dragRegion.contains(p){panel?.beginDrag(e,in:self);return}
        if model != nil && resultRect.contains(p){jump(model.cell)}
        else if model==nil && singleRect.contains(p){jump(inspected)}
    }
    override func draw(_ rect:Rect){
        let w=bounds.width,k=inspected,t=s.sheet.at(k.id)!
        for x:CGFloat in [8,12] {for y:CGFloat in [22,26,30] {
            roundBox(Rect(x:x,y:y,width:2,height:2),1,muted.withAlphaComponent(0.7))
        }}
        txt(t.name,Rect(x:20,y:12,width:w-titleReserve,height:30),ui(16,.semibold))
        let count=CGFloat(max(1,fields.count-1)),total=fieldWidths.reduce(0,+)
        let scale=min(1,(w-40-6*count)/max(1,total))
        let gap=(w-40-total*scale)/count
        var x:CGFloat=20
        for j in fields.indices{
            let field=j==1 ? s.feed.map{"值  "+$0.display(k)} ?? fields[j]:fields[j]
            let width=fieldWidths[j]*scale
            metricText(field,Rect(x:x,y:47,width:width,height:23),Self.fieldFont(j),j==1 ? white:muted)
            x+=width+gap
        }
        line(Pt(x:20,y:77),Pt(x:w-20,y:77),Chrome.keyline,0.7)
        guard !outputs.isEmpty else{mini(s,k,singleRect,true);return}
        line(Pt(x:20,y:barY-96),Pt(x:w-20,y:barY-96),Chrome.keyline,0.7)
        txt("写入本格  =",Rect(x:20,y:resultRect.minY,width:78,height:69),ui(12,.semibold))
        mini(s,model.cell,resultRect,expandedPrecision:model.code != nil)
        let footer=Rect(x:resultRect.maxX+10,y:resultRect.minY,width:w-resultRect.maxX-30,height:69)
        if let address=list.lookup {
            metricText(address.tokenLine,Rect(x:footer.minX,y:footer.minY+12,width:footer.width,height:20),ui(12,.semibold),Chrome.link,.right)
            metricText(address.componentLine,Rect(x:footer.minX,y:footer.midY+1,width:footer.width,height:20),ui(12,.medium),muted,.right)
        } else {txt(model.foot,footer,mono(11,true),white,.right)}
    }
}
// Keep AppKit's anchored popover until the title actually moves. The same
// Detail view then travels in a child panel, keeping the graph and scroll
// position alive without an arrow that would point at the wrong cell.
final class DetailPresentation:NSObject {
    let anchor=NSPopover()
    var verificationHost:NSPanel?
    private(set) var floating:NSPanel?
    private var monitor:Any?
    private var drag:(down:Pt,origin:Pt)?
    private weak var parent:NSWindow?
    var behavior:NSPopover.Behavior {
        get { anchor.behavior }
        set { anchor.behavior=newValue }
    }
    var contentViewController:NSViewController? { floating?.contentViewController ?? anchor.contentViewController }
    var isShown:Bool { floating?.isVisible ?? verificationHost?.isVisible ?? anchor.isShown }

    func observe(_ owner:NSWindow) {
        parent=owner
        let center=NotificationCenter.default
        center.addObserver(self,selector:#selector(ownerClosed(_:)),name:NSWindow.willCloseNotification,object:owner)
        center.addObserver(self,selector:#selector(ownerClosed(_:)),name:NSApplication.didResignActiveNotification,object:NSApp)
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown,.leftMouseDragged,.leftMouseUp]){[weak self] event in
            self?.handle(event)==true ? nil:event
        }
    }
    private func stopObserving(){
        finishDrag()
        NotificationCenter.default.removeObserver(self)
        if let monitor {NSEvent.removeMonitor(monitor);self.monitor=nil}
    }
    deinit {stopObserving()}
    func anchorClosed(){
        if floating==nil {stopObserving()}
    }
    @objc private func ownerClosed(_ event:Notification){close()}
    func close(){
        stopObserving()
        verificationHost?.close();verificationHost=nil
        if let panel=floating {
            let view=panel.contentView?.subviews.first as? Detail
            view?.clearHover()
            parent?.removeChildWindow(panel)
            panel.close()
            floating=nil
        }else if anchor.isShown{anchor.close()}
    }
    func beginDrag(_ event:NSEvent,in view:Detail){
        guard drag==nil,let window=view.window else{return}
        let area=window.convertToScreen(view.convert(view.bounds,to:nil))
        drag=(window.convertPoint(toScreen:event.locationInWindow),area.insetBy(dx:-6,dy:-6).origin)
        view.clearHover()
        NSCursor.closedHand.push()
    }
    private func finishDrag(){
        if drag != nil {NSCursor.pop();drag=nil}
    }
    // Track the entire press even while its original popover window closes.
    func handle(_ event:NSEvent)->Bool{
        if event.type == .keyDown {
            // AppKit delivers local monitors for every window in this process.
            // An inspector in another project must not consume this Escape.
            guard event.keyCode==53,isShown,let target=event.window ?? NSApp.keyWindow,
                  target===parent || target===floating || target===verificationHost ||
                  target===anchor.contentViewController?.view.window else{return false}
            close()
            return true
        }
        if event.type == .leftMouseDragged || event.type == .leftMouseUp {
            guard let drag else{return false}
            if event.type == .leftMouseUp {finishDrag();return true}
            let mouse=event.window?.convertPoint(toScreen:event.locationInWindow) ?? NSEvent.mouseLocation
            let dx=mouse.x-drag.down.x,dy=mouse.y-drag.down.y
            if floating==nil && hypot(dx,dy)<3 {return true}
            move(to:Pt(x:drag.origin.x+dx,y:drag.origin.y+dy),pointer:mouse)
            return true
        }
        finishDrag()
        if let panel=floating,event.window !== panel,behavior == .transient {close()}
        return false
    }
    private func move(to origin:Pt,pointer:Pt){
        if floating==nil {
            guard let parent,let view=anchor.contentViewController?.view.subviews.first as? Detail else{return}
            let bounds=view.bounds.insetBy(dx:-6,dy:-6).size
            let panel=NSPanel(contentRect:Rect(origin:origin,size:bounds),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isReleasedWhenClosed=false;panel.isOpaque=false;panel.hasShadow=true
            panel.acceptsMouseMovedEvents=true
            panel.backgroundColor = .clear;panel.animationBehavior = .none
            panel.appearance=parent.effectiveAppearance
            floating=panel
            verificationHost?.close();verificationHost=nil
            anchor.close()
            view.removeFromSuperview()
            anchor.contentViewController=nil
            let body=Ink(frame:Rect(origin:.zero,size:bounds))
            body.render={ r in roundBox(r.insetBy(dx:0.5,dy:0.5),18,color(0x222222),Chrome.keyline) }
            body.addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo:body.centerXAnchor),view.centerYAnchor.constraint(equalTo:body.centerYAnchor)])
            let vc=NSViewController();vc.view=body;panel.contentViewController=vc
            if parent.ignoresMouseEvents {panel.alphaValue=parent.alphaValue}
            if NSWindow.isVerification {panel.presentBehindDesktop()}
            parent.addChildWindow(panel,ordered:.above)
            if !NSWindow.isVerification {panel.orderFront(nil)}
            panel.layoutIfNeeded()
        }
        guard let panel=floating else{return}
        var p=origin
        if let area=(NSScreen.screens.first{$0.frame.contains(pointer)} ?? panel.screen ?? parent?.screen)?.visibleFrame {
            p.x=max(area.minX,min(p.x,area.maxX-panel.frame.width))
            p.y=min(area.maxY-panel.frame.height,max(p.y,area.minY))
        }
        panel.setFrameOrigin(p)
    }
}

private final class DrillMenu:NSMenu,NSMenuDelegate {
    var fill:((NSMenu)->Void)?
    init(){super.init(title:"");delegate=self}
    required init(coder:NSCoder){fatalError()}
    func menuNeedsUpdate(_ menu:NSMenu){if let fill=fill{self.fill=nil;fill(menu)}}
}
extension Studio {
    func peek(_ cell:Cell,_ p:Pt,full:Bool=false){
        guard let shape=plan.shapes[cell.id],cell.i>=0,cell.i<shape.count else{return}
        stop()
        if selected != cell{select(cell)}
        inspecting?.close()
        let popup=DetailPresentation(),panel=popup.anchor,vc=NSViewController()
        let view=Detail(self,cell)
        view.panel=popup;panel.delegate=view
        // Extend one tint into the arrow, keeping controls inside the safe body.
        let size=view.bounds.size
        let surface=Ink(frame:Rect(x:0,y:0,width:size.width+26,height:size.height+26))
        surface.render={ bounds in
            color(0x222222).withAlphaComponent(0.94).setFill()
            bounds.fill()
        }
        surface.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints=false
        let area=surface.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo:area.centerXAnchor),
            view.centerYAnchor.constraint(equalTo:area.centerYAnchor),
            view.widthAnchor.constraint(equalToConstant:view.bounds.width),
            view.heightAnchor.constraint(equalToConstant:view.bounds.height)
        ])
        panel.hasFullSizeContent=true
        vc.view=surface;panel.contentViewController=vc;panel.behavior = .transient;panel.animates=false
        inspecting=popup
        if testing {
            popup.verificationHost=NSWindow.verificationPanel(vc)
            popup.observe(window)
            return
        }
        panel.show(relativeTo:Rect(origin:p,size:NSSize(width:2,height:2)),of:canvas,preferredEdge:p.x>canvas.bounds.midX ? .minX:.maxX)
        let inset=surface.safeAreaInsets
        let fitting=NSSize(width:size.width+inset.left+inset.right,height:size.height+inset.top+inset.bottom)
        if panel.isShown && surface.bounds.size != fitting {panel.contentSize=fitting}
        if panel.isShown {popup.observe(window)}
    }
}
