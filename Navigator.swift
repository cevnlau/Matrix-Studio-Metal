import AppKit

// Native buttons share the map's glass surface. Keep the visual glyph small
// without making the click target or the keyboard focus ring small.
final class NavigatorButton:Tool {
    private var tracking:NSTrackingArea?
    private var hovering=false {didSet{needsDisplay=true}}
    override init(_ name:String,_ icon:String?=nil,_ action:@escaping ()->Void) {
        super.init(name,icon,action)
        isBordered=false
        imagePosition=icon == nil ? .noImage:.imageOnly
        font=NSFont.monospacedDigitSystemFont(ofSize:11.5,weight:.semibold)
    }
    required init?(coder:NSCoder){fatalError()}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let tracking {removeTrackingArea(tracking)}
        let tracker=NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited],owner:self,userInfo:nil)
        addTrackingArea(tracker);tracking=tracker
    }
    override func mouseEntered(with event:NSEvent){hovering=true}
    override func mouseExited(with event:NSEvent){hovering=false}
    override func draw(_ dirtyRect:Rect){
        let pressed=cell?.isHighlighted==true,hot=hovering && window?.isKeyWindow==true
        let flow=icon=="line.3.horizontal",on=flow && state == .on
        let ink=on ? Chrome.link:(hot || pressed ? white:color(0xd0d0d3))
        if isEnabled && (hot || pressed || on) {
            let tint=on ? Chrome.focus:C.white
            roundBox(bounds.insetBy(dx:3,dy:2),7,tint.withAlphaComponent(pressed ? 0.26:hot ? 0.14:0.11))
        }
        if flow {
            for n in 0..<3 {
                let w=CGFloat(n+1),y=bounds.midY+CGFloat(1-n)*5
                roundBox(Rect(x:bounds.midX-7.5,y:y-w/2,width:15,height:w),w/2,ink)
            }
        } else if let image {
            let glyph=image.withSymbolConfiguration(.init(paletteColors:[ink])) ?? image
            let r=Rect(x:bounds.midX-glyph.size.width/2,y:bounds.midY-glyph.size.height/2,width:glyph.size.width,height:glyph.size.height)
            glyph.draw(in:r,from:.zero,operation:.sourceOver,fraction:isEnabled ? 1:0.35,respectFlipped:true,hints:nil)
        } else {metricText(title,bounds,font ?? ui(11.5,.semibold),ink,.center)}
    }
}

