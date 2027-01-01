import AppKit

// Screen-space guides are painted last and have no hit regions. One diagonal
// target lights the two adjacent edges, never an unrelated edge.
struct SelectionEdges {
    enum Edge:Int {case left,right,top,bottom}
    let area:Rect
    let unit:CGFloat
    let length:CGFloat
    private(set) var bars=[(side:Edge,box:Rect)]()
    private struct Position:Hashable {let side:Edge;let start:CGFloat}
    private var positions=Set<Position>()

    init(_ area:Rect,unit:CGFloat=1,length:CGFloat=74){
        self.area=area;self.unit=unit;self.length=length
    }

    mutating func mark(_ target:Rect){
        guard !target.isEmpty,!area.isEmpty,!area.intersects(target) else{return}
        if target.maxX<=area.minX {add(.left,target.midY)}
        if target.minX>=area.maxX {add(.right,target.midY)}
        if target.maxY<=area.minY {add(.top,target.midX)}
        if target.minY>=area.maxY {add(.bottom,target.midX)}
    }

    private mutating func add(_ edge:Edge,_ center:CGFloat) {
        let vertical=edge == .left || edge == .right
        let width=3*unit,pad=2*unit
        let inset=min((vertical ? area.height:area.width)*0.2,9*unit)
        let start=(vertical ? area.minY:area.minX)+inset
        let end=(vertical ? area.maxY:area.maxX)-inset
        let span=min(length*unit,end-start)
        let pos=min(end-span,max(start,center-span/2))
        // Many cells in a long row/column project to the very same stripe.
        guard positions.insert(Position(side:edge,start:pos)).inserted else{return}
        if vertical {
            let x=edge == .left ? area.minX+pad:area.maxX-pad-width
            bars.append((edge,Rect(x:x,y:pos,width:width,height:span)))
        }else{
            let y=edge == .top ? area.minY+pad:area.maxY-pad-width
            bars.append((edge,Rect(x:pos,y:y,width:span,height:width)))
        }
    }

    // Coalesce adjacent markers for dense selections. Do not build a layer
    // or start a timer per selected card.
    mutating func merge() {
        guard bars.count>1 else{return}
        bars.sort { a,b in
            if a.side != b.side {return a.side.rawValue<b.side.rawValue}
            return a.side == .left || a.side == .right ? a.box.minY<b.box.minY:a.box.minX<b.box.minX
        }
        let entries=bars
        bars=[]
        for item in entries {
            if let previous=bars.last,previous.side==item.side,
               previous.box.insetBy(dx:-4*unit,dy:-4*unit).intersects(item.box) {
                bars[bars.count-1].box=previous.box.union(item.box)
            }else{bars.append(item)}
        }
    }
    func draw(){
        for (_,box) in bars {
            roundBox(box.insetBy(dx:-2*unit,dy:-2*unit),3.5*unit,Chrome.focus.withAlphaComponent(0.23))
            roundBox(box,1.5*unit,Chrome.link,Chrome.pausedAction,0.7*unit)
        }
    }
}

extension Canvas {
    func selectionEdges()->SelectionEdges {
        // The floating controls are inset from the actual window edge.
        var result=SelectionEdges(bounds)
        guard detail==nil else{return result}
        var ids=s.selectedTiles
        ids.formUnion(s.highlightedIndices.keys)
        if let id=hoveredSource?.id {ids.insert(id)}
        guard !ids.isEmpty || !s.selectedPlots.isEmpty else{return result}
        if inOverview || groupMotion?.detailAlpha==0 {
            for card in overviewGraph.cards where !card.detailed && !ids.isDisjoint(with:card.members) {
                result.mark(card.surface(on:self).box.offsetBy(dx:pan.x,dy:pan.y))
            }
            ids.formIntersection(overviewGraph.detailedIDs)
        }
        if !ids.isEmpty {
            for group in s.sheet.groups ?? [] where s.selectedGroups.contains(group.id) {
                result.mark(screen(groupBox(group)))
                ids.subtract(group.members)
            }
            for tile in s.sheet.tiles where ids.contains(tile.id) {
                let box=screen(rect(tile))
                if !bounds.intersects(box) {result.mark(box);continue}
                guard !bounds.contains(box),!tile.folded,tile.inputRole != .text,
                      s.highlightedIndices[tile.id] != nil || hoveredSource?.id==tile.id,
                      let shape=s.plan.shapes[tile.id] else{continue}
                let v=viewport(tile)
                // A table may still be visible after the selected cell or its
                // internal scroll cue has crossed the edge of the window.
                var local=cellGuides(v)
                forEachHighlight(tile,v,shape) { r in
                    let clipped=r.intersection(v.body)
                    if clipped.isEmpty {local.mark(r)}
                    else {result.mark(screen(clipped))}
                }
                for bar in local.bars {result.mark(screen(bar.box))}
            }
        }
        for plot in s.sheet.plots ?? [] where s.selectedPlots.contains(plot.id) {
            result.mark(screen(visiblePlot(plot).box))
        }
        result.merge()
        return result
    }
    func paintSelectionEdges(){
        guard let motion=groupMotion,let cg=NSGraphicsContext.current?.cgContext else{selectionEdges().draw();return}
        let alpha=max(motion.detailAlpha,motion.labelAlpha)
        guard alpha>0 else{return}
        cg.saveGState()
        cg.setAlpha(alpha)
        selectionEdges().draw()
        cg.restoreGState()
    }

    private func forEachHighlight(_ t:Tile,_ v:TableViewport,_ shape:Shape,_ body:(Rect)->Void) {
        func visit(_ i:Int) {
            guard (0..<shape.count).contains(i),!t.isMasked(row:i/shape.c,col:i%shape.c) else{return}
            body(v.cell(at:i,in:t,shape:shape))
        }
        for i in s.highlightedIndices[t.id] ?? [] {visit(i)}
        if let k=hoveredSource,k.id==t.id {visit(k.i)}
    }
    private func cellGuides(_ v:TableViewport)->SelectionEdges {
        let z=detail==nil ? mag:1
        return SelectionEdges(v.body,unit:min(1.6,1/z),length:34)
    }
    func cellEdges(_ t:Tile,_ v:TableViewport,_ shape:Shape)->SelectionEdges {
        var result=cellGuides(v)
        guard v.limit != .zero else{return result}
        forEachHighlight(t,v,shape) {result.mark($0)}
        result.merge()
        return result
    }
    func paintCellEdge(_ t:Tile,_ v:TableViewport,_ shape:Shape) {
        guard s.highlightedIndices[t.id] != nil || hoveredSource?.id==t.id else{return}
        cellEdges(t,v,shape).draw()
    }
}
