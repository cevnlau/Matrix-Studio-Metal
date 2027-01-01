import AppKit
import UniformTypeIdentifiers
@main
final class App:NSObject,NSApplicationDelegate,NSMenuDelegate {
    private let windows=ProjectWindows()
    var studio:Studio? {windows.active}
    private var live:LiveTransport?
    private var switchItem:NSMenuItem?
    private func setLive(_ active:Bool,studio s:Studio) {
        do {
            if active && live==nil {
                live=try LiveTransport(planning:{[weak self] data in
                    guard let self else{return .ready(Data())}
                    return Studio.planLive(data,studios:self.windows.studios,active:self.studio)
                })
            }else if !active {
                live?.stop()
                live=nil
            }
        }catch{s.tell("CLI · "+error.localizedDescription)}
        switchItem?.state=live==nil ? .off:.on
    }
    private func corpusPanel(_ s:Studio){
        let dialog=NSOpenPanel()
        if let fileType=UTType(filenameExtension:"msmc"){dialog.allowedContentTypes=[fileType]}
        if dialog.runModal() == .OK,let url=dialog.url {s.receiveArchives([url])}
    }
    private var pendingURLs:[URL]=[]
    func application(_ application:NSApplication,open urls:[URL]){
        guard let s=studio,s.window != nil else {pendingURLs.append(contentsOf:urls);return}
        s.receiveArchives(urls)
    }
    static func main(){
        let app=NSApplication.shared,owner=App()
        app.delegate=owner
        app.setActivationPolicy(CommandLine.arguments.contains("--verify") ? .prohibited:.regular)
        withExtendedLifetime(owner){app.run()}
    }
    func menu(_ s:Studio){
        s.modeItems.removeAll()
        switchItem=nil
        NSApp.windowsMenu=nil
        let main=NSMenu();NSApp.mainMenu=main
        func section(_ name:String)->NSMenu{
            let m=NSMenu(title:name);let item=NSMenuItem();main.addItem(item);item.submenu=m;return m
        }
        let app=section("Matrix Studio Metal")
        app.act("关于 Matrix Studio Metal"){NSApp.orderFrontStandardAboutPanel(options:[.applicationVersion:studioVersion+"   ·   "+s.engine.device.name])}
        app.addItem(.separator());app.act("隐藏 Matrix Studio Metal","h"){NSApp.hide(nil)}
        app.act("退出 Matrix Studio Metal","q"){NSApp.terminate(nil)}
        func addValidation(to menu:NSMenu){
            let item=MenuItem("实时验证","j"){s.root.toggleValidation()}
            item.state=s.root.validationVisible ? .on:.off
            menu.addItem(item)
            s.validationItem=item
        }
        func addWindows(){
            let w=section("窗口")
            w.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
            w.addItem(withTitle:"缩放",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
            if s.sd?.visible != true && (s.root.modelView != nil || s.welcome==nil) {
                w.addItem(.separator())
                if s.root.modelView==nil {w.act("连线检查器","i"){s.showPending()}}
                addValidation(to:w)
            }
            w.addItem(.separator())
            w.act("全部移到前面"){NSApp.arrangeInFront(nil)}
            w.delegate=self
            updateWindowList(w)
            NSApp.windowsMenu=w
        }
        let f=section("文件")
        if let sd=s.sd,sd.visible {
            f.act("返回工程","w",symbol:"chevron.left"){[weak sd] in sd?.hide()}
            let edit=section("编辑");edit.delegate=self
            let view=section("视图");view.delegate=self
            addWindows()
            return
        }
        f.act("新建工程","n"){s.newTemplate(3)}
        f.act("新建窗口","n",symbol:"macwindow.badge.plus"){[weak self] in self?.windows.showNewWindow(from:s)}
        f.items.last?.keyEquivalentModifierMask=[.command,.option]
        f.act("打开工程…","o"){s.open()}
        f.act("打开模型…",symbol:"square.3.layers.3d"){s.assistant.inspector.choose()}
        let recent=NSMenu(title:RecentProjects.menuTitle)
        recent.delegate=self
        s.recentMenu(recent)
        f.addItem(withTitle:recent.title,action:nil,keyEquivalent:"").submenu=recent
        if let inspector=s.assistant.viewer,inspector.isPresented {
            f.addItem(.separator())
            f.delegate=self
            f.act("保存工程布局","s",symbol:"square.and.arrow.down"){
                let g=inspector.view.graph
                g.layout.save(g)
            }
            f.act("用输出新建可编辑工程…",symbol:"square.on.square"){s.canvas.makeModelProject()}
            f.act("关闭窗口","w",symbol:"xmark"){s.window.performClose(nil)}
            let edit=section("编辑")
            edit.delegate=self
            menuNeedsUpdate(edit)
            let v=section("视图")
            v.delegate=self
            menuNeedsUpdate(v)
            addWindows()
            return
        }
        if s.welcome==nil {
            f.act("保存工程","s",symbol:"square.and.arrow.down"){s.save()}
            f.act("另存为…","s",symbol:"doc.on.doc"){s.save(asCopy:true)}
            f.items.last?.keyEquivalentModifierMask=[.command,.shift]
        }
        f.addItem(.separator())
        let examples=NSMenu()
        for (k,title) in [(0,"升维与还原"),(4,"降维与多解"),(1,"双支路门控"),(2,"中文逐字预测")]{
            examples.act(title){s.newTemplate(k)}
        }
        if let url=Bundle.main.url(forResource:"DeepSeek-V3-双层训练",withExtension:"msm",subdirectory:"Examples"){
            examples.act("DeepSeek V3 · 双层训练"){s.openArchive(url)}
        }
        if let url=Bundle.main.url(forResource:"MSM-表格可视化",withExtension:"msm",subdirectory:"Examples"){
            examples.act("表格可视化"){s.openArchive(url)}
        }
        f.addItem(withTitle:"示例工程",action:nil,keyEquivalent:"").submenu=examples
        f.act("用自己的文本训练…"){s.textDemo()}
        f.addItem(.separator());f.act("关闭窗口","w"){NSApp.keyWindow?.performClose(nil)}
        if s.welcome != nil {addWindows();return}
        for title in ["编辑","表格"] {
            let item=section(title)
            item.delegate=self
            menuNeedsUpdate(item)
        }
        let v=section("视图")
        v.delegate=self;v.autoenablesItems=false
        v.act("系统资源"){s.resources.show(relativeTo:s.root.readouts)}
        addMap(to:v,root:s.root)
        let flow=MenuItem("显示流量"){s.setTraffic(!s.showsTraffic)}
        flow.state=s.showsTraffic ? .on:.off
        v.addItem(flow);s.flowItem=flow
        addZoom(to:v,canvas:s.canvas)
        v.addItem(.separator())
        for mode in DisplayMode.allCases {
            let item=MenuItem(mode.title,mode.shortcut){s.chooseMode(mode)}
            item.image=mode.preview
            item.state=s.mode == mode ? .on:.off
            v.addItem(item)
            s.modeItems[mode]=item
        }
        let library=section("语料")
        library.act("在工程中展开输入来源"){s.expandInputSources(s.focus)}
        library.act("搜索词库…"){s.showVocabulary()}
        library.act("打开语料库…"){[weak self] in self?.corpusPanel(s)}
        library.act("语料查看器"){[weak self] in
            if s.viewer.state["path"]==nil {self?.corpusPanel(s)} else{s.viewer.show()}
        }
        let agent=section("AI")
        agent.act("本地模型…"){s.assistant.present()}
        agent.addItem(.separator())
        agent.act("从相邻下游表反推"){s.assistant.trace(true)}
        agent.act("从模型输出反推"){s.assistant.trace(false)}
        agent.act("配置实时验证"){s.assistant.validate()}
        agent.act("生成验证样本"){s.assistant.validate(probe:true)}
        agent.addItem(.separator())
        let item=MenuItem("允许本机 CLI 连接",""){[weak self] in
            guard let self else{return}
            self.setLive(self.live==nil,studio:s)
            if !s.testing {UserDefaults.standard.set(self.live==nil,forKey:"disableLive")}
        }
        switchItem=item;item.state=live==nil ? .off:.on;agent.addItem(item)
        agent.act("复制 CLI 命令"){
            guard let url=Bundle.main.executableURL else{return}
            let path=url.deletingLastPathComponent().appendingPathComponent("msm").path
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("'"+path.replacingOccurrences(of:"'",with:"'\\''")+"' --pid "+String(getpid())+" --project "+s.liveProject,forType:.string)
        }
        let train=section("训练")
        train.act("训练一步","t"){s.train(false)}
        train.act("连续训练或暂停","p"){s.train(true)}
        train.act("转入后台训练"){
            if !s.running && !s.busy {s.train(true)}
            if s.running {s.sendTrainingToBackground()}
        }
        train.act("训练设置…"){s.trainingSettings()}
        train.addItem(.separator())
        train.act("Loss 曲线","l"){s.showLoss()}
        addWindows()
        let help=section("帮助")
        help.act("AI 接口手册"){
            if let u=Bundle.main.url(forResource:"MSM-CLI",withExtension:"txt"){NSWorkspace.shared.open(u)}
        }
        help.act("工程使用说明"){
            if let u=Bundle.main.url(forResource:"使用说明",withExtension:"txt"){NSWorkspace.shared.open(u)}
        }
    }
    private func addMap(to menu:NSMenu,root:Root){
        let mapItem=MenuItem("导航小地图"){}
        mapItem.state=root.showsMap ? .on:.off
        mapItem.block={[weak mapItem] in
            root.showsMap.toggle()
            mapItem?.state=root.showsMap ? .on:.off
        }
        menu.addItem(mapItem)
    }
    private func addZoom(to menu:NSMenu,canvas:Canvas){
        let graph=canvas.model
        func available(fit:Bool=false)->Bool{
            guard let graph else{return canvas.model==nil}
            return canvas.model===graph && !graph.path.nodes.isEmpty && (fit || canvas.detail==nil)
        }
        menu.act("适合窗口","0"){if available(fit:true){canvas.fit(animated:true)}}
        menu.items.last?.isEnabled=available(fit:true)
        let source=canvas.s
        menu.act("自动排布",symbol:Canvas.arrangementSymbol){[weak source] in
            if source===canvas.s {canvas.autoArrange()}
        }
        source.root.arrangementItem=menu.items.last
        source.root.syncArrangement()
        guard available() else{return}
        menu.act("原始尺寸","1"){if available(){canvas.zoom(to:1,animated:true)}}
        menu.act("放大","="){if available(){canvas.zoom(to:canvas.mag*1.15,animated:true)}}
        menu.act("缩小","-"){if available(){canvas.zoom(to:canvas.mag/1.15,animated:true)}}
    }
    // AppKit drops ordered-out training windows and can retain placeholder
    // titles while a project is loading. Rebuild only our document section.
    private func updateWindowList(_ menu:NSMenu){
        for item in menu.items where item.tag==7143 {menu.removeItem(item)}
        let sep=NSMenuItem.separator()
        sep.tag=7143
        menu.addItem(sep)
        for owner in windows.studios {
            let title=owner.windowMenuTitle
            let matches=windows.studios.filter{$0.windowMenuTitle==title}
            let directory=owner.openedFile.map(RecentProjects.directoryTitle)
            let suffix=matches.count>1 ? "  —  "+(directory ?? "窗口 "+String(owner.windowIndex)):""
            let item=MenuItem(title+suffix){[weak self,weak owner] in
                guard let owner else{return}
                self?.windows.reveal(owner)
            }
            item.tag=7143
            item.state=owner===studio ? .on:.off
            item.toolTip=owner.openedFile?.path
            menu.addItem(item)
        }
    }
    func menuNeedsUpdate(_ menu:NSMenu){
        guard let s=studio else{return}
        if menu.title=="窗口" {updateWindowList(menu);return}
        if menu.title==RecentProjects.menuTitle {s.recentMenu(menu);return}
        if menu.title=="文件",let g=s.canvas.model {
            menu.autoenablesItems=false
            menu.item(withTitle:"用输出新建可编辑工程…")?.isEnabled=g.outputAnalysis != nil && s.assistant.viewer?.job==nil
            menu.item(withTitle:"保存工程布局")?.isEnabled=g.folder != nil
            return
        }
        if menu.title=="视图",s.canvas.model==nil {
            s.root.syncArrangement()
            return
        }
        menu.removeAllItems()
        menu.autoenablesItems=false
        if menu.title=="视图" {
            // Rebuild the model view menu on demand. A new prompt can
            // invalidate an already open menu.
            guard let graph=s.canvas.model else{return}
            menu.act("系统资源"){s.resources.show(relativeTo:s.root.readouts)}
            if graph.path.prompt != nil {
                menu.act("定位输入"){if graph.path.prompt != nil{graph.start()}}
            }
            if graph.path.probabilities != nil {
                menu.act("定位输出"){if graph.path.probabilities != nil{graph.end()}}
            }
            if !graph.path.nodes.isEmpty && s.canvas.detail==nil {
                addMap(to:menu,root:s.root)
            }
            if !menu.items.isEmpty{menu.addItem(.separator())}
            addZoom(to:menu,canvas:s.canvas)
            if graph.outputAnalysis != nil {
                menu.addItem(.separator())
                for mode in DisplayMode.allCases {
                    let item=MenuItem(mode.title,mode.shortcut){[weak graph] in graph?.outputMode=mode}
                    item.image=mode.preview;item.state=graph.outputMode==mode ? .on:.off
                    menu.addItem(item)
                }
            }
        }else if menu.title=="编辑" {
            if let editor=(NSApp.keyWindow ?? s.window)?.firstResponder as? NSTextView,editor.isEditable {
                menu.act("撤销","z",symbol:"arrow.uturn.backward"){[weak editor] in editor?.undoManager?.undo()}
                menu.items.last?.isEnabled=editor.undoManager?.canUndo==true
                menu.act("重做","Z",symbol:"arrow.uturn.forward"){[weak editor] in editor?.undoManager?.redo()}
                menu.items.last?.isEnabled=editor.undoManager?.canRedo==true
            }else if let graph=s.canvas.model {
                menu.act("撤销自动排布","z",symbol:"arrow.uturn.backward"){[weak graph] in graph?.session?.undo()}
                menu.items.last?.isEnabled=s.canvas.canUndoModelArrangement(false)
                menu.act("重做自动排布","Z",symbol:"arrow.uturn.forward"){[weak graph] in graph?.session?.undo(true)}
                menu.items.last?.isEnabled=s.canvas.canUndoModelArrangement(true)
            }else{
                menu.act("撤销工程操作","z",symbol:"arrow.uturn.backward"){s.undo()}
                menu.items.last?.isEnabled = s.editPending || !s.history.isEmpty
                menu.act("重做工程操作","Z",symbol:"arrow.uturn.forward"){s.undo(true)}
                menu.items.last?.isEnabled = !s.editPending && !s.future.isEmpty
            }
            if s.canvas.model != nil{return}
            menu.addItem(.separator())
            for (name,cmd,key,symbol) in [("剪切","cut:","x","scissors"),("复制","copy:","c","doc.on.doc"),("粘贴","paste:","v","doc.on.clipboard"),("全选","selectAll:","a","selection.pin.in.out")] {
                let item=menu.addItem(withTitle:name,action:NSSelectorFromString(cmd),keyEquivalent:key)
                item.useSymbol(symbol)
                let target=NSApp.target(forAction:NSSelectorFromString(cmd))
                if let board=target as? Canvas {
                    switch cmd {
                    case "copy:":item.isEnabled=board.canCopyTiles
                    case "paste:":item.isEnabled=board.canPasteTiles
                    case "selectAll:":item.isEnabled=board.canSelectAll
                    default:item.isEnabled=false
                    }
                }else{
                    item.isEnabled=target != nil
                }
            }
            menu.addItem(.separator())
            s.canvas.groupActions(menu,ids:s.selectedTiles)
            if s.selectedTiles.count<2{menu.item(withTitle:"建组…")?.isEnabled=false}
            menu.act("取消选择"){s.clearSelection();s.tell("")}
        }else if menu.title=="表格" {
            let canvas=s.canvas
            let point=canvas.world(Pt(x:canvas.bounds.midX-110,y:canvas.workArea.midY-80))
            let options=canvas.operationMenu(at:point)
            while let item=options.items.first{options.removeItem(item);menu.addItem(item)}
            menu.items.first?.keyEquivalent="N"
            if canvas.model==nil {
                let registry=PluginRegistry.shared
                registry.appendMenu(menu,s)
                if registry.diffusionEnabled {
                    menu.act("Stable Diffusion 图像预览…",symbol:"photo.on.rectangle.angled"){[weak s] in
                        s?.diffusionSession().show(focus:true)
                    }
                }
            }
            menu.addItem(.separator())
            for (title,fold) in [("全部展开",false),("全部收起",true)] {
                menu.act(title){
                    s.stop();s.remember()
                    for i in s.sheet.tiles.indices{s.sheet.tiles[i].folded=fold}
                    canvas.fit();s.refresh()
                }
            }
        }
    }
    func applicationDidFinishLaunching(_ n:Notification){
        _=PluginRegistry.shared
        do{
            let s=Studio(try MetalEngine())
            windows.changed={ [weak self] in self?.menu($0) }
            windows.attach(s)
            if s.testing {
                guard let sample=Bundle.main.url(forResource:"DeepSeek-V3-双层训练",withExtension:"msm",subdirectory:"Examples") else{throw Issue("内置存档缺失")}
                self.application(NSApp,open:[sample])
            }
            try s.start(choosing:true)
            windows.register(s)
            if !s.testing && !UserDefaults.standard.bool(forKey:"disableLive"){setLive(true,studio:s)}
            if !pendingURLs.isEmpty {
                let files=pendingURLs
                pendingURLs.removeAll()
                s.receiveArchives(files)
            }
            s.presentChooserIfNeeded()
            if s.testing {
                guard s.sheet.tiles.count==103,pendingURLs.isEmpty else{throw Issue("启动时打开失败")}
                self.application(NSApp,open:[URL(fileURLWithPath:"qa/regression/v131-step5.json")])
                guard let other=studio,other !== s,other.sheet.step==5,s.sheet.tiles.count==103,
                      windows.studios.count==2 else{throw Issue("运行时多窗口打开失败")}
                other.window.close()
                guard studio===s,windows.studios.count==1 else{throw Issue("窗口关闭后选择错误")}
                try s.apply(Sheet.demo(0),compare:false);s.canvas.resetView();s.history.removeAll()
                if CommandLine.arguments.contains("--live-test"),ProcessInfo.processInfo.environment["MSM_QA"]=="1" {
                    if CommandLine.arguments.contains("--dual-test") {
                        guard let url=Bundle.main.url(forResource:"DeepSeek-V3-双层训练",withExtension:"msm",subdirectory:"Examples"),s.openArchive(url) else{throw Issue("缺少双层测试存档")}
                    }
                    s.window.presentBehindDesktop()
                    if CommandLine.arguments.contains("--multi-test") {try windows.create(Sheet.demo(3),from:s)}
                    setLive(true,studio:s)
                    return
                }
                print("AppKit open URLs before and after window creation PASS")
                Task { @MainActor in
                    do{try await s.verify()}
                    catch{print(error.localizedDescription);exit(1)}
                }
            }
        }catch{
            if CommandLine.arguments.contains("--verify"){print(error.localizedDescription);exit(1)}
            let a=NSAlert();a.messageText="无法启动 Matrix Studio Metal";a.informativeText=error.localizedDescription;a.runModal()
            NSApp.terminate(nil)
        }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{
        guard let studio else{return true}
        if !flag || studio.workspaceInBackground || studio.welcome != nil {
            windows.reveal(studio)
            return false
        }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{
        // An ordered-out project is still open, even if training is paused.
        windows.studios.isEmpty && !NSWindow.isVerification
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        guard let studio else{return .terminateNow}
        let projects=[studio]+windows.studios.filter{$0 !== studio}
        return Studio.confirmTermination(projects) ? .terminateNow:.terminateCancel
    }
    func applicationWillTerminate(_ n:Notification){
        live?.stop()
        for s in windows.studios {s.disposeWorkspace()}
    }
}
