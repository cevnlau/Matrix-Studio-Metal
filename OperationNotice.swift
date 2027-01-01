import AppKit

// A single, compact hit target. Nothing outside this button intercepts the
// canvas, and refreshing the model never starts another dismissal timer.
final class OperationNotice:Tool {
    private(set) var message=""
    private var text=NSAttributedString(string:"")
    private var textBox=Rect.zero
    private var timer:DispatchWorkItem?
    private var serial=0
    private weak var dock:NSView?
    private let info=NSImage(systemSymbolName:"info.circle",accessibilityDescription:nil)?
        .withSymbolConfiguration(.init(pointSize:15,weight:.medium).applying(.init(paletteColors:[Chrome.link])))
    private let close=NSImage(systemSymbolName:"xmark",accessibilityDescription:nil)?
        .withSymbolConfiguration(.init(pointSize:10,weight:.semibold).applying(.init(paletteColors:[muted])))
    private let options:NSString.DrawingOptions=[.usesLineFragmentOrigin,.usesFontLeading,.truncatesLastVisibleLine]
    init(){
        super.init(""){}
        isBordered=false;isHidden=true;wantsLayer=true
        actionBlock={[weak self] in self?.dismiss()}
        setAccessibilityHelp("点击关闭提示")
        layer?.shadowOpacity=0.2;layer?.shadowRadius=8
        layer?.shadowOffset=CGSize(width:0,height:-2)
    }
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool{true}
    private weak var modelOwner:ModelGraph?
    func show(_ value:String,model:ModelGraph?=nil){
        guard let root=superview as? Root,root.modelView?.graph===model,(model != nil || root.studio.welcome==nil),!value.isEmpty else{return}
        dismiss()
        modelOwner=model
        message=value
        let style=NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping;style.lineSpacing=2
        text=NSAttributedString(string:value,attributes:[.font:ui(13,.medium),.foregroundColor:white,.paragraphStyle:style])
        toolTip=value;setAccessibilityLabel(value)
        isHidden=false;place()
        if let window,!root.studio.testing {
            NSAccessibility.post(element:window,notification:.announcementRequested,
                                 userInfo:[.announcement:value,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
        }
        let ticket=serial
        let task=DispatchWorkItem{[weak self] in
            guard let self,self.serial==ticket else{return}
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {self.dismiss();return}
            NSAnimationContext.runAnimationGroup { context in
                context.duration=0.22
                self.animator().alphaValue=0
            } completionHandler: { [weak self] in
                if let self,self.serial==ticket{self.dismiss()}
            }
        }
        timer=task
        DispatchQueue.main.asyncAfter(deadline:.now()+min(12,max(3.8,Double(value.count)*0.13)),execute:task)
    }
    func dismiss(){
        serial &+= 1
        timer?.cancel();timer=nil
        isHidden=true;layer?.removeAllAnimations();alphaValue=1
        watch(nil)
        (superview as? Root)?.readouts.place()
    }
    private func watch(_ panel:NSView?){
        guard dock !== panel else{return}
        if let dock{NotificationCenter.default.removeObserver(self,name:NSView.frameDidChangeNotification,object:dock)}
        dock=panel
        if let panel {
            panel.postsFrameChangedNotifications=true
            NotificationCenter.default.addObserver(self,selector:#selector(dockMoved(_:)),name:NSView.frameDidChangeNotification,object:panel)
        }
    }
    @objc private func dockMoved(_ notification:Notification){place()}
    func place(){
        guard !isHidden,let root=superview as? Root else{return}
        guard root.modelView?.graph===modelOwner,(modelOwner != nil || root.studio.welcome==nil) else{dismiss();return}
        watch((root.modelValidation ?? root.validation)?.host)
        let b=root.bounds
        var left:CGFloat=16,right=b.maxX-16,y=root.top+12
        if let dock,!dock.isHidden,dock.frame.minY<y+160 {
            if dock.frame.midX<b.midX{left=dock.frame.maxX+12}
            else{right=dock.frame.minX-12}
        }
        if root.canvas.detail != nil {
            root.canvas.layoutSubtreeIfNeeded()
            let start=max(left,root.canvas.back.frame.maxX+12)
            let end=min(right,root.canvas.prev.frame.minX-12)
            if end-start>=300{left=start;right=end}
            else{y=max(y,root.top+root.canvas.back.frame.maxY+12)}
        }
        let space=max(1,min(520,right-left)-70)
        let measured=text.boundingRect(with:NSSize(width:space,height:110),options:options)
        let tw=min(space,ceil(measured.width)+2),th=min(110,ceil(measured.height))
        let width=tw+70,height=max(40,th+22)
        frame=Rect(x:round(max(left,min(right-width,b.midX-width/2))),y:y,width:width,height:height)
        root.readouts.place()
        textBox=Rect(x:37,y:round((height-th)/2),width:tw,height:th)
        needsDisplay=true
    }
    override func draw(_ dirtyRect:Rect){
        roundBox(bounds.insetBy(dx:0.5,dy:0.5),13,isHighlighted ? color(0x424245):color(0x303033),
                 C.white.withAlphaComponent(0.16),0.8)
        text.draw(with:textBox,options:options)
        for (glyph,x) in [(info,21.0),(close,bounds.width-17)] {
            guard let glyph else{continue}
            let size=glyph.size
            let box=Rect(x:x-size.width/2,y:bounds.midY-size.height/2,width:size.width,height:size.height)
            glyph.draw(in:box,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
    }
}
