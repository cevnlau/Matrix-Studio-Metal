import AppKit
typealias Rect=NSRect
typealias Pt=NSPoint
typealias C=NSColor
func color(_ hex:Int)->C {C(srgbRed:CGFloat((hex>>16)&255)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)}
let white=color(0xeeeeee),muted=color(0xbebebe)
enum Chrome {
    static let background=color(0x191919)
    static let panel=color(0x292929)
    static func groupBackground(_ tint:C?)->C {
        let base=color(0x242424)
        return tint.flatMap{base.blended(withFraction:0.09,of:$0)} ?? base
    }
    static let action=color(0x7245c7)
    static let pausedAction=color(0x58378e)
    // Structural weight marks are independent of selection and gradient colors.
    static let weightMark=color(0xe8d36d)
    static func overviewMark(weight:Bool,tint:C?,neutral:C=muted)->C {
        tint ?? (weight ? weightMark:neutral)
    }
    static let focus=color(0xb396fa)
    static let link=color(0xd5c3ff)
    static let recovery=color(0x55dfd2)
    static let recoveredCell=color(0x155957)
    static let traceSolved=color(0x8bdbce)
    static let traceMany=color(0xe1bd87)
    static let traceCut=color(0xbda8ef)
    static let multiCell=color(0x694927)
    static let multiple=color(0xecc17b)
    static let wire=color(0x838383)
    static let socket=color(0x999999)
    static let keyline=C.white.withAlphaComponent(0.25)
}
func ui(_ size:CGFloat=13,_ weight:NSFont.Weight = .regular)->NSFont{NSFont.systemFont(ofSize:size,weight:weight)}
func mono(_ size:CGFloat=11,_ bold:Bool=false)->NSFont{NSFont(name:bold ? "Menlo-Bold":"Menlo",size:size) ?? NSFont.monospacedSystemFont(ofSize:size,weight:bold ? .bold:.regular)}
func roundBox(_ r:Rect,_ radius:CGFloat,_ fill:C,_ line:C?=nil,_ width:CGFloat=1){
    let p=NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius)
    fill.setFill();p.fill()
    if let line=line {line.setStroke();p.lineWidth=width;p.stroke()}
}
func line(_ a:Pt,_ b:Pt,_ c:C,_ w:CGFloat=1){
    let p=NSBezierPath();p.move(to:a);p.line(to:b);p.lineWidth=w;c.setStroke();p.stroke()
}
func txt(_ s:String,_ r:Rect,_ font:NSFont=ui(),_ ink:C=white,_ align:NSTextAlignment = .left){
    let style=NSMutableParagraphStyle();style.alignment=align;style.lineBreakMode = .byTruncatingTail
    let attrs:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:ink,.paragraphStyle:style]
    let h=(s as NSString).size(withAttributes:attrs).height
    (s as NSString).draw(in:Rect(x:r.minX,y:r.midY-h/2,width:r.width,height:h+1),withAttributes:attrs)
}
func parameterLabel(_ count:Int)->String {
    count.formatted(.number.locale(Locale(identifier:"zh_CN")))+" 个参数"
}
func num<T:BinaryFloatingPoint>(_ v:T)->String {
    let x=Double(v)
    return String(format:(abs(x)>0 && abs(x)<1e-5)||abs(x)>9999 ? "%.2e":"%.5f",x)
}
func mix(_ r:Double,_ g:Double,_ b:Double)->(C,C){
    let s=[r,g,b].map{$0.rounded()/255}
    let l=s.map{$0<=0.04045 ? $0/12.92:pow(($0+0.055)/1.055,2.4)}
    let light=l[0]*0.2126+l[1]*0.7152+l[2]*0.0722>0.179
    return (C(srgbRed:s[0],green:s[1],blue:s[2],alpha:1),light ? color(0x080808):C.white)
}
// The vector table and the dense bitmap share the same unrounded sRGB channels.
@inline(__always) func gradientChannels(_ g:Float)->(Double,Double,Double) {
    if g==0{return (56,56,56)}
    let t=(48/(1+pow(0.003/abs(Double(g)),0.4))).rounded()/48
    return (62+157*t,43+158*t,98+157*t)
}
@inline(__always) func changeChannels(_ d:Float,_ peak:Float)->(Double,Double,Double) {
    if d==0{return (64,64,64)}
    let a=0.34+0.59*sqrt(min(1,Double(abs(d)/max(1e-16,peak))))
    return d>0 ? (48+207*a,48+54*a,48+59*a):(48+29*a,48+164*a,48+95*a)
}
func paint(_ delta:Float?,peak:Float,grad:Float?,heat:Bool)->(C,C) {
    let rgb:(Double,Double,Double)
    if heat {
        guard let g=grad else{return(color(0x242424),muted)}
        rgb=gradientChannels(g)
    }else{
        guard let d=delta else{return (color(0x303030),white)}
        rgb=changeChannels(d,peak)
    }
    return mix(rgb.0,rgb.1,rgb.2)
}
class Tool:NSButton {
    var actionBlock:()->Void
    var icon:String? {didSet{if oldValue != icon{updateIcon()}}}
    init(_ name:String,_ icon:String?=nil,_ action:@escaping ()->Void) {
        self.icon=icon;actionBlock=action
        super.init(frame:.zero);title=name;target=self;self.action=#selector(hit)
        setButtonType(.momentaryPushIn);isBordered=true;setAccessibilityLabel(name);toolTip=name
        if #available(macOS 26.0,*){bezelStyle = .glass;borderShape = .capsule}
        else{bezelStyle = .rounded}
        controlSize = .regular;font=ui(13,.medium);imageScaling = .scaleProportionallyDown
        updateIcon()
    }
    func updateIcon(){
        image=icon.flatMap{NSImage(systemSymbolName:$0,accessibilityDescription:title)?.withSymbolConfiguration(.init(pointSize:13,weight:.medium))}
        imagePosition=icon==nil ? .noImage:title.isEmpty ? .imageOnly:.imageLeading
    }
    required init?(coder:NSCoder){fatalError()}
    @objc func hit(){if isEnabled{actionBlock()}}
}
class DarkView:NSView {
    override var isFlipped:Bool {true}
    override var isOpaque:Bool {true}
    override func draw(_ rect:Rect){color(0x181818).setFill();rect.fill()}
}
func label(_ s:String,_ size:CGFloat=13,_ c:C=white)->NSTextField {
    let l=NSTextField(labelWithString:s);l.font=ui(size,.medium);l.textColor=c;l.lineBreakMode = .byTruncatingTail;return l
}
func field(_ s:String)->NSTextField {
    let l=NSTextField(string:s);l.font=mono(13);l.isBezeled=true;l.bezelStyle = .roundedBezel
    l.backgroundColor=color(0x1a1a1a);l.textColor=white;l.isEditable=true;return l
}
extension NSView {
    func put(_ v:NSView,_ x:Double,_ y:Double,_ w:Double,_ h:Double){
        v.frame=Rect(x:x,y:y,width:w,height:h);if v.superview !== self{addSubview(v)}
    }
}
struct Cell:Equatable,Hashable {var id:Int,i:Int;init(_ id:Int,_ i:Int){self.id=id;self.i=i}}

