import AppKit

// Editing is local to this panel until the user accepts a valid name and membership.
final class GroupDialog: Overlay, NSTextFieldDelegate {
    struct Selection {
        let name:String
        let ids:Set<Int>
    }

    let nameField=field("")
    let heading:NSTextField
    let accept:Tool
    let cancel=StudioButton(.secondary,"取消"){NSApp.stopModal(withCode:.cancel)}
    private let renaming:Bool
    private let initial:Set<Int>
    private(set) var choices=[(id:Int,button:NSButton)]()
    private var result:Selection?
    private let fieldBox=Rect(x:20,y:49,width:332,height:36)
    private var listBox=Rect.zero

    init(name:String, renaming:Bool, initial:Set<Int>, choices tiles:[Tile]){
        self.renaming=renaming;self.initial=initial
        heading=label(renaming ? "重命名组":"建组")
        accept=StudioButton(.primary,renaming ? "确定":"建组"){}
        let extra:CGFloat=tiles.isEmpty ? 0:CGFloat(min(8,tiles.count)*28+22)
        super.init(frame:Rect(x:0,y:0,width:372,height:155+extra))
        heading.font=ui(16,.semibold)
        put(heading,21,15,330,23)

        nameField.stringValue=name
        nameField.font=ui(14)
        nameField.placeholderString="组名"
        nameField.setAccessibilityLabel("组名")
        nameField.isBezeled=false
        nameField.drawsBackground=false
        nameField.focusRingType = .none
        nameField.usesSingleLineMode=true
        nameField.cell?.isScrollable=true
        nameField.delegate=self
        put(nameField,30,58,312,19)

        if !tiles.isEmpty {
            listBox=Rect(x:20,y:97,width:332,height:extra-12)
            let list=NSScrollView()
            list.hasVerticalScroller=true
            list.autohidesScrollers=true
            list.drawsBackground=false
            let entries=Overlay(frame:Rect(x:0,y:0,width:300,height:CGFloat(tiles.count*28)))
            for (j,t) in tiles.enumerated(){
                let box=NSButton(checkboxWithTitle:t.name,target:self,action:#selector(validate))
                box.state=initial.contains(t.id) ? .on:.off
                box.font=ui(13)
                box.lineBreakMode = .byTruncatingTail
                entries.put(box,1,CGFloat(j*28),298,28)
                choices.append((t.id,box))
            }
            list.documentView=entries
            put(list,listBox.minX+9,listBox.minY+5,listBox.width-13,listBox.height-10)
        }

        accept.actionBlock={ [weak self] in self?.submit() }
        cancel.keyEquivalent="\u{1b}"
        put(cancel,166,bounds.maxY-52,88,34)
        put(accept,264,bounds.maxY-52,88,34)
        validate()
    }
    required init?(coder:NSCoder){fatalError()}

    private var cleanName:String {
        let value=nameField.currentEditor()?.string ?? nameField.stringValue
        return value.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private var members:Set<Int> {
        choices.isEmpty ? initial:Set(choices.compactMap{$0.button.state == .on ? $0.id:nil})
    }
    @objc func validate(){
        accept.isEnabled=(1...48).contains(cleanName.count) && members.count >= (renaming ? 1:2)
        accept.superview?.alphaValue=accept.isEnabled ? 1:0.5
        needsDisplay=true
    }
    func controlTextDidChange(_ notification:Notification){validate()}
    func controlTextDidBeginEditing(_ notification:Notification){needsDisplay=true}
    func controlTextDidEndEditing(_ notification:Notification){validate()}
    func control(_ control:NSControl,textView:NSTextView,doCommandBy command:Selector)->Bool {
        if textView.hasMarkedText(){return false}
        if command == #selector(NSResponder.insertNewline(_:)){submit();return true}
        if command == #selector(NSResponder.cancelOperation(_:)){cancel.hit();return true}
        return false
    }
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if (event.keyCode==36 || event.keyCode==76),event.modifierFlags.intersection([.control,.command,.option,.shift]).isEmpty,
           (nameField.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            submit()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    private func submit(){
        validate()
        guard accept.isEnabled else{return}
        result=Selection(name:cleanName,ids:members)
        NSApp.stopModal(withCode:.OK)
    }
    override func draw(_ dirtyRect:Rect){
        NSGradient(starting:color(0x303030),ending:color(0x242424))?.draw(in:bounds,angle:90)
        let active=nameField.currentEditor() != nil
        roundBox(fieldBox,9,color(0x191919),active ? Chrome.focus:Chrome.keyline,active ? 1.4:0.8)
        if !listBox.isEmpty {roundBox(listBox,9,color(0x212121),Chrome.keyline,0.6)}
    }
    func present(in parent:NSWindow)->Selection? {
        let panel=NSPanel(contentRect:bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        panel.title=heading.stringValue
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent=true
        panel.titlebarSeparatorStyle = .none
        panel.isReleasedWhenClosed=false
        panel.alphaValue=parent.alphaValue
        panel.ignoresMouseEvents=parent.ignoresMouseEvents
        panel.contentView=self
        panel.initialFirstResponder=nameField
        panel.setFrameOrigin(Pt(x:parent.frame.midX-panel.frame.width/2,y:parent.frame.midY-panel.frame.height/2))
        panel.makeFirstResponder(nameField)
        nameField.selectText(nil)
        defer{panel.orderOut(nil)}
        panel.prepareVerificationModal()
        return NSApp.runModal(for:panel) == .OK ? result:nil
    }
}
