import AppKit

struct ProjectSummary:Equatable {
    struct Reading:Equatable {
        let value:Int?,unit:String
        init(_ value:Int?,_ unit:String){self.value=value;self.unit=unit}
        var number:String {value.map(String.init) ?? "—"}
    }
    let readings:[Reading],help:String
    var label:String {readings.map{$0.number+" "+$0.unit}.joined(separator:" · ")}

    static func project(_ sheet:Sheet,_ plan:Plan)->Self {
        // One forward dispatch per complete non-root table, including formulas.
        let operations=plan.sequence.reduce(0){$0+($1.op.root ? 0:1)}
        let total=sheet.tiles.reduce(0){$0+$1.parameterCount}
        let facts="\(sheet.tiles.count) 张表 · "+parameterLabel(total)
        let count=Reading(operations,"次运算")
        let note="一次前向按实际执行的运算表计数，输入、权重、目标和待连线表不计入。"
        if let (blocks,width)=attention(plan){
            return Self(readings:[Reading(blocks,"层"),Reading(width,"维"),count],
                        help:facts+"\n损失支路的因果注意力层数与词向量维度，并联的头只计一层。\n"+note)
        }
        return Self(readings:[Reading(sheet.tiles.count,"张表"),Reading(total,"个参数"),count],help:note)
    }

    // Count serial attention contexts on the supervised path. Several causal
    // masks can feed the same context. Neither tile order nor groups imply depth.
    private static func attention(_ plan:Plan)->(Int,Int)? {
        guard let loss=plan.loss else{return nil}
        let path=plan.sequence.filter{plan.active.contains($0.id)}
        let embeddings=path.filter{$0.op.embedding}
        guard embeddings.count==1,let lookup=embeddings.first,let shape=plan.shapes[lookup.id] else{return nil}
        var depth=[lookup.id:0],heads=[Int:Int](),merged=Set<Int>()
        for tile in path {
            let ids=tile.wires.compactMap{$0}
            let level=ids.compactMap{depth[$0]}.max()
            if tile.op == .causal {
                guard let level,plan.shapes[tile.id]==Shape(shape.c,shape.c) else{return nil}
                heads[tile.id]=level
                continue
            }
            guard let level else{continue}
            let masks=ids.filter{heads[$0] != nil}
            if masks.isEmpty {depth[tile.id]=level;continue}
            guard tile.op == .formula || (tile.op == .mat && masks.first==ids.last),
                  plan.shapes[tile.id]?.c==shape.c,masks.allSatisfy({heads[$0]==level}) else{return nil}
            merged.formUnion(masks)
            depth[tile.id]=level+1
        }
        guard let layers=depth[loss],layers>0,merged.count==heads.count else{return nil}
        return (layers,shape.r)
    }

    static func model(_ folder:ModelDirectory,_ run:ModelRun?)->Self {
        var readings=[Reading(folder.blocks>0 ? folder.blocks:nil,"层"),
                      Reading(folder.width>0 ? folder.width:nil,run==nil ? "维 · 权重":"维")]
        if let run {readings.append(Reading(run.events.count,run.truncated ? "次运算（部分）":"次运算"))}
        return Self(readings:readings,help:folder.summary+"\n"+(run==nil ? "仅显示权重，尚无推理记录。":"运算数取自当前帧的推理记录。"))
    }
}

// Workspace statistics shared by native projects and GGUF sessions.
final class ProjectSummaryView:Overlay {
    private(set) var content:ProjectSummary?
    private var revision:Int?
    private struct Field {
        let number:String,unit:String,box:Rect,caption:Rect
    }
    private var fields=[Field]()
    private var rules=[CGFloat]()
    private var digits=ui(),units=ui()
    var boxes:[Rect]{fields.map(\.box)}
    var preferredWidth:CGFloat {CGFloat(content?.readings.count ?? 0)*84}

    func refresh(_ studio:Studio){
        guard revision != studio.liveRevision else{return}
        revision=studio.liveRevision
        display(studio.sheet.tiles.isEmpty ? nil:.project(studio.sheet,studio.plan))
    }
    func display(_ next:ProjectSummary?){
        guard next != content else{return}
        content=next
        toolTip=next.map{$0.label+"\n"+$0.help}
        setAccessibilityElement(next != nil)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(next?.label)
        setAccessibilityHelp(next?.help)
        (superview as? WorkspaceReadouts)?.place()
        needsDisplay=true
    }

