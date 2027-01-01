import AppKit

extension Studio {
    func setLoss(goal:Float?,sample:ValidationSample?)throws{
        try configureTraining(rate:sheet.rate,goal:goal,schedule:sheet.schedule,sample:sample)
    }
    func configureTraining(rate:Float,goal:Float?,schedule:TrainingSchedule?,sample:ValidationSample?,
                           batchSize:Int?=nil,multiMask:Bool?=nil)throws{
        guard !editPending else{throw Issue("表格正在更新，请稍后再调整训练设置")}
        guard rate.isFinite,rate>0,rate<=10 else{throw Issue("学习率需大于 0 且不超过 10")}
        if let schedule,!schedule.valid {throw Issue("训练轮次或步数无效")}
        guard goal.map({$0.isFinite && $0>=0}) ?? true else{throw Issue("目标 Loss 需为非负数")}
        var next=sheet
        let size=batchSize ?? sheet.batchSize,shared=multiMask ?? sheet.multiMask
        let batchChanged=size != sheet.batchSize || shared != sheet.multiMask
        if batchChanged {try next.configureBatch(size,multiMask:shared)}
        var state=next.lossState ?? LossState()
        if sample != state.sample {
            state.sample=sample
            // Applying a batch change measures both losses against the new inputs.
            if !batchChanged {
                let value=try sample.map{try engine.validationLoss(next,$0)}
                if let loss=frame.loss{state.observe(LossPoint(step:sheet.step,train:loss,validation:value))}
            }
        }
        state.goal=goal
        if next.lossState != nil || state != LossState() {next.lossState=state}
        next.rate=rate;next.schedule=schedule
        guard next != sheet else{return}
        if batchChanged {
            try apply(next,changingInterval:true)
            autosave()
            return
        }
        stop();remember();sheet=next
        refresh();autosave()
    }
    func trainingSettings(){
        stop()
        let view=LossSettings(self)
        let parent=window!
        let panel=NSPanel(contentRect:view.bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        panel.titleVisibility = .hidden;panel.titlebarAppearsTransparent=true
        panel.titlebarSeparatorStyle = .none
        panel.contentView=view;panel.initialFirstResponder=view.rate
        panel.isReleasedWhenClosed=false
        panel.level = .modalPanel
        var origin=Pt(x:parent.frame.midX-panel.frame.width/2,y:parent.frame.midY-panel.frame.height/2)
        if let visible=parent.screen?.visibleFrame {
            origin.x=max(visible.minX,min(visible.maxX-panel.frame.width,origin.x))
            origin.y=max(visible.minY,min(visible.maxY-panel.frame.height,origin.y))
        }
        panel.setFrameOrigin(origin)
        panel.makeFirstResponder(view.rate);view.rate.selectText(nil)
        if let edit=view.rate.currentEditor() as? NSTextView {
            edit.selectedTextAttributes=[.backgroundColor:Chrome.action,.foregroundColor:white]
            edit.insertionPointColor=Chrome.link
        }
        panel.prepareVerificationModal()
        NSApp.runModal(for:panel);panel.orderOut(nil)
    }
}

final class SchedulePicker:NSSegmentedControl {
    var state:NSControl.StateValue {
        get {selectedSegment==1 ? .on:.off}
        set {selectedSegment=newValue == .on ? 1:0}
    }
}

final class LossSettings:Overlay,NSTextFieldDelegate,NSTextViewDelegate {
    unowned let studio:Studio
    let rate=field(""),goal=field(""),rounds=field(""),steps=field("")
    let limited=SchedulePicker(labels:["不限步数","按轮次"],trackingMode:.selectOne,target:nil,action:nil)
    let total=label("",12,Chrome.link)
    let limitFields=Overlay()
    let batchPicker=EditorPicker(),multiMask=NSSwitch()
    private let batchRow=Overlay(),batchInfo=label("",12,muted),batchTitle=label("每步样本",14)
    private let maskHint=label("",12,muted)
    private var untilCycleBoundary=0
    let enable=NSSwitch()
    private let validationRow=Overlay(),list=NSScrollView()
    private let presetBadge=label("内置示例",12,muted)
    private var presetLoaded=false
    private let rowHeights:[CGFloat]
    private var validationHeight:CGFloat=0
    private var separators=[CGFloat]()
    private var entries=[(NSTextField,Rect)]()
    let errorText=label("",12,color(0xff9295))
    let content=Overlay()
    let roots:[Tile]
    var inputs=[Int:NSTextView]()
    let save=StudioButton(.primary,"应用"){}
    let cancel=StudioButton(.secondary,"取消"){NSApp.stopModal(withCode:.cancel)}
    init(_ s:Studio){
        studio=s
        let state=s.sheet.lossState
        roots=s.sheet.inputTables(s.plan)
        let isText=s.sheet.textTask != nil
        let editable=roots.contains{$0.op == .input} && s.frame.loss != nil
        rowHeights=roots.map{CGFloat(max(50,min(104,18+16*$0.rows)))}
        let listHeight:CGFloat=isText ? 120:rowHeights.reduce(0){$0+$1+34}
        let canMask=s.sheet.maskBatchAvailable || s.sheet.multiMask
        let cycle=s.sheet.sampleCycle
        let canBatch=canMask || cycle != nil || s.sheet.batchSize>1
        if canMask,let cycle,cycle>0 {
            let offset=s.sheet.sampleCursor % cycle
            if offset>0 {untilCycleBoundary=cycle-offset}
        }
        let reserve:CGFloat=canMask ? 106:canBatch ? 70:0
        let height=min(240,listHeight,max(46,(s.window.screen?.visibleFrame.height ?? 800)-430-reserve))
        validationHeight=editable ? height:0
        super.init(frame:Rect(x:0,y:0,width:488,height:246))
        let heading=label("训练设置",18)
        heading.font=ui(18,.semibold)
        let icon=NSImageView()
        icon.image=NSImage(systemSymbolName:"slider.horizontal.3",accessibilityDescription:nil)
        icon.symbolConfiguration=NSImage.SymbolConfiguration(pointSize:17,weight:.medium)
        icon.contentTintColor=Chrome.link
        put(icon,22,20,22,22);put(heading,52,19,350,25)
        func pair(_ host:Overlay,_ x:CGFloat,_ y:CGFloat,_ key:String,_ value:NSTextField) {
            let caption=label(key,13,color(0xceced2))
            host.put(caption,x,y,210,18)
            value.font=mono(14);value.focusRingType = .none
            value.isBordered=false;value.isBezeled=false;value.drawsBackground=false
            value.setAccessibilityLabel(key);value.delegate=self
            value.cell?.usesSingleLineMode=true
            let box=Rect(x:x,y:y+24,width:212,height:36)
            let h=ceil(value.cell?.cellSize.height ?? 18)
            host.put(value,x+11,box.midY-floor(h/2),190,h)
            entries.append((value,box))
        }
        rate.stringValue=String(s.sheet.rate)
        goal.placeholderString="未设置";goal.stringValue=state?.goal.map{String($0)} ?? ""
        pair(self,24,61,"学习率",rate);pair(self,252,61,"目标 Loss",goal)
        limited.target=self;limited.action=#selector(updateSchedule)
        limited.segmentStyle = .rounded
        limited.setAccessibilityLabel("训练计划")
        limited.state=s.sheet.schedule==nil ? .off:.on
        put(label("训练计划",14),24,147,105,20)
        put(limited,252,141,212,32)
        total.alignment = .right
        put(limitFields,24,184,440,90)
        rounds.stringValue=String(s.sheet.schedule?.rounds ?? 1)
        steps.stringValue=String(s.sheet.schedule?.stepsPerRound ?? 100)
        pair(limitFields,0,0,"轮次",rounds);pair(limitFields,228,0,"每轮步数",steps)
        limitFields.put(total,0,68,440,20)
        if canBatch {
            put(batchRow,24,185,440,reserve)
            batchRow.put(batchTitle,0,15,110,20)
            for count in 1...16 {
                batchPicker.addItem(withTitle:String(count))
                batchPicker.lastItem?.tag=count
            }
            batchPicker.selectItem(withTag:s.sheet.batchSize)
            batchPicker.target=self;batchPicker.action=#selector(updateBatch)
            batchRow.put(batchPicker,228,9,212,32)
            if canMask {
                batchRow.put(label("同段多空",14),0,50,88,20)
                maskHint.alignment = .right
                batchRow.put(maskHint,90,50,285,20)
                multiMask.target=self;multiMask.action=#selector(updateBatch)
                multiMask.state=s.sheet.multiMask ? .on:.off
                multiMask.setAccessibilityLabel("同段多空")
                multiMask.toolTip="每个区间遮一处，共享同一次计算。其他空位的原字也不可见。"
                batchRow.put(multiMask,385,47,55,26)
            }
            batchRow.put(batchInfo,0,reserve-27,440,19)
            updateBatch()
        }
        if editable {
            enable.target=self;enable.action=#selector(toggle)
            enable.setAccessibilityLabel("验证样本")
            enable.state=state?.sample==nil ? .off:.on
            put(validationRow,24,186,440,42)
            validationRow.put(label("验证样本",14),0,11,102,20)
            validationRow.put(enable,385,8,55,26)
            presetBadge.alignment = .right
            validationRow.put(presetBadge,229,12,146,18)
            list.drawsBackground=false;list.autohidesScrollers=true;list.hasVerticalScroller=true
            put(list,24,229,440,height)
            content.frame=Rect(x:0,y:0,width:440,height:listHeight)
            list.documentView=content
        }
        save.actionBlock={[weak self] in self?.commit()}
        save.keyEquivalent="\r";cancel.keyEquivalent="\u{1b}"
        errorText.maximumNumberOfLines=2;errorText.lineBreakMode = .byWordWrapping
        put(errorText,24,0,244,40);put(cancel,278,0,88,34);put(save,376,0,88,34)
        updateSchedule();toggle()
    }
    required init?(coder:NSCoder){fatalError()}
    // Build the potentially large editors once, only on first expansion.
    private func prepareSamples(){
        guard validationHeight>0,inputs.isEmpty else{return}
        let s=studio,state=s.sheet.lossState
        if let sample=state?.sample {presetLoaded=sample==s.sheet.presetValidation()}
        func add(_ id:Int,_ row:Int,_ name:String,_ value:String,_ height:CGFloat){
            let y=rowHeights.prefix(row).reduce(0){$0+$1+34}
            let dimensions=label("",12,muted)
            content.put(dimensions,0,y,434,22)
            metricLabel(dimensions,name)
            let (sc,text)=editor(value)
            sc.borderType = .noBorder
            sc.autohidesScrollers=true
            sc.wantsLayer=true
            sc.layer?.cornerRadius=9
            sc.layer?.masksToBounds=true
            sc.layer?.borderColor=white.withAlphaComponent(0.10).cgColor
            sc.layer?.borderWidth=1
            text.backgroundColor=color(0x19191b)
            text.setAccessibilityLabel(name);text.delegate=self
            text.frame.size=NSSize(width:438,height:height)
            text.minSize=NSSize(width:0,height:height)
            text.textContainer?.widthTracksTextView=true
            inputs[id]=text
            content.put(sc,0,y+25,440,height)
        }
        if let task=s.sheet.textTask {
            let ids=state?.sample?.tokens ?? []
            let text=ids.map{s.sheet.words[$0]}.joined(separator:task == .dual ? " ":"")
            add(0,0,task == .dual ? "验证词序 · \((s.sheet.textGraph?.input.cols ?? 0)+1) 词":"验证文本",text,92)
        }else{
            for (index,t) in roots.enumerated(){
                let values=state?.sample?.tables[t.id] ?? t.data
                let lines=(0..<t.rows).map{row in
                    values[(row*t.cols)..<((row+1)*t.cols)].map{String($0)}.joined(separator:"    ")
                }
                let name=t.op == .target && t.name=="训练目标" ? "验证目标":t.name
                add(t.id,index,"\(name)    \(t.rows) × \(t.cols)",lines.joined(separator:"\n"),rowHeights[index])
            }
        }
    }
    private func arrange(){
        let planned=limited.state == .on
        if !planned && (rounds.currentEditor() != nil || steps.currentEditor() != nil) {window?.makeFirstResponder(limited)}
        if enable.state != .on,let editor=window?.firstResponder as? NSTextView,inputs.values.contains(where:{$0===editor}) {window?.makeFirstResponder(enable)}
        limitFields.isHidden = !planned
        var y:CGFloat=planned ? 288:185
        separators=[]
        if batchRow.superview != nil {
            separators.append(y)
            batchRow.setFrameOrigin(Pt(x:24,y:y))
            y+=batchRow.frame.height
        }
        if validationHeight>0 {
            separators.append(y)
            validationRow.setFrameOrigin(Pt(x:24,y:y+4))
            y+=50
            list.isHidden=enable.state != .on
            if !list.isHidden {
                list.setFrameOrigin(Pt(x:24,y:y))
                y+=validationHeight+12
            }
        }
        separators.append(y)
        let h=y+68
        if h != bounds.height {
            if let w=window,w.contentView===self {
                var r=w.frame
                r.origin.y+=r.height-h;r.size.height=h
                if let visible=w.screen?.visibleFrame {
                    r.origin.y=min(visible.maxY-h,max(visible.minY,r.minY))
                }
                w.setFrame(r,display:true)
            }else{setFrameSize(NSSize(width:488,height:h))}
        }
        cancel.setFrameOrigin(Pt(x:278,y:y+16));save.setFrameOrigin(Pt(x:376,y:y+16))
        errorText.setFrameOrigin(Pt(x:24,y:y+13))
        needsDisplay=true
    }
    override func draw(_ dirty:Rect){
        Chrome.panel.setFill();bounds.fill()
        for (entry,box) in entries {
            guard let holder=entry.superview,!holder.isHidden else{continue}
            let active=entry.currentEditor() != nil
            roundBox(convert(box,from:holder),9,color(0x19191b),active ? Chrome.focus:white.withAlphaComponent(0.10),active ? 1.5:1)
        }
        for y in separators {
            line(Pt(x:24,y:y),Pt(x:464,y:y),white.withAlphaComponent(0.10))
        }
    }
    override func hitTest(_ point:Pt)->NSView?{
        let p=convert(point,from:superview)
        for (entry,box) in entries {
            if let host=entry.superview,!host.isHidden,entry.isEnabled,convert(box,from:host).contains(p),!entry.frame.contains(host.convert(p,from:self)){return entry}
        }
        return super.hitTest(point)
    }
    func controlTextDidBeginEditing(_ n:Notification){needsDisplay=true}
    func controlTextDidEndEditing(_ n:Notification){needsDisplay=true}
    private func clearError(){
        errorText.stringValue="";errorText.toolTip=nil
    }
    func textDidChange(_ notification:Notification){
        presetLoaded=false;presetBadge.isHidden=true
        clearError()
    }
    func controlTextDidChange(_ notification:Notification){updateSchedule()}
    private func readSchedule()throws->TrainingSchedule?{
        guard limited.state == .on else{return nil}
        guard let r=Int(rounds.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),
              let n=Int(steps.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),
              (1...999_999).contains(r),(1...999_999).contains(n) else{throw Issue("轮次与步数须为 1 至 999999 的整数")}
        if let current=studio.sheet.schedule,current.rounds==r,current.stepsPerRound==n{return current}
        let next=TrainingSchedule(rounds:r,stepsPerRound:n)
        guard next.valid else{throw Issue("总步数须小于十亿")}
        return next
    }
    @objc private func updateBatch(){
        clearError()
        let count=batchPicker.selectedTag()
        if count==1 {multiMask.state = .off}
        let shared=multiMask.state == .on
        let locked=untilCycleBoundary>0
        multiMask.isEnabled=count>1 && !locked
        batchPicker.isEnabled = !shared || !locked
        let remaining=locked ? "还剩 \(untilCycleBoundary) 项，本周期结束后可调整":""
        let hint=locked ? remaining:count==1 ? "每步选择多个样本后可开启":""
        metricLabel(maskHint,hint)
        batchPicker.toolTip=batchPicker.isEnabled ? nil:remaining
        multiMask.setAccessibilityHelp(hint.isEmpty ? multiMask.toolTip:hint)
        batchTitle.stringValue=shared ? "每步空位":"每步样本"
        batchPicker.setAccessibilityLabel(shared ? "每步空位数":"每步独立样本数")
        for item in batchPicker.itemArray {
            item.title=item.tag==1 ? "1 个样本":shared ? "\(item.tag) 个空位":"\(item.tag) 个独立样本"
        }
        batchPicker.selectItem(withTag:count)
        batchPicker.needsDisplay=true
        let note:String
        if shared {note="同一段分为 \(count) 区，每区最多遮一处，按实际空位平均 Loss 和梯度"}
        else if count>1 {note="独立取样，每批更新一次，按实际样本数平均 Loss 和梯度"}
        else {note="每个样本更新一次权重"}
        metricLabel(batchInfo,note)
        batchPicker.setAccessibilityHelp(note)
    }
    @objc func updateSchedule(){
        clearError()
        let active=limited.state == .on
        arrange()
        rounds.isEnabled=active;steps.isEnabled=active
        if let plan=try? readSchedule(){
            metricLabel(total,plan.completed>0 && plan.completed<plan.total ? "已完成 \(plan.completed) / \(plan.total) 步":"共 \(plan.total) 步")
        }else{metricLabel(total,active ? "—":"不限步数")}
    }
    @objc func toggle(){
        clearError()
        let active=enable.state == .on
        if active {prepareSamples()}
        presetBadge.isHidden = !active || !presetLoaded
        arrange()
        for text in inputs.values{text.isEditable=active}
    }
    func sample()throws->ValidationSample? {
        guard enable.state == .on else{return nil}
        if let task=studio.sheet.textTask {
            let text=inputs[0]!.string.trimmingCharacters(in:.whitespacesAndNewlines)
            let parts=task == .dual && text.contains(where:{$0.isWhitespace}) ? text.split(whereSeparator:{$0.isWhitespace}).map(String.init) : text.map(String.init)
            guard (2...257).contains(parts.count) else{throw Issue("验证词数需为 2 至 257")}
            return ValidationSample(tokens:try parts.map{ word in
                guard let id=studio.sheet.words.firstIndex(of:word) else{throw Issue("词表中没有「\(word)」")}
                return id
            })
        }
        var tables=[Int:[Float]]()
        for t in roots{
            let tokens=inputs[t.id]!.string.split(whereSeparator:{ $0.isWhitespace || ",，;；".contains($0) })
            guard tokens.count==t.data.count else{throw Issue("\(t.name) 需要 \(t.data.count) 个数")}
            tables[t.id]=try tokens.map{token in
                guard let f=Float(token),f.isFinite else{throw Issue("验证数值无效")}
                return f
            }
        }
        return ValidationSample(tables:tables)
    }
    func applyValues()throws {
            guard let rate=Float(rate.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)) else{throw Issue("学习率无效")}
            let input=goal.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            let value=Float(input)
            guard input.isEmpty || value != nil else{throw Issue("目标 Loss 需为非负数")}
            let count:Int?=batchRow.superview == nil ? nil:batchPicker.selectedTag()
            try studio.configureTraining(rate:rate,goal:value,schedule:readSchedule(),sample:sample(),
                                         batchSize:count,multiMask:count==nil ? nil:multiMask.state == .on)
    }
    func commit(){
        do{
            try applyValues()
            NSApp.stopModal(withCode:.OK)
        }catch{
            metricLabel(errorText,error.localizedDescription)
            errorText.toolTip=error.localizedDescription
        }
    }
}
