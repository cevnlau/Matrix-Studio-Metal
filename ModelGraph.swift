import AppKit

// The live project keeps its Sheet, training state and undo stack. The same Canvas
// temporarily reads a separate set of read-only Tile/TileGroup display records.
// Shapes are logical dimensions. Only weights in visible cells are decoded.
final class ModelGraph {
    var layout=ModelLayout()
    weak var diffusion:SDSession?
    private(set) var session:Studio!
    private(set) var outputAnalysis:ModelOutputAnalysis?
    private var preferredToken:Int?
    var outputChanged:(()->Void)?
    let measurements=ModelMeasurements()
    var localRecovery=true {didSet{if oldValue != localRecovery && outputMode == .recovery{refreshOutput()}}}
    var outputMode:DisplayMode = .none {didSet{if oldValue != outputMode{refreshOutput()}}}
    func selectOutput(_ k:Cell){
        guard let a=outputAnalysis,k.id==a.probabilityID,a.top.indices.contains(k.i),
              outputAnalysis?.select(k.i)==true else{return}
        preferredToken=a.top[k.i].id
        if k.i != a.topIndex{refreshOutput()}
    }
    private(set) var path=ModelPath()
    private(set) var folder:ModelDirectory?
    private(set) var run:ModelRun?
    private(set) var pages=[WeightPage:Data]()
    private var visible=[WeightPage]()
    private var wanted=Set<WeightPage>()
    private var scheduled=false
    private var captions=[Int:String](),roles=[Int:String](),dimensions=[Int:String]()
    private var probabilityID:Int?{path.probabilities.map{$0+1}}
    private(set) var connectedOutputs=Set<Int>()
    var request:(([WeightPage])->Void)?
    private var restore:(()->Void)?
    func attach(to original:Studio){
        let b=original.canvas
        let saved=(b.pan,b.mag,b.fitted,b.offsets,b.detail,b.frontTile,b.scrollOwner)
        restore={ [weak original] in
            guard let s=original else{return}
            let canvas=s.canvas
            canvas.switchSource(to:s,graph:nil)
            (canvas.pan,canvas.mag,canvas.fitted,canvas.offsets,canvas.detail,canvas.frontTile,canvas.scrollOwner)=saved
            canvas.back.title="返回工程"
        }
        let s=Studio(original.engine)
        s.sheet=Sheet(title:"",tiles:[])
        s.root=original.root;s.window=original.window
        session=s;s.feed=self
        b.switchSource(to:s,graph:self)
        b.back.title="返回模型"
        folder=nil;run=nil;path=ModelPath()
    }
    func detach(){
        layout.arrangement=nil
        measurements.reset();outputChanged=nil;outputAnalysis=nil;preferredToken=nil
        session?.canvas.endSelectionMove()
        session?.inspecting?.close();session?.feed=nil
        restore?();restore=nil;session=nil;folder=nil;run=nil;path=ModelPath();outputMode = .none;localRecovery=true
        pages.removeAll();visible=[];wanted=[];connectedOutputs=[]
    }
    func count(_ id:Int)->Int{
        guard path.nodes.indices.contains(id-1),let key=path.nodes[id-1].weight else{return 0}
        return folder?.weights[key].parameters ?? 0
    }
    func total(_ members:[Int])->Int{
        let keys=Set(members.compactMap{path.nodes[$0-1].weight})
        return keys.reduce(0){$0+(folder?.weights[$1].parameters ?? 0)}
    }
    func role(_ id:Int)->String?{roles[id]}
    func dimension(_ id:Int)->String?{dimensions[id]}
    func caption(_ id:Int)->String{outputCaption(id) ?? captions[id] ?? ""}
    // Quoted tokens and tensor identifiers may contain digits of their own.
    func captionParts(_ id:Int)->(label:String,reading:String){
        if let value=outputCaption(id) {
            if let quote=value.lastIndex(of:"」") {
                return (String(value[...quote]),String(value[value.index(after:quote)...]))
            }
            return ("",value)
        }
        let label=captions[id] ?? ""
        return probabilityID==id ? ("",label):(label,"")
    }
    func prepare(_ ids:[Int]){
        visible=[]
        for id in ids where path.nodes.indices.contains(id-1) {
            guard let key=path.nodes[id-1].weight else{continue}
            let t=session.sheet.tiles[id-1],v=session.canvas.viewport(t)
            let rows=t.axesFlipped==true ? v.columns:v.rows
            let cols=t.axesFlipped==true ? v.rows:v.columns
            for c in stride(from:cols.lowerBound/8*8,to:cols.upperBound,by:8){
                for r in stride(from:rows.lowerBound/32*32,to:rows.upperBound,by:32){
                    visible.append(WeightPage(key,r,c))
                }
            }
        }
        enqueue()
    }
    private func enqueue(){
        if scheduled{return}
        scheduled=true
        DispatchQueue.main.async{[weak self] in
            guard let self else{return}
            self.scheduled=false
            guard self.session != nil else{return}
            let keys=self.wanted.union(self.visible).filter{self.pages[$0]==nil}
            self.request?(Array(keys.prefix(64)))
        }
    }
    func store(_ result:[WeightPage:Data]){
        guard let s=session else{return}
        pages.merge(result){_,v in v}
        let protected=wanted.union(visible)
        wanted.subtract(result.keys)
        if pages.count>1024 {
            for key in pages.keys.filter({!protected.contains($0)}).prefix(pages.count-1024){pages[key]=nil}
        }
        s.canvas.needsDisplay=true
        s.inspecting?.contentViewController?.view.subviews.compactMap{$0 as? Detail}.first?.refreshValues()
        enqueue()
    }
    func value(_ k:Cell)->Float? {
        guard let s=session,let shape=s.plan.shapes[k.id],(0..<shape.count).contains(k.i) else{return nil}
        let n=path.nodes[k.id-1],r=k.i/shape.c,c=k.i%shape.c
        if let key=n.weight {
            let p=WeightPage(key,r,c)
            guard let data=pages[p] else {
                if wanted.count<128{wanted.insert(p);enqueue()}
                return nil
            }
            guard data.count==1024 else{return nil}
            return data.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:((c-p.column)*32+r-p.row)*4,as:Float.self)}
        }
        if let i=n.event,let run{return run.read(run.events[i],c*shape.r+r)}
        guard let v=s.frame.values[k.id],v.indices.contains(k.i) else{return nil}
        return v[k.i]
    }
    func display(_ k:Cell)->String {
        guard let x=value(k),x.isFinite else{
            if let key=path.nodes[k.id-1].weight,let d=session.plan.shapes[k.id],
               pages[WeightPage(key,k.i/d.c,k.i%d.c)]==nil{return "…"}
            return "—"
        }
        if k.id==path.prompt.map({$0+1}){return String(Int(x))}
        return k.id==probabilityID ? String(format:"%.4g%%",x*100):String(format:"%.7g",x)
    }
    func end(){
        guard let b=session?.canvas,let id=probabilityID,let t=b.s.sheet.at(id) else{return}
        b.stopGroupMotion();b.detail=nil
        b.mag=min(1,(b.bounds.width-68)/668,max(0.4,(b.workArea.height-24)/665))
        let rect=b.rect(t)
        b.pan=Pt(x:b.bounds.midX-rect.midX*b.mag,y:b.workArea.maxY-20-rect.maxY*b.mag)
        b.s.refresh()
    }
    func start(){
        guard let b=session?.canvas,b.bounds.width>0 else{return}
        b.stopGroupMotion();b.detail=nil;b.offsets=[:];b.frontTile=nil;b.fitted=true
        b.mag=max(0.38,min(0.79,(b.bounds.width-60)/2180))
        let target=path.prompt.map{$0+1} ?? session?.sheet.tiles.first?.id
        if let id=target,let t=b.s.sheet.at(id){
            let group=b.s.sheet.group(for:id)
            let box=path.prompt == nil ? group.map(b.groupBox) ?? b.rect(t):b.rect(t)
            b.pan=Pt(x:b.bounds.midX-box.midX*b.mag,y:52-box.minY*b.mag)
        }
        b.s.root.sync();b.needsDisplay=true
    }
    func present(_ directory:ModelDirectory,_ trace:ModelRun?,reset:Bool){
        install(ModelSnapshot(directory,trace),reset:reset)
    }
    func refresh(_ directory:ModelDirectory,_ trace:ModelRun){
        install(ModelSnapshot(directory,trace),reset:false,stream:run != nil)
    }
    // Merge the user's latest placement and selection only at commit time.
    // Resolve a pinned token by vocabulary ID. Top-eight rank can change
    // between frames. Both preparation and publication use this same rule.
    private func analysis(for snapshot:ModelSnapshot,keepTarget:Bool)->ModelOutputAnalysis? {
        var next=snapshot.analysis
        if keepTarget,let token=preferredToken,let index=next?.top.firstIndex(where:{$0.id==token}){
            _=next?.select(index)
        }
        return next
    }
    func streamTarget(_ snapshot:ModelSnapshot)->Int? {
        analysis(for:snapshot,keepTarget:run != nil)?.targetID
    }
    func install(_ snapshot:ModelSnapshot,reset:Bool,stream:Bool=false,predecessor:ModelRun?=nil,
                 prepared:ModelMeasurements.PreparedGradient?=nil){
        guard let s=session else{return}
        let b=s.canvas,next=snapshot.path,directory=snapshot.directory,trace=snapshot.trace
        let same = !reset && path.nodes.count==next.nodes.count && zip(path.nodes,next.nodes).allSatisfy{a,b in
            guard a.block==b.block,a.name==b.name,a.weight==b.weight,a.event==b.event,a.ports==b.ports else{return false}
            guard let i=a.event else{return true}
            return run?.events[i].op==trace?.events[i].op && run?.events[i].out.name==trace?.events[i].out.name
        }
        // Detail contains frozen operands and cell addresses from one frame.
        s.inspecting?.close();s.inspecting=nil;b.hoveredSource=nil
        if !same {
            // Weight IDs are stable for this file. Do not carry an event's
            // selection into another run where that ID can mean something else.
            let stable=reset ? 0:directory.weights.count
            b.endSelectionMove();b.cancelGraphDrag();b.stopGroupMotion();b.hits=[]
            let chosen=s.selected,focus=s.focus,ids=s.selectedTiles.filter{$0<=stable}
            s.clearSelection();s.selectedTiles=ids
            if let chosen,chosen.id<=stable{s.selected=chosen}
            if let focus,focus<=stable{s.focus=focus}
            if let id=b.detail,id>stable{b.detail=nil}
            b.offsets=b.offsets.filter{$0.key<=stable}
            if let id=b.frontTile,id>stable{b.frontTile=nil}
            b.scrollOwner=nil
        }
        if reset{pages.removeAll()}
        measurements.replace(previous:predecessor ?? run,reset:reset)
        folder=directory;run=trace;visible=[];wanted=[]
        roles=snapshot.roles;dimensions=snapshot.dimensions;captions=snapshot.captions
        path=next
        outputAnalysis=analysis(for:snapshot,keepTarget:stream && !reset)
        if reset || !stream || preferredToken != outputAnalysis?.targetID {preferredToken=nil}
        connectedOutputs=snapshot.connectedOutputs
        layout.navigationBounds=snapshot.navigationBounds
        let plan=snapshot.plan
        // A prompt with N columns becomes one column during KV decoding.
        // Keep the logical row/column, never the old flattened index.
        let previous=s.plan.shapes,oldSheet=s.sheet
        // Token refreshes can replace all display records while preserving
        // the same geometry. A new path, shape or manual move ends the undo.
        let retainArrangement=same && previous==plan.shapes && layout.arrangement?.revision==s.liveRevision
        s.sheet=snapshot.sheet;s.plan=plan;s.frame=snapshot.frame
        layout.restore(in:self,same:same,previous:oldSheet)
        s.plan.sequence=s.sheet.tiles
        if retainArrangement {layout.arrangement?.revision=s.liveRevision}
        else{layout.arrangement=nil}
        if same {
            if previous != plan.shapes {
                b.hits=[]
                for id in Array(b.offsets.keys) where previous[id] != plan.shapes[id] {
                    b.offsets[id]=b.viewport(s.sheet.tiles[id-1]).offset
                }
            }
            if let k=s.selected,let old=previous[k.id],let d=plan.shapes[k.id] {
                let cell=Cell(k.id,min(k.i/old.c,d.r-1)*d.c+min(k.i%old.c,d.c-1))
                s.selected=cell;s.refreshLinks(cell,d)
            }
        }else if reset{start()}else if let cell=s.selected,let d=plan.shapes[cell.id]{s.refreshLinks(cell,d)}
        measurements.refresh(self,prepared:prepared)
        outputChanged?()
        s.refresh()
    }
}

