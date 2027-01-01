import AppKit

private enum OLED {
    static let label=color(0xb2b2b2)
    static let digits=color(0xd7d7d7)
    static let missing=color(0x949494)

    // Matte graphite with a narrow, neutral edge light below the caption line.
    static func draw(_ bounds:Rect) {
        let screen=NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:11,yRadius:11)
        color(0x202020).setFill();screen.fill()
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.saveGState()
        screen.addClip()
        let edge=CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB)!,
                            colors:[color(0x202020).cgColor,color(0x292929).cgColor,color(0x414141).cgColor] as CFArray,
                            locations:[0,0.77,1])!
        ctx.drawLinearGradient(edge,start:Pt(x:0,y:bounds.maxY-9),end:Pt(x:0,y:bounds.maxY),options:[])
        ctx.restoreGState()
        color(0x515151).setStroke()
        screen.lineWidth=0.6
        screen.stroke()
    }
    static func number(_ value:String,_ maxWidth:CGFloat,_ size:CGFloat)->NSFont {
        var pt=size
        while pt>9 {
            let f=NSFont.monospacedDigitSystemFont(ofSize:pt,weight:.semibold)
            if metricWidth(value,f)<=maxWidth{return f}
            pt-=0.5
        }
        return NSFont.monospacedDigitSystemFont(ofSize:pt,weight:.semibold)
    }
}

private func lossFields(_ box:Rect,_ point:LossPoint?,_ goal:Float?,training:String){
    let width=box.width/3
    let items:[(String,Float?,C)]=[(training,point?.train,LossChart.trainColor),("验证",point?.validation,LossChart.validationColor),("目标",goal,LossChart.goalColor)]
    for (i,item) in items.enumerated(){
        let x=box.minX+(CGFloat(i)*width).rounded()
        let h:CGFloat=21
        let r=Rect(x:x+13,y:box.minY,width:width-14,height:h)
        let radius:CGFloat=3.5
        if i<2 {roundBox(Rect(x:x,y:r.midY-radius,width:radius*2,height:radius*2),radius,item.2)}
        else {
            for offset:CGFloat in [0,5]{line(Pt(x:x+offset,y:r.midY),Pt(x:x+offset+3,y:r.midY),item.2,2)}
        }
        txt(item.0+" Loss",r,ui(13,.medium),muted)
        let val=item.1.map{String($0)} ?? "—"
        metricText(val,Rect(x:x,y:r.maxY,width:width-8,height:box.height-h),OLED.number(val,width-8,20),item.1==nil ? muted:white)
    }
}

