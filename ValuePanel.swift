import AppKit

extension Studio {
    func promptValue(title:String,subtitle:String,initial:String,numeric:Bool,acceptTitle:String?=nil,
                     validate:@escaping (String)throws->Void)->String? {
        stop()
        let view=ValuePanel(title:title,subtitle:subtitle,initial:initial,numeric:numeric,acceptTitle:acceptTitle,validate:validate)
        let panel=NSPanel(contentRect:view.bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        panel.title=title;panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent=true;panel.titlebarSeparatorStyle = .none
        panel.isReleasedWhenClosed=false;panel.level = .modalPanel
        panel.alphaValue=window.alphaValue;panel.ignoresMouseEvents=window.ignoresMouseEvents
        panel.contentView=view;panel.initialFirstResponder=view.input
        panel.setFrameOrigin(Pt(x:window.frame.midX-panel.frame.width/2,y:window.frame.midY-panel.frame.height/2))
        panel.makeFirstResponder(view.input);view.input.selectText(nil)
        view.styleEditor()
        defer{panel.orderOut(nil)}
        panel.prepareVerificationModal()
        guard NSApp.runModal(for:panel) == .OK else{return nil}
        return view.result
    }
}

final class ValuePanel:Overlay,NSTextFieldDelegate {
    let heading:NSTextField,position:NSTextField,input:NSTextField
    let errorText=label("",12,color(0xff9b9f))
    let accept:Tool
    let cancel=StudioButton(.secondary,"取消"){NSApp.stopModal(withCode:.cancel)}
    private let numeric:Bool
    private let validate:(String)throws->Void
    private let box:Rect
    private(set) var result:String?

    init(title:String,subtitle:String,initial:String,numeric:Bool,acceptTitle:String?=nil,validate:@escaping (String)throws->Void) {
        self.numeric=numeric;self.validate=validate
        heading=label(title,16);heading.font=ui(16,.semibold)
        position=label(subtitle,12,muted);position.alignment = .right
        input=field(initial)
        accept=StudioButton(.primary,acceptTitle ?? (numeric ? "重算":"应用")){}
        let positionWidth=metricWidth(subtitle,position.font ?? ui(12,.medium))
        let side=min(208,max(100,ceil(positionWidth)+12))
        let w=min(512,max(376,ceil(heading.intrinsicContentSize.width)+side+58))
        box=Rect(x:20,y:49,width:w-40,height:36)
        super.init(frame:Rect(x:0,y:0,width:w,height:155))
        put(heading,20,15,w-52-side,24);put(position,w-20-side,16,side,23)
        if numeric {metricLabel(position,subtitle)}
        heading.toolTip=title;position.toolTip=subtitle

        input.font=numeric ? mono(14):ui(14)
        input.focusRingType = .none;input.isBezeled=false;input.drawsBackground=false
        input.usesSingleLineMode=true;input.cell?.isScrollable=true
        input.setAccessibilityLabel(title+" "+subtitle)
        input.delegate=self
        put(input,30,box.midY-9.5,w-60,19)
        put(errorText,20,103,w-236,34)

        cancel.keyEquivalent="\u{1b}"
        accept.actionBlock={ [weak self] in self?.submit() }
        put(cancel,w-206,103,88,34)
        put(accept,w-108,103,88,34)
    }
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ dirty:Rect) {
        NSGradient(starting:color(0x303030),ending:color(0x242424))?.draw(in:bounds,angle:90)
        let active=input.currentEditor() != nil
        let edge=errorText.stringValue.isEmpty ? (active ? Chrome.focus:Chrome.keyline):errorText.textColor
        roundBox(box,9,Chrome.background,edge,active ? 1.4:0.8)
    }
    func styleEditor() {
        if let editor=input.currentEditor() as? NSTextView {
            editor.selectedTextAttributes=[.backgroundColor:Chrome.pausedAction,.foregroundColor:white]
            editor.insertionPointColor=Chrome.link
        }
        needsDisplay=true
    }
    func controlTextDidBeginEditing(_ notification:Notification){styleEditor()}
    func controlTextDidEndEditing(_ notification:Notification){needsDisplay=true}
    func controlTextDidChange(_ notification:Notification) {
        errorText.stringValue="";errorText.toolTip=nil;needsDisplay=true
    }
    func control(_ control:NSControl,textView:NSTextView,doCommandBy command:Selector)->Bool {
        guard !textView.hasMarkedText() else{return false}
        if command == #selector(NSResponder.insertNewline(_:)){submit();return true}
        if command == #selector(NSResponder.cancelOperation(_:)){cancel.hit();return true}
        return false
    }
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if (input.currentEditor() as? NSTextView)?.hasMarkedText()==true {return false}
        if (event.keyCode==36 || event.keyCode==76),
           event.modifierFlags.intersection([.control,.command,.option,.shift]).isEmpty {
            submit();return true
        }
        return super.performKeyEquivalent(with:event)
    }
    private func submit() {
        guard result==nil else{return}
        let raw=input.currentEditor()?.string ?? input.stringValue
        let value=numeric ? raw.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"−",with:"-"):raw
        do {
            try validate(value)
            result=value
            NSApp.stopModal(withCode:.OK)
        }catch{
            errorText.stringValue=error.localizedDescription;errorText.toolTip=error.localizedDescription
            window?.makeFirstResponder(input)
            input.selectText(nil)
            needsDisplay=true
        }
    }
}
