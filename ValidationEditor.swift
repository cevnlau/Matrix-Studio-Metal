import AppKit

final class ValidationEditor:Overlay,NSTextFieldDelegate {
    private let titles=["输入表","输出表","目标表","数据","行标签","指标","图表"]
    let menus=(0..<7).map{_ in NSPopUpButton(frame:.zero,pullsDown:false)}
    private let pages=NSSegmentedControl(labels:["表格绑定","固定样本","算式读数"],trackingMode:.selectOne,target:nil,action:nil)
    let sampleInput=field(""),sampleTarget=field("")
    let equationMode=NSSegmentedControl(labels:["关闭","数值","分类"],trackingMode:.selectOne,target:nil,action:nil)
    let operatorFields=["0","1","2","3"].map{field($0)}
    let outputFields=["1","1","2",""].map{field($0)}
    private let operatorLabels=["加","减","乘","除"],outputLabels=["答案","商","余数","无效"]
    private let shapes:[Int:Shape]
    private var pending=false,hadInput=false
    private let error=label("",11,Chrome.multiple)
    var commit:((ValidationSpec?)throws->Void)?
    var cancel:(()->Void)?
    private lazy var applyButton=StudioButton(.primary,"应用"){[weak self] in self?.submit()}
    private lazy var cancelButton=StudioButton(.secondary,"取消"){[weak self] in self?.cancel?()}
    private lazy var autoButton=StudioButton(.quiet,"恢复自动"){[weak self] in self?.submit(automatic:true)}
    init(_ sheet:Sheet,_ plan:Plan){
        shapes=plan.shapes
        super.init(frame:.zero)
        let graph=sheet.textGraph
        let saved=sheet.validationBinding?.spec
        let loss=plan.loss.flatMap(sheet.at)
        let inputs=sheet.tiles.filter{$0.op == .input && $0.inputRole != .text && $0.inputRole != .vocabulary}
        let outputs=sheet.tiles.filter{!$0.op.loss && $0.op != .target && $0.op != .weight && $0.op != .input && plan.shapes[$0.id] != nil && $0.id != graph?.labels.id}
        let targets=sheet.tiles.filter{$0.op == .target || $0.id==graph?.labels.id}
        func tables(_ i:Int,_ tiles:[Tile],_ id:Int?){
            let menu=menus[i]
            if i==2 || tiles.isEmpty {menu.addItem(withTitle:i==2 ? "无":"—");menu.lastItem?.tag = -1}
            for t in tiles {
                let item=NSMenuItem(title:sheet.displayName(t),action:nil,keyEquivalent:"")
                item.tag=t.id;menu.menu?.addItem(item)
            }
            if let id,!menu.selectItem(withTag:id) {
                menu.addItem(withTitle:"重新选择");menu.lastItem?.tag = -2
                menu.selectItem(withTag:-2)
            }
        }
        tables(0,inputs,saved?.input ?? graph?.input.id)
        tables(1,outputs,saved?.output ?? graph?.probabilities.id ?? loss?.wires.first.flatMap{$0})
        tables(2,targets,saved != nil ? saved?.target:graph?.labels.id ?? targets.first?.id)
        let spec=saved ?? ValidationSpec(input:0,output:0,view:graph==nil ? .bars:.probability,
            metric:graph != nil ? .accuracy:loss?.op == .mse ? .mse:.none,
            labels:graph==nil ? .rows:.words,source:sheet.lossState?.sample==nil ? .training:.validation)
        let items=[["训练样本","验证样本"],ValidationSpec.Labels.allCases.map(\.title),
                   ValidationSpec.Metric.allCases.map(\.title),ValidationSpec.View.allCases.map(\.title)]
        let selected=[spec.source == .training ? "训练样本":"验证样本",spec.labels.title,spec.metric.title,spec.view.title]
        for i in 0..<4{
            menus[i+3].addItems(withTitles:items[i]);menus[i+3].selectItem(withTitle:selected[i])
        }
        for (i,m) in menus.enumerated(){
            m.controlSize = .small;m.font=ui(12);m.setAccessibilityLabel(titles[i]);addSubview(m)
        }
        for b in [autoButton,applyButton,cancelButton]{b.font=ui(12,.medium);addSubview(b)}
        for picker in [pages,equationMode] {
            picker.segmentStyle = .rounded;picker.segmentDistribution = .fillEqually
            picker.font=ui(12,.medium);picker.selectedSegmentBezelColor=Chrome.action
            picker.target=self;picker.action=#selector(changed);addSubview(picker)
        }
        pages.setAccessibilityLabel("验证设置");pages.selectedSegment=0
        equationMode.setAccessibilityLabel("算式读数方式");equationMode.selectedSegment=0
        if let config=spec.arithmetic {
            equationMode.selectedSegment=config.mode == .classes ? 2:1
            for (f,v) in zip(operatorFields,config.operators) {f.stringValue=String(v)}
            let fields=[config.answer,config.quotient,config.remainder]
            for (f,v) in zip(outputFields,fields){f.stringValue=String(v)}
            outputFields[3].stringValue=config.invalid.map{String($0)} ?? ""
        }
        sampleInput.stringValue=spec.sampleValues?.map{String($0)}.joined(separator:" ") ?? ""
        sampleTarget.stringValue=spec.sampleTargets?.map{String($0)}.joined(separator:" ") ?? ""
        hadInput = !sampleInput.stringValue.isEmpty
        sampleInput.delegate=self
        outputFields[3].placeholderString="可选"
        let names=["固定输入","固定目标"]+operatorLabels.map{$0+"法编号"}+outputLabels.map{$0+"输出项"}
        for (f,name) in zip(fields,names){
            f.setAccessibilityLabel(name);f.toolTip=name
            f.controlSize = .small;f.font=mono(12)
            f.maximumNumberOfLines=1;f.cell?.usesSingleLineMode=true;f.cell?.isScrollable=true
            if f !== sampleInput && f !== sampleTarget {f.alignment = .center}
            addSubview(f)
        }
        for i in [0,2,5] {menus[i].target=self;menus[i].action=#selector(changed)}
        outputFields[3].toolTip="独立的无效标记项，读数达到 0.5 时判为无效"
        menus[3].toolTip="打开验证浮窗时默认选中的数据源"
        addSubview(error)
        changed()
    }
    required init?(coder:NSCoder){fatalError()}
    private var fields:[NSTextField] {[sampleInput,sampleTarget]+operatorFields+outputFields}
    private var page:Int {pages.selectedSegment}
    func showPage(_ index:Int){
        guard (0...2).contains(index),!pending else{return}
        pages.selectedSegment=index;changed()
    }
    @objc private func changed(){
        let arithmetic=equationMode.selectedSegment != 0
        for (index,menu) in menus.enumerated() {
            menu.isHidden=page != 0 && !(page==1 && index==3)
        }
        sampleInput.isHidden=page != 1;sampleTarget.isHidden=page != 1
        sampleInput.placeholderString=arithmetic ? "左数  右数  运算编号":"按行填写，用空格分隔"
        let compare=ValidationSpec.Metric.allCases[menus[5].indexOfSelectedItem] != .none
        sampleTarget.placeholderString=compare ? "使用固定输入时需填写对应目标":"可选，用空格分隔"
        equationMode.isHidden=page != 2
        for f in operatorFields+outputFields {f.isHidden=page != 2 || !arithmetic}
        needsLayout=true;needsDisplay=true
    }
    func controlTextDidChange(_ obj:Notification){
        let filled = !sampleInput.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        if filled && !hadInput {menus[3].selectItem(at:1)}
        hadInput=filled
    }
    func presentError(_ text:String){
        error.stringValue=text;error.toolTip=text.isEmpty ? nil:text
        error.textColor=Chrome.multiple
    }
    func setPending(_ pending:Bool){
        self.pending=pending
        for menu in menus {menu.isEnabled = !pending}
        for f in fields {f.isEnabled = !pending}
        pages.isEnabled = !pending;equationMode.isEnabled = !pending
        applyButton.isEnabled = !pending;autoButton.isEnabled = !pending
        if pending {
            error.textColor=muted;error.stringValue="正在验证…";error.toolTip=nil
        }else if error.stringValue=="正在验证…" {presentError("")}
    }
    private func values(_ f:NSTextField,_ title:String)throws->[Float]?{
        let parts=f.stringValue.split{$0.isWhitespace || ",，、;；".contains($0)}
        if parts.isEmpty {return nil}
        return try parts.map{
            guard let value=Float($0),value.isFinite else{
                showPage(1);throw Issue(title+"请填写有效数字")
            }
            return value
        }
    }
    private func arithmetic()throws->ArithmeticReadout?{
        guard equationMode.selectedSegment != 0 else{return nil}
        func numbers(_ fields:[NSTextField],positive:Bool)throws->[Int]{
            try fields.map{
                guard let n=Int($0.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),!positive || n>0 else{
                    showPage(2)
                    throw Issue(positive ? "输出项需为从 1 开始的整数":"运算编号需为整数")
                }
                return n
            }
        }
        let operators=try numbers(operatorFields,positive:false)
        let hasInvalid = !outputFields[3].stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        let indices=try numbers(Array(outputFields.prefix(hasInvalid ? 4:3)),positive:true)
        return ArithmeticReadout(operators:operators,answer:indices[0],quotient:indices[1],remainder:indices[2],
                                 invalid:hasInvalid ? indices[3]:nil,mode:equationMode.selectedSegment==1 ? .values:.classes)
    }
    func submit(automatic:Bool=false){
        guard !pending else{return}
        presentError("")
        do {
            if automatic {try commit?(nil);return}
            if menus.prefix(3).contains(where:{$0.selectedTag() == -2}) {
                showPage(0);throw Issue("原表已变化，请重新选择")
            }
            let t=menus[2].selectedTag()
            var spec=ValidationSpec(input:menus[0].selectedTag(),output:menus[1].selectedTag(),target:t<0 ? nil:t,
                view:ValidationSpec.View.allCases[menus[6].indexOfSelectedItem],
                metric:ValidationSpec.Metric.allCases[menus[5].indexOfSelectedItem],
                labels:ValidationSpec.Labels.allCases[menus[4].indexOfSelectedItem],
                source:menus[3].indexOfSelectedItem==0 ? .training:.validation)
            spec.sampleValues=try values(sampleInput,"固定输入")
            spec.sampleTargets=try values(sampleTarget,"固定目标")
            spec.arithmetic=try arithmetic()
            try commit?(spec)
        }catch {presentError(error.localizedDescription)}
    }
    private var pitch:CGFloat{min(34,max(24,(bounds.height-94)/7))}
    private var spacing:CGFloat{min(1,max(0,(bounds.height-262)/84))}
    private var inputY:CGFloat {68+spacing*15}
    private var targetY:CGFloat {inputY+55+spacing*19}
    private func mappingY(_ group:Int)->CGFloat {67+spacing*15+CGFloat(group)*(57+spacing*17)}
    override func layout(){
        super.layout()
        let w=bounds.width
        put(pages,14,0,w-28,30)
        for (i,m) in menus.enumerated(){
            let row=page==1 ? 0:i
            put(m,79,35+CGFloat(row)*pitch+(pitch-24)/2,w-95,24)
        }
        put(sampleInput,18,inputY+21,w-36,28)
        put(sampleTarget,18,targetY+21,w-36,28)
        put(equationMode,16,35,w-32,27)
        for (row,items) in [operatorFields,outputFields].enumerated(){
            let dx=(w-30)/4
            for (col,f) in items.enumerated(){put(f,18+CGFloat(col)*dx,mappingY(row)+21,dx-6,28)}
        }
        let y=bounds.height-37
        put(error,18,y-20,w-36,18)
        put(autoButton,10,y,82,30);put(cancelButton,w-174,y,72,30);put(applyButton,w-94,y,76,30)
    }
    override func draw(_ rect:Rect){
        let w=bounds.width
        if page==0 || page==1 {
            for (i,name) in titles.enumerated() where !menus[i].isHidden {
                let y=35+CGFloat(page==1 ? 0:i)*pitch
                txt(page==1 ? "默认显示":name,Rect(x:18,y:y,width:59,height:pitch),ui(12,.medium),muted)
            }
        }
        if page==1 {
            txt("固定输入",Rect(x:18,y:inputY,width:78,height:19),ui(12,.medium))
            if let shape=shapes[menus[0].selectedTag()] {
                metricText(shape.info,Rect(x:100,y:inputY,width:w-118,height:19),mono(11),muted,.right)
            }
            txt("固定目标",Rect(x:18,y:targetY,width:w-36,height:19),ui(12,.medium))
            txt("输入留空时沿用训练设置中的验证样本",Rect(x:18,y:targetY+52+spacing*8,width:w-36,height:20),ui(11),muted)
        }else if page==2 {
            if equationMode.selectedSegment==0 {
                txt("启用后按左数、右数和运算编号读取算式",Rect(x:16,y:82,width:w-32,height:22),ui(12),muted,.center)
                return
            }
            for (row,items) in [operatorLabels,outputLabels].enumerated(){
                let dx=(w-30)/4
                for (col,item) in items.enumerated(){
                    let text=row==0 ? item+"法编号":item+"项"
                    txt(text,Rect(x:18+CGFloat(col)*dx,y:mappingY(row),width:dx-6,height:19),ui(11,.medium),muted,.center)
                }
            }
            let hint=equationMode.selectedSegment==1 ? "输出按行排列，项号从 1 开始":"输出按列取最高分，列从 1 开始，类别从 0 开始"
            metricText(hint,Rect(x:18,y:mappingY(1)+52+spacing*8,width:w-36,height:20),ui(11),muted)
        }
    }
}
