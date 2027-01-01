import AppKit
import UniformTypeIdentifiers

// Lives in the existing Root. The canvas owns the graph and image nodes.
// Only explicit session changes (e.g. CLI parameters) replace a draft.
final class SDPreview:NSObject {
    unowned let session:SDSession
    let view:NSView
    private let controls:SDWorkspace
    private var kinds=[String]()

    init(_ session:SDSession) {
        let panel=SDWorkspace(frame:Rect(x:0,y:0,width:304,height:658))
        self.session=session
        controls=panel
        view=WorkspaceFloat.surface(panel)
        super.init()
        panel.close.actionBlock={ [weak self] in self?.session.hide() }
        panel.model.actionBlock={ [weak self] in self?.choose(.model) }
        panel.python.actionBlock={ [weak self] in self?.choose(.python) }
        panel.input.actionBlock={ [weak self] in self?.choose(.input) }
        panel.clear.actionBlock={ [weak self] in self?.session.setInput(nil) }
        panel.run.actionBlock={ [weak self] in self?.submit(demo:false) }
        panel.demo.actionBlock={ [weak self] in self?.submit(demo:true) }
        panel.stop.actionBlock={ [weak self] in self?.session.cancel() }
        panel.previous.actionBlock={ [weak self] in self?.move(-1) }
        panel.next.actionBlock={ [weak self] in self?.move(1) }
        panel.save.actionBlock={ [weak self] in self?.exportPNG() }
        panel.slider.target=self;panel.slider.action=#selector(scrub)
        panel.mode.target=self;panel.mode.action=#selector(switchMode)
        panel.changed={ [weak self] in self?.updateDraft() }
        syncFields()
        refresh()
    }
    private var numbers:[String] {
        let s=session
        return [String(s.steps),String(s.seed),String(s.guidance),String(s.strength)]
    }
    func syncFields(){
        for (entry,value) in zip(controls.numbers,numbers) where entry.input.stringValue != value {
            entry.input.stringValue=value
        }
        controls.prompt.sync(session.prompt)
        controls.negative.sync(session.negative)
        updateDraft()
    }
    private func updateDraft(){
        let v=controls,s=session
        let textChanged=s.kind != "noise" && (v.prompt.value != s.prompt || v.negative.value != s.negative)
        let outdated=zip(v.numbers,numbers).contains{ entry,value in
            if entry.isHidden {return false}
            if s.kind=="noise",entry !== v.steps,entry !== v.seed {return false}
            return entry.value != value
        }
        v.draft.isHidden = !(textChanged || outdated) || s.currentImage==nil || s.kind=="input"
    }
    func refresh(){
        let s=session,v=controls
        let hasInput=s.inputImage != nil
        v.modelName.stringValue=s.modelURL?.lastPathComponent ?? "未选择模型"
        v.modelName.toolTip=s.modelURL?.path ?? "选择本机 SD 1.5 的 Diffusers 目录"
        v.modelName.textColor=s.ready ? white:muted
        v.pythonName.stringValue=s.pythonURL?.lastPathComponent ?? "请选择解释器"
        v.pythonName.toolTip=s.pythonURL?.path ?? "选择已安装扩散依赖的 Python 解释器"
        v.input.title=hasInput ? "更换原图":"添加原图"
        v.input.toolTip=s.inputURL?.path ?? "选择原图用于图生图或像素加噪演示"
        v.input.setAccessibilityLabel(v.input.title)
        v.inputName.stringValue=s.inputURL?.lastPathComponent ?? "可选"
        v.inputName.toolTip=v.input.toolTip
        v.clear.isHidden = !hasInput
        v.strength.isHidden = !hasInput
        for button in [v.model,v.python,v.input,v.clear]{button.isEnabled = !s.busy}
        for entry in v.numbers {entry.input.isEnabled = !s.busy}
        for entry in [v.prompt,v.negative]{entry.text.isEditable = !s.busy}
        v.demo.isEnabled=hasInput && !s.busy
        v.demo.toolTip=hasInput ? "只在像素空间逐步加噪，不运行模型":"先添加原图，无需模型即可演示加噪"
        v.run.isHidden=s.busy;v.stop.isHidden = !s.busy
        v.run.isEnabled=s.ready && !s.busy
        v.run.toolTip=s.ready ? (hasInput ? "使用原图和提示词生成图像":"使用提示词生成图像"):"请先选择并检查本机 SD 1.5 模型"
        v.status.stringValue=s.status;v.status.toolTip=s.status
        v.status.textColor=s.failed ? color(0xff9b9f):muted
        if s.busy {v.progress.startAnimation(nil)}else{v.progress.stopAnimation(nil)}
        v.progress.isHidden = !s.busy

        var options=s.kinds
        if options.contains("final"){options.removeAll{$0=="decoded"}}
        if hasInput && s.step==0 && !options.contains("input"){options.insert("input",at:0)}
        let menu=v.mode
        if options != kinds {
            kinds=options;menu.removeAllItems()
            for name in kinds {menu.addItem(withTitle:SDSession.label(name))}
        }
        let shown=s.kind=="decoded" && options.contains("final") ? "final":s.kind
        if let index=kinds.firstIndex(of:shown){menu.selectItem(at:index)}
        menu.displayTitle=s.currentImage==nil ? "暂无图像":SDSession.label(shown)
        menu.isEnabled=kinds.count>1 && s.currentImage != nil
        let available=max(0,s.latest)
        v.slider.maxValue=Double(max(1,available))
        v.slider.doubleValue=Double(s.step)
        v.slider.isEnabled=available>0
        v.previous.isEnabled=s.step>0
        v.next.isEnabled=s.step<available
        let count=s.total>0 ? "第 \(s.step) / \(s.total) 步":"暂无步骤"
        metricLabel(v.step,count+(s.timestep.map{"    t = \($0)"} ?? ""))
        v.step.toolTip=s.total>0 ? "已记录到第 \(available) 步，t 是调度器的时间步":"运行后可逐步回看"
        v.save.isEnabled=s.currentImage != nil && s.kind != "input" && !s.busy
        v.save.toolTip=s.busy ? "运行结束后可保存所选图像":"将当前查看的图像保存为 PNG"
        updateDraft()
        v.needsLayout=true
    }

