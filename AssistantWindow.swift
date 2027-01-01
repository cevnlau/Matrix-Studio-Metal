import AppKit
import UniformTypeIdentifiers

final class AssistantWindow:NSObject {
    unowned let owner:LocalAssistant
    let window=NSPanel(contentRect:Rect(x:0,y:0,width:432,height:284),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
    private let root=Overlay(),notice=label("",12,muted)
    private var actions=[Tool]()
    private lazy var picker:AssistantAction=AssistantAction("选择模型",.menu){[weak self] in
        guard let self else{return}
        self.modelMenu().popUp(positioning:nil,at:Pt(x:0,y:self.picker.bounds.maxY+3),in:self.picker)
    }
    private lazy var toggle:AssistantAction=AssistantAction("自动运行",.toggle){[weak self] in
        guard let self else{return}
        self.owner.models.enable(self.toggle.state == .on)
    }
    private lazy var stop=AssistantAction("取消",.action){[weak self] in
        guard let self else{return}
        if self.owner.models.importing{self.owner.models.cancel()}else{self.owner.cancel()}
    }
    init(_ owner:LocalAssistant){
        self.owner=owner
        super.init()
        window.title="本地模型";window.titleVisibility = .hidden;window.titlebarAppearsTransparent=true
        window.titlebarSeparatorStyle = .none;window.isReleasedWhenClosed=false;window.isMovableByWindowBackground=true
        window.appearance=NSAppearance(named:.darkAqua)
        window.backgroundColor=color(0x222224);window.contentView=root
        window.collectionBehavior=[.fullScreenAuxiliary];window.center()
        let title=label("本地模型",14)
        title.font=ui(14,.semibold);title.alignment = .center
        root.put(title,136,9,160,22)
        root.put(picker,16,44,400,60)
        let surface=Ink();surface.passThrough=true
        surface.render={b in
            let stroke=C.white.withAlphaComponent(0.075)
            roundBox(b.insetBy(dx:0.5,dy:0.5),14,color(0x2c2c2f),stroke)
            line(Pt(x:14,y:57.5),Pt(x:b.width-14,y:57.5),stroke)
        }
        root.put(surface,16,114,400,115)
        for (i,text) in ["反推来源","实时验证"].enumerated(){
            let y=131.0+CGFloat(i)*57
            let image=NSImageView()
            image.image=NSImage(systemSymbolName:i==0 ? "arrow.triangle.branch":"chart.bar.xaxis",accessibilityDescription:nil)
            image.symbolConfiguration = .init(pointSize:15,weight:.medium);image.contentTintColor=i==0 ? Chrome.recovery:Chrome.link
            root.put(image,29,y,24,24);root.put(label(text,13),61,y+3,100,21)
        }
        func button(_ title:String,_ x:CGFloat,_ y:CGFloat,_ fn:@escaping ()->Void){
            let b=AssistantAction(title,.action,fn);root.put(b,x,y,120,31);actions.append(b)
        }
        button("从相邻下游表反推",155,127){[weak owner] in owner?.trace(true)}
        button("从模型输出反推",283,127){[weak owner] in owner?.trace(false)}
        button("配置验证",155,184){[weak owner] in owner?.validate()}
        button("生成样本",283,184){[weak owner] in owner?.validate(probe:true)}
        root.put(notice,19,248,284,20)
        root.put(label("自动运行",12,muted),322,248,55,20);root.put(toggle,380,245,36,22)
        root.put(stop,244,242,60,28)
    }
    func modelMenu()->NSMenu{
        let menu=NSMenu(),m=owner.models
        let files=m.files
        menu.minimumWidth=picker.bounds.width
        for url in files {
            let name=url.lastPathComponent
            menu.act(url.deletingPathExtension().lastPathComponent){[weak m] in m?.select(name)}
            menu.items.last?.state=m.selected==name ? .on:.off
        }
        if !menu.items.isEmpty {menu.addItem(.separator())}
        if let current=m.current {
            menu.act("在工程中打开模型…",symbol:"square.3.layers.3d"){[weak self] in self?.window.orderOut(nil);self?.owner.studio.receiveArchives([current])}
        }
        menu.act("导入模型…"){[weak self] in self?.chooseFile()}
        let downloads=NSMenu()
        downloads.autoenablesItems=false
        let installed=Set(files.map{$0.lastPathComponent.lowercased()})
        for model in LocalModel.catalog{
            let title=downloadTitle(model)
            if installed.contains(model.file.lowercased()){
                let item=downloads.addItem(withTitle:title+"  ·  已安装",action:nil,keyEquivalent:"")
                item.isEnabled=false
            }else{
                downloads.act(title+"…"){[weak self] in self?.fetch(model)}
            }
            downloads.items.last?.toolTip=model.url.absoluteString
        }
        menu.addItem(withTitle:"下载模型",action:nil,keyEquivalent:"").submenu=downloads
        if m.current != nil {
            menu.addItem(.separator())
            menu.act("将当前模型移到废纸篓…"){[weak self] in self?.removeFile()}
        }
        return menu
    }
    private func chooseFile(){
        let dialog=NSOpenPanel()
        if let type=UTType(filenameExtension:"gguf"){dialog.allowedContentTypes=[type]}
        dialog.beginSheetModal(for:window){[weak self] response in
            if response == .OK,let url=dialog.url{self?.owner.models.importFile(url)}
        }
    }
    private func downloadTitle(_ m:LocalModel)->String {
        m.label+"  ·  "+String(format:"%.2f GB",Double(m.size)/1_000_000_000)
    }
    func downloadAlert(_ m:LocalModel)->NSAlert {
        let alert=NSAlert()
        let repo=m.url.pathComponents.dropFirst().prefix(2).joined(separator:"/")
        alert.messageText=downloadTitle(m)
        alert.informativeText="Hugging Face  ·  \(repo)\n\(m.file)"
        let copy=AssistantAction("复制下载链接",.action){}
        copy.frame=Rect(x:0,y:0,width:318,height:30)
        copy.toolTip=m.url.absoluteString
        copy.actionBlock={ [weak copy] in
            let board=NSPasteboard.general
            board.clearContents()
            let copied=board.setString(m.url.absoluteString,forType:.string)
            copy?.title=copied ? "已复制下载链接":"复制失败，点击重试"
            copy?.setAccessibilityLabel(copy?.title)
        }
        alert.accessoryView=copy
        alert.addButton(withTitle:"同意许可并下载");alert.addButton(withTitle:"取消");alert.addButton(withTitle:"查看许可")
        return alert
    }
    private func fetch(_ m:LocalModel){
        let alert=downloadAlert(m)
        alert.beginSheetModal(for:window){[weak self] response in
            if response == .alertFirstButtonReturn{self?.owner.models.fetch(m)}
            if response == .alertThirdButtonReturn,let url=URL(string:m.license){NSWorkspace.shared.open(url)}
        }
    }
    private func removeFile(){
        guard let url=owner.models.current else{return}
        let alert=NSAlert()
        alert.messageText="将模型副本移到废纸篓？";alert.informativeText=url.lastPathComponent
        alert.addButton(withTitle:"移到废纸篓");alert.addButton(withTitle:"取消")
        alert.beginSheetModal(for:window){[weak self] response in
            guard let self,response == .alertFirstButtonReturn,self.owner.models.current==url else{return}
            do{try self.owner.models.discard()}catch{self.owner.fail(error)}
        }
    }
    func show(){sync();window.presentStudioWindow()}
    func sync(){
        let m=owner.models,working=owner.active || m.importing
        let name=m.current?.deletingPathExtension().lastPathComponent
        let valid=name != nil
        picker.title=name ?? "选择模型"
        picker.caption="GGUF  ·  llama.cpp  ·  Metal"
        if let name {
            if name=="Qwen3-Coder-30B-A3B-Instruct-Q4_K_M" {
                picker.title="Qwen3-Coder 30B";picker.caption="A3B  ·  Q4_K_M  ·  Metal"
            }else if let entry=LocalModel.catalog.first(where:{$0.file==m.selected}){
                picker.title=entry.label;picker.caption="Q4_K_M  ·  Metal"
            }
            if name.localizedCaseInsensitiveContains("llama"){picker.caption+="  ·  Built with Llama"}
        }
        picker.toolTip=name.map{$0+"  ·  llama.cpp  ·  Metal"} ?? "导入或下载模型"
        picker.setAccessibilityLabel("当前模型，"+(name ?? "未选择"))
        picker.isEnabled = !working;toggle.isEnabled=valid && !working
        toggle.state=m.automatic ? .on:.off
        for b in actions{b.isEnabled=valid && !working}
        stop.isHidden = !working
        let info=owner.failure.isEmpty ? owner.result:owner.failure
        metricLabel(notice,owner.active ? owner.activity:m.importing || info.isEmpty ? (m.message.isEmpty ? (valid ? "就绪":"未加载模型"):m.message):info)
        notice.toolTip=owner.method.isEmpty || !owner.failure.isEmpty ? notice.stringValue:notice.stringValue+"  ·  "+owner.method
        notice.textColor=owner.failure.isEmpty ? muted:Chrome.multiple
        notice.frame.size.width=working ? 215:292
    }
}
