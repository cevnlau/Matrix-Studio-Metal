import AppKit

extension Canvas {
    func addSkillSave(to menu:NSMenu,ids:Set<Int>) {
        guard model==nil,detail==nil,ids.count>=2 else{return}
        menu.act("保存为连接组 Skill…",symbol:"square.and.arrow.down"){[weak self] in
            self?.s.showSkillPanel(saving:ids)
        }
    }
}

extension Studio {
    func showSkillPanel(saving ids:Set<Int>?=nil,at point:Pt?=nil,source:String?=nil) {
        guard canAutosave,feed==nil,root.modelView==nil,canvas.detail==nil,
              !projectChanges.closed,!projectChanges.reviewing,window.attachedSheet==nil,NSApp.modalWindow==nil else{return}
        guard !running,!busy,!editPending else{tell("请暂停训练，等待表格更新完成");return}
        do {
            let form=try SkillPanel(self,saving:ids,at:point,source:source)
            let panel=form.makePanel(in:window)
            defer{panel.orderOut(nil)}
            panel.prepareVerificationModal()
            NSApp.runModal(for:panel)
        }catch{tell(error.localizedDescription)}
    }
}

// Both modes use a snapshot of the project. Only the primary action writes
// to the local library or the active project. Selecting a port is a draft.
final class SkillPanel:Overlay,NSTextFieldDelegate,NSTextViewDelegate,NSMenuDelegate {
    private unowned let studio:Studio
    private let project:String,revision:Int,step:Int
    private let saving:Bool,point:Pt?
    private let records:[ConnectionSkill]
    private(set) var current:ConnectionSkill
    let library=EditorPicker(),name=field("")
    let summary=editor(""),evidence=editor("")
    let scroll=NSScrollView(),body=Form()
    let submit:StudioButton,cancel=StudioButton(.secondary,"取消"){}
    let experiment=StudioButton(.quiet,"运行干预","play.circle"){}
    let probe=StudioButton(.quiet,"测试下游影响","waveform.path.ecg"){}
    let message=label("",12,color(0xff9999))
    private(set) var result=""
    private(set) var portNames=[String:NSTextField]()
    private(set) var bindings=[String:EditorPicker]()
    private let targets:[SkillPin]
    private var y:CGFloat=0
    private var width:CGFloat {bounds.width-48}
    private var caption:String {saving ? "保存连接组 Skill":"连接组 Skill 库"}

    init(_ s:Studio,saving ids:Set<Int>?=nil,at point:Pt?=nil,source:String?=nil)throws{
        studio=s;project=s.liveProject;revision=s.liveRevision;step=s.sheet.step
        self.point=point;saving=ids != nil
        if let ids {
            current=try s.skillDraft(ids)
            records=[]
        }else{
            records=try s.connectionSkills()
            guard let first=records.first(where:{source==nil || $0.id==source}) else{throw Issue("本机库中找不到此 Skill")}
            current=first
        }
        targets=s.sheet.tiles.flatMap{t in t.wires.indices.compactMap{t.wires[$0]==nil ? SkillPin(table:t.id,slot:$0):nil}}
        submit=StudioButton(.primary,ids==nil ? "插入工程":"保存到库"){}
        let h=max(365,min(612,s.window.frame.height-46))
        super.init(frame:Rect(x:0,y:0,width:608,height:h))
        let title=label(caption)
        title.font=ui(17,.semibold)
        put(title,24,14,218,30)
        if saving {
            let stats=label("",12,muted)
            stats.alignment = .right
            metricLabel(stats,counts)
            put(stats,249,14,335,30)
        }else{
            configure(library,"选择连接组 Skill")
            let grouped=Dictionary(grouping:records,by:\.name)
            for (i,record) in records.enumerated(){
                let source=record.pluginID != nil ? "插件":(record.builtin ? "内置":"本机")
                let matches=grouped[record.name] ?? []
                let origin=matches.filter{($0.pluginID != nil)==(record.pluginID != nil) && $0.builtin==record.builtin}.count>1
                    ? source+" "+String(record.id.prefix(8)):source
                let title=matches.count>1 ? record.name+" · "+origin:record.name
                let item=NSMenuItem(title:title,action:nil,keyEquivalent:"")
                item.toolTip=title+" · "+record.id
                item.tag=i;item.representedObject=[record.name,origin]
                library.menu?.addItem(item)
            }
            library.selectItem(at:records.firstIndex{$0.id==current.id} ?? 0)
            library.target=self;library.action=#selector(switchSkill)
            put(library,244,13,340,32)
        }
        scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.scrollerStyle = .overlay;scroll.documentView=body
        put(scroll,0,59,bounds.width,h-121)
        message.maximumNumberOfLines=2;message.lineBreakMode = .byWordWrapping
        put(message,24,h-51,318,40)
        put(cancel,378,h-48,90,34);put(submit,478,h-48,106,34)
        submit.actionBlock={[weak self] in self?.commit()}
        cancel.actionBlock={[weak self] in self?.finish(.cancel)}
        cancel.keyEquivalent="\u{1b}"
        experiment.actionBlock={[weak self] in self?.runExperiment()}
        probe.actionBlock={[weak self] in self?.runProbe()}
        probe.toolTip="在工程副本中将选区对外输出置零，比较下游结果。选区须有下游表。"
        render()
    }
    required init?(coder:NSCoder){fatalError()}
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if [36,76].contains(event.keyCode),event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
           window?.firstResponder !== summary.1,window?.firstResponder !== evidence.1,
           (window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
            submit.hit()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }

