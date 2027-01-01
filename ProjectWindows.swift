import AppKit

// One application, one CLI transport. Each document owns its Studio, editor,
// training pipeline, menu state, undo stack and crash-recovery slot.
final class ProjectWindows {
    private(set) var studios=[Studio]()
    private(set) weak var active:Studio?
    var changed:((Studio)->Void)?
    private var serial=0
    private var cascadePoint=NSPoint.zero

    func attach(_ s:Studio) {
        serial+=1
        s.windowIndex=serial
        s.windowGroup=self
        s.projectChanges.otherStudios={ [weak self,weak s] in self?.studios.filter{$0 !== s} ?? [] }
    }
    func register(_ s:Studio) {
        let previous=active
        studios.append(s)
        s.window.tabbingMode = .disallowed
        s.window.isExcludedFromWindowsMenu=true
        if let previous {
            let w=previous.window!
            if !w.styleMask.contains(.fullScreen),let screen=w.screen {
                let area=screen.visibleFrame
                let size=NSSize(width:min(w.frame.width,area.width),height:min(w.frame.height,area.height))
                let origin=NSPoint(x:w.frame.minX,y:w.frame.maxY)
                if cascadePoint == .zero || !area.contains(cascadePoint) {cascadePoint=origin}
                s.window.setFrame(NSRect(origin:w.frame.origin,size:size),display:false)
                cascadePoint=s.window.cascadeTopLeft(from:cascadePoint)
                if s.window.frame.origin == w.frame.origin {
                    cascadePoint=s.window.cascadeTopLeft(from:cascadePoint)
                }
                s.root.layoutSubtreeIfNeeded()
            }
        }
        s.modelModeChanged={ [weak self,weak s] in
            guard let self,let s,self.active===s else{return}
            self.changed?(s)
        }
        s.didChooseProject=s.modelModeChanged
        if !s.testing {s.trainingStatus=TrainingStatus(s)}
        activate(s)
    }
    func activate(_ s:Studio) {
        guard studios.contains(where:{$0===s}),active !== s else{return}
        active?.modeItems.removeAll()
        active=s
        if s.root.modelView==nil {s.welcome?.panel.reload()}
        changed?(s)
    }
    func reveal(_ s:Studio) {
        activate(s)
        if s.welcome != nil && s.root.modelView==nil {s.presentChooserIfNeeded()}
        else{s.showWorkspace()}
    }
    func remove(_ s:Studio) {
        studios.removeAll{$0===s}
        s.didChooseProject=nil
        s.modelModeChanged=nil
        s.windowGroup=nil
        guard active===s else{return}
        active=nil
        let front=NSApp.orderedWindows.lazy.compactMap{window in self.studios.first{$0.window===window}}.first
        if let next=front ?? studios.last(where:{!$0.workspaceInBackground}) ?? studios.last {activate(next)}
    }
    func newWindow(from source:Studio)throws->Studio {
        // Only immutable pipelines and the thread-safe command queue are shared.
        let s=Studio(source.engine)
        attach(s)
        if s.testing {s.recents=source.recents}
        try s.start(choosing:true)
        register(s)
        return s
    }
    func showNewWindow(from source:Studio) {
        do {reveal(try newWindow(from:source))}
        catch {source.tell(error.localizedDescription)}
    }
    private func destination(_ source:Studio)throws->Studio {
        if source.welcome != nil && source.root.modelView==nil {return source}
        return try newWindow(from:source)
    }
    private func rollback(_ target:Studio,to previous:Studio?) {
        // A failed open may never have ordered its window onscreen. Do not
        // depend on AppKit's window ordering to restore the user's focus.
        target.window.close()
        if studios.contains(where:{$0===target}) {
            remove(target)
            target.disposeWorkspace()
        }
        if let previous {activate(previous)}
    }
    func create(_ sheet:Sheet,from source:Studio)throws {
        let previous=active
        let target=try destination(source)
        do {
            try target.apply(sheet,compare:false,confirmSwitch:true)
            target.canvas.resetView()
            reveal(target)
        } catch {
            if target !== source {rollback(target,to:previous)}
            throw error
        }
    }
    func open(_ urls:[URL],from source:Studio)->Bool {
        guard !urls.isEmpty,NSApp.modalWindow==nil,source.window.attachedSheet==nil else{return false}
        var success=true
        var failures=[String]()
        for url in urls {
            let model=RecentProjects.isModel(url)
            if url.isFileURL && url.pathExtension.lowercased()=="msmc" {
                if !source.receiveInWindow(url) {success=false}
                continue
            }
            guard model || MSMArchive.accepts(url) else{
                failures.append(url.lastPathComponent+" 不是支持的工程或模型")
                continue
            }
            let file=url.standardizedFileURL.resolvingSymlinksInPath()
            if let owner=studios.first(where:{$0.ownsDocument(file) || $0.openedFile==file}) {
                if !owner.isRecoveryFile(file) && (owner.welcome==nil || owner.assistant.viewer?.url != nil) {owner.recents.record(file)}
                reveal(owner)
                continue
            }
            do {
                let previous=active
                let target=try destination(source)
                if target.receiveInWindow(url) {
                    target.openedSource=(target.liveProject,file)
                    reveal(target)
                } else {
                    let detail=target.note
                    if target !== source {rollback(target,to:previous)}
                    failures.append(url.lastPathComponent+" · "+(detail.isEmpty ? "无法打开":detail))
                }
            } catch {failures.append(error.localizedDescription)}
        }
        if let first=failures.first {
            let s=active ?? source
            let message=failures.count==1 ? first:"\(failures.count) 个文件未打开 · "+first
            if let graph=s.canvas.model {s.root.notice.show(message,model:graph)}
            else{s.tell(message)}
        }
        return success && failures.isEmpty
    }
}

extension Studio {
    var windowDisplayName:String {sheet.archiveName ?? (windowIndex<=1 ? "未命名":"未命名 \(windowIndex)")}
    var windowMenuTitle:String {
        if root.modelView != nil {return openedFile?.lastPathComponent ?? "打开模型…"}
        return welcome==nil ? windowDisplayName:"选择工程"
    }
    var openedFile:URL? {
        if let viewer=assistant.viewer,viewer.isPresented,let file=viewer.url{return file}
        if let document=projectChanges.documents[liveProject] {return document.url}
        guard let (id,file)=openedSource,id==liveProject else{return nil}
        if RecentProjects.isModel(file) && (assistant.viewer?.isPresented != true || assistant.viewer?.job==nil) {return nil}
        return file
    }
    func createProject(_ snapshot:Sheet)throws {
        if let windowGroup {try windowGroup.create(snapshot,from:self)}
        else {try apply(snapshot,compare:false,confirmSwitch:true);canvas.resetView()}
    }
}
