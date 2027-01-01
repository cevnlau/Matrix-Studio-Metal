import AppKit

extension Studio {
    func showPending() {
        if pendingInspector == nil { pendingInspector=PendingInspector(self) }
        pendingInspector?.present()
    }

    // A pending table has no calculated cell to jump to. Locate its frame
    // without changing its contents, folded state, or project revision.
    func locateTable(_ id:Int) {
        guard let tile=sheet.at(id) else{return}
        clearSelection()
        selectedTiles=[id];focus=id
        let board=canvas
        board.detail=nil
        let box=board.rect(tile)
        var area=board.workArea.insetBy(dx:22,dy:20)
        if let panel=pendingInspector?.window,panel.isVisible,let host=board.window {
            let covered=board.convert(host.convertFromScreen(panel.frame),from:nil).insetBy(dx:-20,dy:-20)
            let cut=area.intersection(covered)
            if !cut.isEmpty {
                let spaces=[
                    Rect(x:area.minX,y:area.minY,width:cut.minX-area.minX,height:area.height),
                    Rect(x:cut.maxX,y:area.minY,width:area.maxX-cut.maxX,height:area.height),
                    Rect(x:area.minX,y:area.minY,width:area.width,height:cut.minY-area.minY),
                    Rect(x:area.minX,y:cut.maxY,width:area.width,height:area.maxY-cut.maxY)
                ]
                func scale(_ r:Rect)->CGFloat {min(r.width/box.width,r.height/box.height)}
                if let free=spaces.max(by:{scale($0)<scale($1)}),scale(free)>=WorkspaceZoom.revealMinimum {area=free}
            }
        }
        let z=max(WorkspaceZoom.revealMinimum,min(max(1,board.mag),area.width/box.width,area.height/box.height))
        board.mag=z
        board.pan=Pt(x:area.midX-box.midX*z,y:area.midY-box.midY*z)
        refresh()
    }
}

private struct PendingEntry:Equatable {
    let id:Int,name:String
    let missing:[String],waiting:[String]

    static func list(_ s:Studio)->[PendingEntry] {
        guard !s.plan.pending.isEmpty else{return []}
        let tiles=Dictionary(uniqueKeysWithValues:s.sheet.tiles.map{($0.id,$0)})
        var direct=[PendingEntry](),downstream=[PendingEntry]()
        for t in s.sheet.tiles where s.plan.shapes[t.id]==nil {
            var missing=[String](),waiting=[String]()
            for (port,source) in zip(t.portTitles,t.wires) {
                guard let id=source,let upstream=tiles[id] else{missing.append(port);continue}
                if s.plan.shapes[id]==nil {waiting.append(port+" ← "+s.sheet.displayName(upstream))}
            }
            let entry=PendingEntry(id:t.id,name:s.sheet.displayName(t),missing:missing,waiting:waiting)
            if missing.isEmpty {downstream.append(entry)} else {direct.append(entry)}
        }
        return direct+downstream
    }
}

private final class PendingRow:NSButton {
    private let entry:PendingEntry
    private weak var studio:Studio?
    private var hover=false {didSet{needsDisplay=true}}
    private var tracking:NSTrackingArea?
    private var lines=[(label:String,value:NSAttributedString,rect:Rect)]()
    private static let scope=NSImage(systemSymbolName:"scope",accessibilityDescription:nil)?
        .withSymbolConfiguration(.init(paletteColors:[Chrome.link]))

    init(_ item:PendingEntry,_ s:Studio) {
        entry=item;studio=s
        super.init(frame:.zero)
        isBordered=false;title=""
        target=self;action=#selector(locate)
        setButtonType(.momentaryChange)
        let style=NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing=2
        func append(_ title:String,_ text:String){
            let value=NSAttributedString(string:text,attributes:[.font:ui(12),.foregroundColor:white,.paragraphStyle:style])
            lines.append((title,value,.zero))
        }
        if !item.missing.isEmpty {append("缺少连线",item.missing.joined(separator:"、"))}
        if !item.waiting.isEmpty {append("等待上游",item.waiting.joined(separator:"\n"))}
        let text=item.name+"\n"+lines.map{$0.label+"  "+$0.value.string}.joined(separator:"\n")
        setAccessibilityLabel(text)
        toolTip=text
    }
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool {true}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
    @objc private func locate(){studio?.locateTable(entry.id)}

