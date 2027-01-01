import AppKit

extension Studio {
    func diffusionSession()->SDSession {
        if let sd {return sd}
        let session=SDSession(self)
        sd=session
        return session
    }
}

// Transient per-project state. PNGs live only as long as their run is being
// viewed or exported. Model weights and prompt drafts never enter the Sheet.
final class SDSession {
    static let registryChanged=Notification.Name("MSMPluginRegistryChanged")
    static func label(_ kind:String)->String {
        switch kind {
        case "input":return "原图"
        case "noise":return "像素加噪"
        case "decoded":return "VAE 解码"
        case "estimate":return "预计干净图"
        case "latent":return "潜变量热力图"
        case "final":return "最终图像"
        default:return "图像预览"
        }
    }
    private(set) var preview:SDPreview?
    private(set) var modelURL:URL?,pythonURL:URL?,inputURL:URL?
    private(set) var ready=false,status="选择模型，或添加原图演示加噪",failed=false,device=""
    private(set) var step=0,total=0,latest=0,kind="",timestep:Int?
    private(set) var inputImage:NSImage?,currentImage:NSImage?
    private var source:SDFrame?,current:SDFrame?
    private var history=[Int:[String:SDFrame]]()
    private var following=true,runMode=""
    private var work:SDWorker?,observer:NSObjectProtocol?
    private let queue=DispatchQueue(label:"MSM.Diffusion",qos:.userInitiated)
    var prompt="",negative="",seed=42,steps=20,guidance=7.5,strength=0.65
    var busy:Bool {work != nil}
    private func choices(_ index:Int)->[String] {
        ["final","decoded","estimate","latent","noise"].filter{history[index]?[$0] != nil}
    }
    var kinds:[String]{choices(step)}
    private weak var owner:Studio?
    private var header:ModelHeader?
    var visible:Bool {header != nil}
    private var traces=[Int:[String:SDReading]]()
    private(set) var imageKinds=[Int:String]()
    private var images=[String:NSImage]()
    private var shownStep:Int?
    private var shownKind=""
    init(_ studio:Studio){
        owner=studio
        let base=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        let python=base.appendingPathComponent("MSM Personal/DiffusionRuntime/bin/python3")
        if FileManager.default.isExecutableFile(atPath:python.path) {pythonURL=python}
        observer=NotificationCenter.default.addObserver(forName:Self.registryChanged,object:nil,queue:.main){[weak self] _ in
            if !PluginRegistry.shared.diffusionEnabled {
                self?.cancel()
                self?.hide()
            }
        }
    }
    func show(focus:Bool){
        guard let s=owner,!visible else{return}
        guard !s.busy,!s.running,!s.editPending,s.canvas.drag==nil,s.root.modelView==nil,
              s.welcome==nil,s.window.attachedSheet==nil else{
            report("请先打开工程并暂停训练，等待当前操作完成")
            if focus{s.tell(status)}
            return
        }
        s.inspecting?.close()
        let view=ModelHeader()
        header=view;view.graph.diffusion=self
        if preview==nil {preview=SDPreview(self)}
        s.root.enterModel(view,tools:preview?.view)
        s.root.showsMap=false
        shownStep=nil;refresh()
        s.modelModeChanged?()
        if focus{s.window.makeFirstResponder(s.canvas)}
    }
    func hide(closing:Bool=false){
        guard let s=owner,let view=header else{return}
        s.window.makeFirstResponder(nil)
        header=nil;view.removeFromSuperview()
        s.root.leaveModel(closingWindow:closing)
        if !closing{s.modelModeChanged?();s.window.makeFirstResponder(s.canvas)}
    }
    private func refresh(){
        preview?.refresh()
        guard let header else{return}
        header.heading.stringValue=runMode=="noise" ? "像素加噪演示":"Stable Diffusion 1.5  ·  "+(modelURL?.lastPathComponent ?? "推理路径")
        if shownStep != step || shownKind != kind {
            shownStep=step;shownKind=kind
            updateBoard(header)
        }
    }
    func dispose(){
        work?.stop();work=nil
        if let observer {NotificationCenter.default.removeObserver(observer);self.observer=nil}
        hide(closing:owner?.projectChanges.closed==true);preview=nil
        history.removeAll();current=nil;source=nil
    }
    deinit {
        work?.stop()
        if let observer {NotificationCenter.default.removeObserver(observer)}
    }
    func report(_ error:String){note(error,true)}
    private func note(_ text:String,_ error:Bool=false){
        status=text;failed=error;refresh()
    }
    private func reset(){
        shownStep=nil;traces.removeAll();images.removeAll()
        following=true;history.removeAll()
        step=0;latest=0;total=0;timestep=nil
        current=source;currentImage=inputImage;kind=source == nil ? "":"input"
        runMode=""
    }
    func cancel(){
        guard let job=work else{return}
        work=nil;job.stop()
        note("已停止，保留已完成的图像")
    }
    func configurePython(_ url:URL) {
        guard !busy else{return}
        guard Self.interpreter(url) else{return report("请选择 Python 3 解释器")}
        pythonURL=url;ready=false;device=""
        note("已选择 Python，请重新载入模型")
    }
    private static func interpreter(_ url:URL)->Bool {
        url.isFileURL && url.lastPathComponent.range(of:"^python(3([.][0-9]+)?)?$",options:.regularExpression) != nil
            && FileManager.default.isExecutableFile(atPath:url.path)
            && (try? url.resolvingSymlinksInPath().resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true
    }

    // Report events in order. Late callbacks from a cancelled or replaced run
    // cannot publish a frame, restore a previous input, or mark a new run done.
    private func start(_ message:String,_ completion:String,
                       operation:@escaping (SDWorker,@escaping (SDWorker.Update)->Void)throws->Void,
                       finished:@escaping (SDSession)->Void={_ in}){
        guard !busy else{return}
        let job=SDWorker()
        work=job;note(message)
        let send:(SDWorker.Update)->Void={ [weak self] event in
            DispatchQueue.main.async {
                guard let s=self,s.work===job else{return}
                switch event {
                case .status(let text):s.note(text)
                case .loaded(let name):s.device=name
                case .frame(let frame):s.receive(frame)
                case .trace(let i,let role,let shape,let values):s.traces[i,default:[:]][role]=SDReading(shape:shape,values:values)
                }
            }
        }
        queue.async { [weak self] in
            let result=Result{try operation(job,send)}
            DispatchQueue.main.async {
                guard let s=self,s.work===job else{return}
                s.work=nil
                switch result {
                case .failure(let error):s.report(error.localizedDescription)
                case .success:
                    finished(s)
                    s.note(completion)
                }
            }
        }
    }
    func setInput(_ url:URL?){
        guard !busy else{return}
        guard let url else {
            source=nil;inputURL=nil;inputImage=nil;reset();note("已移除原图");return
        }
        start("正在读取原图","原图已载入",operation:{ _,send in
            let folder=try SDDirectory(),file=folder.url.appendingPathComponent("source.png")
            try SDPixels.normalize(url,to:file)
            send(.frame(SDFrame("source",0,0,nil,file,folder)))
        },finished:{$0.inputURL=url;$0.shownStep=nil})
    }
    func load(_ url:URL){
        guard !busy else{return}
        guard PluginRegistry.shared.diffusionEnabled else{return report("请先启用潜空间扩散插件")}
        var dir:ObjCBool=false
        guard url.isFileURL,FileManager.default.fileExists(atPath:url.path,isDirectory:&dir),dir.boolValue,
              FileManager.default.fileExists(atPath:url.appendingPathComponent("model_index.json").path)
        else{return report("请选择含 model_index.json 的 SD 1.5 Diffusers 目录")}
        guard let python=pythonURL,Self.interpreter(python) else{return report("请先选择安装了扩散依赖的 Python 环境")}
        ready=false;device="";modelURL=url
        start("正在检查模型","SD 1.5 已检查，可生成图像",operation:{ job,send in
            try job.infer(python:python,request:["action":"inspect","model":url.path],source:nil,emit:send)
        },finished:{$0.ready=true;$0.reset()})
    }
    func run(){
        guard !busy else{return}
        guard PluginRegistry.shared.diffusionEnabled,ready,let url=modelURL,let python=pythonURL else{return report("请先载入 SD 1.5 模型")}
        guard !prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              prompt.unicodeScalars.count<=4096,negative.unicodeScalars.count<=4096 else{return report("请输入提示词，正负提示词各限 4096 字")}
        let input=source
        let q:ObjectMap=["action":"run","model":url.path,"prompt":prompt,"negative":negative,
            "steps":steps,"seed":seed,"guidance":guidance,"strength":strength,"device":"auto"]
        reset();runMode="sd15"
        start("正在载入推理组件","已完成生成",operation:{ job,send in
            try job.infer(python:python,request:q,source:input,emit:send)
        })
    }
    func demo(){
        guard !busy else{return}
        guard let source else{return report("请先选择原图")}
        let seed=self.seed,steps=self.steps
        reset();total=steps;runMode="noise"
        start("正在计算像素加噪","像素加噪完成 · 未运行模型",operation:{ job,send in
            let folder=try SDDirectory()
            try SDPixels.noise(source.url,output:folder.url,seed:seed,steps:steps,cancelled:{job.cancelled}) { i,t,file in
                send(.frame(SDFrame("noise",i,steps,t,file,folder)))
            }
        })
    }
    private func receive(_ frame:SDFrame){
        if frame.kind=="source" || frame.kind=="input" {
            guard let img=NSImage(contentsOf:frame.url),img.isValid else {cancel();report("无法显示原图");return}
            if frame.kind=="source" {source=frame;inputImage=img;reset()}
            else {history[0,default:[:]]["input"]=frame}
            refresh();return
        }
        let n=frame.step
        history[n,default:[:]][frame.kind]=frame
        total=frame.total;latest=max(n,latest)
        if following && (frame.kind=="decoded" || frame.kind=="noise" || frame.kind=="final") {
            display(frame)
        }
        if frame.kind=="decoded" || frame.kind=="noise" {
            status=(runMode=="noise" ? "像素加噪":"正在去噪")+" · \(n) / \(total)"
        }
        if step==n && frame.kind=="latent" {shownStep=nil}
        refresh()
    }
    private func display(_ frame:SDFrame){
        guard let image=NSImage(contentsOf:frame.url),image.isValid else{cancel();report("图像帧无法显示");return}
        current=frame;step=frame.step;kind=frame.kind;timestep=frame.time;currentImage=image
    }
    func hasFrame(_ n:Int,_ type:String?)->Bool {
        if let type {return choices(n).contains(type) || (n==0 && type=="input" && source != nil)}
        return !choices(n).isEmpty || (n==0 && source != nil)
    }
    func select(_ n:Int,_ type:String?=nil){
        guard n>=0,n<=latest else{return report("没有这个步号")}
        let options=choices(n)
        let chosen=type ?? (options.contains(kind) ? kind:options.first ?? "input")
        let item=history[n]?[chosen] ?? (n==0 && chosen=="input" ? source:nil)
        guard let item else{return report("当前步没有所选图像")}
        following=false
        if chosen=="input"{current=source;currentImage=inputImage;kind="input";step=0;timestep=nil}
        else{display(item)}
        refresh()
    }
    func export(_ url:URL,replace:Bool)throws {
        guard !busy,let frame=current,kind != "input" else{throw Issue("请等待任务结束并选择结果帧")}
        guard url.isFileURL,url.pathExtension.lowercased()=="png" else{throw Issue("请使用 .png 文件名")}
        guard url.resolvingSymlinksInPath() != inputURL?.resolvingSymlinksInPath() else{throw Issue("请勿覆盖原图")}
        let bytes=try Data(contentsOf:frame.url)
        try bytes.write(to:url,options:replace ? [.atomic]:[.withoutOverwriting])
    }
    func save(_ url:URL){
        do {try export(url,replace:true);note("已保存 "+url.lastPathComponent)}
        catch {report(error.localizedDescription)}
    }
    var summary:ObjectMap {
        let frames:[ObjectMap]=history.keys.sorted().map{["step":$0,"kinds":choices($0)]}
        var result:ObjectMap=["ready":ready,"busy":busy,"failed":failed,"status":status,
            "visible":visible,"step":step,"total":total,"latest":latest,
            "kind":kind,"kinds":kinds,"frames":frames,"mode":runMode,"device":device,
            "configured":pythonURL != nil,"seed":seed,"steps":steps,"guidance":guidance,"strength":strength]
        result["input"]=inputURL?.lastPathComponent;result["model"]=modelURL?.lastPathComponent
        result["timestep"]=timestep
        result["nodes"]=header?.graph.diffusionNodes
        return result
    }
}

struct SDReading {
    let shape:String,values:[Float]
}

extension SDSession {
    // Keep only the images for the requested step decoded in the canvas.
    // Background frames may arrive while the user is looking at older results.
    private func updateBoard(_ header:ModelHeader){
        let graph=header.graph,hasInput=inputImage != nil
        images.removeAll(keepingCapacity:true)
        images["input"]=inputImage
        for (key,frame) in history[step] ?? [:] where key != "input" && key != "final" {
            images[key]=frame.url==current?.url ? currentImage:NSImage(contentsOf:frame.url)
        }
        let demo=runMode=="noise"
        let showingFinal=history[step]?["final"] != nil
        var nodes=[SDNode]()
        @discardableResult func node(_ title:String,_ role:String,_ x:Int,_ y:Int,_ sources:[Int]=[],
                                     at index:Int=0,image:String?=nil,caption:String="")->Int{
            let sample=traces[index]?[role]
            let pixels=image.flatMap{images[$0]?.representations.first}
            let dims=pixels.map{"\($0.pixelsWide) × \($0.pixelsHigh)"} ?? sample?.shape
            let footer=image==nil && sample==nil ? "等待读数":caption
            nodes.append(SDNode(title:title,role:role,x:x,y:y,sources:sources,image:image,
                                dimension:dims ?? "—",caption:footer,values:sample?.values ?? []))
            return nodes.count
        }
        if demo {
            let source=node("原图","RGB",0,0,image:"input",caption:inputURL?.lastPathComponent ?? "")
            node("像素加噪","RGB",1,0,[source],image:"noise",caption:"像素空间 · 未运行模型")
        } else {
            let tokens=node("提示词分词","tokens",0,0,caption:"正提示词 · 前 8 个词号")
            let text=node("文本编码","text",hasInput ? 0:1,hasInput ? 1:0,[tokens],caption:"首个正文词元 · 前 8 维")
            let noise=node("初始噪声","noise",hasInput ? 1:2,0,caption:"固定种子 · 前 8 项")
            var inputs=[noise]
            if hasInput {
                let source=node("原图","RGB",3,0,image:"input",caption:inputURL?.lastPathComponent ?? "")
                inputs.append(node("VAE 编码","encoded",2,0,[source],caption:"居中裁切 · 采样后缩放"))
            }
            let prior=node("本步输入","latent",2,1,inputs,at:max(0,step-1),caption:step>1 ? "已含此前去噪 · 上一步输出前 8 项":"初始潜变量 · 前 8 项")
            let prediction=node("噪声预测","epsilon",1,1,[text,prior],at:step,caption:"U-Net · 引导后前 8 项")
            let clean=node("干净潜变量估计","clean",0,2,[prediction,prior],at:step,caption:"预测原始样本 · 前 8 项")
            let updated=node("更新潜变量","latent",2,2,[prior,prediction],at:step,caption:step==0 ? "初始状态 · 尚未去噪":"DDIM · 前 8 项")
            node("预计干净图","VAE",0,3,[clean],image:"estimate",caption:"由本步估计解码")
            node("潜变量热力图","特征",1,3,[updated],image:"latent",caption:"四通道 · 非解码图")
            node(showingFinal ? "最终图像":"当前解码图","VAE",2,3,[updated],image:"decoded",caption:step==0 ? "初始状态":"当前潜变量解码")
        }
        imageKinds=Dictionary(uniqueKeysWithValues:nodes.enumerated().compactMap{ i,n in n.image.map{(i+1,$0)} })
        graph.presentDiffusion(nodes)
        header.structure.display(ProjectSummary(readings:[.init(nodes.count,"张表"),.init(step,"步")],help:"当前显示的推理路径与步号"))
    }