    private enum Selection {case model,python,input}
    private func choose(_ selection:Selection) {
        guard let window=view.window,window.attachedSheet==nil,!session.busy else{return}
        let dialog=NSOpenPanel()
        dialog.canChooseDirectories=selection == .model
        dialog.canChooseFiles=selection != .model
        switch selection {
        case .model:
            dialog.message="选择本机 SD 1.5 模型目录（包含 model_index.json）"
            let nearby=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Models")
            dialog.directoryURL=session.modelURL ?? (FileManager.default.fileExists(atPath:nearby.path) ? nearby:nil)
        case .python:
            dialog.message="选择已安装扩散依赖的 Python 解释器"
            dialog.resolvesAliases=false;dialog.showsHiddenFiles=true
            dialog.directoryURL=session.pythonURL?.deletingLastPathComponent()
        case .input:
            dialog.message="选择原图"
            dialog.allowedContentTypes=[.png,.jpeg,.heic,.tiff]
            dialog.directoryURL=session.inputURL?.deletingLastPathComponent()
        }
        dialog.beginSheetModal(for:window){ [weak self] response in
            guard response == .OK,let s=self?.session,!s.busy,let url=dialog.url else{return}
            switch selection {
            case .model:s.load(url)
            case .python:s.configurePython(url)
            case .input:s.setInput(url)
            }
        }
    }
    private func submit(demo:Bool){
        let s=session,v=controls
        guard !s.busy,let window=view.window,window.makeFirstResponder(nil) else{return}
        func invalid(_ entry:SDField,_ text:String) {
            s.report(text)
            entry.scrollToVisible(entry.bounds)
            window.makeFirstResponder(entry.input);entry.input.selectText(nil)
        }
        guard let steps=Int(v.steps.value),(1...50).contains(steps) else{return invalid(v.steps,"步数需为 1 至 50 的整数")}
        guard let seed=Int(v.seed.value),(0...2147483647).contains(seed) else{return invalid(v.seed,"种子需为 0 至 2147483647 的整数")}
        // Pixel-space noise does not depend on either prompt or the model.
        if demo {
            s.steps=steps;s.seed=seed
            v.steps.input.stringValue=String(steps);v.seed.input.stringValue=String(seed)
            s.demo();return
        }
        for entry in [v.prompt,v.negative] {
            let empty=entry===v.prompt && entry.value.isEmpty
            if empty || entry.value.unicodeScalars.count>4096 {
                s.report(empty ? "请输入提示词":"每项提示词最多 4096 字")
                entry.scrollToVisible(entry.bounds);window.makeFirstResponder(entry.text)
                return
            }
        }
        guard let guidance=Double(v.guidance.value),(0...20).contains(guidance) else{return invalid(v.guidance,"引导强度需在 0 至 20 之间")}
        if s.inputImage != nil {
            guard let strength=Double(v.strength.value),(0.01...1.0).contains(strength) else{return invalid(v.strength,"重绘强度需在 0.01 至 1 之间")}
            s.strength=strength
        }
        s.steps=steps;s.seed=seed;s.guidance=guidance
        s.prompt=v.prompt.value;s.negative=v.negative.value
        syncFields()
        s.run()
    }
    private func move(_ delta:Int){
        let target=session.step+delta
        if target>=0,target<=session.latest {session.select(target)}
    }
    @objc private func scrub(){
        let step=Int(controls.slider.doubleValue.rounded())
        controls.slider.doubleValue=Double(step)
        if step != session.step {session.select(step)}
    }
    @objc private func switchMode(){
        let i=controls.mode.indexOfSelectedItem
        if kinds.indices.contains(i){session.select(session.step,kinds[i])}
    }
    private func exportPNG(){
        guard let window=view.window,window.attachedSheet==nil,!session.busy,let image=session.currentImage else{return}
        let step=session.step,kind=session.kind
        let dialog=NSSavePanel()
        dialog.allowedContentTypes=[.png]
        dialog.nameFieldStringValue="MSM-\(SDSession.label(kind))-\(step).png"
        dialog.beginSheetModal(for:window){ [weak self] response in
            guard response == .OK,let s=self?.session,let url=dialog.url else{return}
            guard !s.busy,s.currentImage===image,s.kind==kind,s.step==step else {
                s.report("当前图像已变化，请重新选择后保存");return
            }
            s.save(url)
        }
    }
}

