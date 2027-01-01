import AppKit
final class MenuItem:NSMenuItem {
    var block:()->Void
    init(_ s:String,_ key:String="",_ action:@escaping ()->Void){
        block=action
        super.init(title:s,action:#selector(runBlock),keyEquivalent:key);target=self
    }
    @objc func runBlock(){block()}
    required init(coder:NSCoder){fatalError()}
}
extension NSMenu {
    func act(_ s:String,_ key:String="",symbol:String?=nil,_ f:@escaping ()->Void){
        let item=MenuItem(s,key,f)
        if let symbol{item.useSymbol(symbol)}
        addItem(item)
    }
}
extension NSMenuItem {
    func useSymbol(_ name:String){
        image=NSImage(systemSymbolName:name,accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:13,weight:.regular))
    }
}

// The transparent AppKit title bar and content have separate hit targets.
// Resolve the gesture at the window boundary, before either consumes it.
final class StudioWindow:NSWindow {
    override func performKeyEquivalent(with e:NSEvent)->Bool{
        if let root=contentView as? Root,root.modelView != nil,
           e.modifierFlags.intersection([.command,.option,.control,.shift]) == [.command],
           let editor=firstResponder as? NSTextView{
            switch e.charactersIgnoringModifiers?.lowercased(){
            case "c":editor.copy(nil);return true
            case "v" where editor.isEditable:editor.paste(nil);return true
            case "a":editor.selectAll(nil);return true
            case "x" where editor.isEditable:editor.cut(nil);return true
            case "z" where editor.isEditable:editor.undoManager?.undo();return true
            default:break
            }
        }
        return super.performKeyEquivalent(with:e)
    }
    private var priorZoom:(original:Rect,expanded:Rect)?
    override func sendEvent(_ event:NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2,
           !styleMask.contains(.fullScreen), attachedSheet == nil,
           let root=contentView as? Root,
           root.isZoomArea(root.convert(event.locationInWindow,from:nil)) {
            let previous=frame,restore=isZoomed
            zoom(nil)
            if restore {
                // AppKit may raise a 580 pt high window to 600 pt on restore.
                if let saved=priorZoom,previous==saved.expanded,
                   screen?.visibleFrame.contains(saved.original)==true,frame != saved.original {
                    setFrame(saved.original,display:true)
                }
                priorZoom=nil
            }else{
                priorZoom=(previous,frame)
            }
            return
        }
        super.sendEvent(event)
    }
}

