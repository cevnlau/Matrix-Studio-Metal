import AppKit

/// One native target per command. Give the visible face one material layer,
/// keeping titles, keyboard equivalents and the full hit area on NSButton.
final class StudioButton:Tool {
    enum Role {case quiet, secondary, primary, destructive, tableInsertion}
    let role:Role
    // A flush segment borrows the bar's outline, clipped to its own hit area.
    var highlightsContainerSegment=false
    private var pointer:NSTrackingArea?
    private var hovering=false {didSet{if oldValue != hovering {updateFace()}}}
    private let legend=Ink()
    private var surface:NSView?
    init(_ role:Role,_ name:String,_ icon:String?=nil,_ action:@escaping ()->Void){
        self.role=role
        super.init(name,icon,action)
        isBordered=false
        font=ui(12.5,role == .primary ? .semibold:.medium)
        focusRingType = .exterior
        legend.passThrough=true
        legend.render={ [weak self] bounds in self?.paint(bounds) }
        if role != .quiet && role != .tableInsertion {
            let pane=glass(legend,radius:16,interactive:true)
            pane.setAccessibilityElement(false)
            surface=pane;addSubview(pane)
        } else {addSubview(legend)}
        updateFace()
    }
    required init?(coder:NSCoder){fatalError()}
    override func hitTest(_ point:Pt)->NSView?{super.hitTest(point)==nil ? nil:self}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        if let t=pointer {removeTrackingArea(t)}
        let t=NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.inVisibleRect,.activeInKeyWindow],owner:self,userInfo:nil)
        addTrackingArea(t);pointer=t
    }
    override func mouseEntered(with e:NSEvent){hovering=true}
    override func mouseExited(with e:NSEvent){hovering=false}
    var face:Rect {
        if highlightsContainerSegment || role == .tableInsertion {return bounds}
        let height=min(34,bounds.height==40 ? 31:bounds.height)
        return Rect(x:0,y:(bounds.height-height)/2,width:bounds.width,height:height)
    }
    override func layout(){
        super.layout()
        (surface ?? legend).frame=face
        if #available(macOS 26,*),let glass=surface as? NSGlassEffectView {
            glass.cornerRadius=face.height/2
        } else {surface?.layer?.cornerRadius=face.height/2}
    }
    override var focusRingMaskBounds:Rect {face}
    override func drawFocusRingMask(){
        if highlightsContainerSegment {paintSegment(in:self,fill:.black,stroke:nil);return}
        let radius:CGFloat=role == .tableInsertion ? 16:face.height/2
        NSBezierPath(roundedRect:face,xRadius:radius,yRadius:radius).fill()
    }
    private func paintSegment(in view:NSView,fill:C,stroke:C?){
        guard let bar=superview else{return}
        let box=view.convert(bar.bounds,from:bar).insetBy(dx:0.5,dy:0.5)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect:view.bounds).addClip()
        roundBox(box,bar.layer?.cornerRadius ?? 0,fill,stroke)
        NSGraphicsContext.restoreGraphicsState()
    }
    override var isEnabled:Bool {didSet{if oldValue != isEnabled {updateFace()}}}
    private func updateFace(){
        surface?.alphaValue=isEnabled ? 1:0.53
        legend.needsDisplay=true
    }
    override func draw(_ dirtyRect:Rect){legend.needsDisplay=true}
    // Empty-workspace actions share one icon area and one caption baseline.
    private func paintInsertion(_ bounds:Rect,hover:Bool,down:Bool) {
        let strong=NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let active=hover || down
        let tint=strong ? C.white:Chrome.link
        let base=color(down ? 0x25232c:hover ? 0x302c39:0x202022)
        let outline=NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:15,yRadius:15)
        base.setFill();outline.fill()
        if !active {outline.setLineDash([4,4],count:2,phase:0)}
        outline.lineWidth=strong ? 1.5:1
        tint.withAlphaComponent(strong ? 0.88:active ? 0.67:0.30).setStroke()
        outline.stroke()

        let mid=bounds.midX,y=bounds.midY-28+(down ? 1:0)
        let grid=tint.withAlphaComponent(active || strong ? 1:0.84)
        let menu:Bool
        switch icon {
        case "chart.bar":
            menu=true
            for (i,h) in [CGFloat(12),24,18].enumerated() {
                let bar=Rect(x:mid-14.5+CGFloat(i)*11,y:y+25-h,width:7,height:h)
                roundBox(bar,2,grid.withAlphaComponent(i==1 ? 0.36:0.12),grid,1.5)
            }
            line(Pt(x:mid-17,y:y+29),Pt(x:mid+17,y:y+29),grid,1.5)
        case "square.grid.2x2":
            menu=true
            for i in 0..<4 {
                let square=Rect(x:mid-13.5+CGFloat(i%2)*16,y:y+1+CGFloat(i/2)*16,width:11,height:11)
                roundBox(square,3,grid.withAlphaComponent(i==0 ? 0.36:0.12),grid,1.5)
            }
        default:
            menu=false
            let x=mid-17
            roundBox(Rect(x:x,y:y,width:30,height:23),4,grid.withAlphaComponent(0.07),grid,1.5)
            roundBox(Rect(x:x+1,y:y+1,width:28,height:6),2,grid.withAlphaComponent(0.22))
            for dy:CGFloat in [7,15]{line(Pt(x:x,y:y+dy),Pt(x:x+30,y:y+dy),grid,1)}
            for dx:CGFloat in [10,20]{line(Pt(x:x+dx,y:y+7),Pt(x:x+dx,y:y+23),grid,1)}
            let center=Pt(x:x+29,y:y+22)
            roundBox(Rect(x:center.x-8,y:center.y-8,width:16,height:16),8,tint,base,2)
            line(Pt(x:center.x-3.5,y:center.y),Pt(x:center.x+3.5,y:center.y),base,1.5)
            line(Pt(x:center.x,y:center.y-3.5),Pt(x:center.x,y:center.y+3.5),base,1.5)
        }
        let faceFont=ui(13,.medium)
        let width=ceil((title as NSString).size(withAttributes:[.font:faceFont]).width)
        let left=mid-(width+(menu ? 14:0))/2
        let ink=active || strong ? C.white:color(0xd4d2da)
        txt(title,Rect(x:left-1,y:y+37,width:width+2,height:20),faceFont,ink,.center)
        if menu {
            let cx=left+width+10,cy=y+47
            let mark=NSBezierPath()
            mark.move(to:Pt(x:cx-3.5,y:cy-1.75))
            mark.line(to:Pt(x:cx,y:cy+1.75))
            mark.line(to:Pt(x:cx+3.5,y:cy-1.75))
            mark.lineWidth=1.5;mark.lineCapStyle = .round;mark.lineJoinStyle = .round
            ink.setStroke();mark.stroke()
        }
    }
    private func paint(_ bounds:Rect) {
        let primary=role == .primary,quiet=role == .quiet
        let down=isEnabled && (cell?.isHighlighted ?? false)
        if role == .tableInsertion {paintInsertion(bounds,hover:isEnabled && hovering,down:down);return}
        let hover=isEnabled && hovering && window?.isKeyWindow==true
        let ink:C = !isEnabled ? muted : role == .destructive ? color(0xffb0a9) : (primary ? .white:quiet ? Chrome.link:white)
        let strong=NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let radius=bounds.height/2
        if #unavailable(macOS 26) {
            if !quiet {roundBox(bounds,radius,C.white.withAlphaComponent(0.08))}
        }
        // Tint the glass content, so the default stays identifiable when
        // the system desaturates the material of an inactive window.
        if primary && isEnabled {
            roundBox(bounds.insetBy(dx:0.5,dy:0.5),radius-0.5,Chrome.action.withAlphaComponent(0.58),
                     Chrome.link.withAlphaComponent(0.22),0.65)
        }
        if hover || down || strong {
            let fill=down ? C.black.withAlphaComponent(0.14):C.white.withAlphaComponent(hover ? 0.08:0)
            let stroke=strong ? C.white.withAlphaComponent(0.55):nil
            if highlightsContainerSegment {paintSegment(in:legend,fill:fill,stroke:stroke)}
            else {roundBox(bounds.insetBy(dx:0.5,dy:0.5),radius,fill,stroke)}
        }
        let caption=imagePosition == .imageOnly ? "":title
        let font=font ?? ui(12.5,.medium)
        let labelWidth=ceil((caption as NSString).size(withAttributes:[.font:font]).width)
        let size=image?.size ?? .zero
        let hasIcon=imagePosition != .noImage && size.width>0
        let width=hasIcon ? size.width:0
        let gap:CGFloat=hasIcon && !caption.isEmpty ? 6:0
        let left=(bounds.width-labelWidth-gap-width)/2
        if hasIcon,let image=image {
            let hue=ink
            let glyph=image.withSymbolConfiguration(.init(paletteColors:[hue])) ?? image
            let r=Rect(x:left,y:bounds.midY-size.height/2,width:size.width,height:size.height)
            glyph.draw(in:r,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
        if !caption.isEmpty {
            txt(caption,Rect(x:left+width+gap-1,y:0,width:labelWidth+2,height:bounds.height),font,ink,.center)
        }
    }
}
