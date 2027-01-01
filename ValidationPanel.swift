import AppKit

func probabilityLabel(_ p:Float)->String{
    let pct=Double(p)*100
    return String(format:pct>0 && pct<0.0001 ? "%.2g%%":pct<1 && pct>0 ? "%.4f%%":"%.2f%%",pct)
}

// Only visible rows are painted, even with a 4,096-word vocabulary.
final class ProbabilityRows:Overlay {
    private let row:CGFloat=28
    weak var modelGraph:ModelGraph?
    override func mouseDown(with event:NSEvent){
        guard let graph=modelGraph,graph.outputMode == .gradient || graph.outputMode == .recovery,let a=graph.outputAnalysis else{
            super.mouseDown(with:event);return
        }
        let index=Int(floor(convert(event.locationInWindow,from:nil).y/row))
        guard predictions.indices.contains(index),a.top.indices.contains(index),
              a.top[index].id==predictions[index].id,(predictions[index].probability ?? 0)>0 else{return}
        graph.selectOutput(Cell(a.probabilityID,index))

    }
    private(set) var report:TokenReadout?
    private(set) var predictions=[ModelToken]()
    private(set) var entries=[Int]()
    // The decoder already applied softmax to the complete vocabulary. Never
    // renormalize the visible candidates, even when their sum is far below 1.
    func display(top:[ModelToken]){
        let reset=entries.isEmpty || top.isEmpty
        report=nil;predictions=Array(top.prefix(8));entries=Array(predictions.indices)
        resize()
        if reset {scroll(.zero)}
        needsDisplay=true
    }
    func display(_ result:TokenReadout?,query:String,reset:Bool){
        predictions=[];report=result
        if let result {
            entries=result.ranks.indices.filter{query.isEmpty || result.words[result.ranks[$0]].localizedCaseInsensitiveContains(query)}
        }else{entries=[]}
        resize()
        if reset{scroll(.zero)}
        needsDisplay=true
    }
    func resize(){
        if let clip=superview {
            let size=NSSize(width:clip.bounds.width,height:max(clip.bounds.height,CGFloat(entries.count)*row))
            if frame.size != size {setFrameSize(size)}
        }
    }
    func revealTarget(){
        guard let n=report?.targetRank,let index=entries.firstIndex(of:n-1) else{return}
        scrollToVisible(Rect(x:0,y:CGFloat(index)*row,width:bounds.width,height:row))
    }
    override func draw(_ dirtyRect:Rect){
        guard report != nil || !predictions.isEmpty else{return}
        if entries.isEmpty {
            txt("无匹配词",bounds,ui(12),muted,.center)
            return
        }
        let peak:Float
        if let r=report,let first=r.ranks.first {peak=max(Float.leastNonzeroMagnitude,r.probability(first))}
        else {peak=1}
        let lo=max(0,Int(dirtyRect.minY/row)),hi=min(entries.count,Int(ceil(dirtyRect.maxY/row)))
        guard lo<hi else{return}
        let w=bounds.width
        for index in lo..<hi {
            let y=CGFloat(index)*row,position=entries[index]
            let p:Float,target:Bool,word:String
            if let r=report {
                let id=r.ranks[position]
                p=r.probability(id);target=id==r.target;word=r.word(id)
            }else{
                let token=predictions[position]
                guard let value=token.probability,(0...1).contains(value) else{continue}
                p=Float(value)
                target=(modelGraph?.outputMode == .gradient || modelGraph?.outputMode == .recovery) && modelGraph?.outputAnalysis?.targetID==token.id
                word=token.display.isEmpty ? "#\(token.id)":token.display
            }
            let tint=target ? Chrome.recovery:Chrome.focus
            func cell(_ x:CGFloat,_ width:CGFloat)->Rect{Rect(x:x,y:y,width:width,height:row)}
            if target{roundBox(cell(0,w).insetBy(dx:0,dy:1),7,tint.withAlphaComponent(0.12))}
            metricText(String(position+1),cell(0,43),mono(11),target ? tint:muted,.right)
            txt(word,cell(47,54),ui(13,.medium),target ? tint:white)
            let track=Rect(x:105,y:y+11,width:max(5,w-193),height:6)
            roundBox(track,3,C.white.withAlphaComponent(0.08))
            var fill=track;fill.size.width *= CGFloat(p/peak)
            if fill.width>0{roundBox(fill,min(3,fill.width/2),tint)}
            metricText(probabilityLabel(p),cell(w-85,74),mono(11,true),target ? tint:white,.right)
        }
    }
}

