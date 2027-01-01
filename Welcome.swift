import AppKit

/// The selected project replaces the empty board under this overlay.
final class WelcomeOverlay:Overlay {
    let panel:WelcomePanel
    init(_ studio:Studio) {
        panel=WelcomePanel(studio)
        super.init(frame:studio.root.bounds)
        autoresizingMask=[.width,.height]
        wantsLayer=true
        panel.wantsLayer=true
        panel.layer?.cornerRadius=21
        panel.layer?.cornerCurve = .continuous
        panel.layer?.masksToBounds=true
        panel.layer?.borderWidth=1
        panel.layer?.borderColor=C.white.withAlphaComponent(0.13).cgColor
        addSubview(panel)
        setAccessibilityElement(false)
        centerPanel()
    }
    required init?(coder:NSCoder){fatalError()}
    private func centerPanel(){
        panel.setFrameOrigin(Pt(x:round(bounds.midX-panel.bounds.midX),y:round(bounds.midY-panel.bounds.midY)))
        needsDisplay=true
    }
    override func layout(){super.layout();centerPanel()}
    override func mouseDown(with event:NSEvent){window?.makeFirstResponder(panel)}
    override func rightMouseDown(with event:NSEvent){}
    override func scrollWheel(with event:NSEvent){}
    override func draw(_ dirtyRect:Rect){
        C.black.withAlphaComponent(0.28).setFill()
        bounds.fill()
        NSGraphicsContext.saveGraphicsState()
        let shadow=NSShadow()
        shadow.shadowColor=C.black.withAlphaComponent(0.52)
        shadow.shadowBlurRadius=25
        shadow.shadowOffset=NSSize(width:0,height:-7)
        shadow.set()
        roundBox(panel.frame,21,Chrome.panel)
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class WelcomePanel:Overlay {
    private unowned let studio:Studio
    let create=StudioButton(.primary,"新建工程","plus"){}
    let browse=StudioButton(.secondary,"打开工程…","folder"){}
    let resume=StudioButton(.quiet,"恢复上次工程","clock.arrow.circlepath"){}
    let notice=label("",12,color(0xf8b598))
    private let list=NSScrollView()
    private let entries=Overlay()
    private(set) var rows=[RecentRow]()
    private var keyboardIndex:Int?
    private let empty=label("暂无最近文件",13,muted)
    private let placeholder=NSImageView()
    override var acceptsFirstResponder:Bool {true}
    init(_ studio:Studio) {
        self.studio=studio
        super.init(frame:Rect(x:0,y:0,width:696,height:426))
        registerForDraggedTypes([.fileURL])
        let icon=NSImageView()
        // Use the full-bleed dark artwork independently of Finder's icon appearance.
        let artwork=Bundle.main.url(forResource:"WelcomeDark",withExtension:"png")
            ?? URL(fileURLWithPath:"Docs/art/Dark.png")
        icon.image=NSImage(contentsOf:artwork) ?? NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        put(icon,100,59,80,80)
        let title=label("Matrix Studio Metal")
        title.font=ui(20,.semibold);title.alignment = .center
        put(title,12,155,256,27)
        let version=label("MSM  "+studioVersion,12,color(0xa8a8ad))
        version.alignment = .center
        put(version,20,184,240,18)
        create.actionBlock={ [weak studio] in studio?.newTemplate(3) }
        browse.actionBlock={ [weak studio] in studio?.open() }
        resume.actionBlock={ [weak self] in
            guard let self else{return}
            guard let url=self.studio.recents.recovery else{self.reload();return}
            self.studio.openArchive(url,recovering:true)
        }
        put(create,37,227,206,45)
        put(browse,37,274,206,45)
        put(resume,37,327,206,42)
        let heading=label(RecentProjects.menuTitle)
        heading.font=ui(16,.semibold)
        put(heading,308,37,330,24)
        put(list,295,74,386,310)
        list.drawsBackground=false;list.hasVerticalScroller=true;list.autohidesScrollers=true
        list.scrollerStyle = .overlay;list.documentView=entries
        placeholder.image=NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:29,weight:.light))
        placeholder.contentTintColor=color(0x727276)
        put(placeholder,465,186,46,43)
        empty.alignment = .center
        put(empty,350,237,276,20)
        notice.lineBreakMode = .byTruncatingMiddle
        put(notice,308,390,360,20)
        create.nextKeyView=browse
        browse.nextKeyView=resume
        reload()
    }
    required init?(coder:NSCoder){fatalError()}
    func reload(){
        notice.stringValue=""
        keyboardIndex=nil
        for row in rows {row.removeFromSuperview()}
        rows=[]
        let items=studio.recents.files
        entries.frame=Rect(x:0,y:0,width:378,height:max(310,CGFloat(items.count*52)))
        for (i,url) in items.enumerated(){
            let row=RecentRow(url){ [weak self] in self?.studio.receiveArchives([url]) }
            entries.put(row,0,CGFloat(i*52),378,50)
            rows.append(row)
        }
        empty.isHidden = !items.isEmpty;placeholder.isHidden=empty.isHidden
        list.isHidden=items.isEmpty
        entries.scroll(.zero)
        resume.isHidden=studio.recents.recovery==nil
        var previous:NSButton=resume.isHidden ? browse:resume
        if resume.isHidden {browse.nextKeyView=(rows.first as NSButton?) ?? create}else{browse.nextKeyView=resume}
        for row in rows {previous.nextKeyView=row;previous=row}
        previous.nextKeyView=create
    }
    override func keyDown(with event:NSEvent){
        switch event.keyCode {
        case 125,126:
            guard !rows.isEmpty else{return}
            let down=event.keyCode==125
            let old=keyboardIndex ?? (down ? -1:rows.count)
            let next=min(rows.count-1,max(0,old+(down ? 1:-1)))
            keyboardIndex=next
            for (n,row) in rows.enumerated() {row.chosen=n==next}
            rows[next].scrollToVisible(rows[next].bounds)
        case 36,76:
            if let i=keyboardIndex{rows[i].performClick(nil)}else{create.performClick(nil)}
        default:super.keyDown(with:event)
        }
    }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation{
        Root.droppedFiles(sender.draggingPasteboard,allowMany:studio.windowGroup != nil) != nil && sender.draggingSourceOperationMask.contains(.copy) ? .copy:[]
    }
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool{
        guard let urls=Root.droppedFiles(sender.draggingPasteboard,allowMany:studio.windowGroup != nil) else{return false}
        return studio.receiveArchives(urls)
    }
    override func draw(_ rect:Rect){
        color(0x232324).setFill();bounds.fill()
        color(0x2c2c2e).setFill();Rect(x:0,y:0,width:280,height:bounds.height).fill()
        line(Pt(x:280,y:0),Pt(x:280,y:bounds.height),NSColor.white.withAlphaComponent(0.08),1)
    }
}