// A small, live slice of the sampler. Numeric nodes use the same table feed
// and viewport as the other inference graphs. Image bodies reuse the tile shell.
struct SDNode {
    let title,role:String
    let x,y:Int
    let sources:[Int],image:String?,dimension,caption:String,values:[Float]
}
extension ModelGraph {
    func presentDiffusion(_ nodes:[SDNode]){
        guard let s=session else{return}
        let board=s.canvas
        let rebuild=path.nodes.count != nodes.count
        if rebuild {
            board.endSelectionMove();board.cancelGraphDrag();board.stopGroupMotion()
            board.detail=nil;board.frontTile=nil;board.hits=[];board.offsets=[:]
            s.clearSelection();s.plan=Plan();s.frame=Frame()
            path=ModelPath();connectedOutputs=[]
            roles=[:];captions=[:];dimensions=[:]
            var tiles=[Tile]()
            for (i,n) in nodes.enumerated(){
                let id=i+1,picture=n.image != nil
                let inputs=n.sources.map{Optional($0)}
                path.nodes.append(PathStage(name:n.title,block:0,row:n.y,lane:n.x,weight:nil,event:nil,ports:n.sources.map{$0-1}))
                connectedOutputs.formUnion(n.sources)
                let shape=Shape(picture ? 1:4,picture ? 3:2)
                var tile=Tile(id,inputs.isEmpty ? .input:.formula,n.title,Double(n.x*484),Double(n.y*250),inputs,shape.r,shape.c)
                tile.wires=inputs;tile.bindings=n.sources.map{nodes[$0-1].title}
                tile.viewW=410;tile.viewH=picture ? 478:201
                if !picture {tile.rowNames=["1–2","3–4","5–6","7–8"];tile.columnNames=["奇数项","偶数项"]}
                tiles.append(tile)
                s.plan.shapes[id]=shape
                roles[id]=["tokens":"分词","text":"CLIP","noise":"高斯","encoded":"VAE","latent":"潜变量","epsilon":"U-Net","clean":"DDIM"][n.role] ?? n.role
            }
            s.sheet=Sheet(title:"扩散推理路径",tiles:tiles)
            s.plan.sequence=tiles
        }
        for (i,n) in nodes.enumerated(){
            let id=i+1
            dimensions[id]=n.dimension;captions[id]=n.caption
            s.frame.values[id]=n.values
            if s.sheet.tiles[i].name != n.title {s.sheet.tiles[i].name=n.title}
        }
        if rebuild{board.fit()}
        board.needsDisplay=true
    }
    var diffusionNodes:[ObjectMap] {
        guard let s=session else{return []}
        return s.sheet.tiles.map{ t in
            var node:ObjectMap=["id":t.id,"name":t.name,"inputs":t.wires.compactMap{$0},
                               "values":s.frame.values[t.id] ?? [],"shape":dimension(t.id) ?? ""]
            node["image"]=diffusion?.imageKinds[t.id]
            return node
        }
    }
}
