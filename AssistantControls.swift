import AppKit

// Shared button rendering for the model palette and the compact trace controls.
// Use real NSButtons for tab order, VoiceOver and Return/Space activation.
final class AssistantAction:Tool {
    enum Kind {case action,tab,scope,detail,toggle,menu}
    let kind:Kind
    var picked=false{didSet{if picked != oldValue{needsDisplay=true}}}
    var caption:String=""{didSet{if oldValue != caption{needsDisplay=true}}}
    private var inside=false {didSet{needsDisplay=true}}
    private var region:NSTrackingArea?
    init(_ name:String,_ kind:Kind,_ block:@escaping ()->Void){
        self.kind=kind
        super.init(name,nil,block)
        isBordered=false;focusRingType = .exterior
        if kind == .toggle {setButtonType(.toggle);setAccessibilityRole(.checkBox)}
        if kind == .tab {setAccessibilityRole(.radioButton)}
    }
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool{true}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let region{removeTrackingArea(region)}
        let a=NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self)
        region=a;addTrackingArea(a)
    }
    override func mouseEntered(with event:NSEvent){inside=true}
    override func mouseExited(with event:NSEvent){inside=false}
    // Use the displayed label, not the longer accessibility title, for both
    // sizing and painting. Keep the glyph and title centered as a pair.
    struct TraceLabel {
        let word:String,symbol:String
        let scope:Bool
        var font:NSFont {ui(scope ? 12.5:12,.medium)}
        var iconWidth:CGFloat {scope ? 12:17}
        var gap:CGFloat {scope ? 6:5}
        var textWidth:CGFloat {ceil((word as NSString).size(withAttributes:[.font:font]).width)}
        var width:CGFloat {textWidth+gap+iconWidth+16}
        var textOnlyWidth:CGFloat {textWidth+16}
        func fittedWidth(_ available:CGFloat)->CGFloat {
            if width<=available{return width}
            if textOnlyWidth<=available{return textOnlyWidth}
            return 36
        }
    }
    var traceLabel:TraceLabel {
        if kind == .scope {return TraceLabel(word:title,symbol:"chevron.down",scope:true)}
        switch title {
        case "本地反推":return TraceLabel(word:"计算",symbol:"play.fill",scope:false)
        case "重新计算":return TraceLabel(word:title,symbol:"arrow.clockwise",scope:false)
        case "停止计算":return TraceLabel(word:"停止",symbol:"stop.fill",scope:false)
        default:return TraceLabel(word:"明细",symbol:"list.bullet.rectangle",scope:false)
        }
    }
    override func draw(_ dirtyRect:Rect){
        let b=bounds,down=isEnabled && isHighlighted,hover=isEnabled && inside
        let textColor=isEnabled ? white:color(0x7e7e81)
        switch kind{
        case .toggle:
            let on=state == .on
            let track=b.insetBy(dx:1,dy:1)
            roundBox(track,track.height/2,on ? (isEnabled ? Chrome.action:color(0x50475f)):color(0x535357),C.white.withAlphaComponent(hover ? 0.28:0.08))
            let d=track.height-4
            roundBox(Rect(x:on ? track.maxX-d-2:3,y:3,width:d,height:d),d/2,down ? muted:textColor)
        case .menu:
            roundBox(b.insetBy(dx:0.5,dy:0.5),14,color(down ? 0x39383d:hover ? 0x333337:0x2c2c2f),C.white.withAlphaComponent(hover ? 0.19:0.085))
            let icon=Rect(x:13,y:b.midY-18,width:36,height:36)
            roundBox(icon,10,color(0x443955),Chrome.focus.withAlphaComponent(0.23))
            glyph("chevron.left.forwardslash.chevron.right",icon,16,Chrome.link)
            txt(title,Rect(x:61,y:9,width:b.width-105,height:23),ui(15,.semibold),textColor)
            txt(caption,Rect(x:61,y:31,width:b.width-105,height:20),ui(11.5,.medium),muted)
            glyph("chevron.up.chevron.down",Rect(x:b.width-39,y:b.midY-13,width:26,height:26),12,muted)
        case .action:
            roundBox(b.insetBy(dx:0.5,dy:0.5),8,color(!isEnabled ? 0x303032:down ? 0x514566:hover ? 0x49484e:0x39393c),C.white.withAlphaComponent(hover ? 0.23:0.085))
            txt(title,b,ui(12.5,.medium),textColor,.center)
        case .tab:
            if picked || hover || down {
                roundBox(b.insetBy(dx:0.5,dy:0.5),8,picked ? color(0x52436b):C.white.withAlphaComponent(down ? 0.16:0.07),picked ? Chrome.focus.withAlphaComponent(0.28):nil)
            }
            txt(title,b,ui(12.5,picked ? .semibold:.medium),!isEnabled ? color(0x88888d):picked ? color(0xeee6ff):hover ? white:muted,.center)
        case .scope,.detail:
            if hover || down {roundBox(b,12,C.white.withAlphaComponent(down ? 0.15:0.075))}
            let label=traceLabel
            let ink=label.scope ? textColor:(isEnabled ? Chrome.link:muted)
            let width=label.textWidth
            if b.width<label.width {
                if b.width>=label.textOnlyWidth {txt(label.word,b,label.font,ink,.center)}
                else {glyph(label.symbol,b,14,ink)}
                return
            }
            let start=b.midX-(width+label.iconWidth+label.gap)/2
            let textX=label.scope ? start:start+label.iconWidth+label.gap
            let iconX=label.scope ? start+width+label.gap:start
            txt(label.word,Rect(x:textX,y:0,width:width+1,height:b.height),label.font,ink)
            glyph(label.symbol,Rect(x:iconX,y:0,width:label.iconWidth,height:b.height),
                  label.scope ? 10:13,label.scope ? muted:ink)
        }
    }
    private func glyph(_ name:String,_ rect:Rect,_ size:CGFloat,_ ink:C) {
        guard let img=NSImage(systemSymbolName:name,accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:size,weight:.medium).applying(.init(paletteColors:[ink]))) else{return}
        let box=Rect(x:rect.midX-img.size.width/2,y:rect.midY-img.size.height/2,width:img.size.width,height:img.size.height)
        img.draw(in:box,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    }
}


