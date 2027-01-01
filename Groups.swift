import AppKit

struct TileGroup:Codable,Equatable {
    let id:Int
    var name:String
    var members:[Int]
    var tintID:String? = nil
    var margins:GroupMargins? = nil
    var skill:SkillInstance? = nil
}

extension Sheet {
    func parameterCount(in group:TileGroup)->Int{
        let members=Set(group.members)
        return tiles.reduce(0){$0+(members.contains($1.id) ? $1.parameterCount:0)}
    }
    func group(for id:Int)->TileGroup?{groups?.first{$0.members.contains(id)}}
    func validateGroups() throws {
        let available=Set(tiles.map(\.id))
        var used=Set<Int>(),ids=Set<Int>()
        for group in groups ?? []{
            guard group.margins?.valid != false,CanvasColors.isValid(group.tintID),group.id>0,group.id<1_000_000,ids.insert(group.id).inserted,
                  (1...48).contains(group.name.count),!group.members.isEmpty,
                  group.members.allSatisfy({available.contains($0) && used.insert($0).inserted}) else {
                throw Issue("存档中的编组名称或成员无效。")
            }
        }
    }
    mutating func pruneGroups(removing ids:Set<Int>){
        guard var next=groups else{return}
        for i in next.indices{next[i].members.removeAll{ids.contains($0)}}
        next.removeAll{candidate in candidate.members.isEmpty || (candidate.members.count==1 && groups?.first(where:{$0.id==candidate.id})?.members.count != 1)}
        groups=next.isEmpty ? nil:next
    }
}

extension Studio {
    // A layout operation does not need a forward pass or new gradient values.
    @discardableResult func makeGroup(_ name:String,ids:Set<Int>)->Bool {
        let members=ids
        guard members.count>=2, members.isSubset(of:Set(sheet.tiles.map(\.id))) else{return false}
        var groups=sheet.groups ?? []
        let next=max((groups.map(\.id).max() ?? 0)+1,(feed as? ModelGraph)?.layout.nextGroupID ?? 1)
        for i in groups.indices {groups[i].members.removeAll{members.contains($0)}}
        groups.removeAll{$0.members.isEmpty}
        let clean=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(48))
        groups.append(TileGroup(id:next,name:clean.isEmpty ? "组 \(next)":clean,members:members.sorted()))
        stop();remember();sheet.groups=groups;clearSelection()
        selectedTiles=members;activeGroup=next;note="";refresh();autosave()
        return true
    }
    func ungroup(_ group:TileGroup){
        stop();remember()
        sheet.pruneGroups(removing:Set(group.members))
        clearSelection();selectedTiles=Set(group.members);note="";refresh();autosave()
    }
    func groupDialog(_ ids:Set<Int>,renaming group:TileGroup?=nil){
        let isRename=group != nil
        let choose = !isRename && ids.count<2
        guard !choose || sheet.tiles.count>=2 else{tell("至少添加两张表才能建组");return}
        let defaultName = group?.name ?? "组 \(((sheet.groups ?? []).map(\.id).max() ?? 0)+1)"
        let form = GroupDialog(name:defaultName, renaming:isRename, initial:ids, choices:choose ? sheet.tiles:[])
        guard let result=form.present(in:window) else{return}
        if let group {
            guard result.name != group.name, let index=sheet.groups?.firstIndex(where:{$0.id==group.id}) else{return}
            stop();remember()
            sheet.groups?[index].name=result.name
            refresh();autosave()
        } else {
            makeGroup(result.name,ids:result.ids)
        }
    }
}

