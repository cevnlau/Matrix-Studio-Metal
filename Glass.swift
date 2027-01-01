import AppKit

// All layers behind cells use system materials. The values and heat scale are drawn above them.
class Overlay:NSView {
    override var isFlipped:Bool {true}
    override var isOpaque:Bool {false}
}
final class Ink:Overlay {
    var passThrough=false
    override func hitTest(_ p:Pt)->NSView?{passThrough ? nil:super.hitTest(p)}
    var render:((Rect)->Void)?
    override func draw(_ dirtyRect:Rect){render?(bounds)}
}
func glass(_ content:NSView,radius:CGFloat=22,interactive:Bool=false)->NSView{
    content.autoresizingMask=[.width,.height]
    if #available(macOS 26,*) {
        let pane=NSGlassEffectView(frame:content.bounds)
        pane.style = .regular;pane.cornerRadius=radius;pane.contentView=content
        if #available(macOS 27,*) {pane.effectIsInteractive=interactive}
        return pane
    }
    let v=NSVisualEffectView(frame:content.bounds);v.blendingMode = .withinWindow
    v.material = .hudWindow;v.state = .active;v.wantsLayer=true
    v.layer?.cornerRadius=radius;v.layer?.masksToBounds=true;v.addSubview(content)
    return v
}

