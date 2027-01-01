import AppKit

// Only the display paths change. Routing and hit testing retain their original geometry.
enum WireBridges {
    struct Wire<Key:Hashable> {
        let key:Key,source:Int,path:NSBezierPath
    }
    private struct Segment {
        let id:Int,a:Pt,b:Pt,start:CGFloat,length:CGFloat
        var minX:CGFloat {min(a.x,b.x)}
        var maxX:CGFloat {max(a.x,b.x)}
        var minY:CGFloat {min(a.y,b.y)}
        var maxY:CGFloat {max(a.y,b.y)}
        var unit:Pt {delta(a,b,by:length)}
        func point(_ s:CGFloat)->Pt {offset(a,unit,s-start)}
    }
    private struct Change {
        let first:CGFloat,last:CGFloat
        let arch:(peak:Pt,entry:Pt,crest:Pt,exit:Pt)?
    }
    private static func delta(_ a:Pt,_ b:Pt,by d:CGFloat=1)->Pt {Pt(x:(b.x-a.x)/d,y:(b.y-a.y)/d)}
    private static func offset(_ p:Pt,_ v:Pt,_ s:CGFloat)->Pt {Pt(x:p.x+v.x*s,y:p.y+v.y*s)}
    private static func cross(_ a:Pt,_ b:Pt)->CGFloat {a.x*b.y-a.y*b.x}
    private static func dot(_ a:Pt,_ b:Pt)->CGFloat {a.x*b.x+a.y*b.y}

