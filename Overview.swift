import AppKit

// Layout is measured in display points, before the canvas pan. Moving the
// viewport or updating training values can reuse the same group-level routes.
final class OverviewGraph {
    struct Card:Equatable {
        let id:Int, members:[Int], name:String, box:Rect, world:Rect
        // A large table remains an interactive table and uses its real box as
        // a routing obstacle while smaller neighbours become cards.
        var detailed=false

        // Both the overlay and the NSGlassEffectView use this projection.
        // Positions are in display points, before pan. The miniature has
        // independent width and height caps, so a uniform zoom cannot fit it.
        func surface(on board:Canvas)->(box:Rect,radius:CGFloat) {
            let corner=min(12,box.height*0.38)
            guard let motion=board.groupMotion else{return (box,corner)}
            let z=board.mag,remaining=1-motion.fit
            if !motion.changes(id) {
                // An unaffected card has a single glass surface. Interpolate
                // its two projected margins without fading its contents.
                guard let top=motion.commonCards[id] else{return (box,corner)}
                let w=box.width*remaining+top.box.width*motion.fit
                let h=box.height*remaining+top.box.height*motion.fit
                return (Rect(x:world.midX*z-w/2,y:world.midY*z-h/2,width:w,height:h),min(12,h*0.38))
            }
            if motion.fit==0 && z==motion.startZoom{return (box,corner)}
            let full=Rect(x:world.minX*z,y:world.minY*z,width:world.width*z,height:world.height*z)
            let dw=(box.width-world.width*motion.startZoom)*remaining
            let dh=(box.height-world.height*motion.startZoom)*remaining
            let radius=corner*remaining+(id>0 ? 23:19)*z*motion.fit
            return (full.insetBy(dx:-dw/2,dy:-dh/2),radius)
        }
    }
    struct Edge:Hashable {
        let source:Int, target:Int
    }
    var glassIDs=Set<Int>()
    private(set) var cards=[Card]()
    private(set) var detailedIDs=Set<Int>()
    private(set) var collapsedGroups=Set<Int>()
    private(set) var routes=[Edge:[Pt]]()
    private var edges=[Edge]()
    // Only the expense of drawing depends on the viewport. Keep the full
    // node/edge graph for selection and statistics, including offscreen tables.
    private var paintedEdges=[Edge]()
    private var covered=Rect.null
    private var artwork=[Edge:(line:NSBezierPath,arrow:NSBezierPath)]()
    private(set) var volumes=[Edge:FlowVolume]()
    private(set) var flowScale=FlowScale([FlowVolume]())
    private var flowHits=[Edge:CGPath]()
    private var measuring=false
    func flowHit(_ point:Pt)->Edge? {
        guard measuring,!cards.contains(where:{$0.box.contains(point)}) else{return nil}
        return paintedEdges.last{flowHits[$0]?.contains(point)==true}
    }
    private var senders=[Edge:Set<Int>]()
    private var lastModel:(String,Int,CGFloat)?
    private var fastPaths=false
    private var projectedZoom:CGFloat=1
    private struct Underlay {
        let project:String,revision:Int,scale:CGFloat,world:Rect,image:CGImage
    }
    private var underlay:Underlay?
    private var tableColors=[Int:C]()
    private var groupColors=[Int:C]()
    func tableInk(_ id:Int)->C? {tableColors[id]}
    // Resolve tint inheritance once per layout, not on every line and card.
    private func indexColors(_ sheet:Sheet) {
        tableColors.removeAll(keepingCapacity:true)
        groupColors.removeAll(keepingCapacity:true)
        for g in sheet.groups ?? [] {
            guard let c=CanvasColors.tint(g.tintID) else{continue}
            groupColors[g.id]=c
            for id in g.members {tableColors[id]=c}
        }
        for t in sheet.tiles where t.tintID != nil {tableColors[t.id]=CanvasColors.tint(t.tintID)}
    }

