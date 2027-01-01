import AppKit

// No Studio or live project reference. Any host can render an immutable observation.
final class ValidationWidget:Overlay {
    private(set) var report:ValidationReport?
    private(set) var column=0
    private let scroll=NSScrollView(),rows=ValidationRows()
    private lazy var back=arrow(-1)
    private lazy var forward=arrow(1)
    private var grid:(HeatArea,HeatPlane,Double)?
    private var cursor:Pt?
    // Reserve the same space before and after the asynchronous evaluation.
    // The numbers below the readout continue to come from the full output.
    static func headerHeight(_ spec:ValidationSpec,mode:ValidationMode)->CGFloat{
        if spec.arithmetic != nil {return 66}
        return (mode == .custom || spec.sampleValues != nil) ? 28:0
    }
    private var header:CGFloat {
        report.map{Self.headerHeight($0.spec,mode:$0.source)} ?? 0
    }
    private func arrow(_ n:Int)->Tool {
        let b=Tool("",n<0 ? "chevron.left":"chevron.right"){[weak self] in
            guard let self else{return}
            self.select(self.column+n)
        }
        b.isBordered=false;b.contentTintColor=Chrome.link
        b.toolTip=n<0 ? "上一列":"下一列";b.setAccessibilityLabel(b.toolTip)
        return b
    }
    override init(frame:Rect) {
        super.init(frame:frame)
        scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers=true;scroll.automaticallyAdjustsContentInsets=false
        scroll.documentView=rows
        addSubview(scroll);addSubview(back);addSubview(forward)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,.mouseEnteredAndExited,.mouseMoved],owner:self,userInfo:nil))
    }
    required init?(coder:NSCoder){fatalError()}
    func display(_ r:ValidationReport?){
        let reset=report?.spec != r?.spec || report?.shape != r?.shape || report?.source != r?.source
        report=r;grid=nil
        toolTip=r?.equation?.text
        isHidden=r==nil
        guard let r else{rows.report=nil;rows.order=[];return}
        scroll.isHidden=r.spec.view == .heatmap
        back.isHidden=scroll.isHidden || r.shape.c<2;forward.isHidden=back.isHidden
        select(reset ? r.shape.c-1:column,reset:reset)
        needsLayout=true
    }
    func select(_ n:Int,reset:Bool=true){
        guard let r=report,(0..<r.shape.c).contains(n) else{return}
        column=n;back.isEnabled=n>0;forward.isEnabled=n+1<r.shape.c
        if !scroll.isHidden{rows.update(r,n,reset)}
        needsDisplay=true
    }
    override func layout(){
        super.layout()
        let w=bounds.width
        put(back,w-116,header+33,27,26);put(forward,w-27,header+33,27,26)
        put(scroll,0,header+65,w,max(1,bounds.height-header-65))
        scroll.layoutSubtreeIfNeeded();rows.resize()
    }
    override func mouseMoved(with event:NSEvent){
        guard grid != nil else{return}
        cursor=convert(event.locationInWindow,from:nil);needsDisplay=true
    }
    override func mouseExited(with event:NSEvent){cursor=nil;needsDisplay=true}
    private func drawSample(_ r:ValidationReport){
        guard header>0 else{return}
        let w=bounds.width
        let source:String
        switch r.source {
        case .custom:source="临时试算"
        case .sample:source=r.spec.sampleValues==nil ? "验证样本":"固定输入"
        case .training:source="训练样本"
        }
        txt(source,Rect(x:5,y:0,width:80,height:22),ui(12,.semibold),Chrome.link)
        let value=r.fixedLoss.map{num($0)} ?? "—"
        metricText("固定验证 Loss  "+value,Rect(x:87,y:0,width:w-92,height:22),ui(11,.medium),muted,.right)
        guard let eq=r.equation else{return}
        let rect=Rect(x:0,y:26,width:w,height:34)
        let tint=eq.invalid ? Chrome.multiple:Chrome.link
        roundBox(rect,8,tint.withAlphaComponent(0.1))
        let area=rect.insetBy(dx:7,dy:2)
        var size:CGFloat=15
        while size>10 && metricWidth(eq.text,ui(size,.semibold))>area.width {size-=0.5}
        metricText(eq.text,area,ui(size,.semibold),eq.invalid ? tint:white,.center)
    }
    override func draw(_ rect:Rect){
        guard let r=report,bounds.height>72 else{return}
        drawSample(r)
        let w=bounds.width,top=header
        roundBox(Rect(x:0,y:top,width:w,height:31),8,color(0x1c1c1e))
        let size=min(w*0.55,metricWidth(r.shape.info,mono()))
        txt(r.output.name,Rect(x:9,y:top,width:w-size-26,height:31),ui(12,.semibold))
        metricText(r.shape.info,Rect(x:w-size-9,y:top,width:size,height:31),mono(),muted,.right)
        let title=r.spec.metric == .none ? r.spec.view.title:r.spec.metric.title
        txt(title,Rect(x:5,y:top+34,width:76,height:24),ui(12),muted)
        if r.spec.metric != .none{metricText(r.scoreLabel,Rect(x:83,y:top+34,width:105,height:24),mono(12,true),Chrome.link)}
        guard r.spec.view == .heatmap else{
            metricText("列 \(column+1)",Rect(x:w-90,y:top+34,width:64,height:24),ui(11,.medium),white,.center)
            return
        }
        let box=Rect(x:2,y:top+64,width:w-3,height:max(1,bounds.height-top-64))
        if grid?.0.rect != box {
            let series=PlotSeries(tile:r.output,shape:r.shape,values:r.values,plot:TablePlot(kind:.heat,sources:[r.spec.output],x:0,y:0))
            let area=HeatArea(series,box)
            var peak=0.0
            let plane=HeatPlane(series,area,peak:&peak)
            grid=(area,plane,peak)
        }
        guard let (area,plane,peak)=grid else{return}
        let selected=cursor.flatMap(area.locate)
        for (i,v) in plane.means.enumerated() where v.isFinite {
            let cell=area.box(i)
            let gray=0.224+0.62*sqrt(min(1,abs(v)/max(1e-16,peak)))
            roundBox(cell,min(4,cell.width/2,cell.height/2),C(white:gray,alpha:1),selected==i ? Chrome.link:nil,1.5)
            if cell.width>=65 && cell.height>=20 {
                txt(num(v),cell,mono(11,true),gray>0.55 ? .black:white,.center)
            }
        }
        var caption=area.exact ? "全表":"分区均值"
        if let i=selected,plane.means[i].isFinite {
            let (a,_,b,_)=area.region(i)
            caption=(area.exact ? "\(a+1),\(b+1)  ":"均值 ")+num(plane.means[i])
        }
        metricText(caption,Rect(x:w-121,y:top+34,width:117,height:24),mono(10),muted,.right)
    }
}