    func prepare() {
        let readings=content?.readings ?? []
        fields.removeAll(keepingCapacity:true)
        rules.removeAll(keepingCapacity:true)
        guard !readings.isEmpty else{return}
        let available=bounds.width>0 ? bounds.width:preferredWidth
        let compact=available<preferredWidth-24
        let gap:CGFloat=compact ? 3:5
        digits = .monospacedDigitSystemFont(ofSize:compact ? 10:11,weight:.semibold)
        units=ui(compact ? 10:11,.medium)
        // Distribute spare room around the real text, so a long parameter
        // count cannot run into the next column. Keep full accessibility labels.
        let widths=readings.map{item in
            max(compact ? 13:16,ceil((item.number as NSString).size(withAttributes:[.font:digits]).width)+(compact ? 6:9))
        }
        func measure(_ unit:String)->CGFloat {
            ceil((unit as NSString).size(withAttributes:[.font:units]).width)
        }
        var labels=readings.map(\.unit)
        let count=CGFloat(readings.count)
        let space=available-widths.reduce(0,+)-count*gap
        if labels.map(measure).reduce(0,+)+count*9>space {
            let short=["张表":"表","个参数":"参数","次运算":"运算","次运算（部分）":"运算(部分)","维 · 权重":"维·权重"]
            labels=labels.map{short[$0] ?? $0}
        }
        let captions=labels.map(measure)
        let padding=max(4,(space-captions.reduce(0,+))/count)
        var x:CGFloat=0
        for (i,item) in readings.enumerated(){
            if i>0{rules.append(round(x))}
            let box=Rect(x:round(x+padding/2),y:0,width:widths[i],height:18)
            let caption=Rect(x:box.maxX+gap,y:0,width:captions[i],height:18)
            fields.append(Field(number:item.number,unit:labels[i],box:box,caption:caption))
            x+=padding+widths[i]+gap+captions[i]
        }
        needsDisplay=true
    }
    override func draw(_ dirtyRect:Rect){
        let natural=(fields.last?.caption.maxX ?? 0)+2
        // Only exceptionally long counts in a narrow dock need extra compression.
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        if natural>bounds.width {
            var t=AffineTransform()
            t.scale(x:bounds.width/natural,y:1)
            (t as NSAffineTransform).concat()
        }
        for x in rules {
            line(Pt(x:x,y:4),Pt(x:x,y:14),C.white.withAlphaComponent(0.12))
        }
        for field in fields {
            Metric.box(field.box)
            txt(field.number,field.box,digits,white,.center)
            txt(field.unit,field.caption,units,muted)
        }
    }
}

