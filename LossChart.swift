import AppKit

// First index for which "before" is false. Step labels and collection indices
// intentionally differ in old archives that retained only occasional points.
func lossSearch(_ count:Int, _ before:(Int)->Bool)->Int {
    var a=0,b=count
    while a<b {
        let m=(a+b)/2
        if before(m) {a=m+1} else {b=m}
    }
    return a
}

struct LossScale {
    let plot:Rect
    let first,last:Int
    let lo,hi:Double
    let train,validation:[Int]
    let records:Range<Int>

    init?(_ samples:LossSeries, plot:Rect, goal:Float?, steps:ClosedRange<Int>?=nil) {
        guard plot.width>1,plot.height>0,let end=steps?.upperBound ?? samples.last?.step else{return nil}
        let start=steps?.lowerBound ?? 0,stop=steps?.upperBound ?? end
        self.plot=plot;first=start;last=stop
        let from=lossSearch(samples.count){samples[$0].step<start}
        let to=lossSearch(samples.count){samples[$0].step<=stop}
        records=from..<to
        var low=Double.infinity,high = -Double.infinity
        var t=[Int](),v=[Int]()
        func include(_ n:Float){
            low=min(low,Double(n))
            high=max(high,Double(n))
        }
        func add(_ index:Int){
            let value=samples[index]
            t.append(index);include(value.train)
            if let y=value.validation {v.append(index);include(y)}
        }
        // Dense curves use one cached envelope per screen column. Include
        // original entries only, in chronological order, never interpolated.
        let columns=max(1,Int(plot.width))
        if to-from<=2*columns {
            for i in from..<to {add(i)}
        }else{
            var lower=from
            for col in 1...columns {
                let edge=start+Int(Double(stop-start+1)*Double(col)/Double(columns))
                let upper=col==columns ? to:lossSearch(samples.count){samples[$0].step<edge}
                if lower<upper {
                    for index in samples.extrema(in:lower..<upper){add(index)}
                }
                lower=upper
            }
        }
        if let goal,!t.isEmpty {include(goal)}
        lo=t.isEmpty ? 0:low
        hi=t.isEmpty ? 1:max(high,low+0.001,low.nextUp)
        train=t;validation=v
    }
    func x(_ step:Int)->CGFloat {
        last>first ? plot.minX+CGFloat(step-first)*plot.width/CGFloat(last-first):plot.midX
    }
    func y(_ loss:Float)->CGFloat {
        plot.maxY-CGFloat((Double(loss)-lo)/(hi-lo))*plot.height
    }
    func step(at x:CGFloat)->Int {
        first+Int((max(0,min(1,(x-plot.minX)/plot.width))*CGFloat(last-first)).rounded())
    }
}

final class LossChart:Overlay {
    static let trainColor=C(white:0.88,alpha:1)
    static let validationColor=color(0x369bff)
    static let goalColor=Chrome.focus
    static let boundaryColor=color(0xe5b47b)
    static let ground=C(white:0.108,alpha:1)
    enum Viewport {case all,recent(Int),fixed(ClosedRange<Int>)}
    private(set) var viewport=Viewport.all
    private(set) var samples=LossSeries()
    private(set) var goal:Float?
    private(set) var hoverStep:Int?
    private(set) var selection:LossPoint?
    let full:Bool
    var onProbe:((LossPoint?)->Void)?
    var onViewport:(()->Void)?
    private var cached:LossScale?
    private var tracking:NSTrackingArea?
    private var drag:(x:CGFloat,first:Int)?
    private var scrollRemainder:CGFloat=0
    private var zoomRemainder:CGFloat=0

    init(full:Bool){
        self.full=full
        super.init(frame:.zero)
        setAccessibilityLabel("Loss 曲线")
        if full {toolTip="滚轮或捏合缩放，左右拖动平移，双击查看全程"}
    }
    required init?(coder:NSCoder){fatalError()}