final class Root:DarkView {
    unowned let studio:Studio
    let canvas:Canvas
    var buttons=[String:Tool]()
    let deck=Deck(frame:.zero)
    lazy var modes=ModePicker(studio)
    lazy var metrics=LossStrip(studio)
    lazy var batchProgress=BatchProgress(studio)
    let modeDivider=Ink(),legend=ModeLegend(frame:.zero),help=Ink()
    let notice=OperationNotice()
    let scope=TraceSwitch(frame:.zero)
    lazy var traceButton=AssistantAction("",.detail){[weak self] in
        guard let s=self?.studio else{return}
        if s.assistant.tracing{s.assistant.cancel()}else if s.recoveryMap.edition==nil{s.openRecovery()}
    }
    let archive=label("未命名",13,white)
    let structure=ProjectSummaryView()
    let readouts=WorkspaceReadouts()
    let modeInset=ModeInset()
    lazy var modePane=WorkspaceFloat.surface(modeInset)
    lazy var navigator=CanvasNavigator(canvas)
    weak var arrangementItem:NSMenuItem?
    lazy var mapPane=glass(navigator,radius:16)
    var showsMap=true {didSet{needsLayout=true;syncMap()}}
    private func syncMap(){
        syncArrangement()
        let hide = !showsMap || (canvas.s.sheet.tiles.isEmpty && canvas.s.sheet.plots==nil) || canvas.detail != nil
        if mapPane.isHidden != hide {navigator.end();mapPane.isHidden=hide;(modelValidation ?? validation)?.place()}
        if !hide {navigator.needsDisplay=true}
    }
    private(set) var validation:ValidationPanel?
    private(set) var modelValidation:ValidationPanel?
    private var dockLeft=false
    var validationVisible:Bool{
        if let panel=modelValidation {return panel.host?.isHidden==false}
        return validation != nil
    }
    func toggleValidation(){
        guard let panel=modelValidation,let host=panel.host else{toggleProjectValidation();return}
        if !host.isHidden {
            // Do not leave generation running without a visible stop control.
            if let viewer=studio.assistant.viewer,viewer.job != nil,viewer.view.folder != nil{viewer.cancel()}
            window?.makeFirstResponder(canvas)
        }
        host.isHidden.toggle()
        modelView?.showValidation.isHidden = !host.isHidden
        modelView?.needsLayout=true
        if !host.isHidden{panel.setCollapsed(false,animated:false);panel.sync()}
        studio.validationItem?.state=validationVisible ? .on:.off
        needsLayout=true
    }
    func toggleProjectValidation(){
        let enabled=validation == nil
        if let panel=validation {
            dockLeft=panel.left
            panel.detach()
            validation=nil
            window?.makeFirstResponder(canvas)
        }else{
            let panel=ValidationPanel(self,left:dockLeft)
            validation=panel
            panel.install()
            panel.host?.isHidden=modelView != nil
            panel.sync()
            studio.assistant.automaticValidation()
        }
        canvas.syncFirstTableButton()
        if modelView==nil{studio.validationItem?.state=enabled ? .on:.off}
        needsLayout=true
    }
    var compact:Bool{bounds.width<1100}
    private var smallMap:Bool{bounds.width<946}
    // Leave room for the full, centred Loss strip before adding decorative symbols.
    private var trainingSymbols:Bool{bounds.width >= 2*(20+98+98+104+30)+480}
    // The ordinary window shares its transparent title bar with our controls.
    // In a full-screen Space the system can put a separate bar over that strip.
    private let headerHeight:CGFloat=52
    private(set) var headerY:CGFloat=0
    var top:CGFloat {headerY+headerHeight}
    private var fullScreen=false
    private var contentObservation:NSKeyValueObservation?
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        contentObservation=nil
        guard let window else{return}
        fullScreen=window.styleMask.contains(.fullScreen)
        contentObservation=window.observe(\.contentLayoutRect,options:[.new]){[weak self] _,_ in
            // AppKit can complete the toolbar animation after the frame change.
            MainActor.assumeIsolated {self?.needsLayout=true}
        }
    }
    func refreshWindow(fullScreen:Bool?=nil){
        if let fullScreen {self.fullScreen=fullScreen}
        needsLayout=true
        needsDisplay=true
        for child in [archive as NSView,batchProgress,readouts,studio.resources.summary,metrics,metrics.preview,canvas,deck,navigator] {
            child.needsDisplay=true
        }
        for key in ["lr","step","go"] {buttons[key]?.needsDisplay=true}
        metrics.needsLayout=true
        deck.invalidateSurfaces()
    }
    static func headerOffset(fullScreen:Bool,layoutTop:CGFloat,safeTop:CGFloat,screenOverlap:CGFloat)->CGFloat {
        guard fullScreen else{return 0}
        return ceil(max(0,layoutTop,safeTop,screenOverlap))
    }
    private func systemHeaderOffset()->CGFloat {
        guard let window else{return 0}
        let guide=window.contentLayoutRect
        // contentLayoutRect is in window coordinates. Root is flipped.
        let layoutTop=guide.isEmpty ? 0:convert(guide,from:nil).minY
        var overlap:CGFloat=0
        if let screen=window.screen,screen.safeAreaInsets.top>0 {
            let topOnScreen=window.convertToScreen(convert(bounds,to:nil)).maxY
            overlap=screen.safeAreaInsets.top-max(0,screen.frame.maxY-topOnScreen)
        }
        return Self.headerOffset(fullScreen:fullScreen || window.styleMask.contains(.fullScreen),layoutTop:layoutTop,safeTop:safeAreaInsets.top,screenOverlap:overlap)
    }

    private(set) weak var modelView:ModelHeader?
    private var projectMap=true
    private var projectTitle=""
    private var projectPanels=[NSWindow]()
    private func showProjectControls(_ enabled:Bool){
        if enabled {batchProgress.sync()}else{batchProgress.isHidden=true}
        for element in [modePane,help,metrics,archive,
                        buttons["lr"],buttons["step"],buttons["go"],validation?.host,studio.welcome] as [NSView?]{
            element?.isHidden = !enabled
        }
        syncTraffic()
    }
    private weak var modelTools:NSView?
    func enterModel(_ view:ModelHeader,tools:NSView?=nil){
        notice.dismiss()
        projectTitle=studio.window.title
        projectMap=showsMap
        projectPanels=[studio.pendingInspector?.window,studio.vocabularyWindow,studio.lossWindow,studio.assistant.panel.window].compactMap{$0}.filter{$0.isVisible}
        for window in projectPanels {window.orderOut(nil)}
        modelView=view
        navigator.end()
        showProjectControls(false)
        addSubview(view)
        readouts.install(view.structure)
        view.needsLayout=true
        view.graph.attach(to:studio)
        view.graph.outputChanged={[weak self] in self?.syncModelModes()}
        syncModelModes()
        if let tools {
            modelTools=tools;addSubview(tools)
            view.showValidation.isHidden=true
            canvas.setAccessibilityLabel("扩散推理路径")
            needsLayout=true;layoutSubtreeIfNeeded();sync()
            return
        }
        let panel=ValidationPanel(self,left:validation?.left ?? dockLeft,model:view)
        modelValidation=panel
        panel.install()
        panel.sync()
        view.showValidation.isHidden=true
        view.showValidation.actionBlock={[weak self] in self?.toggleValidation()}
        canvas.setAccessibilityLabel("模型推理路径")
        needsLayout=true;layoutSubtreeIfNeeded();sync()
    }
    private func syncModelModes(){
        guard let graph=modelView?.graph else{return}
        modes.sync()
        scope.isHidden = graph.outputMode != .recovery
        scope.selectedSegment=graph.localRecovery ? 0:1
        scope.showsTrailingDivider=false;traceButton.isHidden=true;traceButton.frame = .zero
        syncLegendHelp();needsLayout=true
        let hidden=graph.outputAnalysis==nil
        if modePane.isHidden != hidden {modePane.isHidden=hidden;needsLayout=true}
        legend.needsDisplay=true
    }
    func leaveModel(closingWindow:Bool=false){
        navigator.end()
        if let panel=modelValidation {
            if validation==nil{dockLeft=panel.left}
            panel.detach();modelValidation=nil
        }
        modelTools?.removeFromSuperview();modelTools=nil
        canvas.model?.detach()
        modelView=nil
        if closingWindow {
            projectPanels.removeAll()
            return
        }
        readouts.install(structure)
        studio.window.title=projectTitle
        showsMap=projectMap
        showProjectControls(true)
        for window in projectPanels where !studio.testing && !studio.workspaceInBackground{window.orderFront(nil)}
        projectPanels=[]
        canvas.setAccessibilityLabel("模型计算区")
        needsLayout=true;layoutSubtreeIfNeeded()
        studio.refresh()
    }
    func isZoomArea(_ point:Pt)->Bool {
        if let view=modelView{return point.y>=headerY && point.y<top && point.x>(view.frame.minY>40 ? 16:92) && (view.showValidation.isHidden || point.x<view.showValidation.frame.minX)}
        guard bounds.contains(point),point.y >= headerY,point.y < top,point.x >= 88,
              !metrics.frame.contains(point),batchProgress.isHidden || !batchProgress.frame.contains(point) else{return false}
        return !["lr","step","go"].contains{buttons[$0]?.frame.contains(point)==true}
    }

    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {
        archiveProposal(sender.draggingPasteboard,mask:sender.draggingSourceOperationMask)
    }
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {
        archiveProposal(sender.draggingPasteboard,mask:sender.draggingSourceOperationMask)
    }
    override func draggingExited(_ sender:NSDraggingInfo?){markArchiveDrop(false)}
    override func draggingEnded(_ sender:NSDraggingInfo){markArchiveDrop(false)}
    override func prepareForDragOperation(_ sender:NSDraggingInfo)->Bool {
        draggingUpdated(sender) == .copy
    }
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        consumeDrop(sender.draggingPasteboard)
    }
    init(studio s:Studio){
        studio=s;canvas=Canvas(studio:s)
        super.init(frame:.zero)
        wantsLayer=true
        registerForDraggedTypes([.fileURL])
        for v in [deck as NSView,canvas,mapPane,modePane,metrics,archive,batchProgress,readouts,help,notice]{addSubview(v)}
        readouts.install(structure)
        archive.lineBreakMode = .byTruncatingMiddle
        archive.font=ui(13,.semibold)
        archive.isSelectable=false
        canvas.wantsLayer=true
        deck.wantsLayer=true
        for v in [canvas as NSView,deck as NSView] {
            v.clipsToBounds=true
            v.layer?.masksToBounds=true
        }
        scope.change={[weak self] local in
            if let graph=self?.modelView?.graph {graph.localRecovery=local}
            else {self?.studio.scopeRecovery(local)}
        }
        scope.setAccessibilityLabel("反推范围")
        for control in [modes as NSView,scope,traceButton,modeDivider,legend]{modeInset.addSubview(control)}
        scope.isHidden=true;traceButton.isHidden=true
        modeDivider.passThrough=true;help.passThrough=true
        modeDivider.render={box in
            line(Pt(x:box.midX,y:0),Pt(x:box.midX,y:box.height),C.white.withAlphaComponent(0.16))
        }
        help.render={[weak self] in self?.paintHelp($0)}
        let zoom=NavigatorButton("100%"){[weak s] in s?.canvas.zoom(to:1,animated:true)}
        let fit=NavigatorButton("适合窗口","arrow.up.left.and.arrow.down.right"){[weak s] in s?.canvas.fit(animated:true)}
        let arrange=NavigatorButton("自动排布",Canvas.arrangementSymbol){[weak s] in s?.canvas.autoArrange()}
        let traffic=NavigatorButton("流量","line.3.horizontal"){[weak s] in
            guard let s else{return}
            if let graph=s.canvas.model{graph.end()}
            else{s.setTraffic(!s.showsTraffic)}
        }
        zoom.setAccessibilityLabel("缩放比例，恢复原始尺寸")
        fit.toolTip="适合窗口 · ⌘0"
        buttons["zoom"]=zoom;buttons["fit"]=fit;buttons["arrange"]=arrange;buttons["traffic"]=traffic
        navigator.install(zoom,fit,arrange,traffic)
        buttons["lr"]=StudioButton(.quiet,"训练设置","slider.horizontal.3"){[weak s] in s?.trainingSettings()}
        buttons["step"]=StudioButton(.secondary,"训练 1 步","forward.end.fill"){[weak s] in s?.train(false)}
        buttons["go"]=StudioButton(.primary,"连续训练","play.fill"){[weak s] in s?.train(true)}
        for key in ["lr","step","go"] {addSubview(buttons[key]!)}
        syncTraffic()
        buttons["zoom"]?.toolTip="点击回到 100% · 双指缩放或按 ⌘ 滚动"
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        let w=bounds.width,h=bounds.height
        guard w>0,h>0 else{return}
        let inset=systemHeaderOffset()
        if headerY != inset {headerY=inset;needsDisplay=true}
        let margin:CGFloat=compact ? 14:20
        let titleX:CGFloat=headerY>=52 ? margin:(w<920 ? 92:96)
        let goWidth:CGFloat=trainingSymbols ? 104:72
        let stepWidth:CGFloat=trainingSymbols ? 98:70
        let settingsWidth:CGFloat=trainingSymbols ? 98:70
        let titleGap:CGFloat=w<920 ? 10:14
        let side=max(margin+goWidth+stepWidth+settingsWidth+30,titleX+titleGap+154)
        let maxStats=max(0,w-2*side)
        let statsWidth=min(maxStats,metrics.hasSeries && maxStats>=420 ? 480:356)
        let statsX=bounds.midX-statsWidth/2
        let titleWidth=max(0,statsX-titleX-titleGap)
        if let view=modelView{put(view,0,headerY,w,headerHeight)}
        let y:CGFloat=headerY+(headerHeight-40)/2
        updateTrainingButtons()
        var right=w-margin
        func align(_ name:String,_ width:CGFloat){
            right-=width
            put(buttons[name]!,right,y,width,40)
            right-=10
        }
        align("go",goWidth)
        align("step",stepWidth)
        align("lr",settingsWidth)
        put(metrics,statsX,y-1,statsWidth,42)
        if modelView==nil {
            let stacked = !batchProgress.isHidden
            put(archive,titleX,headerY+(stacked ? 5:(headerHeight-20)/2),titleWidth,20)
            if stacked {put(batchProgress,titleX,headerY+25,min(titleWidth,330),22)}
        }
        let barHeight=WorkspaceFloat.barHeight
        let barLeft=WorkspaceFloat.edge
        let lower=h-WorkspaceFloat.topGap-barHeight
        let mapWidth:CGFloat=smallMap ? 156:(compact ? 178:208)
        let mapHeight=(mapWidth*0.64).rounded()+(h>=650 ? 20:8)
        let boardWidth=modelTools==nil ? w:w-324
        if let tools=modelTools {put(tools,w-318,top+12,304,max(1,min(778,h-top-24)))}
        put(mapPane,boardWidth-margin-mapWidth,h-12-mapHeight,mapWidth,mapHeight)
        // One glass strip. The report action only takes space when available.
        let available=mapPane.frame.minX-barLeft-WorkspaceFloat.topGap
        let narrow=available<710
        legend.configure(displayMode,compact:narrow)
        let lead:CGFloat=narrow ? 8:10,gap:CGFloat=narrow ? 9:14,tail:CGFloat=narrow ? 12:18
        let projectTrace=displayMode == .recovery
        let scopeX=lead+142+gap,scopeW=TraceSwitch.preferredWidth
        let buttonGap=TraceSwitch.dividerGap
        let actionX=scopeX+scopeW+buttonGap
        let labels=legend.contentWidth
        let actionRoom=available-actionX-buttonGap-1-gap-labels-tail
        let showAction=projectTrace && !traceButton.isHidden
        let actionW:CGFloat=showAction ? traceButton.traceLabel.fittedWidth(actionRoom):0
        let dividerX=showAction ? actionX+actionW+buttonGap:(projectTrace ? scopeX+scopeW:scopeX)
        let legendX=dividerX+1+gap
        put(modePane,barLeft,lower,legend.isHidden ? lead+142+lead:legendX+labels+tail,barHeight)
        modeInset.put(modes,lead,0,142,barHeight)
        if projectTrace {
            modeInset.put(scope,scopeX,(barHeight-32)/2,scopeW,32)
            if !traceButton.isHidden{modeInset.put(traceButton,actionX,(barHeight-32)/2,actionW,32)}
        }
        if legend.isHidden {
            modeDivider.frame = .zero
            legend.frame = .zero
        }else{
            modeInset.put(modeDivider,dividerX,(barHeight-16)/2,1,16)
            modeInset.put(legend,legendX,0,labels,barHeight)
        }
        put(help,barLeft,lower-32,max(0,available),36)
        let area=Rect(x:0,y:top,width:boardWidth,height:max(1,h-top))
        let previous=canvas.workArea
        let changed=canvas.frame != area
        canvas.frame=area;deck.frame=area
        if changed {
            navigator.end()
            deck.invalidateSurfaces()
            canvas.resizeViewport(from:previous,fullScreen:fullScreen)
        }
        if !canvas.fitted && canvas.bounds.width>100 {canvas.fit()}
        deck.update(canvas);syncMap();(modelValidation ?? validation)?.place()
        notice.place()
        readouts.place()
        if modelView==nil {studio.pendingInspector?.alignToProject()}
        for item in [legend as NSView,metrics,help]{item.needsDisplay=true}
    }
    func syncTraffic(){
        let on=studio.showsTraffic
        guard let button=buttons["traffic"] else{return}
        let hidden=modelView != nil && modelView?.graph.path.probabilities==nil
        if button.isHidden != hidden {
            button.isHidden=hidden
            navigator.needsLayout=true;navigator.needsDisplay=true
        }
        button.icon=modelView==nil ? "line.3.horizontal":"scope"
        button.imagePosition = .imageOnly
        if modelView != nil{
            button.toolTip="定位输出";button.setAccessibilityLabel("定位输出")
            button.state = .off;button.needsDisplay=true;return
        }
        button.toolTip=on ? "隐藏流量":"显示流量"
        button.setAccessibilityLabel("显示流量")
        button.setAccessibilityValue(on ? 1:0)
        button.state=on ? .on:.off
        button.needsDisplay=true
    }
    private func updateTrainingButtons(){
        // Tool.updateIcon resets imagePosition when play changes to pause.
        let position:NSControl.ImagePosition = trainingSymbols ? .imageLeading:.noImage
        for key in ["lr","step","go"] {
            if let control=buttons[key],control.imagePosition != position {
                control.imagePosition=position
                control.needsDisplay=true
            }
        }
        buttons["step"]?.toolTip="训练 1 步 · ⌘T"
        let button=buttons["lr"]!
        let value="训练设置 · 学习率 "+String(studio.sheet.rate)
        button.toolTip=value
        button.setAccessibilityLabel(value)
    }
    func sync(){
        let s=studio
        readouts.syncDetail(canvas.detail != nil)
        if let view=modelView{
            if buttons["traffic"]?.isHidden != (view.graph.path.probabilities==nil){syncTraffic()}
            let scale=(canvas.detail==nil ? canvas.mag:1)*100
            buttons["zoom"]?.title=scale<1 ? String(format:"%.1f%%",scale):"\(Int(scale.rounded()))%"
            deck.update(canvas);syncMap();canvas.needsDisplay=true;return
        }
        modes.sync()
        syncLegendHelp()
        var showTraceAction=false
        if s.inverse{
            scope.selectedSegment=s.localRecovery ? 0:1
            let a=s.assistant
            // Current reports open from the table. Reserve space here only
            // for an available calculation or for cancelling one in flight.
            let canRun=s.recoveryMap.edition==nil && a.automatic && !a.active && !s.busy && !s.running && !a.models.importing && s.welcome==nil
            showTraceAction=a.tracing || canRun
            traceButton.isEnabled=showTraceAction
            let pending=s.recoveryMap.outdated==nil ? "本地反推":"重新计算"
            let nextTitle=a.tracing ? "停止计算":canRun ? pending:""
            if traceButton.title != nextTitle {
                traceButton.title=nextTitle
                needsLayout=true
            }
            traceButton.setAccessibilityLabel(traceButton.title)
            traceButton.toolTip=showTraceAction ? traceButton.title+"  ·  "+s.traceHint:nil
        }
        if scope.isHidden==s.inverse || traceButton.isHidden==showTraceAction {
            scope.isHidden = !s.inverse
            scope.showsTrailingDivider=showTraceAction
            traceButton.isHidden = !showTraceAction
            if !showTraceAction{traceButton.frame = .zero}
            needsLayout=true
        }
        let go=buttons["go"]!
        let name=s.running ? "暂停训练":"连续训练"
        if go.title != name {go.title=name;go.setAccessibilityLabel(name);go.toolTip=name}
        go.icon=s.running ? "pause.fill":"play.fill"
        go.isEnabled=s.running || (s.plan.ready && !s.busy)
        buttons["step"]?.isEnabled=s.plan.ready && !s.running && !s.busy
        structure.refresh(s)
        let displayName=s.windowDisplayName
        if archive.stringValue != displayName {
            archive.stringValue=displayName;archive.toolTip=displayName
            needsLayout=true
            s.window?.title="Matrix Studio Metal "+studioVersion+" · "+displayName
        }
        updateTrainingButtons()
        let scale=(canvas.detail==nil ? canvas.mag:1)*100
        buttons["zoom"]?.title=scale<1 ? String(format:"%.1f%%",scale):"\(Int(scale.rounded()))%"
        help.needsDisplay=true
        batchProgress.sync();metrics.sync();validation?.sync()
        if let panel=s.lossWindow,panel.isVisible{(panel.contentView as? LossReadout)?.sync()}
        deck.update(canvas);syncMap()
    }
    private var displayMode:DisplayMode {modelView?.graph.outputMode ?? studio.mode}
    private func syncLegendHelp(){
        let hidden=displayMode == .none
        if legend.isHidden != hidden {
            legend.isHidden=hidden
            modeDivider.isHidden=hidden
            needsLayout=true
        }
        if legend.mode != displayMode {needsLayout=true}
    }
    var legendValues:[(String,C)] {displayMode.legendValues}
    var legendItems:[ModeLegend.Item] {legend.items}
    var recoveryLegendItems:[(title:String,icon:Rect,text:Rect)] {
        displayMode == .recovery ? legendItems.map{($0.title,$0.icon,$0.text)}:[]
    }
    func paintHelp(_ b:Rect){
        let s=studio
        guard !s.inverse else{return}
        let status=s.operationFeedback ? "":s.note
        txt(!status.isEmpty ? status:(s.running ? "按 Esc 暂停训练":""),b,ui(12),status.isEmpty ? muted:Chrome.link)
    }
    override func draw(_ rect:Rect){
        ambient(bounds)
        color(0x262626).setFill()
        Rect(x:0,y:0,width:bounds.width,height:top).fill()
        line(Pt(x:0,y:top-0.5),Pt(x:bounds.width,y:top-0.5),C.white.withAlphaComponent(0.09))
    }
}


extension Studio {
    private func updateWorkspace(_ notification:Notification,fullScreen:Bool?=nil) {
        guard let owner=notification.object as? NSWindow,owner===window,owner.contentView===root else{return}
        canvas.groupMotion?.matchScreen()
        canvas.pulses.matchScreen()
        root.refreshWindow(fullScreen:fullScreen)
    }
    func windowWillEnterFullScreen(_ notification:Notification){updateWorkspace(notification,fullScreen:true)}
    func windowDidEnterFullScreen(_ notification:Notification){updateWorkspace(notification,fullScreen:true)}
    func windowDidExitFullScreen(_ notification:Notification){updateWorkspace(notification,fullScreen:false)}
    func windowDidFailToEnterFullScreen(_ sender:NSWindow){
        if sender===window {root.refreshWindow(fullScreen:false)}
    }
    func windowDidFailToExitFullScreen(_ sender:NSWindow){
        if sender===window {root.refreshWindow(fullScreen:true)}
    }
    func windowDidChangeScreen(_ notification:Notification){updateWorkspace(notification)}
    func windowDidChangeBackingProperties(_ notification:Notification){updateWorkspace(notification)}
    func windowDidEndLiveResize(_ notification:Notification){updateWorkspace(notification)}
}