// The validation panel owns its dock. Only the monitor moves to avoid it.
// The arrow is the only control which participates in canvas hit testing.
final class WorkspaceReadouts:Overlay {
    private weak var current:ProjectSummaryView?
    private weak var dock:NSView?
    private var detail=false
    private let motion=FoldMotion()
    private var expandedBox=Rect.zero
    private let handleWidth=WorkspaceFloat.arrowCenter*2
    private let height=WorkspaceFloat.barHeight
    private var leading:CGFloat {handleWidth+4}
    private let trailing:CGFloat=12,gap:CGFloat=8
    private let background=Ink()
    private lazy var material=WorkspaceFloat.surface(background)
    private var preferredWidth:CGFloat {
        leading+ResourceLine.lineWidth+trailing+(split ? (current?.preferredWidth ?? 0)+gap:0)
    }
    let toggle=StudioButton(.quiet,"","chevron.left"){}
    private(set) var collapsed=false
    var expansion:CGFloat {motion.progress}
    // Fit uses the resting position, never the temporary offset of an alert.
    // A new sheet can request a fit before its first summary has arrived.
    var fitExclusion:Rect {
        Rect(x:frame.minX,y:WorkspaceFloat.topGap,width:collapsed ? handleWidth:max(frame.width,preferredWidth),height:height)
    }
    private var split:Bool {current?.content != nil}
    override init(frame:Rect){
        super.init(frame:frame)
        wantsLayer=true
        clipsToBounds=true
        layer?.masksToBounds=true
        layer?.cornerRadius=WorkspaceFloat.radius
        background.passThrough=true
        background.render={ [weak self] bounds in
            WorkspaceFloat.paintSurface(bounds)
            self?.drawDividers(in:bounds)
        }
        addSubview(material)
        toggle.highlightsContainerSegment=true
        addSubview(toggle)
        toggle.actionBlock={ [weak self] in
            guard let self else{return}
            self.setCollapsed(!self.collapsed)
        }
        updateToggle()
    }
    required init?(coder:NSCoder){fatalError()}
    func setCollapsed(_ value:Bool,animated:Bool=true){
        collapsed=value
        updateToggle()
        motion.setExpanded(!value,in:self,animated:animated){[weak self] in self?.reveal()}
    }
    // Anchor the handle and clip the rows at their final column widths.
    // Intermediate frames never trigger text fitting or dock placement.
    private func reveal(){
        guard let root=superview as? Root,let current else{return}
        let t=expansion
        var visible=expandedBox
        visible.size.width=handleWidth+(expandedBox.width-handleWidth)*t
        if frame != visible {
            frame=visible
            material.frame=bounds
            // The handle stays fixed as the bar's right corners slide over it.
            toggle.needsDisplay=true
        }
        let summary=root.studio.resources.summary
        current.alphaValue=t
        summary.alphaValue=t
        current.isHidden = !split || t==0
        summary.isHidden=t==0
        background.needsDisplay=true
    }
    private func updateToggle(){
        toggle.icon=collapsed ? "chevron.right":"chevron.left"
        toggle.toolTip=collapsed ? "展开工程统计与系统资源":"收起工程统计与系统资源"
        toggle.setAccessibilityLabel(toggle.toolTip)
        toggle.setAccessibilityRole(.button)
        needsDisplay=true
    }
    override func hitTest(_ point:Pt)->NSView?{
        guard !isHidden,let parent=superview else{return nil}
        let local=convert(point,from:parent)
        return toggle.frame.contains(local) ? toggle:nil
    }
    private func drawDividers(in bounds:Rect){
        guard expansion>0 else{return}
        let rule=C.white.withAlphaComponent(0.11*expansion)
        line(Pt(x:handleWidth,y:12),Pt(x:handleWidth,y:bounds.maxY-12),rule)
        if split,let current {
            let x=current.frame.maxX+gap/2
            line(Pt(x:x,y:11),Pt(x:x,y:bounds.height-11),C.white.withAlphaComponent(0.23*expansion))
        }
    }
    func install(_ stats:ProjectSummaryView){
        guard let root=superview as? Root else{return}
        current?.isHidden=true
        current?.removeFromSuperview()
        current=stats
        addSubview(stats)
        let summary=root.studio.resources.summary
        if summary.superview !== self {addSubview(summary)}
        place()
    }
    func syncDetail(_ showing:Bool){
        guard showing != detail else{return}
        detail=showing
        place()
    }
    private func watch(_ panel:NSView?){
        guard dock !== panel else{return}
        if let dock{NotificationCenter.default.removeObserver(self,name:NSView.frameDidChangeNotification,object:dock)}
        dock=panel
        if let panel {
            panel.postsFrameChangedNotifications=true
            NotificationCenter.default.addObserver(self,selector:#selector(dockMoved(_:)),name:NSView.frameDidChangeNotification,object:panel)
        }
    }
    @objc private func dockMoved(_ notification:Notification){place()}
    func place(){
        guard let root=superview as? Root,let current else{return}
        let resources=root.studio.resources
        let show=split
        watch((root.modelValidation ?? root.validation)?.host)
        let inset=WorkspaceFloat.edge
        let full=root.bounds.width-2*inset
        let desired=preferredWidth
        var box=Rect(x:inset,y:root.top+(detail ? 56:WorkspaceFloat.topGap),width:min(desired,full),height:height)
        func avoidNotice(){
            if !root.notice.isHidden,box.intersects(root.notice.frame){box.origin.y=root.notice.frame.maxY+8}
        }
        avoidNotice()
        if let dock,!dock.isHidden,box.intersects(dock.frame){
            let right=dock.frame.maxX+12
            let leftSpace=dock.frame.minX-12-inset
            let rightSpace=root.bounds.maxX-inset-right
            let room=max(leftSpace,rightSpace)
            if room>=min(desired,444) {
                box.origin.x=rightSpace>leftSpace ? right:inset
                box.size.width=min(desired,room)
            }else{
                // A detached panel can temporarily straddle the centre while dragging.
                box.origin.y=dock.frame.maxY+8
            }
            avoidNotice()
        }
        expandedBox=box
        reveal()
        toggle.frame=Rect(x:0,y:0,width:handleWidth,height:height)
        let span=box.width-leading-trailing
        let extra=show ? current.preferredWidth+gap:0
        let resourceWidth=min(ResourceLine.lineWidth,max(248,round(span*ResourceLine.lineWidth/(ResourceLine.lineWidth+extra))))
        if show {
            current.frame=Rect(x:leading,y:(height-18)/2,width:span-resourceWidth-gap,height:18)
            current.prepare()
        }else{current.frame = .zero}
        resources.summary.frame=Rect(x:box.width-trailing-resourceWidth,y:(height-20)/2,width:resourceWidth,height:20)
        resources.fitReadout()
    }
}
