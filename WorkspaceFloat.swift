import AppKit

// Both the in-workspace validator and the separate connections panel use
// this surface. Their owners manage placement, content and folding.
class WorkspaceFloat:Overlay {
    static let panelWidth:CGFloat=336
    static let edge:CGFloat=14
    static let topGap:CGFloat=12
    static let barHeight:CGFloat=44
    static let radius:CGFloat=20
    static let arrowCenter:CGFloat=23

    // The readouts, display mode legend and both floating panels share the same
    // material, frame and clipping. Keep hit testing on their owners.
    static func surface(_ content:NSView)->NSView {
        content.wantsLayer=true;content.clipsToBounds=true
        content.layer?.masksToBounds=true;content.layer?.cornerRadius=radius
        return glass(content,radius:radius)
    }
    static func paintSurface(_ bounds:Rect){
        roundBox(bounds.insetBy(dx:0.5,dy:0.5),radius,color(0x222225).withAlphaComponent(0.81),C.white.withAlphaComponent(0.14))
    }
    var headerHeight:CGFloat {Self.barHeight}
    private let heading:String
    private let headingWidth:CGFloat
    private static var headingFont:NSFont {ui(14,.semibold)}
    let foldButton:Tool,dockL:Tool,dockR:Tool,closeButton:Tool
    var readout:String? {didSet{if readout != oldValue {needsDisplay=true}}}

    private static func control(_ name:String,_ symbol:String,_ action:@escaping ()->Void)->Tool {
        let b=Tool("",symbol,action)
        b.isBordered=false;b.contentTintColor=muted;b.toolTip=name;b.setAccessibilityLabel(name)
        return b
    }
    func icon(_ name:String,_ symbol:String,_ action:@escaping ()->Void)->Tool {
        Self.control(name,symbol,action)
    }
    init(title:String,expandedHeight:CGFloat) {
        heading=title
        headingWidth=ceil((title as NSString).size(withAttributes:[.font:WorkspaceFloat.headingFont]).width)
        foldButton=WorkspaceFloat.control("收起"+title,"chevron.up"){}
        dockL=WorkspaceFloat.control("吸附左侧","sidebar.left"){}
        dockR=WorkspaceFloat.control("吸附右侧","sidebar.right"){}
        closeButton=WorkspaceFloat.control("关闭"+title,"xmark"){}
        super.init(frame:Rect(x:0,y:0,width:Self.panelWidth,height:expandedHeight))
        foldButton.contentTintColor=Chrome.link
        for button in [foldButton,dockL,dockR,closeButton]{addSubview(button)}
    }
    required init?(coder:NSCoder){fatalError()}
    func glassHost()->NSView {Self.surface(self)}
    func updateHeader(collapsed:Bool,left:Bool?) {
        foldButton.icon=collapsed ? "chevron.down":"chevron.up"
        foldButton.toolTip=(collapsed ? "展开":"收起")+heading
        foldButton.setAccessibilityLabel(foldButton.toolTip)
        dockL.contentTintColor=left==true ? Chrome.link:muted
        dockR.contentTintColor=left==false ? Chrome.link:muted
    }
    var controlY:CGFloat {(headerHeight-30)/2}
    override func layout(){
        super.layout()
        for (i,item) in [closeButton,dockR,dockL].enumerated(){
            put(item,bounds.width-39-CGFloat(i)*30,controlY,30,30)
        }
        put(foldButton,Self.arrowCenter-15,controlY,30,30)
    }
    func drawMetric(_ value:String,in box:Rect,active:Bool=false){
        roundBox(Rect(x:box.minX,y:box.midY-3,width:6,height:6),3,active ? Chrome.recovery:color(0x99999f))
        var area=box;area.origin.x+=12;area.size.width-=12
        metricText(value,area,ui(11,.medium),muted)
    }
    func drawReadout(in area:Rect) {
        if let readout {drawMetric(readout,in:area)}
    }
    override func draw(_ rect:Rect){
        Self.paintSurface(bounds)
        let label=Rect(x:40,y:controlY,width:headingWidth+2,height:30)
        txt(heading,label,Self.headingFont)
        let x=label.maxX+10
        drawReadout(in:Rect(x:x,y:controlY,width:max(0,bounds.width-104-x),height:30))
    }
}
