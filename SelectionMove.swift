import AppKit

// One physical key press (including auto-repeat) is a single layout edit.
struct SelectionMove {
    let key:UInt16
    let revision:Int
    let tiles:Set<Int>,groups:Set<Int>,plots:Set<UUID>
}

extension Canvas {
    func endSelectionMove() {
        guard selectionMove != nil else{return}
        selectionMove=nil
        s.autosave()
    }

    // A focused cell is a cursor, never an edit to the layout or model.
    private func stepCell(_ current:Cell,dx:Int,dy:Int) {
        guard let t=s.sheet.at(current.id),t.inputRole != .text,
              let shape=s.plan.shapes[t.id],(0..<shape.count).contains(current.i),
              detail==nil || detail==t.id,detail != nil || !t.folded else{return}
        let flipped=t.axesFlipped==true
        let r=current.i/shape.c+(flipped ? dx:dy)
        let c=current.i%shape.c+(flipped ? dy:dx)
        var next=current
        if (0..<shape.r).contains(r),(0..<shape.c).contains(c),!t.isMasked(row:r,col:c) {
            next=Cell(t.id,r*shape.c+c)
        }
        if showsTableCard(current.id) {locate(next);return}
        if next != current {
            s.select(next)
        }

        // Reveal only the clipped portion, first in the table, then on the canvas.
        func adjustment(_ rect:Rect,in area:Rect)->Pt {
            Pt(x:min(0,rect.minX-area.minX)+max(0,rect.maxX-area.maxX),
               y:min(0,rect.minY-area.minY)+max(0,rect.maxY-area.maxY))
        }
        let v=viewport(t)
        let delta=adjustment(v.cell(at:next.i,in:t,shape:shape),in:v.body)
        if delta != .zero {scroll(t.id,to:Pt(x:v.offset.x+delta.x,y:v.offset.y+delta.y))}
        guard detail==nil else{return}
        let visible=viewport(t)
        let cell=visible.cell(at:next.i,in:t,shape:shape).intersection(visible.body)
        let shift=adjustment(screen(cell),in:workArea.insetBy(dx:12,dy:12))
        if shift != .zero {pan=Pt(x:pan.x-shift.x,y:pan.y-shift.y);needsDisplay=true}
    }

    func moveWithArrow(_ event:NSEvent)->Bool {
        guard drag==nil,window?.firstResponder === self,
              event.modifierFlags.intersection([.command,.control,.option]).isEmpty else{return false}
        let step:CGFloat=event.modifierFlags.contains(.shift) ? 10:1
        var dx:CGFloat=0,dy:CGFloat=0
        switch event.keyCode {
        case 123:dx = -step
        case 124:dx = step
        case 125:dy = step
        case 126:dy = -step
        default:return false
        }
        if let k=s.selected {
            stepCell(k,dx:Int(dx/step),dy:Int(dy/step))
            return true
        }
        guard detail==nil,!s.selectedTiles.isEmpty || !s.selectedPlots.isEmpty else{return false}
        let ids=s.selectedTiles,groups=s.selectedGroups,plots=s.selectedPlots
        // Never resume a held key on an unrelated selection or a replaced project.
        if event.isARepeat {
            guard let prior=selectionMove,prior.key==event.keyCode,
                  prior.revision==s.liveRevision,prior.tiles==ids,prior.groups==groups,
                  prior.plots==plots else{return true}
        }else{endSelectionMove()}

        // Keyboard alignment has no drop target. Keep the frame and membership
        // fixed, using the tightest permitted offset across the entire selection.
        var fixed=[Int:Rect]()
        for group in s.sheet.groups ?? [] where !groups.contains(group.id) && !ids.isDisjoint(with:group.members) {
            let frame=groupBox(group)
            fixed[group.id]=frame
            for id in group.members where ids.contains(id) {
                guard let tile=s.sheet.at(id) else{continue}
                let b=Self.paddedGroupRect(rect(tile))
                dx=max(min(0,frame.minX-b.minX),min(dx,max(0,frame.maxX-b.maxX)))
                dy=max(min(0,frame.minY-b.minY),min(dy,max(0,frame.maxY-b.maxY)))
            }
        }
        guard abs(dx)+abs(dy)>0.000001 else{return true}
        var next=s.sheet
        for i in next.tiles.indices where ids.contains(next.tiles[i].id) {
            next.tiles[i].x+=dx;next.tiles[i].y+=dy
            guard abs(next.tiles[i].x)<1e6,abs(next.tiles[i].y)<1e6 else{return true}
        }
        if var items=next.plots,!plots.isEmpty {
            for i in items.indices where plots.contains(items[i].id) {
                items[i].x+=dx;items[i].y+=dy
                guard abs(items[i].x)<1e6,abs(items[i].y)<1e6 else{return true}
            }
            next.plots=items
        }
        if !fixed.isEmpty,var frames=next.groups {
            for i in frames.indices {
                guard let old=fixed[frames[i].id] else{continue}
                let hull=frames[i].members.compactMap{next.at($0)}.map(rect).reduce(Rect.null){$0.union($1)}
                let pad=GroupMargins.fitting(Self.paddedGroupRect(hull),in:old)
                guard pad.valid else{return true}
                frames[i].margins=pad==GroupMargins() ? nil:pad
            }
            next.groups=frames
        }
        if !ids.isEmpty {s.stop()}
        if selectionMove==nil {s.remember()}
        s.sheet=next
        selectionMove=SelectionMove(key:event.keyCode,revision:s.liveRevision,tiles:ids,groups:groups,plots:plots)
        clearFlowHover();plotHover=nil
        alignPanes();needsDisplay=true
        return true
    }
}