private final class ValidationRows:Overlay {
    var report:ValidationReport?,order=[Int]()
    private var col=0,lo=0.0,hi=0.0
    private let height:CGFloat=31
    func update(_ r:ValidationReport,_ n:Int,_ reset:Bool){
        report=r;col=n;order=r.sortedRows(n)
        lo=0;hi=0
        for i in order {
            let x=Double(r.values[i*r.shape.c+n])
            lo=min(lo,x);hi=max(hi,x)
            if let y=r.targetValue(i,n){lo=min(lo,Double(y));hi=max(hi,Double(y))}
        }
        resize()
        if reset{scroll(.zero)}
        needsDisplay=true
    }
    func resize(){
        guard let clip=superview else{return}
        let size=NSSize(width:clip.bounds.width,height:max(clip.bounds.height,height*CGFloat(order.count)))
        if frame.size != size {setFrameSize(size)}
    }
    override func draw(_ dirty:Rect){
        guard let r=report else{return}
        let start=max(0,Int(dirty.minY/height)),end=min(order.count,Int(dirty.maxY/height)+1)
        guard start<end else{return}
        let w=bounds.width
        func x(_ value:Double)->CGFloat{86+max(1,w-182)*((value-lo)/max(Double.leastNonzeroMagnitude,hi-lo))}
        let zero=x(0)
        for i in start..<end {
            let row=order[i],y=CGFloat(i)*height,v=r.values[row*r.shape.c+col]
            let target=r.classes?[col]==row
            let tint=target ? Chrome.recovery:Chrome.focus
            if target{roundBox(Rect(x:1,y:y,width:w-3,height:height-2),6,Chrome.recovery.withAlphaComponent(0.13))}
            txt(r.names[row],Rect(x:6,y:y,width:74,height:height),ui(12,.medium),target ? tint:white)
            let end=x(Double(v))
            roundBox(Rect(x:86,y:y+12,width:max(1,w-182),height:7),3,color(0x414145))
            if end != zero {roundBox(Rect(x:min(end,zero),y:y+12,width:max(1,abs(end-zero)),height:7),3,tint.withAlphaComponent(0.87))}
            if lo<0 && hi>0{line(Pt(x:zero,y:y+9),Pt(x:zero,y:y+22),muted)}
            if let goal=r.targetValue(row,col){
                let p=x(Double(goal))
                line(Pt(x:p,y:y+8),Pt(x:p,y:y+23),Chrome.recovery,2)
            }
            let text=r.spec.view == .probability ? probabilityLabel(v):num(v)
            metricText(text,Rect(x:w-91,y:y,width:81,height:height),mono(11,true),target ? tint:white,.right)
        }
    }
}
