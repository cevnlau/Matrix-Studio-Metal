import AppKit

struct TraceBadge {
    var title:String,tint:Int=0
}

private func traceInk(_ status:TraceStatus)->C{
    status.solved ? Chrome.traceSolved:status == .many ? Chrome.traceMany:muted
}
private func traceNumber(_ x:Double)->String{
    let text=String(format:"%.10g",x)
    return text.count<=13 ? text:String(format:"%.5e",x)
}
private func traceError(_ e:Double)->String{
    e==0 ? "0":String(format:"%.5g",e)
}
private final class TraceRows:Overlay {
    let height:CGFloat
    var count=0
    var paint:((Int,Rect)->Void)?
    var pick:((Int)->Void)?
    init(_ h:CGFloat){height=h;super.init(frame:.zero)}
    required init?(coder:NSCoder){fatalError()}
    func display(_ n:Int,reveal:Int?=nil){
        count=n
        guard let parent=superview else{return}
        setFrameSize(NSSize(width:parent.bounds.width,height:max(parent.bounds.height,CGFloat(n)*height)))
        if let reveal {scrollToVisible(Rect(x:0,y:CGFloat(reveal)*height,width:bounds.width,height:height))}
        else{scroll(.zero)}
        needsDisplay=true
    }
    override func draw(_ dirty:Rect){
        let low=max(0,Int(dirty.minY/height)),high=min(count,Int(ceil(dirty.maxY/height)))
        guard low<high else{return}
        for i in low..<high{paint?(i,Rect(x:0,y:CGFloat(i)*height,width:bounds.width,height:height))}
    }
    override func mouseDown(with event:NSEvent){
        let n=Int(convert(event.locationInWindow,from:nil).y/height)
        if (0..<count).contains(n){pick?(n)}
    }
}

