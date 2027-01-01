import AppKit

enum DisplayMode:Int,CaseIterable {
    case change,gradient,recovery,none
    var title:String {
        switch self {
        case .change:return "数值变化"
        case .gradient:return "梯度强度"
        case .recovery:return "反推来源"
        case .none:return "无"
        }
    }
    var colorHelp:String {
        switch self {
        case .none:return "显示原值。缩略图默认用黄色标记权重，灰色标记运算。"
        case .change:return "红色表示增加，绿色表示减少，灰色表示不变。没有可比记录时保留原样。"
        case .gradient:return "紫色越亮，梯度绝对值越大。零值为灰色，缺少梯度时不着色。"
        case .recovery:return """
            青色表示可还原。
            琥珀色表示多解，多个原值都可能得到同一结果。
            灰色表示未判定，尚不能确定能否还原。
            紫色菱形表示局部压缩。
            """
        }
    }
    var shortcut:String {
        switch self {
        case .change,.none:return ""
        case .gradient:return "g"
        case .recovery:return "r"
        }
    }

    // Render at the menu's backing scale, using the same cell colors as the canvas.
    var preview:NSImage {
        NSImage(size:NSSize(width:54,height:26),flipped:true){ _ in
            let palette:[C]
            switch self {
            case .change,.gradient:
                let deltas:[Float]=[1,0.2,0,-0.1,0.45,-1]
                let grads:[Float]=[0.000001,0.00002,0.001,0.0004,0.01,1]
                palette=deltas.indices.map{i in
                    paint(deltas[i],peak:1,grad:grads[i],heat:self == .gradient).0
                }
            case .recovery:
                let colors=legendValues.map{$0.1}
                palette=[colors[0],colors[1],colors[2],colors[2],colors[0],colors[0]]
            case .none:
                palette=Array(repeating:color(0x858585),count:6)
            }
            for (i,ink) in palette.enumerated(){
                let x=1+CGFloat(i%3)*18,y=3+CGFloat(i/3)*11
                roundBox(Rect(x:x,y:y,width:16,height:9),2.5,ink)
            }
            return true
        }
    }
}

extension DisplayMode {
    // Keep the dark report-cell fills in the menu preview. A 7 pt dot on
    // glass uses the corresponding higher-contrast overview marker instead.
    var legendValues:[(String,C)] {
        switch self {
        case .change:return [("增",color(0xff7779)),("减",color(0x59dba3)),("不变",Chrome.socket)]
        case .gradient:return [("弱",color(0x856bb0)),("强",color(0xdbc9ff)),("零值",Chrome.socket)]
        case .recovery:return [("可还原",Chrome.recoveredCell),("多解",Chrome.multiCell),("未判定",color(0x272729))]
        case .none:return []
        }
    }
}

// A single measured strip for the project and model. One set of frames drives
// fitting and drawing, so changing label lengths never redistributes the gaps.
final class ModeLegend:Overlay {
    enum Mark {case dot,diamond}
    struct Item {
        let title:String,color:C,mark:Mark,icon:Rect,text:Rect
    }
    private(set) var mode:DisplayMode = .none
    private var compact=false
    private var font=ui(12,.medium)
    private var measured=[Item]()
    private static let diameter:CGFloat=7,labelGap:CGFloat=5