final class Deck:Overlay {
    private let stack=Overlay(),overviewStack=Overlay()
    private let grid=Ink(),groupBase=Ink()
    private var gridShift=Pt.zero,gridZoom=0.0,gridHidden=true
    weak var board:Canvas?
    private var panes=[Int:NSView]()
    override init(frame:Rect){
        super.init(frame:frame)
        grid.frame=bounds;grid.autoresizingMask=[.width,.height]
        grid.render={[weak self] _ in self?.board?.grid()}
        addSubview(grid)
        groupBase.frame=bounds;groupBase.autoresizingMask=[.width,.height]
        groupBase.render={[weak self] _ in
            guard let board=self?.board,board.detail==nil else{return}
            guard let cg=NSGraphicsContext.current?.cgContext else{return}
            cg.saveGState()
            // The overlay reaches this exact, opaque colour at the join.
            // Keep the base solid while the text and ports crossfade over it.
            let expanded=board.groupMotion?.expandedOverview
            let overviewVisible=board.inOverview || board.groupMotion?.detailAlpha==0
            cg.translateBy(x:board.pan.x,y:board.pan.y);cg.scaleBy(x:board.mag,y:board.mag)
            for g in board.s.sheet.groups ?? [] {
                if overviewVisible && board.overviewGraph.collapsedGroups.contains(g.id),
                   expanded?.collapsedGroups.contains(g.id) != false || board.groupMotion?.detailAlpha==0 {continue}
                let box=board.groupBox(g)
                guard board.screen(box).intersects(board.bounds) else{continue}
                roundBox(box,23,Chrome.groupBackground(CanvasColors.tint(g.tintID)))
            }
            cg.restoreGState()
        }
        addSubview(groupBase)
        // Keep overview materials composited together at both motion endpoints.
        if #available(macOS 26,*) {
            let container=NSGlassEffectContainerView(frame:bounds)
            container.spacing=0
            container.contentView=overviewStack
            container.autoresizingMask=[.width,.height]
            addSubview(container)
        }else{
            overviewStack.autoresizingMask=[.width,.height]
            addSubview(overviewStack)
        }
        // A shared glass container clips the material independently of the
        // table outlines when a magnified table extends beyond the viewport.
        stack.frame=bounds
        stack.autoresizingMask=[.width,.height]
        addSubview(stack)
    }
    required init?(coder:NSCoder){fatalError()}
    func invalidateSurfaces(){
        grid.needsDisplay=true
        groupBase.needsDisplay=true
        stack.needsDisplay=true
        overviewStack.needsDisplay=true
    }
    func update(_ board:Canvas){
        self.board=board
        let z=board.detail==nil ? board.mag:1
        if gridShift != board.pan || gridZoom != z || gridHidden != (board.detail != nil){
            gridShift=board.pan;gridZoom=z;gridHidden=board.detail != nil
            grid.needsDisplay=true
        }
        groupBase.needsDisplay=true
        var shown=Set<Int>()
        func attach(_ key:Int,_ r:Rect,_ radius:CGFloat,in parent:NSView,opacity:CGFloat=1){
            guard r.intersects(bounds),shown.count<64 else{return}
            shown.insert(key)
            let v:NSView
            if let current=panes[key]{v=current}
            else {
                v=glass(Overlay(),radius:radius)
                panes[key]=v;parent.addSubview(v)
            }
            if v.frame != r {v.frame=r}
            if v.alphaValue != opacity {v.alphaValue=opacity}
            if #available(macOS 26,*),let g=v as? NSGlassEffectView {
                if g.cornerRadius != radius {g.cornerRadius=radius}
            }else if v.layer?.cornerRadius != radius {v.layer?.cornerRadius=radius}
        }
        let overview=board.overviewGraph
        overview.glassIDs.removeAll(keepingCapacity:true)
        if board.inOverview || board.groupMotion != nil {
            if board.groupMotion==nil {overview.update(board)}
            // OverviewCard composites the target surface over the glass.
            // Once opaque, release the overview panes before attaching tables.
            let motion=board.groupMotion,upper=motion?.expandedOverview
            let fit=motion?.fit ?? 0
            let f=max(0,(fit-0.65)/0.35)
            let glassOpacity=1-f*f*(3-2*f)
            func mount(_ graph:OverviewGraph,_ card:OverviewGraph.Card,_ opacity:CGFloat){
                guard opacity>0,shown.count<64 else{return}
                if board.model != nil && board.s.sheet.tiles.count>400 && card.id<0 && (card.box.width<34 || card.box.height<13) {return}
                let key=Int.min/2+card.id
                let surface=card.surface(on:board)
                let r=surface.box.offsetBy(dx:board.pan.x,dy:board.pan.y)
                attach(key,r,surface.radius,in:overviewStack,opacity:opacity)
                if shown.contains(key){graph.glassIDs.insert(card.id)}
            }
            for card in overview.cards where !card.detailed {
                mount(overview,card,motion?.changes(card.id)==false ? 1:glassOpacity)
            }
            if let upper,let motion {
                upper.glassIDs.removeAll(keepingCapacity:true)
                if motion.detailAlpha>0 {
                    for card in upper.cards where !card.detailed && motion.commonCards[card.id]==nil {
                        mount(upper,card,motion.detailAlpha)
                    }
                }
            }
        }
        let mixed=board.inOverview || board.groupMotion != nil
        if mixed && !overview.detailedIDs.isEmpty {
            for t in board.s.sheet.tiles where overview.detailedIDs.contains(t.id) {
                attach(t.id,board.screen(board.rect(t)),19*z,in:stack)
            }
        }
        if let motion=board.groupMotion,let upper=motion.expandedOverview,motion.detailAlpha>0 {
            for t in board.s.sheet.tiles where upper.detailedIDs.contains(t.id) && !overview.detailedIDs.contains(t.id) {
                attach(t.id,board.screen(board.rect(t)),19*z,in:stack,opacity:motion.detailAlpha)
            }
        }
        if !board.inOverview && !board.denseCards && board.groupMotion?.detailAlpha != 0 {
            for t in board.s.sheet.tiles where board.detail==nil || t.id==board.detail {
                if mixed && overview.detailedIDs.contains(t.id){continue}
                attach(t.id,board.screen(board.rect(t)),19*z,in:stack,opacity:board.groupMotion?.detailAlpha ?? 1)
            }
        }
        for key in Set(panes.keys).subtracting(shown) {panes.removeValue(forKey:key)?.removeFromSuperview()}
    }
    func materialFrame(_ id:Int)->Rect? {
        guard let pane=panes[id] else{return nil}
        return convert(pane.bounds,from:pane)
    }
    func has(_ id:Int)->Bool{panes[id] != nil}
    override func hitTest(_ point:Pt)->NSView?{nil}
}

// Keep the canvas neutral so all chromatic changes have a meaning.
func ambient(_ bounds:Rect){
    Chrome.background.setFill()
    bounds.fill()
}

func panelSurface(_ r:Rect,_ radius:CGFloat,selected:Bool,material:Bool=true){
    let p=NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius)
    if !material || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency{
        Chrome.panel.setFill();p.fill()
    }
    let top=C.white.withAlphaComponent(0.015)
    let bottom=C.black.withAlphaComponent(0.15)
    NSGradient(starting:top,ending:bottom)?.draw(in:p,angle:90)
    (selected ? Chrome.focus : C.white.withAlphaComponent(0.17)).setStroke()
    p.lineWidth=selected ? 1.6:0.8;p.stroke()
}