// Keep the active job and its timeline reachable even when a short canvas
// needs to scroll the settings. No image is drawn inside the inspector.
private final class SDWorkspace:Overlay {
    let close=StudioButton(.quiet,"","xmark"){}
    let model=StudioButton(.secondary,"模型","folder"){}
    let python=StudioButton(.quiet,"Python","terminal"){}
    let input=StudioButton(.secondary,"添加原图","photo"){}
    let clear=StudioButton(.quiet,"","xmark.circle"){}
    let run=StudioButton(.primary,"生成图像","play.fill"){}
    let stop=StudioButton(.primary,"停止","stop.fill"){}
    let demo=StudioButton(.secondary,"像素加噪演示","circle.dotted"){}
    let modelName=label("",12,muted),pythonName=label("",12,muted),inputName=label("",12,muted)
    let prompt=SDPrompt("提示词"),negative=SDPrompt("负面提示词 · 可选")
    let steps=SDField("步数","1 至 50"),seed=SDField("种子","0 至 2147483647")
    let guidance=SDField("引导强度","0 至 20"),strength=SDField("重绘强度","0.01 至 1")
    let progress=NSProgressIndicator()
    let status=label("",12,muted),draft=label("参数已改，待运行",11,Chrome.multiple)
    let mode=EditorPicker()
    let step=label("",12,white),slider=NSSlider(value:0,minValue:0,maxValue:1,target:nil,action:nil)
    let previous=StudioButton(.secondary,"","chevron.left"){}
    let next=StudioButton(.secondary,"","chevron.right"){}
    let save=StudioButton(.secondary,"保存 PNG","square.and.arrow.down"){}
    private let heading=label("SD 1.5",14)
    private let scroll=NSScrollView(),form=Form()
    var numbers:[SDField]{[steps,seed,guidance,strength]}
    var changed:(()->Void)?
    private var footer:CGFloat {bounds.height-187}

