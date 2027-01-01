import AppKit

// Opt in at readout sites. Never scan arbitrary cell contents, formulas, or file names.
final class Metric {
    // Header and thumbnail paints reuse the same small set of shapes and counts.
    private static let cache:NSCache<NSString,Metric>={
        let cache=NSCache<NSString,Metric>();cache.countLimit=768;return cache
    }()
    static func layout(_ text:String,_ font:NSFont)->Metric {
        guard text.utf8.count<160 else{return Metric(text,font)}
        let key="\(font.hash)/\(font.fontName)@\(font.pointSize)/\(font.fontDescriptor.symbolicTraits.rawValue):\(text)" as NSString
        if let saved=cache.object(forKey:key){return saved}
        let value=Metric(text,font);cache.setObject(value,forKey:key);return value
    }
    static let numbers=try! NSRegularExpression(pattern:#"(?<![A-Za-z0-9_])[0-9]+:[0-9]{2}\.[0-9]{2}|(?:(?<![A-Za-z0-9_])|(?<=\bv))[-+−]?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?"#)
    static func box(_ rect:Rect){
        guard rect.width>1,rect.height>1 else{return}
        roundBox(rect.insetBy(dx:0.5,dy:0.5),min(4,rect.height*0.25),
                 C.white.withAlphaComponent(0.045),C.white.withAlphaComponent(0.19),0.75)
    }
    struct Part {
        let text:String,number:Bool,width:CGFloat
    }
    let parts:[Part]
    let natural:CGFloat, count:Int, pad:CGFloat
    var width:CGFloat {natural+CGFloat(count)*pad}
    init(_ text:String,_ font:NSFont){
        let string=text as NSString
        let matches=Self.numbers.matches(in:text,range:NSRange(location:0,length:string.length))
        var runs=[Part](),end=0,total:CGFloat=0
        func add(_ range:NSRange,_ number:Bool){
            guard range.length>0 else{return}
            let fragment=string.substring(with:range)
            let w=ceil((fragment as NSString).size(withAttributes:[.font:font]).width)
            runs.append(Part(text:fragment,number:number,width:w));total+=w
        }
        for m in matches {
            add(NSRange(location:end,length:m.range.location-end),false)
            add(m.range,true)
            end=NSMaxRange(m.range)
        }
        add(NSRange(location:end,length:string.length-end),false)
        natural=total;count=matches.count;parts=runs;pad=max(5,min(10,round(font.pointSize*0.8)))
    }
}

func metricWidth(_ s:String,_ font:NSFont)->CGFloat {Metric.layout(s,font).width}

func metricText(_ s:String,_ r:Rect,_ font:NSFont=ui(),_ c:C=white,_ align:NSTextAlignment = .left){
    guard !s.isEmpty,r.width>0,r.height>0 else{return}
    let run=Metric.layout(s,font)
    guard run.count>0 else{txt(s,r,font,c,align);return}
    let pad=max(4,min(run.pad,floor((r.width-run.natural)/CGFloat(run.count))))
    let width=run.natural+CGFloat(run.count)*pad
    let scale=min(1,max(0.83,r.width/width))
    let offset=max(0,r.width-width*scale)
    let start=align == .center ? offset/2:align == .right ? offset:0
    NSGraphicsContext.saveGraphicsState()
    defer{NSGraphicsContext.restoreGraphicsState()}
    NSBezierPath(rect:r).addClip()
    var transform=AffineTransform()
    transform.translate(x:r.minX+start,y:r.midY)
    transform.scale(x:scale,y:1)
    (transform as NSAffineTransform).concat()
    let h=min(r.height,ceil(font.pointSize*1.25+4))
    var x:CGFloat=0
    for part in run.parts {
        let w=part.width+(part.number ? pad:0)
        let area=Rect(x:x,y:-h/2,width:w,height:h)
        guard (x+w)*scale<=r.width+0.1 else{
            let remaining=r.width/scale-x
            if remaining>0 {txt(part.number ? "…":part.text,Rect(x:x,y:-h/2,width:remaining,height:h),font,c)}
            break
        }
        if part.number {Metric.box(area)}
        txt(part.text,area,font,c,.center)
        x+=w
    }
}

// Use the field's real value for VoiceOver, tooltips and copy. Re-read its font,
// tint and alignment at draw time when the host changes size or appearance.
private final class MetricCell:NSTextFieldCell {
    override func drawInterior(withFrame cellFrame:NSRect,in controlView:NSView){
        guard controlView.isFlipped,!isEditable,!isSelectable,!wraps else{
            super.drawInterior(withFrame:cellFrame,in:controlView);return
        }
        metricText(stringValue,cellFrame,font ?? ui(),textColor ?? white,alignment)
    }
    override var cellSize:NSSize {
        var size=super.cellSize
        size.width=max(size.width,metricWidth(stringValue,font ?? ui())+2)
        return size
    }
}

func metricLabel(_ field:NSTextField,_ text:String,numeric:Bool=true){
    if (field.cell is MetricCell) != numeric,!field.isEditable,!field.isSelectable,let old=field.cell as? NSTextFieldCell {
        let cell=numeric ? MetricCell(textCell:text):NSTextFieldCell(textCell:text)
        cell.isEditable=false;cell.isSelectable=false;cell.isBordered=false;cell.isBezeled=false
        cell.drawsBackground=false;cell.font=old.font;cell.textColor=old.textColor
        cell.alignment=old.alignment;cell.lineBreakMode=old.lineBreakMode;cell.wraps=old.wraps
        cell.usesSingleLineMode=old.usesSingleLineMode;cell.truncatesLastVisibleLine=old.truncatesLastVisibleLine
        field.cell=cell
        field.invalidateIntrinsicContentSize()
        field.needsDisplay=true
    }
    if field.stringValue != text {field.stringValue=text}
}