    func selectImage(_ id:Int){
        guard let key=imageKinds[id] else{return}
        let n=key=="input" ? 0:step
        let target=key=="decoded" && history[n]?["final"] != nil ? "final":key
        if hasFrame(n,target){select(n,target)}
    }

    func draw(_ key:String,in box:Rect){
        let area=Rect(x:box.minX+11,y:box.minY+49,width:box.width-22,height:box.height-78)
        let active=kind==key || (key=="decoded" && kind=="final")
        roundBox(area,8,Chrome.background,active ? Chrome.focus:Chrome.socket,active ? 2:0.6)
        if let image=images[key] {
            let scale=min((area.width-8)/max(1,image.size.width),(area.height-8)/max(1,image.size.height))
            let size=NSSize(width:image.size.width*scale,height:image.size.height*scale)
            let rect=Rect(x:area.midX-size.width/2,y:area.midY-size.height/2,width:size.width,height:size.height)
            image.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }else{
            txt(key=="estimate" && step==0 ? "首步去噪后显示":"等待图像",area,ui(13,.medium),muted,.center)
        }
        let id=imageKinds.first{$0.value==key}?.key ?? 0
        txt(header?.graph.caption(id) ?? "",Rect(x:box.minX+14,y:box.maxY-26,width:box.width-30,height:22),ui(12),muted)
    }
}