    private var plot:Rect {
        var rect=bounds.insetBy(dx:full ? 15:6,dy:full ? 12:5)
        if full {
            rect.origin.x+=61
            rect.size.width-=75
            rect.size.height-=24
        }
        return rect
    }
    private(set) var recordedThrough:Int?
    private(set) var missing=[Range<Int>]()
    var visibleSteps:ClosedRange<Int>? {
        guard let end=recordedThrough else{return nil}
        switch viewport {
        case .all:return 0...end
        case .recent(let count):return max(0,end-count+1)...end
        case .fixed(let interval):return interval
        }
    }
    var scale:LossScale? {
        guard let steps=visibleSteps else{return nil}
        if let cached,cached.plot==plot {return cached}
        cached=LossScale(samples,plot:plot,goal:goal,steps:steps)
        return cached
    }
    func display(_ points:LossSeries,goal:Float?,through step:Int?=nil){
        let last=points.last?.step
        recordedThrough=last
        missing=points.gaps
        if let step,step>0,step>(last ?? -1) {
            missing.append(((last ?? -1)+1)..<(step+1))
            recordedThrough=step
        }
        samples=points;self.goal=goal
        if case .fixed(let interval)=viewport,interval.upperBound>(recordedThrough ?? -1) {
            viewport = .all;zoomRemainder=0
        }
        cached=nil;needsDisplay=true
        if let step=hoverStep {probe(step:step)}
        onViewport?()
    }
    private func setViewport(_ value:Viewport){
        viewport=value;cached=nil;needsDisplay=true
        select(nil,nil)
        onViewport?()
    }
    func showAll(){zoomRemainder=0;setViewport(.all)}
    func showRecent(_ count:Int=1000){zoomRemainder=0;setViewport(.recent(max(1,count)))}
    func zoom(by factor:CGFloat,anchor:CGFloat=0.5){
        guard factor.isFinite,factor>0,anchor.isFinite,
              let range=visibleSteps,let end=recordedThrough,end>0 else{return}
        let span=range.upperBound-range.lowerBound
        // Keep sub-step deltas from a trackpad at high magnification.
        let projected=min(CGFloat(end),max(1,(CGFloat(max(span,1))+zoomRemainder)/factor))
        let size=Int(projected.rounded())
        zoomRemainder=projected-CGFloat(size)
        if size==span {return}
        if size>=end {showAll();return}
        let left=range.lowerBound+Int((CGFloat(span-size)*min(1,max(0,anchor))).rounded())
        let start=max(0,min(end-size,left))
        setViewport(.fixed(start...(start+size)))
    }
    func pan(by steps:Int){
        guard steps != 0,let range=visibleSteps,let end=recordedThrough else{return}
        let shift=max(-range.lowerBound,min(end-range.upperBound,steps))
        guard shift != 0 else{return}
        setViewport(.fixed((range.lowerBound+shift)...(range.upperBound+shift)))
    }

