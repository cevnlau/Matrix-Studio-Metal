import AppKit

// Pins, hit regions, arrowheads and the preview share one coordinate system.
struct Socket {
    let point:Pt
    let normal:Pt
    func out(_ d:CGFloat,_ side:CGFloat=0)->Pt{
        Pt(x:point.x+normal.x*d-normal.y*side,y:point.y+normal.y*d+normal.x*side)
    }
}
struct LayoutBox:Equatable {
    var id:Int,rect:Rect,inputs:[Int?],ready:Bool
}
final class WireLayout {
    private var geometry=[LayoutBox]()
    private var slots=[Int:Int]()
    private(set) var routeBounds=[Cell:Rect]()
    private(set) var revision=0
    private(set) var sockets=[Cell:Socket]()
    private var routes=[Cell:NSBezierPath]()
    private var displayRoutes=[Cell:NSBezierPath]()
    private var bridgeScale:CGFloat?
    private var flowBridges=false
    private(set) var segments=[Cell:[Pt]]()
    func nearest(_ p:Pt,tolerance:Double)->(Cell,Pt)?{
        candidates(p,tolerance:tolerance).first.map{($0.key,$0.closest)}
    }
    func candidates(_ p:Pt,tolerance:Double)->[(key:Cell,closest:Pt,distance:Double)] {
        var matches=[(key:Cell,closest:Pt,distance:Double)]()
        for (key,points) in segments {
            guard let bounds=routeBounds[key],bounds.insetBy(dx:-tolerance,dy:-tolerance).contains(p) else{continue}
            var best=p,distance=tolerance
            for (a,b) in zip(points,points.dropFirst()){
                let x=b.x-a.x,y=b.y-a.y
                let t=max(0,min(1,((p.x-a.x)*x+(p.y-a.y)*y)/max(0.001,x*x+y*y)))
                let v=Pt(x:a.x+t*x,y:a.y+t*y)
                let d=hypot(v.x-p.x,v.y-p.y)
                if d<distance{distance=d;best=v}
            }
            if distance<tolerance {matches.append((key,best,distance))}
        }
        return matches.sorted { a,b in
            if a.distance != b.distance {return a.distance<b.distance}
            return a.key.id == b.key.id ? a.key.i<b.key.i:a.key.id<b.key.id
        }
    }
    private func vertices(_ path:NSBezierPath)->[Pt]{
        let flat=path.flattened
        return (0..<flat.elementCount).compactMap{i -> Pt? in
            var points=[Pt](repeating:.zero,count:3)
            let kind=flat.element(at:i,associatedPoints:&points)
            return kind == .lineTo || kind == .moveTo ? points[0]:nil
        }
    }
    private let right=Pt(x:1,y:0),left=Pt(x:-1,y:0)
    func update(_ items:[LayoutBox],fallback:(Cell)->Pt){
        if geometry==items{return}
        geometry=items;segments.removeAll();routes.removeAll();sockets.removeAll()
        revision+=1;routeBounds.removeAll(keepingCapacity:true)
        slots=Dictionary(uniqueKeysWithValues:items.map{($0.id,$0.inputs.count)})
        // Include the maximum displayed arch and arrow at detail scale, even
        // when both endpoints are culled and only the middle is on screen.
        defer {routeBounds=routes.mapValues{$0.bounds.insetBy(dx:-20,dy:-20)}}
        bridgeScale=nil;displayRoutes.removeAll(keepingCapacity:true)
        let boxes=Dictionary(uniqueKeysWithValues:items.map{($0.id,$0.rect)})
        var count=[Int:Int](),outgoing=[Int:[LayoutBox]]()
        var rows=[Int:[LayoutBox]]()
        func band(_ y:CGFloat)->Int{Int(floor(y/512))}
        func near(_ a:Pt,_ b:Pt,margin:CGFloat)->[LayoutBox]{
            let region=Rect(x:min(a.x,b.x)-margin,y:min(a.y,b.y)-margin,width:abs(a.x-b.x)+margin*2,height:abs(a.y-b.y)+margin*2)
            if items.count<180 || region.height>1e6{return items}
            var found=[LayoutBox](),seen=Set<Int>()
            for i in band(region.minY)...band(region.maxY) {
                for item in rows[i] ?? [] where region.intersects(item.rect) && seen.insert(item.id).inserted{found.append(item)}
            }
            return found
        }
        for box in items {
            for id in box.inputs.compactMap({$0}){count[id,default:0]+=1}
            for id in Set(box.inputs.compactMap({$0})){outgoing[id,default:[]].append(box)}
            if items.count>=180 {for i in band(box.rect.minY)...band(box.rect.maxY){rows[i,default:[]].append(box)}}
            for slot in -1..<box.inputs.count{
                let key=Cell(box.id,slot)
                sockets[key]=Socket(point:fallback(key),normal:slot<0 ? right:left)
            }
        }
        // Use the free intersection of the facing edges. Do not require a
        // percentage overlap: even a narrow clear strip can take a straight wire.
        for item in items where item.ready {
            let b=item.rect
            for (index,source) in item.inputs.enumerated(){
                guard let id=source,count[id]==1,let a=boxes[id] else{continue}
                let output=Cell(id,-1),input=Cell(item.id,index)
                let down=b.midY>a.midY,vertical=down ? b.minY-a.maxY:a.minY-b.maxY
                let horizontal=max(b.minX-a.maxX,a.minX-b.maxX)
                if vertical>=24 && vertical>=horizontal {
                    let y1=down ? a.maxY:a.minY,y2=down ? b.minY:b.maxY
                    let low=max(a.minX,b.minX)+26, high=min(a.maxX,b.maxX)-26
                    let mid=(low+high)/2
                    var blocked=[ClosedRange<CGFloat>]()
                    for r in near(Pt(x:low,y:y1),Pt(x:high,y:y2),margin:35) where r.id != id && r.id != item.id {
                        let e=r.rect.insetBy(dx:-16,dy:-10)
                        if e.minY<max(y1,y2) && e.maxY>min(y1,y2){blocked.append(e.minX...e.maxX)}
                    }
                    for k in [id,item.id] {
                        for slot in -1..<(slots[k] ?? 0){
                            let key=Cell(k,slot)
                            if key != output,key != input,let p=sockets[key],abs(p.point.y-(k==id ? y1:y2))<21{blocked.append((p.point.x-32)...(p.point.x+32))}
                        }
                    }
                    var xs:[CGFloat]=[mid]
                    for range in blocked {xs.append(range.lowerBound-1);xs.append(range.upperBound+1)}
                    xs.sort{abs($0-mid)<abs($1-mid)}
                    let x=xs.first{v in v>=low && v<=high && !blocked.contains{$0.contains(v)}} ?? mid
                    let p1=Pt(x:max(a.minX+26,min(x,a.maxX-26)),y:y1)
                    let p2=Pt(x:max(b.minX+26,min(x,b.maxX-26)),y:y2)
                    guard free(output,p1),free(input,p2) else{continue}
                    sockets[output]=Socket(point:p1,normal:Pt(x:0,y:down ? 1:-1))
                    sockets[input]=Socket(point:p2,normal:Pt(x:0,y:down ? -1:1))
                }else if a.minX-b.maxX>=24{
                    let p1=Pt(x:a.minX,y:a.midY),p2=Pt(x:b.maxX,y:sockets[input]!.point.y)
                    guard free(output,p1),free(input,p2) else{continue}
                    sockets[output]=Socket(point:p1,normal:left)
                    sockets[input]=Socket(point:p2,normal:right)
                }
            }
        }
        // Fan-out is one physical socket. Pick a shared exit facing the
        // children, then assign a separate input to each receiving panel.
        let up=Pt(x:0,y:-1),down=Pt(x:0,y:1)
        func edge(_ box:Rect,_ dir:Pt,_ along:CGFloat)->Pt {
            if dir.x != 0 {return Pt(x:dir.x<0 ? box.minX:box.maxX,y:along)}
            return Pt(x:along,y:dir.y<0 ? box.minY:box.maxY)
        }
        func place(_ key:Cell,_ box:Rect,_ dir:Pt,_ wanted:CGFloat) {
            let h=dir.y==0
            let pad:CGFloat=h ? 19:31
            let lo=(h ? box.minY:box.minX)+pad,hi=(h ? box.maxY:box.maxX)-pad
            let center=min(hi,max(lo,wanted))
            for shift:CGFloat in [0,36,-36,72,-72,108,-108,144,-144] {
                let n=center+shift
                guard n>=lo && n<=hi else{continue}
                let pos=edge(box,dir,n)
                guard free(key,pos) else{continue}
                sockets[key]=Socket(point:pos,normal:dir)
                return
            }
        }
        for item in items where count[item.id,default:0]>1 {
            let a=item.rect,key=Cell(item.id,-1)
            let children=outgoing[item.id] ?? []
            let faces=children.map{$0.rect}
            let dir:Pt
            if faces.allSatisfy({$0.minY>=a.maxY+24}) {dir=down}
            else if faces.allSatisfy({$0.maxY<=a.minY-24}) {dir=up}
            else if faces.allSatisfy({$0.maxX<=a.minX-24}) {dir=left}
            else if let nearest=faces.min(by:{hypot($0.midX-a.midX,$0.midY-a.midY)<hypot($1.midX-a.midX,$1.midY-a.midY)}),
                    nearest.maxX<=a.minX-24 {dir=left}
            else {dir=right}
            place(key,a,dir,dir.x==0 ? a.midX:a.midY)
            guard let start=sockets[key] else{continue}
            let sideBranch=dir.x==0 && (faces.allSatisfy({$0.maxX<=a.minX-24}) || faces.allSatisfy({$0.minX>=a.maxX+24}))
            for child in children where child.ready {
                let b=child.rect
                let below=b.minY>=a.maxY+24,above=b.maxY<=a.minY-24
                let lateral=max(a.minX-b.maxX,b.minX-a.maxX)
                for (slot,src) in child.inputs.enumerated() where src==item.id {
                    let end=Cell(child.id,slot)
                    if (below || above) && !sideBranch && (lateral<24 || min(abs(b.minY-a.maxY),abs(a.minY-b.maxY))<200) {
                        let x=start.point.x
                        let horizontal=x>b.minX+32 && x<b.maxX-32 ? x:b.midX+(x<b.midX ? -1:1)*b.width*0.24
                        place(end,b,below ? up:down,horizontal)
                    } else if lateral>=24 {
                        let side=b.midX<a.midX ? right:left
                        let y=sockets[end]!.point.y
                        place(end,b,side,y)
                    }
                }
            }
        }
        for box in items {
            for (slot,id) in box.inputs.enumerated(){
                let key=Cell(box.id,slot)
                guard let id=id,let a=sockets[Cell(id,-1)],let b=sockets[key] else{continue}
                let local=near(a.point,b.point,margin:280)
                let dx=b.point.x-a.point.x,dy=b.point.y-a.point.y
                let span=dx*a.normal.x+dy*a.normal.y
                let cross=abs(dx*a.normal.y-dy*a.normal.x)
                let opposed=a.normal.x == -b.normal.x && a.normal.y == -b.normal.y
                if opposed && span>0 && cross<=min(56,span*0.70) {
                    let curve=Self.direct(a,b),line=vertices(curve)
                    if !local.contains(where:{item in
                        item.id != id && item.id != box.id && zip(line,line.dropFirst()).contains{Self.blocked($0,$1,item.rect.insetBy(dx:-7,dy:-7))}
                    }){
                        routes[key]=curve;segments[key]=line;continue
                    }
                }
                var route=Self.detour(a,b,local.map(\.rect)) ?? Self.direct(a,b)
                if local.count<items.count && !Rect(x:min(a.point.x,b.point.x)-255,y:min(a.point.y,b.point.y)-255,width:abs(dx)+510,height:abs(dy)+510).contains(route.bounds) {
                    route=Self.detour(a,b,items.map(\.rect)) ?? Self.direct(a,b)
                }
                routes[key]=route;segments[key]=vertices(route)
            }
        }
    }
    private func free(_ key:Cell,_ p:Pt)->Bool {
        for slot in -1..<(slots[key.id] ?? 0) where slot != key.i{
            if let s=sockets[Cell(key.id,slot)],hypot(p.x-s.point.x,p.y-s.point.y)<22{return false}
        }
        return true
    }
    static func direct(_ a:Socket,_ b:Socket)->NSBezierPath{
        let p=NSBezierPath();p.move(to:a.point)
        let dx=b.point.x-a.point.x,dy=b.point.y-a.point.y
        let span=abs(dx*a.normal.x+dy*a.normal.y)
        let reach=min(span*0.72,max(14,span*0.42+abs(dx*a.normal.y-dy*a.normal.x)*0.10))
        p.curve(to:b.point,controlPoint1:a.out(reach),controlPoint2:b.out(reach))
        return p
    }
    static func blocked(_ a:Pt,_ b:Pt,_ obstacle:Rect)->Bool{
        var lo:CGFloat=0,hi:CGFloat=1
        for (x,delta,minV,maxV) in [(a.x,b.x-a.x,obstacle.minX,obstacle.maxX),(a.y,b.y-a.y,obstacle.minY,obstacle.maxY)]{
            if abs(delta)<1e-7 {if x<=minV || x>=maxV{return false};continue}
            let t=(minV-x)/delta,u=(maxV-x)/delta
            lo=max(lo,min(t,u));hi=min(hi,max(t,u))
            if lo>=hi{return false}
        }
        return true
    }
    // Search the clear horizontal and vertical lanes outside the cards.
    // A turn has an explicit cost; close straight routes stay straight.
    static func detour(_ a:Socket,_ b:Socket,_ boxes:[Rect])->NSBezierPath?{
        let span=(b.point.x-a.point.x)*a.normal.x+(b.point.y-a.point.y)*a.normal.y
        let tight=span>0 && span<38 && a.normal.x == -b.normal.x && a.normal.y == -b.normal.y
        // In a narrow gap, fixed socket leads can overshoot one another and
        // force a spurious pair of turns. Meet on one clear lane instead.
        let margin=tight ? min(6,span*0.28):14
        let first=a.out(tight ? span*0.42:18),last=b.out(tight ? span*0.54:20)
        let primary=lanePath(first,last,a.normal,b.normal,boxes.map{$0.insetBy(dx:-margin,dy:-margin)})
        let path=primary ?? (tight ? nil:lanePath(a.out(11),b.out(15),a.normal,b.normal,boxes.map{$0.insetBy(dx:-6,dy:-6)}))
        guard let path=path else{return nil}
        let maxRadius=min(38,(primary==nil ? 6:margin)*2.75)
        var knots=[a.point]
        for point in path+[b.point] {
            if knots.last==point {continue}
            if knots.count>1 {
                let p=knots[knots.count-2],q=knots.last!
                if p.x==q.x && q.x==point.x || p.y==q.y && q.y==point.y {knots.removeLast()}
            }
            knots.append(point)
        }
        func toward(_ u:Pt,_ v:Pt,_ d:CGFloat)->Pt{
            let t=d/max(0.001,hypot(v.x-u.x,v.y-u.y))
            return Pt(x:u.x+(v.x-u.x)*t,y:u.y+(v.y-u.y)*t)
        }
        let result=NSBezierPath();result.move(to:a.point)
        for i in 1..<max(1,knots.count-1) {
            let u=knots[i-1],m=knots[i],v=knots[i+1]
            let available=hypot(m.x-u.x,m.y-u.y)
            let remaining=hypot(m.x-v.x,m.y-v.y)
            var radius=min(maxRadius,available*0.48,remaining*0.48)
            if i==1 {radius=min(radius,max(0,available-9))}
            if i==knots.count-2 {radius=min(radius,max(0,remaining-15))}
            result.line(to:toward(m,u,radius))
            result.curve(to:toward(m,v,radius),controlPoint1:toward(m,u,radius*0.44),controlPoint2:toward(m,v,radius*0.44))
        }
        result.line(to:b.point)
        return result
    }
    private static func lanePath(_ start:Pt,_ end:Pt,_ n:Pt,_ m:Pt,_ bounds:[Rect])->[Pt]? {
        let range=Rect(x:min(start.x,end.x),y:min(start.y,end.y),width:abs(start.x-end.x),height:abs(start.y-end.y))
        let nearby=bounds.filter{$0.intersects(range.insetBy(dx:-1,dy:-1))}
        func clear(_ points:[Pt])->Bool {
            for (p,q) in zip(points,points.dropFirst()) where nearby.contains(where:{blocked(p,q,$0)}) {return false}
            return true
        }
        let dx=end.x-start.x,dy=end.y-start.y
        if dx*n.x+dy*n.y>=0 && dx*m.x+dy*m.y<=0 {
            if (dx==0 || dy==0) && clear([start,end]) {return [start,end]}
            if n.x != 0 && m.y != 0 {
                let route=[start,Pt(x:end.x,y:start.y),end]
                if clear(route){return route}
            }else if n.y != 0 && m.x != 0 {
                let route=[start,Pt(x:start.x,y:end.y),end]
                if clear(route){return route}
            }else{
                let first=n.y != 0 ? Pt(x:start.x,y:range.midY):Pt(x:range.midX,y:start.y)
                let last=n.y != 0 ? Pt(x:end.x,y:range.midY):Pt(x:range.midX,y:end.y)
                let route=[start,first,last,end]
                if clear(route){return route}
            }
        }
        // The nearest clear row is usually enough. Grow the search only if
        // the row is blocked, including all blockers in the final check.
        for reach:CGFloat in [225,1000,CGFloat.infinity] {
            let search=reach.isFinite ? range.insetBy(dx:-reach,dy:-reach):Rect.infinite
            let blockers=bounds.filter{$0.intersects(search)}
            if let nodes=gridRoute(start,end,n,m,search,blockers) {return nodes}
            if blockers.contains(where:{$0.contains(start) || $0.contains(end)}){break}
        }
        return nil
    }
    private struct Step {
        let key:Int,cost:CGFloat,estimate:CGFloat
    }
    private static func gridRoute(_ start:Pt,_ end:Pt,_ n:Pt,_ m:Pt,_ search:Rect,_ obstacles:[Rect])->[Pt]? {
        var xx:Set<CGFloat>=[start.x,end.x],yy:Set<CGFloat>=[start.y,end.y]
        for box in obstacles {
            if start.x>box.minX && start.x<box.maxX && start.y>box.minY && start.y<box.maxY {return nil}
            if end.x>box.minX && end.x<box.maxX && end.y>box.minY && end.y<box.maxY {return nil}
            for x in [box.minX,box.maxX] where x>=search.minX && x<=search.maxX {xx.insert(x)}
            for y in [box.minY,box.maxY] where y>=search.minY && y<=search.maxY {yy.insert(y)}
        }
        let xs=xx.sorted(),ys=yy.sorted(),w=xs.count,h=ys.count
        // The search grid already contains every rectangle edge. Mark only
        // edges crossing open interiors, leaving travel along boundaries legal.
        // A long link spanning thousands of tables must not rescan every
        // rectangle at every A* expansion. Cap the temporary grid for extreme
        // imported layouts rather than allocating unbounded search buffers.
        guard w<=2_000_000/h else{return nil}
        var mask=[UInt8](repeating:0,count:w*h)
        func bound(_ a:[CGFloat],_ value:CGFloat,after:Bool)->Int {
            var lo=0,hi=a.count
            while lo<hi {
                let mid=(lo+hi)/2
                if a[mid]<value || (after && a[mid]==value){lo=mid+1}else{hi=mid}
            }
            return lo
        }
        for b in obstacles {
            let x0=bound(xs,b.minX,after:true),x1=bound(xs,b.maxX,after:false)
            let y0=bound(ys,b.minY,after:true),y1=bound(ys,b.maxY,after:false)
            if x0<x1 {
                for y in max(0,y0-1)..<min(h-1,y1) {
                    for x in x0..<x1 {mask[y*w+x] |= 2}
                }
            }
            if y0<y1 {
                for x in max(0,x0-1)..<min(w-1,x1) {
                    for y in y0..<y1 {mask[y*w+x] |= 1}
                }
            }
        }
        let source=ys.firstIndex(of:start.y)!*w+xs.firstIndex(of:start.x)!
        let goal=ys.firstIndex(of:end.y)!*w+xs.firstIndex(of:end.x)!
        func point(_ i:Int)->Pt{Pt(x:xs[i%w],y:ys[i/w])}
        // Key includes the incoming axis so an equal-distance alternative
        // with fewer bends remains available at the next junction.
        var pending=[Step](),distance=[CGFloat](repeating:.infinity,count:w*h*2)
        var previous=[Int](repeating:-1,count:w*h*2)
        func add(_ key:Int,_ g:CGFloat,_ parent:Int){
            guard g<distance[key] else{return}
            let at=point(key/2)
            distance[key]=g;previous[key]=parent
            pending.append(Step(key:key,cost:g,estimate:g+abs(end.x-at.x)+abs(end.y-at.y)))
            var i=pending.count-1
            while i>0 && pending[i].estimate<pending[(i-1)/2].estimate{
                pending.swapAt(i,(i-1)/2);i=(i-1)/2
            }
        }
        add(source*2+(n.y==0 ? 0:1),0,-1)
        while !pending.isEmpty {
            pending.swapAt(0,pending.count-1)
            let step=pending.removeLast()
            var i=0
            while 2*i+1<pending.count {
                var child=2*i+1
                if child+1<pending.count && pending[child+1].estimate<pending[child].estimate {child+=1}
                if pending[i].estimate<=pending[child].estimate {break}
                pending.swapAt(i,child);i=child
            }
            if distance[step.key]<step.cost {continue}
            let id=step.key/2
            if id==goal {
                var at=step.key,points=[Pt]()
                while at>=0 {points.append(point(at/2));at=previous[at]}
                return points.reversed()
            }
            let here=point(id),x=id%w,y=id/w
            for (u,v) in [(x-1,y),(x+1,y),(x,y-1),(x,y+1)] where u>=0 && v>=0 && u<w && v<h {
                let j=v*w+u,next=point(j),axis=x==u ? 1:0
                let dx=next.x-here.x,dy=next.y-here.y
                if (id==source && dx*n.x+dy*n.y<0) || (j==goal && dx*m.x+dy*m.y>0){continue}
                var g=step.cost+abs(dx)+abs(dy)
                if axis != step.key%2 {g+=42}
                if j==goal && (axis==0) != (m.y==0){g+=42}
                if g>=distance[2*j+axis]{continue}
                if mask[min(id,j)] & (axis==0 ? 1:2) != 0 {continue}
                add(2*j+axis,g,step.key)
            }
        }
        return nil
    }
    func prepareBridges(_ zoom:CGFloat,traffic:Bool=false) {
        guard bridgeScale != zoom || flowBridges != traffic else{return}
        flowBridges=traffic
        var wires=[WireBridges.Wire<Cell>]()
        for box in geometry {
            for (slot,source) in box.inputs.enumerated() {
                let key=Cell(box.id,slot)
                if let source,let path=routes[key] {wires.append(.init(key:key,source:source,path:path))}
            }
        }
        displayRoutes=WireBridges.build(wires,zoom:zoom,traffic:traffic)
        bridgeScale=zoom
    }
    func renderedPath(_ key:Cell)->NSBezierPath? {displayRoutes[key] ?? routes[key]}
    func draw(_ input:Cell,bright:Bool,tint:C?=nil,flowWidth:CGFloat?=nil,zoom:CGFloat=1){
        guard let p=renderedPath(input),let b=sockets[input] else{return}
        let ink=tint.map{bright ? ($0.blended(withFraction:0.22,of:.white) ?? $0):$0} ?? (bright ? Chrome.focus:Chrome.wire)
        let scale=max(0.28,zoom)
        let dashed=flowWidth == 0
        if let width=flowWidth {
            p.lineWidth=(dashed ? 0.95:width)/pow(scale,0.64)
        }else{p.lineWidth=bright ? 2.4:1.65}
        if dashed {p.setLineDash([3/scale,4/scale],count:2,phase:0)}
        ink.setStroke();p.lineCapStyle = .round;p.lineJoinStyle = .round;p.stroke()
        if dashed {p.setLineDash([],count:0,phase:0)}
        let h=NSBezierPath()
        let wing=max(4,p.lineWidth*0.88)
        h.move(to:b.out(7));h.line(to:b.out(15,-wing));h.line(to:b.out(15,wing));h.close()
        ink.setFill();h.fill()
    }
}
