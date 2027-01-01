import AppKit

extension Studio {
    func verifyArchives() throws {
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer{try? fm.removeItem(at:dir)}
        let old=dir.appendingPathComponent("最近画布.json")
        let current=dir.appendingPathComponent("最近画布.msm")
        let bytes=try Data(contentsOf:URL(fileURLWithPath:"qa/regression/v131-step5.json"))
        try bytes.write(to:old)
        guard Self.recentURL(in:dir)==old else{throw Issue("旧自动存档")}
        let board=NSPasteboard.withUniqueName()
        defer{board.releaseGlobally()}
        func place(_ urls:[URL]){
            board.clearContents()
            board.writeObjects(urls.map{ url -> NSPasteboardItem in
                let item=NSPasteboardItem()
                item.setString(url.absoluteString,forType:.fileURL)
                return item
            })
        }
        let library=URL(fileURLWithPath:"qa/v160/corpus-demo.msmc")
        place([library])
        let initial=sheet
        guard root.archiveProposal(board,mask:.copy) == .copy,root.consumeDrop(board),
              viewer.state["id"] as? String=="train-001",sheet==initial else{throw Issue("拖入语料失败")}
        viewer.close()
        print("Corpus window drop, selection and unchanged project PASS")
        place([old])
        guard root.registeredDraggedTypes.contains(.fileURL) else{throw Issue("拖入类型缺失")}
        guard let group=windowGroup else{throw Issue("缺少窗口管理器")}
        let original=sheet,priorHistory=history
        guard root.archiveProposal(board,mask:.copy) == .copy,root.layer?.borderWidth==2,
              root.consumeDrop(board),root.layer?.borderWidth==0,let migrated=group.active,migrated !== self,
              migrated.sheet.step==5,MSMArchive.suggestedName(migrated.sheet)==current.lastPathComponent else{throw Issue("旧存档拖入失败")}
        try migrated.saveChecked(current)
        let saved=migrated.sheet,raw=try Data(contentsOf:current)
        guard Self.recentURL(in:dir)==current,try Data(contentsOf:old)==bytes,try load(current)==saved,
              MSMArchive.suggestedName(saved)==current.lastPathComponent else{throw Issue("迁移失败")}
        migrated.modify{$0.rate=0.07};migrated.undo()
        guard migrated.sheet==saved,sheet==original,history==priorHistory else{throw Issue("跨窗口撤销")}
        migrated.window.close()
        let upper=dir.appendingPathComponent("训练 1.MSM")
        try raw.write(to:upper)
        place([upper])
        guard root.archiveProposal(board,mask:.move).isEmpty,root.archiveProposal(board,mask:.copy) == .copy,
              root.consumeDrop(board),let file=group.active,file !== self,file.sheet.tiles==saved.tiles,
              file.sheet.archiveName==upper.lastPathComponent else{throw Issue("存档拖入失败")}
        file.window.close()
        place([old,current])
        guard root.archiveProposal(board,mask:.copy) == .copy,root.consumeDrop(board),
              group.studios.count==3,receiveArchives([old,current]),group.studios.count==3,
              sheet==original,history==priorHistory else{throw Issue("多项拖入或重复打开")}
        for child in group.studios where child !== self {child.window.close()}
        guard group.active===self,group.studios.count==1 else{throw Issue("关闭其他窗口")}
        print("Multi-window drops PASS simultaneous archives, duplicate reuse, close and original history")
        place([dir.appendingPathComponent("archive.png")])
        guard root.archiveProposal(board,mask:.copy).isEmpty,!root.consumeDrop(board) else{throw Issue("文件类型")}
        guard raw[11]==2,raw != (try MSMArchive.encode(saved)),raw.range(of:Data("archiveName".utf8))==nil else{throw Issue("封装或随机数未更新")}
        var badHeader=raw
        badHeader[19] ^= 1
        guard (try? MSMArchive.decode(badHeader)) == nil else{throw Issue("错误的长度未拒绝")}
        print("MSM v2 compression, authenticated header, fresh nonce, readback PASS")
        var invalid=saved
        invalid.tiles[0].rows = 0
        let invalidBytes=try MSMArchive.encode(invalid)
        var magic=raw,version=raw,corrupt=raw
        magic[0]=0;version[11]=3;corrupt[corrupt.count-1] ^= 1
        let before=sheet,values=frame.values,grads=frame.grads,undoBefore=history
        for failure in [magic,version,corrupt,Data(raw.dropLast()),Data(raw.prefix(32)),bytes,invalidBytes] {
            try failure.write(to:upper)
            place([upper])
            guard !root.consumeDrop(board),sheet==before,frame.values==values,frame.grads==grads,history==undoBefore else{throw Issue("坏档覆盖了当前训练")}
        }
        do {try MSMArchive.write(invalid,to:current);preconditionFailure("不应写入无效画布")}
        catch {guard try Data(contentsOf:current)==raw else{throw Issue("坏档写入")}}
        print("MSM v2: legacy JSON, autosave migration, window drop, rename, undo, invalid/multiple drops, integrity and graph checks PASS")
    }
}
