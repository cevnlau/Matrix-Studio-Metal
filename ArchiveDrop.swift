import AppKit

// Route Finder, the Dock and the canvas through the same document dispatcher.
extension Studio {
    @discardableResult
    func receiveArchives(_ urls:[URL]) -> Bool {
        if let windowGroup {return windowGroup.open(urls,from:self)}
        guard urls.count==1,let url=urls.first else{tell("请一次打开一份文件。");return false}
        return receiveInWindow(url)
    }
    func receiveInWindow(_ url:URL)->Bool {
        if url.isFileURL,url.pathExtension.lowercased()=="gguf" {
            guard !editPending else{tell("表格正在更新，请稍后再打开模型");return false}
            assistant.inspector.open(url);return true
        }
        if url.isFileURL,url.pathExtension.lowercased()=="msmc" {
            do{try viewer.open(url);return true}
            catch{tell(error.localizedDescription);return false}
        }
        guard MSMArchive.accepts(url) else {
            tell("请一次打开一份 MSM、MSMC、GGUF 或旧版 JSON 文件。")
            return false
        }
        guard NSApp.modalWindow == nil,window.attachedSheet == nil else{return false}
        if window.isMiniaturized {window.deminiaturize(nil)}
        if welcome==nil && !testing {window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)}
        return openArchive(url,recovering:isRecoveryFile(url))
    }
}

extension Root {
    static func droppedURL(_ board:NSPasteboard) -> URL? {
        guard let items=board.pasteboardItems,items.count==1,
              let file=items[0].string(forType:.fileURL),
              let url=URL(string:file),MSMArchive.accepts(url) || (url.isFileURL && ["msmc","gguf"].contains(url.pathExtension.lowercased())) else{return nil}
        return url
    }
    static func droppedFiles(_ board:NSPasteboard,allowMany:Bool)->[URL]? {
        if let file=droppedURL(board){return [file]}
        guard allowMany,let items=board.pasteboardItems,!items.isEmpty else{return nil}
        let urls=items.compactMap{$0.string(forType:.fileURL).flatMap(URL.init(string:))}
        guard urls.count==items.count,urls.allSatisfy({MSMArchive.accepts($0) || RecentProjects.isModel($0)}) else{return nil}
        return urls
    }
    func markArchiveDrop(_ active:Bool){
        layer?.borderColor=Chrome.focus.cgColor
        layer?.borderWidth=active ? 2:0
    }
    func archiveProposal(_ board:NSPasteboard,mask:NSDragOperation)->NSDragOperation {
        let valid = mask.contains(.copy) && Self.droppedFiles(board,allowMany:studio.windowGroup != nil) != nil
        markArchiveDrop(valid)
        return valid ? .copy:[]
    }
    @discardableResult
    func consumeDrop(_ board:NSPasteboard)->Bool {
        markArchiveDrop(false)
        guard let urls=Self.droppedFiles(board,allowMany:studio.windowGroup != nil) else{return false}
        return studio.receiveArchives(urls)
    }
}
