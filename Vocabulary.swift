import AppKit

private struct VocabularyBinding: Equatable {
    let input:Int
    let weights:Int
    let shape:Shape
    let byRow:Bool

    init?(_ studio:Studio,_ source:TokenSource) {
        guard let lookup=studio.plan.sequence.first(where: { tile in
            guard tile.op.embedding,tile.wires.count==2,let input=tile.wires[1],
                  let ids=studio.frame.values[input],ids.count==source.ids.count,
                  let weights=tile.wires[0],let shape=studio.plan.shapes[weights],
                  (tile.op == .lookupRows ? shape.r:shape.c)==source.words.count else{return false}
            return zip(ids,source.ids).allSatisfy{$0==Float($1)}
        }),let input=lookup.wires[1],let weights=lookup.wires[0],let shape=studio.plan.shapes[weights] else{return nil}
        self.input=input;self.weights=weights;self.shape=shape;byRow=lookup.op == .lookupRows
    }
    func weight(_ token:Int)->Cell {
        Cell(weights,byRow ? token*shape.c:token)
    }
}

private final class VocabularyRow:Overlay {
    var columns=[String]()
    var sequence=false
    var selected=false
    static func drawFields(_ fields:[String],in rect:Rect,sequence:Bool,heading:Bool=false,selected:Bool=false){
        let width=rect.width
        let widths:[CGFloat]=sequence
            ? [52,(width-130)/2,78,(width-130)/2]
            : [60,width-60-min(124,width*0.43),min(124,width*0.43)]
        var x=rect.minX
        for (index,value) in fields.enumerated() {
            let column=Rect(x:x,y:rect.minY,width:widths[index],height:rect.height)
            let numeric=index==0 || (sequence && index==2)
            let font=heading ? ui(11,.semibold):numeric ? mono(11,true):ui(index==1 ? 13:11,index==1 ? .semibold:.medium)
            let ink=selected ? white:heading ? muted:index==1 ? white:numeric ? Chrome.link:muted
            txt(value,column.insetBy(dx:4,dy:0),font,ink,.center)
            x+=widths[index]
        }
    }
    override func draw(_ dirty:Rect){
        let r=bounds.insetBy(dx:1,dy:1)
        if selected {roundBox(r,7,Chrome.pausedAction,Chrome.focus.withAlphaComponent(0.55),0.7)}
        else {line(Pt(x:10,y:r.maxY),Pt(x:r.maxX-10,y:r.maxY),C.white.withAlphaComponent(0.06),0.7)}
        Self.drawFields(columns,in:bounds,sequence:sequence,selected:selected)
    }
}

private final class VocabularyView:DarkView,NSTableViewDataSource,NSTableViewDelegate,NSTextFieldDelegate {
    private weak var studio:Studio?
    private var source:TokenSource
    private var link:VocabularyBinding?
    private var revision:Int
    private var project:String
    private let dictionary=NSTableView(),sequence=NSTableView()
    private let wordsScroll=NSScrollView(),tokensScroll=NSScrollView()
    private let search=NSSearchField(), input=field("")
    private let reset=Tool("还原","arrow.counterclockwise"){}
    private let toInput=Tool("","scope"){},toWeights=Tool("","scope"){}
    private let sourceName=label("",13,white)
    private var visibleIDs=[Int](),ids=[Int](),selected:Int?,position:Int?
    private var errorText:String?
    private var updating=false
    private var preview:Bool {input.stringValue != source.text}
    private var side:CGFloat {min(382,max(274,floor(bounds.width*0.365)))}
    private var body:Rect {Rect(x:side+20,y:0,width:bounds.width-side-40,height:bounds.height)}
    private var headY:CGFloat {source.isDual ? 147:103}
    private func title(_ id:Int)->String {
        source.words.indices.contains(id) ? source.words[id]:"—"
    }