final class TracePanel:Overlay {
    private let sheet:Sheet,frameData:Frame,plan:Plan,map:RecoveryMap
    let goal:Cell
    var jump:Cell?
    private let route:[Int]
    private let path=TraceRows(26),grid=TraceRows(25)
    private let previous=Tool("","chevron.left"){},next=Tool("","chevron.right"){}
    private(set) var viewing=0,index=0
    private var showing:Int{route[viewing]}
    private var dimension:Shape{plan.shapes[showing]!}
    private var column:Int{index%dimension.c}
    private var ink:C{traceInk(map.tables[goal.id]?.status(goal.i) ?? .unknown)}
    private let locate=Tool("定位原格","scope"){}
    private let title:String
    init(_ studio:Studio,_ target:Cell){
        map=studio.recoveryMap
        sheet=studio.sheet;frameData=studio.frame;goal=target
        plan=studio.plan
        route=(studio.recoveryMap.rows[target.id]?.via ?? [])+[target.id]
        title=(studio.localRecovery ? "从相邻下游表反推":"从模型输出反推")+"  ·  v "+String(map.edition ?? 0)+"  ·  第 "+String(studio.sheet.step)+" 步"
        super.init(frame:Rect(x:0,y:0,width:658,height:489))
        put(locate,524,10,117,34)
        locate.actionBlock={[weak self] in
            guard let self else{return}
            self.jump=Cell(self.showing,self.index);NSApp.stopModal()
        }
        func scroll(_ view:TraceRows,_ y:CGFloat,_ h:CGFloat){
            let sc=NSScrollView()
            sc.borderType = .noBorder;sc.drawsBackground=false;sc.scrollerStyle = .overlay
            sc.autohidesScrollers=true;sc.hasVerticalScroller=true
            put(sc,17,y,624,h)
            sc.documentView=view
        }
        scroll(path,138,130);scroll(grid,332,141)
        path.paint={[weak self] in self?.paintPath($0,$1)}
        path.pick={[weak self] in self?.viewStep($0)}
        grid.paint={[weak self] in self?.paintGrid($0,$1)}
        grid.pick={[weak self] row in
            guard let self else{return}
            self.index=row*self.dimension.c+self.column
            self.grid.needsDisplay=true;self.needsDisplay=true
        }
        for (i,button) in [previous,next].enumerated(){
            put(button,i==0 ? 444:606,269,32,30)
            button.toolTip=i==0 ? "上一列":"下一列";button.setAccessibilityLabel(button.toolTip!)
            button.actionBlock={[weak self] in
                guard let self else{return}
                let n=self.dimension.c
                self.index+=((self.column+(i==0 ? n-1:1))%n)-self.column
                self.grid.needsDisplay=true;self.needsDisplay=true
            }
        }
        path.display(route.count,reveal:route.count-1)
        viewStep(route.count-1)
    }
    required init?(coder:NSCoder){fatalError()}
    func viewStep(_ i:Int){
        guard route.indices.contains(i) else{return}
        viewing=i
        index=showing==goal.id ? goal.i:min(dimension.c-1,goal.i%plan.shapes[goal.id]!.c)
        grid.display(dimension.r,reveal:index/dimension.c)
        previous.isEnabled=dimension.c>1;next.isEnabled=previous.isEnabled
        needsDisplay=true;path.needsDisplay=true
    }
    private func paintPath(_ n:Int,_ box:Rect){
        let id=route[n],row=map.rows[id],tint=traceInk(row?.status ?? .unknown)
        if n==viewing {roundBox(box.insetBy(dx:0,dy:1),7,tint.withAlphaComponent(0.13))}
        func slot(_ x:CGFloat,_ w:CGFloat)->Rect{Rect(x:x,y:box.minY,width:w,height:box.height)}
        let badge=slot(5,24).insetBy(dx:1,dy:3)
        roundBox(badge,6,tint.withAlphaComponent(0.13))
        txt(String(n+1),badge,mono(11,true),tint,.center)
        txt(sheet.displayName(sheet.at(id)!),slot(38,166),ui(12,.medium))
        metricText(plan.shapes[id]!.info,slot(205,89),mono(11),muted)
        txt(row?.note ?? "未写入",slot(298,203),ui(11),muted)
        metricText(map.tables[id]?.maximum.map(traceError) ?? "—",slot(502,104),mono(11,true),tint,.right)
    }
    private func value(_ id:Int,_ i:Int)->Double?{
        guard let a=map.rows[id]?.values,a.indices.contains(i),a[i].isFinite else{return nil}
        return a[i]
    }
    private func paintGrid(_ row:Int,_ box:Rect,header:Bool=false){
        let i=header ? 0:row*dimension.c+column
        let values:[String]
        let valid:Bool
        if header {
            values=["行 × 列","原值","反推值","绝对误差","相对误差"];valid=false
        }else{
            guard let raw=frameData.values[showing]?[i] else{return}
            let x=Double(raw),v=value(showing,i) ?? .nan,delta=abs(v-x)
            valid=v.isFinite
            let pct=valid && x != 0 ? traceError(delta/abs(x)*100)+"%":"—"
            values=["\(row+1) × \(column+1)",traceNumber(x),valid ? traceNumber(v):(map.tables[showing]?.status(i).title ?? "—"),valid ? traceError(delta):"—",pct]
        }
        let widths:[CGFloat]=[104,130,130,129,119]
        var x=box.minX
        for (j,value) in values.enumerated(){
            let b=Rect(x:x,y:box.minY+1,width:widths[j]-2,height:box.height-2)
            let sel = !header && index==i
            let fill=header ? color(0x424243):sel ? (valid ? Chrome.recoveredCell:color(0x404044)):color(0x1f1f20)
            roundBox(b,4,fill)
            let textColor=header ? muted:!valid && j==2 ? traceInk(map.tables[showing]?.status(i) ?? .unknown):valid && j>=2 ? Chrome.traceSolved:white
            txt(value,b,header ? ui(11,.semibold):mono(11,sel),textColor,.center)
            x+=widths[j]
        }
    }
    override func draw(_ rect:Rect){
        panelSurface(bounds,20,selected:false)
        metricText(self.title,Rect(x:19,y:12,width:490,height:30),ui(13,.semibold))
        roundBox(Rect(x:17,y:53,width:624,height:56),10,color(0x19191b))
        let shape=plan.shapes[goal.id]!,o=Double(frameData.values[goal.id]![goal.i])
        let position="\(goal.i/shape.c+1) 行 \(goal.i%shape.c+1) 列",font=ui(12,.semibold)
        let addressWidth=min(158,metricWidth(position,font))
        txt(sheet.displayName(sheet.at(goal.id)!),Rect(x:29,y:57,width:223-addressWidth,height:20),font)
        metricText(position,Rect(x:260-addressWidth,y:57,width:addressWidth,height:20),font,muted)
        txt(map.tables[goal.id]?.status(goal.i).title ?? "待 AI 写入",Rect(x:29,y:78,width:227,height:24),ui(13,.semibold),ink)
        let restored=value(goal.id,goal.i)
        let labels=[("原值",traceNumber(o)),("反推值",restored.map{traceNumber($0)} ?? "—"),("绝对误差",restored.map{traceError(abs($0-o))} ?? "—")]
        for (n,v) in labels.enumerated(){
            let x=CGFloat(263+n*122)
            txt(v.0,Rect(x:x,y:58,width:116,height:20),ui(11),muted,.right)
            metricText(v.1,Rect(x:x,y:78,width:116,height:23),mono(13,true),n>0 ? ink:white,.right)
        }
        for (x,name) in [(55,"反推路径"),(222,"形状"),(315,"AI 报告"),(553,"最大误差")]{
            txt(name,Rect(x:x,y:114,width:80,height:23),ui(11,.semibold),muted)
        }
        let name=sheet.at(showing)!.name
        txt(name,Rect(x:19,y:270,width:420,height:29),ui(13,.semibold))
        metricText("\(column+1) / \(dimension.c) 列",Rect(x:478,y:270,width:126,height:29),mono(11),white,.center)
        paintGrid(0,Rect(x:17,y:305,width:624,height:25),header:true)
    }
}

extension Studio {
    func tracePanel(_ id:Int,at requested:Cell?=nil){
        inspecting?.close()
        if !inverse {chooseMode(.recovery)}
        guard recoveryMap.tables[id] != nil else{return}
        guard plan.shapes[id] != nil,frame.values[id] != nil else{return}
        let cell=requested ?? selected.flatMap{$0.id==id ? $0:nil} ?? Cell(id,0)
        let content=TracePanel(self,cell)
        let panel=NSPanel(contentRect:content.bounds,styleMask:[.titled,.closable],backing:.buffered,defer:false)
        panel.title="反推来源 · "+sheet.displayName(sheet.at(id)!)
        panel.contentView=glass(content,radius:20);panel.backgroundColor=Chrome.panel;panel.titlebarAppearsTransparent=true
        panel.setFrameOrigin(Pt(x:window.frame.midX-panel.frame.width/2,y:window.frame.midY-panel.frame.height/2))
        let token=NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:panel,queue:.main){_ in NSApp.stopModal()}
        NSApp.runModal(for:panel)
        NotificationCenter.default.removeObserver(token);panel.orderOut(nil)
        if let key=content.jump{canvas.locate(key)}
    }
}
