import AppKit

enum CloseChoice { case save, discard, cancel }

final class ProjectClosePanel:Overlay {
    let save=StudioButton(.primary,"保存",nil){NSApp.stopModal(withCode:.OK)}
    let cancel=StudioButton(.secondary,"取消",nil){NSApp.stopModal(withCode:.cancel)}
    let discard=StudioButton(.destructive,"不保存",nil){NSApp.stopModal(withCode:.alertSecondButtonReturn)}
    init(_ project:String) {
        super.init(frame:Rect(x:0,y:0,width:352,height:140))
        let name=label(project.isEmpty ? "未命名工程":project,16)
        name.font=ui(16,.semibold)
        name.usesSingleLineMode=true
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip=project
        let question=label("要保存本次更改吗？",13,muted)
        put(name,74,19,258,23)
        put(question,74,44,258,20)
        save.keyEquivalent="\r"
        cancel.keyEquivalent="\u{1b}"
        discard.keyEquivalent="d"
        discard.keyEquivalentModifierMask=[.command]
        discard.toolTip="放弃本次更改  ⌘D"
        cancel.toolTip="返回工程  Esc"
        save.toolTip="保存工程  ↩"
        put(discard,20,85,94,34)
        put(cancel,134,85,94,34)
        put(save,238,85,94,34)
        save.nextKeyView=discard;discard.nextKeyView=cancel;cancel.nextKeyView=save
    }
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ r:Rect){
        Chrome.panel.setFill();bounds.fill()
        ProjectDocument.draw(in:Rect(x:24,y:21,width:34,height:43))
    }
    func makePanel(in parent:NSWindow)->NSPanel {
        let p=NSPanel(contentRect:bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        p.title="保存工程"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent=true
        p.titlebarSeparatorStyle = .none
        p.isReleasedWhenClosed=false
        p.contentView=self
        p.defaultButtonCell=save.cell as? NSButtonCell
        if parent.isVisible && !parent.isMiniaturized {
            p.setFrameOrigin(Pt(x:parent.frame.midX-p.frame.width/2,y:parent.frame.midY-p.frame.height/2))
        }else{p.center()}
        return p
    }
    func ask(in parent:NSWindow)->CloseChoice {
        let panel=makePanel(in:parent)
        panel.prepareVerificationModal()
        defer{panel.orderOut(nil)}
        switch NSApp.runModal(for:panel) {
        case .OK:return .save
        case .alertSecondButtonReturn:return .discard
        default:return .cancel
        }
    }
}

