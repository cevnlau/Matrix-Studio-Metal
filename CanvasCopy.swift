import AppKit

// A copy is a value snapshot. Only a change marker goes on the system
// pasteboard; the weights, strings and vocabulary stay in the current process.
struct CanvasFragment {
    let project:String
    let tiles:[Tile],groups:[TileGroup],words:[String],plots:[TablePlot]
    let box:Rect

    init?(_ board:Canvas,_ ids:Set<Int>) {
        let sheet=board.s.sheet
        project=board.s.liveProject
        tiles=sheet.tiles.filter{ids.contains($0.id)}
        plots=(sheet.plots ?? []).filter{board.s.selectedPlots.contains($0.id)}
        guard !tiles.isEmpty || !plots.isEmpty,tiles.count==ids.count else{return nil}
        groups=(sheet.groups ?? []).filter{board.s.selectedGroups.contains($0.id) && ids.isSuperset(of:$0.members)}
        words=tiles.contains{$0.inputRole != nil || $0.op.embedding || board.s.plan.ids.contains($0.id)} ? sheet.words:[]
        let tileBox=tiles.map(board.rect).reduce(Rect.null){$0.union($1)}
        let groupBox=groups.map(board.groupBox).reduce(tileBox){$0.union($1)}
        box=plots.reduce(groupBox){$0.union($1.box)}
    }

    func inserting(into studio:Studio,offset:Pt)throws->(sheet:Sheet,ids:Set<Int>,groups:Set<Int>,plots:Set<UUID>) {
        var next=studio.sheet
        guard next.tiles.count+tiles.count<=256 else{throw Issue("工程最多容纳 256 张表")}
        if !words.isEmpty && next.words != words {
            guard next.words.isEmpty && next.tiles.isEmpty else{throw Issue("词库与当前项目不一致")}
            next.words=words
        }
        let start=next.next
        let map=Dictionary(uniqueKeysWithValues:tiles.enumerated().map{($0.element.id,start+$0.offset)})
        let sameProject=project==studio.liveProject
        let originalIDs=Set(next.tiles.map(\.id))
        var copies=[Tile]()
        for source in tiles {
            let point=Pt(x:source.x+offset.x,y:source.y+offset.y)
            var tile=source.duplicated(map[source.id]!,at:point)
            tile.folded=source.folded
            tile.wires=source.wires.map { key in
                guard let key else{return nil}
                if let new=map[key]{return new}
                return sameProject && originalIDs.contains(key) ? key:nil
            }
            tile.remapReserved{key in map[key] ?? (sameProject && originalIDs.contains(key) ? key:nil)}
            // The model accepts a single active training objective. When copying
            // a complete loss, keep the duplicate as a pending node.
            if tile.op.loss && studio.plan.loss != nil && !tile.wires.contains(nil) {
                tile.wires[0]=nil
            }
            copies.append(tile)
        }
        next.tiles+=copies
        var newGroups=Set<Int>()
        if !groups.isEmpty {
            let groupStart=(next.groups ?? []).map(\.id).max() ?? 0
            var result=next.groups ?? []
            for (index,source) in groups.enumerated(){
                let members=source.members.compactMap{map[$0]}
                let id=groupStart+1+index
                result.append(TileGroup(id:id,name:String(source.name.prefix(45))+" 副本",members:members,
                                        tintID:source.tintID,margins:source.margins))
                newGroups.insert(id)
            }
            next.groups=result
        }
        var newPlots=Set<UUID>()
        for original in plots {
            var plot=original
            plot.id=UUID();plot.x+=offset.x;plot.y+=offset.y
            plot.sources=original.sources.compactMap { id in
                if let copy=map[id] {return copy}
                return sameProject && originalIDs.contains(id) ? id:nil
            }
            if next.plots==nil {next.plots=[]}
            next.plots?.append(plot);newPlots.insert(plot.id)
        }
        try next.checkPlots()
        return (next,Set(map.values),newGroups,newPlots)
    }
}

final class FragmentBoard {
    private let board:NSPasteboard
    private let isolated:Bool
    private var stored:CanvasFragment?
    private var stamp:Int?
    private static let type=NSPasteboard.PasteboardType("local.msm.personal.selection")
    init(isolated:Bool){
        self.isolated=isolated
        board=isolated ? .withUniqueName():.general
    }
    deinit{if isolated {board.releaseGlobally()}}
    var current:CanvasFragment?{
        guard stamp==board.changeCount else{stored=nil;return nil}
        return stored
    }
    func put(_ selection:CanvasFragment){
        board.clearContents()
        guard board.setData(Data(),forType:Self.type) else{return}
        stored=selection;stamp=board.changeCount
    }
}

extension Canvas {
    // AppKit may deliver copy:/paste: directly, bypassing Canvas.keyDown.
    // Paged model tables contain display records, not editable project data.
    var canCopyTiles:Bool {model==nil && detail==nil && drag==nil && (!s.selectedTiles.isEmpty || !s.selectedPlots.isEmpty)}
    var canPasteTiles:Bool {model==nil && detail==nil && drag==nil && fragmentBoard.current != nil}

    // Standard selector names allow AppKit to dispatch to the active text
    // editor instead of the canvas whenever a text field has focus.
    @objc(copy:) func copyTiles(_ sender:Any?) {
        guard canCopyTiles,let f=CanvasFragment(self,s.selectedTiles) else{return}
        fragmentBoard.put(f)
    }
    @objc(paste:) func pasteTiles(_ sender:Any?) {
        guard canPasteTiles,let f=fragmentBoard.current else{return}
        stopGroupMotion()
        insertCopies(f,offset:pasteOffset(f),drop:nil)
    }
    func handleCopyKey(_ event:NSEvent)->Bool {
        let flags=event.modifierFlags.intersection([.control,.command,.shift,.option])
        guard flags == .command || flags == .control else{return false}
        switch event.charactersIgnoringModifiers?.lowercased(){
        case "a","\u{01}":selectAll(nil)
        case "c","\u{03}":copyTiles(nil)
        case "v","\u{16}":pasteTiles(nil)
        default:return false
        }
        return true
    }