    func update(_ board:Canvas,at scale:Double?=nil,pan:Pt?=nil) {
        let sheet=board.s.sheet,zoom=scale ?? board.mag
        let offset=pan ?? board.pan
        let viewport=board.bounds.offsetBy(dx:-offset.x,dy:-offset.y)
        let key=board.modelOverviewKey
        if let cached=underlay, key?.0 != cached.project || key?.1 != cached.revision {underlay=nil}
        if let (project,revision)=key,let last=lastModel,
           project==last.0,revision==last.1,zoom==last.2,covered.contains(viewport){return}
        lastModel=key.map{($0.0,$0.1,zoom)}
        indexColors(sheet)
        let modelDense=board.model != nil && sheet.tiles.count>400
        var owner=[Int:Int](),nodes=[Card]()
        func add(_ id:Int,_ name:String,_ members:[Int],_ r:Rect) {
            // Single tables use negative IDs, so group IDs can never collide.
            for member in members {owner[member]=id}
            let limit=id>0 ? WorkspaceZoom.groupLimit(r):WorkspaceZoom.tableLimit(r)
            let full=id<0 && zoom>limit
            // At handoff both edges coincide with the original bounds. Only
            // introduce the compact title's padding as the user zooms further.
            let progress=min(1,max(0,(1-zoom/limit)*4))
            let inset=progress*progress*(3-2*progress)
            let width=min(WorkspaceZoom.cardWidth,max(id>0 ? min(109,zoom*1360):56,r.width*zoom*0.87))
            let height=min(WorkspaceZoom.cardHeight,max(17,r.height*zoom*0.68))
            let w=r.width*zoom*(1-inset)+(modelDense ? min(width,r.width*zoom):width)*inset
            let h=r.height*zoom*(1-inset)+(modelDense ? min(height,r.height*zoom):height)*inset
            let frame=Rect(x:r.midX*zoom-w/2,y:r.midY*zoom-h/2,width:w,height:h)
            nodes.append(Card(id:id,members:members,name:name,box:frame,world:r,detailed:full))
        }
        for group in sheet.groups ?? [] {
            let frame=board.groupBox(group)
            guard zoom<=WorkspaceZoom.groupLimit(frame) else{continue}
            add(group.id,group.name,group.members,frame)
        }
        for tile in sheet.tiles where owner[tile.id]==nil {
            add(-tile.id,tile.name,[tile.id],board.rect(tile))
        }
        // Fitting a tall stack of layers can reduce an entire group to a
        // few pixels across. Only widen the hit surfaces when their actual
        // vertical spans are disjoint. Keep centres, rows and camera intact.
        if board.model != nil,nodes.count>1,nodes.allSatisfy({$0.id>0}),
           nodes.contains(where:{$0.box.width<60}),(sheet.plots ?? []).isEmpty {
            let stack=nodes.sorted{$0.world.minY<$1.world.minY}
            if zip(stack,stack.dropFirst()).allSatisfy({$0.world.maxY<=$1.world.minY}) {
                for i in nodes.indices {
                    let c=nodes[i]
                    let w=max(60,c.box.width),h=min(c.box.height,c.world.height*zoom*0.9)
                    let box=Rect(x:c.box.midX-w/2,y:c.box.midY-h/2,width:w,height:h)
                    nodes[i]=Card(id:c.id,members:c.members,name:c.name,box:box,world:c.world)
                }
            }
        }
        // At very small scales a fixed minimum title width can cover its
        // neighbour. Limit only colliding cards, keeping their real centres.
        if !modelDense && zoom<0.18 {
            // Only the minimum title size can extend a card beyond its own
            // frame. Do not shrink its neighbour at that neighbour's handoff.
            // Bucket this test in display coordinates for large GGUF graphs.
            var nearby=[Cell:[Int]]()
            func bins(_ box:Rect,_ visit:(Cell)->Void){
                for y in Int(floor(box.minY/98))...Int(floor(box.maxY/98)){
                    for x in Int(floor(box.minX/194))...Int(floor(box.maxX/194)){visit(Cell(x,y))}
                }
            }
            // A plot remains at true size while its neighbours turn into cards.
            let charts=(sheet.plots ?? []).map(\.box)
            for i in nodes.indices {bins(nodes[i].box){nearby[$0,default:[]].append(i)}}
            for i in nodes.indices {
                let a=nodes[i],width=a.world.width*zoom,height=a.world.height*zoom
                if a.detailed || (a.box.width<=width && a.box.height<=height){continue}
                var w=a.box.width,h=a.box.height
                bins(a.box){bin in
                    for j in nearby[bin] ?? [] where j != i && a.box.intersects(nodes[j].box) {
                        let b=nodes[j]
                        let gapX=abs(a.world.midX-b.world.midX)-(a.world.width+b.world.width)/2
                        let gapY=abs(a.world.midY-b.world.midY)-(a.world.height+b.world.height)/2
                        if gapX>=0 && gapX>=gapY {w=min(w,width)}
                        else if gapY>=0 {h=min(h,height)}
                    }
                }
                if !charts.isEmpty {
                    let footprint=Rect(x:a.box.minX/zoom,y:a.box.minY/zoom,
                                       width:a.box.width/zoom,height:a.box.height/zoom)
                    for plot in charts where footprint.intersects(plot) {
                        if plot.maxX<=a.world.minX || plot.minX>=a.world.maxX {w=min(w,width)}
                        else if plot.maxY<=a.world.minY || plot.minY>=a.world.maxY {h=min(h,height)}
                    }
                }
                if w<a.box.width || h<a.box.height {
                    let box=a.box.insetBy(dx:(a.box.width-w)/2,dy:(a.box.height-h)/2)
                    nodes[i]=Card(id:a.id,members:a.members,name:a.name,box:box,world:a.world)
                }
            }
        }
        var unique=Set<Edge>(),links=[Edge]()
        let direct=modelDense && nodes.count>400 && board.traffic==nil && !board.pulses.collecting
        var slots=[Edge:Cell]()
        let flow=board.traffic
        let payload=board.pulses.collecting ? board.s.forwardTraffic:flow
        volumes.removeAll(keepingCapacity:true)
        senders.removeAll(keepingCapacity:true)
        for tile in sheet.tiles {
            guard let end=owner[tile.id] else{continue}
            for (slot,source) in tile.wires.enumerated(){
                guard let id=source,let start=owner[id],start != end else{continue}
                let key=Edge(source:start,target:end)
                if let packet=payload?.ports[Cell(tile.id,slot)]{
                    volumes[key,default:FlowVolume()].include(packet)
                }
                senders[key,default:[]].insert(id)
                if unique.insert(key).inserted {
                    links.append(key)
                    if direct {slots[key]=Cell(tile.id,slot)}
                }
            }
        }
        flowScale=FlowScale(volumes.values)
        let dense=nodes.count>180 && links.count>100
        guard cards != nodes || edges != links || fastPaths != direct || measuring != (flow != nil) || !covered.contains(viewport) else{return}
        covered=dense ? viewport.insetBy(dx:-180,dy:-180):.infinite
        measuring=flow != nil
        flowHits.removeAll(keepingCapacity:true)
        cards=nodes;edges=links;routes.removeAll(keepingCapacity:true)
        detailedIDs=Set(nodes.compactMap{$0.detailed ? -$0.id:nil})
        collapsedGroups=Set(nodes.compactMap{$0.id>0 ? $0.id:nil})
        let boxes=Dictionary(uniqueKeysWithValues:nodes.map{($0.id,$0.box)})
        fastPaths=direct
        projectedZoom=zoom
        if !direct || !collapsedGroups.isEmpty || zoom>0.08 {underlay=nil}
        if direct {
            // Reuse the same document-space routes as the full graph. Only
            // the endpoints need to follow the inset miniature outline.
            let paths=board.overviewWires()
            paintedEdges.removeAll(keepingCapacity:true)
            artwork.removeAll(keepingCapacity:true)
            let apron=covered.insetBy(dx:-32,dy:-32)
            for link in links {
                guard let a=boxes[link.source],let b=boxes[link.target] else{continue}
                let points:[Pt]
                if link.source<0,link.target<0,let key=slots[link],let path=paths[key],path.count>1 {
                    var line=path.map{Pt(x:$0.x*zoom,y:$0.y*zoom)}
                    // Extend into the inset between the full slot and the card.
                    func clamp(_ p:Pt,to r:Rect)->Pt {
                        Pt(x:min(r.maxX,max(r.minX,p.x)),y:min(r.maxY,max(r.minY,p.y)))
                    }
                    let start=clamp(line[0],to:a),end=clamp(line.last!,to:b)
                    if start != line[0]{line.insert(start,at:0)}
                    if end != line.last!{line.append(end)}
                    points=line
                }else{
                    // Several original wires may have become a single group edge.
                    points=Self.route(a,b,[],[],maxDetour:52)
                }
                var l=points[0].x,r=l,t=points[0].y,d=t
                for p in points {l=min(l,p.x);r=max(r,p.x);t=min(t,p.y);d=max(d,p.y)}
                guard zoom<=0.06 || apron.intersects(Rect(x:l-1,y:t-1,width:r-l+2,height:d-t+2)) else{continue}
                paintedEdges.append(link);routes[link]=points
            }
            return
        }
        let inset:CGFloat=zoom<0.1 ? 2:4
        let padded=boxes.mapValues{$0.insetBy(dx:-inset,dy:-inset)}
        var used=[(Pt,Pt)]()
        // For dense overviews, avoid scoring each candidate lane against
        // thousands of remote boxes. Index ALL blockers by layout position,
        // not by visibility, so a camera move never changes a path.
        let reach:CGFloat=52
        let apron=covered.insetBy(dx:-reach-40,dy:-reach-40)
        var bins=[Cell:[Int]]()
        func visit(_ r:Rect,_ action:(Cell)->Void){
            for y in Int(floor(r.minY/112))...Int(floor(r.maxY/112)){
                for x in Int(floor(r.minX/224))...Int(floor(r.maxX/224)){action(Cell(x,y))}
            }
        }
        if dense{
            for node in nodes{
                visit(padded[node.id]!){bins[$0,default:[]].append(node.id)}
            }
        }
        paintedEdges=dense ? links.filter{apron.intersects(boxes[$0.source]!.union(boxes[$0.target]!))}:links
        // Resolve destinations from top to bottom so later residuals can
        // reuse a trunk already routed to the start of the next layer.
        for link in paintedEdges.sorted(by:{boxes[$0.target]!.midY < boxes[$1.target]!.midY}) {
            let a=boxes[link.source]!,b=boxes[link.target]!
            var blockers=[Rect]()
            if dense {
                let region=a.union(b).insetBy(dx:-reach,dy:-reach)
                var seen:Set<Int>=[link.source,link.target]
                func consider(_ id:Int){
                    if seen.insert(id).inserted,let r=padded[id],r.intersects(region){blockers.append(r)}
                }
                if region.width*region.height>Double(nodes.count)*112*224 {
                    for node in nodes{consider(node.id)}
                }else{
                    visit(region){key in for id in bins[key] ?? [] {consider(id)}}
                }
            }else{
                blockers=nodes.compactMap{node in
                    node.id == link.source || node.id == link.target ? nil:padded[node.id]
                }
            }
            let route=Self.route(a,b,blockers,used,maxDetour:dense ? reach:nil)
            routes[link]=route
            if !dense {used.append(contentsOf:zip(route,route.dropFirst()))}
        }
        artwork=routes.mapValues{makeArtwork($0)}
        let wires=paintedEdges.compactMap{edge in
            artwork[edge].map{WireBridges.Wire(key:edge,source:edge.source,path:$0.line)}
        }
        for (edge,line) in WireBridges.build(wires,zoom:1,overview:true,traffic:measuring) {artwork[edge]?.line=line}
        if measuring {
            for (edge,art) in artwork {
                flowHits[edge]=art.line.cgPath.copy(strokingWithWidth:11,lineCap:.round,lineJoin:.round,miterLimit:1)
            }
        }
    }

