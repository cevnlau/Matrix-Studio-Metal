import AppKit

enum Hit {
    case plot(UUID,PlotHit)
    case marquee,group(Int),zoomGroup(Int),resize(Int,Int,Int)
    case tile(Int),cell(Cell),port(Int,Int),fold(Int),more(Int),axes(Int),thumb(Int,Bool),tableSize(Int),vocabulary(Int),invert(Int)
}
final class Canvas:Overlay {
    unowned private(set) var s:Studio
    weak var model:ModelGraph?
    private var modelRoutes=Set<Int>()
    func switchSource(to studio:Studio,graph:ModelGraph?){
        endSelectionMove();stopGroupMotion();pulses.stop();finishDrag()
        clearFlowHover();hoveredSource=nil;hits=[];modelRoutes=[]
        if graph != nil{projectFit=fitState;fitState=nil}
        else{fitState=projectFit;projectFit=nil}
        s=studio;model=graph
        detail=nil;offsets=[:];frontTile=nil;scrollOwner=nil
        mag=1;pan = .zero;fitted=true
        studio.root.deck.invalidateSurfaces()
        needsDisplay=true
    }
    var groupMotion:CanvasMotion?
    var selectionMove:SelectionMove?
    var plotDrag:PlotDrag?,plotHover:Pt?
    let pulses=WirePulses()
    let cardCache=CardCache()
    let heatMaps=HeatCache()
    var denseCards:Bool {model==nil && detail==nil && !inOverview && mag<0.42 && s.sheet.tiles.count>=28}
    var pan=Pt.zero{didSet{
        if groupMotion?.applying == false {stopGroupMotion()}
        if pan != oldValue{clearFlowHover();alignPanes()}
    }}
    var mag=1.0{didSet{if groupMotion?.applying == false {stopGroupMotion()}}}
    var fitted=false
    func alignPanes(){
        guard let root=superview as? Root else{return}
        root.deck.update(self)
        root.navigator.needsDisplay=true
    }
    lazy var back=StudioButton(.secondary,"返回工程","chevron.left"){[weak self] in self?.inspect(nil)}
    lazy var prev=StudioButton(.secondary,"上一表","chevron.left"){[weak self] in self?.walk(-1)}
    lazy var next=StudioButton(.secondary,"下一表","chevron.right"){[weak self] in self?.walk(1)}
    func walk(_ n:Int){
        let list=s.sheet.tiles
        if let id=detail,let i=list.firstIndex(where:{$0.id==id}){inspect(list[(i+n+list.count)%list.count].id)}
    }
    let firstTableButton=StudioButton(.tableInsertion,"自由表格","tablecells"){}
    let firstChartButton=StudioButton(.tableInsertion,"数据图表","chart.bar"){}
    let firstPresetButton=StudioButton(.tableInsertion,"预设","square.grid.2x2"){}
    private var creationButtons:[StudioButton]{[firstTableButton,firstChartButton,firstPresetButton]}
    var canCreateFirstTable:Bool {
        model==nil && s.feed==nil && detail==nil && drag==nil &&
        s.hasWorkspace && s.welcome==nil && !s.projectChanges.closed &&
        s.sheet.tiles.isEmpty && s.sheet.plots?.isEmpty != false && s.sheet.groups?.isEmpty != false
    }
    // Work in canvas points for both the embedded validation view and the
    // independent inspector. Prefer a centred row, then the nearest free side.
    private var creationArea:Rect {
        let area=workArea
        var blockers=[Rect]()
        if let host=s.root.validation?.host,!host.isHidden {
            blockers.append(convert(host.bounds,from:host))
        }
        if let panel=s.pendingInspector?.window,panel.isVisible,let window {
            blockers.append(convert(window.convertFromScreen(panel.frame),from:nil))
        }
        guard !blockers.isEmpty else{return area}
        let boxes=blockers.map{$0.insetBy(dx:-14,dy:-12)}
        var centers=[area.midY]
        for box in boxes {
            if box.maxY+118<=area.maxY {centers.append(box.maxY+51)}
            if box.minY-118>=area.minY {centers.append(box.minY-51)}
        }
        centers.sort{abs($0-area.midY)<abs($1-area.midY)}
        var side:Rect?
        for y in centers {
            let row=Rect(x:area.midX-236,y:y-51,width:472,height:102)
            let occupied=boxes.filter{$0.intersects(row.insetBy(dx:0.1,dy:0.1))}
            if occupied.isEmpty {return area.offsetBy(dx:0,dy:y-area.midY)}
            if side != nil {continue}
            for box in occupied {
                let spans=[(area.minX,box.minX),(box.maxX,area.maxX)]
                for (lo,hi) in spans where hi-lo>=380 {
                    let space=Rect(x:lo,y:row.minY,width:hi-lo,height:row.height)
                    if !boxes.contains(where:{$0.intersects(space.insetBy(dx:0.1,dy:0.1))}) {side=space;break}
                }
            }
        }
        return side ?? area
    }
    func syncFirstTableButton(){
        let visible=canCreateFirstTable
        if !visible && firstTableButton.isHidden {return}
        let buttons=creationButtons
        for button in buttons where button.isHidden==visible {button.isHidden = !visible}
        guard visible else{return}
        let area=creationArea,gap:CGFloat=area.width>=500 ? 14:10
        let w=min(148,floor((area.width-28-2*gap)/3)),h:CGFloat=w<130 ? 88:102
        for (index,button) in buttons.enumerated(){
            let x=area.midX+(CGFloat(index)-1)*(w+gap)
            let box=Rect(x:round(x-w/2),y:round(area.midY-h/2),width:w,height:h)
            if button.frame != box {button.frame=box}
        }
    }
    private var firstTableOrigin:Pt {
        let area=creationArea,center=world(Pt(x:area.midX,y:area.midY))
        return Pt(x:center.x-(3*pitch+23)/2,y:center.y-88)
    }
    private func createFirstTable(){
        guard canCreateFirstTable else{return}
        s.configure(s.sheet.next,at:firstTableOrigin)
    }
    func firstCreationMenu(for button:StudioButton)->NSMenu? {
        guard canCreateFirstTable else{return nil}
        if button===firstChartButton {
            let area=creationArea,center=world(Pt(x:area.midX,y:area.midY))
            let size=TablePlot.initialSize
            return plotChoiceMenu(at:Pt(x:center.x-size.width/2,y:center.y-size.height/2),from:[])
        }
        if button===firstPresetButton {return presetChoiceMenu(at:firstTableOrigin,from:nil,sources:[])}
        return nil
    }
    private func showFirstChoices(for button:StudioButton){
        guard let menu=firstCreationMenu(for:button) else{return}
        let box=button.frame
        menu.popUp(positioning:nil,at:Pt(x:box.minX,y:box.maxY+6),in:self)
    }
    override func viewWillDraw(){
        // Sheet changes and undo can leave the canvas frame unchanged.
        syncFirstTableButton()
        super.viewWillDraw()
    }
    override func layout(){
        super.layout()
        syncFirstTableButton()
        if detail != nil{
            put(back,22,11,120,36);put(prev,bounds.width-235,11,100,36);put(next,bounds.width-126,11,100,36)
        }
    }
    var hits=[(Rect,Hit)]()
    var offsets=[Int:Pt]()
    var scrollOwner:Int?
    var hoveredSource:Cell?{didSet{needsDisplay=true}}
    var frontTile:Int?
    var paintOrder:[Tile] {
        let front=hoveredSource?.id ?? sizePreview?.0 ?? s.focus ?? frontTile
        guard let id=front,let tile=s.sheet.at(id) else{return s.sheet.tiles}
        return s.sheet.tiles.filter{$0.id != id}+[tile]
    }
    var sizePreview:(Int,NSSize)?
    var resizeBase=NSSize.zero,thumbOrigin=Pt.zero
    var detail:Int?{didSet{
        stopGroupMotion()
        for b in [back,prev,next]{b.isHidden=detail==nil}
        needsLayout=true
    }}
    func inspect(_ id:Int?){
        s.inspecting?.close()
        detail=id;s.selectedTiles=[];s.selectedPlots=[];s.focus=id
        scrollOwner=nil
        if let id,let t=s.sheet.at(id),let k=s.selected,k.id==id {centerCell(k,in:t)}
        s.refresh()
    }
    var drag:Hit?,origin=Pt.zero,pointer=Pt.zero,moved=false
    private(set) var dragSources=[Int]()
    // A is the grabbed output. Other selected tables follow document order,
    // independent of the marquee direction, group membership and z-order.
    func portSources(_ id:Int)->[Int]{
        let ids=s.selectedTiles
        guard ids.count>1,ids.contains(id) else{return [id]}
        return [id]+s.sheet.tiles.compactMap{$0.id != id && ids.contains($0.id) ? $0.id:nil}
    }
    lazy var fragmentBoard=FragmentBoard(isolated:s.testing)
    private var copyDrag=false
    var frozenGroups=[Int:Rect]()
    var resizePreview:(id:Int,margins:GroupMargins)?
    private var startPositions=[Int:Pt]()
    private var baseSelection=Set<Int>(),baseGroups=Set<Int>(),basePlots=Set<UUID>()
    private var clickedPlot:UUID?,clickedPoint:Cell?
    private(set) var plotTranslation=Pt.zero
    var canSelectAll:Bool {
        detail==nil && drag==nil && (!s.sheet.tiles.isEmpty || s.sheet.plots?.isEmpty==false)
    }
    override func selectAll(_ sender:Any?){
        guard canSelectAll else{return}
        stopGroupMotion(refreshHits:true)
        s.clearSelection()
        s.selectedTiles=Set(s.sheet.tiles.map(\.id))
        s.selectedGroups=Set((s.sheet.groups ?? []).map(\.id))
        s.selectedPlots=Set((s.sheet.plots ?? []).map(\.id))
        s.note="";s.refresh()
    }
    private var movingSelection:Bool {
        switch drag {case .tile,.plot(_,.move):return true;default:return false}
    }
    func beginPlotSelection(_ id:UUID,_ part:PlotHit,event:NSEvent){
        let extend=event.modifierFlags.contains(.shift)
        let wasSelected=s.selectedPlots.contains(id)
        let only=wasSelected && s.selectedPlots.count==1 && s.selectedTiles.isEmpty
        if !extend && !wasSelected {s.clearSelection()}
        if extend && wasSelected {
            s.selectedPlots.remove(id);drag=nil;return
        }
        if s.selected != nil {s.clearSelection()}
        s.selectedPlots.insert(id);s.focus=nil
        copyDrag=event.modifierFlags.contains(.option)
        if !extend && !copyDrag {
            if case .move=part,event.clickCount==2,let plot=s.sheet.plots?.first(where:{$0.id==id}) {
                drag=nil;focusPlot(plot);return
            }
            // Delay point navigation until release so dragging from a filled
            // heat map moves the same selection as dragging its header.
            if only,case .point(let cell)=part {clickedPoint=cell}
            if wasSelected && !only {clickedPlot=id}
        }
        drag = .plot(id,.move)
        for t in s.sheet.tiles where s.selectedTiles.contains(t.id){startPositions[t.id]=Pt(x:t.x,y:t.y)}
    }
    // Keep the whole selection until a press resolves into a click or a drag.
    private var clickSelection:(ids:Set<Int>,group:Int?)?
    private var selectionBox:Rect? {
        guard case .marquee=drag, moved else{return nil}
        return Rect(x:min(pointer.x,origin.x),y:min(pointer.y,origin.y),
                    width:max(1,abs(pointer.x-origin.x)),height:max(1,abs(pointer.y-origin.y)))
    }
    private func updateMarquee(){
        guard let box=selectionBox else{return}
        var ids=baseSelection,groups=baseGroups
        if inOverview {
            for card in overviewGraph.cards where box.intersects(card.box.offsetBy(dx:pan.x,dy:pan.y)){
                ids.formUnion(card.members)
                if card.id>0 {groups.insert(card.id)}
            }
        }else{
            for t in s.sheet.tiles where box.intersects(screen(rect(t))) {ids.insert(t.id)}
        }
        for group in s.sheet.groups ?? [] where box.intersects(screen(groupHeader(group))){
            if inOverview && overviewGraph.collapsedGroups.contains(group.id){continue}
            // A marquee started on the inside belongs to the contents,
            // even when the pointer later crosses this frame’s title.
            guard !screen(groupBox(group)).contains(origin) else{continue}
            ids.formUnion(group.members);groups.insert(group.id)
        }
        var plots=basePlots
        for plot in s.sheet.plots ?? [] where box.intersects(screen(plot.box)) {plots.insert(plot.id)}
        s.selectedTiles=ids;s.selectedGroups=groups;s.selectedPlots=plots
        s.focus=ids.count==1 && plots.isEmpty ? ids.first:nil
        s.root.help.needsDisplay=true
        needsDisplay=true
    }
    func cancelGraphDrag(){if model != nil {finishDrag()}}
    private func finishDrag(){
        plotDrag=nil;copyDrag=false;clickSelection=nil
        dragSources.removeAll()
        basePlots.removeAll();clickedPlot=nil;clickedPoint=nil;plotTranslation = .zero
        sizePreview=nil;frozenGroups.removeAll();resizePreview=nil;drag=nil;startPositions.removeAll();baseSelection.removeAll();baseGroups.removeAll();moved=false
    }
    let pitch=129.0
    init(studio:Studio){
        s=studio;super.init(frame:.zero)
        setAccessibilityLabel("模型计算区")
        firstTableButton.actionBlock={ [weak self] in self?.createFirstTable() }
        firstTableButton.toolTip="自由表格 · 回车"
        firstTableButton.setAccessibilityHelp("在工程中创建第一张表格")
        for button in [firstChartButton,firstPresetButton] {
            button.actionBlock={ [weak self,weak button] in
                if let button {self?.showFirstChoices(for:button)}
            }
            button.setAccessibilityHelp(button===firstChartButton ? "选择图表类型":"选择表格预设")
        }
        for button in creationButtons {
            button.isHidden=true
            button.setAccessibilityRole(.button)
            addSubview(button)
        }
        pulses.attach(to:self)
    }
    required init?(coder:NSCoder){fatalError()}
    override func viewWillMove(toWindow newWindow:NSWindow?){
        if newWindow !== window {stopGroupMotion();pulses.stop()}
        super.viewWillMove(toWindow:newWindow)
    }
    deinit {groupMotion?.invalidate();pulses.stop()}
    override var acceptsFirstResponder:Bool {true}
    func world(_ p:Pt)->Pt {if detail != nil{return p};return Pt(x:(p.x-pan.x)/mag,y:(p.y-pan.y)/mag)}
    func screen(_ r:Rect)->Rect {if detail != nil{return r};return Rect(x:r.minX*mag+pan.x,y:r.minY*mag+pan.y,width:r.width*mag,height:r.height*mag)}
    func dims(_ t:Tile)->Shape { Self.displayShape(t,plan:s.plan) }
    static func displayShape(_ t:Tile,plan:Plan)->Shape {
        let d=plan.shapes[t.id] ?? Shape(1,1)
        return t.axesFlipped == true ? Shape(d.c,d.r):d
    }
    func rect(_ t:Tile)->Rect {
        let preview=sizePreview?.0==t.id ? sizePreview?.1:nil
        return cardRect(t,plan:s.plan,preview:preview,enlarged:detail==t.id)
    }
    // Geometry for the on-screen card and CLI layout audits shares a single source of truth.
    func cardRect(_ t:Tile,plan:Plan,preview:CGSize?=nil,enlarged:Bool=false)->Rect {
        let d=Self.displayShape(t,plan:plan),ports=Double(t.wires.count)
        let naturalW=t.inputRole == .text ? 354 : max(313,CGFloat(d.c+1)*pitch+23)
        let w=min(naturalW,max(313,min(6000,preview?.width ?? t.viewW ?? 539)))
        let viewWidth=enlarged ? max(313,min(bounds.width-78,max(675,naturalW))):w
        let gutter=t.inputRole == .text ? 0:TableViewport.scrollGutter(columns:d.c,width:viewWidth,pitch:pitch)
        let picture=model?.diffusion?.imageKinds[t.id] != nil
        let naturalH=picture ? viewWidth+68:t.inputRole == .text ? 131 : CGFloat(d.r)*25+101+gutter
        let h:Double
        if t.folded && !enlarged{h=max(43,ports*24)}
        else if plan.shapes[t.id]==nil {h=max(128,ports*28+54)}
        else{h=max(min(naturalH,min(6000,max(126+gutter,preview?.height ?? t.viewH ?? (251+gutter)))),ports*25+24)}
        if enlarged{
            // Centre the native table between the navigation buttons and the footer.
            // Oversized tables consume this space and scroll inside their own viewport.
            let top:CGFloat=picture ? 108:67,bottom:CGFloat=17
            let available=max(126+gutter,workArea.height-top-bottom)
            let height=min(plan.shapes[t.id]==nil ? h:naturalH,available)
            return Rect(x:floor(workArea.midX-viewWidth/2),y:workArea.minY+top+floor((available-height)/2),width:viewWidth,height:height)
        }
        return Rect(x:t.x,y:t.y,width:w,height:h)
    }
    func placement(_ start:Pt,_ height:Double=260)->Pt{
        if detail != nil{inspect(nil)}
        let boxes=s.sheet.tiles.map{rect($0).insetBy(dx:-29,dy:-16)}+(s.sheet.plots ?? []).map{$0.box.insetBy(dx:-29,dy:-16)}
        func clear(_ p:Pt)->Bool{!boxes.contains{$0.intersects(Rect(origin:p,size:NSSize(width:539,height:height)))}}
        if clear(start){return start}
        var best:Pt?,distance=Double.infinity
        for b in boxes{
            for opt in [Pt(x:b.maxX+36,y:b.minY+16),Pt(x:b.minX+29,y:b.maxY+20),Pt(x:b.minX+29,y:b.minY-height-20),Pt(x:b.minX-575,y:b.minY+16)] where clear(opt){
                let d=hypot(opt.x-start.x,opt.y-start.y)
                if d<distance{distance=d;best=opt}
            }
        }
        return best ?? start
    }
    func reveal(_ id:Int){
        guard let t=s.sheet.at(id) else{return}
        let b=screen(rect(t))
        if !workArea.insetBy(dx:14,dy:14).contains(b) {
            pan.x+=bounds.midX-b.midX;pan.y+=workArea.midY-b.midY
        }
        s.focus=id;s.refresh()
    }
    func resetView(){frontTile=nil;detail=nil;offsets.removeAll();scrollOwner=nil;fit()}
    private typealias FitState=(extent:Rect,mag:CGFloat,pan:Pt,normalLimit:CGFloat,arranged:Bool)
    private var fitState:FitState?
    private var minimumZoom:CGFloat{model==nil ? 0.01:0.001}
    private var projectFit:FitState?
    private var graphExtent:Rect {
        let content=s.sheet.tiles.map(rect)+(s.sheet.groups ?? []).map(groupBox)+(s.sheet.plots ?? []).map(\.box)
        return content.reduce(Rect.null){$0.union($1)}
    }
    private func frameGraph(_ box:Rect,limit:CGFloat,normalLimit:CGFloat?=nil,animated:Bool=false,arranged:Bool=false) {
        guard !box.isEmpty else{fitState=nil;pan = .zero;mag=1;return}
        let area=arranged ? arrangementArea:workArea
        let floorZoom:CGFloat=arranged && area.height>100 ? 0:minimumZoom
        var z=max(floorZoom,min(limit,(area.width-72)/box.width,(area.height-60)/box.height))
        var centerY=area.midY
        // Reserve space only during a fit. Toggling the HUD or moving a
        // validation window must not change the zoom or pan.
        if let root=superview as? Root {
            var top=area.minY+30,bottom=area.maxY-30
            let exclusion=root.readouts.fitExclusion
            if detail==nil,area.midX-box.width*z/2<exclusion.maxX+8,
               area.midX+box.width*z/2>exclusion.minX-8 {
                top=max(top,exclusion.maxY+8)
            }
            if !root.mapPane.isHidden,area.midX+box.width*z/2>root.mapPane.frame.minX-8 {
                let limit=root.mapPane.frame.minY-frame.minY-8
                if limit>top+30 {bottom=min(bottom,limit)}
            }
            if bottom>top {
                z=max(floorZoom,min(z,(bottom-top)/box.height))
                let half=box.height*z/2
                centerY=max(top+half,min(centerY,bottom-half))
            }
        }
        let offset=Pt(x:area.midX-box.midX*z,y:centerY-box.midY*z)
        fitState=(box,z,offset,normalLimit ?? z,arranged)
        if animated {
            let anchor=Pt(x:area.midX,y:area.midY)
            stopGroupMotion()
            if returnToOverview(zoom:z,offset:offset,anchor:anchor) ||
                animatePartialOverview(to:z,offset:offset,anchor:anchor,gesture:false){return}
            if !usesOverview(at:z),canAnimateOverview {
                let center=world(anchor)
                let destination=Pt(x:center.x*z+offset.x,y:center.y*z+offset.y)
                let camera=GroupCamera(origin:anchor,worldCenter:center,destination:destination,startZoom:mag,endZoom:z)
                let motion=CanvasMotion(self,camera:camera)
                groupMotion=motion;motion.begin();return
            }
        }
        mag=z
        pan=offset
    }
    func fit(animated:Bool=false,arranged:Bool=false){
        let fromCanvas=detail==nil
        detail=nil
        guard bounds.width>100 else{return}
        frameGraph(graphExtent,limit:1,animated:animated && fromCanvas,arranged:arranged)
        fitted=true;s.root.sync();needsDisplay=true
    }
    func resizeViewport(from previous:Rect,fullScreen:Bool){
        needsDisplay=true
        clearFlowHover();plotHover=nil
        guard fitted,previous.width>100,previous.height>100,
              workArea.width>100,workArea.height>100,drag==nil else{return}
        stopGroupMotion()
        if let fit=fitState,fit.mag==mag,hypot(fit.pan.x-pan.x,fit.pan.y-pan.y)<1e-6,
           detail != nil || graphExtent==fit.extent {
            frameGraph(fit.extent,limit:fullScreen ? 1:fit.normalLimit,normalLimit:fit.normalLimit,arranged:fit.arranged)
            let scale=(detail==nil ? mag:1)*100
            s.root.buttons["zoom"]?.title=scale<1 ? String(format:"%.1f%%",scale):"\(Int(scale.rounded()))%"
        }else {
            fitState=nil
            pan=Pt(x:pan.x+workArea.midX-previous.midX,y:pan.y+workArea.midY-previous.midY)
        }
    }
    // Compute the miniature layout at the real destination, even when we
    // opened directly into a group or moved tables since the last overview.
    private func returnToOverview(zoom z:CGFloat,offset:Pt,anchor:Pt,gesture:Bool=false)->Bool{
        guard !inOverview,usesOverview(at:z),supportsOverviewMotion else{return false}
        let point=world(anchor)
        let origin=Pt(x:point.x*z+offset.x,y:point.y*z+offset.y)
        overviewGraph.update(self,at:z,pan:offset)
        let camera=GroupCamera(origin:origin,worldCenter:point,destination:anchor,startZoom:z,endZoom:mag)
        let motion=CanvasMotion(self,camera:camera,gesture:gesture,shrinking:true)
        groupMotion=motion
        if gesture {motion.setCamera(zoom:z,pan:offset)}
        motion.begin()
        return true
    }
    func zoom(to next:Double,at pt:Pt?=nil,animated:Bool=false){
        fitState=nil
        if detail != nil{inspect(nil)}
        let target=pt ?? Pt(x:bounds.midX,y:workArea.midY)
        let before=world(target)
        let z=max(min(minimumZoom,mag),min(next,2.6))
        let offset=Pt(x:target.x-before.x*z,y:target.y-before.y*z)
        if pt != nil,let motion=groupMotion,motion.followsGesture {
            if motion.followMixed(zoom:z,pan:offset){return}
            let small=usesOverview(at:z)
            if small && z != motion.startZoom {overviewGraph.update(self,at:z,pan:offset)}
            motion.follow(overview:small,zoom:z,pan:offset)
            return
        }
        stopGroupMotion()
        if (pt != nil || animated),returnToOverview(zoom:z,offset:offset,anchor:target,gesture:pt != nil) {return}
        if (pt != nil || animated),!usesOverview(at:z),canAnimateOverview {
            arrangePorts()
            let camera=GroupCamera(origin:target,worldCenter:before,destination:target,startZoom:mag,endZoom:z)
            let motion=CanvasMotion(self,camera:camera,gesture:pt != nil)
            groupMotion=motion
            if pt != nil {motion.setCamera(zoom:z,pan:offset)}
            motion.begin()
            return
        }
        if (pt != nil || animated),animatePartialOverview(to:z,offset:offset,anchor:target,gesture:pt != nil){return}
        mag=z;pan=offset
        s.root.sync();needsDisplay=true
    }
    var routing=WireLayout()
    private func enterTable(_ table:Tile){
        let b=rect(table)
        let to=groupZoom(for:b)
        let anchor=Pt(x:bounds.midX,y:workArea.midY)
        guard canAnimateOverview else{
            mag=to;pan=Pt(x:anchor.x-b.midX*to,y:anchor.y-b.midY*to)
            s.root.sync();needsDisplay=true
            return
        }
        animateOverviewEntry(b)
    }
    let overviewGraph=OverviewGraph()
    // A drag may change geometry before the document revision increments.
    var modelOverviewKey:(String,Int)? {
        guard model != nil,s.sheet.tiles.count>400,detail==nil,drag==nil,
              sizePreview==nil,resizePreview==nil,frozenGroups.isEmpty else{return nil}
        return (s.liveProject,s.liveRevision)
    }
    func overviewWires()->[Cell:[Pt]] {
        arrangePorts()
        return routing.segments
    }
    // A fast pinch can put thousands of tables into the viewport before
    // the fade completes. At this scale use their animated surfaces only.
    var omitTinyDetail:Bool {
        guard model != nil,mag<0.15,let motion=groupMotion,motion.followsGesture,
              motion.expandedOverview==nil,s.sheet.tiles.count>400 else{return false}
        return usesOverview(at:mag)
    }
    func usesOverview(at scale:CGFloat)->Bool {
        detail==nil && scale<=WorkspaceZoom.overviewLimit &&
            s.sheet.tiles.contains{scale<=WorkspaceZoom.tableLimit(rect($0))}
    }
    func showsTableCard(_ id:Int)->Bool {inOverview && !overviewGraph.detailedIDs.contains(id)}
    var inOverview:Bool {omitTinyDetail || groupMotion?.expandedOverview != nil || (usesOverview(at:mag) && (groupMotion?.detailAlpha ?? 0)==0)}
    func pin(_ t:Tile,_ slot:Int)->Pt{routing.sockets[Cell(t.id,slot)]?.point ?? defaultPin(t,slot)}
    private func defaultPin(_ t:Tile,_ slot:Int)->Pt{
        let b=rect(t)
        if slot<0{return Pt(x:b.maxX,y:b.midY)}
        if t.wires.count>2{
            let offset=t.folded ? 0.0:s.plan.shapes[t.id]==nil ? 44.0:6.0
            return Pt(x:b.minX,y:b.minY+offset+(b.height-offset)*(Double(slot)+0.5)/Double(t.wires.count))
        }
        var swap=t.op == .mat || t.op.embedding || t.op == .mse
        if t.wires.count==2,let a=t.wires[0],let b=t.wires[1],let u=s.sheet.at(a),let v=s.sheet.at(b),u.y != v.y {swap=u.y>v.y}
        let order=swap ? 1-slot:slot
        if !t.folded && s.plan.shapes[t.id]==nil{return Pt(x:b.minX,y:b.minY+(t.wires.count==1 ? 78:order==0 ? 62:99))}
        let y=t.wires.count<2 ? b.midY:b.midY+(order==0 ? -1:1)*(t.folded ? 10:min(b.height*0.23,45))
        return Pt(x:b.minX,y:y)
    }
    func arrangePorts(){
        // Port assignment, obstacle avoidance and fan-out use document geometry.
        // A camera move must never change a socket or the blockers on an edge.
        let tiles=s.sheet.tiles
        let boxes=tiles.map{LayoutBox(id:$0.id,rect:rect($0),inputs:$0.wires,ready:s.plan.shapes[$0.id] != nil)}
        routing.update(boxes){key in
            let t=tiles.indices.contains(key.id-1) && tiles[key.id-1].id==key.id ? tiles[key.id-1]:self.s.sheet.at(key.id)!
            return self.defaultPin(t,key.i)
        }
        if model != nil {
            let view=bounds.insetBy(dx:-90,dy:-90)
            modelRoutes=Set(boxes.compactMap{screen($0.rect).intersects(view) ? $0.id:nil})
            for (key,route) in routing.routeBounds where screen(route).intersects(view){modelRoutes.insert(key.id)}
        }
    }
    var traffic:WireTraffic? {s.showsTraffic ? s.forwardTraffic:nil}
    private(set) var hoverWire:(Cell,Pt)?
    private(set) var hoverGroupEdge:OverviewGraph.Edge?
    private(set) var hoverPoint:Pt?
    func clearFlowHover(){
        hoverWire=nil;hoverPoint=nil;hoverGroupEdge=nil
    }
    private var tracking:NSTrackingArea?
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let area=tracking{removeTrackingArea(area)}
        let area=NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,.mouseMoved,.mouseEnteredAndExited],owner:self,userInfo:nil)
        addTrackingArea(area);tracking=area
    }
    func wire(at p:Pt)->(Cell,Pt)?{
        guard groupMotion==nil,detail==nil,!inOverview,hit(p)==nil else{return nil}
        return routing.nearest(p,tolerance:7/mag)
    }
    override func mouseMoved(with e:NSEvent){
        updateHover(convert(e.locationInWindow,from:nil))
    }
    func updateHover(_ point:Pt){
        let was=plotHover != nil
        plotHover=nil
        if s.sheet.plots != nil && detail==nil && drag==nil && groupMotion==nil,
           case .plot=hit(world(point)) {plotHover=point}
        if was || plotHover != nil {needsDisplay=true}
        let old=hoverWire != nil || hoverGroupEdge != nil
        clearFlowHover()
        if drag==nil && groupMotion==nil && detail==nil {
            if inOverview && s.showsTraffic {
                hoverGroupEdge=overviewGraph.flowHit(Pt(x:point.x-pan.x,y:point.y-pan.y))
            }else{hoverWire=wire(at:world(point))}
            if s.showsTraffic && (hoverGroupEdge != nil || hoverWire != nil){hoverPoint=point}
        }
        if old || hoverWire != nil || hoverGroupEdge != nil {needsDisplay=true}
    }
    override func mouseExited(with e:NSEvent){plotHover=nil;clearFlowHover();needsDisplay=true}
    func wireMenu(_ key:Cell,at point:Pt?=nil)->NSMenu {
        let m=NSMenu()
        if let point {
            let matches=routing.candidates(point,tolerance:7/mag)
            if matches.count>1 {
                for item in matches {
                    let k=item.key
                    guard let tile=s.sheet.at(k.id),tile.wires.indices.contains(k.i),
                          let id=tile.wires[k.i],let source=s.sheet.at(id) else{continue}
                    let title="断开  "+source.name+" → "+tile.name+" · "+tile.portTitles[k.i]
                    m.act(title,symbol:"minus.circle"){self.cut(k)}
                }
                return m
            }
        }
        m.act("断开此连线",symbol:"minus.circle"){self.cut(key)}
        return m
    }
    private func cut(_ key:Cell){
        guard let t=s.sheet.at(key.id),t.wires.indices.contains(key.i),t.wires[key.i] != nil else{return}
        clearFlowHover()
        s.modify{$0.edit(key.id){$0.wires[key.i]=nil}}
    }
    private var dotsPattern:(CGFloat,CGImage)?
    func grid(){
        guard detail==nil else{return}
        // At low magnification the pitch is constant. Repeat ten columns
        // and rows (154 pt) so both 1x and 2x tiles meet on pixel boundaries.
        if mag<=0.7,let context=NSGraphicsContext.current?.cgContext {
            let scale=window?.backingScaleFactor ?? 2,px=Int(154*scale)
            if dotsPattern?.0 != scale,let block=CGContext(data:nil,width:px,height:px,bitsPerComponent:8,bytesPerRow:4*px,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
                block.scaleBy(x:scale,y:scale)
                block.setFillColor(C.white.withAlphaComponent(0.085).cgColor)
                for i in 0..<10 {for j in 0..<10 {
                    block.fillEllipse(in:Rect(x:CGFloat(i)*15.4+7,y:CGFloat(j)*15.4+7,width:1.5,height:1.5))
                }}
                if let image=block.makeImage(){dotsPattern=(scale,image)}
            }
            if let image=dotsPattern?.1 {
                context.draw(image,in:Rect(x:pan.x.truncatingRemainder(dividingBy:154)-7,
                                           y:pan.y.truncatingRemainder(dividingBy:154)-7,
                                           width:154,height:154),byTiling:true)
                return
            }
        }
        let dots=NSBezierPath(),space=22*max(mag,0.7)
        for x in stride(from:pan.x.truncatingRemainder(dividingBy:space),to:bounds.width,by:space){
            for y in stride(from:pan.y.truncatingRemainder(dividingBy:space),to:bounds.height,by:space){dots.appendOval(in:Rect(x:x,y:y,width:1.5,height:1.5))}
        }
        C.white.withAlphaComponent(0.085).setFill();dots.fill()
    }
    override func draw(_ dirty:Rect){
        // The overview computes traffic while building its edges, including
        // the first training frame when line-width visualization is off.
        pulses.beginFrame(self)
        defer {pulses.finishFrame()}
        if inOverview && groupMotion==nil {overviewGraph.update(self)}
        if let model {
            let mixed=inOverview
            let detailed=groupMotion?.expandedOverview?.detailedIDs ?? overviewGraph.detailedIDs
            let visible=detail.map{[$0]} ?? s.sheet.tiles.compactMap{
                (!mixed || detailed.contains($0.id)) && !$0.folded && screen(rect($0)).intersects(bounds) ? $0.id:nil
            }
            model.prepare(visible)
        }
        hits.removeAll(keepingCapacity:true)
        heatMaps.beginFrame(s.plotFrame)
        cardCache.prepare(self)
        if let id=detail,let t=s.sheet.at(id){
            paintTile(t)
            return
        }
        if s.sheet.tiles.isEmpty && s.sheet.plots?.isEmpty != false && selectionBox==nil {return}
        NSGraphicsContext.saveGraphicsState()
        let cg=NSGraphicsContext.current!.cgContext;cg.translateBy(x:pan.x,y:pan.y);cg.scaleBy(x:mag,y:mag)
        defer{
            NSGraphicsContext.restoreGraphicsState()
            paintSelectionEdges()
            // Draw after undoing the canvas transform, so the outline stays one point at any zoom.
            if let box=selectionBox {
                roundBox(box,3,Chrome.focus.withAlphaComponent(0.095),Chrome.focus,1.2)
            }
            if copyDrag && moved {drawCopyPreview()}
            if moved,dragSources.count>1,hit(world(pointer))==nil {
                // Keep the single dragged wire legible even for large selections.
                let count=dragSources.count,limit=ExpressionReader.letters.count
                let label=count>limit ? "最多 \(limit) 张":"\(count) 张表"
                let width:CGFloat=count>limit ? 68:52
                let badge=Rect(x:max(4,min(pointer.x+12,bounds.maxX-width-4)),
                               y:pointer.y<30 ? pointer.y+10:pointer.y-28,width:width,height:21)
                roundBox(badge,10,Chrome.panel,Chrome.focus)
                txt(label,badge,ui(11,.medium),Chrome.link,.center)
            }
            if let point=hoverPoint,drag==nil,groupMotion==nil,s.showsTraffic {drawFlowTip(at:point)}
        }
        let detailAlpha=omitTinyDetail ? 0:groupMotion?.detailAlpha ?? 1
        // At either endpoint draw the normal scene, with the same routes,
        // materials and cache as the first stationary frame.
        let steadyOverview=inOverview && groupMotion?.labelAlpha==1 && groupMotion?.startZoom==CGFloat(mag)
        let transitioning=groupMotion != nil && detailAlpha<1 && !steadyOverview
        func paintLargeTables(_ ids:Set<Int>?=nil){
            let visible=ids ?? overviewGraph.detailedIDs
            guard !visible.isEmpty else{return}
            cg.saveGState();cg.scaleBy(x:mag,y:mag)
            for table in paintOrder where visible.contains(table.id) && screen(rect(table)).intersects(bounds) {
                paintTile(table)
            }
            cg.restoreGState()
        }
        if let motion=groupMotion,let upper=motion.expandedOverview {
            // A partial handoff uses the same motion, without repainting or
            // dimming unrelated tables. Their rows remain at full opacity.
            func layer(_ opacity:CGFloat,_ paint:()->Void) {
                guard opacity>0 else{return}
                cg.saveGState()
                if opacity<1 {cg.setAlpha(opacity);cg.beginTransparencyLayer(auxiliaryInfo:nil)}
                paint()
                if opacity<1 {cg.endTransparencyLayer()}
                cg.restoreGState()
            }
            drawGroups()
            if s.sheet.plots != nil {drawPlotWires()}
            layer(1-motion.detailAlpha) {
                cg.scaleBy(x:1/mag,y:1/mag)
                overviewGraph.draw(self,prepared:true,pass:.lower)
            }
            layer(motion.detailAlpha) {
                drawGroups(revealing:overviewGraph.collapsedGroups.subtracting(upper.collapsedGroups))
                cg.scaleBy(x:1/mag,y:1/mag)
                upper.draw(self,prepared:true,pass:.upper)
                paintLargeTables(upper.detailedIDs.subtracting(overviewGraph.detailedIDs))
            }
            cg.saveGState()
            cg.scaleBy(x:1/mag,y:1/mag)
            overviewGraph.draw(self,prepared:true,pass:.common)
            paintLargeTables()
            cg.restoreGState()
            drawPlots()
            return
        }
        defer {if transitioning && s.sheet.plots != nil {drawPlots()}}
        if transitioning {
            cg.saveGState()
            if let motion=groupMotion,motion.labelAlpha>0,s.sheet.plots != nil {
                cg.saveGState()
                cg.setAlpha(motion.labelAlpha)
                drawPlotWires()
                cg.restoreGState()
            }
            if detailAlpha>0 {
                cg.setAlpha(1-detailAlpha)
                cg.beginTransparencyLayer(auxiliaryInfo:nil)
            }
            // A table can be the first to shrink inside a still-expanded
            // group. Keep the group's rim and header visible throughout.
            let expanded=Set((s.sheet.groups ?? []).map(\.id)).subtracting(overviewGraph.collapsedGroups)
            if !expanded.isEmpty {drawGroups(revealing:expanded)}
            cg.scaleBy(x:1/mag,y:1/mag)
            drawOverviewLabels()
            paintLargeTables()
            if detailAlpha>0 {cg.endTransparencyLayer()}
            cg.restoreGState()
            hits.removeAll(keepingCapacity:true)
            if detailAlpha<=0{return}
        }else if inOverview {
            hoverWire=nil
            drawGroups()
            if s.sheet.plots != nil {drawPlotWires()}
            cg.saveGState()
            cg.scaleBy(x:1/mag,y:1/mag)
            drawOverviewLabels()
            paintLargeTables()
            cg.restoreGState()
            drawPlots()
            drawDragOverlay()
            return
        }
        if detailAlpha<1 {
            cg.saveGState()
            cg.setAlpha(detailAlpha)
            cg.beginTransparencyLayer(auxiliaryInfo:nil)
        }
        defer {if detailAlpha<1 {cg.endTransparencyLayer();cg.restoreGState()}}
        arrangePorts()
        // Refraction must never mix an unrelated wire into a numeric cell.
        cg.saveGState()
        let clearSpace=CGMutablePath()
        clearSpace.addRect(CGRect(origin:world(.zero),size:CGSize(width:bounds.width/mag,height:bounds.height/mag)))
        for t in s.sheet.tiles where screen(rect(t)).intersects(bounds){
            clearSpace.addRoundedRect(in:rect(t),cornerWidth:19,cornerHeight:19)
            pulses.exclude(screen(rect(t)))
        }
        if !denseCards {cg.addPath(clearSpace);cg.clip(using:.evenOdd)}
        drawGroups()
        // The group backing lives underneath the system material. Add a subtle
        // ambient rim in the surrounding clear region for fallback surfaces.
        cg.saveGState()
        cg.setShadow(offset:CGSize(width:0,height:-2*mag),blur:min(16,10*mag),color:C.black.withAlphaComponent(0.44).cgColor)
        for tile in s.sheet.tiles where screen(rect(tile)).intersects(bounds) {
            roundBox(rect(tile).insetBy(dx:0.6,dy:0.6),18.5,C.black)
        }
        cg.restoreGState()
        // Trunks can overlap. Paint focused branches last, including their arrowheads.
        let flow=traffic
        let payload=pulses.collecting ? s.forwardTraffic:nil
        let drawZoom=groupMotion?.targetZoom ?? CGFloat(mag)
        routing.prepareBridges(drawZoom,traffic:flow != nil)
        for highlight in [false,true] {
            for tile in s.sheet.tiles where model==nil || modelRoutes.contains(tile.id) {
                for (slot,src) in tile.wires.enumerated(){
                    guard let id=src else{continue}
                    let key=Cell(tile.id,slot)
                    let bright=s.focus==id || s.focus==tile.id || hoverWire?.0==key ||
                        (s.selectedTiles.contains(id) && s.selectedTiles.contains(tile.id))
                    if bright == highlight {
                        let width=flow.flatMap{f in f.ports[key].map{f.scale.width($0)}}
                        let tint=s.recoveryEdge(tile.id,slot,id) ?? s.sheet.tileInk(id)
                        routing.draw(key,bright:bright,tint:tint,flowWidth:width,zoom:drawZoom)
                        if let payload,(payload.ports[key]?.cells ?? 0)>0,let path=routing.renderedPath(key) {
                            pulses.trace(path,source:id,ink:tint ?? (bright ? Chrome.focus:Chrome.wire))
                        }
                    }
                }
            }
        }
        drawPlotWires()
        cg.restoreGState()
        if frozenGroups.isEmpty {
            for t in paintOrder where model==nil || modelRoutes.contains(t.id) {cardCache.draw(t,on:self)}
        }else {
            for t in s.sheet.tiles where startPositions[t.id]==nil {cardCache.draw(t,on:self)}
            for t in s.sheet.tiles where startPositions[t.id] != nil {cardCache.draw(t,on:self)}
        }
        if !transitioning {drawPlots()}
        drawDragOverlay()
    }
    private func drawDragOverlay(){
        if case let .cell(source)=drag,moved {
            let a=world(origin),b=world(pointer)
            let sign:CGFloat=b.x>a.x ? 1:-1
            let path=WireLayout.direct(Socket(point:a,normal:Pt(x:sign,y:0)),Socket(point:b,normal:Pt(x:-sign,y:0)))
            Chrome.focus.setStroke();path.lineWidth=2/mag;path.stroke();dragTip(b)
            if case let .cell(dest)=hit(b),dest.id != source.id,let rect=hits.last(where:{if case .cell(dest)=$0.1{return true};return false})?.0{
                roundBox(rect.insetBy(dx:1,dy:1),3,.clear,Chrome.link,2)
            }
        }
        if case let .port(id,slot)=drag,let tile=s.sheet.at(id){
            let p=world(pointer)
            let socket=routing.sockets[Cell(id,slot)] ?? Socket(point:pin(tile,slot),normal:Pt(x:slot<0 ? 1:-1,y:0))
            if slot<0,case let .plot(key,_)=hit(p),let plot=s.sheet.plots?.first(where:{$0.id==key}) {
                drawPlotLink(chartSocket(tile,to:plot),plot.addPin,Chrome.focus,preview:true)
                dragTip(plot.addPin);return
            }
            let curve=WireLayout.direct(socket,Socket(point:p,normal:Pt(x:-socket.normal.x,y:-socket.normal.y)))
            Chrome.focus.setStroke();curve.lineWidth=2.1/mag;curve.stroke()
            if case let .port(to,k)=hit(p),let dest=s.sheet.at(to),to != id,(k<0) != (slot<0){
                let b=pin(dest,k),r=max(10,9/mag);roundBox(Rect(x:b.x-r,y:b.y-r,width:2*r,height:2*r),r,.clear,Chrome.focus,2/mag)
            }
            dragTip(p)
        }
    }
    // Only the caption is speculative. Values, ports and hit testing share
    // the last validated frame until the new plan and results commit together.
    func pendingCaption(_ tile:Tile)->String? {
        guard s.isUpdating(tile.id) else{return nil}
        let draft=s.pendingTile(tile.id) ?? tile
        if draft.op == .formula,let formula=draft.expression,!formula.isEmpty {
            return "更新中  ·  "+formula
        }
        return "更新中  ·  显示上次结果"
    }

    func paintTile(_ t:Tile,omitCells:Bool=false){
        let b=rect(t),id=t.id,d=dims(t),has=s.plan.shapes[id] != nil
        hits.append((b,.tile(id)))
        let active=s.focus==id || s.selectedTiles.contains(id)
        if !screen(b.insetBy(dx:-24,dy:-10)).intersects(bounds){return}
        // Prevent numbers and ports showing through two overlapping glass surfaces.
        let raised=hoveredSource?.id==id || active || frontTile==id || sizePreview?.0==id || startPositions[id] != nil
        let overlap=raised && detail==nil && s.sheet.tiles.contains{$0.id != id && rect($0).intersects(b)}
        panelSurface(b,19,selected:active,material:!overlap && ((superview as? Root)?.deck.has(id) ?? false))
        let tint=s.inverse ? s.recoveryMap.tables[id]?.state.mapInk:s.sheet.tileInk(id)
        if let tint,!s.inverse {
            roundBox(b.insetBy(dx:1.5,dy:1.5),18,tint.withAlphaComponent(0.08),tint.withAlphaComponent(0.66),1.2)
        }
        let y=b.minY
        if s.feed != nil,let k=s.selected,k.id != id {
            let parent=s.sheet.at(k.id)?.wires.contains(id)==true
            if parent || t.wires.contains(k.id) {
                let path=NSBezierPath(roundedRect:b.insetBy(dx:1,dy:1),xRadius:18,yRadius:18)
                if !parent {path.setLineDash([5,4],count:2,phase:0)}
                Chrome.focus.setStroke();path.lineWidth=1.6/(detail==nil ? mag:1);path.stroke()
            }
        }
        if hoveredSource?.id==id {
            roundBox(b.insetBy(dx:-1,dy:-1),20,Chrome.focus.withAlphaComponent(0.08),Chrome.focus,2.2/(detail==nil ? mag:1))
            roundBox(Rect(x:b.minX+5,y:y+4,width:b.width-10,height:34),14,Chrome.focus.withAlphaComponent(0.12))
        }
        func local(_ x:Double,_ dy:Double,_ w:Double,_ h:Double)->Rect{Rect(x:b.minX+x,y:y+dy,width:w,height:h)}
        let draft=s.pendingTile(id)
        let pending=pendingCaption(t)
        let title=draft?.name ?? t.name
        let plainHeader=model != nil && self.detail != nil
        if !plainHeader{
            let fold=local(6,6,22,30)
            hits.append((fold,.fold(id)))
            drawFold(t.folded && self.detail==nil,in:fold)
        }
        let role=model?.role(id) ?? (t.sampler != nil ? (t.sampler?.every==0 ? "固定值":"按步取样"):t.inputRole == .tokens ? "分词映射":t.inputRole == .vocabulary ? "词条":t.inputRole == .text ? "文本":t.op.embedding ? t.op.rule:t.op == .formula ? "公式":t.op == .weight ? "模型参数":t.op == .target ? "目标":t.op == .input ? "固定输入":t.op.loss ? "损失":"计算结果")
        let detail=pending != nil && (!has || (t.folded && self.detail==nil)) ? "更新中":model?.dimension(id) ?? (t.inputRole == .text ? String((draft?.sourceString ?? t.sourceString)?.count ?? 0)+" 字":has ? d.info:"待连接")
        let params=model?.count(id) ?? t.parameterCount
        let count=model != nil && params==0 ? "":parameterLabel(params)
        let countFont=ui(11,.medium)
        let countWidth=metricWidth(count,countFont)+2
        let dimWidth=max(70,min(b.width*0.42,metricWidth(detail,mono(11))+6))
        let titleLeft:CGFloat=plainHeader ? 14:32
        let infoRight=b.width-(plainHeader ? 14:33)
        let countX=infoRight-9-dimWidth-countWidth
        metricText(count,local(countX,7,countWidth,28),countFont,params>0 ? white:muted,.right)
        let roleWidth=Double(role.count*12+14)
        let room=countX-titleLeft-9
        let showRole=room>=roleWidth+8+min(92,ceil((title as NSString).size(withAttributes:[.font:ui(13,.semibold)]).width))
        txt(title,local(titleLeft,7,room-(showRole ? roleWidth+8:0),28),ui(13,.semibold),s.inverse ? white:(tint?.blended(withFraction:0.33,of:white) ?? white))
        if showRole {
            let badge=local(countX-9-roleWidth,11,roleWidth,21)
            roundBox(badge,7,C.white.withAlphaComponent(t.op == .weight ? 0.16:0.065))
            txt(role,badge,ui(12,.semibold),t.op == .weight ? white:muted,.center)
        }
        let dimBox=local(infoRight-dimWidth,10,dimWidth,23)
        metricText(detail,dimBox,mono(11),muted,.center)
        if !plainHeader{
            let more=local(b.width-31,6,27,30);hits.append((more,.more(id)))
            txt("···",more,ui(16,.bold),white,.center)
        }
        if self.detail==nil {for slot in -1..<t.wires.count{
            if let model,slot<0 ? !model.connectedOutputs.contains(id):t.wires[slot]==nil {continue}
            let pt=pin(t,slot),connected=slot<0 || t.wires[slot] != nil
            let r=Rect(x:pt.x-6,y:pt.y-6,width:12,height:12)
            let linked = active || s.focus.map{other in
                slot<0 ? s.sheet.at(other)?.wires.contains(id)==true : t.wires[slot]==other
            } == true
            let portInk=slot<0 ? tint:t.wires[slot].flatMap{s.sheet.tileInk($0)}
            let core=portInk ?? (linked ? Chrome.focus:Chrome.socket)
            roundBox(r,6,connected ? core:Chrome.background,portInk?.blended(withFraction:0.5,of:white) ?? (linked ? Chrome.link:muted),1.3)
            if model==nil {hits.append((r.insetBy(dx:-6,dy:-5),.port(id,slot)))}
        }
        }
        if t.folded && self.detail==nil{return}
        line(Pt(x:b.minX+10,y:y+41),Pt(x:b.maxX-10,y:y+41),C.white.withAlphaComponent(0.13))
        if !has {
            for (i,name) in t.portTitles.enumerated(){
                let k=t.wires[i]
                txt(name+"   "+(k.flatMap{s.sheet.at($0)?.name} ?? "等待接入"),local(16,pin(t,i).y-y-10,b.width-30,20),ui(12),k==nil ? Chrome.focus:muted)
            }
            return
        }
        if let sd=model?.diffusion,let kind=sd.imageKinds[id] {
            sd.draw(kind,in:b);return
        }
        if t.inputRole == .text {drawTextSource(t,b);return}
        let v=viewport(t),flipped=t.axesFlipped==true
        let ctx=NSGraphicsContext.current!.cgContext
        let marked=model?.markedCandidate(id)
        func heading(_ text:String,_ r:Rect,_ target:Bool=false) {
            roundBox(r,4,C.white.withAlphaComponent(target ? 0.21:0.115))
            if target {
                txt("✓",Rect(x:r.minX+3,y:r.minY,width:14,height:r.height),ui(12,.bold),white,.center)
            }
            txt(text,target ? r.insetBy(dx:15,dy:0):r,ui(11,.semibold),target ? white:color(0xe5e5e5),.center)
        }
        let axis=t.inputRole == .vocabulary ? "词号":t.op == .weight ? "权重":t.op.loss ? "损失":t.op == .target ? "目标":s.plan.ids.contains(id) ? "词号":"分量"
        heading(axis+(flipped ? " →":" ↓"),v.corner)
        hits.append((v.corner,.axes(id)))
        ctx.saveGState();ctx.clip(to:Rect(x:v.body.minX,y:v.corner.minY,width:v.body.width,height:22))
        for col in v.columns {heading(flipped ? s.row(t,col):s.column(t,col),v.cell(nil,col),!flipped && marked==col)}
        ctx.restoreGState()
        ctx.saveGState();ctx.clip(to:Rect(x:v.corner.minX,y:v.body.minY,width:v.corner.width,height:v.body.height))
        for row in v.rows {heading(flipped ? s.column(t,row):s.row(t,row),v.cell(row,nil),flipped && marked==row)}
        ctx.restoreGState()
        if !omitCells {paintCells(t,v)}
        drawHandles(t,v,b)
        var right=b.maxX-(self.detail==nil ? 29:12)
        // Share the formula and badge baseline without overlapping the horizontal thumb.
        let footerTop=v.footer.minY,footerHeight=v.footer.height
        if let pending {
            txt(pending,Rect(x:b.minX+13,y:footerTop,width:max(0,right-b.minX-15),height:footerHeight),ui(12,.medium),Chrome.link)
            return
        }
        func mini(_ text:String,_ width:Double,_ act:Hit,_ ink:C=muted){
            right-=width
            let r=Rect(x:right,y:footerTop,width:width,height:footerHeight)
            let font=ui(11,.medium)
            let scale=min(1,(width-8)/max(1,(text as NSString).size(withAttributes:[.font:font]).width))
            roundBox(r,5,C.black.withAlphaComponent(0.16))
            txt(text,r,ui(11*scale,.medium),ink,.center)
            hits.append((r.insetBy(dx:0,dy:-2),act));right-=5
        }
        if let a=s.badges[id] {
            mini(a.title+" ›",116,.invert(id),a.tint==1 ? Chrome.traceSolved:a.tint==2 ? Chrome.traceMany:muted)
            if let cut=s.recoveryMap.cuts[id],right>b.minX+128 {
                let width=min(120,ceil((cut.label as NSString).size(withAttributes:[.font:ui(11,.medium)]).width)+20)
                mini("◆ "+cut.label,width+12,.invert(t.wires[cut.port] ?? id),Chrome.traceCut)
            }
        }
        if !s.sheet.words.isEmpty,t.inputRole==nil,let lookup=s.sheet.sourceLookup(id),
           let input=lookup.wires[1].flatMap(s.sheet.at),input.inputRole==nil {
            mini("展开来源 ›",76,.vocabulary(id),Chrome.link)
        }
        let src=t.wires.compactMap{$0}.compactMap{s.sheet.at($0)?.name}
        guard right>b.minX+62 else{return}
        let footer=Rect(x:b.minX+13,y:footerTop,width:right-b.minX-15,height:footerHeight)
        if let model {
            let (title,value)=model.captionParts(id)
            drawReading(value,after:title,in:footer,font:ui(12))
            return
        }
        let formula:String
        if let rule=t.sampler {
            if let p=s.sheet.samplePosition(t){formula="样本 \(p.index+1) / \(p.count)   ·   第 \(p.column+1) 列"}
            else{formula=rule.every==0 ? "固定值":"待连接"}
        }else if t.inputRole == .vocabulary {formula=s.wordListTitle}
        else if t.inputRole == .rowWeights || t.inputRole == .columnWeights {
            formula=(src.first ?? "")+(t.inputRole == .rowWeights ? " · 词号对应行":" · 词号对应列")
        }else if t.inputRole == .tokens {formula=src.joined(separator:"  +  ")+" → 词号"}
        else if t.op.embedding,src.count==2 {
            let direction=t.op == .lookupRows ? "行":"列"
            formula=src[1]+" → "+src[0]+" · 取"+direction
        }else if t.op == .input && s.sheet.vocabularyMember(t) {
            formula=t.data.prefix(20).compactMap{value->String? in
                guard value>=0,value<Float(s.sheet.words.count),value.rounded()==value else{return nil}
                return s.sheet.words[Int(value)]
            }.joined(separator:" · ")
        }else if t.op.tensor || t.op == .sigmoid || t.op == .selectMask {formula=t.tensorRule
        }else {formula=t.op == .formula ? (t.expression ?? ""):t.op == .mat ? src.joined(separator:" × "):t.op == .mul ? src.joined(separator:" ⊙ "):t.op == .add ? src.joined(separator:" + "):t.op == .scale ? "× "+num(t.factor):t.op.root ? (t.op == .weight ? "可训练":"双击格子改值"):t.op.rule+"  "+src.joined(separator:" · ")
        }
        if t.sampler != nil || t.op.tensor {metricText(formula,footer,ui(12),muted)}
        else{txt(formula,footer,ui(12),muted)}
    }
    // Keep literal table names and token text out of the number formatter.
    func drawReading(_ value:String,after label:String,in box:Rect,font:NSFont){
        if value.isEmpty {txt(label,box,font,muted);return}
        var area=box
        if !label.isEmpty {
            let natural=ceil((label as NSString).size(withAttributes:[.font:font]).width)+1
            let width=min(natural,max(0,box.width-metricWidth(value,font)-4))
            if width>font.pointSize*2 {
                txt(label,Rect(x:box.minX,y:box.minY,width:width,height:box.height),font,muted)
                area.origin.x+=width+4;area.size.width-=width+4
            }
        }
        metricText(value,area,font,muted)
    }
    func paintCells(_ t:Tile,_ v:TableViewport,fast:Bool=false){
        let id=t.id,flipped=t.axesFlipped==true
        guard let shape=s.plan.shapes[id],let values=s.frame.values[id] else{return}
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.saveGState();ctx.clip(to:v.body)
        for row in v.rows {
            for col in v.columns {
                let (rr,cc)=flipped ? (col,row):(row,col)
                let i=rr*shape.c+cc,cell=Cell(id,i),r=v.cell(row,col)
                if t.isMasked(row:rr,col:cc){roundBox(r,4,color(0x1b1b1b));txt("╱",r,mono(),muted,.center);continue}
                hits.append((r.intersection(v.body),.cell(cell)))
                let delta=s.showChange ? s.changes[id]?[i]:nil
                var (fill,ink)=paint(delta,peak:s.peaks[id] ?? 0,grad:s.frame.gradient(id,i),heat:s.heat)
                let sel=cell==s.selected,src=s.parents.contains(cell) || (s.feed != nil && s.selected.map{s.feed?.rule($0.id)?.includes(cell,in:$0)==true}==true),dest=s.children.contains(cell) || s.dependency(cell)
                let overlay=model?.measurementPaint(cell)
                let plain=delta==nil && !s.heat && overlay==nil
                if plain {fill=color(0x1c1c1c).withAlphaComponent(0.74)}
                if s.inverse,let table=s.recoveryMap.tables[id]{
                    let state=table.status(i)
                    if state.solved{fill=Chrome.recoveredCell;ink = .white}
                    else if state == .many {fill=Chrome.multiCell;ink=color(0xffe6b7)}
                    else if state == .start {fill=color(0x414147)}
                    else{fill=color(0x272729);ink=muted}
                }
                if let overlay{(fill,ink)=overlay}
                if sel && plain{if !s.inverse{fill=Chrome.pausedAction};ink = .white}
                roundBox(r,4,fill)
                if t.op == .weight {roundBox(r.insetBy(dx:2.5,dy:2.5),3,.clear,Chrome.keyline,1)}
                if sel||src||dest {
                    if sel && !plain {roundBox(r.insetBy(dx:2,dy:2),2,.clear,color(0x202020),2)}
                    let p=NSBezierPath(roundedRect:r.insetBy(dx:1,dy:1),xRadius:3,yRadius:3)
                    if dest && !src {p.setLineDash([3,2],count:2,phase:0)}
                    (s.inverse ? (sel ? C.white:Chrome.recovery):plain && !sel ? Chrome.focus:C.white).setStroke();p.lineWidth=2;p.stroke()
                }
                if hoveredSource==cell {
                    roundBox(r,4,s.inverse ? Chrome.recoveredCell:Chrome.action,s.inverse ? Chrome.recovery:Chrome.link,2)
                    roundBox(r.insetBy(dx:2,dy:2),3,.clear,.white,1)
                    ink = .white
                }
                let display=s.feed?.display(cell) ?? (t.inputRole == .vocabulary ? s.sheet.words[i]:s.plan.ids.contains(id) ? String(Int(values[i]))+(s.sheet.words.indices.contains(Int(values[i])) ? " · "+s.sheet.words[Int(values[i])]:""):([Op.softmax,.causal].contains(t.op) ? String(format:"%.3f%%",values[i]*100):num(values[i])))
                if !fast || sel || !cardCache.digits.draw(display,in:r,ink:ink,context:ctx) {
                    txt(display,r,mono(11,sel),ink,.center)
                }
            }
        }
        ctx.restoreGState()
        paintCellEdge(t,v,shape)
    }
    func hit(_ p:Pt)->Hit? {
        let found=hits.last{$0.0.contains(p)}?.1
        if case let .plot(id,.move)=found,let cell=heatMaps.cell(at:p,in:id){return .plot(id,.point(cell))}
        return found
    }
    func locate(_ cell:Cell){
        guard let t=s.sheet.at(cell.id),let d=s.plan.shapes[cell.id],cell.i>=0,cell.i<d.count else{return}
        s.sheet.edit(t.id){$0.folded=false}
        if detail != nil {detail=t.id}
        centerCell(cell,in:s.sheet.at(t.id)!)
        if detail != nil{s.select(cell);return}
        let b=rect(s.sheet.at(t.id)!)
        mag=max(0.9,mag);pan=Pt(x:bounds.midX-b.midX*mag,y:workArea.midY-b.midY*mag)
        s.select(cell);needsDisplay=true
    }

    override func mouseDown(with e:NSEvent){
        endSelectionMove()
        stopGroupMotion(refreshHits:true)
        window?.makeFirstResponder(self)
        pointer=convert(e.locationInWindow,from:nil);origin=pointer
        let pos=world(origin)
        finishDrag()
        // An empty project has nothing to marquee. Starting a drag here
        // would hide the creation buttons until the next mouse-up.
        if canCreateFirstTable {
            clearFlowHover()
            s.clearSelection();s.note="";s.refresh()
            return
        }
        drag=hit(pos);s.inspecting?.close()
        if model != nil {
            if case .tile(let id)=drag {model?.diffusion?.selectImage(id)}
            switch drag{
            case .thumb,.marquee,nil,.zoomGroup,.fold,.group,.resize,.tableSize:break
            case .tile where e.clickCount != 2:break
            case .cell(let k):
                drag=nil;s.select(k)
                if model?.outputMode == .gradient || model?.outputMode == .recovery{model?.selectOutput(k)}
                if e.clickCount==2{
                    if let graph=model,graph.count(k.id)>0{s.root.studio.assistant.viewer?.editWeight(k)}
                    else{inspect(k.id)}
                }
                s.refresh();return
            case .axes(let id):
                drag=nil;toggleAxes(id);return
            case .tile(let id),.port(let id,_):
                drag=nil;s.clearSelection();s.focus=id;s.selectedTiles=[id]
                if e.clickCount==2,let t=s.sheet.at(id){
                    if showsTableCard(id){enterTable(t)}else{inspect(id)}
                }
                s.refresh();return
            case .more(let id):drag=nil;menu(id,origin);return
            default:drag=nil;return
            }
        }
        clearFlowHover()
        let extend=e.modifierFlags.contains(.shift)
        let existing=s.selectedTiles,existingGroups=s.selectedGroups,existingPlots=s.selectedPlots
        let option=model==nil && e.modifierFlags.contains(.option)
        if drag==nil && detail==nil {
            baseSelection=extend ? existing:[];baseGroups=extend ? existingGroups:[];basePlots=extend ? existingPlots:[]
            s.clearSelection();s.selectedTiles=baseSelection;s.selectedGroups=baseGroups;s.selectedPlots=basePlots
            s.focus=baseSelection.count==1 && basePlots.isEmpty ? baseSelection.first:nil
            s.note="";drag = .marquee
        }
        switch drag {
        case .plot(let id,let part):beginPlot(id,part,event:e)
        case .resize: break
        case .zoomGroup(let id):
            drag=nil
            if let g=s.sheet.groups?.first(where:{$0.id==id}){enterGroup(g)}
        case .group(let groupID):
            guard let group=s.sheet.groups?.first(where:{$0.id==groupID}) else{drag=nil;return}
            s.clearSelection();s.note=""
            var ids=Set(group.members),groups:Set<Int>=[groupID]
            if extend {
                s.selectedPlots=existingPlots
                ids=existingGroups.contains(groupID) ? existing.subtracting(ids):existing.union(ids)
                groups=existingGroups.symmetricDifference([groupID])
            }else if e.clickCount==1 && existingGroups.contains(groupID) && (ids.isStrictSubset(of:existing) || !existingPlots.isEmpty){
                s.selectedPlots=existingPlots
                if !option {clickSelection=(ids,groupID)}
                ids=existing;groups=existingGroups
            }
            s.selectedTiles=ids;s.selectedGroups=groups
            if e.clickCount==2 {
                drag=nil
                if inOverview {enterGroup(group)} else {s.groupDialog(ids,renaming:group)}
            }
            else if let first=group.members.first,ids.contains(first) {
                drag = .tile(first)
                copyDrag=option
                for t in s.sheet.tiles where ids.contains(t.id){startPositions[t.id]=Pt(x:t.x,y:t.y)}
            }else{drag=nil}
        case .tile(let id):
            s.clearSelection();s.note=""
            if detail != nil || e.clickCount==2 {
                s.focus=id;drag=nil
                if e.clickCount==2 {
                    if showsTableCard(id),let t=s.sheet.at(id) {enterTable(t)}
                    else {s.configure(id)}
                }
            }else{
                copyDrag=option && (showsTableCard(id) || pos.y<(s.sheet.at(id)?.y ?? pos.y)+41)
                var ids=existing,groups=existingGroups
                if extend || existing.contains(id) {s.selectedPlots=existingPlots}
                if extend {
                    ids.formSymmetricDifference([id])
                    if let g=s.sheet.group(for:id){groups.remove(g.id)}
                }else if !ids.contains(id) {ids=[id];groups=[]}
                else if (ids.count>1 || !groups.isEmpty || !existingPlots.isEmpty) && !copyDrag {clickSelection=([id],nil)}
                s.selectedTiles=ids;s.selectedGroups=groups
                s.focus=ids.count==1 && s.selectedPlots.isEmpty ? ids.first:nil
                if !ids.contains(id){drag=nil}
                for t in s.sheet.tiles where ids.contains(t.id) {
                    startPositions[t.id]=Pt(x:t.x,y:t.y)
                }
            }
        case .port(let id,let slot):
            if slot<0 {dragSources=portSources(id)}
            if slot>=0 || !existing.contains(id) {s.clearSelection();s.focus=id}
            s.stop();s.note=""
        case .fold(let id):if detail != nil{inspect(nil);drag=nil;return};s.stop();s.sheet.edit(id){$0.folded.toggle()};s.refresh();if model != nil{s.autosave()};drag=nil
        case .more(let id):menu(id,origin);drag=nil
        case .axes(let id):drag=nil;toggleAxes(id)
        case .vocabulary(let id):
            drag=nil;s.expandInputSources(id)
        case .tableSize(let id):
            if e.clickCount==2{drag=nil;finishSize(id,nil)}
            else if let t=s.sheet.at(id){s.clearSelection();frontTile=id;s.focus=id;resizeBase=rect(t).size}
        case .thumb(let id,_):
            if let t=s.sheet.at(id){thumbOrigin=viewport(t).offset}
        case .invert(let id):s.tracePanel(id);drag=nil
        case .cell(let k):
            drag=nil;s.stop();s.select(k)
            if let t=s.sheet.at(k.id),t.inputRole == .text {s.editSource(t)}
            else if e.modifierFlags.contains(.option) && detail==nil{drag = .cell(k)}
            else if e.clickCount==2 {
                if s.sheet.at(k.id)?.op.root==true{s.editCell(k)}else if s.sheet.at(k.id)?.op == .formula{s.configure(k.id,cell:k)}else{inspect(k.id)}
            }else{s.note=s.address(k)+"　·　值  "+num(s.frame.values[k.id]![k.i])+"　·　右键查看算式和来源"}
        case .marquee:break
        case nil:s.clearSelection();s.note=""
        }
        s.refresh()
    }
    private func moveSelection(by delta:Pt){
        if !s.selectedPlots.isEmpty {plotTranslation=delta}
        for i in s.sheet.tiles.indices {
            guard let start=startPositions[s.sheet.tiles[i].id] else{continue}
            s.sheet.tiles[i].x=start.x+delta.x
            s.sheet.tiles[i].y=start.y+delta.y
        }
    }
    override func mouseDragged(with e:NSEvent){
        guard drag != nil else{return}
        if detail != nil {guard case .thumb=drag else{return}}
        pointer=convert(e.locationInWindow,from:nil)
        let dx=pointer.x-origin.x,dy=pointer.y-origin.y
        if !moved && hypot(dx,dy)<3{return}
        if !moved,movingSelection,!startPositions.isEmpty {
            s.stop()
            if !copyDrag{s.remember()}
            captureGroupFrames()
        }
        moved=true
        switch drag{
        case .plot(_,.resize):movePlot(.resize,dx:dx,dy:dy)
        case .tableSize(let id):
            guard let t=s.sheet.at(id) else{return}
            resizeTile(t,to:NSSize(width:resizeBase.width+dx/mag,height:resizeBase.height+dy/mag))
        case .thumb(let id,let vertical):
            guard let t=s.sheet.at(id) else{return}
            let v=viewport(t),z=detail==nil ? mag:1
            var p=thumbOrigin
            if vertical,let bar=v.vertical{p.y+=dy/z*v.limit.y/(v.body.height-bar.height)}
            if !vertical,let bar=v.horizontal{p.x+=dx/z*v.limit.x/(v.body.width-bar.width)}
            scroll(id,to:p)
        case .resize(let id,let x,let y):
            guard let g=s.sheet.groups?.first(where:{$0.id==id}) else{finishDrag();return}
            let base=g.margins ?? GroupMargins()
            resizePreview=(id,base.resized(x:x,y:y,dx:dx/mag,dy:dy/mag));alignPanes()
        case .tile,.plot(_,.move):
            if copyDrag {break}
            moveSelection(by:Pt(x:dx/mag,y:dy/mag))
            alignPanes()
        case .marquee:updateMarquee()
        case .port(let id,let slot):
            let dest=hit(world(pointer))
            var hint=""
            if case .port(let n,let k)=dest,n != id,(k<0) != (slot<0),let t=s.sheet.at(k<0 ? id:n){
                hint="接入 "+t.name+" · "+t.portTitles[k<0 ? slot:k]
            }
            if s.note != hint {s.note=hint;s.root.help.needsDisplay=true}
        default:break
        }
        needsDisplay=true
    }
    override func mouseUp(with e:NSEvent){
        defer{finishDrag();s.refresh()}
        if case let .plot(id,part)=drag,!movingSelection {
            commitPlot(id,part,at:world(convert(e.locationInWindow,from:nil)))
            return
        }
        if !moved,let point=clickedPoint {locate(point);return}
        if !moved,let id=clickedPlot {s.clearSelection();s.selectedPlots=[id];return}
        if case .tile=drag,!moved,let pick=clickSelection {
            s.selectedPlots=[]
            s.selectedTiles=pick.ids;s.activeGroup=pick.group
            s.focus=pick.ids.count==1 ? pick.ids.first:nil
            return
        }
        if movingSelection,moved {
            if copyDrag {
                pointer=convert(e.locationInWindow,from:nil)
                if hypot(pointer.x-origin.x,pointer.y-origin.y)>=3 {
                    dropCopies(Set(startPositions.keys))
                }
                return
            }
            pointer=convert(e.locationInWindow,from:nil)
            moveSelection(by:Pt(x:(pointer.x-origin.x)/mag,y:(pointer.y-origin.y)/mag))
            if !startPositions.isEmpty {
                var drop=world(pointer)
                // A plot can be far from its selected table. Use the table's
                // moving anchor for group membership when it was not grabbed.
                if case .plot=drag,let tile=s.sheet.tiles.first(where:{startPositions[$0.id] != nil}) {
                    let r=rect(tile);drop=Pt(x:r.midX,y:r.midY)
                }
                commitMembers(Set(startPositions.keys),at:drop)
            }
            if !s.selectedPlots.isEmpty {
                // A group edge can constrain the final offset of the whole block.
                var delta=plotTranslation
                if let (id,start)=startPositions.first,let end=s.sheet.at(id){
                    delta=Pt(x:end.x-start.x,y:end.y-start.y)
                }
                plotTranslation = .zero
                let chosen=s.selectedPlots
                var plots=s.sheet.plots ?? []
                for i in plots.indices where chosen.contains(plots[i].id) {
                    plots[i].x+=delta.x;plots[i].y+=delta.y
                }
                if startPositions.isEmpty {
                    s.editPlots{$0=plots};s.selectedPlots=chosen;return
                }
                guard plots.allSatisfy({abs($0.x)<1e6 && abs($0.y)<1e6}) else{s.undo();return}
                s.sheet.plots=plots
            }
            s.autosave();return
        }
        if let (id,size)=sizePreview{finishSize(id,size);return}
        if let size=resizePreview{ s.setGroupMargins(size.margins,for:size.id);return }
        if case let .cell(src)=drag,moved{
            let pos=world(convert(e.locationInWindow,from:nil))
            if case let .cell(dest)=hit(pos),dest.id != src.id{
                finishDrag();needsDisplay=true
                s.configure(dest.id,cell:dest,source:src)
            }
            return
        }
        if case .marquee=drag,moved {
            pointer=convert(e.locationInWindow,from:nil)
            updateMarquee()
        }
        if case let .port(id,slot)=drag {
            let point=convert(e.locationInWindow,from:nil),pos=world(point)
            s.note=""
            if slot<0,case let .plot(key,_)=hit(pos){s.linkPlot(key,id);return}
            if case let .port(other,port)=hit(pos),other != id,(port<0) != (slot<0){
                if slot<0 {s.connect(id,other,port)}else{s.connect(other,id,slot)}
            }else if slot<0{
                if moved,let target=hit(pos),case let .cell(k)=target,k.id != id,let dest=s.sheet.at(k.id),dest.op.root{
                    s.configure(k.id,from:id)
                }else if moved,case let .tile(other)=hit(pos),let t=s.sheet.at(other),other != id,t.op.root{
                    s.configure(other,from:id)
                }else if moved,case let .tile(other)=hit(pos),let t=s.sheet.at(other),other != id,!t.op.root {
                    let m=NSMenu()
                    for (i,name) in t.portTitles.enumerated(){m.act("接入 "+t.name+" · "+name){self.s.connect(id,other,i)}}
                    m.popUp(positioning:nil,at:point,in:self)
                }else{
                    pointer=point;displayIfNeeded()
                    addMenu(at:Pt(x:pos.x+42,y:pos.y-64),from:id,endpoint:point)
                }
            }else{inputMenu(id,slot,point)}
        }
    }
    override func rightMouseDown(with e:NSEvent){
        stopGroupMotion(refreshHits:true)
        let p=convert(e.locationInWindow,from:nil)
        if s.feed != nil {
            switch hit(world(p)){
            case .group(let gid),.resize(let gid,_,_):
                guard let g=s.sheet.groups?.first(where:{$0.id==gid}) else{return}
                let m=NSMenu();groupActions(m,ids:Set(g.members),header:gid);m.removeItem(at:m.numberOfItems-1)
                m.popUp(positioning:nil,at:p,in:self)
            case .cell(let k) where detail==nil && s.selectedTiles.count>1 && s.selectedTiles.contains(k.id):
                menu(k.id,p)
            case .cell(let k):
                s.select(k)
                // A per-cell formula is meaningful only for a stable snapshot.
                if s.root.modelView?.streaming != true{s.peek(k,p,full:true)}
            case .tile(let id),.more(let id),.fold(let id):menu(id,p)
            default:break
            }
            return
        }
        if let (key,_)=wire(at:world(p)){
            let m=wireMenu(key,at:world(p))
            m.popUp(positioning:nil,at:p,in:self);return
        }
        switch hit(world(p)){
        case .plot(let id,_):
            if let chart=s.sheet.plots?.first(where:{$0.id==id}) {chartMenu(chart).popUp(positioning:nil,at:p,in:self)}
        case .group(let groupID),.resize(let groupID,_,_):
            guard let g=s.sheet.groups?.first(where:{$0.id==groupID}) else{return}
            let m=NSMenu();groupActions(m,ids:Set(g.members),header:g.id);m.removeItem(at:m.numberOfItems-1)
            m.popUp(positioning:nil,at:p,in:self)
        case .cell(let cell):
            if let t=s.sheet.at(cell.id),t.inputRole == .text || t.inputRole == .vocabulary {s.select(cell);menu(t.id,p);return}
            if detail==nil && s.selectedTiles.count>1 && s.selectedTiles.contains(cell.id) {
                let m=NSMenu()
                groupActions(m,ids:s.selectedTiles)
                plotChoices(m,at:world(p),from:s.sheet.tiles.filter{s.selectedTiles.contains($0.id)}.map(\.id))
                m.act("查看算式和来源"){self.s.stop();self.s.select(cell);self.s.peek(cell,p,full:true)}
                m.popUp(positioning:nil,at:p,in:self)
            }else{s.stop();s.select(cell);s.peek(cell,p,full:true)}
        case .tile(let n),.more(let n),.fold(let n),.axes(let n),.tableSize(let n),.thumb(let n,_),.vocabulary(let n):menu(n,p)
        case .port(let n,let k) where k>=0:inputMenu(n,k,p)
        default:addMenu(at:world(p),context:true)
        }
    }
    override func scrollWheel(with event:NSEvent){
        guard drag==nil else{return}
        if detail==nil && (event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)) {
            zoom(to:mag*exp(-event.scrollingDeltaY*0.012),at:convert(event.locationInWindow,from:nil))
        }else{stopGroupMotion();scrollCanvasOrTable(event)}
    }
    override func magnify(with e:NSEvent){guard drag==nil else{return};zoom(to:mag*(1+e.magnification),at:convert(e.locationInWindow,from:nil))}
    override func resignFirstResponder()->Bool {
        endSelectionMove()
        return super.resignFirstResponder()
    }
    override func keyUp(with e:NSEvent){
        if selectionMove?.key==e.keyCode {endSelectionMove();return}
        super.keyUp(with:e)
    }
    override func keyDown(with e:NSEvent){
        if (e.keyCode==36 || e.keyCode==76),canCreateFirstTable,
           e.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
            if !e.isARepeat {firstTableButton.performClick(nil)}
            return
        }
        if model != nil{
            if moveWithArrow(e){return}
            if e.keyCode==53,drag != nil {
                if movingSelection {moveSelection(by:.zero)}
                finishDrag();s.refresh();return
            }
            if e.keyCode==53 {
                if detail != nil{inspect(nil)}else{s.clearSelection();s.refresh()}
            }
            return
        }
        if handleCopyKey(e){return}
        if groupMotion != nil {
            stopGroupMotion()
            if e.keyCode==53{return}
        }
        if moveWithArrow(e){return}
        if e.keyCode==53 {
            if movingSelection,moved,!copyDrag,!startPositions.isEmpty {finishDrag();s.undo();return}
            if case .port=drag {finishDrag();s.note="";s.refresh();return}
            if case .plot=drag {finishDrag();s.refresh();return}
            if copyDrag {finishDrag();s.refresh();return}
            if case .tableSize=drag {finishDrag();s.refresh();return}
            if case .resize=drag {finishDrag();s.refresh();return}
            if case .marquee=drag {
                s.selectedTiles=baseSelection;s.selectedGroups=baseGroups;s.selectedPlots=basePlots
                s.focus=baseSelection.count==1 && basePlots.isEmpty ? baseSelection.first:nil
                finishDrag();s.refresh();return
            }
            if s.running || s.busy{s.stop();return}
            if detail != nil{inspect(nil);return}
            finishDrag();s.clearSelection();s.tell("");return
        }
        if (e.keyCode==51 || e.keyCode==117) && drag==nil {
            // Cell inspection and wire focus never authorize deleting a whole table.
            if detail==nil {s.remove(s.selectedTiles,plots:s.selectedPlots)}
            return
        }
        if e.keyCode==36,let k=s.selected{s.editCell(k);return}
        super.keyDown(with:e)
    }
    // Keep the insertion position in world coordinates. The menu follows
    // the release point in view coordinates, regardless of pan and zoom.
    func portMenuOrigin(_ tip:Pt,size:CGSize)->Pt{
        let area=bounds.intersection(workArea).insetBy(dx:5,dy:5)
        guard !area.isEmpty else{return tip}
        let gap:CGFloat=12
        let right=tip.x+gap,left=tip.x-gap-size.width
        let x=right+size.width<=area.maxX ? right:left
        let y=tip.y-16
        return Pt(x:max(area.minX,min(x,area.maxX-size.width)),
                  y:max(area.minY,min(y,area.maxY-size.height)))
    }
    func addMenu(at pt:Pt,from:Int?=nil,anchor:NSView?=nil,context:Bool=false,endpoint:Pt?=nil){
        if detail != nil {inspect(nil)}
        let m=operationMenu(at:pt,from:from,context:context)
        let origin:Pt
        if let endpoint {origin=portMenuOrigin(endpoint,size:m.size)}
        else{origin=anchor==nil ? screen(Rect(origin:pt,size:.zero)).origin:Pt(x:0,y:34)}
        m.popUp(positioning:nil,at:origin,in:anchor ?? self)
    }
    func operationMenu(at pt:Pt,from:Int?=nil,context:Bool=false)->NSMenu{
        let m=NSMenu()
        if context {groupActions(m,ids:s.selectedTiles)}
        let ids=from.map{dragSources.first==$0 ? dragSources:portSources($0)} ?? []
        let limit=ExpressionReader.letters.count
        if ids.count>limit {
            let item=m.addItem(withTitle:"自由表格（最多 \(limit) 张来源表）",action:nil,keyEquivalent:"")
            item.useSymbol("tablecells");item.isEnabled=false
        }else{
            m.act("自由表格…",symbol:"tablecells"){
                self.s.configure(self.s.sheet.next,at:pt,from:from,sources:ids)
            }
        }
        let sources=from.map{[$0]} ?? s.sheet.tiles.filter{s.selectedTiles.contains($0.id)}.map(\.id)
        plotChoices(m,at:pt,from:sources)
        let presets=m.addItem(withTitle:"预设",action:nil,keyEquivalent:"")
        presets.submenu=presetChoiceMenu(at:pt,from:from,sources:ids)
        presets.useSymbol("square.grid.2x2")
        if from==nil && model==nil && detail==nil {
            m.act("连接组 Skill 库…",symbol:"square.stack.3d.up"){
                self.s.showSkillPanel(at:context ? pt:nil)
            }
            if !context {addSkillSave(to:m,ids:s.selectedTiles)}
        }
        return m
    }
    func presetChoiceMenu(at pt:Pt,from:Int?,sources ids:[Int])->NSMenu{
        let shortcuts=NSMenu()
        do {
            let all=try s.presets.list()
            let custom=all.filter{!$0.builtIn && (from==nil || !$0.op.root)}
            for item in custom {
                shortcuts.act(item.name){self.insertPreset(item,at:pt,from:from)}
            }
            if !custom.isEmpty {shortcuts.addItem(.separator())}
            addBuiltIns(shortcuts,at:pt,from:from,sources:ids,ops:all.filter(\.builtIn).map(\.op))
        }catch{
            addBuiltIns(shortcuts,at:pt,from:from,sources:ids,ops:Op.allCases)
            s.tell(error.localizedDescription)
        }
        return shortcuts
    }
    func insertPreset(_ item:TablePreset,at point:Pt,from source:Int?=nil){
        do {
            let id=s.sheet.next
            var t=try item.makeTile(id:id,at:placement(point))
            if let source,!t.wires.isEmpty{t.wires[t.op == .mat ? 1:0]=source}
            var next=s.sheet;next.tiles.append(t)
            try s.apply(next);reveal(id);s.autosave()
        }catch{s.tell(error.localizedDescription)}
    }
    func addBuiltIns(_ shortcuts:NSMenu,at pt:Pt,from:Int?,sources:[Int]=[],ops:[Op]){
        func append(_ op:Op,to menu:NSMenu){
            if op.tensor || op == .selectMask || op == .sigmoid {
                menu.act(op.name+"…"){
                    self.s.configure(self.s.sheet.next,at:pt,from:from,sources:Array(sources.prefix(op.ports.count)),operation:op)
                }
            }else{
                menu.act(op.name+(op == .mat && from != nil ? "…":"")){self.s.add(op,pt,from:from)}
            }
        }
        for group in [[Op.input,.weight,.target],[.mat,.add,.mul,.transpose,.scale,.lookup,.lookupRows],[.silu,.tanh,.relu,.sigmoid,.rms,.softmax,.causal],[.output,.ce,.nll,.mse,.meanLoss]]{
            if group.first!.root && from != nil {continue}
            if let last=shortcuts.items.last,!last.isSeparatorItem {shortcuts.addItem(.separator())}
            for op in group where ops.contains(op){append(op,to:shortcuts)}
            if group.first == .mat {
                let sections:[(String,[Op])]=[("形状与取值",[.window,.concat,.reshape,.broadcast,.slice,.batchMat,.topK,.selectMask]),
                                              ("按轴归约",[.sumAxis,.meanAxis,.maxAxis])]
                for (title,group) in sections {
                    let items=NSMenu()
                    for op in group where ops.contains(op){append(op,to:items)}
                    if !items.items.isEmpty {shortcuts.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=items}
                }
            }
        }
    }
    func inputMenu(_ id:Int,_ k:Int,_ pt:Pt){
        guard let node=s.sheet.at(id) else{return}
        let m=NSMenu();m.addItem(withTitle:node.name+" · "+node.portTitles[k],action:nil,keyEquivalent:"")
        if node.wires[k] != nil {m.act("断开此连线",symbol:"minus.circle"){self.s.modify{$0.edit(id){$0.wires[k]=nil}}}}
        for tile in s.sheet.tiles where tile.id != id && !tile.op.loss {
            m.act((tile.id==node.wires[k] ? "✓ ":"")+s.sheet.displayName(tile)+"　"+(s.plan.shapes[tile.id]?.info ?? "待连接")){self.s.connect(tile.id,id,k)}
        }
        m.popUp(positioning:nil,at:pt,in:self)
    }
    func tileColorMenu(_ tile:Tile)->NSMenuItem {
        CanvasColors.menu(tile.tintID){[weak self] in self?.s.setTint($0,tile:tile.id)}
    }
    func menu(_ id:Int,_ pt:Pt){
        tableMenu(id,pt)?.popUp(positioning:nil,at:pt,in:self)
    }
    func tableMenu(_ id:Int,_ pt:Pt)->NSMenu?{
        guard let t=s.sheet.at(id) else{return nil}
        let m=NSMenu()
        func addAxes(){
            m.act("横竖切换",symbol:"arrow.triangle.2.circlepath"){self.toggleAxes(id)}
        }
        func addFullSize(){
            m.act("原尺寸查看表格",symbol:"arrow.up.left.and.arrow.down.right"){self.inspect(id)}
        }
        func addFold(){
            m.act(t.folded ? "展开表格":"收起表格",symbol:t.folded ? "chevron.down":"chevron.up"){
                if self.model==nil{self.s.stop()}
                self.s.sheet.edit(id){$0.folded.toggle()};self.s.refresh();if self.model != nil{self.s.autosave()}
            }
        }
        if model != nil{
            if detail==nil {
                groupActions(m,ids:s.selectedTiles.contains(id) ? s.selectedTiles:[id])
                m.addItem(tileColorMenu(t))
                if t.viewW != 668 || t.viewH != 209 {m.act("恢复表格大小",symbol:"arrow.counterclockwise"){self.finishSize(id,nil)}}
            }
            if !t.folded || detail != nil {addAxes()}
            if detail==nil{addFullSize();addFold()}
            addModelCommands(id,to:m)
            return m
        }
        if detail==nil {groupActions(m,ids:s.selectedTiles.contains(id) ? s.selectedTiles:[id])}
        if detail==nil && t.inputRole != .text && t.inputRole != .vocabulary {
            let ids=s.selectedTiles.contains(id) ? s.sheet.tiles.filter{s.selectedTiles.contains($0.id)}.map(\.id):[id]
            plotChoices(m,at:Pt(x:rect(t).maxX+86,y:rect(t).minY),from:ids)
        }
        m.addItem(tileColorMenu(t))
        if s.plan.shapes[id] != nil && t.inputRole != .text {
            addAxes()
            if t.viewW != nil || t.viewH != nil {m.act("恢复表格大小",symbol:"arrow.counterclockwise"){self.finishSize(id,nil)}}
        }
        if let lookup=s.sheet.sourceLookup(t.id),!s.sheet.words.isEmpty {
            m.act("在工程中展开输入来源",symbol:"point.3.connected.trianglepath.dotted"){self.s.expandInputSources(lookup.id)}
        }
        addFullSize()
        if !t.op.root && t.op != .formula && [.mat,.mul,.add,.silu,.relu,.tanh,.scale,.output,.transpose].contains(t.op){
            m.act("转为自由公式…",symbol:"function"){self.s.configure(id,asFormula:true)}
        }
        if t.canSample {m.addItem(samplingMenu(t))}
        if t.sampler==nil {m.act(t.inputRole == .vocabulary ? "搜索词库…":t.inputRole == .tokens || t.inputRole == .text ? "编辑原文…":"设置 "+t.name+"…",symbol:t.inputRole == .vocabulary ? "magnifyingglass":"pencil"){self.s.configure(id)}}
        if s.plan.shapes[id] != nil {
            m.act("反推报告…",symbol:"list.bullet.rectangle"){self.s.tracePanel(id)}
        }
        for (i,name) in t.portTitles.enumerated(){m.act(name+" · 选择或断开来源…",symbol:"link"){self.inputMenu(id,i,pt)}}
        m.addItem(.separator())
        addFold()
        m.act("复制表格",symbol:"doc.on.doc"){let next=self.s.sheet.next;let pos=self.placement(Pt(x:t.x+45,y:t.y+60));self.s.modify{$0.tiles.append(t.duplicated(next,at:pos))};self.reveal(next)}
        m.act("删除表格",symbol:"trash"){self.s.remove(id)}
        return m
    }
}