    private func configure(_ table:NSTableView,_ scroll:NSScrollView,_ name:String){
        let column=NSTableColumn(identifier:.init(name))
        column.resizingMask = .autoresizingMask;table.addTableColumn(column)
        table.headerView=nil;table.rowHeight=32;table.intercellSpacing = .zero
        table.style = .plain;table.selectionHighlightStyle = .none;table.backgroundColor = .clear
        table.allowsMultipleSelection=false;table.focusRingType = .none
        table.setAccessibilityLabel(name)
        table.delegate=self;table.dataSource=self;table.target=self
        table.doubleAction=#selector(doubleClick(_:))
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.drawsBackground=false;scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets=false;scroll.documentView=table
    }
    init(_ s:Studio){
        studio=s;source=TokenSource(s.sheet)
        project=s.liveProject;revision=s.liveRevision
        super.init(frame:Rect(x:0,y:0,width:960,height:650))
        configure(dictionary,wordsScroll,"词库")
        configure(sequence,tokensScroll,"词序")
        search.placeholderString="搜索词号或词";search.sendsSearchStringImmediately=true
        search.target=self;search.action=#selector(searchChanged)
        input.font=ui(14);input.delegate=self
        input.usesSingleLineMode=true;input.cell?.isScrollable=true
        input.focusRingType = .none;input.isBezeled=false;input.drawsBackground=false
        input.setAccessibilityLabel("分词预览")
        reset.font=ui(12,.medium)
        reset.actionBlock={ [weak self] in self?.restore() }
        toInput.actionBlock={ [weak self] in self?.locate(input:true) }
        toWeights.actionBlock={ [weak self] in self?.locate(input:false) }
        toWeights.bezelColor=Chrome.action
        for button in [toInput,toWeights] {
            button.font=ui(12,.medium)
            button.imagePosition = .imageLeading
            button.lineBreakMode = .byTruncatingTail
        }
        load(nil)
    }
    required init?(coder:NSCoder){fatalError()}