    // Evaluate horizontal and vertical two-bend routes with rounded elbows.
    // Include both sides of each obstruction for long bypasses and residuals.
    private static func route(_ from:Rect,_ to:Rect,_ boxes:[Rect],_ used:[(Pt,Pt)],maxDetour:CGFloat?=nil)->[Pt] {
        var best=[Pt](),cost=CGFloat.infinity
        // If two bypasses leave the same port, continue their common stem
        // until the first branch instead of drawing two parallel rails.
        let exits=used.filter{from.insetBy(dx:-0.1,dy:-0.1).contains($0.0)}
        func score(_ points:[Pt]) {
            let branch=exits.contains{$0.0==points[0] && $0.1==points[1]}
            var amount:CGFloat = points.count==3 ? 45:CGFloat(points.count-2)*7
            for (p,q) in zip(points,points.dropFirst()) {
                amount+=abs(p.x-q.x)+abs(p.y-q.y)
                if amount>=cost{return}
                for block in boxes {
                    if WireLayout.blocked(p,q,block){amount+=10000;break}
                }
                if amount>=cost{return}
                for (a,b) in used {
                    if branch && (p==points[0] || p==points[1]) && (a==points[1] || b==points[1]) {continue}
                    if p.x==q.x && a.x==b.x && abs(a.x-p.x)<6 ||
                       p.y==q.y && a.y==b.y && abs(a.y-p.y)<6 {
                        let v=p.x==q.x
                        let lo=max(v ? min(p.y,q.y):min(p.x,q.x),v ? min(a.y,b.y):min(a.x,b.x))
                        let hi=min(v ? max(p.y,q.y):max(p.x,q.x),v ? max(a.y,b.y):max(a.x,b.x))
                        if hi-lo>2 {amount+=32+hi-lo}
                    }else if (p.x==q.x) != (a.x==b.x) {
                        let x=p.x==q.x ? p.x:a.x,y=p.x==q.x ? a.y:p.y
                        if min(p.x,q.x)-2<x && x<max(p.x,q.x)+2 && min(a.x,b.x)-2<x && x<max(a.x,b.x)+2 &&
                           min(p.y,q.y)-2<y && y<max(p.y,q.y)+2 && min(a.y,b.y)-2<y && y<max(a.y,b.y)+2 {
                            amount+=28
                        }
                    }
                }
                if amount>=cost{return}
            }
            if amount<cost {cost=amount;best=points}
        }
        for swap in [false,true] {
            func rect(_ b:Rect)->Rect {swap ? Rect(x:b.minY,y:b.minX,width:b.height,height:b.width):b}
            func pt(_ x:CGFloat,_ y:CGFloat)->Pt {swap ? Pt(x:y,y:x):Pt(x:x,y:y)}
            let a=rect(from),b=rect(to)
            let d:CGFloat=b.midY>a.midY ? 1:-1
            let ay=d>0 ? a.maxY:a.minY,by=d>0 ? b.minY:b.maxY
            let mid=(ay+by)/2
            if d*(by-ay)>0 && abs(a.midX-b.midX)<min(a.width,b.width)*0.35 {
                let x=(a.midX+b.midX)/2
                score([pt(x,ay),pt(x,by)])
            }
            let dir:CGFloat=b.midX>a.midX ? 1:-1
            let offset=abs(b.midX-a.midX)>24 ? dir:0
            let x1=a.midX+offset*max(0,a.width*0.22-2)
            let x2=b.midX-offset*max(0,b.width*0.22-2)
            if (dir>0 ? b.minX-x1:x1-b.maxX)>6 && d*(b.midY-ay)>6 {
                score([pt(x1,ay),pt(x1,b.midY),pt(dir>0 ? b.minX:b.maxX,b.midY)])
            }
            let keep:CGFloat=from.height<22 || to.height<22 ? 7:12
            let low=min(a.minY,b.minY),high=max(a.maxY,b.maxY)
            var lanes=[mid,low-keep,high+keep,low-keep-10,high+keep+10]
            for item in boxes {
                let r=rect(item)
                if r.maxX>=min(x1,x2) && r.minX<=max(x1,x2) {
                    lanes.append(r.minY-keep);lanes.append(r.maxY+keep)
                }
            }
            for exit in exits {lanes.append(swap ? exit.1.x:exit.1.y)}
            var seen=Set<CGFloat>()
            for y in lanes where seen.insert(y).inserted {
                if let reach=maxDetour, y<low-reach || y>high+reach{continue}
                let start=y>a.midY ? a.maxY:a.minY,end=y>b.midY ? b.maxY:b.minY
                guard (y-start)*(y-a.midY)>0,(y-end)*(y-b.midY)>0,
                      abs(y-start)>=4,abs(y-end)>=5 else{continue}
                let near=abs(x2-x1)<10
                let left=near ? a.midX:x1,right=near ? b.midX:x2
                guard abs(left-right)>=4 else{continue}
                score([pt(left,start),pt(left,y),pt(right,y),pt(right,end)])
            }
        }
        return best.isEmpty ? [Pt(x:from.midX,y:from.midY),Pt(x:to.midX,y:to.midY)]:best
    }