final class RecentRow:NSButton {
    let url:URL
    private let choose:()->Void
    private let symbol=NSImageView()
    private var hot=false {didSet{needsDisplay=true}}
    var chosen=false {didSet{needsDisplay=true}}
    private var area:NSTrackingArea?
    init(_ url:URL,choose:@escaping ()->Void){
        self.url=url;self.choose=choose
        super.init(frame:Rect(x:0,y:0,width:378,height:50))
        title="";isBordered=false;setButtonType(.momentaryPushIn)
        let model=RecentProjects.isModel(url),kind=model ? "模型":"工程"
        toolTip=url.path;setAccessibilityLabel(kind+" · "+url.lastPathComponent);setAccessibilityHelp(url.path)
        target=self;action=#selector(openItem)
        let name=label(url.lastPathComponent,13,white)
        let parent=label(kind+"  ·  "+RecentProjects.directoryTitle(url),11,color(0xaaaaaf))
        for field in [name,parent] {field.lineBreakMode = .byTruncatingMiddle;field.usesSingleLineMode=true}
        if url.pathExtension.lowercased()=="msm" {
            symbol.image=ProjectDocument.image(24)
        } else {
            symbol.image=NSImage(systemSymbolName:model ? "square.3.layers.3d":"doc",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:18,weight:.regular))
            symbol.contentTintColor=Chrome.link
        }
        put(symbol,13,11,24,28)
        put(name,47,6,312,20)
        put(parent,47,26,312,17)
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func openItem(){choose()}
    override func hitTest(_ point:Pt)->NSView?{super.hitTest(point)==nil ? nil:self}
    override var isFlipped:Bool{true}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let area{removeTrackingArea(area)}
        let next=NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil)
        area=next;addTrackingArea(next)
    }
    override func mouseEntered(with e:NSEvent){hot=true}
    override func mouseExited(with e:NSEvent){hot=false}
    override func draw(_ rect:Rect){
        if isHighlighted || chosen || hot {
            roundBox(bounds.insetBy(dx:1,dy:1),9,isHighlighted ? Chrome.pausedAction:chosen ? color(0x433658):color(0x343436))
        }
    }
}
