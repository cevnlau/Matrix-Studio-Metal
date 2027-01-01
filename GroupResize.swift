import AppKit

// Nonnegative extra space around the live member bounds, in canvas points.
struct GroupMargins:Codable,Equatable {
    var left=0.0,top=0.0,right=0.0,bottom=0.0
    var valid:Bool{[left,top,right,bottom].allSatisfy{(0...100000).contains($0)}}
    static func fitting(_ box:Rect,in old:Rect)->GroupMargins {
        GroupMargins(left:max(0,box.minX-old.minX),top:max(0,box.minY-old.minY),
                     right:max(0,old.maxX-box.maxX),bottom:max(0,old.maxY-box.maxY))
    }
    func expanded(_ box:Rect)->Rect {
        Rect(x:box.minX-left,y:box.minY-top,width:box.width+left+right,height:box.height+top+bottom)
    }
    func resized(x:Int,y:Int,dx:Double,dy:Double)->Self {
        var next=self
        func clamp(_ v:Double)->Double{min(100000,max(0,v))}
        if x<0 {next.left=clamp(left-dx)}
        if x>0 {next.right=clamp(right+dx)}
        if y<0 {next.top=clamp(top-dy)}
        if y>0 {next.bottom=clamp(bottom+dy)}
        return next
    }
}
extension Studio {
    func setGroupMargins(_ next:GroupMargins,for id:Int) {
        guard next.valid,let index=sheet.groups?.firstIndex(where:{$0.id==id}),
              sheet.groups?[index].margins ?? GroupMargins() != next else{return}
        stop();remember()
        sheet.groups?[index].margins=next == GroupMargins() ? nil:next
        refresh();autosave()
    }
}
extension Canvas {
    func drawGroupHandles(_ g:TileGroup,box b:Rect,selected:Bool) {
        guard selected,detail==nil,!overviewGraph.collapsedGroups.contains(g.id) || !inOverview else{return}
        let radius=min(6.5,max(2,3.5/mag))
        for x in -1...1 { for y in -1...1 where x != 0 || y != 0 {
            let dx=x != 0 && y != 0 ? 6.0:0
            let p=Pt(x:b.midX+Double(x)*(b.width/2-dx),y:b.midY+Double(y)*(b.height/2-dx))
            let mark=Rect(x:p.x-radius,y:p.y-radius,width:2*radius,height:2*radius)
            roundBox(mark,radius*0.59,Chrome.background,Chrome.focus,max(0.85,1.4/mag))
            let reach=max(radius,8/mag)
            let hitBox=Rect(x:p.x-reach,y:p.y-reach,width:2*reach,height:2*reach)
            hits.append((hitBox,.resize(g.id,x,y)))
        }}
    }
}

extension Canvas {
    func groupHull(_ group:TileGroup)->Rect {
        let tiles=s.sheet.tiles
        let hull=group.members.compactMap{ id -> Tile? in
            if model != nil,tiles.indices.contains(id-1),tiles[id-1].id==id{return tiles[id-1]}
            return s.sheet.at(id)
        }.map(rect).reduce(Rect.null){$0.union($1)}
        return Self.paddedGroupRect(hull)
    }
    static func paddedGroupRect(_ hull:Rect)->Rect {
        return Rect(x:hull.minX-14,y:hull.minY-44,width:hull.width+28,height:hull.height+58)
    }

    // Dragging a member must not pull the old boundary along with the pointer.
    func captureGroupFrames(){
        guard !inOverview else{return}
        let fixed=(s.sheet.groups ?? []).filter{!s.selectedGroups.contains($0.id)}
        if !s.selectedGroups.isEmpty && !fixed.contains(where:{!s.selectedTiles.isDisjoint(with:$0.members)}) {return}
        let boxes=fixed.map{($0.id,groupBox($0))}
        frozenGroups=Dictionary(uniqueKeysWithValues:boxes)
    }
    func dropGroup(at p:Pt)->Int? {
        (s.sheet.groups ?? []).reversed().first{frozenGroups[$0.id]?.contains(p)==true}?.id
    }
    func commitMembers(_ ids:Set<Int>,at p:Pt){
        guard !frozenGroups.isEmpty,var groups=s.sheet.groups else{return}
        let sources=groups.filter{frozenGroups[$0.id] != nil && !ids.isDisjoint(with:$0.members)}
        let destination=dropGroup(at:p)
        // Several independent origins must not all join the group underneath
        // the pointer. Only detach members that actually leave their frame.
        let mixed = !s.selectedGroups.isEmpty || sources.count>1
        var leaving=ids
        if mixed {
            leaving=[]
            for g in sources {
                guard let frame=frozenGroups[g.id] else{continue}
                for id in g.members where ids.contains(id) {
                    if let t=s.sheet.at(id),!frame.contains(Self.paddedGroupRect(rect(t))) {leaving.insert(id)}
                }
            }
        }else if let id=destination,let frame=frozenGroups[id],sources.first?.id==id {
            // Keep the grab free until release so the cursor can cross the
            // edge. Inside, fit the selected block with one shared correction.
            let cards=ids.compactMap{s.sheet.at($0)}.map(rect)
            let block=Self.paddedGroupRect(cards.reduce(Rect.null){$0.union($1)})
            if block.width<=frame.width+0.00001 && block.height<=frame.height+0.00001 {
                let dx=max(frame.minX-block.minX,min(0,frame.maxX-block.maxX))
                let dy=max(frame.minY-block.minY,min(0,frame.maxY-block.maxY))
                if dx != 0 || dy != 0 {
                    for i in s.sheet.tiles.indices where ids.contains(s.sheet.tiles[i].id) {
                        s.sheet.tiles[i].x+=dx;s.sheet.tiles[i].y+=dy
                    }
                }
            }
        }
        for i in groups.indices {
            let before=groups[i]
            guard let old=frozenGroups[before.id] else{continue}
            if !mixed && destination==before.id {
                groups[i].members += ids.subtracting(before.members).sorted()
            } else {
                guard !leaving.isDisjoint(with:before.members) else{continue}
                groups[i].members.removeAll{leaving.contains($0)}
            }
            guard !groups[i].members.isEmpty else{continue}
            // Keep the floor stationary during an internal move. Preserve space
            // vacated by departing tiles so that they may be dragged back in.
            let box=groupHull(groups[i])
            let pad=GroupMargins.fitting(box,in:old)
            groups[i].margins=pad.valid && pad != GroupMargins() ? pad:nil
        }
        groups.removeAll{$0.members.isEmpty}
        s.sheet.groups=groups.isEmpty ? nil:groups
    }
}