    private func makeArtwork(_ route:[Pt])->(line:NSBezierPath,arrow:NSBezierPath) {
        let path=NSBezierPath()
        path.move(to:route[0])
        func toward(_ a:Pt,_ b:Pt,_ amount:CGFloat)->Pt {
            let t=amount/max(0.001,hypot(b.x-a.x,b.y-a.y))
            return Pt(x:a.x+t*(b.x-a.x),y:a.y+t*(b.y-a.y))
        }
        for i in 1..<(route.count-1) {
            let a=route[i-1],p=route[i],b=route[i+1]
            let radius=min(10,hypot(a.x-p.x,a.y-p.y)*0.48,hypot(b.x-p.x,b.y-p.y)*0.48)
            path.line(to:toward(p,a,radius))
            path.curve(to:toward(p,b,radius),controlPoint1:toward(p,a,radius*0.40),controlPoint2:toward(p,b,radius*0.40))
        }
        let end=route.last!,prev=route[route.count-2]
        let length=min(5.8,0.68*hypot(end.x-prev.x,end.y-prev.y))
        let base=toward(end,prev,length),x=(end.y-base.y)*0.49,y=(base.x-end.x)*0.49
        path.line(to:toward(end,prev,length*0.55))
        path.lineJoinStyle = .round
        let arrow=NSBezierPath()
        arrow.move(to:end);arrow.line(to:Pt(x:base.x+x,y:base.y+y));arrow.line(to:Pt(x:base.x-x,y:base.y-y))
        arrow.close()
        return (path,arrow)
    }