// Keep the explicitly saved state separate from the rolling recovery file.
// Comparison only happens on document transitions, never on a training frame.
final class ProjectChanges {
    struct Document:Equatable {
        let url:URL
        private let volume:UInt64,number:UInt64,modified:Date
        init?(_ path:URL) {
            let file=path.standardizedFileURL.resolvingSymlinksInPath()
            guard file.pathExtension.lowercased()=="msm",
                  !file.path.hasPrefix(Bundle.main.bundleURL.path+"/Contents/Resources/"),
                  let info=try? FileManager.default.attributesOfItem(atPath:file.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let volume=info[.systemNumber] as? NSNumber,let number=info[.systemFileNumber] as? NSNumber,
                  let date=info[.modificationDate] as? Date else{return nil}
            url=file;self.volume=volume.uint64Value;self.number=number.uint64Value;modified=date
        }
        var target:URL? {
            guard Document(url)==self,FileManager.default.isWritableFile(atPath:url.path) else{return nil}
            return url
        }
        func matches(_ path:URL)->Bool {
            if path.standardizedFileURL.resolvingSymlinksInPath()==url {return true}
            // A second name (hard link or different capitalization) can point
            // at the same open file. Its modification time may have changed.
            guard let info=try? FileManager.default.attributesOfItem(atPath:path.resolvingSymlinksInPath().path) else{return false}
            return (info[.systemNumber] as? NSNumber)?.uint64Value==volume &&
                (info[.systemFileNumber] as? NSNumber)?.uint64Value==number
        }
    }
    var documents=[String:Document]()
    var saved=[String:Sheet]()
    var reviewing=false
    var closed=false
    var otherStudios:()->[Studio]={[]}
    var recoverySlot:URL?
    var recovery:(owner:String,url:URL,previous:Data?,written:Data)?
    var testRecovery:URL?
    var testChoice:(()->CloseChoice)?
    var testDestination:(()->URL?)?
}

extension Studio {
    var needsSave:Bool {
        guard canAutosave else{return false}
        guard var original=projectChanges.saved[liveProject] else{return true}
        original.archiveName=sheet.archiveName
        return original != sheet
    }
    func markSaved(at url:URL){
        let record=ProjectChanges.Document(url)
        projectChanges.documents[liveProject]=isRecoveryFile(url) ? nil:record
        projectChanges.saved[liveProject]=sheet
    }
    func writeRecovery(_ snapshot:Sheet)throws {
        let url=windowRecoveryURL
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let prior=projectChanges.recovery
        let previous:Data?
        if prior?.owner==liveProject && prior?.url==url {previous=prior?.previous}
        else if projectChanges.saved[liveProject] != nil {previous=nil}
        else if FileManager.default.fileExists(atPath:url.path) {previous=try Data(contentsOf:url)}
        else{previous=nil}
        let bytes=try MSMArchive.encode(snapshot)
        try bytes.write(to:url,options:.atomic)
        projectChanges.recovery=(liveProject,url,previous,bytes)
    }
    private func finishRecovery(discard:Bool,closing:Bool)throws {
        guard let entry=projectChanges.recovery,entry.owner==liveProject else{return}
        // Never touch another process's newer recovery or an explicit project file.
        let url=entry.url
        let temporary=url != savedURL
        guard temporary || discard else{return}
        guard FileManager.default.fileExists(atPath:url.path),try Data(contentsOf:url)==entry.written else{return}
        if temporary {
            // If the original owner has already closed, leave the final
            // window's confirmed state at the standard startup location.
            if closing && projectChanges.otherStudios().allSatisfy({$0.projectChanges.closed}) {
                if !discard {try entry.written.write(to:savedURL,options:.atomic)}
                else if let saved=projectChanges.saved[liveProject] {try MSMArchive.write(saved,to:savedURL)}
            }
            try FileManager.default.removeItem(at:url)
        }
        else if let saved=projectChanges.saved[liveProject] {try MSMArchive.write(saved,to:url)}
        else if let previous=entry.previous {try previous.write(to:url,options:.atomic)}
        else{try FileManager.default.removeItem(at:url)}
        projectChanges.recovery=nil
    }
    func confirmChanges(closing:Bool)->Bool {
        Self.review([self],closing:closing)
    }
    static func confirmTermination(_ studios:[Studio])->Bool {
        review(studios,closing:true)
    }
    // The modal loop can run other windows' callbacks. Freeze all candidates
    // before the first prompt. A later cancellation must not commit an earlier
    // discard, disable a window's autosave, or leave its training paused.
    private static func review(_ studios:[Studio],closing:Bool)->Bool {
        for s in studios {
            guard !s.editPending else{s.tell("表格正在更新，请完成后再关闭或切换工程");return false}
            guard !s.projectChanges.reviewing else{return false}
        }
        let active=studios.filter{!$0.projectChanges.closed && $0.canAutosave && (!$0.testing || $0.projectChanges.testChoice != nil)}
        let resume=active.filter(\.running)
        for s in active {s.projectChanges.reviewing=true;s.stop(persist:false)}
        var accepted=false
        defer{
            for s in active {
                s.projectChanges.reviewing=false
                if accepted {s.projectChanges.closed=closing}
            }
            if !accepted {for s in resume {s.train(true)}}
        }
        var decisions=[(Studio,Bool)]()
        for s in active {
            if !s.needsSave {
                if closing || s.projectChanges.recovery?.owner==s.liveProject {s.autosave()}
                decisions.append((s,false))
                continue
            }
            let choice:CloseChoice
            if s.testing,let choose=s.projectChanges.testChoice {choice=choose()}
            else {
                var name=s.sheet.archiveName ?? s.sheet.title
                if s.windowIndex>0 && s.projectChanges.otherStudios().contains(where:{($0.sheet.archiveName ?? $0.sheet.title)==name}) {
                    name+="  ·  窗口 "+String(s.windowIndex)
                }
                choice=ProjectClosePanel(name).ask(in:s.window)
            }
            switch choice {
            case .cancel:return false
            case .save:guard s.save() else{return false}
            case .discard:break
            }
            decisions.append((s,choice == .discard))
        }
        for (s,discard) in decisions {
            do {try s.finishRecovery(discard:discard,closing:closing)}
            catch {s.tell(error.localizedDescription);return false}
        }
        accepted=true
        return true
    }
}

