import AppKit
import QuartzCore

// Follow the final bridge geometry. A moveTo spends distance without drawing
// through an underpass. Cache each flattened path while the router owns it.
struct PulseTrack {
    private struct Segment {
        let start,end:CGFloat
        let a,b:Pt
    }
    private var segments=[Segment]()
    private(set) var length:CGFloat=0
    let path:NSBezierPath

    init(_ path:NSBezierPath){
        self.path=path
        let flat=path.flattened
        var last:Pt?
        var p=[Pt](repeating:.zero,count:3)
        for i in 0..<flat.elementCount {
            let kind=flat.element(at:i,associatedPoints:&p)
            guard kind == .lineTo || kind == .moveTo else{continue}
            if let a=last {
                let d=hypot(p[0].x-a.x,p[0].y-a.y)
                if kind == .lineTo && d>0 {
                    segments.append(Segment(start:length,end:length+d,a:a,b:p[0]))
                }
                length+=d
            }
            last=p[0]
        }
    }

    func point(_ distance:CGFloat)->Pt? {
        guard distance>=0,distance<=length else{return nil}
        var lo=0,hi=segments.count
        while lo<hi {
            let mid=(lo+hi)/2
            if segments[mid].end<distance {lo=mid+1}else{hi=mid}
        }
        guard lo<segments.count else{return nil}
        let s=segments[lo]
        guard distance>=s.start else{return nil}
        let t=(distance-s.start)/(s.end-s.start)
        return Pt(x:s.a.x+(s.b.x-s.a.x)*t,y:s.a.y+(s.b.y-s.a.y)*t)
    }
}

// A transparent, click-through layer. The display clock repaints the moving
// highlights alone; it never dispatches training, lays out cards or routes.
final class WirePulses:NSObject {
    private struct Trace {
        let track:PulseTrack
        let source:Int
        let ink:C
        let radius:CGFloat
    }
    private weak var board:Canvas?
    private let overlay=Ink()
    private var link:CADisplayLink?
    private var cache=[ObjectIdentifier:PulseTrack]()
    private var traces=[Trace]()
    private var exclusions=[Rect]()
    private var pan=Pt.zero
    private var zoom:CGFloat=1
    private var start:TimeInterval=0
    private var once=false
    private(set) var collecting=false
    private(set) var paints=0
    var count:Int {traces.count}
    var active:Bool {link != nil && !overlay.isHidden}
    static let duration:TimeInterval=0.64

