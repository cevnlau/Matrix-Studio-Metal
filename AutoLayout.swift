import AppKit

// A snapshot of geometry only. The caller owns undo, persistence and the camera.
struct AutoLayout {
    let tiles:[Int:Pt],plots:[UUID:Pt],groups:[Int:Rect]
    let hasChanges:Bool

    func apply(to sheet:inout Sheet) {
        for i in sheet.tiles.indices {
            guard let p=tiles[sheet.tiles[i].id] else{continue}
            sheet.tiles[i].x=p.x
            sheet.tiles[i].y=p.y
        }
        for i in (sheet.plots ?? []).indices {
            guard let id=sheet.plots?[i].id,let p=plots[id] else{continue}
            sheet.plots?[i].x=p.x
            sheet.plots?[i].y=p.y
        }
    }
}

extension Canvas {
    func autoLayoutPlan()->AutoLayout? {
        let sheet=s.sheet,charts=sheet.plots ?? []
        guard !sheet.tiles.isEmpty || !charts.isEmpty else{return nil}
        let sizes=sheet.tiles.map{cardRect($0,plan:s.plan).size}
        let indices=Dictionary(uniqueKeysWithValues:sheet.tiles.indices.map{(sheet.tiles[$0].id,$0)})
        // Read sources in port order before collapsing groups. This also orders
        // peers whose only common consumer is outside their group.
        let parents=sheet.tiles.map{tile in tile.wires.compactMap{$0.flatMap{indices[$0]}}}
        let sources=Set(parents.joined())
        let stable=sheet.tiles.indices.sorted{sheet.tiles[$0].id<sheet.tiles[$1].id}
        var roots=[Int]()
        if let loss=s.plan.loss,let i=indices[loss]{roots.append(i)}
        roots += stable.filter{!sources.contains($0) && !parents[$0].isEmpty}
        for chart in charts {roots += chart.sources.compactMap{indices[$0]}}
        let order=FlowPacking.postorder(parents,roots:roots+stable)

        // Contract each group. A path can leave a group and return later:
        // put interleaved groups side by side on shared, real dependency rows
        // instead of breaking a wire to force an order on their frames.
        let groups=sheet.groups ?? []
        var owner=sheet.tiles.indices.map{$0+groups.count}
        for (slot,g) in groups.enumerated() {
            for id in g.members {
                guard let i=indices[id] else{return nil}
                owner[i]=slot
            }
        }
        var links=Array(repeating:[Int](),count:groups.count+sizes.count)
        for i in order {
            for p in parents[i] where owner[p] != owner[i]{links[owner[i]].append(owner[p])}
        }
        let components=FlowPacking.components(links)
        let clusters=Dictionary(grouping:order){components[owner[$0]]}
        var outer=[FlowPacking.Item](),slotFor=Array(repeating:0,count:sizes.count)
        var relative=Array(repeating:Pt.zero,count:sizes.count)
        var groupFrames=[Int:(slot:Int,box:Rect)]()
        var placed=Set<Int>()
        for i in order {
            let key=components[owner[i]]
            guard placed.insert(key).inserted,let members=clusters[key] else{continue}
            let slot=outer.count
            for j in members{slotFor[j]=slot}
            if members.count==1 && owner[i]>=groups.count {
                outer.append(FlowPacking.Item(size:sizes[i]))
                continue
            }
            let local=Dictionary(uniqueKeysWithValues:members.enumerated().map{($0.element,$0.offset)})
            let items=members.map{j in FlowPacking.Item(size:sizes[j],parents:parents[j].compactMap{local[$0]})}
            let packed=FlowPacking(items,withinGroup:true)
            let lanes=Dictionary(grouping:members){owner[$0]}
            var extent=Rect.null,used=Set<Int>()
            for j in members {
                let lane=owner[j]
                guard used.insert(lane).inserted,let ids=lanes[lane] else{continue}
                var hull=Rect.null
                for id in ids {
                    hull=hull.union(Rect(origin:packed.points[local[id]!],size:sizes[id]))
                }
                if lane<groups.count {
                    hull=Self.paddedGroupRect(hull)
                    hull=groups[lane].margins?.expanded(hull) ?? hull
                }
                let dx=(extent.isNull ? 0:extent.maxX+112)-hull.minX
                hull=hull.offsetBy(dx:dx,dy:0)
                extent=extent.union(hull)
                for id in ids {
                    let p=packed.points[local[id]!]
                    relative[id]=Pt(x:p.x+dx,y:p.y)
                }
                if lane<groups.count {groupFrames[groups[lane].id]=(slot,hull)}
            }
            for j in members{relative[j].y-=extent.minY}
            for lane in used where lane<groups.count {groupFrames[groups[lane].id]?.box.origin.y-=extent.minY}
            outer.append(FlowPacking.Item(size:extent.size))
        }
        for i in order {
            let target=slotFor[i]
            for p in parents[i] where slotFor[p] != target {outer[target].parents.append(slotFor[p])}
        }
        let firstPlot=outer.count
        for p in charts {
            outer.append(FlowPacking.Item(size:p.box.size,parents:p.sources.compactMap{indices[$0].map{slotFor[$0]}}))
        }
        let packed=FlowPacking(outer,withinGroup:false)
        // Keep the default origin close to the model navigator. Very large
        // custom margins may require using both sides of the document origin.
        let limit:CGFloat=model==nil ? 1e6:1e7
        let dx:CGFloat=packed.size.width>=limit ? -packed.size.width/2:0
        let dy:CGFloat=packed.size.height>=limit ? -packed.size.height/2:0
        let points=packed.points.map{Pt(x:$0.x+dx,y:$0.y+dy)}
        var tiles=[Int:Pt](),plots=[UUID:Pt](),frames=[Int:Rect](),changed=false
        for (i,t) in sheet.tiles.enumerated() {
            let origin=points[slotFor[i]],offset=relative[i]
            let p=Pt(x:origin.x+offset.x,y:origin.y+offset.y)
            guard abs(p.x)<limit,abs(p.y)<limit else{return nil}
            tiles[t.id]=p
            if t.x != p.x || t.y != p.y {changed=true}
        }
        for (i,plot) in charts.enumerated() {
            let p=points[firstPlot+i]
            guard abs(p.x)<1e6,abs(p.y)<1e6 else{return nil}
            plots[plot.id]=p
            if plot.box.origin != p {changed=true}
        }
        for (id,frame) in groupFrames {
            let p=points[frame.slot]
            frames[id]=frame.box.offsetBy(dx:p.x,dy:p.y)
        }
        return AutoLayout(tiles:tiles,plots:plots,groups:frames,hasChanges:changed)
    }
}