    private func load(_ requested:Int?){
        guard let s=studio else{return}
        link=VocabularyBinding(s,source)
        sourceName.stringValue=source.title;sourceName.toolTip=source.title
        input.isEnabled = !source.words.isEmpty;search.isEnabled=input.isEnabled
        input.stringValue=source.text;search.stringValue=""
        ids=source.ids;visibleIDs=Array(source.words.indices)
        errorText=nil;reset.isEnabled=false
        let match=requested.flatMap{source.words.indices.contains($0) ? $0:nil}
        select(match ?? ids.first ?? visibleIDs.first,reload:true)
        needsLayout=true
    }
    func refresh(_ requested:Int?=nil,opening:Bool=false){
        guard let s=studio else{return}
        if project != s.liveProject || revision != s.liveRevision || opening {
            let next=TokenSource(s.sheet)
            let changed=opening || project != s.liveProject || next.words != source.words || next.ids != source.ids ||
                next.targets != source.targets || next.text != source.text || next.title != source.title ||
                next.isOriginal != source.isOriginal || VocabularyBinding(s,next) != link
            revision=s.liveRevision;project=s.liveProject
            guard changed else{return}
            source=next;load(requested)
        }
    }
    private func select(_ token:Int?,at index:Int?=nil,reload:Bool=false) {
        selected=token
        position=index ?? token.flatMap{ids.firstIndex(of:$0)}
        updating=true
        defer{updating=false}
        for table in [dictionary,sequence] {
            if reload {table.reloadData()}
            let row=table===sequence ? position:token.flatMap{visibleIDs.firstIndex(of:$0)}
            if let row, row>=0,row<table.numberOfRows {
                table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
                table.scrollRowToVisible(row)
            }else{table.deselectAll(nil)}
            let range=table.rows(in:table.visibleRect)
            for i in range.location..<NSMaxRange(range) {
                guard let cell=table.view(atColumn:0,row:i,makeIfNecessary:false) as? VocabularyRow else {continue}
                cell.selected=i==row;cell.needsDisplay=true
            }
        }
        toInput.isHidden=true;toWeights.isHidden=true
        if let link,let token,source.words.indices.contains(token){
            if let position, !preview,source.ids.indices.contains(position),source.ids[position]==token {
                toInput.isHidden=false
                toInput.title="前文 · 第 \(position+1) 列"
                toInput.setAccessibilityLabel(toInput.title)
            }
            toWeights.isHidden=false
            toWeights.title="嵌入 · 第 \(token+1) "+(link.byRow ? "行":"列")
            toWeights.setAccessibilityLabel(toWeights.title)
        }
        needsDisplay=true
    }
    @objc private func doubleClick(_ table:NSTableView){
        guard table.clickedRow>=0 else{return}
        locate(input:table===sequence && !preview)
    }
    private func locate(input:Bool) {
        guard let s=studio else{return}
        let token=selected,index=position,oldProject=project
        refresh()
        guard project==oldProject,let token,token==selected,source.words.indices.contains(token),let link else{return}
        let cell:Cell
        if input {
            guard !preview,let index,source.ids.indices.contains(index),source.ids[index]==token else{return}
            cell=Cell(link.input,index)
        } else {cell=link.weight(token)}
        guard let shape=s.plan.shapes[cell.id],(0..<shape.count).contains(cell.i) else{return}
        s.window.presentStudioWindow()
        s.canvas.locate(cell)
    }
    @objc private func searchChanged(){
        let text=search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        if text.isEmpty {visibleIDs=Array(source.words.indices)}
        else {
            let exact=Int(text)
            visibleIDs=source.words.indices.filter{source.words[$0].localizedCaseInsensitiveContains(text) || $0==exact}
            if let exact,let index=visibleIDs.firstIndex(of:exact),index>0 {
                visibleIDs.remove(at:index);visibleIDs.insert(exact,at:0)
            }
        }
        select(text.isEmpty ? (selected ?? ids.first ?? visibleIDs.first):visibleIDs.first,reload:true)
    }
    private func restore(){
        input.stringValue=source.text
        updateSequence()
    }
    func controlTextDidChange(_ notification:Notification){
        if (input.currentEditor() as? NSTextView)?.hasMarkedText()==true{return}
        updateSequence()
    }
    private func updateSequence(){
        reset.isEnabled=preview;errorText=nil
        do { ids=preview ? try source.parse(input.stringValue):source.ids }
        catch {ids=[];errorText=error.localizedDescription}
        search.stringValue="";visibleIDs=Array(source.words.indices)
        select(ids.first,reload:true)
    }
    func numberOfRows(in tableView:NSTableView)->Int {tableView===sequence ? ids.count:visibleIDs.count}
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView?{
        let order=tableView===sequence,values=order ? ids:visibleIDs
        guard values.indices.contains(row) else{return nil}
        let token=values[row],key=NSUserInterfaceItemIdentifier("word")
        let item=tableView.makeView(withIdentifier:key,owner:self) as? VocabularyRow ?? VocabularyRow(frame:.zero)
        item.identifier=key
        item.sequence=order
        if order {
            let next=preview ? (row+1<ids.count ? ids[row+1]:nil):(source.targets.indices.contains(row) ? source.targets[row]:nil)
            item.columns=[String(row+1),title(token),String(token),next.map{title($0)+"  ·  "+String($0)} ?? "—"]
        } else {item.columns=[String(token),title(token),source.group(token)]}
        item.selected=order ? position==row:selected==token
        item.toolTip=item.columns.joined(separator:"  ·  ")
        item.setAccessibilityElement(true);item.setAccessibilityLabel(item.toolTip)
        item.needsDisplay=true
        return item
    }
    func tableViewSelectionDidChange(_ notification:Notification){
        guard !updating,let table=notification.object as? NSTableView else{return}
        let row=table.selectedRow
        if table===sequence,ids.indices.contains(row) {
            let token=ids[row]
            let hidden = !visibleIDs.contains(token)
            if hidden{search.stringValue="";visibleIDs=Array(source.words.indices)}
            select(token,at:row,reload:hidden)
        } else if table===dictionary,visibleIDs.indices.contains(row) { select(visibleIDs[row]) }
    }
    override func layout(){
        super.layout()
        let b=body
        put(search,16,48,side-32,28)
        put(wordsScroll,11,112,side-22,bounds.height-126)
        put(sourceName,b.minX,47,b.width,23)
        put(reset,b.maxX-84,headY-3,84,28)
        put(input,b.minX+12,headY+38,b.width-24,21)
        let tableHeight=bounds.height-headY-202
        let rowHeight=min(32,max(26,floor(tableHeight/5)))
        if sequence.rowHeight != rowHeight {sequence.rowHeight=rowHeight}
        put(tokensScroll,b.minX,headY+114,b.width,tableHeight)
        for scroll in [wordsScroll,tokensScroll] {
            guard let table=scroll.documentView as? NSTableView else{continue}
            table.frame.size.width=scroll.contentSize.width
            table.tableColumns.first?.width=scroll.contentSize.width
        }
        let w=min(166,(b.width-94)/2)
        put(toWeights,b.maxX-w,b.maxY-57,w,34)
        put(toInput,b.maxX-w*2-8,b.maxY-57,w,34)
    }
    override func draw(_ rect:Rect){
        super.draw(rect)
        let b=body
        color(0x222222).setFill();Rect(x:0,y:0,width:side,height:b.height).fill()
        line(Pt(x:side,y:0),Pt(x:side,y:b.height),color(0x393939))
        txt("词库",Rect(x:18,y:14,width:76,height:24),ui(16,.semibold))
        metricText("\(visibleIDs.count) / \(source.words.count)",Rect(x:93,y:15,width:side-111,height:22),mono(12),muted,.right)
        func headers(_ fields:[String],_ scroll:NSScrollView,_ sequence:Bool){
            let area=Rect(x:scroll.frame.minX,y:scroll.frame.minY-30,width:scroll.frame.width,height:27)
            roundBox(area,7,color(0x353535))
            VocabularyRow.drawFields(fields,in:area,sequence:sequence,heading:true)
        }
        headers(["词号","词","来源"],wordsScroll,false)
        headers(["词位","分词","词号","右移目标"],tokensScroll,true)
        txt("词表来源",Rect(x:b.minX,y:14,width:136,height:24),ui(16,.semibold))
        metricText("\(source.words.count) 词",Rect(x:b.maxX-174,y:16,width:174,height:22),ui(12,.medium),Chrome.link,.right)
        if source.isDual {
            let w=(b.width-16)/3
            for (n,part) in [("0 – 29","30"),("30 – 511","482"),("512 – 4095","3,584")].enumerated(){
                let card=Rect(x:b.minX+CGFloat(n)*(w+8),y:79,width:w,height:54)
                roundBox(card,11,Chrome.panel)
                txt(part.0,Rect(x:card.minX+12,y:card.minY+5,width:w-24,height:18),mono(11),muted)
                txt(source.group([0,30,512][n]),Rect(x:card.minX+12,y:card.minY+23,width:54,height:23),ui(11,.medium),white)
                metricText(part.1,Rect(x:card.minX+61,y:card.minY+23,width:w-73,height:23),mono(w<146 ? 12:15,true),Chrome.link,.right)
            }
        }
        let provenance=preview ? "分词预览":source.isOriginal ? "原文":"按词号重建"
        txt(provenance,Rect(x:b.minX,y:headY,width:b.width-94,height:22),ui(13,.semibold))
        roundBox(Rect(x:b.minX,y:headY+30,width:b.width,height:37),9,color(0x262626),input.currentEditor()==nil ? color(0x484848):Chrome.focus)
        if visibleIDs.isEmpty {txt(source.words.isEmpty ? "无词库":"无匹配词",Rect(x:14,y:136,width:side-28,height:24),ui(13),muted,.center)}
        if ids.isEmpty {txt(errorText ?? "无词序",Rect(x:b.minX,y:headY+136,width:b.width,height:24),ui(12),muted,.center)}
        line(Pt(x:b.minX,y:b.maxY-76),Pt(x:b.maxX,y:b.maxY-76),color(0x3c3c3c))
        if let token=selected {
            let end=toInput.isHidden ? (toWeights.isHidden ? b.maxX:toWeights.frame.minX-10):toInput.frame.minX-10
            let w=end-b.minX
            let font=ui(14,.semibold),id=String(token)
            let titleWidth=max(0,min(ceil((title(token) as NSString).size(withAttributes:[.font:font]).width)+2,w-metricWidth(id,font)-6))
            txt(title(token),Rect(x:b.minX,y:b.maxY-62,width:titleWidth,height:23),font)
            metricText(id,Rect(x:b.minX+titleWidth+6,y:b.maxY-62,width:w-titleWidth-6,height:23),font)
            txt(source.group(token),Rect(x:b.minX,y:b.maxY-37,width:w,height:18),ui(11,.medium),Chrome.link)
        }
    }
}

extension Studio {
    func showVocabulary(_ token:Int?=nil){
        if let panel=vocabularyWindow,let view=panel.contentView as? VocabularyView {
            view.refresh(token,opening:true)
            if panel.isMiniaturized {panel.deminiaturize(nil)}
            panel.presentStudioWindow();return
        }
        let area=window.screen?.visibleFrame.size ?? NSSize(width:1024,height:760)
        let panel=NSWindow(contentRect:Rect(x:0,y:0,width:min(960,area.width-30),height:min(650,area.height-72)),
                           styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false;panel.appearance=NSAppearance(named:.darkAqua)
        panel.title="词库来源";panel.titlebarSeparatorStyle = .none
        panel.contentMinSize=NSSize(width:716,height:488)
        panel.backgroundColor=Chrome.background
        let view=VocabularyView(self)
        panel.contentView=view
        panel.center();vocabularyWindow=panel
        view.refresh(token,opening:true)
        panel.presentStudioWindow()
    }
    func syncVocabulary(){
        guard let panel=vocabularyWindow,panel.isVisible else{return}
        (panel.contentView as? VocabularyView)?.refresh()
    }
}