/// Only the camera moves. Keep the transform fixed for the duration of a drag,
/// including a drag into the margin beyond the graph.
final class CanvasNavigator:Overlay {
    unowned let board:Canvas
    private var tools=[NavigatorButton]()
    private var visibleTools:[NavigatorButton]{tools.filter{!$0.isHidden}}
    private let barHeight:CGFloat=34
    var mapBounds:Rect {Rect(x:0,y:0,width:bounds.width,height:max(0,bounds.height-barHeight))}
    // Draw in the glass surface, outside each button's hit area.
    var toolSeparators:[Rect] {
        let scale=window?.backingScaleFactor ?? 1
        let visible=visibleTools
        return zip(visible,visible.dropFirst()).compactMap{left,right in
            let a=left.frame,b=right.frame
            guard b.minX-a.maxX>=1 else{return nil}
            let x=(a.maxX+b.minX-1)/2
            return Rect(x:(x*scale).rounded()/scale,y:((a.midY-7)*scale).rounded()/scale,width:1,height:14)
        }
    }
    func install(_ zoom:NavigatorButton,_ fit:NavigatorButton,_ arrange:NavigatorButton,_ traffic:NavigatorButton) {
        tools=[zoom,fit,arrange,traffic]
        for control in tools {addSubview(control)}
        needsLayout=true
    }
    override func layout() {
        super.layout()
        setAccessibilityLabel(board.model==nil ? "工程导航":"模型导航")
        let visible=visibleTools
        guard bounds.width>100,visible.count>=2 else{return}
        // Reserve the full 100% label. At 156 pt each icon still has a
        // separate 30 × 29 pt target, with five points between controls.
        let margin:CGFloat=bounds.width<170 ? 4:6
        let inner=bounds.width-2*margin,y=mapBounds.maxY+2
        let label=max(43,floor(inner/CGFloat(visible.count)))
        put(visible[0],margin,y,label,barHeight-5)
        let slot=(inner-label)/CGFloat(visible.count-1),width=min(44,floor(slot)-5)
        for (i,control) in visible.dropFirst().enumerated() {
            let x=margin+label+(CGFloat(i)+0.5)*slot+(5-width)/2
            put(control,x.rounded(),y,width,barHeight-5)
        }
    }
    struct Projection {
        let area:Rect
        let scene:Rect
        var scale:CGFloat {min(area.width/scene.width,area.height/scene.height)}
        func map(_ p:Pt)->Pt {
            Pt(x:area.midX+(p.x-scene.midX)*scale,y:area.midY+(p.y-scene.midY)*scale)
        }
        func unmap(_ p:Pt)->Pt {
            Pt(x:scene.midX+(p.x-area.midX)/scale,y:scene.midY+(p.y-area.midY)/scale)
        }
        func map(_ r:Rect)->Rect {
            Rect(origin:map(r.origin),size:NSSize(width:r.width*scale,height:r.height*scale))
        }
    }
    var visible:Rect {
        let r=board.workArea
        return Rect(origin:board.world(r.origin),size:NSSize(width:r.width/board.mag,height:r.height/board.mag))
    }
    private var held:Projection?
    private var offset=Pt.zero
    var projection:Projection {
        if let held{return held}
        var all=visible
        if let model=board.model {all=all.union(model.layout.navigationBounds)}
        for plot in board.s.sheet.plots ?? [] {all=all.union(board.visiblePlot(plot).box)}
        for t in board.s.sheet.tiles {all=all.union(board.rect(t))}
        for g in board.s.sheet.groups ?? [] {all=all.union(board.groupBox(g))}
        return Projection(area:mapBounds.insetBy(dx:13,dy:10),scene:all)
    }
    init(_ board:Canvas){
        self.board=board
        super.init(frame:.zero)
        setAccessibilityElement(true)
        setAccessibilityLabel("工程导航")
        let legend="默认黄色表示权重，灰色表示普通表。自定义颜色优先，紫框标示当前视野。"
        toolTip=legend
        setAccessibilityHelp(legend)
        setAccessibilityRole(.group)
    }
    required init?(coder:NSCoder){fatalError()}
    override func resetCursorRects(){addCursorRect(mapBounds,cursor:.openHand)}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
    func begin(_ p:Pt) {
        guard mapBounds.contains(p) else{return}
        board.stopGroupMotion()
        let m=projection,v=visible
        held=m
        let world=m.unmap(p)
        if m.map(v).contains(p) {
            offset=Pt(x:world.x-v.midX,y:world.y-v.midY)
        } else {
            offset = .zero;move(p)
        }
    }
    func move(_ p:Pt) {
        guard let m=held,board.detail==nil else{return}
        let target=m.unmap(p)
        let x=max(m.scene.minX,min(target.x-offset.x,m.scene.maxX))
        let y=max(m.scene.minY,min(target.y-offset.y,m.scene.maxY))
        board.pan=Pt(x:board.workArea.midX-x*board.mag,y:board.workArea.midY-y*board.mag)
        board.needsDisplay=true
        needsDisplay=true
    }
    func end(){held=nil;needsDisplay=true}
    override func mouseDown(with event:NSEvent){
        let p=convert(event.locationInWindow,from:nil)
        guard mapBounds.contains(p) else{return}
        if event.clickCount==2 {end();board.fit(animated:true);return}
        begin(p)
    }
    override func mouseDragged(with event:NSEvent){move(convert(event.locationInWindow,from:nil))}
    override func mouseUp(with event:NSEvent){end()}
    override func draw(_ dirty:Rect) {
        guard board.detail==nil,bounds.width>30,bounds.height>30 else{return}
        let m=projection,view=m.map(visible),s=board.s
        roundBox(bounds.insetBy(dx:0.5,dy:0.5),16,color(0x191919).withAlphaComponent(0.55),Chrome.keyline,0.6)
        NSGraphicsContext.saveGraphicsState()
        defer{NSGraphicsContext.restoreGraphicsState()}
        line(Pt(x:10,y:mapBounds.maxY),Pt(x:bounds.maxX-10,y:mapBounds.maxY),C.white.withAlphaComponent(0.13),0.7)
        for marker in toolSeparators {
            roundBox(marker,0.5,C.white.withAlphaComponent(0.19))
        }
        NSBezierPath(roundedRect:mapBounds.insetBy(dx:5,dy:4),xRadius:10,yRadius:10).addClip()
        for g in s.sheet.groups ?? [] {
            let ink=CanvasColors.tint(g.tintID) ?? white
            let r=m.map(board.groupBox(g))
            roundBox(r,min(3,r.height/3),ink.withAlphaComponent(0.085),ink.withAlphaComponent(0.23),0.5)
        }
        let tiles=s.sheet.tiles
        let boxes=Dictionary(uniqueKeysWithValues:tiles.map{($0.id,m.map(board.rect($0)))})
        if tiles.count<400 {
            let path=NSBezierPath()
            for t in tiles {
                let target=boxes[t.id]!
                for ref in t.wires {
                    guard let id=ref,let src=boxes[id] else{continue}
                    path.move(to:Pt(x:src.midX,y:src.midY))
                    path.line(to:Pt(x:target.midX,y:target.midY))
                }
            }
            path.lineWidth=0.65;white.withAlphaComponent(0.24).setStroke();path.stroke()
        }
        let neutral=color(0xbfbfbf)
        for t in tiles {
            let r=boxes[t.id]!
            let b=Rect(x:r.midX-max(1,r.width)/2,y:r.midY-max(1,r.height)/2,width:max(1,r.width),height:max(1,r.height))
            let active=s.focus==t.id || s.selectedTiles.contains(t.id) || s.selected?.id==t.id
            let tint=board.model==nil ? s.sheet.tileInk(t.id):CanvasColors.tint(t.tintID)
            let ink=active ? Chrome.link:Chrome.overviewMark(weight:t.op == .weight,tint:tint,neutral:neutral)
            roundBox(b,min(2,b.height/3),ink.withAlphaComponent(active ? 1:0.8))
        }
        for plot in s.sheet.plots ?? [] {
            let on=s.selectedPlots.contains(plot.id)
            roundBox(m.map(board.visiblePlot(plot).box),2,Chrome.link.withAlphaComponent(on ? 0.75:0.28),on ? Chrome.focus:Chrome.link,on ? 1.5:0.9)
        }
        roundBox(view,min(4,min(view.width,view.height)/3),Chrome.focus.withAlphaComponent(0.18),Chrome.focus,1.65)
    }
}