// Identical packing for a group's members and for the graph of groups, loose
// tables and plots. Only dimensions and port indices reach the graph solver.
private struct FlowPacking {
    struct Item {
        let size:CGSize
        var parents=[Int]()
    }
    let points:[Pt],size:CGSize

    // Iterative so even long recorded model traces don't consume the call stack.
    static func postorder(_ parents:[[Int]],roots:[Int])->[Int] {
        var seen=Array(repeating:false,count:parents.count)
        var cursor=Array(repeating:0,count:parents.count),order=[Int]()
        for root in roots where !seen[root] {
            var stack=[root]
            seen[root]=true
            while let v=stack.last {
                if cursor[v]==parents[v].count {
                    stack.removeLast()
                    order.append(v)
                }else{
                    let p=parents[v][cursor[v]]
                    cursor[v]+=1
                    if !seen[p]{seen[p]=true;stack.append(p)}
                }
            }
        }
        return order
    }

    // Kosaraju's second pass on the transposed group graph. Unused owner
    // slots don't appear in any cluster during placement.
    static func components(_ parents:[[Int]])->[Int] {
        let order=postorder(parents,roots:Array(parents.indices))
        var children=Array(repeating:[Int](),count:parents.count)
        for i in parents.indices {for p in parents[i]{children[p].append(i)}}
        var root=Array(repeating:-1,count:parents.count)
        for i in order.reversed() where root[i]<0 {
            root[i]=i
            var stack=[i]
            while let v=stack.popLast() {
                for w in children[v] where root[w]<0 {root[w]=i;stack.append(w)}
            }
        }
        return root
    }

    private static func layers(_ items:[Item])->[[Int]] {
        // Traverse all incoming edges, including repeated sources and skip
        // connections. Later consumers never pull a parent below an earlier one.
        let order=postorder(items.map(\.parents),roots:Array(items.indices))
        var rank=Array(repeating:0,count:items.count)
        for v in order {
            for p in items[v].parents {rank[v]=max(rank[v],rank[p]+1)}
        }
        var latest=Array(repeating:Int.max,count:items.count)
        for v in order.reversed() {
            if latest[v] != Int.max {rank[v]=latest[v]}
            for p in items[v].parents {latest[p]=min(latest[p],rank[v]-1)}
        }
        var rows=Array(repeating:[Int](),count:(rank.max() ?? 0)+1)
        for i in items.indices {rows[rank[i]].append(i)}
        return rows
    }

    private struct Row {
        var nodes=[Int]()
        var width:CGFloat=0,height:CGFloat=0
    }

    init(_ items:[Item],withinGroup:Bool) {
        let meanW=items.reduce(CGFloat(0)){$0+$1.size.width}/CGFloat(items.count)
        let meanH=items.reduce(CGFloat(0)){$0+$1.size.height}/CGFloat(items.count)
        let gapX:CGFloat=withinGroup ? 88:max(112,min(440,meanW*0.07))
        let gapY:CGFloat=withinGroup ? 56:max(80,min(280,meanH*0.06))
        // Each depth starts below the entire previous depth. Only very wide
        // sets of peers may wrap, always restarting at the left edge.
        let area=items.reduce(CGFloat(0)){$0+($1.size.width+gapX)*($1.size.height+gapY)}
        let widthLimit=max(6*(meanW+gapX),sqrt(area*1.75))
        var rows=[Row]()
        for layer in Self.layers(items) {
            var row=Row()
            for id in layer {
                let s=items[id].size
                if layer.count>8 && !row.nodes.isEmpty && row.width+gapX+s.width>widthLimit {
                    rows.append(row)
                    row=Row()
                }
                row.width+=s.width+(row.nodes.isEmpty ? 0:gapX)
                row.height=max(row.height,s.height)
                row.nodes.append(id)
            }
            if !row.nodes.isEmpty{rows.append(row)}
        }
        let width=rows.map(\.width).max() ?? 0
        var result=Array(repeating:Pt.zero,count:items.count),y:CGFloat=0
        for row in rows {
            var x=(width-row.width)/2
            for id in row.nodes {
                let s=items[id].size
                result[id]=Pt(x:x,y:y+(row.height-s.height)/2)
                x+=s.width+gapX
            }
            y+=row.height+gapY
        }
        points=result
        size=CGSize(width:width,height:max(0,y-gapY))
    }
}