    enum Pass {case normal,lower,upper,common}
    func draw(_ board:Canvas,prepared:Bool=false,pass:Pass = .normal) {
        // Project the last stable overview through the animated camera. No
        // label reflow or repeated routing while transitioning to the tables.
        if board.groupMotion==nil && !prepared {update(board)}
        let s=board.s
        var selection=s.selectedTiles
        if let id=s.focus {selection.insert(id)}
        let on=Set(cards.filter{$0.id>0 ? s.selectedGroups.contains($0.id):selection.contains(-$0.id)}.map(\.id))
        // Keep cached overview routes in their own coordinates. Let them
        // recede as the independently sized frames replace their anchors.
        let cg=NSGraphicsContext.current!.cgContext
        cg.saveGState()
        let wireAlpha:CGFloat=pass == .common ? 0:pass == .normal ? (board.groupMotion?.labelAlpha ?? 1):1
        if let motion=board.groupMotion,pass != .upper,wireAlpha>0,motion.fit>0 || board.mag != motion.startZoom {
            // Clip the aggregate arrows before their old sockets can intrude
            // into expanding cards. Do not reroute the graph per frame.
            if !fastPaths {
                let outside=CGMutablePath()
                outside.addRect(cg.boundingBoxOfClipPath.insetBy(dx:-2,dy:-2))
                for card in cards {
                    let surface=card.surface(on:board)
                    guard surface.box.offsetBy(dx:board.pan.x,dy:board.pan.y).intersects(board.bounds) else{continue}
                    outside.addRoundedRect(in:surface.box,cornerWidth:surface.radius,cornerHeight:surface.radius)
                }
                cg.addPath(outside);cg.clip(using:.evenOdd)
            }
            let ratio=CGFloat(board.mag)/motion.startZoom
            cg.scaleBy(x:ratio,y:ratio)
        }
        cg.setAlpha(wireAlpha)
        if fastPaths && wireAlpha>0 {
            if !drawUnderlay(cg,on:on) {
                drawProjectedWires(cg,on:on,zoom:projectedZoom)
            }
        }
        for active in [false,true] where wireAlpha>0 && !fastPaths {
            for edge in paintedEdges where active == (on.contains(edge.source) || on.contains(edge.target) || board.hoverGroupEdge==edge) {
                guard let art=artwork[edge] else{continue}
                let tint=edgeInk(edge,in:s.sheet)
                let ink=active ? (tint?.blended(withFraction:0.22,of:white) ?? Chrome.focus)
                    : (on.isEmpty ? tint ?? color(0x98989b):tint?.withAlphaComponent(0.32) ?? color(0x48484b))
                let width=measuring ? volumes[edge].map{flowScale.width($0,overview:true)}:nil
                art.line.lineWidth=width == 0 ? 0.9:width ?? (active ? 1.85:1.28)
                if width==0 {art.line.setLineDash([3,3],count:2,phase:0)}
                art.line.lineJoinStyle = .round
                ink.setStroke();art.line.stroke()
                if width==0 {art.line.setLineDash([],count:0,phase:0)}
                if board.pulses.collecting,(volumes[edge]?.cells ?? 0)>0 {
                    board.pulses.trace(art.line,source:edge.source,ink:ink)
                }
                ink.setFill();art.arrow.fill()
            }
        }
        cg.restoreGState()
        let z=board.mag
        func hit(_ rect:Rect,_ kind:Hit) {
            board.hits.append((Rect(x:rect.minX/z,y:rect.minY/z,width:rect.width/z,height:rect.height/z),kind))
        }
        var dots=[Rect](),weights=[Rect](),surfaces=[Rect]()
        let batch=fastPaths && board.model?.outputMode != .gradient && board.model?.outputMode != .recovery && board.groupMotion==nil && on.isEmpty && tableColors.isEmpty
        for card in cards {
            if pass != .normal,let motion=board.groupMotion,(motion.commonCards[card.id] != nil) != (pass == .common){continue}
            let b=card.surface(on:board).box,group=card.id>0
            let frame=b.offsetBy(dx:board.pan.x,dy:board.pan.y)
            guard frame.intersects(board.bounds) else{continue}
            board.pulses.exclude(frame)
            if card.detailed {continue}
            hit(b,group ? .group(card.id):.tile(-card.id))
            if fastPaths && !group && (card.box.width<34 || card.box.height<13) && !on.contains(card.id) {
                // These cards can only show the weight/activity stripe. Keep
                // the whole hit area and outline, without per-card text work.
                let weight=s.sheet.tiles[-card.id-1].op == .weight
                let pad=min(1.5,b.height*0.20)
                let mark=b.insetBy(dx:pad,dy:max(pad,(b.height-2.6)/2))
                if batch {
                    surfaces.append(b)
                    if weight {weights.append(mark)}else{dots.append(mark)}
                }else{
                    cg.setFillColor(Chrome.panel.cgColor);cg.fill(b)
                    let tint=board.model.flatMap{$0.measurements.overview(-card.id,$0)} ?? tableColors[-card.id]
                    cg.setFillColor(Chrome.overviewMark(weight:weight,tint:tint).cgColor);cg.fill(mark)
                }
                continue
            }
            if let btn=renderCard(card,board:board,selected:on.contains(card.id)) {
                hit(btn,.zoomGroup(card.id))
            }
        }
        if !surfaces.isEmpty {
            cg.setFillColor(Chrome.panel.cgColor);cg.fill(surfaces)
            cg.setFillColor(muted.cgColor);cg.fill(dots)
            cg.setFillColor(Chrome.weightMark.cgColor);cg.fill(weights)
        }
    }

