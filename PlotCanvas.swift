import AppKit

enum PlotHit {case move,resize,link,menu,source(Int),point(Cell)}
struct PlotDrag {
    let original:TablePlot
    var preview:TablePlot
}
extension TablePlot {
    func sourcePin(_ i:Int)->Pt {
        Pt(x:x,y:y+46+Double(i+1)*(height-64)/Double(sources.count+2))
    }
    var addPin:Pt {sourcePin(sources.count)}
    static let palette=[0xb79aff,0x69d6ce,0xf6b87e,0x84bfff,0xf19eb5,0xb9d88d,0xe5d395,0xd1cedf].map(color)
}

extension Canvas {
    func visiblePlot(_ p:TablePlot)->TablePlot {
        if let drag=plotDrag,drag.original.id==p.id{return drag.preview}
        if plotTranslation != .zero && s.selectedPlots.contains(p.id) {
            var result=p
            result.x+=plotTranslation.x;result.y+=plotTranslation.y
            return result
        }
        return p
    }
    func linkable(_ p:Pt)->Int? {
        let id:Int
        switch hit(p){
        case let .port(i,-1),let .tile(i),let .axes(i),let .fold(i),let .more(i):id=i
        case let .cell(cell):id=cell.id
        default:return nil
        }
        guard let tile=s.sheet.at(id),tile.inputRole != .text,tile.inputRole != .vocabulary else{return nil}
        return id
    }
    func drawPlotLink(_ from:Socket,_ end:Pt,_ ink:C,preview:Bool=false){
        let path=WireLayout.direct(from,Socket(point:end,normal:Pt(x:-1,y:0)))
        let scale=max(0.27,mag)
        path.setLineDash([4.5/scale,4/scale],count:2,phase:0)
        path.lineCapStyle = .round
        path.lineWidth=(preview ? 1.8:1.45)/scale
        ink.withAlphaComponent(preview ? 1:0.85).setStroke()
        path.stroke()
    }
    // Take the dashed tap from the facing edge. A computational output
    // socket may be on the bottom edge and lead straight behind its own card.
    func chartSocket(_ t:Tile,to p:TablePlot)->Socket {
        let b=rect(t)
        if p.x>=b.maxX {
            return Socket(point:Pt(x:b.maxX,y:b.midY),normal:Pt(x:1,y:0))
        }
        let normal:Pt=p.y>=b.maxY ? Pt(x:0,y:1):p.box.maxY<=b.minY ? Pt(x:0,y:-1):Pt(x:-1,y:0)
        return Socket(point:Pt(x:b.midX+normal.x*b.width/2,y:b.midY+normal.y*b.height/2),normal:normal)
    }
    func drawPlotWires(){
        for raw in s.sheet.plots ?? [] {
            let plot=visiblePlot(raw)
            for (i,src) in plot.sources.enumerated(){
                guard let tile=s.sheet.at(src) else{continue}
                var socket=chartSocket(tile,to:plot)
                if inOverview || groupMotion?.detailAlpha==0,let card=overviewGraph.cards.first(where:{$0.members.contains(src)}) {
                    let b=card.surface(on:self).box
                    socket=Socket(point:Pt(x:b.maxX/mag,y:b.midY/mag),normal:Pt(x:1,y:0))
                }
                drawPlotLink(socket,plot.sourcePin(i),TablePlot.palette[i])
            }
        }
    }
    func drawPlots(){
        if !inOverview && groupMotion?.detailAlpha != 0 {
            for raw in s.sheet.plots ?? [] {
                let chart=visiblePlot(raw)
                for (i,id) in chart.sources.enumerated() {
                    guard let t=s.sheet.at(id) else{continue}
                    let at=chartSocket(t,to:chart).point
                    if at==pin(t,-1){continue}
                    let r=Rect(x:at.x-5,y:at.y-5,width:10,height:10)
                    roundBox(r,5,Chrome.panel,TablePlot.palette[i],1.6)
                    hits.append((r.insetBy(dx:-4,dy:-4),.port(id,-1)))
                }
            }
        }
        for p in s.sheet.plots ?? [] {
            let plot=visiblePlot(p)
            guard screen(plot.box.insetBy(dx:-12,dy:-12)).intersects(bounds) else{continue}
            pulses.exclude(screen(plot.box))
            PlotPainter(board:self,plot:plot).draw()
        }
        if case .plot(let id,.link)=drag,moved,let p=s.sheet.plots?.first(where:{$0.id==id}){
            let target=world(pointer)
            let slot=linkable(target)
            let start=slot.flatMap{s.sheet.at($0)}.map{chartSocket($0,to:p)} ?? Socket(point:target,normal:Pt(x:1,y:0))
            drawPlotLink(start,p.addPin,Chrome.focus,preview:true)
            dragTip(start.point)
        }
    }
    @discardableResult func createPlot(_ kind:TablePlot.Kind,at point:Pt,from sources:[Int])->UUID? {
        let ids=sources.filter{id in
            guard let t=s.sheet.at(id) else{return false}
            return t.inputRole != .text && t.inputRole != .vocabulary
        }
        guard ids.count<=TablePlot.maxSeries else{s.tell("每张图最多 8 个来源");return nil}
        if detail != nil {inspect(nil)}
        let clamped=placement(point,TablePlot.initialSize.height)
        let p=TablePlot(kind:kind,sources:ids,x:clamped.x,y:clamped.y)
        s.editPlots{$0.append(p)}
        guard s.sheet.plots?.last?.id==p.id else{return nil}
        if !workArea.contains(screen(p.box)) || mag<0.48 {focusPlot(p)}
        return p.id
    }
    func focusPlot(_ p:TablePlot){
        mag=min(1,(bounds.width-88)/p.width,(workArea.height-52)/p.height)
        pan=Pt(x:bounds.midX-p.box.midX*mag,y:workArea.midY-p.box.midY*mag)
        s.refresh()
    }
    func plotChoices(_ menu:NSMenu,at point:Pt,from ids:[Int]){
        let charts=menu.addItem(withTitle:"数据图表",action:nil,keyEquivalent:"")
        charts.submenu=plotChoiceMenu(at:point,from:ids);charts.useSymbol("chart.bar")
    }
    func plotChoiceMenu(at point:Pt,from ids:[Int])->NSMenu {
        let sub=NSMenu()
        for k in TablePlot.Kind.allCases {
            let item=MenuItem(k.label){self.createPlot(k,at:point,from:ids)}
            item.image=NSImage(systemSymbolName:k.symbol,accessibilityDescription:nil)
            sub.addItem(item)
        }
        return sub
    }
    func chartMenu(_ p:TablePlot)->NSMenu {
        let menu=NSMenu(),id=p.id
        func section(_ name:String,_ symbol:String)->NSMenu {
            let sub=NSMenu()
            let row=menu.addItem(withTitle:name,action:nil,keyEquivalent:"")
            row.submenu=sub;row.useSymbol(symbol)
            return sub
        }
        func choice(_ m:NSMenu,_ title:String,_ selected:Bool,_ edit:@escaping(inout TablePlot)->Void){
            let item=MenuItem(title){self.s.editPlot(id,edit)}
            item.state=selected ? .on:.off
            m.addItem(item)
        }
        for kind in TablePlot.Kind.allCases {
            choice(menu,kind.label,p.kind==kind){$0.kind=kind}
            menu.items.last?.image=NSImage(systemSymbolName:kind.symbol,accessibilityDescription:nil)
        }
        menu.addItem(.separator())
        let mode=section("数据","tablecells")
        for d in TablePlot.DataMode.allCases{choice(mode,d.label,d==p.data){$0.data=d}}
        let scope=section("范围","viewfinder")
        choice(scope,"全表",p.slice == .all){$0.slice = .all;$0.index=1}
        let dims=p.sources.compactMap{s.plan.shapes[$0]}
        for axis in [TablePlot.Slice.row,.column] {
            let n=dims.map{axis == .row ? $0.r:$0.c}.max() ?? 0
            guard n>0 else{continue}
            let unit=axis == .row ? "行":"列"
            let entries=NSMenu()
            scope.addItem(withTitle:"按"+unit,action:nil,keyEquivalent:"").submenu=entries
            for lo in stride(from:1,through:n,by:64) {
                let hi=min(n,lo+63),list=n>64 ? NSMenu():entries
                if n>64 {entries.addItem(withTitle:"\(lo) – \(hi)",action:nil,keyEquivalent:"").submenu=list}
                for j in lo...hi {choice(list,"第 \(j) "+unit,p.slice==axis && p.index==j){$0.slice=axis;$0.index=j}}
            }
        }
        let add=section("添加来源","plus.circle")
        for t in s.sheet.tiles where t.inputRole != .text && t.inputRole != .vocabulary && !p.sources.contains(t.id){
            add.act(s.sheet.displayName(t)){self.s.linkPlot(id,t.id)}
        }
        if !p.sources.isEmpty{
            let remove=section("断开来源","minus.circle")
            for src in p.sources {
                if let t=s.sheet.at(src){remove.act(s.sheet.displayName(t)){self.s.editPlot(id){$0.sources.removeAll{$0==src}}}}
            }
        }
        menu.addItem(.separator())
        menu.act("定位图表",symbol:"scope"){self.focusPlot(p)}
        menu.act("删除图表",symbol:"trash"){self.s.editPlots{$0.removeAll{$0.id==id}}}
        return menu
    }
    func beginPlot(_ id:UUID,_ part:PlotHit,event:NSEvent){
        guard let p=s.sheet.plots?.first(where:{$0.id==id}) else{drag=nil;return}
        s.note="";plotHover=nil
        if event.modifierFlags.contains(.shift) {
            beginPlotSelection(id,.move,event:event);return
        }
        switch part{
        case .move,.point:
            beginPlotSelection(id,part,event:event)
        case .resize:
            s.clearSelection();s.selectedPlots=[id]
            plotDrag=PlotDrag(original:p,preview:p)
        case .menu:
            if !s.selectedPlots.contains(id) {s.clearSelection();s.selectedPlots=[id]}
            drag=nil;chartMenu(p).popUp(positioning:nil,at:origin,in:self)
        case .source(let src):
            drag=nil
            if let t=s.sheet.at(src) {if mag<0.5 {zoom(to:0.85)};reveal(t.id)}
        case .link:s.clearSelection()
        }
    }
    func movePlot(_ part:PlotHit,dx:Double,dy:Double){
        guard let d=plotDrag else{return}
        var p=d.original
        if case .resize=part{
            p.width=max(380,min(3600,p.width+dx/mag))
            p.height=max(240,min(3000,p.height+dy/mag))
        }else{p.x+=dx/mag;p.y+=dy/mag}
        plotDrag?.preview=p
    }
    func commitPlot(_ id:UUID,_ part:PlotHit,at point:Pt){
        if case .link=part {
            if moved,let src=linkable(point){s.linkPlot(id,src)}
            else if !moved,let p=s.sheet.plots?.first(where:{$0.id==id}){chartMenu(p).popUp(positioning:nil,at:origin,in:self)}
        }else if let d=plotDrag,moved{
            s.editPlot(id){$0=d.preview}
            s.selectedPlots=[id]
        }
    }
}
