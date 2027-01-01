import AppKit
import UniformTypeIdentifiers
let studioVersion=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.6.37"
class Studio:NSObject,NSWindowDelegate {
    let engine:MetalEngine
    let editPipeline=EditPipeline()
    var trainingStatus:TrainingStatus?
    lazy var resources=ResourceStatus(device:engine.device)
    lazy var viewer=CorpusViewer()
    lazy var assistant=LocalAssistant(self)
    var vocabularyWindow:NSWindow?
    var sd:SDSession?
    var liveProject=UUID().uuidString {
        didSet{if liveProject != oldValue {sd?.dispose();sd=nil}}
    }
    var liveRevision=0
    private var stepping=false
    var sheet=Sheet.demo(0){didSet{if !stepping {liveRevision &+= 1}}}
    private(set) var plotFrame:UInt64=0
    weak var feed:TableFeed?
    var plan=Plan(),frame=Frame(),prior:Frame?
    var changes=[Int:[Float]](),peaks=[Int:Float](),badges=[Int:TraceBadge]()
    var history=[Sheet](),future=[Sheet]()
    var historyIDs=[String](),futureIDs=[String]()
    // Indices on the combined undo/redo timeline. Branch and evict together.
    private var arrangementSteps=Set<Int>()
    var updateRate:Float?
    var running=false,busy=false,generation=0
    private var lastTrainingPaint=0.0
    private var runStart=0.0
    private(set) var runStats=[String:Double]()
    var showsTraffic=false
    weak var validationItem:MenuItem?
    weak var flowItem:MenuItem?
    var flowCache:(revision:Int,traffic:WireTraffic)?
    var modeItems=[DisplayMode:MenuItem]()
    private(set) var mode:DisplayMode = .change
    var showChange:Bool {mode == .change}
    var heat:Bool {mode == .gradient}
    var inverse:Bool {mode == .recovery}
    func chooseMode(_ next:DisplayMode){
        guard mode != next else{return}
        inspecting?.close()
        mode=next
        for (m,item) in modeItems {item.state=m == mode ? .on:.off}
        updateBadges()
        refresh()
        assistant.modeChanged()
    }
    // The frame is an explicit selection target. Selecting all its cards is
    // still a card-only selection, even in a one-member group.
    var selectedPlots=Set<UUID>()
    var selectedGroups=Set<Int>()
    var selectedTiles=Set<Int>(){didSet{selectedGroups.removeAll()}}
    var activeGroup:Int? {
        get {
            guard selectedGroups.count==1,let id=selectedGroups.first,
                  let g=sheet.groups?.first(where:{$0.id==id}),Set(g.members)==selectedTiles else{return nil}
            return id
        }
        set {selectedGroups=newValue.map{[$0]} ?? []}
    }
    var localRecovery=true
    var recoveryMap=RecoveryMap()
    var selected:Cell?{didSet{
        if inverse,oldValue != selected {
            if let k=oldValue{badgeForSelection(k.id)}
            if let k=selected{badgeForSelection(k.id)}
        }
    }}
    var focus:Int?,parents=Set<Cell>(),children=Set<Cell>()
    var highlightedIndices=[Int:[Int]]()
    var trainStarted=false
    private(set) var operationFeedback=false
    var note="" {
        didSet{
            guard operationFeedback else{return}
            operationFeedback=false
            root.notice.dismiss()
            root.archive.toolTip=root.archive.stringValue
            root.archive.setAccessibilityHelp(nil)
        }
    }
    var pendingInspector:PendingInspector?
    var lossWindow:NSPanel?
    var inspecting:DetailPresentation?
    weak var windowGroup:ProjectWindows?
    var windowIndex=0
    var openedSource:(String,URL)?
    var window:NSWindow!
    lazy var root=Root(studio:self)
    private var wordList:[String]=[]
    private var cachedTitle=""
    var wordListTitle:String {
        if wordList != sheet.words {wordList=sheet.words;cachedTitle=TokenSource(sheet).title}
        return cachedTitle
    }
    var canvas:Canvas{root.canvas}
    let testing=CommandLine.arguments.contains("--verify")
    private(set) var hasWorkspace=false
    var canAutosave:Bool{hasWorkspace && welcome==nil}
    var welcome:WelcomeOverlay?
    var didChooseProject:(()->Void)?
    var modelModeChanged:(()->Void)?
    lazy var recents=RecentProjects(directory:savedURL.deletingLastPathComponent(),preferences:testing ? nil:.standard)
    let projectChanges=ProjectChanges()
    var savedURL:URL {
        if testing,let url=projectChanges.testRecovery {return url}
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("MSM Personal/Workspace/最近画布.msm")}
    static func recentURL(in directory:URL)->URL? {
        for ext in ["msm","json"] {
            let url=directory.appendingPathComponent("最近画布."+ext)
            if FileManager.default.fileExists(atPath:url.path){return url}
        }
        return nil
    }
    init(_ e:MetalEngine){engine=e;super.init()}
    func start(choosing:Bool?=nil)throws {
        NSApp.appearance=NSAppearance(named:.darkAqua)
        window=StudioWindow(contentRect:Rect(x:0,y:0,width:1410,height:904),styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.title="Matrix Studio Metal "+studioVersion+" · "+windowDisplayName;window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent=true;window.titleVisibility = .hidden
        window.toolbarStyle = .unified;window.backgroundColor=Chrome.background
        let toolbar=NSToolbar(identifier:"MSMHeader")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization=false
        window.toolbar=toolbar
        window.minSize=NSSize(width:820,height:580);window.delegate=self;window.isReleasedWhenClosed=false
        if let screen=NSScreen.main?.visibleFrame {window.setContentSize(NSSize(width:min(1410,screen.width-24),height:min(900,screen.height-70)))}
        window.contentView=root
        resources.install()
        window.center();window.makeFirstResponder(canvas)
        // The welcome overlay owns the decision. Do not read or replace a recovery
        // file, even if the user quits without selecting an actual project.
        let showChoice=choosing ?? !testing
        try apply(Sheet.demo(showChoice ? 3:0),keep:false,compare:false)
        if showChoice { welcome=WelcomeOverlay(self) }
        hasWorkspace=true
        root.layoutSubtreeIfNeeded();canvas.fit()
    }
    func refresh(){trainingStatus?.sync();root.sync();pendingInspector?.sync();canvas.needsDisplay=true}
    func tell(_ s:String){
        note=s
        if let welcome{welcome.panel.notice.stringValue=s}
        else if !s.isEmpty,root.modelView==nil{
            operationFeedback=true
            root.notice.show(s)
            // Keep the complete feedback accessible after its transient view
            // fades. The CLI also reads note when an operation fails.
            root.archive.toolTip=root.archive.stringValue+"\n"+s
            root.archive.setAccessibilityHelp(s)
        }
        refresh()
    }
    func clearSelection(){inspecting?.close();selected=nil;selectedTiles=[];selectedPlots=[];focus=nil;parents=[];children=[];highlightedIndices.removeAll()}
    func remember(arranging:Bool=false){
        if feed != nil{return} // Model layout history cannot be replayed as a training Sheet.
        if historyIDs.count != history.count {historyIDs=Array(repeating:"",count:history.count);arrangementSteps=[]}
        arrangementSteps=arrangementSteps.filter{$0<history.count}
        if arranging{arrangementSteps.insert(history.count)}
        history.append(sheet);historyIDs.append(liveProject)
        if history.count>30 {
            history.removeFirst();historyIDs.removeFirst()
            arrangementSteps=Set(arrangementSteps.compactMap{$0>0 ? $0-1:nil})
        }
        future=[];futureIDs=[]
    }
    func update(_ s:Sheet,_ p:Plan,_ f:Frame,_ compare:Bool,rate:Float?=nil,edit:EditEvaluation?=nil){
        guard !editPending else{return}
        if rate==nil || !trainStarted {runStats.removeAll()}
        let paintAt=ProcessInfo.processInfo.systemUptime
        let paint = !running || rate==nil || !trainStarted || paintAt-lastTrainingPaint>=1.0/30
        if paint {lastTrainingPaint=paintAt}
        let refreshTrace=inverse && !running && (rate != nil || !compare || sheet.step != s.step ||
            sheet.inputText != s.inputText || !sheet.sameExperiment(as:s))
        updateRate=rate
        prior=compare ? frame:nil
        if !compare {vocabularyWindow?.close()}
        var next=s
        if rate != nil {
            next.plots=sheet.plots
            next.validationBinding=sheet.validationBinding
            // An in-flight Metal step must not undo view changes made on the main thread.
            for i in next.tiles.indices where sheet.tiles.indices.contains(i) && sheet.tiles[i].id==next.tiles[i].id {
                let old=sheet.tiles[i]
                if next.tiles[i].viewW != old.viewW || next.tiles[i].viewH != old.viewH || next.tiles[i].axesFlipped != old.axesFlipped {
                    next.tiles[i].viewW=old.viewW;next.tiles[i].viewH=old.viewH;next.tiles[i].axesFlipped=old.axesFlipped
                }
            }
        }
        stepping=rate != nil;sheet=next;stepping=false
        plotFrame &+= 1
        plan=p;frame=f;changes.removeAll();peaks.removeAll()
        if edit != nil || p.sequence.contains(where:{$0.sampler != nil}){
            flowCache=nil
            if let cell=selected,let d=p.shapes[cell.id]{refreshLinks(cell,d)}
        }
        if rate==nil{syncVocabulary()}
        if let edit {
            changes=edit.changes;peaks=edit.peaks
        }else if let old=prior {
            for (id,a) in f.values {
                if let b=old.values[id],b.count==a.count {
                    let ds=zip(a,b).map(-);changes[id]=ds
                    peaks[id]=ds.reduce(0){max($0,abs($1))}
                }
            }
        }
        // Commit every frame, including loss history and CLI readouts. Coalesce
        // expensive canvas/controls work while training. stop() always flushes.
        guard paint else{return}
        updateBadges()
        if refreshTrace {assistant.scheduleTrace()}
        refresh()
    }
    func apply(_ s:Sheet,keep:Bool=true,compare:Bool=true,changingInterval:Bool=false,confirmSwitch:Bool=false)throws {
        guard !editPending || (!compare && !confirmSwitch) else{throw Issue("表格正在更新，请稍后重试")}
        let baseline=keep && compare && !changingInterval ? sheet:nil
        let evaluated=try EditEvaluation.evaluate(s,engine:engine,against:baseline)
        let (s,p,f)=(evaluated.sheet,evaluated.plan,evaluated.frame)
        if confirmSwitch && !confirmChanges(closing:false) {throw CancellationError()}
        stop()
        if keep && welcome==nil {remember()};if let id=canvas.detail,s.at(id)==nil{canvas.detail=nil}
        if !compare {
            editPipeline.cancel()
            assistant.viewer?.close()
            liveProject=UUID().uuidString
            projectChanges.closed=false
            projectChanges.recovery=nil
            projectChanges.saved=projectChanges.saved.filter{historyIDs.contains($0.key) || futureIDs.contains($0.key)}
            projectChanges.documents=projectChanges.documents.filter{projectChanges.saved[$0.key] != nil}
        }
        clearSelection();note=""
        update(s,p,f,compare)
        if !compare {completeChoice()}
    }
    func modify(_ f:(inout Sheet)->Void){
        stop()
        var next=sheet;f(&next)
        do{try apply(next)}catch{tell(error.localizedDescription);NSSound.beep()}
    }
    func undo(_ redo:Bool=false){
        if editPending {
            if !redo {editPipeline.cancel();note="";refresh()}
            return
        }
        if feed != nil {
            if canvas.s===self {canvas.undoModelArrangement(redo)}
            return
        }
        stop()
        let before=sheet
        guard let s=redo ? future.last:history.last else{return}
        let priorProject=liveProject
        let restored=(redo ? futureIDs.last:historyIDs.last) ?? ""
        let positionOnly=arrangementSteps.contains(history.count-(redo ? 0:1)) && priorProject==restored
        let layout=positionOnly ? before.usingPositions(of:s):nil
        do{
            if let layout {sheet=layout}
            else{try apply(s,keep:false)}
            if redo {future.removeLast();_ = futureIDs.popLast();history.append(before);historyIDs.append(priorProject)}
            else{history.removeLast();_ = historyIDs.popLast();future.append(before);futureIDs.append(priorProject)}
            liveProject=restored.isEmpty ? UUID().uuidString:restored
            if let saved=projectChanges.saved[liveProject] {sheet.archiveName=saved.archiveName}
            if layout != nil,canvas.s===self {canvas.showArrangement()}
            else{refresh()}
        }catch{tell(error.localizedDescription)}
    }
    func stop(persist:Bool=true){
        canvas.pulses.stop()
        if running||busy {
            generation+=1;running=false;busy=false
            if inverse {updateBadges();assistant.scheduleTrace()}
            refresh();if persist{autosave()}
        }
    }
    func train(_ continuous:Bool){
        guard !editPending else{tell("表格正在更新，请完成后再训练");return}
        if running||busy {stop();return}
        guard plan.ready else {tell("先把权重表连到损失节点。");return}
        canvas.pulses.stop()
        inspecting?.close();note="";running=continuous;generation+=1;trainStarted=false
        if inverse {assistant.suspendTrace()}
        if inverse && running{updateBadges()}
        lastTrainingPaint=0
        runStart=ProcessInfo.processInfo.systemUptime
        runStats=[:]
        iterate(generation)
    }
    func iterate(_ g:Int){
        guard generation==g else{return}
        let old=sheet,p=plan,snap=frame,e=engine
        let capture=root.validation?.readsSample == true
        busy=true
        if !trainStarted {refresh()}
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let result=Result{try e.trainingStep(old,p,previous:snap,captureValidation:capture)}
            DispatchQueue.main.async{[weak self] in
                guard let self=self,self.generation==g else{return}
                self.busy=false
                switch result {
                case .failure(let error):self.stop();self.tell(error.localizedDescription)
                case .success(let pair):
                    if !self.trainStarted {self.remember();self.trainStarted=true}
                    var next=pair.0
                    if self.running {next.schedule?.advance()}
                    let finished=self.running && next.schedule.map{$0.completed==$0.total} == true
                    if finished {self.running=false;self.canvas.pulses.stop()}
                    else if !self.running {self.canvas.pulses.single()}
                    self.update(next,p,pair.1,true,rate:old.rate)
                    if finished || next.step%100==0 {self.autosave()}
                    self.runStats["steps",default:0]+=1
                    self.runStats["samples",default:0]+=Double(max(1,snap.batchLosses.count))
                    self.runStats["elapsedMs"]=(ProcessInfo.processInfo.systemUptime-self.runStart)*1000
                    for (name,value) in pair.1.timing {self.runStats[name,default:0]+=value}
                    // Only queue the next dependent update once this one commits.
                    // Drawing the last snapshot can now overlap the next GPU pass.
                    if self.running {self.iterate(g)}
                }
            }
        }
    }
    func add(_ op:Op,_ pt:Pt,from:Int?=nil,to:(Int,Int)?=nil) {
        let id=sheet.next
        let pt=canvas.placement(pt,op == .mat && from != nil ? 580:260)
        var t=Tile(id,op,op.name,pt.x,pt.y,[],3,2)
        if let src=from,!op.root {
            t.wires[op == .mat ? 1:0]=src
            if op == .mat,let dim=plan.shapes[src] {
                guard let r=askNumber("设置投影维度",hint:"输入 \(dim.info)，新权重有 \(dim.r) 列。填 0 则等待接入已有权重。",value:min(dim.r+1,4096),zero:true) else{return}
                if r>0 {
                    guard r*dim.r<=2_000_000 else{tell("单表上限 200 万格");return}
                    let w=Tile(id,.weight,"投影权重",pt.x,pt.y+315,[],r,dim.r)
                    t=Tile(id+1,.mat,op.name,pt.x,pt.y,[id,src])
                    modify{$0.tiles += [w,t]};if sheet.at(t.id) != nil{canvas.fit()};return
                }
            }
        }
        modify{s in
            s.tiles.append(t)
            if let (node,port)=to {s.edit(node){$0.wires[port]=id}}
        }
        if sheet.at(id) != nil {canvas.reveal(id)}
    }
    func connect(_ a:Int,_ b:Int,_ slot:Int){
        guard let dest=sheet.at(b),slot>=0,slot<dest.wires.count else{return}
        if a==b {tell("不能连接自己");return}
        if dest.wires[slot]==a{return}
        modify{$0.edit(b){$0.wires[slot]=a}}
    }
    func remove(_ id:Int){remove([id])}
    func remove(_ ids:Set<Int>,plots:Set<UUID>=[]){
        guard !ids.isEmpty else{
            if !plots.isEmpty {editPlots{$0.removeAll{plots.contains($0.id)}}}
            return
        }
        modify{s in
            if !plots.isEmpty {
                s.plots?.removeAll{plots.contains($0.id)}
                if s.plots?.isEmpty==true {s.plots=nil}
            }
            s.detachPlots(ids)
            s.tiles.removeAll{ids.contains($0.id)}
            s.pruneGroups(removing:ids)
            for i in s.tiles.indices{
                s.tiles[i].wires=s.tiles[i].wires.map{$0.flatMap{ids.contains($0) ? nil:$0}}
                s.tiles[i].remapReserved{ids.contains($0) ? nil:$0}
            }
        }
    }
    func editCell(_ cell:Cell) {
        if sheet.at(cell.id)?.sampler != nil {tell("请修改来源表或解除取样");return}
        if let t=sheet.at(cell.id),t.inputRole?.discrete==true { editSource(t);return }
        guard let t=editDraft.at(cell.id),t.op.root,t.data.indices.contains(cell.i) else {
            tell("计算结果由上游决定。双击输入表、目标表或权重表可改值。");return
        }
        let position="第 \(cell.i/t.cols+1) 行 · 第 \(cell.i%t.cols+1) 列"
        let project=liveProject
        _=promptValue(title:sheet.displayName(t),subtitle:position,initial:String(t.data[cell.i]),numeric:true){ [self] raw in
            // The preceding edit can finish while the modal is open. Accept the
            // same target and value in the same document even after that commit.
            var next=editDraft
            guard project==liveProject,let current=next.at(cell.id),
                  current.op==t.op,current.rows==t.rows,current.cols==t.cols,
                  current.data.indices.contains(cell.i),current.data[cell.i]==t.data[cell.i]
            else{throw Issue("工程已更改")}
            guard let value=Float(raw),value.isFinite else{throw Issue("数值无效")}
            guard value != t.data[cell.i] else{return}
            next.edit(cell.id){$0.data[cell.i]=value}
            try submitEdit(next,id:cell.id)
        }
    }
    func load(_ url:URL)throws->Sheet {
        let s=try MSMArchive.read(url)
        _=try s.plan();return s
    }
    func write(_ url:URL)throws {
        try checkSaveDestination(url)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try MSMArchive.write(sheet,to:url,verify:false)
    }
    func saveChecked(_ url:URL)throws {
        try checkSaveDestination(url)
        guard !editPending else{throw Issue("表格正在更新，请完成后再保存")}
        var snapshot=sheet
        snapshot.archiveName=url.lastPathComponent
        try MSMArchive.write(snapshot,to:url)
        sheet.archiveName=snapshot.archiveName
        markSaved(at:url)
        recents.record(url)
        refresh()
    }
    private func saveDestination()->URL? {
        if testing {return projectChanges.testDestination?()}
        let dialog=NSSavePanel();dialog.allowedContentTypes=[MSMArchive.fileType]
        dialog.allowsOtherFileTypes=false;dialog.isExtensionHidden=false
        dialog.title="另存为"
        if let original=projectChanges.documents[liveProject]?.url{
            dialog.directoryURL=original.deletingLastPathComponent()
        }
        dialog.nameFieldStringValue=MSMArchive.suggestedName(sheet)
        return dialog.runModal() == .OK ? dialog.url:nil
    }
    @discardableResult func save(asCopy:Bool=false)->Bool {
        guard !editPending else{tell("表格正在更新，请完成后再保存");return false}
        stop()
        let wasReviewing=projectChanges.reviewing
        projectChanges.reviewing=true
        defer{projectChanges.reviewing=wasReviewing}
        let current=asCopy ? nil:projectChanges.documents[liveProject]?.target
        if let url=current ?? saveDestination(){
            do{
                try saveChecked(url)
                autosave()
                let count=sheet.tiles.filter{$0.op == .weight}.reduce(0){$0+$1.data.count}
                tell("已保存第 "+String(sheet.step)+" 步 · "+String(count)+" 个权重 · "+url.lastPathComponent)
                return true
            }catch{tell(error.localizedDescription)}
        }
        return false
    }
    func open(){
        let dialog=NSOpenPanel();dialog.title="打开工程";dialog.allowedContentTypes=[MSMArchive.fileType,.json]+[UTType(filenameExtension:"gguf")].compactMap{$0}
        dialog.allowsMultipleSelection=windowGroup != nil
        if dialog.runModal() == .OK {receiveArchives(dialog.urls)}
    }
    @discardableResult
    func openArchive(_ url:URL,recovering:Bool=false)->Bool{
        do{
            // Reload only after the close decision, or a successful save could be
            // immediately replaced on screen by the pre-save bytes of the same file.
            let reload = !recovering && projectChanges.documents[liveProject]?.url==url.standardizedFileURL.resolvingSymlinksInPath()
            if reload {
                _=try load(url)
                guard confirmChanges(closing:false) else{return false}
            }
            var saved=try MSMArchive.read(url)
            if !recovering{saved.archiveName=url.lastPathComponent}
            // apply validates and evaluates the replacement before stopping the previous graph.
            try apply(saved,compare:false,confirmSwitch:!reload)
            if !recovering{markSaved(at:url);recents.record(url)}
            canvas.resetView()
            window.makeFirstResponder(canvas)
            return true
        }catch is CancellationError{return false}
        catch{tell(error.localizedDescription);return false}
    }
    func template(_ k:Int){
        do{try apply(Sheet.demo(k),compare:false,confirmSwitch:true);canvas.resetView()}
        catch is CancellationError{return}
        catch{tell(error.localizedDescription)}
    }
    func newTemplate(_ k:Int){
        do{try createProject(Sheet.demo(k))}
        catch is CancellationError{return}
        catch{tell(error.localizedDescription)}
    }
    func autosave(){
        if let graph=feed as? ModelGraph {graph.layout.save(graph);return}
        if (!testing || projectChanges.testRecovery != nil) && canAutosave && !projectChanges.closed {do{try writeRecovery(sheet)}catch{tell(error.localizedDescription)}}
    }
    func windowDidBecomeMain(_ n:Notification){
        if n.object as? NSWindow === window {windowGroup?.activate(self)}
    }
    func windowDidMove(_ notification:Notification){
        pendingInspector?.alignToProject()
    }
    func windowWillClose(_ n:Notification){
        guard n.object as? NSWindow === window else{return}
        windowGroup?.remove(self)
        disposeWorkspace()
    }
}