// The canvas previews the next batch, while the step and sample totals count
// committed updates only. Changing the preview must never advance either.
final class BatchProgress:NSPopUpButton {
    private unowned let studio:Studio
    private var unit=""
    private var ordinals=[Int]()
    private var losses=[Float]()
    private var summaries=[String]()
    init(_ studio:Studio){
        self.studio=studio
        super.init(frame:.zero,pullsDown:false)
        isBordered=false;isHidden=true;autoenablesItems=false
        target=self;action = #selector(choose)
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func choose(){
        guard !studio.busy,!studio.running,!studio.editPending,
              ordinals.indices.contains(indexOfSelectedItem),ordinals==studio.sheet.batchOrdinals
        else{sync();return}
        do{try studio.showBatchSample(indexOfSelectedItem)}
        catch{sync();studio.tell(error.localizedDescription)}
    }
    func sync(){
        let sheet=studio.sheet
        let shown=sheet.batchSize>1 || sheet.sampleCursor != sheet.step
        if shown==isHidden {isHidden = !shown;superview?.needsLayout=true}
        guard shown else{return}
        let index=sheet.batchIndex
        let kind=sheet.multiMask ? "空位":"样本"
        let paused = !studio.busy && !studio.running && !studio.editPending
        // While training the published frame already has the pending batch width.
        // Resolving ordinals again would rescan the mask and all segment groups.
        let values=studio.frame.batchLosses
        let samples=paused || values.isEmpty ? sheet.batchOrdinals:[]
        let count=values.isEmpty ? samples.count:values.count
        if paused {
            if ordinals != samples || unit != kind || losses != values {
                unit=kind;ordinals=samples;losses=values
                removeAllItems()
                for (i,n) in samples.enumerated(){
                    let loss=values.indices.contains(i) ? "    ·    Loss "+num(values[i]):""
                    addItem(withTitle:"\(kind) \(i+1)    ·    有效样本 \(n+1)"+loss)
                }
                setAccessibilityLabel("查看待训批次中的"+kind)
            }
            if samples.indices.contains(index),indexOfSelectedItem != index {selectItem(at:index)}
        }
        isEnabled = paused && count>1 && ordinals.count==count
        // A ragged segment can contain fewer valid masked positions anywhere.
        let batch=sheet.multiMask ? "待遮":count<sheet.batchSize ? "尾批":"待训"
        let total="已训 \(sheet.sampleCursor)"
        let selected="\(kind) \(index+1) / \(count)"
        let status="\(batch) \(count) / \(sheet.batchSize)"
        let suffix=" 个"+kind
        summaries=[
            "\(status)  ·  \(total)\(suffix)  ·  \(selected)",
            "\(batch) \(count)  ·  \(total)  ·  \(selected)",
            "\(batch) \(count)  ·  \(total)\(suffix)",
            "\(batch) \(count)  ·  \(total)"
        ]
        let hint=sheet.multiMask ? "同段多空，按实际空位平均 Loss 和梯度":"独立样本，按实际样本数平均 Loss 和梯度"
        let ordinal=paused && ordinals.indices.contains(index) ? "，有效样本 \(ordinals[index]+1)":""
        var details="\(status)，\(total)\(suffix)，当前\(selected)"+ordinal
        if let prior=sheet.batch,prior.last>0,let mean=prior.lastMean {
            details+="\n上次更新 \(prior.last)\(suffix)，平均 Loss "+num(mean)
        }
        let help=details+"\n"+hint+(count>1 ? "\n暂停时可切换"+kind:"")
        if toolTip != help {toolTip=help}
        setAccessibilityValue(details);setAccessibilityHelp(hint)
        needsDisplay=true
    }
    override func draw(_ dirty:Rect){
        guard let short=summaries.last else{return}
        let width=bounds.width-(isEnabled ? 18:0)
        let font=ui(metricWidth(short,ui(11,.medium))>width ? 10:11,.medium)
        let text=summaries.first{metricWidth($0,font)<=width} ?? short
        metricText(text,Rect(x:0,y:0,width:width,height:bounds.height),font,isHighlighted ? white:muted)
        if isEnabled {
            EditorPicker.arrows?.draw(in:Rect(x:min(width,metricWidth(text,font))+5,y:bounds.midY-5,width:10,height:10),
                                      from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
    }
}

final class LossStrip:Overlay {
    unowned let studio:Studio
    let preview=LossChart(full:false)
    private(set) var hasSeries=false
    var sparkWidth:CGFloat {hasSeries && bounds.width>=420 ? bounds.width-356:0}
    init(_ s:Studio){
        studio=s;super.init(frame:.zero);addSubview(preview)
        toolTip="Loss 曲线 · ⌘L"
        setAccessibilityElement(true);setAccessibilityRole(.button);setAccessibilityLabel("Loss 曲线")
    }
    required init?(coder:NSCoder){fatalError()}
    override func accessibilityPerformPress()->Bool{studio.showLoss();return true}
    override func layout(){
        super.layout()
        preview.isHidden=sparkWidth==0
        preview.frame=Rect(x:8,y:4,width:max(0,sparkWidth-7),height:bounds.height-9)
    }
    func sync(){
        let state=studio.sheet.lossState
        let hasPreview=(state?.points.count ?? 0)>1
        if hasPreview != hasSeries {hasSeries=hasPreview;needsLayout=true;superview?.needsLayout=true}
        let point=state?.current
        let values=[point?.train,point?.validation,state?.goal].map{$0.map{num($0)} ?? "—"}
        let sheet=studio.sheet
        let plan=sheet.schedule.map{"，第 \($0.round) / \($0.rounds) 轮，计划已完成 \($0.completed) / \($0.total) 步"} ?? ""
        let measure=sheet.batchSize>1 ? (sheet.multiMask ? "空位平均":"批次平均"):"训练"
        let progress="优化步数 \(sheet.step)\(plan)，\(measure) Loss \(values[0])，验证 \(values[1])，目标 \(values[2])"
        setAccessibilityValue(progress)
        let help=sheet.batchSize>1 ? progress+"\nLoss 曲线 · ⌘L":"Loss 曲线 · ⌘L"
        if toolTip != help {toolTip=help}
        preview.display(state?.points ?? [],goal:state?.goal,through:studio.sheet.step)
        needsDisplay=true
    }
    override func resetCursorRects(){addCursorRect(bounds,cursor:.pointingHand)}
    override func mouseDown(with event:NSEvent){studio.showLoss()}
    override func draw(_ dirty:Rect) {
        let s=studio
        let schedule=s.sheet.schedule
        let status:String
        if let schedule, schedule.completed==schedule.total && !s.running {status="已完成"}
        else if let schedule,s.running || schedule.completed>0 {status="第 "+String(schedule.round)+" 轮"}
        else{status=s.sheet.batchSize>1 ? "优化步数":s.running ? "训练中":s.busy ? "计算中":"步数"}
        OLED.draw(bounds)
        let state=s.sheet.lossState
        let labels=[status,s.sheet.batchSize>1 ? "平均 Loss":"训练 Loss","验证 Loss","目标 Loss"]
        let values=[String(s.sheet.step),state?.current.map{num($0.train)},state?.current?.validation.map{num($0)},state?.goal.map{num($0)}]
        let contrast=NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let rule=C.white.withAlphaComponent(contrast ? 0.52:0.19)
        let scale=window?.backingScaleFactor ?? 2
        let boxes=fieldFrames()
        // Center the framed value, 2 pt gap and caption as a single 32 pt block.
        let rowTop=bounds.midY-16
        for i in boxes.indices {
            let r=boxes[i],width=r.width-6
            if i>0 {
                let x=floor(r.minX*scale)/scale
                rule.setFill()
                Rect(x:x,y:bounds.midY-7,width:1/scale,height:14).fill()
            }
            let value=values[i] ?? "—"
            metricText(value,Rect(x:r.minX+3,y:rowTop,width:width,height:18),
                OLED.number(value,width,15.5),values[i]==nil ? OLED.missing:(contrast ? .white:OLED.digits),.center)
            let caption=ui(10.5,.medium)
            let font=metricWidth(labels[i],caption)<=width
                ? caption:NSFont.systemFont(ofSize:10,weight:.medium,width:.condensed)
            let title=metricWidth(labels[i],font)<=width ? labels[i]:labels[i].replacingOccurrences(of:" ",with:"")
            metricText(title,Rect(x:r.minX+3,y:rowTop+20,width:width,height:12),font,contrast ? white:OLED.label,.center)
        }
    }
    func fieldFrames()->[Rect] {
        let w=bounds.width-sparkWidth
        let step=min(70,max(54,w-160))
        let field=(w-step-4)/3
        var boxes=[Rect(x:sparkWidth,y:0,width:step,height:bounds.height)]
        var left=sparkWidth+step
        for _ in 0..<3 {
            boxes.append(Rect(x:left,y:0,width:field,height:bounds.height))
            left+=field
        }
        return boxes
    }
}

final class LossReadout:Overlay {
    unowned let studio:Studio
    let plot=LossChart(full:true)
    var probe:LossPoint? {plot.selection}
    private var projectID:String
    private let rangePicker=NSSegmentedControl(labels:["全程","近 1000 步"],trackingMode:.selectOne,target:nil,action:nil)
    private let zoomOut=StudioButton(.quiet,"","minus.magnifyingglass"){}
    private let zoomIn=StudioButton(.quiet,"","plus.magnifyingglass"){}
    init(_ s:Studio){
        studio=s;projectID=s.liveProject
        super.init(frame:Rect(x:0,y:0,width:716,height:440))
        rangePicker.target=self;rangePicker.action=#selector(changeRange)
        rangePicker.segmentStyle = .rounded
        rangePicker.setAccessibilityLabel("Loss 时间范围")
        rangePicker.setWidth(62,forSegment:0)
        rangePicker.setWidth(102,forSegment:1)
        rangePicker.toolTip="查看完整历史，或跟随最近 1000 步"
        put(rangePicker,18,80,170,30)
        zoomOut.actionBlock={[weak self] in self?.plot.zoom(by:0.5)}
        zoomIn.actionBlock={[weak self] in self?.plot.zoom(by:2)}
        zoomOut.setAccessibilityLabel("缩小");zoomOut.toolTip="缩小"
        zoomIn.setAccessibilityLabel("放大");zoomIn.toolTip="放大"
        put(zoomOut,626,79,32,32);put(zoomIn,664,79,32,32)
        put(plot,20,122,676,298)
        plot.onProbe={[weak self] _ in self?.needsDisplay=true}
        plot.onViewport={[weak self] in self?.updateControls()}
        sync()
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func changeRange(){
        if rangePicker.selectedSegment==1 {plot.showRecent()} else {plot.showAll()}
    }
    private func updateControls(){
        switch plot.viewport {
        case .all:rangePicker.selectedSegment=0
        case .recent:rangePicker.selectedSegment=1
        case .fixed:rangePicker.selectedSegment = -1
        }
        let end=plot.recordedThrough ?? 0
        let span=plot.visibleSteps.map{$0.upperBound-$0.lowerBound} ?? 0
        zoomOut.isEnabled=span<end
        zoomIn.isEnabled=span>1
        rangePicker.isEnabled=end>0
        needsDisplay=true
    }
    func sync(){
        if projectID != studio.liveProject {
            projectID=studio.liveProject
            plot.showAll()
        }
        let state=studio.sheet.lossState
        plot.display(state?.points ?? [],goal:state?.goal,through:studio.sheet.step)
    }
    private func summary(){
        let p=plot.samples
        guard let range=plot.visibleSteps else{return}
        let active=plot.hoverStep ?? range.upperBound
        let changes=p.boundaries
        let next=lossSearch(changes.count){changes[$0].step<=active}
        let status=Rect(x:206,y:82,width:407,height:26)
        if plot.hoverStep != nil && plot.selection==nil {
            let gaps=plot.missing
            let index=lossSearch(gaps.count){gaps[$0].upperBound<=active}
            if index<gaps.count {
                let gap=gaps[index]
                metricText("第 \(gap.lowerBound)–\(gap.upperBound-1) 步无记录",status,ui(12,.medium),muted)
                return
            }
        }
        let missing=plot.missing.count
        let gaps=missing>0 ? "  ·  \(missing) 处缺口":""
        if plot.hoverStep==nil,let pending=studio.sheet.lossState?.pending {
            metricText(pending+"  ·  下步开始新分段"+gaps,status,ui(12,.medium),LossChart.boundaryColor)
        }else if next>0 {
            let boundary=changes[next-1]
            let text="第 \(boundary.step) 步  ·  "+boundary.reason+gaps
            metricText(text,status,ui(12,.medium),LossChart.boundaryColor)
        }else{
            let text="\(p.count) 条记录"+gaps+(changes.isEmpty ? "":"  ·  \(changes.count) 次变更")
            metricText(text,status,ui(12,.medium),muted)
        }
    }
    override func draw(_ dirty:Rect){
        color(0x242424).setFill();bounds.fill()
        let state=studio.sheet.lossState
        let hovered=plot.hoverStep != nil
        let point=hovered ? probe:state?.current
        let caption=hovered ? "查看步数":state?.preview != nil ? "当前预览":"当前步数"
        txt(caption,Rect(x:22,y:14,width:110,height:21),ui(13,.medium),muted)
        let step=String(plot.hoverStep ?? studio.sheet.step)
        metricText(step,Rect(x:22,y:35,width:122,height:32),OLED.number(step,122,19),white)
        let currentBatch=studio.sheet.batchSize>1 && !hovered
        lossFields(Rect(x:147,y:14,width:550,height:53),point,state?.goal,
                   training:currentBatch ? (studio.sheet.multiMask ? "空位平均":"批次平均"):"训练")
        summary()
    }
}

extension Studio {
    func showLoss(){
        if let panel=lossWindow {
            (panel.contentView as? LossReadout)?.sync()
            panel.presentStudioWindow();return
        }
        let view=LossReadout(self)
        let panel=NSPanel(contentRect:view.bounds,styleMask:[.titled,.closable,.utilityWindow],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false;panel.title="Loss 曲线"
        panel.contentView=view;panel.becomesKeyOnlyIfNeeded=false
        panel.isFloatingPanel=true;panel.hidesOnDeactivate=true
        let center=window.frame
        panel.setFrameOrigin(Pt(x:center.midX-panel.frame.width/2,y:center.midY-panel.frame.height/2))
        lossWindow=panel
        panel.presentStudioWindow()
    }
}