    func position(y:CGFloat,width:CGFloat)->CGFloat {
        var top:CGFloat=30
        let textWidth=max(20,width-106)
        for i in lines.indices {
            let size=lines[i].value.boundingRect(with:NSSize(width:textWidth,height:10000),options:[.usesLineFragmentOrigin,.usesFontLeading])
            let height=max(17,ceil(size.height)+1)
            lines[i].rect=Rect(x:74,y:top,width:textWidth,height:height)
            top+=height+3
        }
        frame=Rect(x:0,y:y,width:width,height:top+7)
        return frame.maxY
    }
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let old=tracking {removeTrackingArea(old)}
        let area=NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInActiveApp,.mouseEnteredAndExited],owner:self,userInfo:nil)
        addTrackingArea(area);tracking=area
    }
    override func mouseEntered(with event:NSEvent){hover=true}
    override func mouseExited(with event:NSEvent){hover=false}
    override func resetCursorRects(){addCursorRect(bounds,cursor:.pointingHand)}
    override func draw(_ dirty:Rect){
        let active=studio?.focus==entry.id
        let panel=bounds.insetBy(dx:1,dy:1)
        let fill=active ? color(0x392f4b):hover || isHighlighted ? color(0x373737):color(0x2d2d2d)
        roundBox(panel,11,fill,active ? Chrome.focus: C.white.withAlphaComponent(0.08),active ? 1.2:0.7)
        txt(entry.name,Rect(x:13,y:7,width:bounds.width-51,height:20),ui(13,.semibold),active ? Chrome.link:white)
        Self.scope?.draw(in:Rect(x:bounds.width-28,y:11,width:14,height:14),from:.zero,
                         operation:.sourceOver,fraction:hover || active ? 1:0.68,respectFlipped:true,hints:nil)
        for (i,line) in lines.enumerated() {
            txt(line.label,Rect(x:13,y:line.rect.minY,width:57,height:16),ui(12,.medium),i==0 && !entry.missing.isEmpty ? Chrome.link:muted)
            line.value.draw(with:line.rect,options:[.usesLineFragmentOrigin,.usesFontLeading])
        }
    }
}

private final class PendingList:Overlay {
    let scroll=NSScrollView()
    private let document=Overlay()
    private var entries=[PendingEntry]()
    private var rows=[PendingRow]()
    private var project:String?
    private var focus:Int?
    override init(frame:Rect){
        super.init(frame:frame)
        scroll.hasVerticalScroller=true
        scroll.autohidesScrollers=true
        scroll.drawsBackground=false
        scroll.automaticallyAdjustsContentInsets=false
        scroll.documentView=document
        addSubview(scroll)
    }
    required init?(coder:NSCoder){fatalError()}

    func update(_ s:Studio) {
        let next=PendingEntry.list(s)
        let reset=project != s.liveProject
        if reset || next != entries {
            project=s.liveProject;entries=next
            rows.forEach{$0.removeFromSuperview()}
            rows=next.map{PendingRow($0,s)}
            rows.forEach{document.addSubview($0)}
            scroll.isHidden=rows.isEmpty
            needsDisplay=true;needsLayout=true
            layoutSubtreeIfNeeded()
            if reset {document.scroll(.zero)}
        }
        if s.focus != focus {focus=s.focus;rows.forEach{$0.needsDisplay=true}}
    }
    override func layout(){
        super.layout()
        scroll.frame=Rect(x:0,y:0,width:bounds.width,height:bounds.height)
        let width=max(1,scroll.contentSize.width)
        var y:CGFloat=9
        for row in rows {
            y=row.position(y:y,width:width-26)+6
            row.setFrameOrigin(Pt(x:13,y:row.frame.minY))
        }
        document.setFrameSize(NSSize(width:width,height:max(y+3,scroll.contentSize.height)))
    }
    override func draw(_ dirty:Rect){
        if rows.isEmpty {txt("全部已连接",bounds,ui(13,.medium),muted,.center)}
    }
}