    private func select(_ step:Int?,_ point:LossPoint?){
        guard hoverStep != step || selection != point else{return}
        hoverStep=step;selection=point
        needsDisplay=true;onProbe?(point)
    }
    func probe(step:Int){
        guard visibleSteps?.contains(step)==true else{select(nil,nil);return}
        let i=lossSearch(samples.count){samples[$0].step<step}
        let item=i<samples.count && samples[i].step==step ? samples[i]:nil
        select(step,item)
    }
    func probe(at point:Pt){
        guard bounds.contains(point),let scale else{select(nil,nil);return}
        let step=scale.step(at:point.x)
        probe(step:step)
        // A sparse legacy point may be narrower than one pixel. Pick it only
        // when the cursor is right on it, not elsewhere in the gap.
        if selection==nil,!scale.records.isEmpty {
            let upper=lossSearch(samples.count){samples[$0].step<step}
            let near=[upper-1,upper].filter{scale.records.contains($0)}.min{
                abs(samples[$0].step-step)<abs(samples[$1].step-step)
            }
            if let near,abs(scale.x(samples[near].step)-point.x)<=1.5 {
                select(samples[near].step,samples[near])
            }
        }
    }
    override func hitTest(_ point:Pt)->NSView? {full ? super.hitTest(point):nil}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let old=tracking {removeTrackingArea(old)}
        guard full else{return}
        let area=NSTrackingArea(rect:.zero,options:[.activeAlways,.mouseEnteredAndExited,.mouseMoved,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area);tracking=area
    }
    private func local(_ event:NSEvent)->Pt {convert(event.locationInWindow,from:nil)}
    override func scrollWheel(with event:NSEvent){
        let p=local(event)
        guard plot.contains(p),let steps=visibleSteps else{return}
        let x=event.scrollingDeltaX,y=event.scrollingDeltaY
        if abs(x)>abs(y) {
            scrollRemainder-=x*CGFloat(steps.upperBound-steps.lowerBound)/plot.width
            let delta=Int(scrollRemainder)
            scrollRemainder-=CGFloat(delta)
            pan(by:delta)
        }else if y != 0 {
            let power=Double(y)*(event.hasPreciseScrollingDeltas ? 0.012:0.16)
            zoom(by:CGFloat(exp(max(-2,min(2,power)))),anchor:(p.x-plot.minX)/plot.width)
        }
        probe(at:p)
    }
    override func magnify(with event:NSEvent){
        let p=local(event)
        guard plot.contains(p) else{return}
        zoom(by:max(0.05,1+event.magnification),anchor:(p.x-plot.minX)/plot.width)
        probe(at:p)
    }
    override func mouseMoved(with event:NSEvent){probe(at:local(event))}
    override func mouseEntered(with event:NSEvent){probe(at:local(event))}
    override func mouseDown(with event:NSEvent){
        let p=local(event)
        if event.clickCount==2 {showAll();return}
        if let step=visibleSteps?.lowerBound,plot.contains(p){drag=(p.x,step)}
        probe(at:p)
    }
    override func mouseDragged(with event:NSEvent){
        let p=local(event)
        if let drag,let range=visibleSteps,plot.width>0 {
            let offset=(drag.x-p.x)*CGFloat(range.upperBound-range.lowerBound)/plot.width
            pan(by:drag.first-range.lowerBound+Int(offset.rounded()))
        }
        probe(at:p)
    }
    override func mouseUp(with event:NSEvent){drag=nil}
    override func mouseExited(with event:NSEvent){select(nil,nil)}
    private func axes(_ scale: LossScale) {
        let r=scale.plot
        let grid=C(white:0.21,alpha:1)
        let font=mono(10)
        let span=scale.hi-scale.lo
        let decimals=max(0,min(5,Int(ceil(log10(4/span)))+1))
        var previousBottom=CGFloat.infinity
        for j in 0...4 where !scale.records.isEmpty {
            let y=r.maxY-r.height*Double(j)/4
            if j>0 && j<4 { line(Pt(x:r.minX,y:y),Pt(x:r.maxX,y:y),grid,0.6) }
            let tick=scale.lo+span*Double(j)/4
            var text=String(format:"%.*f",decimals,tick)
            if text.count>9 || (abs(tick)<1e-5 && tick != 0) { text=String(format:"%.2e",tick) }
            let label=Rect(x:3,y:y-9,width:r.minX-12,height:18)
            guard label.maxY+4<=previousBottom else{continue}
            metricText(text,label,font,muted,.right)
            previousBottom=label.minY
        }
        let distance=scale.last-scale.first
        let labelWidth=max(44,ceil(metricWidth(String(scale.last),font))+2)
        let n=min(distance,max(1,Int(r.width/max(100,labelWidth+12))))
        var right = -CGFloat.infinity
        for i in 0...n {
            let step=scale.first+Int((Double(i)*Double(distance)/Double(max(1,n))).rounded())
            let x=scale.x(step)
            let origin=min(bounds.maxX-labelWidth-3,max(bounds.minX,x-labelWidth/2))
            guard origin>=right+5 else{continue}
            metricText(String(step),Rect(x:origin,y:r.maxY+8,width:labelWidth,height:18),font,muted,.center)
            right=origin+labelWidth
        }
    }
    private func dot(_ point: Pt, _ ink: C, _ radius: CGFloat, ring: Bool=false) {
        let circle=NSBezierPath(ovalIn:Rect(x:point.x-radius,y:point.y-radius,width:2*radius,height:2*radius))
        ink.setFill()
        circle.fill()
        if ring { Self.ground.setStroke();circle.lineWidth=1.5;circle.stroke() }
    }
    private func markIntervals(_ scale:LossScale){
        let r=scale.plot
        let gaps=missing
        var i=lossSearch(gaps.count){gaps[$0].upperBound<=scale.first}
        let halfStep=r.width/(2*CGFloat(max(1,scale.last-scale.first)))
        var labels=[Rect]()
        C.white.withAlphaComponent(0.045).setFill()
        while i<gaps.count,gaps[i].lowerBound<=scale.last {
            let gap=gaps[i]
            let a=max(r.minX,scale.x(gap.lowerBound)-halfStep)
            let b=min(r.maxX,scale.x(gap.upperBound-1)+halfStep)
            if b>a {
                let rect=Rect(x:a,y:r.minY,width:b-a,height:r.height)
                rect.fill()
                if rect.width>=92 {labels.append(rect)}
            }
            i+=1
        }
        for rect in labels {txt("记录缺失",rect,ui(11,.medium),muted,.center)}
        let changes=samples.boundaries
        i=lossSearch(changes.count){changes[$0].step<scale.first}
        let fences=NSBezierPath()
        var previous = -CGFloat.infinity
        while i<changes.count,changes[i].step<=scale.last {
            let x=scale.x(changes[i].step)
            if x-previous>2 {
                fences.move(to:Pt(x:x,y:r.minY));fences.line(to:Pt(x:x,y:r.maxY))
                dot(Pt(x:x,y:r.minY),Self.boundaryColor,2.8)
                previous=x
            }
            i+=1
        }
        fences.setLineDash([2,3],count:2,phase:0)
        Self.boundaryColor.withAlphaComponent(0.8).setStroke();fences.lineWidth=1;fences.stroke()
    }
    override func draw(_ dirtyRect:Rect){
        if full {roundBox(bounds,7,Self.ground)}
        guard let scale else {
            if full {txt("—",bounds,mono(12),muted,.center)}
            return
        }
        let r=scale.plot
        if full {axes(scale);markIntervals(scale)}
        guard !scale.records.isEmpty else{return}
        func dashed(_ a:Pt,_ b:Pt,_ ink:C,_ width:CGFloat){
            let path=NSBezierPath()
            path.move(to:a);path.line(to:b)
            path.setLineDash(full ? [4,4]:[1.5,3],count:2,phase:0)
            ink.setStroke();path.lineWidth=width;path.stroke()
        }
        if let goal {
            let y=scale.y(goal)
            dashed(Pt(x:r.minX,y:y),Pt(x:r.maxX,y:y),full ? Self.goalColor:color(0x858585),full ? 1.35:1)
        }
        let changes=samples.boundaries,missingValidation=samples.validationGaps
        func series(_ indices:[Int],_ ink:C,validation:Bool=false){
            let path=NSBezierPath()
            var end:Pt?,prior:Int?,single=false
            for index in indices {
                let sample=samples[index]
                guard let value=(validation ? sample.validation:sample.train) else{continue}
                let pt=Pt(x:scale.x(sample.step),y:scale.y(value))
                var connect=false
                if let prior {
                    let before=samples[prior].step
                    // Step and index deltas agree only for a contiguous span.
                    // Drawing fewer samples must not itself introduce gaps.
                    connect=sample.step-before==index-prior
                    if connect && !changes.isEmpty {
                        let next=lossSearch(changes.count){changes[$0].step<=before}
                        if next<changes.count,changes[next].step<=sample.step {connect=false}
                    }
                    if connect && validation && !missingValidation.isEmpty {
                        let next=lossSearch(missingValidation.count){missingValidation[$0].upperBound<=before}
                        if next<missingValidation.count,missingValidation[next].lowerBound<sample.step {connect=false}
                    }
                }
                if connect {path.line(to:pt)}
                else {
                    if let end,single {dot(end,ink,full ? 1.55:0.8)}
                    path.move(to:pt)
                }
                single = !connect;end=pt;prior=index
            }
            guard let end else{return}
            ink.setStroke()
            if validation && !full {path.setLineDash([5,2.6],count:2,phase:0)}
            path.lineWidth=full ? 1.7:1.2
            path.lineJoinStyle = .round
            path.stroke()
            dot(end,ink,full ? 3.2:2.1)
        }
        series(scale.train,full ? Self.trainColor:color(0xcecece))
        series(scale.validation,full ? Self.validationColor:color(0xa1a1a1),validation:true)
        if let step=hoverStep {
            let x=scale.x(step)
            let cursor=C.white.withAlphaComponent(0.5)
            dashed(Pt(x:x,y:r.minY),Pt(x:x,y:r.maxY),cursor,0.8)
            guard let pt=selection else{return}
            let y=scale.y(pt.train)
            if y>=r.minY && y<=r.maxY {
                dashed(Pt(x:r.minX,y:y),Pt(x:x,y:y),cursor,0.8)
                dot(Pt(x:x,y:y),Self.trainColor,4.6,ring:true)
            }
            if let val=pt.validation {
                dot(Pt(x:x,y:scale.y(val)),Self.validationColor,4.6,ring:true)
            }
        }
    }
}
