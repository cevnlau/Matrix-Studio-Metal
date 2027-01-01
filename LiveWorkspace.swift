import AppKit

extension Sheet {
    mutating func setVocabulary(_ e:ObjectMap)throws {
        try e.only("action words")
        guard let names=e["words"] as? [String],names.count<=4096,
              names.allSatisfy({!$0.isEmpty && $0.count<=128 && !$0.contains("\0")}),
              Set(names).count==names.count else {
            throw LiveFault("词表需为不重复的字符串数组，最多 4096 项，每词 1 到 128 字","invalid_words")
        }
        if names==words {return}
        words=names
    }

    // Check the final graph, not the transient shapes between edits in one batch.
    func checkNames(_ edits:[ObjectMap],plan:Plan)throws {
        var names=Set<Int>()
        for e in edits where e["rowNames"] != nil || e["columnNames"] != nil {
            names.insert(try e.int("id"))
        }
        for t in tiles where names.contains(t.id) {
            let d=plan.shapes[t.id] ?? Shape(t.rows,t.cols)
            guard (t.rowNames?.count ?? 0)<=d.r,(t.columnNames?.count ?? 0)<=d.c else {
                throw LiveFault(t.name+" 的行列名超出 \(d.r) × \(d.c)","invalid_labels")
            }
        }
        if edits.contains(where:{$0["action"] as? String=="words"}) {
            for t in tiles where t.op.embedding {
                guard let source=t.wires[0],let size=plan.shapes[source] else{continue}
                let n=t.op == .lookupRows ? size.r:size.c
                guard n==words.count else{throw LiveFault(t.name+" 的词轴为 \(n)，词表有 \(words.count) 项","vocabulary_mismatch")}
            }
            if let g=textGraph,let d=plan.shapes[g.probabilities.id],d.r != words.count {
                throw LiveFault("输出词表与词条数量不一致","vocabulary_mismatch")
            }
        }
    }
}
extension Tile {
    mutating func setLabels(_ e:ObjectMap)throws {
        for key in ["rowNames","columnNames"] where e[key] != nil {
            guard let labels=e[key] as? [String],labels.count<=4096,
                  labels.allSatisfy({$0.count<=128 && !$0.contains("\0")}) else {
                throw LiveFault(key+" 需为字符串数组，每项最多 128 字","invalid_labels")
            }
            let row=key=="rowNames"
            if !labels.isEmpty && (inputRole == .vocabulary || (row && (inputRole == .tokens || inputRole == .rowWeights)) || (!row && inputRole == .columnWeights)) {
                throw LiveFault("该轴由词库和词号生成，请用 words 设置词条","derived_axis")
            }
            if row {rowNames=labels.isEmpty ? nil:labels}
            else {columnNames=labels.isEmpty ? nil:labels}
        }
    }
}