// Scope is one choice. Keep the report action separate so switching scope
// never opens a report or copies a command to the clipboard.
final class TraceSwitch:Overlay {
    static let dividerGap:CGFloat=6
    private static let names=["从相邻下游表反推","从模型输出反推"]
    // Changing scope must not move the neighboring action or its hit target.
    static let preferredWidth:CGFloat=2*dividerGap+(names.map {
        AssistantAction.TraceLabel(word:$0,symbol:"chevron.down",scope:true).width
    }.max() ?? 0)
    var change:((Bool)->Void)?
    var showsTrailingDivider=false{didSet{if oldValue != showsTrailingDivider{needsDisplay=true}}}
    lazy var picker=AssistantAction(Self.names[0],.scope){[weak self] in
        guard let self else{return}
        choices().popUp(positioning:nil,at:Pt(x:0,y:-4),in:self)
    }
    var selectedSegment=0{didSet{if oldValue != selectedSegment{sync()}}}
    override init(frame:Rect){
        super.init(frame:frame)
        addSubview(picker);sync()
    }
    required init?(coder:NSCoder){fatalError()}
    func choices()->NSMenu{
        let m=NSMenu()
        for (i,name) in Self.names.enumerated(){
            m.act(name){[weak self] in
                guard let self,selectedSegment != i else{return}
                change?(i==0)
            }
            m.items.last?.state=selectedSegment==i ? .on:.off
        }
        return m
    }
    private func sync(){
        picker.title=Self.names[selectedSegment==0 ? 0:1]
        picker.toolTip="反推范围 · "+picker.title
        picker.setAccessibilityLabel(picker.toolTip)
    }
    override func layout(){
        super.layout()
        put(picker,Self.dividerGap,0,max(1,bounds.width-2*Self.dividerGap),bounds.height)
    }
    override func draw(_ dirtyRect:Rect){
        let edges:[CGFloat]=showsTrailingDivider ? [0.5,bounds.width-0.5]:[0.5]
        for x in edges{
            line(Pt(x:x,y:8),Pt(x:x,y:bounds.height-8),C.white.withAlphaComponent(0.16))
        }
    }
}