    // Place the entire fragment together. A repeated paste finds a new vacant
    // slot; the camera pans only if needed and never changes magnification.
    private func pasteOffset(_ fragment:CanvasFragment)->Pt {
        let box=fragment.box
        let viewport=Rect(origin:world(.zero),size:NSSize(width:workArea.width/mag,height:workArea.height/mag))
        let center=Pt(x:viewport.midX-box.width/2,y:viewport.midY-box.height/2)
        let here=fragment.project==s.liveProject && viewport.intersects(box)
        let anchor=here ? box.origin:center
        let occupied=s.sheet.tiles.map(rect)+(s.sheet.groups ?? []).map(groupBox)+(s.sheet.plots ?? []).map(\.box)
        var points=[anchor]
        for r in occupied {
            points += [Pt(x:r.maxX+56,y:anchor.y),Pt(x:anchor.x,y:r.maxY+52),
                       Pt(x:r.minX-box.width-56,y:anchor.y),Pt(x:anchor.x,y:r.minY-box.height-52)]
        }
        var nearest=center,best=CGFloat.infinity
        for point in points {
            let candidate=Rect(origin:point,size:box.size)
            let padded=candidate.insetBy(dx:-25,dy:-20)
            if occupied.contains(where:{padded.intersects($0)}) {continue}
            let cost=hypot(point.x-anchor.x,point.y-anchor.y)+(viewport.contains(candidate) ? 0:viewport.width)
            if cost<best {best=cost;nearest=point}
        }
        return Pt(x:nearest.x-box.minX,y:nearest.y-box.minY)
    }

    func dropCopies(_ ids:Set<Int>) {
        guard let fragment=CanvasFragment(self,ids) else{return}
        let delta=Pt(x:(pointer.x-origin.x)/mag,y:(pointer.y-origin.y)/mag)
        insertCopies(fragment,offset:delta,drop:world(pointer))
    }
    private func insertCopies(_ f:CanvasFragment,offset:Pt,drop:Pt?) {
        guard !s.editPending else{s.tell("表格正在更新，请稍后再复制到工作区");return}
        do {
            let copy=try f.inserting(into:s,offset:offset)
            // Duplicating disconnected branches preserves existing validation
            // history, schedule and weights. Only a new objective changes these.
            let plan=try copy.sheet.plan()
            if copy.ids.isEmpty {
                s.editPlots{$0=copy.sheet.plots ?? []}
            }else if plan.loss==s.plan.loss {
                let (_,frame)=try s.engine.run(copy.sheet,plan)
                s.stop();s.remember();s.clearSelection();s.note=""
                s.update(copy.sheet,plan,frame,true)
            }else{
                try s.apply(copy.sheet)
            }
            if let point=drop,!copy.ids.isEmpty,f.groups.isEmpty,dropGroup(at:point) != nil{
                commitMembers(copy.ids,at:point)
            }
            s.selectedTiles=copy.ids
            s.selectedGroups=copy.groups;s.selectedPlots=copy.plots
            if copy.ids.count==1 {s.focus=copy.ids.first}
            for id in copy.ids {offsets[id]=nil}
            if drop==nil {
                let b=screen(f.box.offsetBy(dx:offset.x,dy:offset.y))
                if !workArea.insetBy(dx:8,dy:8).contains(b) {
                    pan=Pt(x:pan.x+workArea.midX-b.midX,y:pan.y+workArea.midY-b.midY)
                }
            }
            s.refresh();s.autosave()
        }catch{s.tell(error.localizedDescription)}
    }

    // A live outline keeps the model, undo stack and wired data unchanged
    // until the drag is committed. Escape only removes this overlay.
    func drawCopyPreview(){
        let dx=pointer.x-origin.x,dy=pointer.y-origin.y,ids=s.selectedTiles
        func ghost(_ box:Rect,_ title:String,group:Bool=false){
            let b=box.offsetBy(dx:dx,dy:dy)
            guard b.intersects(bounds) else{return}
            roundBox(b,min(15,b.height/3),Chrome.action.withAlphaComponent(group ? 0.12:0.4),Chrome.link,1.15)
            if b.width>65,b.height>20 {
                txt(title,Rect(x:b.minX+10,y:b.minY+1,width:b.width-20,height:min(31,b.height-2)),ui(12,.semibold),.white)
            }
        }
        if inOverview {
            for card in overviewGraph.cards where card.id>0 ? s.selectedGroups.contains(card.id):ids.contains(-card.id) {
                ghost(card.box.offsetBy(dx:pan.x,dy:pan.y),card.name)
            }
        }else{
            for group in s.sheet.groups ?? [] where s.selectedGroups.contains(group.id){
                ghost(screen(groupBox(group)),group.name,group:true)
            }
            for t in s.sheet.tiles where ids.contains(t.id){ghost(screen(rect(t)),t.name)}
        }
        for plot in s.sheet.plots ?? [] where s.selectedPlots.contains(plot.id) {
            ghost(screen(plot.box),plot.kind.label)
        }
        let dot=Rect(x:pointer.x+9,y:pointer.y+8,width:17,height:17)
        roundBox(dot,8.5,Chrome.action,Chrome.link)
        txt("+",dot,ui(14,.semibold),.white,.center)
    }
}