    // Below title resolution, cache only the neutral wire layer. Cards,
    // selection and pointer targets stay live. The 6 MP cap is per endpoint.
    private func drawUnderlay(_ cg:CGContext,on:Set<Int>)->Bool {
        guard projectedZoom<=0.06,paintedEdges.count>600,collapsedGroups.isEmpty,
              on.isEmpty,let (project,revision,z)=lastModel,z==projectedZoom else{return false}
        if underlay==nil {
            var left=CGFloat.infinity,top=left,right = -left,bottom = -left
            for points in routes.values {
                for p in points {
                    left=min(left,p.x);top=min(top,p.y);right=max(right,p.x);bottom=max(bottom,p.y)
                }
            }
            let world=Rect(x:left/z-32,y:top/z-32,width:(right-left)/z+64,height:(bottom-top)/z+64)
            let scale=min(0.09,sqrt(6_000_000/(world.width*world.height)))
            guard scale>=z*1.25,world.width*scale<8192,world.height*scale<8192 else{return false}
            let w=Int(ceil(world.width*scale)),h=Int(ceil(world.height*scale))
            guard let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return false}
            ctx.scaleBy(x:scale/z,y:scale/z)
            ctx.translateBy(x:-world.minX*z,y:-world.minY*z)
            drawProjectedWires(ctx,on:on,zoom:z,stroke:19*z)
            guard let image=ctx.makeImage() else{return false}
            underlay=Underlay(project:project,revision:revision,scale:scale,world:world,image:image)
        }
        guard let cached=underlay else{return false}
        let box=Rect(x:cached.world.minX*z,y:cached.world.minY*z,
                     width:CGFloat(cached.image.width)*z/cached.scale,height:CGFloat(cached.image.height)*z/cached.scale)
        cg.draw(cached.image,in:box)
        return true
    }

    private func drawProjectedWires(_ cg:CGContext,on:Set<Int>,zoom:CGFloat,stroke:CGFloat?=nil) {
        let thin=stroke ?? min(1.2,max(0.55,zoom*12))
        cg.setLineJoin(.round);cg.setLineCap(.round)
        for active in [false,true] where !active || !on.isEmpty {
            var ink:C?
            cg.setLineWidth(active ? thin+0.6:thin)
            for edge in paintedEdges {
                let highlight=on.contains(edge.source) || on.contains(edge.target)
                guard active==highlight,let points=routes[edge] else{continue}
                let next=active ? Chrome.focus:tableColors[-edge.source] ?? groupColors[edge.source] ?? (on.isEmpty ? Chrome.wire:Chrome.panel)
                if ink != next {
                    ink=next;cg.setStrokeColor(next.cgColor)
                }
                // Separate strokes keep Core Graphics from intersecting
                // thousands of unrelated subpaths when expanding the join.
                cg.addLines(between:points)
                cg.strokePath()
                if active || zoom>=0.085,let p=points.last,
                   let q=points.dropLast().last(where:{hypot(p.x-$0.x,p.y-$0.y)>1.2}) {
                    let len=hypot(p.x-q.x,p.y-q.y)
                    let size=min(4.5,len*0.7,zoom*42)
                    let x=(p.x-q.x)*size/len,y=(p.y-q.y)*size/len
                    cg.setFillColor(next.cgColor)
                    cg.move(to:p)
                    cg.addLine(to:Pt(x:p.x-x-y*0.46,y:p.y-y+x*0.46))
                    cg.addLine(to:Pt(x:p.x-x+y*0.46,y:p.y-y-x*0.46))
                    cg.fillPath()
                }
            }
        }
    }

    // Aggregated edges with different source colors take the group color.
    func edgeInk(_ edge:Edge,in sheet:Sheet)->C? {
        let ids=senders[edge] ?? []
        if let first=ids.first {
            let tint=tableColors[first]
            if ids.allSatisfy({tableColors[$0]==tint}) {return tint}
        }
        return groupColors[edge.source]
    }
}