    override init(frame:Rect){
        super.init(frame:frame)
        heading.font=ui(14,.semibold)
        for field in [modelName,pythonName,inputName] {field.lineBreakMode = .byTruncatingMiddle}
        for (button,name) in [(close,"关闭扩散，返回工程"),(clear,"移除原图"),(previous,"上一步"),(next,"下一步")] {
            button.toolTip=name;button.setAccessibilityLabel(name)
        }
        model.toolTip="选择 SD 1.5 模型目录";python.toolTip="选择 Python 解释器"
        progress.style = .spinning;progress.controlSize = .small
        progress.isIndeterminate=true;progress.isDisplayedWhenStopped=false
        draft.alignment = .right
        step.alignment = .center
        slider.isContinuous=true;slider.trackFillColor=Chrome.focus
        slider.setAccessibilityLabel("回看步骤")
        mode.isBordered=false;mode.focusRingType = .none
        mode.setAccessibilityLabel("预览类型");mode.toolTip="切换画布上当前步的预览类型"
        status.usesSingleLineMode=false;status.maximumNumberOfLines=2;status.lineBreakMode = .byWordWrapping
        status.cell?.truncatesLastVisibleLine=true
        scroll.borderType = .noBorder;scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.automaticallyAdjustsContentInsets=false;scroll.drawsBackground=false
        scroll.documentView=form
        for entry in numbers {entry.changed={ [weak self] in self?.changed?() }}
        for entry in [prompt,negative] {entry.changed={ [weak self] in self?.changed?() }}
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        guard bounds.width>=260,bounds.height>=280 else{return}
        let w=bounds.width,inner=w-32,right=w-16
        put(heading,17,12,70,20)
        put(draft,85,13,w-160,19)
        put(progress,w-64,14,16,16)
        put(close,w-43,4,34,36)
        put(scroll,0,44,w,footer-50)

        let extra=max(0,floor(scroll.contentSize.height)-405)
        let top=84+floor(extra*0.6),bottom=67+extra-floor(extra*0.6)
        let numericY=138+top+bottom
        let height=numericY+116
        if form.frame.size != NSSize(width:w,height:height){form.setFrameSize(NSSize(width:w,height:height))}
        form.put(python,16,0,102,40)
        form.put(pythonName,128,11,right-128,19)
        form.put(model,16,40,102,40)
        form.put(modelName,128,51,right-128,19)
        form.put(input,16,80,102,40)
        form.put(inputName,128,91,right-128-(clear.isHidden ? 0:34),19)
        form.put(clear,right-30,84,30,32)
        form.put(prompt,16,122,inner,top)
        form.put(negative,16,130+top,inner,bottom)
        let half=floor((inner-10)/2)
        form.put(steps,16,numericY,half,52)
        form.put(seed,26+half,numericY,inner-half-10,52)
        form.put(guidance,16,numericY+59,strength.isHidden ? inner:half,52)
        form.put(strength,26+half,numericY+59,inner-half-10,52)

        put(demo,16,footer,inner-128,40)
        put(run,right-118,footer,118,40)
        put(stop,right-118,footer,118,40)
        let h=min(32,ceil(status.cell?.cellSize(forBounds:Rect(x:0,y:0,width:inner,height:32)).height ?? 18))
        put(status,16,footer+59-floor(h/2),inner,h)
        put(step,16,footer+78,inner,20)
        put(previous,16,footer+98,38,40)
        put(slider,64,footer+107,w-128,22)
        put(next,right-38,footer+98,38,40)
        put(mode,16,footer+144,inner-122,31)
        put(save,right-112,footer+139.5,112,40)
    }
    override func draw(_ dirty:Rect){
        WorkspaceFloat.paintSurface(bounds)
        for y in [43.0,footer-5.0] {
            line(Pt(x:16,y:y),Pt(x:bounds.width-16,y:y),white.withAlphaComponent(0.1))
        }
    }
}