// A compact, scrollable sequence of position buttons. Repeated words have different keys.
final class TokenButtons:Overlay {
    var pick:((Int)->Void)?
    private var labels=[String](),ranges=[Rect]()
    private var column=0
    func display(_ r:TokenReadout){
        let names=r.context.map(r.word)
        if names != labels || column != r.column {
            labels=names;column=r.column;resize();needsDisplay=true
        }
    }
    func resize(){
        guard let clip=superview,!labels.isEmpty else{return}
        let width=clip.bounds.width
        let sizes=labels.map{max(36,min(116,ceil(($0 as NSString).size(withAttributes:[.font:ui(13,.medium)]).width)+18))}
        let slack=max(0,(width-sizes.reduce(0,+)-CGFloat(sizes.count-1)*4)/CGFloat(sizes.count))
        var x=CGFloat(0)
        ranges=sizes.map{w in
            defer{x+=w+slack+4}
            return Rect(x:x,y:1,width:w+slack,height:27)
        }
        setFrameSize(NSSize(width:max(width,x-4),height:29))
        scrollToVisible(ranges[column])
    }
    override func draw(_ dirty:Rect){
        for (i,box) in ranges.enumerated() where box.intersects(dirty) {
            roundBox(box,7,i==column ? Chrome.action:C.white.withAlphaComponent(0.08))
            txt(labels[i],box.insetBy(dx:4,dy:0),ui(13,.medium),i==column ? .white:white,.center)
        }
    }
    override func mouseDown(with event:NSEvent){
        let p=convert(event.locationInWindow,from:nil)
        if let i=ranges.firstIndex(where:{$0.contains(p)}) {pick?(i)}
    }
    override func scrollWheel(with event:NSEvent){
        if abs(event.scrollingDeltaY)>abs(event.scrollingDeltaX),let clip=superview {
            let dx=event.scrollingDeltaY*(event.hasPreciseScrollingDeltas ? 1:25)
            scroll(Pt(x:min(max(0,bounds.width-clip.bounds.width),max(0,clip.bounds.minX-dx)),y:0))
        }else{super.scrollWheel(with:event)}
    }
}

// Use the native text system for wrapping, selection, marked text and scrolling.
final class PromptEditor:NSTextView {
    let placeholderString="输入推理文本"
    var submit:(()->Void)?
    var stringValue:String {get{string} set{string=newValue}}
    var isEnabled:Bool {get{isEditable} set{isEditable=newValue}}
    var lineHeight:CGFloat{ceil(layoutManager?.defaultLineHeight(for:font ?? ui(14)) ?? 18)}
    private let backing=NSTextStorage()
    init(){
        let manager=NSLayoutManager()
        let container=NSTextContainer(containerSize:NSSize(width:280,height:CGFloat.greatestFiniteMagnitude))
        backing.addLayoutManager(manager);manager.addTextContainer(container)
        super.init(frame:Rect(x:0,y:0,width:300,height:32),textContainer:container)
        drawsBackground=false;isRichText=false;allowsUndo=true
        font=ui(14);textColor=white;insertionPointColor=Chrome.link
        isAutomaticQuoteSubstitutionEnabled=false;isAutomaticDashSubstitutionEnabled=false
        isAutomaticSpellingCorrectionEnabled=false;isAutomaticTextReplacementEnabled=false
        isHorizontallyResizable=false;isVerticallyResizable=true;autoresizingMask=[.width]
        minSize=NSSize(width:0,height:lineHeight);maxSize=NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        textContainer?.lineFragmentPadding=0
        textContainer?.widthTracksTextView=true
        textContainerInset=NSSize(width:10,height:0)
        setAccessibilityLabel("推理输入")
        toolTip="回车推理一步，Shift 加回车换行"
    }
    required init?(coder:NSCoder){fatalError()}
    var preferredHeight:CGFloat {
        guard !string.isEmpty,let manager=layoutManager,let container=textContainer else{return 36}
        let line=lineHeight
        manager.ensureLayout(forBoundingRect:Rect(x:0,y:0,width:container.containerSize.width,height:line*5),in:container)
        let content=max(manager.usedRect(for:container).maxY,manager.extraLineFragmentRect.maxY)
        return 36+min(line*4,max(0,ceil(content)-line))
    }
    override func insertNewline(_ sender:Any?){
        guard !hasMarkedText() else{super.insertNewline(sender);return}
        if let event=NSApp.currentEvent,event.type == .keyDown && event.modifierFlags.contains(.shift) {super.insertNewline(sender)}
        else if isEditable {submit?()}
    }
    override func insertNewlineIgnoringFieldEditor(_ sender:Any?){super.insertNewline(sender)}
    override func becomeFirstResponder()->Bool {
        let ok=super.becomeFirstResponder();enclosingScrollView?.superview?.needsDisplay=true;return ok
    }
    override func resignFirstResponder()->Bool {
        let ok=super.resignFirstResponder();enclosingScrollView?.superview?.needsDisplay=true;return ok
    }
    override func draw(_ dirtyRect:Rect){
        super.draw(dirtyRect)
        if string.isEmpty{txt(placeholderString,Rect(x:10,y:0,width:bounds.width-20,height:lineHeight),ui(14),muted)}
    }
}