extension Canvas {
    func groupBox(_ group:TileGroup)->Rect{
        if let box=frozenGroups[group.id]{return box}
        let box=groupHull(group)
        let margin=resizePreview?.id==group.id ? resizePreview?.margins:group.margins
        return margin?.expanded(box) ?? box
    }
    func groupZoom(for box:Rect)->CGFloat {
        max(WorkspaceZoom.revealMinimum,min(1,(bounds.width-62)/box.width,(workArea.height-50)/box.height))
    }
    func focusGroup(_ group:TileGroup){
        let box=groupBox(group)
        guard !box.isNull else{return}
        detail=nil
        mag=groupZoom(for:box)
        pan=Pt(x:bounds.midX-box.midX*mag,y:workArea.midY-box.midY*mag)
        s.root.sync();needsDisplay=true
    }
    func drawOverviewLabels(){
        overviewGraph.draw(self,prepared:true)
    }
    func groupHeader(_ g:TileGroup)->Rect {
        Self.groupHeaderRect(groupBox(g))
    }
    static func groupHeaderRect(_ box:Rect)->Rect {
        return Rect(x:box.minX+9,y:box.minY+3,width:box.width-18,height:34)
    }
    func drawGroups(revealing:Set<Int>?=nil){
        for group in s.sheet.groups ?? []{
            if let revealing {if !revealing.contains(group.id){continue}}
            else if inOverview && overviewGraph.collapsedGroups.contains(group.id){continue}
            let box=groupBox(group)
            guard screen(box).intersects(bounds) else{continue}
            let on=s.selectedGroups.contains(group.id)
            let receiving = !frozenGroups.isEmpty && !s.selectedTiles.isSubset(of:group.members) && dropGroup(at:world(pointer))==group.id
            // The group is part of the layout, independent of selection and gradient overlays.
            let tint=CanvasColors.tint(group.tintID)
            let rim=receiving ? Chrome.link:on ? Chrome.focus:(tint?.withAlphaComponent(0.72) ?? color(0x606060))
            roundBox(box,23,.clear,rim,receiving ? 2.5/mag:on ? 1.6:1.1)
            let header=groupHeader(group)
            let details="\(group.members.count) 张表  ·  "+parameterLabel(model?.total(group.members) ?? s.sheet.parameterCount(in:group))
            let labelWidth=metricWidth(details,ui(12))
            let nameRect=Rect(x:header.minX+12,y:header.minY,width:header.width-36-labelWidth,height:header.height)
            txt(group.name,nameRect,ui(14,.semibold),tint ?? (on ? Chrome.link:white))
            let underline=Pt(x:header.minX+10,y:header.maxY)
            line(underline,Pt(x:header.maxX-10,y:underline.y),C.white.withAlphaComponent(0.09))
            metricText(details,header.insetBy(dx:12,dy:0),ui(12),muted,.right)
            hits.append((header,.group(group.id)))
            drawGroupHandles(group,box:box,selected:on && s.activeGroup==group.id)
        }
    }
    func groupActions(_ m:NSMenu,ids:Set<Int>,header:Int?=nil){
        let expanded=ids
        if let first=expanded.first,let g=s.sheet.group(for:first),Set(g.members)==expanded,(header ?? s.activeGroup)==g.id {
            if let source=g.skill?.id,model==nil,detail==nil {
                m.act("查看原始 Skill…",symbol:"square.stack.3d.up"){[weak self] in self?.s.showSkillPanel(source:source)}
            }
            m.act("重命名组…",symbol:"pencil"){self.s.groupDialog(expanded,renaming:g)}
            let item=CanvasColors.menu(g.tintID){[weak self] in self?.s.setTint($0,group:g.id)}
            item.title="组颜色"
            m.addItem(item)
            if g.margins != nil {m.act("恢复自动贴合",symbol:"arrow.counterclockwise"){self.s.setGroupMargins(GroupMargins(),for:g.id)}}
            m.act("取消编组",symbol:"square.stack.3d.up.slash"){self.s.ungroup(g)}
        }else{
            m.act("建组…",symbol:"square.stack.3d.up"){self.s.groupDialog(expanded)}
        }
        addSkillSave(to:m,ids:expanded)
        m.addItem(.separator())
    }
}