// Clip the original scroll view rather than resizing the document on each
// display tick. The viewport and scroll position survive a reversal mid-fold.
private final class PendingViewport:WorkspaceFloat {
    let list=PendingList(frame:.zero)
    var heldHeight:CGFloat? {didSet{needsLayout=true}}
    var undock:(()->Void)?
    var settle:(()->Void)?
    private var grab:Pt?
    init(){
        super.init(title:"连线检查器",expandedHeight:396)
        addSubview(list)
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        let box=Rect(x:0,y:headerHeight,width:bounds.width,height:max(0,(heldHeight ?? bounds.height)-headerHeight))
        if list.frame != box {list.frame=box}
    }
    override func mouseDown(with event:NSEvent){
        if convert(event.locationInWindow,from:nil).y<headerHeight {grab=event.locationInWindow}
    }
    override func mouseDragged(with event:NSEvent){
        guard let grab,let window else{return}
        undock?()
        let p=window.convertPoint(toScreen:event.locationInWindow)
        var origin=Pt(x:p.x-grab.x,y:p.y-grab.y)
        if let area=(NSScreen.screens.first{$0.frame.contains(p)} ?? window.screen)?.visibleFrame {
            origin.x=max(area.minX,min(origin.x,area.maxX-window.frame.width))
            origin.y=max(area.minY,min(origin.y,area.maxY-window.frame.height))
        }
        window.setFrameOrigin(origin)
    }
    override func mouseUp(with event:NSEvent){
        guard grab != nil else{return}
        grab=nil
        settle?()
    }
}

final class PendingInspector:NSWindowController,NSWindowDelegate {
    private weak var studio:Studio?
    private let viewport=PendingViewport()
    private let motion=FoldMotion()
    private var expandedHeight:CGFloat=0
    private var limits:(min:NSSize,max:NSSize)?
    private var left:Bool?=false
    private(set) var collapsed=false
    var expansion:CGFloat {motion.progress}
    var header:WorkspaceFloat {viewport}
    var scrollView:NSScrollView {viewport.list.scroll}
    var foldButton:Tool {viewport.foldButton}

    init(_ studio:Studio) {
        self.studio=studio
        let panel=NSPanel(contentRect:viewport.bounds,styleMask:[.borderless,.nonactivatingPanel,.resizable],backing:.buffered,defer:false)
        super.init(window:panel)
        panel.isReleasedWhenClosed=false
        panel.isFloatingPanel=true;panel.hidesOnDeactivate=true
        panel.becomesKeyOnlyIfNeeded=true
        panel.isOpaque=false;panel.backgroundColor = .clear
        panel.hasShadow=true
        panel.minSize=NSSize(width:WorkspaceFloat.panelWidth,height:194)
        panel.maxSize=NSSize(width:WorkspaceFloat.panelWidth,height:panel.maxSize.height)
        panel.contentView=viewport.glassHost()
        panel.delegate=self
        foldButton.actionBlock={ [weak self] in
            guard let self else{return}
            self.setCollapsed(!self.collapsed)
        }
        viewport.closeButton.actionBlock={ [weak self] in self?.close() }
        viewport.dockL.actionBlock={ [weak self] in self?.dock(true) }
        viewport.dockR.actionBlock={ [weak self] in self?.dock(false) }
        viewport.undock={ [weak self] in self?.left=nil;self?.updateButton() }
        viewport.settle={ [weak self] in self?.settle() }
        updateButton()
        viewport.layoutSubtreeIfNeeded()
    }
    required init?(coder:NSCoder){fatalError()}

    private func updateButton(){
        viewport.updateHeader(collapsed:collapsed,left:left)
    }
    private func dock(_ toLeft:Bool){
        left=toLeft
        alignToProject()
        updateButton()
    }
    private func settle(){
        guard left==nil,let root=studio?.root,let parent=root.window,let panel=window else{return}
        let box=root.convert(parent.convertFromScreen(panel.frame),from:nil)
        let side=box.midX<root.bounds.midX
        let edge=side ? box.minX:root.bounds.maxX-box.maxX
        if abs(edge-WorkspaceFloat.edge)<16 || (root.validation?.host?.frame.intersects(box) ?? false) {dock(side)}
    }
    private func updateShortcuts(){
        if let board=studio?.canvas,board.canCreateFirstTable {board.syncFirstTableButton()}
    }
    func windowDidMove(_ notification:Notification){updateShortcuts()}
    func windowDidResize(_ notification:Notification){updateShortcuts()}
    func windowDidEndLiveResize(_ notification:Notification){alignToProject()}
    override func close(){
        super.close()
        updateShortcuts()
    }