    func configure(_ next:DisplayMode,compact narrow:Bool) {
        guard mode != next || compact != narrow else{return}
        mode=next;compact=narrow
        font=ui(narrow ? 11:12,.medium)
        let spacing:CGFloat=narrow ? 12:17
        measured.removeAll(keepingCapacity:true)
        func append(_ title:String,_ color:C,_ mark:Mark = .dot) {
            let width=ceil((title as NSString).size(withAttributes:[.font:font]).width)+1
            let x=measured.last.map{$0.text.maxX+spacing} ?? 0
            let icon=Rect(x:x,y:-Self.diameter/2,width:Self.diameter,height:Self.diameter)
            let text=Rect(x:icon.maxX+Self.labelGap,y:-10,width:width,height:20)
            measured.append(Item(title:title,color:color,mark:mark,icon:icon,text:text))
        }
        let values=mode.legendValues
        let colors=mode == .recovery ? [Chrome.traceSolved,Chrome.traceMany,Chrome.socket]:values.map{$0.1}
        for (value,ink) in zip(values,colors) {append(value.0,ink)}
        if mode == .recovery {
            append("局部压缩",Chrome.traceCut,.diamond)
        }
        let help=mode == .none ? nil:mode.colorHelp
        toolTip=help;setAccessibilityHelp(help)
        setAccessibilityElement(help != nil)
        setAccessibilityLabel(help == nil ? nil:mode.title+"图例")
        needsDisplay=true
    }

    var contentWidth:CGFloat {measured.last?.text.maxX ?? 0}
    var items:[Item] {
        measured.prefix{$0.text.maxX<=bounds.width}.map{entry in
            Item(title:entry.title,color:entry.color,mark:entry.mark,
                 icon:entry.icon.offsetBy(dx:bounds.minX,dy:bounds.midY),
                 text:entry.text.offsetBy(dx:bounds.minX,dy:bounds.midY))
        }
    }
    override func hitTest(_ point:Pt)->NSView? {nil}
    override func draw(_ dirtyRect:Rect) {
        for item in items {
            let r=item.icon
            switch item.mark {
            case .dot:
                item.color.setFill();NSBezierPath(ovalIn:r).fill()
            case .diamond:
                let p=NSBezierPath()
                p.move(to:Pt(x:r.midX,y:r.minY));p.line(to:Pt(x:r.maxX,y:r.midY))
                p.line(to:Pt(x:r.midX,y:r.maxY));p.line(to:Pt(x:r.minX,y:r.midY))
                p.close();item.color.setFill();p.fill()
            }
            txt(item.title,item.text,font,muted)
        }
    }
}

// Keep the inset around the preview inside the same clickable control.
final class ModeInset:Overlay {
    override func draw(_ dirtyRect:Rect) {
        WorkspaceFloat.paintSurface(bounds)
    }

    override func mouseDown(with event:NSEvent){
        guard let picker=subviews.compactMap({$0 as? ModePicker}).first else{return}
        let edge=subviews.filter{!$0.isHidden && $0 !== picker}.map{$0.frame.minX}.min() ?? picker.frame.maxX
        guard convert(event.locationInWindow,from:nil).x<edge else{return}
        picker.performClick(nil)
    }
}

final class ModePicker:NSPopUpButton {
    private unowned let studio:Studio
    init(_ studio:Studio){
        self.studio=studio
        super.init(frame:.zero,pullsDown:false)
        isBordered=false;font=ui(13,.medium)
        autoenablesItems=false
        setAccessibilityLabel("显示模式")
        target=self;action = #selector(choose)
        sync()
    }
    required init?(coder:NSCoder){fatalError()}
    func sync(){
        let graph=superview==nil ? nil:studio.canvas.model
        let mode=graph?.outputMode ?? studio.mode
        if numberOfItems==0 {
            for key in DisplayMode.allCases {
                addItem(withTitle:key.title)
                lastItem?.tag=key.rawValue
                lastItem?.image=key.preview
                lastItem?.toolTip=key.colorHelp
            }
        }
        if toolTip != mode.colorHelp {toolTip=mode.colorHelp;setAccessibilityHelp(mode.colorHelp)}
        if selectedTag() != mode.rawValue {selectItem(withTag:mode.rawValue)}
    }
    @objc private func choose(){
        guard let m=DisplayMode(rawValue:selectedTag()) else{return}
        if let g=studio.canvas.model {
            g.outputMode=m
        }else{studio.chooseMode(m)}
    }
}
