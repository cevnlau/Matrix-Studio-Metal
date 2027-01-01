import AppKit

extension Tile {
    mutating func bindFormula(_ choices:[String:Int]) throws{
        let used=try Rules(self).bindings
        bindings=used
        wires=used.map{choices[$0]}
        let reserved=choices.filter{!used.contains($0.key) && ExpressionReader.letters.contains($0.key)}
        reservedSources=reserved.isEmpty ? nil:reserved
    }
    mutating func remapReserved(_ mapping:(Int)->Int?){
        guard let sources=reservedSources else{return}
        let mapped=sources.compactMapValues(mapping)
        reservedSources=mapped.isEmpty ? nil:mapped
    }
    func duplicated(_ id:Int,at p:Pt)->Tile{
        var t=Tile(id,op,name+" 副本",p.x,p.y,wires,rows,cols,data)
        t.transform=transform;t.sampler=sampler;t.inputRole=inputRole;t.portLabels=portLabels;t.viewW=viewW;t.viewH=viewH;t.axesFlipped=axesFlipped;t.tintID=tintID;t.rowNames=rowNames;t.columnNames=columnNames;t.factor=factor;t.wires=wires
        t.expression=expression;t.overrides=overrides;t.bindings=bindings;t.maskFuture=maskFuture;t.reservedSources=reservedSources
        return t
    }
    var defaultExpression:String {
        if let expression=expression{return expression}
        switch op{
        case .mat:return "sum(A[i,k] * B[k,j])"
        case .add:return "A[i,j] + B[i,j]"
        case .mul:return "A[i,j] * B[i,j]"
        case .transpose:return "A[j,i]"
        case .scale:return "A[i,j] * \(factor)"
        case .silu:return "silu(A[i,j])"
        case .relu:return "relu(A[i,j])"
        case .tanh:return "tanh(A[i,j])"
        default:return "A[i,j]"
        }
    }
    mutating func resize(_ r:Int,_ c:Int){
        guard rows != r || cols != c || data.count != r*c else{return}
        var values=op == .weight ? Self.seed(r,c,id):Array(repeating:Float(0),count:r*c)
        if data.count==rows*cols{
            for i in 0..<min(r,rows){for j in 0..<min(c,cols){values[i*c+j]=data[i*cols+j]}}
        }
        rows=r;cols=c;data=values
    }
}
// Keep native popup keyboard navigation and menus, with the same closed
// control surface for operation, source and formula selectors.
final class EditorPicker:NSPopUpButton {
    var displayTitle:String? {didSet{needsDisplay=true}}
    static let arrows=NSImage(systemSymbolName:"chevron.up.chevron.down",accessibilityDescription:nil)?
        .withSymbolConfiguration(.init(paletteColors:[Chrome.link]))
    override func draw(_ dirty:Rect) {
        let active=window?.firstResponder===self
        let b=bounds.insetBy(dx:0.7,dy:0.7)
        roundBox(b,8,isHighlighted ? color(0x493c5f):color(0x353537),active ? Chrome.focus:C.white.withAlphaComponent(0.12),active ? 1.2:0.65)
        let source=selectedItem?.representedObject as? [String]
        var width=bounds.width-43
        if let source,!source[1].isEmpty {
            let font=mono(11),w=ceil((source[1] as NSString).size(withAttributes:[.font:font]).width)+2
            width-=w+12
            txt(source[1],Rect(x:width+23,y:0,width:w,height:bounds.height),font,muted,.right)
        }
        txt(displayTitle ?? source?.first ?? titleOfSelectedItem ?? "",Rect(x:11,y:0,width:width,height:bounds.height),ui(13,.medium),selectedTag()<0 ? muted:white)
        if isEnabled {
            Self.arrows?.draw(in:Rect(x:bounds.width-22,y:bounds.midY-6,width:12,height:12),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
    }
}
final class EditorAxis:NSButton {
    var chosen=false {didSet{needsDisplay=true;setAccessibilityValue(chosen)}}
    override func draw(_ dirty:Rect) {
        let active=chosen
        roundBox(bounds.insetBy(dx:0.6,dy:0.6),8,active ? color(0x58417c):isHighlighted ? color(0x383838):.clear,
                 active ? Chrome.focus.withAlphaComponent(0.65):.clear,0.8)
        txt(title,bounds,ui(13,active ? .semibold:.medium),active ? white:muted,.center)
    }
}
final class TableEditor:DarkView,NSTextFieldDelegate,NSTextViewDelegate {
    private let operators=Form()
    private let pendingLabel=label("",12,Chrome.multiple)
    let bodyScroll=NSScrollView(),body=Form(),names=Form()
    let namesToggle=StudioButton(.quiet,"行列名","chevron.right"){}
    let singleToggle=StudioButton(.quiet,"单格公式","chevron.right"){}
    let submit=StudioButton(.primary,"应用",nil){}
    private let sourcesTitle=label("来源表",13,white)
    private let formulaDivider=Ink(),sourceDivider=Ink(),modelLine=Form()
    private var namesExpanded=false,singleExpanded=false
    private var requiredSources=2
    private var lastPort=1
    var formulaChoices=[StudioButton]()
    let intent=field("")
    let suggestButton=StudioButton(.secondary,"生成公式","sparkles"){}
    private(set) var formulaRequest:FormulaRequest?
    private var requestID=0
    private let creating:Bool,multipleSources:Bool
    private var pendingConfirmation:Tile?
    private var lookupPorts:[Int]?
    private var alternate:LookupDirection?
    // Local to this editor. A hand-edited formula or rewired source breaks the chain.
    private var generated:(intent:String,formula:String,shape:Shape,ports:[Int])?

    unowned let s:Studio
    let original:Tile,opList:[Op]=[.input,.weight,.target,.formula,.output,.add,.mul,.mat,.transpose,.scale,.lookup,.lookupRows,.silu,.relu,.tanh,.rms,.softmax,.causal,.ce,.nll,.mse,.meanLoss,.window,.concat,.reshape,.broadcast,.slice,.batchMat,.sumAxis,.meanAxis,.maxAxis,.topK,.sigmoid,.selectMask]
    private(set) var tensor:TensorFields?
    let portToggle=StudioButton(.quiet,"添加来源","plus"){}
    var showAll=false
    let name=field(""),rows=field(""),cols=field(""),rowNames=field(""),colNames=field(""),factor=field(""),fx=field("")
    let role:NSPopUpButton=EditorPicker(),presets:NSPopUpButton=EditorPicker()
    let inputs=Form(),custom=Form(),numbers=Form(),scale=Form(),axis=Form(),footer=Form()
    private let byRow=EditorAxis(),byColumn=EditorAxis()
    let presetsList=["A[i,j]","A[j,i]","A[1,j]","A[i,1]","A[i,j] + B[i,j]","A[i,j] * B[i,j]","sum(A[i,k] * B[k,j])","silu(A[i,j]) * B[i,j]","tanh(sum(A[i,k] * B[k,j]))","sum(A[i,k])","sum(A[k,j])"]
    let data=editor(""),single=editor(""),errorLabel=label("",12,color(0xff8989))
    var ports=[NSPopUpButton](),portNames=[NSTextField]()
    var saved:Tile?
    var mode:Op {opList.indices.contains(role.indexOfSelectedItem) ? opList[role.indexOfSelectedItem]:original.op}
    fileprivate func panelStyle(_ v:NSView,_ shade:Int=0x1b1b1b){
        v.wantsLayer=true
        v.layer?.backgroundColor=color(shade).cgColor
        v.layer?.cornerRadius=9
        v.layer?.masksToBounds=true
        v.layer?.borderColor=C.white.withAlphaComponent(0.12).cgColor
        v.layer?.borderWidth=0.7
    }
    fileprivate func entry(_ v:NSTextField,in host:NSView,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ title:String) {
        let box=Form()
        host.put(box,x,y,w,32);panelStyle(box)
        v.isBezeled=false;v.isBordered=false;v.drawsBackground=false;v.focusRingType = .none
        v.usesSingleLineMode=true;v.cell?.isScrollable=true;v.delegate=self
        v.setAccessibilityLabel(title)
        box.put(v,9,7,w-18,19)
    }
    private func accent(_ view:NSTextView) {
        view.insertionPointColor=Chrome.link
        view.selectedTextAttributes=[.backgroundColor:Chrome.pausedAction,.foregroundColor:C.white]
    }
    func controlTextDidBeginEditing(_ note:Notification){
        if let f=note.object as? NSTextField,let editor=f.currentEditor() as? NSTextView {
            accent(editor);f.superview?.layer?.borderColor=Chrome.focus.cgColor
        }
    }
    func controlTextDidEndEditing(_ note:Notification){
        (note.object as? NSTextField)?.superview?.layer?.borderColor=C.white.withAlphaComponent(0.12).cgColor
    }
    private func picker(_ v:NSPopUpButton,_ title:String) {
        v.font=ui(13,.medium);v.isBordered=false;v.focusRingType = .none
        v.setAccessibilityLabel(title)
    }
    static func sourceIDs(_ from:Int?,_ sources:[Int])->[Int]{
        var seen=Set<Int>()
        return ([from].compactMap{$0}+sources).filter{seen.insert($0).inserted}
    }
    init(_ studio:Studio,_ t:Tile,from:Int?=nil,cell:Cell?=nil,sources:[Int]=[]){
        s=studio;original=t
        let ids=Self.sourceIDs(from,sources)
        creating=studio.sheet.at(t.id)==nil
        multipleSources=creating && ids.count>1
        super.init(frame:Rect(x:0,y:0,width:620,height:548))
        let heading=label(creating ? "新建表格":"表格设置")
        heading.font=ui(17,.semibold)
        putCaption(heading,24,14,210,30)
        putCaption(label("类型",13,muted),360,13,40,32);put(role,402,13,194,32)
        bodyScroll.borderType = .noBorder;bodyScroll.drawsBackground=false
        bodyScroll.hasVerticalScroller=true;bodyScroll.autohidesScrollers=true
        bodyScroll.scrollerStyle = .overlay;bodyScroll.documentView=body
        put(bodyScroll,0,58,620,430)
        for divider in [sourceDivider,formulaDivider] {
            divider.passThrough=true
            divider.render={b in C.white.withAlphaComponent(0.085).setFill();b.fill()}
            body.addSubview(divider)
        }
        let d=studio.plan.shapes[t.id] ?? studio.plan.shapes[ids.first ?? -1] ?? Shape(t.rows,t.cols)
        name.stringValue=t.name;name.font=ui(14,.medium)
        rows.stringValue="\(d.r)";cols.stringValue="\(d.c)";factor.stringValue=String(t.factor)
        rowNames.stringValue=t.rowNames?.joined(separator:", ") ?? ""
        colNames.stringValue=t.columnNames?.joined(separator:", ") ?? ""
        rowNames.font=ui(13);colNames.font=ui(13)
        picker(role,"表格类型")
        role.addItems(withTitles:opList.map{$0.name})
        role.selectItem(at:opList.firstIndex(of:ids.isEmpty || t.op.tensor || t.op == .selectMask || t.op == .sigmoid ? t.op:.formula)!)
        role.target=self;role.action=#selector(reload)
        body.putCaption(label("表名",13,muted),24,14,40,32);entry(name,in:body,66,14,222,"表名")
        body.putCaption(label("行数",13,muted),306,14,35,32);entry(rows,in:body,342,14,62,"行数")
        body.putCaption(label("列数",13,muted),418,14,35,32);entry(cols,in:body,454,14,62,"列数")
        body.put(namesToggle,519,13,82,34)
        namesExpanded = !rowNames.stringValue.isEmpty || !colNames.stringValue.isEmpty
        namesToggle.actionBlock={[weak self] in
            guard let self else{return}
            self.namesExpanded.toggle();self.arrange()
        }
        body.put(names,24,55,572,32)
        names.putCaption(label("行名",13,muted),0,0,40,32);entry(rowNames,in:names,42,0,222,"行名")
        names.putCaption(label("列名",13,muted),282,0,35,32);entry(colNames,in:names,318,0,254,"列名")
        for f in [rowNames,colNames]{f.placeholderString="用逗号分隔"}
        for (scroll,text) in [data,single] {
            scroll.borderType = .noBorder;scroll.autohidesScrollers=true;panelStyle(scroll)
            text.backgroundColor=color(0x1b1b1b);text.textContainerInset=NSSize(width:10,height:9)
            accent(text)
        }
        body.addSubview(numbers)
        numbers.putCaption(label("数据",13,white),0,0,68,34);numbers.put(data.0,0,39,572,219)
        let paste=StudioButton(.quiet,"粘贴","doc.on.clipboard"){[weak self] in
            if let str=NSPasteboard.general.string(forType:.string){self?.data.1.string=str}
        }
        numbers.put(paste,493,0,79,34)
        if t.op.root && t.data.count<=4096 {
            data.1.string=(0..<t.rows).map{i in t.data[(i*t.cols)..<((i+1)*t.cols)].map{String($0)}.joined(separator:"\t")}.joined(separator:"\n")
        }
        initialData=data.1.string
        for v in [inputs,axis,sourcesTitle,portToggle,custom,scale,suggestButton] as [NSView]{body.addSubview(v)}
        axis.putCaption(label("查表方向",13,muted),1,0,72,36)
        let options=Form()
        axis.put(options,76,0,496,36);panelStyle(options)
        for (i,button) in [byRow,byColumn].enumerated() {
            button.title=i==0 ? "按行查词向量":"按列查词向量"
            button.setButtonType(.momentaryChange);button.isBordered=false;button.focusRingType = .none
            button.target=self;button.action=#selector(axisChanged(_:))
            options.put(button,2+Double(i)*247,2,245,32)
        }
        for k in ExpressionReader.letters.indices {
            let f=EditorPicker(),l=label(ExpressionReader.letters[k],13,Chrome.link)
            picker(f,l.stringValue)
            inputs.addSubview(l);inputs.addSubview(f)
            f.target=self;f.action=#selector(changedSource(_:))
            f.addItem(withTitle:"未连接");f.lastItem?.tag = -1
            for src in studio.sheet.tiles where src.id != t.id && (!src.op.loss || t.wires.contains(src.id) || ids.contains(src.id) || t.reservedSources?.values.contains(src.id)==true) {
                let title=studio.sheet.displayName(src),dimensions=studio.plan.shapes[src.id]?.info ?? ""
                let item=NSMenuItem(title:title+"   "+dimensions,action:nil,keyEquivalent:"")
                item.representedObject=[title,dimensions]
                item.tag=src.id;f.menu?.addItem(item)
            }
            let slot=t.op == .formula ? t.ports.firstIndex(of:ExpressionReader.letters[k]):k
            if ids.indices.contains(k){f.selectItem(withTag:ids[k])}
            else if let j=slot,j<t.wires.count,let id=t.wires[j]{f.selectItem(withTag:id)}
            else if t.op == .formula,slot==nil,let id=t.reservedSources?[ExpressionReader.letters[k]]{f.selectItem(withTag:id)}
            ports.append(f);portNames.append(l)
        }
        portToggle.actionBlock={[weak self] in
            guard let self=self else{return}
            self.showAll.toggle()
            self.arrange()
        }
        fx.stringValue=t.defaultExpression
        custom.putCaption(label("整表公式",13,white),0,0,70,32);entry(fx,in:custom,76,0,374,"整表公式")
        picker(presets,"常用公式")
        presets.addItem(withTitle:"常用公式");presets.addItems(withTitles:presetsList)
        presets.target=self;presets.action=#selector(usePreset)
        custom.put(presets,460,0,112,32)
        custom.put(operators,0,35,572,34)
        operators.putCaption(pendingLabel,0,0,110,34)
        custom.addSubview(modelLine)
        modelLine.putCaption(label("本地模型",13,muted),0,0,70,32)
        intent.font=ui(13)
        intent.placeholderString="描述计算关系，例如 A 与 B 逐格相乘"
        intent.toolTip="用来源字母描述运算，留空则根据已选来源推荐公式"
        entry(intent,in:modelLine,76,0,374,"用本地模型描述表格关系")
        suggestButton.actionBlock={[weak self] in self?.suggest()}
        custom.addSubview(singleToggle)
        singleToggle.actionBlock={[weak self] in
            guard let self else{return}
            self.singleExpanded.toggle();self.arrange()
            if self.singleExpanded {
                self.single.0.scrollToVisible(self.single.0.bounds)
                self.window?.makeFirstResponder(self.single.1)
            }
        }
        singleToggle.toolTip="例如 [1,2] = A[1,1]，每行一条，优先于整表公式"
        single.1.delegate=self
        single.1.setAccessibilityLabel("单格公式")
        custom.addSubview(single.0)
        var local=(t.overrides ?? [:]).map{item -> String in
            let a=item.key.split(separator:",").compactMap{Int($0)}.map{String($0+1)}.joined(separator:",")
            return "[\(a)] = "+item.value
        }.sorted()
        if let c=cell {
            let key="[\(c.i/d.c+1),\(c.i%d.c+1)]"
            if !local.contains(where:{$0.hasPrefix(key)}){local.insert(key+" = ",at:0)}
        }
        single.1.string=local.joined(separator:"\n")
        singleExpanded = !local.isEmpty
        scale.putCaption(label("倍数",13,muted),1,0,64,32);entry(factor,in:scale,76,0,203,"倍数")
        addSubview(footer)
        errorLabel.maximumNumberOfLines=2
        errorLabel.lineBreakMode = .byWordWrapping
        footer.put(errorLabel,0,0,362,38)
        let cancel=StudioButton(.secondary,"取消",nil){[weak self] in self?.cancelSuggestion();NSApp.abortModal()}
        submit.actionBlock={[weak self] in self?.apply()}
        cancel.keyEquivalent="\u{1b}"
        footer.put(cancel,378,2,92,34);footer.put(submit,480,2,92,34)
        reload()
    }
    override func draw(_ rect:Rect) {
        color(0x272729).setFill();bounds.fill()
        for y in [bodyScroll.frame.minY-0.5,bodyScroll.frame.maxY+0.5]{
            line(Pt(x:0,y:y),Pt(x:bounds.width,y:y),C.white.withAlphaComponent(0.1),0.7)
        }
    }
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if [36,76].contains(event.keyCode),event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
           window?.firstResponder !== data.1,window?.firstResponder !== single.1,
           (window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
            if intent.currentEditor() != nil {
                if formulaRequest==nil{suggest()}
            }else{apply()}
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    private func feedback(_ message:String,_ ink:C=color(0xff8989)){
        errorLabel.stringValue=message;errorLabel.textColor=ink
        errorLabel.toolTip=message.isEmpty ? nil:message
    }
    private func syncSuggestion(){
        let busy=formulaRequest != nil,isFormula=mode == .formula
        intent.superview?.isHidden = !isFormula
        suggestButton.isHidden = !creating && !isFormula
        suggestButton.title=busy ? "停止生成":isFormula ? "生成公式":"用模型建公式"
        if !busy,isFormula,let generated,generated.intent != currentIntent {
            suggestButton.title="重新生成"
        }
        if let alternate {suggestButton.title=alternate.title}
        suggestButton.icon=busy ? "stop.fill":alternate == nil ? "sparkles":"arrow.left.arrow.right"
        suggestButton.setAccessibilityLabel(suggestButton.title)
        suggestButton.toolTip=busy ? "停止本次生成":"本地模型通过 CLI 读取来源并试算公式或查表，确认后再应用"
        if let alternate {suggestButton.toolTip=alternate.prompt+"，先试算，确认后再应用"}
        submit.isEnabled = !busy
    }
    func cancelSuggestion(){
        requestID &+= 1
        let previous=formulaRequest
        formulaRequest=nil
        previous?.cancel()
        alternate=nil;pendingConfirmation=nil;submit.title="应用"
        feedback("")
        syncSuggestion()
    }
    // Read uncommitted edits too (Return while the field editor still has focus).
    private var currentIntent:String {intent.currentEditor()?.string ?? intent.stringValue}
    private var draftFields:[String]{
        [currentIntent,fx.currentEditor()?.string ?? fx.stringValue,rows.stringValue,cols.stringValue,single.1.string,name.stringValue,rowNames.stringValue,colNames.stringValue]
    }
    // Only stage changes in the regular editor. A late response must never
    // replace a newer draft, including an edit made while the panel closes.
    func suggest(){
        if formulaRequest != nil {cancelSuggestion();return}
        if mode != .formula {
            role.selectItem(at:opList.firstIndex(of:.formula)!);reload()
            window?.makeFirstResponder(intent);return
        }
        if let alternate {
            intent.stringValue=alternate.prompt
            intent.currentEditor()?.string=alternate.prompt
        }
        cancelSuggestion()
        let serial=requestID,fields=draftFields,ids=ports.map{$0.selectedTag()}
        guard let r=Int(rows.stringValue),let c=Int(cols.stringValue),(1...4096).contains(r),(1...4096).contains(c),r*c<=2_000_000
        else{feedback("尺寸无效");return}
        do {
            var draft:ObjectMap=["name":String(name.stringValue.prefix(80)),
                                 "rowNames":String(rowNames.stringValue.prefix(120)),
                                 "columnNames":String(colNames.stringValue.prefix(120)),
                                 "formula":String(fields[1].prefix(512)),
                                 "hasCellOverrides":!single.1.string.isEmpty]
            if let generated,generated.formula==fields[1],generated.shape==Shape(r,c),generated.ports==ids {
                draft["previousIntent"]=generated.intent
            }
            formulaRequest=try s.assistant.suggestFormula(intent:fields[0],ports:ids,rows:r,cols:c,target:original.id,draft:draft){[weak self] reply in
                guard let self,self.requestID==serial else{return}
                self.formulaRequest=nil;self.syncSuggestion()
                guard self.mode == .formula,self.draftFields==fields,self.ports.map({$0.selectedTag()})==ids
                else{self.feedback("");return}
                switch reply {
                case .failure(let error):
                    self.alternate=error as? LookupDirection
                    self.syncSuggestion()
                    self.feedback(error.localizedDescription)
                case .success(let draft):
                    if draft.op.embedding {
                        guard self.single.1.string.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{
                            self.feedback("查表无法保留单格公式，请先确认并清空单格公式");return
                        }
                        guard draft.sources.count==2,let weight=ids.firstIndex(of:draft.sources[0]),
                              let index=ids.firstIndex(of:draft.sources[1]),weight != index else{
                            self.feedback("查表需要不同的索引表和权重表");return
                        }
                        let letters=ExpressionReader.letters
                        self.generated=nil
                        self.lookupPorts=ids
                        self.ports[0].selectItem(withTag:draft.sources[0])
                        self.ports[1].selectItem(withTag:draft.sources[1])
                        for port in self.ports.dropFirst(2){port.selectItem(at:0)}
                        self.chooseLookup(draft.op)
                        let axis=draft.op == .lookupRows ? "行":"列"
                        self.feedback("按 \(letters[index]) 的编号取 \(letters[weight]) 的\(axis)（从 0 开始） · 试算 "+draft.sample,Chrome.link)
                        return
                    }
                    let same=self.fx.stringValue.filter{!$0.isWhitespace}==draft.formula.filter{!$0.isWhitespace}
                        && r==draft.rows && c==draft.cols
                    let focusFormula=self.intent.currentEditor() != nil || self.fx.currentEditor() != nil
                    let updates=[(self.fx,draft.formula),(self.rows,String(draft.rows)),(self.cols,String(draft.cols))]
                    for (field,value) in updates where field.stringValue != value {
                        field.stringValue=value
                        if let editor=field.currentEditor(),editor.string != value {editor.string=value}
                    }
                    self.syncChoices()
                    guard updates.allSatisfy({field,value in
                        field.stringValue==value && (field.currentEditor()?.string ?? value)==value
                    }) else{self.feedback("未能更新整表公式，请重试");return}
                    if focusFormula {self.window?.makeFirstResponder(self.fx);self.fx.selectText(nil)}
                    self.fx.scrollToVisible(self.fx.bounds)
                    self.generated=(fields[0],draft.formula,Shape(draft.rows,draft.cols),ids)
                    self.syncSuggestion()
                    let status=same ? "已重新试算当前公式":"整表公式已更新"
                    let preview=draft.formula.count<=24 ? "  ·  "+draft.formula:"  ·  试算 "+draft.sample
                    let overrides=self.single.1.string.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "":"，单格公式仍优先"
                    self.feedback(status+preview+overrides,Chrome.link)
                }
            }
            syncSuggestion()
            feedback("正在读取来源并试算…",Chrome.link)
        }catch{feedback(error.localizedDescription)}
    }
    @objc private func axisChanged(_ button:NSButton){chooseLookup(button===byRow ? .lookupRows:.lookup)}
    func chooseLookup(_ op:Op){
        guard op.embedding,let index=opList.firstIndex(of:op) else{return}
        role.selectItem(at:index)
        reload()
    }
    @objc func changedSource(_ port:NSPopUpButton){
        generated=nil
        cancelSuggestion()
        lookupPorts=nil
        lastPort=ports.firstIndex(of:port) ?? 1
        lookupDimensions();syncChoices();previewTensor()
    }
    func controlTextDidChange(_ note:Notification){
        guard let edited=note.object as? NSTextField else{return}
        if edited===fx || edited===rows || edited===cols{generated=nil}
        if [intent,fx,rows,cols,name,rowNames,colNames].contains(where:{$0===edited}){cancelSuggestion()}
        if edited===fx || edited===rows || edited===cols{syncChoices()}
        previewTensor()
    }
    func textDidChange(_ note:Notification){cancelSuggestion();syncChoices()}
    // Keep the operator explicit. Choosing a second input should neither
    // overwrite a custom formula nor discard the chosen table on Apply.
    func syncChoices(){
        guard mode == .formula else{return}
        defer{arrange()}
        for button in formulaChoices{button.removeFromSuperview()}
        formulaChoices=[]
        let keys=ExpressionReader.letters
        let bound=Set((try? candidate().bindings) ?? [])
        requiredSources=max(2,1+(ports.indices.last(where:{ports[$0].selectedTag()>0 || bound.contains(keys[$0])}) ?? 0))
        let unused=ports.indices.filter{ports[$0].selectedTag()>0 && !bound.contains(keys[$0])}
        operators.isHidden=unused.isEmpty
        for i in ports.indices {portNames[i].textColor=unused.contains(i) ? Chrome.multiple:Chrome.link}
        guard let j=unused.contains(lastPort) ? lastPort:unused.first else{return}
        let key=keys[j]
        let waiting=unused.map{keys[$0]}.joined(separator:"、")
        metricLabel(pendingLabel,unused.count>2 ? "\(unused.count) 个来源待用":waiting+" 待用")
        pendingLabel.toolTip=waiting+" 尚未参与公式"
        var x:CGFloat=112
        func option(_ title:String,_ expr:String,_ d:Shape){
            let button=StudioButton(.quiet,title,nil){[weak self] in
                guard let self else{return}
                self.cancelSuggestion()
                self.fx.stringValue=expr
                self.rows.stringValue=String(d.r);self.cols.stringValue=String(d.c)
                self.syncChoices()
            }
            button.toolTip=expr
            self.operators.put(button,x,0,112,34);x+=116;self.formulaChoices.append(button)
        }
        guard let b=s.plan.shapes[ports[j].selectedTag()] else{return}
        if multipleSources {
            let active=ports.indices.filter{ports[$0].selectedTag()>0}
            if active.count>2,active.allSatisfy({s.plan.shapes[ports[$0].selectedTag()]==b}) {
                let terms=active.map{keys[$0]+"[i,j]"}
                let sum=terms.joined(separator:" + ")
                option("全部相加",sum,b)
                option("全部相乘",terms.joined(separator:" * "),b)
                option("取平均","("+sum+") / "+String(active.count),b)
                return
            }
        }
        let ref=key+"[i,j]"
        if let i=ports.indices.first(where:{$0 != j && bound.contains(keys[$0])}),
           let a=s.plan.shapes[ports[i].selectedTag()] {
            let name=keys[i],source=name+"[i,j]"
            if (b.r==a.r || b.r==1) && (b.c==a.c || b.c==1) {
                let rhs=key+"["+(b.r==1 ? "1":"i")+","+(b.c==1 ? "1":"j")+"]"
                option(name+" + "+key,source+" + "+rhs,a)
                option("逐格相乘",source+" * "+rhs,a)
            }
            if a.c==b.r {option("矩阵乘法","sum("+name+"[i,k] * "+key+"[k,j])",Shape(a.r,b.c))}
        }
        option("仅 "+key,ref,b)
    }
    @objc private func lookupDimensions(){
        guard mode.embedding,let e=s.plan.shapes[ports[0].selectedTag()],let ids=s.plan.shapes[ports[1].selectedTag()] else{return}
        rows.stringValue=String(mode == .lookupRows ? e.c:e.r)
        cols.stringValue=String(ids.c)
    }
    // Option-drag inserts an explicit cell reference. The editor stages
    // the mapping until Apply, leaving other cells and the undo stack intact.
    func mapCell(_ source:Cell,to destination:Cell)throws {
        guard let src=s.plan.shapes[source.id],let dst=s.plan.shapes[destination.id],source.id != destination.id else{throw Issue("来源无效")}
        let t=original
        var pairs=t.overrides ?? [:]
        if t.op == .input || t.op == .target {
            guard t.data.count<=4096 else{throw Issue("转为单格公式最多 4096 格")}
            fx.stringValue="0"
            for j in t.data.indices where t.data[j] != 0 {
                pairs["\(j/dst.c),\(j%dst.c)"]=String(t.data[j])
            }
        }else if ![Op.formula,.add,.mul,.scale,.mat,.tanh,.silu,.relu,.output,.transpose].contains(t.op){
            throw Issue("此表不支持单格接线")
        }
        let reserved=t.op == .formula ? t.ports:Array(ExpressionReader.letters.prefix(t.wires.count))
        guard let slot=ports.firstIndex(where:{$0.selectedTag()==source.id}) ?? ports.indices.first(where:{!reserved.contains(ExpressionReader.letters[$0]) && ports[$0].selectedTag()<=0}),
              ports[slot].selectItem(withTag:source.id) else{throw Issue("没有可用端口")}
        let key="\(destination.i/dst.c),\(destination.i%dst.c)"
        pairs.removeValue(forKey:key)
        let rhs=ExpressionReader.letters[slot]+"[\(source.i/src.c+1),\(source.i%src.c+1)]"
        let first="[\(destination.i/dst.c+1),\(destination.i%dst.c+1)] = "+rhs
        single.1.string=([first]+pairs.map{item in
            let index=item.key.split(separator:",").compactMap{Int($0)}.map{String($0+1)}.joined(separator:",")
            return "[\(index)] = "+item.value
        }.sorted()).joined(separator:"\n")
        singleExpanded=true
        role.selectItem(at:opList.firstIndex(of:.formula)!);reload()
    }
    var initialData=""
    required init?(coder:NSCoder){fatalError()}
    @objc func usePreset(){
        cancelSuggestion()
        if presets.indexOfSelectedItem>0{fx.stringValue=presets.titleOfSelectedItem!}
        presets.selectItem(at:0);syncChoices()
    }
    @objc func reload(){
        let op=mode
        if !op.embedding,let originalPorts=lookupPorts {
            for (port,id) in zip(ports,originalPorts){port.selectItem(withTag:id)}
            lookupPorts=nil
        }
        cancelSuggestion()
        numbers.isHidden = !op.root;inputs.isHidden=op.root
        if rows.stringValue=="—" {
            let d=s.plan.shapes[original.id] ?? s.plan.shapes[ports[0].selectedTag()] ?? Shape(original.rows,original.cols)
            rows.stringValue=String(d.r);cols.stringValue=String(d.c)
        }
        rows.isEnabled=op.root || op == .formula || op == .reshape || op == .broadcast
        cols.isEnabled=rows.isEnabled
        custom.isHidden=op != .formula;scale.isHidden=op != .scale
        axis.isHidden = !op.embedding
        (role as? EditorPicker)?.displayTitle=op.embedding ? (lookupPorts == nil ? "词嵌入查表":"按编号查表"):nil
        byRow.title=lookupPorts == nil ? "按行查词向量":"按行取值"
        byColumn.title=lookupPorts == nil ? "按列查词向量":"按列取值"
        byRow.chosen=op == .lookupRows
        byColumn.chosen=op == .lookup
        lookupDimensions()
        if usesTensorPanel {prepareTensor()}
        tensor?.isHidden = !usesTensorPanel
        previewTensor()
        if op == .formula {
            if !single.1.string.isEmpty {singleExpanded=true}
            syncChoices()
        }else{arrange()}
    }
    // Keep the entire source name on a single row for the common A/B case.
    // Expanding adds only the missing slots and never changes a binding.
    private func arrange(){
        let op=mode,formula=op == .formula
        names.isHidden = !namesExpanded
        namesToggle.icon=namesExpanded ? "chevron.down":"chevron.right"
        namesToggle.setAccessibilityExpanded(namesExpanded)
        namesToggle.toolTip=namesExpanded ? "收起行名和列名":"设置行名和列名"
        var y:CGFloat=namesExpanded ? 101:60
        body.put(sourceDivider,24,y,572,1)
        y+=4
        sourcesTitle.isHidden=op.root
        body.putCaption(sourcesTitle,24,y,140,34)
        portToggle.isHidden = !formula || requiredSources==ports.count
        portToggle.icon=showAll ? "chevron.up":"plus"
        portToggle.title=showAll ? "收起空位":"添加来源"
        portToggle.setAccessibilityLabel(portToggle.title)
        portToggle.setAccessibilityExpanded(showAll)
        body.put(portToggle,492,y,108,34)
        if !formula{body.put(suggestButton,op.root ? 388:474,y,122,34)}
        body.put(numbers,24,y,572,258)
        y+=36
        if op.embedding{body.put(axis,24,y,572,36);y+=44}
        let count=formula ? (showAll ? ports.count:requiredSources):op.ports.count
        let paired=formula && count>2
        let step=paired ? 2:1
        let heightInputs=max(0,CGFloat((count+step-1)/step)*38-6)
        body.put(inputs,24,y,572,heightInputs)
        for j in ports.indices{
            let on=j<count
            let p=ports[j],l=portNames[j]
            p.isHidden = !on;l.isHidden = !on
            guard on else{continue}
            let x=CGFloat(j%step)*294,top=CGFloat(j/step)*38
            let inset:CGFloat=formula ? (paired ? 27:42):76
            inputs.putCaption(l,x,top,inset-4,32)
            inputs.put(p,x+inset,top,(paired ? 278:572)-inset,32)
            l.stringValue=formula ? ExpressionReader.letters[j]:op.ports[j]
            if op.embedding,let originalPorts=lookupPorts,let slot=originalPorts.firstIndex(of:p.selectedTag()) {
                l.stringValue=(j==0 ? "权重 ":"编号 ")+ExpressionReader.letters[slot]
            }
            if !formula{l.textColor=muted}
            p.setAccessibilityLabel(l.stringValue)
            p.toolTip=p.titleOfSelectedItem
        }
        y=op.root ? numbers.frame.maxY:inputs.frame.maxY
        if op == .scale{body.put(scale,24,y+8,572,32);y+=40}
        if usesTensorPanel,let tensor {
            y+=14
            body.put(tensor,24,y,572,tensor.arrange(for:op))
            y+=tensor.frame.height
        }
        formulaDivider.isHidden = !formula
        if formula {
            body.put(formulaDivider,24,y+14,572,1)
            y+=28
            let modelY:CGFloat=operators.isHidden ? 41:76
            custom.put(modelLine,0,modelY,450,32)
            body.put(suggestButton,484,y+modelY-1,112,34)
            singleToggle.icon=singleExpanded ? "chevron.down":"chevron.right"
            singleToggle.setAccessibilityExpanded(singleExpanded)
            custom.put(singleToggle,-7,modelY+38,103,34)
            single.0.isHidden = !singleExpanded
            custom.put(single.0,0,modelY+76,572,86)
            let customHeight=modelY+(singleExpanded ? 162:72)
            body.put(custom,24,y,572,customHeight)
            y+=customHeight
        }
        // Only the center scrolls when names, all ports and overrides coexist.
        let docHeight=y+(formula && !singleExpanded ? 5:14)
        let height=min(548,docHeight+118)
        bodyScroll.frame=Rect(x:0,y:58,width:620,height:height-118)
        body.frame=Rect(x:0,y:0,width:620,height:docHeight)
        put(footer,24,height-49,572,38)
        if height != bounds.height {
            if let panel=window {
                var frame=panel.frame
                frame.origin.y-=height-bounds.height;frame.size.height+=height-bounds.height
                if let visible=panel.screen?.visibleFrame {frame.origin.y=max(frame.origin.y,visible.minY)}
                panel.setFrame(frame,display:true)
            }else{setFrameSize(NSSize(width:620,height:height))}
        }
        needsDisplay=true
    }
    func makePanel(in parent:NSWindow)->NSPanel {
        let panel=NSPanel(contentRect:bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        panel.title=creating ? "新建表格":"表格设置";panel.titleVisibility = .hidden;panel.titlebarAppearsTransparent=true
        panel.titlebarSeparatorStyle = .none;panel.isReleasedWhenClosed=false
        panel.contentView=self;panel.initialFirstResponder=name
        panel.setFrameOrigin(Pt(x:parent.frame.midX-panel.frame.width/2,y:parent.frame.midY-panel.frame.height/2))
        return panel
    }
    func candidate()throws->Tile{
        var t=original
        let op=mode
        let heading=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        t.name=heading.isEmpty ? "表格":heading
        func names(_ f:NSTextField)->[String]?{
            if f.stringValue.isEmpty{return nil}
            return f.stringValue.components(separatedBy:CharacterSet(charactersIn:",，\t")).map{$0.trimmingCharacters(in:.whitespaces)}
        }
        t.rowNames=names(rowNames);t.columnNames=names(colNames)
        let derived=usesTensorPanel && !rows.isEnabled
        guard let r=derived ? 1:Int(rows.stringValue),let c=derived ? 1:Int(cols.stringValue),
              (1...4096).contains(r),(1...4096).contains(c),r*c<=2_000_000 else{throw Issue("尺寸无效")}
        if t.op != op && op.root,let d=s.plan.shapes[t.id],let v=s.frame.values[t.id]{t.rows=d.r;t.cols=d.c;t.data=v}
        if t.op != op{t.maskFuture=nil;t.inputRole=nil;t.portLabels=nil}
        t.transform=nil
        t.op=op;t.expression=nil;t.bindings=nil;t.overrides=nil;t.reservedSources=nil
        if op.root{
            if t.inputRole == nil { t.wires=[] }
            if data.1.string != initialData && !data.1.string.isEmpty{
                let content=data.1.string.split(whereSeparator:{$0.isNewline}).map{$0.split(whereSeparator:{$0.isWhitespace || $0=="," || $0=="，"})}
                guard let width=content.first?.count,width>0,content.count<=4096,width<=4096,width*content.count<=2_000_000,content.allSatisfy({$0.count==width}) else{throw Issue("数据列数或尺寸无效")}
                let values=content.flatMap{$0.compactMap{Float($0)}}
                guard values.count==width*content.count,values.allSatisfy(\.isFinite) else{throw Issue("数据必须是有限数值")}
                t.rows=content.count;t.cols=width;t.data=values
                if r != original.rows || c != original.cols {t.resize(r,c)}
            }else{
                if s.sheet.at(t.id)==nil && op == .weight && initialData==data.1.string{t.data=[]}
                t.resize(r,c)
            }
        }else{
            t.data=[]
            func connected(_ j:Int)->Int?{let id=ports[j].selectedTag();return id>0 ? id:nil}
            if op == .formula{
                t.rows=r;t.cols=c;t.expression=fx.stringValue
                var perCell=[String:String]()
                for line in single.1.string.split(whereSeparator:\.isNewline){
                    let parts=line.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
                    guard parts.count==2 else{throw Issue("单格格式 [i,j] = …")}
                    let expr=String(parts[1]).trimmingCharacters(in:.whitespaces)
                    if expr.isEmpty{continue}
                    let key=parts[0].filter{!$0.isWhitespace && $0 != "[" && $0 != "]"}.split(separator:",")
                    guard key.count==2,let i=Int(key[0]),let j=Int(key[1]),i>0,j>0 else{throw Issue("单格坐标无效")}
                    perCell["\(i-1),\(j-1)"]=expr
                }
                t.overrides=perCell.isEmpty ? nil:perCell
                var choices=[String:Int]()
                for j in ports.indices{choices[ExpressionReader.letters[j]]=connected(j)}
                try t.bindFormula(choices)
            }else{
                if op == .scale{guard let f=Float(factor.stringValue),f.isFinite else{throw Issue("倍数无效")};t.factor=f}
                t.wires=op.ports.indices.map(connected)
                if usesTensorPanel {
                    t.rows=r;t.cols=c
                    t.transform=try tensor?.config(for:op)
                    if let shape=try tensorShape(t) {t.rows=shape.r;t.cols=shape.c}
                }
            }
        }
        return t
    }
    func apply(){
        guard formulaRequest==nil else{return}
        do{
            let t=try candidate()
            if multipleSources,let extra=t.reservedSources,!extra.isEmpty,pendingConfirmation != t {
                pendingConfirmation=t;submit.title="确认应用"
                let letters=extra.keys.sorted().joined(separator:"、")
                feedback(letters+" 尚未参与计算。确认应用将保留这些来源供以后使用。",Chrome.multiple)
                return
            }
            var next=s.editDraft
            if creating {
                guard !s.editPending, next.at(t.id)==nil else{throw Issue("工程正在更新，请稍后再新建表格")}
                next.tiles.append(t)
                try s.apply(next)
            }else{
                guard next.at(t.id) != nil else{throw Issue("表格已移除")}
                next.edit(t.id){$0=t}
                try s.submitEdit(next,id:t.id)
            }
            saved=t
            NSApp.stopModal()
        }catch{feedback(error.localizedDescription)}
    }
}
extension Studio {
    func configure(_ id:Int,at point:Pt?=nil,from:Int?=nil,cell:Cell?=nil,asFormula:Bool=false,source:Cell?=nil,sources:[Int]=[],operation:Op?=nil){
        stop();inspecting?.close()
        let ids=TableEditor.sourceIDs(from,sources)
        guard ids.count<=ExpressionReader.letters.count else{tell("整表公式最多连接 8 张来源表");return}
        guard ids.allSatisfy({$0 != id && sheet.at($0) != nil}) else{tell("来源表已变化，请重新选择");return}
        if sheet.at(id)?.sampler != nil {tell("请从表格菜单调整取样");return}
        if let t=sheet.at(id),t.inputRole?.discrete==true{editSource(t);return}
        let p=point.map{canvas.placement($0,280)} ?? .zero
        let current=editDraft.at(id)
        if current==nil && editPending {tell("表格正在更新，请稍后再新建");return}
        let t=current ?? Tile(id,operation ?? .input,operation?.name ?? "表格",p.x,p.y,[],3,2)
        let view=TableEditor(self,t,cell:cell,sources:ids)
        if let src=source,let dest=cell{
            do{try view.mapCell(src,to:dest)}catch{tell(error.localizedDescription);return}
        }
        if asFormula {view.role.selectItem(at:view.opList.firstIndex(of:.formula)!);view.reload()}
        let panel=view.makePanel(in:window)
        panel.prepareVerificationModal()
        NSApp.runModal(for:panel);view.cancelSuggestion();panel.orderOut(nil)
        if view.saved != nil {canvas.offsets[id]=nil;if point != nil{canvas.reveal(id)}}
    }
}

private extension NSView {
    // AppKit labels draw at the top of a tall frame. Center their natural
    // line box in the same row as the corresponding field or picker.
    func putCaption(_ label:NSTextField,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat) {
        let line=min(height,ceil(label.cell?.cellSize.height ?? height))
        put(label,x,y+floor((height-line)/2),width,line)
    }
}

// These options live in the ordinary table editor. Reuse its pickers, fields
// and keyboard handling. Only the selected operation contributes to a draft.
final class TensorFields:Form {
    let axis=Form(),windowOptions=Form(),manual=Form(),slice=Form(),batch=Form(),topK=Form()
    let directions=[EditorAxis(),EditorAxis()]
    let padding=[EditorAxis(),EditorAxis(),EditorAxis()]
    let channels=field(""),width=field(""),stride=field(""),dilation=field("")
    let left=field(""),right=field(""),start=field(""),length=field(""),batches=field(""),k=field("")
    let hint=label("",12,muted)
    var byRow:Bool {directions[0].chosen}

    func attach(to editor:TableEditor,initial v:TensorConfig){
        func segment(_ host:Form,_ title:String,_ buttons:[EditorAxis],_ y:CGFloat,_ selected:Int) {
            let options=Form()
            host.putCaption(label(title,13,muted),0,y,72,36)
            host.put(options,76,y,496,36);editor.panelStyle(options)
            let size=492.0/Double(buttons.count)
            for (i,b) in buttons.enumerated() {
                b.chosen=i==selected
                b.setButtonType(.momentaryChange);b.isBordered=false;b.focusRingType = .none
                b.target=editor;b.action=#selector(TableEditor.tensorChoice(_:))
                options.put(b,2+Double(i)*size,2,size-2,32)
            }
        }
        func numeric(_ host:Form,_ boxes:[(NSTextField,String,Int)],_ y:CGFloat=0) {
            let step=584.0/Double(boxes.count)
            for (i,box) in boxes.enumerated() {
                let (input,title,value)=box,x=step*Double(i)
                let w=boxes.count==1 ? 170:step-12
                host.putCaption(label(title,12,muted),x,y,w,20)
                input.stringValue=String(value)
                editor.entry(input,in:host,x,y+24,w,title)
            }
        }
        segment(axis,"方向",directions,0,v.axis == .rows ? 0:1)
        numeric(windowOptions,[(channels,"通道数",v.channels),(width,"窗口宽度",v.width),(stride,"步幅",v.stride),(dilation,"膨胀率",v.dilation)])
        channels.toolTip="每个通道占用等长的连续区段"
        dilation.toolTip="相邻取值的间隔，填 1 表示连续取值"
        stride.toolTip="相邻窗口起点之间的距离"
        segment(windowOptions,"补零",padding,70,v.causal ? 2:(v.left != 0 || v.right != 0 ? 1:0))
        for (button,title) in zip(padding,["不补零","自定义","因果"]){button.title=title}
        padding[2].toolTip="只在左侧补零，窗口不会读取当前位置之后的值"
        numeric(manual,[(left,"左侧补零",v.left),(right,"右侧补零",v.right)])
        numeric(slice,[(start,"起点（从 1 开始）",v.start),(length,"长度",v.length)])
        numeric(topK,[(k,"保留项数 K",v.length)])
        numeric(batch,[(batches,"批次数",v.batches)])
    }
    func arrange(for op:Op)->CGFloat {
        var y:CGFloat=0
        func section(_ view:Form,_ h:CGFloat,_ active:Bool){
            view.isHidden = !active
            if active {put(view,0,y,572,h);y+=h+12}
        }
        let titles:[String]
        switch op {
        case .window:titles=["沿行 · 每列一个样本","沿列 · 每行一个样本"]
        case .concat:titles=["沿行 · 上下拼接","沿列 · 左右拼接"]
        case .topK:titles=["沿行 · 每列取前 K 项","沿列 · 每行取前 K 项"]
        case .slice:titles=["取连续行","取连续列"]
        default:titles=["沿行 · 合为一行","沿列 · 合为一列"]
        }
        for (b,title) in zip(directions,titles){b.title=title;b.setAccessibilityLabel(title)}
        section(axis,36,op.tensorOptions && op != .batchMat)
        section(windowOptions,106,op == .window)
        section(manual,56,op == .window && padding[1].chosen)
        section(topK,56,op == .topK)
        section(slice,56,op == .slice)
        section(batch,56,op == .batchMat)
        put(hint,0,y,572,24)
        return y+24
    }
    func config(for op:Op)throws->TensorConfig? {
        guard op.tensorOptions else{return nil}
        var v=TensorConfig()
        func read(_ f:NSTextField,_ min:Int=1)throws->Int {
            guard let i=Int(f.stringValue.trimmingCharacters(in:.whitespaces)),(min...4096).contains(i)
            else{throw Issue((f.accessibilityLabel() ?? "参数")+" 需填 \(min) 至 4096 的整数")}
            return i
        }
        if op == .batchMat {v.batches=try read(batches);return v}
        v.axis=byRow ? .rows:.columns
        if op == .window {
            v.channels=try read(channels);v.width=try read(width)
            v.stride=try read(stride);v.dilation=try read(dilation)
            v.causal=padding[2].chosen
            if padding[1].chosen {v.left=try read(left,0);v.right=try read(right,0)}
        }else if op == .topK {
            v.length=try read(k)
        }else if op == .slice {
            v.start=try read(start);v.length=try read(length)
        }
        return v
    }
    func note(for t:Tile,source:Shape?)->String {
        let v=t.transform ?? TensorConfig()
        switch t.op {
        case .window:
            let pad=v.causal ? "左补 \(v.padding) 个零  ·  ":""
            guard let source else{return pad+"按通道展开，每个样本独立取窗"}
            let samples=byRow ? source.c:source.r
            return pad+"每个样本 \(t.cols/samples) 个窗口  ·  每个位置按样本排成 \(samples) 列"
        case .concat:return byRow ? "A 在上，B 在下，两表列数相同":"A 在左，B 在右，两表行数相同"
        case .batchMat:return "A 和 B 分别按行等分，每批单独计算 A × B"
        case .broadcast:return "在上方设置目标行列数。只沿长度为 1 的轴复制数值。"
        case .reshape:return "在上方设置目标行列数。按行读取再按行填入，格数保持不变。"
        case .selectMask:return "1 取真值，0 取假值。掩码可用前 K 项掩码或固定的 0/1 输入、目标表。"
        default:return t.tensorRule
        }
    }
}

extension TableEditor {
    fileprivate var usesTensorPanel:Bool {mode.tensor || mode == .sigmoid || mode == .selectMask}
    fileprivate func prepareTensor(){
        guard tensor==nil else{return}
        let fields=TensorFields()
        fields.attach(to:self,initial:original.transform ?? TensorConfig())
        tensor=fields
    }
    @objc fileprivate func tensorChoice(_ sender:EditorAxis) {
        guard let tensor else{return}
        let buttons=tensor.directions.contains(sender) ? tensor.directions:tensor.padding
        for button in buttons {button.chosen=button===sender}
        arrange()
        previewTensor()
    }
    fileprivate func tensorShape(_ t:Tile)throws->Shape?{
        let inputs=t.wires.compactMap{$0}.compactMap{s.plan.shapes[$0]}
        guard inputs.count==t.wires.count,let first=inputs.first else{return nil}
        if t.op.tensor {return try TensorIndex.shape(t,inputs:inputs)}
        if t.op == .selectMask {
            guard inputs.allSatisfy({$0==first}) else{throw Issue("掩码和两个候选表必须同形")}
            guard let id=t.wires[0],let mask=s.sheet.at(id),mask.op == .topK || mask.op == .input || mask.op == .target,
                  mask.sampler==nil,mask.inputRole==nil
            else{throw Issue("掩码应为前 K 项掩码或固定的 0/1 输入、目标表")}
        }
        return first
    }
    // Pure shape preview. Never build the full graph or run Metal on a keystroke.
    fileprivate func previewTensor() {
        guard usesTensorPanel,let tensor else{return}
        if !rows.isEnabled {rows.stringValue="—";cols.stringValue="—"}
        do {
            let t=try candidate()
            let source=s.plan.shapes[ports[0].selectedTag()]
            if !rows.isEnabled && t.wires.allSatisfy({$0.flatMap{s.plan.shapes[$0]} != nil}) {
                rows.stringValue=String(t.rows);cols.stringValue=String(t.cols)
            }
            let text=tensor.note(for:t,source:source)
            metricLabel(tensor.hint,text,numeric:mode == .window || mode == .slice || mode == .topK)
            tensor.hint.toolTip=text
            feedback("")
            submit.isEnabled=true
        }catch{
            tensor.hint.stringValue=""
            tensor.hint.toolTip=nil
            feedback(error.localizedDescription)
            submit.isEnabled=false
        }
    }
}