    // Use project coordinates for both docks. Reserve the whole open height
    // during a fold so the header doesn't change sides mid-animation.
    func alignToProject(){
        guard let side=left,let panel=window,!panel.inLiveResize,
              let root=studio?.root,root.modelView==nil,let parent=root.window else{return}
        let width=WorkspaceFloat.panelWidth,edge=WorkspaceFloat.edge
        let height=limits==nil ? panel.frame.height:expandedHeight
        let gap=WorkspaceFloat.topGap
        func position(_ left:Bool)->Rect {
            var box=Rect(x:left ? edge:root.bounds.width-edge-width,y:root.top+gap,width:width,height:height)
            if !root.readouts.isHidden,box.intersects(root.readouts.frame) {box.origin.y=root.readouts.frame.maxY+gap}
            return box
        }
        var box=position(side)
        if let validation=root.validation?.host,!validation.isHidden,box.intersects(validation.frame) {
            let below=validation.frame.maxY+gap
            let limit=(!side && !root.mapPane.isHidden) ? root.mapPane.frame.minY-gap:root.bounds.height-gap
            if below+height<=limit {box.origin.y=below}
            else {
                let other=position(!side)
                if !other.intersects(validation.frame) {
                    box=other
                    left = !side
                    updateButton()
                }
            }
        }
        box.size.height=panel.frame.height
        var screen=parent.convertToScreen(root.convert(box,to:nil))
        if let area=parent.screen?.visibleFrame {
            screen.origin.x=max(area.minX,min(screen.minX,area.maxX-width))
            screen.origin.y=max(area.minY,min(screen.minY,area.maxY-screen.height))
        }
        if panel.frame.origin != screen.origin {panel.setFrameOrigin(screen.origin)}
    }
    func setCollapsed(_ value:Bool,animated:Bool=true){
        guard let panel=window,collapsed != value || (!animated && motion.animating) else{return}
        if limits==nil {
            limits=(panel.minSize,panel.maxSize)
            expandedHeight=panel.frame.height
            viewport.heldHeight=viewport.bounds.height
            panel.minSize=NSSize(width:WorkspaceFloat.panelWidth,height:viewport.headerHeight)
        }
        if let limits {panel.maxSize=limits.max}
        collapsed=value
        updateButton()
        motion.setExpanded(!value,in:foldButton,animated:animated && panel.isVisible){[weak self] in
            self?.reveal()
        }
    }
    private func reveal(){
        guard let panel=window,let limits else{return}
        var box=panel.frame
        let top=box.maxY
        let foldedHeight=viewport.headerHeight
        box.size.height=foldedHeight+((expandedHeight-foldedHeight)*expansion).rounded()
        box.origin.y=top-box.height
        if !collapsed,let screen=panel.screen {
            box.origin.y=max(box.minY,screen.visibleFrame.minY)
        }
        viewport.list.alphaValue=expansion
        viewport.list.isHidden=expansion==0
        if panel.frame != box {panel.setFrame(box,display:true,animate:false)}
        guard !motion.animating else{return}
        if collapsed {
            panel.maxSize=NSSize(width:WorkspaceFloat.panelWidth,height:foldedHeight)
        }else{
            panel.minSize=limits.min
            viewport.heldHeight=nil
            self.limits=nil
        }
    }
    func present(){
        update()
        alignToProject()
        if collapsed {setCollapsed(false)}
        window?.presentStudioWindow()
        updateShortcuts()
    }
    func sync(){
        if window?.isVisible==true {update()}
    }
    private func update(){
        guard let s=studio else{return}
        let count=s.plan.pending.count
        let title="连线检查器  ·  \(count)"
        if window?.title != title {
            window?.title=title
            viewport.readout="待连 \(count) 项"
        }
        viewport.list.update(s)
    }
}