final class ValidationPanel:WorkspaceFloat,NSTextFieldDelegate {
    unowned let root:Root
    private(set) weak var model:ModelHeader?
    private var s:Studio{root.studio}
    private(set) weak var host:NSView?
    private var drag:Pt?,offset:CGFloat=0
    private let body=Ink()
    private let motion=FoldMotion()
    private(set) var collapsed=false
    var expansion:CGFloat{motion.progress}
    private var expandedHeight:CGFloat=548
    private lazy var stop=icon("停止推理","stop.fill"){[weak self] in
        guard let self,let viewer=self.s.assistant.viewer,viewer.view === self.model,
              viewer.job != nil,viewer.view.folder != nil else{return}
        viewer.cancel()
    }
    func setCollapsed(_ value:Bool,animated:Bool=true){
        if value,let window,let responder=window.firstResponder as? NSView {
            let field=(responder as? NSTextView)?.delegate as? NSView
            if responder.isDescendant(of:body) || field?.isDescendant(of:body)==true {
                guard window.makeFirstResponder(root.canvas) else{return}
            }
        }
        collapsed=value
        body.passThrough=value
        updateHeader(collapsed:value,left:left)
        motion.setExpanded(!value,in:self,animated:animated){[weak self] in
            guard let self else{return}
            self.body.isHidden=self.expansion==0
            self.body.alphaValue=self.expansion
            self.place()
            self.needsDisplay=true
        }
    }
    private(set) var left:Bool
    private var project="",revision = -1,epoch=0
    private var active=false,finished:Int?,delayed:DispatchWorkItem?
    private var stamp:TimeInterval=0
    private var graph:Sheet.TextGraph?
    private var binding:ValidationBinding?
    let widget=ValidationWidget(frame:.zero)
    private(set) var editor:ValidationEditor?
    private lazy var settings=icon("验证设置","slider.horizontal.3"){[weak self] in self?.editBindings()}
    func editBindings(){
        guard model==nil else{return}
        if let editor {
            editor.removeFromSuperview();self.editor=nil
            settings.contentTintColor=muted;updateControls();place();sync()
            return
        }
        let e=ValidationEditor(s.sheet,s.plan)
        editor=e;body.addSubview(e);settings.contentTintColor=Chrome.link
        e.cancel={[weak self] in self?.editBindings()}
        e.commit={[weak self,weak e] spec in
            guard let self,let e else{return}
            guard let spec else {
                self.editBindings();self.s.configureValidation(nil);return
            }
            let component=self.s.validationComponent
            let project=self.s.liveProject,revision=self.s.liveRevision
            e.setPending(true)
            DispatchQueue.global(qos:.userInitiated).async { [weak self,weak e] in
                let checked=Result<ValidationBinding,Error>{
                    let b=try spec.bind(component.sheet,component.plan)
                    _=try component.evaluate(b,mode:spec.mode)
                    return b
                }
                DispatchQueue.main.async{[weak self,weak e] in
                    guard let self,let e,self.editor===e else{return}
                    e.setPending(false)
                    guard project==self.s.liveProject,revision==self.s.liveRevision,!self.s.editPending else{
                        e.presentError("工程已变化，请重新选择");return
                    }
                    do {
                        let b=try checked.get()
                        self.editBindings();self.s.configureValidation(b)
                    }catch{e.presentError(error.localizedDescription)}
                }
            }
        }
        updateControls();place()
    }
    private static func numbers(_ text:String)throws->[Float]?{
        let items=text.split{$0.isWhitespace || ",，、;；".contains($0)}
        guard !items.isEmpty else{return nil}
        return try items.map{guard let v=Float($0),v.isFinite else{throw Issue("请输入有效数值")};return v}
    }
    private(set) var mode=ValidationMode.training
    private(set) var result:TokenReadout?
    private(set) var errorText=""
    private var column:Int?
    private var visible:Bool {host != nil && (s.testing || (!s.workspaceInBackground && s.window.occlusionState.contains(.visible)))}
    var readsSample:Bool{mode == .sample && graph != nil && visible}
    private lazy var sources=NSSegmentedControl(labels:["验证样本","训练样本","自定义"],trackingMode:.selectOne,target:self,action:#selector(switched))
    private let tokens=TokenButtons(frame:.zero),ribbon=NSScrollView()
    let rows=ProbabilityRows(frame:.zero),list=NSScrollView()
    let prompt=field("")
    private lazy var inputBox=Ink(frame:.zero)
    private lazy var inputScroll=NSScrollView(frame:Rect(x:2,y:2,width:300,height:32))
    let answer=field(""),search=NSSearchField()
    private lazy var outputScroll=NSScrollView()
    private(set) lazy var generated=NSTextView()
    private lazy var status=label("",12,muted)
    private lazy var copyOutput=icon("复制生成全文","doc.on.doc"){[weak self] in
        guard let text=self?.model?.output,!text.isEmpty else{return}
        let pasteboard=NSPasteboard.general
        pasteboard.clearContents();pasteboard.setString(text,forType:.string)
    }
    private var scrollToLatest=false
    private let chart=LossChart(full:false)
    private var lastQuery=""
    private var custom:Bool {mode == .custom}
    private var base:CGFloat{custom ? 122:86}
    init(_ root:Root,left:Bool,model:ModelHeader?=nil){
        self.root=root;self.left=left;self.model=model
        super.init(title:"实时验证",expandedHeight:548)
        body.clipsToBounds=true
        addSubview(body)
        foldButton.actionBlock={ [weak self] in
            guard let self else{return}
            self.setCollapsed(!self.collapsed)
        }
        dockL.actionBlock={ [weak self] in self?.dock(true) }
        dockR.actionBlock={ [weak self] in self?.dock(false) }
        closeButton.actionBlock={ [weak self] in self?.root.toggleValidation() }
        body.addSubview(list)
        for sc in [list,model==nil ? ribbon:outputScroll] {
            sc.drawsBackground=false;sc.borderType = .noBorder;sc.scrollerStyle = .overlay
            sc.autohidesScrollers=true;sc.automaticallyAdjustsContentInsets=false
        }
        list.hasVerticalScroller=true;list.documentView=rows;rows.modelGraph=model?.graph
        if let model {
            for v in [model.go as NSView,model.continuous,status,copyOutput,outputScroll,inputBox]{body.addSubview(v)}
            stop.contentTintColor=Chrome.link
            addSubview(stop)
            inputScroll.drawsBackground=false;inputScroll.borderType = .noBorder
            inputScroll.scrollerStyle = .overlay;inputScroll.hasVerticalScroller=true
            inputScroll.autohidesScrollers=true;inputScroll.automaticallyAdjustsContentInsets=false
            inputScroll.documentView=model.prompt;inputBox.addSubview(inputScroll)
            inputBox.render={ [weak model] box in
                let focus=model?.prompt.window?.firstResponder === model?.prompt && model?.prompt.isEditable==true
                roundBox(box.insetBy(dx:0.8,dy:0.8),10,Chrome.background,focus ? Chrome.focus:Chrome.keyline,focus ? 1.4:0.7)
            }
            generated.isEditable=false;generated.isSelectable=true;generated.drawsBackground=false
            generated.isRichText=false;generated.font=ui(14);generated.textColor=white
            generated.isHorizontallyResizable=false;generated.isVerticallyResizable=true
            generated.textContainer?.widthTracksTextView=true;generated.autoresizingMask = [.width]
            generated.textContainerInset=NSSize(width:5,height:6)
            generated.setAccessibilityLabel("生成文本")
            outputScroll.hasVerticalScroller=true;outputScroll.documentView=generated
            model.validation=self
            sync()
            return
        }
        addSubview(settings)
        for v in [widget as NSView,sources,ribbon,answer,search,chart]{body.addSubview(v)}
        sources.segmentStyle = .rounded;sources.segmentDistribution = .fillEqually
        sources.font=ui(12,.medium);sources.selectedSegmentBezelColor=Chrome.action
        ribbon.hasHorizontalScroller=true;ribbon.documentView=tokens
        tokens.pick={[weak self] i in self?.select(i)}
        for (f,name) in [(prompt,"前文"),(answer,"目标（可选）"),(search as NSTextField,"查词")] {
            f.delegate=self;f.placeholderString=name;f.setAccessibilityLabel(name);f.font=ui(12)
            f.maximumNumberOfLines=1;f.cell?.usesSingleLineMode=true
        }
        search.controlSize = .small
        search.sendsSearchStringImmediately=true
        search.target=self;search.action=#selector(filtered)
        prompt.target=self;prompt.action=#selector(submitted)
        answer.target=self;answer.action=#selector(submitted)
    }
    required init?(coder:NSCoder){fatalError()}
    func install(){
        let pane=glassHost()
        host=pane;root.addSubview(pane)
        dock(left)
    }
    func detach(){
        delayed?.cancel();epoch+=1
        motion.setExpanded(!collapsed,in:self,animated:false){}
        host?.removeFromSuperview();host=nil
    }
    func dock(_ toLeft:Bool){
        left=toLeft;drag=nil
        updateHeader(collapsed:collapsed,left:left)
        place()
    }
    private var inputHeight:CGFloat=36
    func place(){
        guard let host,drag==nil else{return}
        let w=root.bounds.width,h=root.bounds.height,y=root.top+Self.topGap
        let edge=Self.edge,panelWidth=Self.panelWidth
        let legendReserve=Self.barHeight+2*Self.topGap
        let bottomReserve:CGFloat=model==nil ? legendReserve+34:(root.modePane.isHidden ? Self.edge:legendReserve)
        let limit=(!left && !root.mapPane.isHidden) ? root.mapPane.frame.minY-Self.topGap:h-bottomReserve
        let ideal:CGFloat
        if let model {
            let available=max(274,limit-y)
            let extra:CGFloat=(status.isHidden ? 0:36)+(list.isHidden ? 0:60)+(outputScroll.isHidden ? 0:32)
            inputHeight=min(model.prompt.preferredHeight,max(36,available-94-extra))
            let results:CGFloat=list.isHidden ? 16:48+CGFloat(rows.entries.count)*28
            ideal=inputBox.isHidden ? 88:94+inputHeight+(status.isHidden ? 0:36)+(outputScroll.isHidden ? 0:106)+results
        }else if editor != nil {ideal=380}
        else if let b=binding {
            let n=s.plan.shapes[b.spec.output]?.r ?? 0
            let content=b.spec.view == .heatmap ? 292:max(75,CGFloat(min(n,10))*31)
            ideal=base+78+content+ValidationWidget.headerHeight(b.spec,mode:mode)
        }else{
            let rowsHeight=CGFloat(min(12,s.sheet.words.count))*28
            ideal=graph==nil ? 206:base+156+max(84,rowsHeight)
        }
        expandedHeight=min(ideal,max(model==nil ? 306:274,limit-y))
        let height=headerHeight+(expandedHeight-headerHeight)*expansion
        if let model {
            stop.isHidden = !(model.isWorking && model.folder != nil && (collapsed || motion.animating))
        }else{
            settings.alphaValue=expansion
            settings.isHidden=expansion==0
        }
        let top=min(y+offset,max(y,limit-height))
        let box=Rect(x:left ? edge:w-panelWidth-edge,y:top,width:panelWidth,height:height)
        if box != host.frame {
            host.frame=box
            if model==nil {s.pendingInspector?.alignToProject()}
            if root.canvas.canCreateFirstTable {root.canvas.syncFirstTableButton()}
        }
        needsLayout=true
    }
    override func layout(){
        super.layout()
        let w=bounds.width
        let y=controlY
        if model==nil {put(settings,w-135,y,30,30)}
        else {put(stop,w-135,y,30,30)}
        // Keep all scroll views at full size. The glass clips the panel without
        // reflowing text, moving the insertion point or compressing its chart.
        guard !body.isHidden else{return}
        let content=Rect(x:0,y:headerHeight,width:w,height:expandedHeight-headerHeight)
        if body.frame != content {body.frame=content;body.bounds=content}
        if let model {
            if inputBox.isHidden{body.put(status,16,50,w-32,20);return}
            let margin:CGFloat=16,gap:CGFloat=12,width=w-2*margin
            body.put(inputBox,margin,48,width,inputHeight)
            let editor=model.prompt
            inputScroll.frame=inputBox.bounds.insetBy(dx:2,dy:(36-editor.lineHeight)/2)
            if editor.minSize.height != inputScroll.frame.height {
                editor.minSize=NSSize(width:0,height:inputScroll.frame.height)
                editor.sizeToFit()
                if editor.string.isEmpty {editor.scroll(.zero)}
                else if editor.window?.firstResponder === editor {editor.scrollRangeToVisible(editor.selectedRange())}
            }
            let buttonY=inputBox.frame.maxY+gap,buttonW=(width-gap)/2
            body.put(model.go,margin,buttonY,buttonW,34)
            body.put(model.continuous,margin+buttonW+gap,buttonY,buttonW,34)
            let bottom=buttonY+34
            body.put(status,margin,bottom+10,width-(copyOutput.isHidden ? 0:32),18)
            body.put(copyOutput,w-39,bottom+4,30,30)
            let textY=bottom+(status.isHidden ? 0:36)
            let textHeight=min(106,max(32,expandedHeight-textY-48-CGFloat(rows.entries.count)*28))
            body.put(outputScroll,margin,textY,width,textHeight)
            let listY=textY+(outputScroll.isHidden ? 0:textHeight)+36
            body.put(list,margin,listY,width,max(1,expandedHeight-listY-12))
            list.layoutSubtreeIfNeeded();rows.resize()
            if !outputScroll.isHidden {
                outputScroll.layoutSubtreeIfNeeded()
                if scrollToLatest && !motion.animating {
                    generated.scrollToEndOfDocument(nil)
                    scrollToLatest=false
                }
            }
            return
        }
        if let editor{body.put(editor,0,headerHeight,w,expandedHeight-headerHeight)}
        body.put(widget,12,base,w-24,max(1,expandedHeight-base-12))
        body.put(sources,12,44,w-24,32)
        body.put(prompt,14,81,w-130,26);body.put(answer,w-110,81,96,26)
        body.put(ribbon,15,base,w-30,30)
        body.put(search,w-119,base+111,104,24)
        body.put(list,12,base+143,w-24,max(12,expandedHeight-base-156))
        body.put(chart,15,109,w-30,79)
        list.layoutSubtreeIfNeeded();ribbon.layoutSubtreeIfNeeded()
        rows.resize();tokens.resize()
    }
    @objc private func switched(){choose(ValidationMode(rawValue:sources.selectedSegment) ?? .training)}
    func choose(_ next:ValidationMode){
        guard mode != next else{return}
        mode=next
        if custom && prompt.stringValue.isEmpty,let b=binding {
            if let values=b.spec.sampleValues ?? s.sheet.at(b.spec.input)?.data,values.count<=256 {
                prompt.stringValue=values.map{String($0)}.joined(separator:" ")
            }
        }else if custom && prompt.stringValue.isEmpty {
            let source=TokenSource(s.sheet)
            prompt.stringValue=source.text
            answer.stringValue=source.targets.last.map{source.words[$0]} ?? ""
        }
        root.window?.makeFirstResponder(root.canvas)
        reset();place();sync()
    }
    func useProbe(_ data:[Float]){
        sync()
        mode = .custom
        prompt.stringValue=data.map{String($0)}.joined(separator:" ")
        answer.stringValue=""
        reset();place();sync()
    }
    @objc private func submitted(){reset();sync()}
    func controlTextDidChange(_ obj:Notification){
        if obj.object as? NSTextField === search {filtered();return}
        guard custom else{return}
        reset(clearFilter:false)
        schedule(0.24)
    }
    @objc func filtered(){
        guard lastQuery != search.stringValue else{return}
        lastQuery=search.stringValue
        rows.display(result,query:lastQuery,reset:true)
    }
    func select(_ i:Int){
        guard let result,result.context.indices.contains(i) else{return}
        column=i
        show(result.selecting(i),reset:true)
    }
    private func reset(clearFilter:Bool=true){
        epoch+=1;finished=nil;column=nil;result=nil;errorText=""
        delayed?.cancel();delayed=nil
        if clearFilter {search.stringValue="";lastQuery=""}
        widget.display(nil)
        rows.display(nil,query:"",reset:true)
        updateControls()
    }
    private func updateControls(){
        let numeric=graph==nil && binding==nil
        chart.isHidden = !numeric || editor != nil
        widget.isHidden=widget.report==nil || editor != nil
        sources.isHidden=numeric || editor != nil
        sources.selectedSegment=mode.rawValue
        let available=binding?.spec.sampleValues != nil || s.sheet.lossState?.sample != nil
        sources.setEnabled(binding != nil ? available:s.sheet.lossState?.sample?.tokens != nil,forSegment:0)
        prompt.placeholderString=binding==nil ? "前文":(binding?.spec.arithmetic==nil ? "输入数值":"左数  右数  运算编号")
        prompt.toolTip=binding?.spec.arithmetic==nil ? nil:"依次填写左数、右数和运算编号，用空格分隔"
        prompt.setAccessibilityLabel(prompt.placeholderString)
        prompt.isHidden=sources.isHidden || !custom;answer.isHidden=prompt.isHidden
        for v in [ribbon as NSView,list,search]{v.isHidden=editor != nil || result==nil}
        needsDisplay=true;needsLayout=true
    }
    func sync(){
        if let model {
            let loading=model.folder==nil && model.progress.isEmpty
            inputBox.isHidden=loading;model.go.isHidden=loading;model.continuous.isHidden=loading
            let text=model.output ?? ""
            let showing=model.output != nil
            if generated.string != text {
                let selected=generated.selectedRange()
                // The viewport of the full scroll view stays valid while the
                // shrinking glass clips the document or hides it completely.
                let nearEnd=outputScroll.documentVisibleRect.maxY>=generated.bounds.maxY-4
                scrollToLatest=generated.string.isEmpty || ((scrollToLatest || nearEnd) && selected.length==0)
                generated.string=text;generated.toolTip=showing ? text:nil
                if selected.length>0 && NSMaxRange(selected)<=text.utf16.count {generated.setSelectedRange(selected)}
            }
            copyOutput.isHidden=text.isEmpty
            outputScroll.isHidden = !showing
            let analysis=model.graph.measurements
            let computing=model.graph.outputMode == .gradient ? "正在计算全图梯度…":"正在反推…"
            let failure=model.failure ?? analysis.failure
            let pending=analysis.computing && !model.streaming
            let partial=analysis.report?.index.unsupported.isEmpty==false && model.graph.outputMode == .gradient
            let progress=pending ? computing:partial ? "部分运算缺少梯度记录":model.progress
            let waiting=model.awaitingFirstFrame && model.run != nil
            let updating=analysis.updatingGradient
            let message=waiting ? (updating ? "正在更新梯度，显示上次结果":"正在推理，显示上次结果"):
                loading && model.progress.isEmpty ? "请选择模型文件":
                updating && !partial ? (model.output==nil ? "正在计算全图梯度…":progress+"   ·   更新梯度"):progress
            metricLabel(status,failure ?? message,numeric:failure==nil && !waiting && !pending && !partial && model.output != nil)
            status.textColor=failure==nil ? muted:Chrome.multiple
            status.toolTip=status.stringValue
            status.isHidden=status.stringValue.isEmpty
            rows.display(top:model.run?.top ?? [])
            list.isHidden=rows.entries.isEmpty
            place();needsDisplay=true
            return
        }
        // A window can be behind another window when its panel is first opened.
        // Resolve which controls it owns before the first draw, even if evaluation
        // is deferred until the window is visible.
        guard visible || project.isEmpty else{return}
        if project != s.liveProject || revision != s.liveRevision {
            let changed=project != s.liveProject || binding != s.sheet.validationBinding
            if let editor {editor.removeFromSuperview();self.editor=nil;settings.contentTintColor=muted}
            binding=s.sheet.validationBinding
            project=s.liveProject;revision=s.liveRevision
            graph=binding==nil ? s.sheet.textGraph:nil
            if changed {
                prompt.stringValue="";answer.stringValue=""
                mode=binding?.spec.mode ?? (s.sheet.lossState?.sample?.tokens==nil ? .training:.sample)
            }
            if binding==nil && (graph==nil || (mode == .sample && s.sheet.lossState?.sample?.tokens==nil)){mode = .training}
            reset();place()
        }
        guard visible,editor==nil else{return}
        let g=graph,configuration=binding
        guard g != nil || configuration != nil else{
            chart.display(s.sheet.lossState?.points ?? [],goal:s.sheet.lossState?.goal,through:s.sheet.step)
            needsDisplay=true;return
        }
        guard !active,delayed==nil,finished != s.sheet.step else{return}
        let delay=stamp+0.16-ProcessInfo.processInfo.systemUptime
        if s.running && delay>0 {schedule(delay);return}
        let component=s.validationComponent,source=s.sheet,frame=s.frame,engine=s.engine,current=epoch
        let input=prompt.stringValue,label=answer.stringValue,kind=mode,k=column
        active=true;stamp=ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let answer=Result<(TokenReadout?,ValidationReport?),Error>{
                if let configuration {
                    let values=kind == .custom ? try Self.numbers(input):nil
                    let targets=kind == .custom ? try Self.numbers(label):nil
                    return (nil,try component.evaluate(configuration,mode:kind,values:values,targets:targets))
                }
                guard let g else{throw Issue("验证配置已变化")}
                return (try TokenReadout.build(source,graph:g,frame:frame,engine:engine,mode:kind,prompt:input,answer:label,column:k),nil)
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,self.host != nil else{return}
                self.active=false
                if self.epoch==current {
                    self.finished=source.step
                    switch answer {
                    case .success(let pair):
                        if let r=pair.0{
                            let v=self.column.flatMap{$0 != r.column ? r.selecting($0):nil} ?? r
                            self.show(v,reset:self.result==nil)
                        }else{
                            self.errorText="";self.widget.display(pair.1);self.updateControls()
                        }
                    case .failure(let error):
                        self.errorText=error.localizedDescription;self.result=nil;self.widget.display(nil);self.updateControls()
                    }
                }
                self.sync()
            }
        }
    }
    private func schedule(_ delay:TimeInterval){
        let current=epoch
        let task=DispatchWorkItem{[weak self] in
            guard let self,current==self.epoch else{return}
            self.delayed=nil;self.sync()
        }
        delayed=task;DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:task)
    }
    private func show(_ r:TokenReadout,reset:Bool){
        result=r;errorText=""
        tokens.display(r)
        rows.display(r,query:search.stringValue,reset:reset)
        if reset {updateControls()}
        needsDisplay=true
    }
    override func mouseDown(with event:NSEvent){
        let p=convert(event.locationInWindow,from:nil)
        if p.y<headerHeight,let host {
            let point=root.convert(event.locationInWindow,from:nil)
            drag=Pt(x:point.x-host.frame.minX,y:point.y-host.frame.minY)
        }else if result?.target != nil && (base+44...base+101).contains(p.y) && p.x>bounds.midX{
            search.stringValue="";filtered();rows.revealTarget()
        }
    }
    override func mouseDragged(with event:NSEvent){
        guard let host,let drag else{return}
        let p=root.convert(event.locationInWindow,from:nil)
        let x=max(8,min(root.bounds.width-host.frame.width-8,p.x-drag.x))
        let y=max(root.top+8,min(root.bounds.height-host.frame.height-62,p.y-drag.y))
        host.setFrameOrigin(Pt(x:x.rounded(),y:y.rounded()))
    }
    override func mouseUp(with event:NSEvent){
        guard drag != nil,let host else{return}
        offset=max(0,host.frame.minY-root.top-Self.topGap)
        dock(host.frame.midX<root.bounds.midX)
    }
    override func drawReadout(in area:Rect){
        var available=area
        available.size.width-=34
        if let model {
            txt(model.isWorking && !stop.isHidden ? "推理中":"模型推理",available,ui(11,.medium),muted)
        }else{
            let step=widget.report?.step ?? result?.step ?? s.sheet.step
            drawMetric("第 \(step) 步",in:available,active:s.running)
        }
    }
    override func draw(_ rect:Rect){
        super.draw(rect)
        let w=bounds.width
        guard expansion>0,let context=NSGraphicsContext.current?.cgContext else{return}
        context.saveGState()
        defer{context.restoreGState()}
        context.clip(to:Rect(x:0,y:headerHeight,width:w,height:max(0,bounds.height-headerHeight)))
        context.setAlpha(expansion)
        if model != nil {
            if !outputScroll.isHidden {roundBox(outputScroll.frame,9,color(0x1c1c1f))}
            if !list.isHidden {
                let y=list.frame.minY
                let mode=model?.graph.outputMode ?? .change
                let title=model?.graph.outputAnalysis==nil || mode == .change || mode == .none ? "本次预测":mode == .gradient ? "点选目标词":"点选参照词"
                metricText("\(title)   ·   前 \(rows.entries.count) 项",Rect(x:16,y:y-31,width:w-32,height:26),ui(12,.semibold))
                line(Pt(x:16,y:y-3),Pt(x:w-16,y:y-3),C.white.withAlphaComponent(0.1))
            }
            return
        }
        if editor != nil{return}
        if binding != nil {
            if widget.report==nil {txt(errorText.isEmpty ? "…":errorText,Rect(x:15,y:base+10,width:w-30,height:32),ui(12),muted,.center)}
            return
        }
        guard graph != nil else{
            let stats=s.sheet.lossState
            let last=stats?.current
            let cols:[(String,Float?,C)]=[("训练 Loss",s.frame.loss,LossChart.trainColor),("验证 Loss",last?.validation,LossChart.validationColor),("目标 Loss",stats?.goal,LossChart.goalColor)]
            for (i,item) in cols.enumerated() {
                let x=16+CGFloat(i)*102
                txt(item.0,Rect(x:x,y:47,width:99,height:21),ui(12),item.2)
                metricText(item.1.map{num($0)} ?? "—",Rect(x:x,y:68,width:99,height:24),mono(13,true))
            }
            return
        }
        guard let r=result,let best=r.ranks.first else{
            txt(errorText.isEmpty ? "…" : errorText,Rect(x:15,y:base+10,width:w-30,height:32),ui(12),muted,.center)
            return
        }
        let y=base+40
        roundBox(Rect(x:14,y:y,width:w-28,height:62),11,color(0x1c1c1f))
        let divider=C.white.withAlphaComponent(0.1)
        line(Pt(x:w/2,y:y+11),Pt(x:w/2,y:y+51),divider)
        func metric(_ x:CGFloat,_ title:String,_ id:Int?,_ ink:C) {
            metricText(title,Rect(x:x,y:y+5,width:130,height:20),ui(11),muted)
            if let id {
                txt(r.word(id),Rect(x:x,y:y+25,width:50,height:28),ui(16,.semibold),ink)
                metricText(probabilityLabel(r.probability(id)),Rect(x:x+46,y:y+26,width:82,height:27),mono(12,true),ink,.right)
            }else{
                txt("—",Rect(x:x,y:y+26,width:126,height:27),mono(12),muted)
            }
        }
        metric(27,"预测 · 第 \(r.column+1) 位后",best,Chrome.link)
        metric(w/2+13,"目标"+(r.targetRank.map{" · 第 \($0) 名"} ?? ""),r.target,Chrome.recovery)
        let summary=r.targets.isEmpty ? "": "   命中 \(r.correct)/\(r.targets.count)"
        metricText("概率分布"+summary,Rect(x:16,y:base+109,width:w-142,height:26),ui(12,.semibold))
        line(Pt(x:16,y:base+140),Pt(x:w-16,y:base+140),divider)
    }
}