extension Studio {
    func switchLiveProject(_ q:ObjectMap,open:Bool)throws->ObjectMap {
        guard !busy && !running else{throw LiveFault("切换前请先暂停训练","busy")}
        var next:Sheet,openedURL:URL?
        if open {
            let path=try q.text("path",limit:4096)
            guard path.hasPrefix("/"),path.lowercased().hasSuffix(".msm") else{throw LiveFault("需要 MSM 绝对路径")}
            let url=URL(fileURLWithPath:path)
            let file=url.standardizedFileURL.resolvingSymlinksInPath()
            guard !projectChanges.otherStudios().contains(where:{$0.ownsDocument(file) || $0.openedFile==file}) else{
                throw LiveFault("文件已在另一个窗口打开，请查询 windows 并指定对应工程","already_open")
            }
            next=try load(url)
            openedURL=url
            next.archiveName=url.lastPathComponent
        } else {
            next=Sheet(title:try q["title"]==nil ? "空白工程":q.text("title"),tiles:[])
        }
        // Preserve the old document independently of the rolling autosave and undo stack.
        var reply:ObjectMap=["previousProject":liveProject]
        let testDir=testing ? ProcessInfo.processInfo.environment["MSM_QA_BACKUPS"]:nil
        if (!testing || testDir != nil) && (!sheet.tiles.isEmpty || !sheet.words.isEmpty || !(sheet.plots ?? []).isEmpty) {
            let dir=testDir.map{URL(fileURLWithPath:$0,isDirectory:true)} ?? savedURL.deletingLastPathComponent().appendingPathComponent("CLI Backups",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            let url=dir.appendingPathComponent(UUID().uuidString+".msm")
            try MSMArchive.write(sheet,to:url)
            reply["backup"]=url.path
        }
        try apply(next,compare:false)
        if let openedURL {
            openedSource=(liveProject,openedURL.standardizedFileURL.resolvingSymlinksInPath())
            markSaved(at:openedURL)
            recents.record(openedURL)
        }
        canvas.detail=nil
        canvas.resetView()
        autosave()
        return reply
    }

    // All three arrays belong to one main-thread frame. Move JSON and CSV expansion
    // off the UI thread, keeping even a two-million-cell matrix within the wire limit.
    func liveSnapshot(_ id:Int)throws->ObjectMap {
        guard let tile=sheet.at(id),let d=plan.shapes[id],let values=frame.values[id] else{
            throw LiveFault("表不存在或尚未计算","not_found")
        }
        func pack(_ a:[Float])->String { a.withUnsafeBytes{Data($0).base64EncodedString()} }
        var result:ObjectMap=["encoding":"float32-le","id":id,"name":tile.name,"op":String(describing:tile.op),
                              "rows":d.r,"cols":d.c,"values":pack(values),
                              "rowNames":(0..<d.r).map{row(tile,$0)},"columnNames":(0..<d.c).map{column(tile,$0)}]
        if let gradients=frame.grads[id]{result["gradients"]=pack(gradients)}
        else if let partial=frame.partialProbability,partial.id==id {
            // Older clients omit this array rather than exporting missing cells as zeros.
            result["partialGradients"]=pack(partial.values)
            result["missingGradientIndices"]=partial.missing.sorted()
        }
        if let delta=changes[id]{result["changes"]=pack(delta)}
        return result
    }

    // Only foreground cards and title bars occlude content. A group background
    // intentionally contains its members and must never count as a collision.
    func liveLayout(_ candidate:Sheet,_ plan:Plan)->ObjectMap {
        struct Item {
            let rect:CGRect,ref:ObjectMap
            init(_ rect:CGRect,_ ref:ObjectMap){self.rect=rect;self.ref=ref}
        }
        var items=[Item](),frames=[Int:CGRect]()
        for t in candidate.tiles {
            let rect=canvas.cardRect(t,plan:plan)
            frames[t.id]=rect
            items.append(Item(rect,["type":"table","id":t.id,"name":t.name]))
        }
        for p in candidate.plots ?? [] {
            items.append(Item(p.box,["type":"plot","key":p.id.uuidString,"kind":p.kind.rawValue,"sources":p.sources]))
        }
        for g in candidate.groups ?? [] {
            let box=g.members.compactMap{frames[$0]}.reduce(CGRect.null){$0.union($1)}
            if box.isNull{continue}
            let hull=Canvas.paddedGroupRect(box)
            let title=Canvas.groupHeaderRect(g.margins?.expanded(hull) ?? hull)
            items.append(Item(title,["type":"groupHeader","id":g.id,"name":g.name]))
        }
        var pairs=[ObjectMap](),count=0
        items.sort{$0.rect.minX<$1.rect.minX}
        for (i,a) in items.enumerated() {
            for b in items.dropFirst(i+1) {
                if b.rect.minX>=a.rect.maxX{break}
                let area=a.rect.intersection(b.rect)
                guard !area.isNull,area.width>0,area.height>0 else{continue}
                count+=1
                if pairs.count<256 {
                    pairs.append(["a":a.ref,"b":b.ref,"x":area.minX,"y":area.minY,"width":area.width,"height":area.height])
                }
            }
        }
        return ["clear":count==0,"count":count,"overlaps":pairs,"truncated":count>pairs.count]
    }
}

extension Studio {
    func checkedLayout(_ layout:ObjectMap,query:ObjectMap)throws->ObjectMap {
        var result:ObjectMap=["layout":layout]
        if let flag=query["strict"] {
            guard let v=flag as? NSNumber,CFGetTypeID(v)==CFBooleanGetTypeID() else{throw LiveFault("strict 需为布尔值")}
            if v.boolValue,layout["clear"] as? Bool==false {
                result["code"]="layout_overlap";result["error"]="工程有重叠，未提交"
            }
        }
        return result
    }
}