    static func build<Key>(_ wires:[Wire<Key>],zoom:CGFloat,overview:Bool=false,traffic:Bool=false)->[Key:NSBezierPath] {
        guard wires.count>1,zoom>0 else{return [:]}
        // Distances are measured along the actual curve, not the corners of its bounding box.
        var lines=[[Segment]](),segments=[Segment]()
        for (id,wire) in wires.enumerated(){
            let copy=wire.path.copy() as! NSBezierPath
            copy.flatness=0.12/max(1,zoom)
            let path=copy.flattened
            var line=[Segment](),a=Pt.zero,s:CGFloat=0,pts=[Pt](repeating:.zero,count:3)
            for index in 0..<path.elementCount {
                let element=path.element(at:index,associatedPoints:&pts)
                let b=pts[0],length=hypot(b.x-a.x,b.y-a.y)
                if element == .lineTo && length>0.0001 {
                    line.append(Segment(id:id,a:a,b:b,start:s,length:length))
                    s+=length
                }
                a=b
            }
            lines.append(line)
            segments.append(contentsOf:line)
        }
        func at(_ id:Int,_ s:CGFloat)->Segment {
            let l=lines[id]
            var lo=0,hi=l.count
            while hi-lo>1 {
                let m=(lo+hi)/2
                if l[m].start<=s {lo=m}else{hi=m}
            }
            return l[lo]
        }
        // Keep the span legible on screen and leave room for round caps at high zoom.
        let radius:CGFloat=overview ? 9.5:max(11.5/zoom,6.6)
        let height:CGFloat=overview ? 3.9:max(4.8/zoom,2.45)
        let clearance:CGFloat=traffic
            ? (overview ? 4.2:max(3.65/zoom,6.9/pow(max(0.28,zoom),0.64)))
            : (overview ? 3.1:max(3.65/zoom,3.35))
        var changes=[[Change]](repeating:[],count:wires.count)
        func awayFromPorts(_ id:Int,_ lo:CGFloat,_ hi:CGFloat)->Bool {
            let end=lines[id].last!
            return lo>(overview ? 2:9) && hi<end.start+end.length-(overview ? 5:17)
        }
        // A shared trunk can exist in several logical paths. Every copy must
        // have the arch or gap, but each physical crossing is only added once.
        func disposition(_ id:Int,_ change:Change)->Bool? {
            for old in changes[id] where change.first<old.last+0.5 && old.first<change.last+0.5 {
                if (old.arch == nil)==(change.arch == nil),abs(change.first-old.first)<0.1,
                   abs(change.last-old.last)<0.1 {return false}
                return nil
            }
            return true
        }
        func add(_ upper:Segment,_ u:CGFloat,_ lower:Segment,_ v:CGFloat) {
            let tangent=upper.unit,down=lower.unit
            let sine=cross(tangent,down)
            // Place the crest on the underpass, then project it onto the overpass.
            // Its normal lift scales with sin(angle), so oblique wires do not fold back.
            let middle=v+((tangent.x<0) == (sine<0) ? -height:height)
            let gap=clearance/abs(sine)
            let cut=Change(first:middle-gap,last:middle+gap,arch:nil)
            guard awayFromPorts(lower.id,min(cut.first,v),max(cut.last,v)),
                  dot(at(lower.id,cut.first).unit,down)>0.95,
                  dot(at(lower.id,cut.last).unit,down)>0.95 else{return}
            let peak=at(lower.id,middle).point(middle)
            let center=u+dot(delta(upper.point(u),peak),tangent)
            let first=center-radius,last=center+radius
            guard awayFromPorts(upper.id,first,last) else{return}
            let left=at(upper.id,first),right=at(upper.id,last)
            let axis=at(upper.id,center).unit
            guard dot(left.unit,axis)>0.95,dot(right.unit,axis)>0.95,
                  dot(left.unit,right.unit)>0.90 else{return}
            let bridge=Change(first:first,last:last,arch:(peak,left.unit,axis,right.unit))
            guard let addBridge=disposition(upper.id,bridge),
                  let addGap=disposition(lower.id,cut) else{return}
            if addBridge {changes[upper.id].append(bridge)}
            if addGap {changes[lower.id].append(cut)}
        }
        // Sweep in X. Disjoint runs and shared fan-outs never reach the intersection test.
        segments.sort{$0.minX==$1.minX ? $0.id<$1.id:$0.minX<$1.minX}
        var active=[Segment]()
        for a in segments {
            active.removeAll{$0.maxX<a.minX}
            for b in active where a.id != b.id && a.minY<=b.maxY && b.minY<=a.maxY &&
                wires[a.id].source != wires[b.id].source {
                let x=a.unit,y=b.unit,det=cross(x,y)
                guard abs(det)>0.52 else{continue}
                let d=delta(a.a,b.a),u=cross(d,y)/det,v=cross(d,x)/det
                guard u>=(-0.00001),v>=(-0.00001),u<=a.length+0.00001,v<=b.length+0.00001 else{continue}
                if abs(x.x)>abs(y.x) || (abs(x.x)==abs(y.x) && a.id<b.id) {
                    add(a,a.start+u,b,b.start+v)
                }else{
                    add(b,b.start+v,a,a.start+u)
                }
            }
            active.append(a)
        }
        var paths=[Key:NSBezierPath]()
        for (id,events) in changes.enumerated() where !events.isEmpty {
            let path=NSBezierPath(),line=lines[id]
            path.move(to:line[0].a)
            var index=0
            for event in events.sorted(by:{$0.first<$1.first}) {
                while index<line.count && line[index].start+line[index].length<event.first {
                    path.line(to:line[index].b);index+=1
                }
                let p=at(id,event.first).point(event.first),q=at(id,event.last).point(event.last)
                path.line(to:p)
                if let arch=event.arch {
                    // Match the original tangents at both joins, with one common crest tangent.
                    let shoulder=radius*0.30,crown=radius*0.39
                    path.curve(to:arch.peak,controlPoint1:offset(p,arch.entry,shoulder),
                               controlPoint2:offset(arch.peak,arch.crest,-crown))
                    path.curve(to:q,controlPoint1:offset(arch.peak,arch.crest,crown),
                               controlPoint2:offset(q,arch.exit,-shoulder))
                }else{path.move(to:q)}
                while index<line.count && line[index].start+line[index].length<=event.last {index+=1}
            }
            for segment in line.dropFirst(index) {path.line(to:segment.b)}
            paths[wires[id].key]=path
        }
        return paths
    }
}