private final class SDPrompt:Overlay,NSTextViewDelegate {
    let text:NSTextView
    private let scroll:NSScrollView,caption:NSTextField
    var changed:(()->Void)?
    var value:String{text.string.trimmingCharacters(in:.whitespacesAndNewlines)}
    init(_ title:String) {
        let pair=editor("")
        scroll=pair.0;text=pair.1;caption=label(title,12,muted)
        super.init(frame:.zero)
        scroll.borderType = .noBorder;scroll.scrollerStyle = .overlay
        scroll.drawsBackground=false;scroll.autohidesScrollers=true
        scroll.automaticallyAdjustsContentInsets=false
        text.font=ui(13);text.drawsBackground=false;text.insertionPointColor=Chrome.link
        text.allowsUndo=true;text.delegate=self;text.isAutomaticTextReplacementEnabled=false
        text.isHorizontallyResizable=false;text.textContainer?.widthTracksTextView=true
        text.textContainerInset=NSSize(width:4,height:4)
        text.setAccessibilityLabel(title)
    }
    required init?(coder:NSCoder){fatalError()}
    private var box:Rect {Rect(x:1,y:20,width:bounds.width-2,height:bounds.height-21)}
    override func layout(){
        super.layout()
        put(caption,2,0,bounds.width-4,17)
        put(scroll,3,22,bounds.width-6,bounds.height-25)
        let visible=scroll.contentSize
        if text.minSize.height != visible.height || text.frame.width != visible.width {
            text.minSize=NSSize(width:0,height:visible.height)
            text.setFrameSize(visible)
            text.sizeToFit()
        }
    }
    func sync(_ value:String){
        guard value != text.string else{return}
        text.string=value;text.scrollRangeToVisible(NSRange(location:0,length:0))
    }
    func textDidBeginEditing(_ n:Notification){needsDisplay=true}
    func textDidEndEditing(_ n:Notification){needsDisplay=true}
    func textDidChange(_ n:Notification){changed?()}
    override func draw(_ dirty:Rect){
        let active=window?.firstResponder===text && text.isEditable
        roundBox(box,8,color(0x19191b),active ? Chrome.focus:white.withAlphaComponent(0.11),active ? 1.4:0.8)
    }
}

private final class SDField:Overlay,NSTextFieldDelegate {
    let input=field("")
    private let caption:NSTextField
    var changed:(()->Void)?
    var value:String{(input.currentEditor()?.string ?? input.stringValue).trimmingCharacters(in:.whitespacesAndNewlines)}
    private var box:Rect{Rect(x:1,y:20,width:bounds.width-2,height:31)}
    init(_ title:String,_ hint:String){
        caption=label(title,12,muted)
        super.init(frame:.zero)
        input.font=mono(13)
        input.setAccessibilityLabel(title);input.placeholderString=hint;input.toolTip=hint
        input.focusRingType = .none;input.isBordered=false;input.isBezeled=false
        input.drawsBackground=false;input.usesSingleLineMode=true;input.cell?.isScrollable=true
        input.delegate=self
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        put(caption,2,0,bounds.width-4,17)
        put(input,10,box.midY-9.5,bounds.width-20,19)
    }
    override func draw(_ dirty:Rect){
        let focus=input.currentEditor() != nil
        roundBox(box,8,color(0x19191b),focus ? Chrome.focus:white.withAlphaComponent(0.11),focus ? 1.4:0.8)
    }
    override func hitTest(_ point:Pt)->NSView?{
        if !isHidden,input.isEnabled,box.contains(convert(point,from:superview)){return input}
        return super.hitTest(point)
    }
    func controlTextDidBeginEditing(_ note:Notification){
        if let editor=input.currentEditor() as? NSTextView {
            editor.insertionPointColor=Chrome.link
            editor.selectedTextAttributes=[.backgroundColor:Chrome.pausedAction,.foregroundColor:white]
        }
        needsDisplay=true
    }
    func controlTextDidChange(_ note:Notification){changed?()}
    func controlTextDidEndEditing(_ note:Notification){needsDisplay=true;changed?()}
}

