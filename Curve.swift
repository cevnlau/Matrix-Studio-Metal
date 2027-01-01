import AppKit

final class Curve:Overlay {
    let computation:Computation
    let variable:Cell
    let x0:Double,y0:Double
    var xmin=0.0,xmax=0.0,ymin=0.0,ymax=0.0
    let discrete:Bool
    var points=[Pt]()
    var probe:Pt?
    private var tracking:NSTrackingArea?
    private var home=Rect.zero
    private var dragPoint:Pt?
    private var samples=0
    private enum Axes {case x,y,both}
    private var dragAxes:Axes?
    private var maxToken:Int {max(0,(computation.t.op == .lookup ? computation.a.c:computation.a.r)-1)}
    private var compact:Bool {bounds.width<542}
    var variableWidth:CGFloat {compact ? min(222,bounds.width-125):min(200,bounds.width-364)}
    private var headerHeight:CGFloat {compact ? 62:38}
    var chart:Rect{Rect(x:78,y:headerHeight+16,width:max(1,bounds.width-98),height:max(1,bounds.height-headerHeight-43))}
    var readout:Pt{probe ?? Pt(x:x0,y:y0)}
    init(_ model:Computation,_ source:Cell){
        computation=model;variable=source
        x0=model.v(source);y0=model.total
        discrete=[Op.nll,.lookup,.lookupRows,.ce].contains(model.t.op) && model.ids[1]==source.id
        super.init(frame:.zero)
        let maxX=max(2.0,ceil(1.24*abs(x0)))
        xmin = -maxX;xmax=maxX
        if model.t.op == .nll && !discrete{xmin=min(0.001,x0/2);xmax=1}
        if discrete{xmin=0;xmax=Double(max(1,(model.t.op == .lookup ? model.a.c:model.a.r)-1))}
        samples=min(420,max(48,4_000_000/max(1,model.code?.range(model.cell.i).count ?? 1)))
        resample()
        let ys=points.map{Double($0.y)}.filter(\.isFinite)+[y0]
        let l=ys.min()!,h=ys.max()!
        let pad=h==l ? max(0.1,abs(h)*0.1):max(1e-10,(h-l)*0.075)
        ymin=l-pad;ymax=h+pad
        home=Rect(x:xmin,y:ymin,width:xmax-xmin,height:ymax-ymin)
        let reset=Tool("回到当前值"){[weak self] in self?.reset()}
        reset.font=ui(12,.medium)
        addSubview(reset)
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){super.layout();subviews.first?.frame=Rect(x:bounds.width-104,y:1,width:104,height:28)}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let old=tracking{removeTrackingArea(old)}
        let area=NSTrackingArea(rect:chart,options:[.activeAlways,.mouseMoved,.mouseEnteredAndExited],owner:self,userInfo:nil)
        tracking=area;addTrackingArea(area)
    }
    private func resample(){
        // All vocabulary entries are genuine samples. A continuous function
        // instead needs fresh samples at the current horizontal resolution.
        if discrete && !points.isEmpty {return}
        points.removeAll(keepingCapacity:true)
        for j in 0...(discrete ? maxToken:samples) {
            let x=discrete ? Double(j):xmin+(xmax-xmin)*Double(j)/Double(samples)
            points.append(Pt(x:x,y:computation.evaluate(variable,x)))
        }
    }
    func reset(){
        dragPoint=nil;dragAxes=nil;probe=nil
        xmin=home.minX;xmax=home.maxX;ymin=home.minY;ymax=home.maxY
        resample();needsDisplay=true
    }
    func value(at pixel:Pt)->Pt {
        let plot=chart
        return Pt(x:xmin+(pixel.x-plot.minX)/plot.width*(xmax-xmin),
                  y:ymin+(plot.maxY-pixel.y)/plot.height*(ymax-ymin))
    }
    func location(of data:Pt)->Pt {
        let plot=chart
        return Pt(x:plot.minX+(data.x-xmin)/(xmax-xmin)*plot.width,
                  y:plot.maxY-(data.y-ymin)/(ymax-ymin)*plot.height)
    }
    private func axes(_ p:Pt)->Axes? {
        let r=chart
        guard p.x.isFinite,p.y.isFinite,bounds.contains(p),p.y>=headerHeight else{return nil}
        if p.x<r.minX && p.y>=r.minY && p.y<=r.maxY {return .y}
        if p.y>r.maxY && p.x>=r.minX && p.x<=r.maxX {return .x}
        if p.x>=r.minX && p.x<=r.maxX && p.y>=r.minY && p.y<=r.maxY {return .both}
        return nil
    }
    // Choose the span first, then hold the pointer's domain value fixed.
    // A bounded domain may move the anchor only when an edge is reached.
    private func adjust(_ axis:Axes,_ factor:Double,from:Pt,to:Pt){
        guard factor.isFinite,factor>0,from.x.isFinite,from.y.isFinite,to.x.isFinite,to.y.isFinite else{return}
        let anchor=value(at:from),area=chart
        func range(_ origin:Double,_ base:Double,_ span:Double,_ position:Double,_ t:Double,
                   constrained:Bool=false,integer:Bool=false)->(Double,Double) {
            let limit=constrained ? base:base*64
            let width=max(integer ? 1:base/4096,min(limit,span/factor))
            let margin=constrained ? 0:base*256
            let lo=max(origin-margin,min(position-width*t,origin+base+margin-width))
            return (lo,lo+width)
        }
        if axis != .y {
            let before=(xmin,xmax)
            (xmin,xmax)=range(home.minX,home.width,xmax-xmin,anchor.x,(to.x-area.minX)/area.width,
                              constrained:discrete || computation.t.op == .nll,integer:discrete)
            if before != (xmin,xmax) {resample()}
        }
        if axis != .x {
            (ymin,ymax)=range(home.minY,home.height,ymax-ymin,anchor.y,(area.maxY-to.y)/area.height)
        }
        if axis == .both {preview(value(at:to).x)}
        else if let probe,probe.x<xmin || probe.x>xmax {self.probe=nil}
        needsDisplay=true
    }
    func zoom(_ factor:Double,at pixel:Pt) {
        guard let axis=axes(pixel) else{return}
        adjust(axis,factor,from:pixel,to:pixel)
    }
    func pan(from:Pt,to:Pt){
        guard let axis=dragAxes ?? axes(from) else{return}
        adjust(axis,1,from:from,to:to)
    }
    func preview(_ x:Double){
        guard x.isFinite else {probe=nil;needsDisplay=true;return}
        let clamped=max(xmin,min(xmax,x))
        let v=discrete ? max(0,min(Double(maxToken),clamped.rounded())):clamped
        let y=computation.evaluate(variable,v)
        probe=y.isFinite ? Pt(x:v,y:y):nil;needsDisplay=true
    }
    override func scrollWheel(with e:NSEvent){
        let p=convert(e.locationInWindow,from:nil)
        guard axes(p) != nil else{super.scrollWheel(with:e);return}
        let raw=e.scrollingDeltaY==0 ? e.scrollingDeltaX:e.scrollingDeltaY
        guard raw.isFinite,raw != 0 else{return}
        zoom(exp(max(-2,min(2,Double(raw)*(e.hasPreciseScrollingDeltas ? 0.012:0.16)))),at:p)
    }
    override func magnify(with e:NSEvent) {
        let p=convert(e.locationInWindow,from:nil)
        guard axes(p) != nil else{super.magnify(with:e);return}
        zoom(max(0.05,1+Double(e.magnification)),at:p)
    }
    override func mouseMoved(with e:NSEvent){
        let p=convert(e.locationInWindow,from:nil)
        if chart.contains(p){preview(value(at:p).x)}
    }
    override func mouseDown(with e:NSEvent){
        let p=convert(e.locationInWindow,from:nil)
        guard let axis=axes(p) else{return}
        if e.clickCount==2 {reset();return}
        dragPoint=p;dragAxes=axis
        if axis == .both {preview(value(at:p).x)}
    }
    override func mouseDragged(with e:NSEvent){
        guard let old=dragPoint else{return}
        let p=convert(e.locationInWindow,from:nil)
        pan(from:old,to:p);dragPoint=p
    }
    override func mouseUp(with e:NSEvent){dragPoint=nil;dragAxes=nil}
    override func draw(_ dirty:Rect){
        let plot=chart
        guard plot.width>0,plot.height>0 else{return}
        let start:CGFloat=compact ? 1:variableWidth+13
        let top:CGFloat=compact ? 30:0
        txt(probe==nil ? "当前":"预览",Rect(x:start,y:top,width:32,height:30),ui(12,.semibold),Chrome.focus)
        func display(_ number:Double)->String{computation.code==nil ? num(number):precise(number)}
        let x=discrete ? String(Int(readout.x)):display(readout.x)
        let available=bounds.width-start-34-(compact ? 0:108)
        let values="X  "+x+"    Y  "+display(readout.y)
        let font=metricWidth(values,mono(11,true))<=available ? mono(11,true):mono(10,true)
        metricText(values,Rect(x:start+34,y:top,width:available,height:30),font,white)
        roundBox(Rect(x:0,y:headerHeight,width:bounds.width,height:bounds.height-headerHeight),10,Chrome.background)
        func tick(_ x:Double,_ span:Double)->String{
            if abs(x)<span*1e-11{return "0"}
            let digits=max(4,min(8,Int(ceil(log10(max(1,abs(x)/span))))+2))
            return String(format:"%.*g",digits,x)
        }
        var previousBottom=CGFloat.infinity
        for j in 0...4 {
            let y=plot.maxY-Double(j)*plot.height/4
            line(Pt(x:plot.minX,y:y),Pt(x:plot.maxX,y:y),color(0x393939),0.75)
            let label=Rect(x:3,y:y-10,width:plot.minX-11,height:20)
            guard j%2==0,label.maxY+4<=previousBottom else{continue}
            let caption=tick(value(at:Pt(x:plot.midX,y:y)).y,ymax-ymin)
            metricText(caption,label,metricWidth(caption,mono())<=label.width ? mono():mono(9),muted,.right)
            previousBottom=label.minY
        }
        var lastTick = -CGFloat.infinity,lastRight = -CGFloat.infinity
        for j in 0...2 {
            let candidate=xmin+Double(j)*(xmax-xmin)/2
            let tickValue=discrete ? (j==0 ? ceil(xmin):j==2 ? floor(xmax):candidate.rounded()):candidate
            if discrete && (tickValue<xmin || tickValue>xmax || tickValue>Double(maxToken)){continue}
            let x=location(of:Pt(x:tickValue,y:ymin)).x
            guard x-lastTick>=55 else{continue}
            if j==1 && discrete && location(of:Pt(x:floor(xmax),y:ymin)).x-x<55 {continue}
            lastTick=x
            line(Pt(x:x,y:plot.minY),Pt(x:x,y:plot.maxY),color(j==1 ? 0x545454:0x393939),0.8)
            let caption=discrete ? String(Int(tickValue)):tick(tickValue,xmax-xmin)
            let width=metricWidth(caption,mono())+2
            let left=max(plot.minX,min(x-width/2,plot.maxX-width))
            guard left>=lastRight+5 else{continue}
            metricText(caption,Rect(x:left,y:plot.maxY+3,width:width,height:20),mono(),muted,.center)
            lastRight=left+width
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect:plot.insetBy(dx:-6,dy:-6)).addClip()
        let path=NSBezierPath()
        var move=true,lastY=0.0
        func dot(_ pos:Pt,_ fill:C,_ rim:C,_ size:Double=4.4){
            roundBox(Rect(x:pos.x-size,y:pos.y-size,width:2*size,height:2*size),size,fill,rim,1.6)
        }
        for p in points{
            guard p.y.isFinite else{move=true;continue}
            if discrete && (p.x<xmin || p.x>xmax || p.y<ymin || p.y>ymax){continue}
            let q=location(of:p)
            if discrete {dot(q,Chrome.focus,Chrome.focus,1.9);continue}
            if move || abs(q.y-lastY)>plot.height*0.85{path.move(to:q);move=false}else{path.line(to:q)}
            lastY=q.y
        }
        path.lineWidth=2.1;path.lineJoinStyle = .round;path.lineCapStyle = .round;Chrome.focus.setStroke();path.stroke()
        if x0>=xmin,x0<=xmax,y0>=ymin,y0<=ymax {dot(location(of:Pt(x:x0,y:y0)),.white,Chrome.background)}
        if let v=probe,v.x>=xmin,v.x<=xmax {
            let p=location(of:v)
            let guides=NSBezierPath()
            guides.setLineDash([3,3],count:2,phase:0)
            guides.move(to:Pt(x:plot.minX,y:p.y));guides.line(to:p)
            guides.move(to:Pt(x:p.x,y:plot.minY));guides.line(to:Pt(x:p.x,y:plot.maxY))
            muted.setStroke();guides.stroke()
            dot(p,Chrome.focus,.white)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