    private var counts:String {
        "\(current.tiles.count) 张表   ·   "+parameterLabel(current.tiles.reduce(0){$0+$1.parameterCount})
    }
    private func styled(_ view:NSView) {
        view.wantsLayer=true;view.layer?.masksToBounds=true
        view.layer?.cornerRadius=8;view.layer?.borderWidth=0.8
        view.layer?.borderColor=Chrome.keyline.cgColor;view.layer?.backgroundColor=color(0x1a1a1b).cgColor
    }
    private func entry(_ input:NSTextField,_ title:String,_ value:String,x:CGFloat){
        let frame=Form()
        styled(frame)
        body.put(frame,x,y,bounds.width-24-x,32)
        input.font=ui(13,.medium);input.usesSingleLineMode=true;input.cell?.isScrollable=true
        input.isBordered=false;input.isBezeled=false;input.drawsBackground=false;input.focusRingType = .none
        input.setAccessibilityLabel(title);input.placeholderString=title;input.stringValue=value;input.delegate=self
        frame.put(input,9,7,frame.bounds.width-18,19)
    }
    private func textEntry(_ pair:(NSScrollView,NSTextView),_ title:String,height:CGFloat){
        if pair.1===evidence.1 {
            body.put(label(title,13,muted),24,y,78,24)
            body.put(probe,bounds.width-160,y-3,136,30)
            y+=31
        }else{body.put(label(title,13,muted),24,y+6,78,20)}
        let (box,text)=pair
        styled(box);box.borderType = .noBorder;box.autohidesScrollers=true;box.scrollerStyle = .overlay
        text.setAccessibilityLabel(title)
        text.font=ui(13);text.backgroundColor=color(0x1a1a1b);text.insertionPointColor=Chrome.link
        text.isAutomaticTextReplacementEnabled=false;text.allowsUndo=true;text.delegate=self
        text.minSize=NSSize(width:0,height:height);text.textContainer?.widthTracksTextView=true
        text.frame.size=NSSize(width:width-90,height:height)
        body.put(box,114,y,width-90,height)
        y+=height+11
    }
    private func reading(_ text:String){
        guard !text.isEmpty else{return}
        let note=NSTextField(wrappingLabelWithString:text)
        note.font=ui(13);note.textColor=white;note.isSelectable=true
        note.preferredMaxLayoutWidth=width
        let h=ceil(note.cell?.cellSize(forBounds:Rect(x:0,y:0,width:width,height:1e6)).height ?? 22)+2
        body.put(note,24,y,width,h)
        y+=h+8
    }
    private func section(_ title:String){
        y+=9
        let bar=Ink()
        bar.render={bounds in Chrome.keyline.setFill();bounds.fill()}
        body.put(bar,24,y,width,1);y+=12
        let label=label(title)
        label.font=ui(13,.semibold)
        body.put(label,24,y,180,24)
        y+=32
    }
    private func configure(_ picker:EditorPicker,_ title:String){
        picker.isBordered=false;picker.focusRingType = .none;picker.font=ui(13,.medium)
        picker.setAccessibilityLabel(title)
    }
    private func displayError(_ text:String=""){
        message.stringValue=text
        message.toolTip=text.isEmpty ? nil:text
    }
    @objc func switchSkill(){
        let i=library.indexOfSelectedItem
        guard records.indices.contains(i),records[i].id != current.id else{return}
        current=records[i];result="";bindings.removeAll()
        render()
    }
    private func render(){
        body.subviews.forEach{$0.removeFromSuperview()}
        y=16;displayError()
        if saving {
            body.put(label("名称",13,muted),24,y+6,78,20)
            entry(name,"Skill 名称",current.name,x:114)
            y+=43
            textEntry(summary,"说明",height:56)
            textEntry(evidence,"分析证据",height:78)
        }else{
            let stats=label("",12,muted)
            metricLabel(stats,counts+"   ·   \(current.inputs.count) 个输入   ·   \(current.outputs.count) 个输出")
            body.put(stats,24,y,width,22);y+=30
            reading(current.summary)
            if canExperiment || !current.evidence.isEmpty {
                section("分析证据")
                if canExperiment {body.put(experiment,bounds.width-130,y-36,108,30)}
                reading(current.evidence)
            }
            if !result.isEmpty {
                let rows=result.components(separatedBy:"\n")
                let pane=Form()
                styled(pane)
                let h=CGFloat(rows.count*25+16)
                body.put(pane,24,y,width,h)
                for (i,text) in rows.enumerated(){
                    let row=label("",13,i==rows.count-1 ? Chrome.link:white)
                    metricLabel(row,text)
                    pane.put(row,13,8+CGFloat(i*25),width-26,25)
                }
                y+=h+6
            }
        }
        ports(current.inputs,incoming:true)
        ports(current.outputs,incoming:false)
        body.frame=Rect(x:0,y:0,width:bounds.width,height:y+10)
        scroll.contentView.scroll(to:.zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        if saving {validate()}
    }
    private func ports(_ list:[SkillPort],incoming:Bool){
        guard !list.isEmpty else{return}
        section(incoming ? "输入":"输出")
        let note=saving ? "自定义端口名":incoming ? "选择来源表":"连接到空闲端口"
        body.put(label(note,12,muted),280,y-32,width-256,24)
        for port in list {
            let text:String
            if saving {
                let id=port.table ?? port.pins.first?.table
                text=id.flatMap{studio.sheet.at($0)?.name} ?? port.name
            }else{text=port.name}
            let title=label(text)
            title.toolTip=text
            body.put(title,24,y+5,157,22)
            if let rows=port.rows,let cols=port.cols {
                let dimensions=label("",11,muted)
                dimensions.alignment = .right
                metricLabel(dimensions,"\(rows) × \(cols)")
                body.put(dimensions,183,y+5,85,22)
            }
            if saving {
                let input=field("")
                entry(input,incoming ? "输入名称":"输出名称",port.name,x:280)
                portNames[port.id]=input
            }else{
                let picker=bindings[port.id] ?? EditorPicker()
                if bindings[port.id]==nil {
                    configure(picker,port.name)
                    let optionsAvailable=incoming ? studio.sheet.tiles.contains{compatible($0,port)}:!targets.isEmpty
                    let placeholder=port.embedded ? "使用自带值":!incoming ? "不连接":optionsAvailable ? "暂不连接":"未连接 · 无匹配表"
                    picker.addItem(withTitle:placeholder)
                    picker.lastItem?.tag = -1
                    picker.isEnabled=optionsAvailable
                    picker.toolTip=optionsAvailable ? port.name:incoming ? "工程中没有可连接的来源表":"工程中没有空闲输入端口"
                    bindings[port.id]=picker
                    picker.menu?.delegate=self
                }
                body.put(picker,280,y,width-256,32)
            }
            y+=40
        }
    }
    private func compatible(_ t:Tile,_ port:SkillPort)->Bool {
        guard !t.op.loss,let shape=studio.plan.shapes[t.id] else{return false}
        return (port.rows==nil || port.rows==shape.r) && (port.cols==nil || port.cols==shape.c)
    }
    // A large selection can expose hundreds of ports. Populate only the
    // pop-up that actually opens, and keep menu tags stable across rerenders.
    func menuNeedsUpdate(_ menu:NSMenu){
        guard menu.delegate===self,let (id,picker)=bindings.first(where:{$0.value.menu===menu}) else{return}
        menu.delegate=nil
        func add(_ title:String,_ tag:Int,_ shape:String=""){
            let item=NSMenuItem(title:shape.isEmpty ? title:title+"　"+shape,action:nil,keyEquivalent:"")
            item.tag=tag;item.representedObject=[title,shape]
            menu.addItem(item)
        }
        if let port=current.inputs.first(where:{$0.id==id}) {
            for t in studio.sheet.tiles where compatible(t,port) {
                add(studio.sheet.displayName(t),t.id,studio.plan.shapes[t.id]?.info ?? "")
            }
        }else{
            for (i,pin) in targets.enumerated(){
                guard let t=studio.sheet.at(pin.table),t.portTitles.indices.contains(pin.slot) else{continue}
                add(studio.sheet.displayName(t)+" · "+t.portTitles[pin.slot],i)
            }
        }
        picker.selectItem(at:0)
    }

    private func validate(){
        let n=(name.currentEditor()?.string ?? name.stringValue).trimmingCharacters(in:.whitespacesAndNewlines)
        let names=[current.inputs,current.outputs].map{ports in
            ports.compactMap{portNames[$0.id]}.map{($0.currentEditor()?.string ?? $0.stringValue).trimmingCharacters(in:.whitespacesAndNewlines)}
        }
        let error:String
        if !(1...48).contains(n.count){error="名称需为 1 至 48 个字符"}
        else if summary.1.string.count>2000{error="说明最多 2,000 个字符"}
        else if evidence.1.string.count>16000{error="分析证据最多 16,000 个字符"}
        else if names.contains(where:{$0.contains("")}){error="请填写所有端口名"}
        else if names.contains(where:{$0.contains(where:{$0.count>48})}){error="端口名最多 48 个字符"}
        else if names.contains(where:{Set($0).count != $0.count}){error="同类端口名不能重复"}
        else{error=""}
        displayError(error)
        submit.isEnabled=error.isEmpty
    }
    func controlTextDidChange(_ note:Notification){validate()}
    func textDidChange(_ note:Notification){validate()}
    func controlTextDidBeginEditing(_ note:Notification){
        (note.object as? NSTextField)?.superview?.layer?.borderColor=Chrome.focus.cgColor
    }
    func controlTextDidEndEditing(_ note:Notification){
        (note.object as? NSTextField)?.superview?.layer?.borderColor=Chrome.keyline.cgColor
        validate()
    }
    func textDidBeginEditing(_ note:Notification){
        (note.object as? NSTextView)?.enclosingScrollView?.layer?.borderColor=Chrome.focus.cgColor
    }
    func textDidEndEditing(_ note:Notification){
        (note.object as? NSTextView)?.enclosingScrollView?.layer?.borderColor=Chrome.keyline.cgColor
    }
    private var canExperiment:Bool {
        ["carry","carry-example","conv1d","conv1d-train"].contains(current.id)
    }
    private func runExperiment(){
        do {
            switch current.id {
            case "conv1d","conv1d-train":result=try studio.runConvDemo().text
            case "carry","carry-example":result=try studio.runCarryDemo().text
            default:return
            }
            render()
        }catch{displayError(error.localizedDescription)}
    }
    private func runProbe(){
        guard unchanged() else{return}
        do {
            let report=try studio.probeSkill(current).text
            let text=evidence.1
            let insertion=NSRange(location:(text.string as NSString).length,length:0)
            text.insertText((insertion.location>0 && !text.string.hasSuffix("\n") ? "\n":"")+report,replacementRange:insertion)
            text.scrollRangeToVisible(text.selectedRange())
            validate()
        }catch{displayError(error.localizedDescription)}
    }
    private func unchanged()->Bool{
        guard studio.liveProject==project,studio.liveRevision==revision,studio.sheet.step==step,
              !studio.running,!studio.busy,!studio.editPending else{
            displayError("工程已变化，请关闭后重新打开");return false
        }
        return true
    }
    private func commit(){
        guard window?.makeFirstResponder(nil) != false,unchanged() else{return}
        do{
            if saving {
                validate()
                guard submit.isEnabled else{return}
                var item=current
                item.name=name.stringValue
                item.summary=summary.1.string;item.evidence=evidence.1.string
                func renamed(_ port:SkillPort)->SkillPort {
                    var copy=port
                    copy.name=portNames[port.id]?.stringValue ?? port.name
                    return copy
                }
                item.inputs=item.inputs.map(renamed);item.outputs=item.outputs.map(renamed)
                current=try studio.saveSkill(item)
            }else{
                var inputs=[String:Int](),outputs=[String:[SkillPin]]()
                for port in current.inputs {
                    if let id=bindings[port.id]?.selectedTag(),id>=0 {inputs[port.id]=id}
                }
                for port in current.outputs {
                    if let i=bindings[port.id]?.selectedTag(),targets.indices.contains(i){outputs[port.id]=[targets[i]]}
                }
                try studio.insertSkill(current,at:point,inputs:inputs,outputs:outputs)
            }
            finish(.OK)
        }catch{displayError(error.localizedDescription)}
    }
    private func finish(_ code:NSApplication.ModalResponse){
        if let window,NSApp.modalWindow===window{NSApp.stopModal(withCode:code)}
    }
    func makePanel(in parent:NSWindow)->NSPanel {
        let p=NSPanel(contentRect:bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        p.isReleasedWhenClosed=false
        p.title=caption;p.titleVisibility = .hidden;p.titlebarAppearsTransparent=true;p.titlebarSeparatorStyle = .none
        p.contentView=self;p.initialFirstResponder=saving ? name:library
        p.setFrameOrigin(Pt(x:parent.frame.midX-p.frame.width/2,y:parent.frame.midY-p.frame.height/2))
        if saving {p.makeFirstResponder(name);name.selectText(nil)}
        return p
    }
    override func draw(_ dirty:Rect){
        NSGradient(starting:color(0x303030),ending:color(0x242424))?.draw(in:bounds,angle:90)
        for y in [CGFloat(58),bounds.height-62] {
            line(Pt(x:0,y:y),Pt(x:bounds.width,y:y),Chrome.keyline,0.8)
        }
    }
}

