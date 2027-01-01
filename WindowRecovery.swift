import AppKit

extension Studio {
    func ownsDocument(_ url:URL)->Bool {
        projectChanges.documents[liveProject]?.matches(url) == true
    }

    private var recoveryDirectory:URL {
        savedURL.deletingLastPathComponent().appendingPathComponent("Window Recovery",isDirectory:true)
    }

    func isRecoveryFile(_ url:URL)->Bool {
        let file=url.standardizedFileURL.resolvingSymlinksInPath()
        let primary=savedURL.standardizedFileURL.resolvingSymlinksInPath()
        return file==primary || file==primary.deletingPathExtension().appendingPathExtension("json") ||
            file.deletingLastPathComponent().path==recoveryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // Check on each write, including Save As, close, and undo across a document
    // switch. Ownership may have changed since the file picker was opened.
    func checkSaveDestination(_ url:URL)throws {
        if isRecoveryFile(url) {throw Issue("这是自动恢复位置，请另选文件保存")}
        if projectChanges.otherStudios().contains(where:{$0.ownsDocument(url)}) {
            throw Issue("该工程已在其他窗口打开，请另选文件保存")
        }
    }

    // The first writer retains the legacy recovery location. Later writers
    // reserve independent URLs even if the primary window is minimized or
    // training in the background. Assignment is serialized on the main loop.
    var windowRecoveryURL:URL {
        if let slot=projectChanges.recoverySlot,
           slot==savedURL || slot.deletingLastPathComponent().path==recoveryDirectory.path {return slot}
        let slot:URL
        if projectChanges.otherStudios().contains(where:{$0.projectChanges.recoverySlot==savedURL}) {
            let name=(sheet.archiveName ?? sheet.title).replacingOccurrences(of:"/",with:"-")
            let title=String(decoding:name.utf8.prefix(96),as:UTF8.self)
            slot=recoveryDirectory.appendingPathComponent(title+" – "+UUID().uuidString+".msm")
        }else{slot=savedURL}
        projectChanges.recoverySlot=slot
        return slot
    }

    // Cleanly closed secondary windows leave no files here. Offer interrupted
    // sessions separately from the recent-file history and exclude live slots.
    func addRecoveryItems(to menu:NSMenu) {
        guard !testing || projectChanges.testRecovery != nil else{return}
        let dir=recoveryDirectory
        let keys:Set<URLResourceKey>=[.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey]
        guard let files=try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys)) else{return}
        let reserved=Set(([self]+projectChanges.otherStudios()).compactMap{$0.projectChanges.recoverySlot?.lastPathComponent})
        let available=files.compactMap { file -> (URL,Date,String)? in
            let stem=file.deletingPathExtension().lastPathComponent
            guard file.pathExtension=="msm",UUID(uuidString:String(stem.suffix(36))) != nil,
                  !reserved.contains(file.lastPathComponent),let attributes=try? file.resourceValues(forKeys:keys),
                  attributes.isRegularFile==true,attributes.isSymbolicLink != true,
                  let date=attributes.contentModificationDate else{return nil}
            return (file,date,String(stem.dropLast(39)))
        }.sorted{$0.1>$1.1}
        guard !available.isEmpty else{return}
        let submenu=NSMenu(title:"恢复其他窗口")
        for (file,date,name) in available {
            let title=(name.isEmpty ? "未命名":name)+"   "+date.formatted(date:.abbreviated,time:.standard)
            let item=MenuItem(title){[weak self] in self?.receiveArchives([file])}
            item.toolTip=file.path
            submenu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle:submenu.title,action:nil,keyEquivalent:"").submenu=submenu
    }
}