    func attach(to canvas:Canvas){
        board=canvas
        overlay.isHidden=true
        overlay.passThrough=true
        overlay.wantsLayer=true
        overlay.autoresizingMask=[.width,.height]
        overlay.frame=canvas.bounds
        overlay.render={ [weak self] _ in self?.paint(CACurrentMediaTime()) }
        canvas.addSubview(overlay)
    }
    func stop(){
        link?.invalidate();link=nil
        overlay.isHidden=true
        once=false;collecting=false
        traces.removeAll(keepingCapacity:true)
        cache.removeAll(keepingCapacity:true)
    }
    func single(){
        once=true
        start=CACurrentMediaTime()
    }
    private func visible(_ canvas:Canvas)->Bool {
        guard let w=canvas.window,w.isVisible,!w.isMiniaturized,
              canvas.detail==nil,canvas.groupMotion==nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{return false}
        return canvas.s.testing || w.occlusionState.contains(.visible)
    }
    func beginFrame(_ canvas:Canvas){
        guard canvas.s.running || once,visible(canvas),
              !once || CACurrentMediaTime()-start<Self.duration else{
            if collecting || once {stop()}
            return
        }
        collecting=true
        traces.removeAll(keepingCapacity:true)
        exclusions.removeAll(keepingCapacity:true)
        pan=canvas.pan
        zoom=canvas.inOverview ? 1:canvas.mag
        if overlay.frame != canvas.bounds {overlay.frame=canvas.bounds}
    }
    func exclude(_ rect:Rect) {
        if collecting {exclusions.append(rect.insetBy(dx:-1,dy:-1))}
    }
    func trace(_ path:NSBezierPath,source:Int,ink:C){
        guard collecting else{return}
        let b=path.bounds
        let box=Rect(x:pan.x+b.minX*zoom,y:pan.y+b.minY*zoom,
                     width:b.width*zoom,height:b.height*zoom)
        guard box.insetBy(dx:-6,dy:-6).intersects(overlay.bounds) else{return}
        let key=ObjectIdentifier(path)
        let track=cache[key] ?? PulseTrack(path)
        guard track.length*zoom>3 else{return}
        let radius=min(4.4,max(2.2,1.45+path.lineWidth*zoom*0.5))
        traces.append(Trace(track:track,source:source,ink:ink,radius:radius))
    }
    func matchScreen(){DisplayCadence.match(link,to:board?.window?.screen)}
    func finishFrame(){
        guard collecting,let board else{return}
        guard !traces.isEmpty else{stop();return}
        cache.removeAll(keepingCapacity:true)
        for t in traces {cache[ObjectIdentifier(t.track.path)]=t.track}
        if link==nil {
            if !once {start=CACurrentMediaTime()}
            let display=board.displayLink(target:self,selector:#selector(tick))
            DisplayCadence.match(display,to:board.window?.screen)
            display.add(to:.main,forMode:.common)
            link=display
        }
        overlay.isHidden=false
        overlay.needsDisplay=true
    }
    @objc private func tick(){
        guard let board,visible(board),once ? CACurrentMediaTime()-start<Self.duration:board.s.running
        else{stop();return}
        overlay.needsDisplay=true
    }

    // Distances are in screen points. Routes branching from a common source
    // use the same phase on the coincident part, including after zooming.
    static func lead(_ elapsed:Double,source:Int,period:CGFloat)->CGFloat {
        let phase=Double(source.magnitude % 89)*0.61803398875
        return (elapsed*86 + phase*period).truncatingRemainder(dividingBy:period)
    }
    private func paint(_ now:TimeInterval){
        guard collecting,let cg=NSGraphicsContext.current?.cgContext else{return}
        paints+=1
        let elapsed=max(0,now-start)
        let period:CGFloat=112
        cg.saveGState()
        defer{cg.restoreGState()}
        for t in traces {
            let length=t.track.length*zoom
            let tail=min(18,length*0.34)
            var head=once ? elapsed/Self.duration*(length+tail):Self.lead(elapsed,source:t.source,period:period)
            while head<=length+tail {
                defer{head+=once ? length+tail+1:period}
                guard let center=t.track.point(min(length,head)/zoom) else{continue}
                let x=center.x*zoom+pan.x,y=center.y*zoom+pan.y
                guard overlay.bounds.insetBy(dx:-25,dy:-25).contains(Pt(x:x,y:y)) else{continue}
                let fade=min(1,min(head,length+tail-head)/max(1,tail*0.75))
                let opacity=fade*t.ink.alphaComponent
                let hue=t.ink.blended(withFraction:0.46,of:.white) ?? .white
                for i in (0...9).reversed(){
                    let u=CGFloat(i)/9
                    guard let location=t.track.point((head-tail*u)/zoom) else{continue}
                    let p=Pt(x:location.x*zoom+pan.x,y:location.y*zoom+pan.y)
                    guard !exclusions.contains(where:{$0.contains(p)}) else{continue}
                    func dot(_ radius:CGFloat,_ color:C,_ strength:CGFloat){
                        cg.setFillColor(color.withAlphaComponent(opacity*strength).cgColor)
                        cg.fillEllipse(in:Rect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2))
                    }
                    if i==0 {
                        dot(t.radius*1.85,hue,0.16)
                        dot(t.radius,hue,0.96)
                        dot(t.radius*0.64,.white,0.98)
                    }else{
                        dot(t.radius*(0.85-0.4*u),hue,0.55*(1-u))
                    }
                }
            }
        }
    }
}