extension Studio {
    func column(_ t:Tile,_ col:Int)->String {sheet.column(t,col)}
    func row(_ t:Tile,_ row:Int)->String {sheet.row(t,row)}
}

extension Sheet {
    func column(_ t:Tile,_ col:Int)->String{
        if t.inputRole == .vocabulary {return "词条"}
        if t.inputRole == .columnWeights && col<words.count {return String(col)+"·"+words[col]}
        if let names=t.columnNames,col<names.count,!names[col].isEmpty{return names[col]}
        if t.inputRole == .rowWeights {return "维 "+String(col+1)}
            var name="列 \(col+1)"
            if t.op.loss {name="平均"}
            else if !words.isEmpty && t.op != .weight,let seq=tokenInput,col<seq.data.count,seq.data[col]>=0,seq.data[col]<Float(words.count){
                if t.op != .transpose{name="\(col+1)·"+words[Int(seq.data[col])]}
            }else if t.op == .weight && t.name=="词嵌入权重" && col<words.count{
                name="\(col)·"+words[col]
            }
        return name
    }
    func row(_ t:Tile,_ row:Int)->String{

        if t.inputRole == .vocabulary {return String(row)}
        if t.inputRole == .tokens {return "词号"}
        if t.inputRole == .rowWeights && row<words.count {return String(row)+"·"+words[row]}
        if let names=t.rowNames,row<names.count,!names[row].isEmpty{return names[row]}
            var lbl=t.op == .weight ? "出\(row+1)":t.op.loss ? "损失":"维\(row+1)"
            if (t.op == .softmax || t.name=="词表分数" || t.name=="词表权重") && row<words.count{lbl="\(row)·"+words[row]}
            
            if (t.op == .causal || t.op == .transpose || t.name=="自注意力分数" || t.name=="缩放分数"), let x=tokenInput,row<x.data.count,x.data[row]>=0,x.data[row]<Float(words.count){lbl="\(row+1)·"+words[Int(x.data[row])]}
        return lbl
    }
}
