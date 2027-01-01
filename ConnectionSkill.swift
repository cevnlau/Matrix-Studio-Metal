import AppKit

struct SkillPin:Codable,Hashable {
    let table:Int,slot:Int // zero-based slot on receiving table
}
struct SkillPort:Codable,Equatable {
    let id:String // in1, in2, out1 ...
    var name:String
    let table:Int? // original source or nil if pending
    var pins:[SkillPin] // all internal receiving slots; outputs have none
    let rows:Int?,cols:Int?
    var embedded=false // replaceable default provided within the skill
}
struct ConnectionSkill:Codable,Equatable {
    var format=1
    let id:String // UUID string, or "carry"
    var name:String,summary:String,evidence:String
    var tiles:[Tile],words:[String],inputs:[SkillPort],outputs:[SkillPort]
    var tintID:String?
    var pluginID:String?,pluginVersion:String?
    var builtin:Bool {UUID(uuidString:id)==nil}
}
struct SkillInsertion {
    let group:Int, mapping:[Int:Int],outputs:[String:Int] // original to new; out1 to inserted table ID
}

// Bind names to actual local pins and table IDs. The enclosing group remains
// a regular editable TileGroup; no reference to the library is needed to run.
struct SkillInstance:Codable,Equatable {
    let id:String
    let inputs:[SkillPort],outputs:[SkillPort]
    var pluginID:String?,pluginVersion:String?
}

extension ConnectionSkill {
    func validate()throws {
        guard format==1,builtin || UUID(uuidString:id) != nil,(2...256).contains(tiles.count),
              !name.isEmpty,name.count<=48,!name.contains("\0"),summary.count<=2000,evidence.count<=16000,
              CanvasColors.isValid(tintID) else{throw Issue("请检查连接组的名称、表格数量和说明长度")}
        let draft=Sheet(title:name,tiles:tiles,words:words)
        _=try draft.plan()
        var seen=Set<SkillPin>()
        for (ports,prefix) in [(inputs,"in"),(outputs,"out")] {
            let ids=Set(ports.map(\.id))
            var names=Set<String>()
            for (i,p) in ports.enumerated() {
                guard p.id==prefix+String(i+1),(1...48).contains(p.name.count),
                      !p.name.contains("\0"),!p.name.contains("\n"),
                      names.insert(p.name).inserted,!ids.contains(p.name) || p.id==p.name
                else{throw Issue("同类端口名须唯一，最多 48 字，不能占用其他端口的编号")}
                if prefix=="out" {
                    guard p.pins.isEmpty,!p.embedded,let table=p.table,draft.at(table) != nil else{throw Issue("缺少连接组输出表")}
                    continue
                }
                if p.embedded {
                    guard let table=p.table,let t=draft.at(table),t.op == .input || t.op == .target,
                          t.wires.isEmpty,t.inputRole==nil else{throw Issue("默认输入必须来自组内的独立输入表")}
                }
                guard !p.pins.isEmpty else{throw Issue("输入端口缺少去向")}
                for pin in p.pins {
                    guard let t=draft.at(pin.table),t.wires.indices.contains(pin.slot),
                          t.wires[pin.slot]==(p.embedded ? p.table:nil),seen.insert(pin).inserted
                    else{throw Issue("连接组输入端口与内部连线不一致")}
                }
            }
        }
    }

    func resolve<T>(_ values:[String:T],ports:[SkillPort])throws->[String:T] {
        var result=[String:T]()
        for (key,value) in values {
            guard let port=ports.first(where:{$0.id==key || $0.name==key}) else{throw Issue("找不到端口「\(key)」")}
            guard result[port.id]==nil else{throw Issue("同一端口不能绑定两次")}
            result[port.id]=value
        }
        return result
    }
}

extension Studio {
    private var skillDirectory:URL {
        if testing {
            let path=ProcessInfo.processInfo.environment["MSM_QA_BACKUPS"]
            let base=projectChanges.testRecovery?.deletingLastPathComponent()
                ?? path.map{URL(fileURLWithPath:$0,isDirectory:true)}
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("MSM-test-\(getpid())")
            return base.appendingPathComponent("Skills",isDirectory:true)
        }
        return savedURL.deletingLastPathComponent().appendingPathComponent("Skills",isDirectory:true)
    }

    private func readSkill(_ url:URL)throws->ConnectionSkill {
        let data=try Data(contentsOf:url,options:.mappedIfSafe)
        let value=try JSONDecoder().decode(ConnectionSkill.self,from:MSMArchive.decodePayload(data))
        guard !value.builtin,url.deletingPathExtension().lastPathComponent==value.id else{throw Issue("连接组编号不一致")}
        try value.validate()
        return value
    }

    func connectionSkills()throws->[ConnectionSkill] {
        var result=try [CarrySkill.make(),CarrySkill.example()]+PluginRegistry.shared.skills
        let fm=FileManager.default
        guard fm.fileExists(atPath:skillDirectory.path) else{return result}
        let files=try fm.contentsOfDirectory(at:skillDirectory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        var saved=[ConnectionSkill]()
        for url in files where url.pathExtension=="msmskill" {
            // One damaged file must not make the rest of the library inaccessible.
            do {saved.append(try readSkill(url))}
            catch {NSLog("MSM 连接组读取失败 %@ %@",url.lastPathComponent,error.localizedDescription)}
        }
        result+=saved.sorted{$0.name.localizedStandardCompare($1.name) == .orderedAscending}
        return result
    }

    func connectionSkill(_ id:String)throws->ConnectionSkill {
        let all=try connectionSkills()
        // A plug-in can be enabled after a local entry with the same name
        // was saved. A name is only a safe selector when it is unique.
        if let exact=all.first(where:{$0.id==id}) {return exact}
        let matches=all.filter{$0.name==id}
        guard let skill=matches.first else{throw Issue("找不到连接组「\(id)」")}
        guard matches.count==1 else{
            throw Issue("有多个连接组名为「\(id)」，请用 skill list 确认来源并指定 ID。可选 ID 为 "+matches.map(\.id).joined(separator:"、"))
        }
        return skill
    }

    @discardableResult func saveSkill(_ skill:ConnectionSkill)throws->ConnectionSkill {
        try checkSkillEditor()
        var value=skill
        value.name=value.name.trimmingCharacters(in:.whitespacesAndNewlines)
        for i in value.inputs.indices {value.inputs[i].name=value.inputs[i].name.trimmingCharacters(in:.whitespacesAndNewlines)}
        for i in value.outputs.indices {value.outputs[i].name=value.outputs[i].name.trimmingCharacters(in:.whitespacesAndNewlines)}
        try value.validate()
        guard !value.builtin,try !connectionSkills().contains(where:{$0.id==value.id || $0.name==value.name || $0.id==value.name})
        else{throw Issue("连接组名称已存在，请换一个名称")}
        let bytes=try MSMArchive.encodeValue(value)
        guard try JSONDecoder().decode(ConnectionSkill.self,from:MSMArchive.decodePayload(bytes))==value
        else{throw Issue("连接组读回校验失败")}
        try FileManager.default.createDirectory(at:skillDirectory,withIntermediateDirectories:true)
        let file=skillDirectory.appendingPathComponent(value.id).appendingPathExtension("msmskill")
        try bytes.write(to:file,options:.atomic)
        return value
    }

    func runCarryDemo()throws->(text:String,details:ObjectMap) {
        try checkSkillEditor()
        return try CarrySkill.run(engine)
    }

    func checkSkillEditor()throws {
        guard welcome==nil,feed==nil,root.modelView==nil,!projectChanges.closed,!projectChanges.reviewing,
              !busy,!running,!editPending else{throw Issue("请先在可编辑工程中暂停训练，等待表格更新完成")}
    }

    func skillDraft(_ ids:Set<Int>)throws->ConnectionSkill {
        try checkSkillEditor()
        let chosen=sheet.tiles.filter{ids.contains($0.id)}
        guard ids.count>=2,chosen.count==ids.count else{throw Issue("请选择至少两张有效的表格或一个多表组")}
        let group=sheet.groups?.first{Set($0.members)==ids}
        let previous=group?.skill
        var usedInside=Set<Int>(),usedOutside=Set<Int>()
        for t in sheet.tiles {
            if ids.contains(t.id){usedInside.formUnion(t.wires.compactMap{$0})}
            else{usedOutside.formUnion(t.wires.compactMap{$0})}
        }
        for p in sheet.plots ?? [] {usedOutside.formUnion(p.sources)}
        var ports=[SkillPort](),outputs=[SkillPort]()
        var pinsBySource=[Int:Int](),pending=[String:Int](),tiles=[Tile]()
        let left=chosen.map(\.x).min()!,top=chosen.map(\.y).min()!
        // Visit receiving tables and ports in sheet order. All uses of the
        // same external source become one named input, including fan-out.
        for original in chosen {
            var t=original
            t.x-=left;t.y-=top
            if let shape=plan.shapes[t.id] {t.rows=shape.r;t.cols=shape.c}
            t.remapReserved{ids.contains($0) ? $0:nil}
            for (index,id) in original.wires.enumerated() {
                let pin=SkillPin(table:t.id,slot:index)
                let source=id.flatMap{sheet.at($0)}
                let embedded=id.map(ids.contains) ?? false
                if embedded {
                    guard let source,source.inputRole==nil,source.wires.isEmpty,
                          source.op == .input || source.op == .target else{continue}
                }else{t.wires[index]=nil}
                if let key=id,let existing=pinsBySource[key] {
                    ports[existing].pins.append(pin)
                    continue
                }
                let prior=previous?.inputs.first{$0.pins.contains(pin)}
                // Preserve a disconnected fan-out when saving an inserted group again.
                if id == nil,let prior {
                    if let existing=pending[prior.id] {
                        ports[existing].pins.append(pin)
                        continue
                    }
                    pending[prior.id]=ports.count
                }
                let shape=id.flatMap{plan.shapes[$0]}
                let name=prior?.name ?? source?.name ?? t.name+" · "+t.portTitles[index]
                if let id {pinsBySource[id]=ports.count}
                ports.append(SkillPort(id:"in\(ports.count+1)",name:name,table:id,pins:[pin],
                                       rows:shape?.r ?? prior?.rows,cols:shape?.c ?? prior?.cols,embedded:embedded))
            }
            let prior=previous?.outputs.first{$0.table==t.id}
            if usedOutside.contains(t.id) || !usedInside.contains(t.id) || prior != nil {
                let shape=plan.shapes[t.id]
                outputs.append(SkillPort(id:"out\(outputs.count+1)",name:prior?.name ?? t.name,table:t.id,pins:[],
                                         rows:shape?.r,cols:shape?.c))
            }
            tiles.append(t)
        }
        func named(_ ports:[SkillPort])->[SkillPort] {
            var used=Set(ports.map(\.id))
            return ports.map { p in
                var next=p
                let title=p.name.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"\n",with:" ")
                let stem=title.isEmpty ? p.id:title
                next.name=String(stem.prefix(48))
                var n=1
                while !used.insert(next.name).inserted {
                    n+=1
                    next.name=String(stem.prefix(40))+" · \(n)"
                }
                return next
            }
        }
        let usesWords=tiles.contains{$0.inputRole != nil || $0.op.embedding || plan.ids.contains($0.id)}
        return ConnectionSkill(id:UUID().uuidString,name:group?.name ?? "连接组",summary:"",evidence:"",
                               tiles:tiles,words:usesWords ? sheet.words:[],inputs:named(ports),
                               outputs:named(outputs),tintID:group?.tintID)
    }

}
extension Studio {

    @discardableResult func insertSkill(_ skill:ConnectionSkill,at:Pt?=nil,inputs:[String:Int]=[:],
                                        outputs:[String:[SkillPin]]=[:])throws->SkillInsertion {
        try checkSkillEditor()
        if let provider=skill.pluginID {
            guard PluginRegistry.shared.skills.contains(where:{$0.pluginID==provider && $0.id==skill.id && $0==skill})
            else{throw Issue("插件已停用或内容已更改，请重新选择组件")}
        }
        try skill.validate()
        let incoming=try skill.resolve(inputs,ports:skill.inputs)
        let outgoing=try skill.resolve(outputs,ports:skill.outputs)
        var next=sheet
        if !skill.words.isEmpty && next.words != skill.words {
            guard next.words.isEmpty,next.tiles.isEmpty else{throw Issue("连接组词表与当前工程不同，请在空白工程插入")}
            next.words=skill.words
        }

        // Resolve only against the pre-insert project. Never reuse saved
        // foreign IDs, even when importing into the original training project.
        var substitutions=[Int:Int](),pins=[SkillPin:Int](),labels=[SkillPin:String]()
        for port in skill.inputs {
            for pin in port.pins {labels[pin]=port.name}
            guard let source=incoming[port.id] else{continue}
            guard sheet.at(source) != nil else{throw Issue("输入「\(port.name)」找不到来源表")}
            if let rows=port.rows,let cols=port.cols {
                guard let shape=plan.shapes[source],shape==Shape(rows,cols) else{
                    throw Issue("输入「\(port.name)」需要可用的 \(rows) × \(cols) 表格")
                }
            }
            if port.embedded,let id=port.table {substitutions[id]=source}
            for pin in port.pins {pins[pin]=source}
        }
        let copies=skill.tiles.filter{substitutions[$0.id]==nil}
        let start=next.next
        guard !copies.isEmpty,next.tiles.count+copies.count<=256,start+copies.count<=1_000_000
        else{throw Issue("插入后超过工程的表格数量或编号上限")}
        var mapping=substitutions
        for (n,t) in copies.enumerated(){mapping[t.id]=start+n}
        var members=[Int]()
        for original in copies {
            let id=mapping[original.id]!
            var t=original.duplicated(id,at:Pt(x:original.x,y:original.y))
            t.name=original.name;t.folded=original.folded
            var titles=t.portTitles
            for i in t.wires.indices {
                let pin=SkillPin(table:original.id,slot:i)
                t.wires[i]=pins[pin] ?? original.wires[i].flatMap{mapping[$0]}
                if let label=labels[pin],titles.indices.contains(i) {titles[i]=label}
            }
            if titles != t.portTitles {t.portLabels=titles}
            t.remapReserved{mapping[$0]}
            next.tiles.append(t)
            members.append(id)
        }

        var results=[String:Int]()
        for port in skill.outputs {
            guard let key=port.table,let id=mapping[key] else{throw Issue("连接组输出表不存在")}
            results[port.id]=id
            for pin in outgoing[port.id] ?? [] {
                guard let j=sheet.tiles.firstIndex(where:{$0.id==pin.table}),
                      next.tiles[j].wires.indices.contains(pin.slot) else{throw Issue("找不到下游表或对应输入端口")}
                guard next.tiles[j].wires[pin.slot]==nil else{throw Issue("下游端口已有连线，请先断开或选择空端口")}
                next.tiles[j].wires[pin.slot]=id
            }
        }

        // Compile before changing any editor state. The real computed sizes
        // determine placement, including formulas, folded cards and axes.
        let nextPlan=try next.plan()
        let box=next.tiles.suffix(copies.count).map{canvas.cardRect($0,plan:nextPlan)}.reduce(Rect.null){$0.union($1)}
        let origin=at ?? skillPlacement(for:box)
        guard origin.x.isFinite,origin.y.isFinite else{throw Issue("请指定有效位置")}
        for i in sheet.tiles.count..<next.tiles.count {
            next.tiles[i].x=origin.x+(next.tiles[i].x-box.minX)
            next.tiles[i].y=origin.y+(next.tiles[i].y-box.minY)
        }
        let group=(next.groups?.map(\.id).max() ?? 0)+1
        func mapped(_ p:SkillPort)->SkillPort {
            let embedded=p.embedded && incoming[p.id]==nil
            let table=p.pins.isEmpty || embedded ? p.table.flatMap{mapping[$0]}:incoming[p.id]
            let targets=p.pins.compactMap{pin in mapping[pin.table].map{SkillPin(table:$0,slot:pin.slot)}}
            return SkillPort(id:p.id,name:p.name,table:table,pins:targets,rows:p.rows,cols:p.cols,embedded:embedded)
        }
        let link=SkillInstance(id:skill.id,inputs:skill.inputs.map(mapped),outputs:skill.outputs.map(mapped),pluginID:skill.pluginID,pluginVersion:skill.pluginVersion)
        let instance=TileGroup(id:group,name:skill.name,members:members,tintID:skill.tintID,skill:link)
        next.groups=(next.groups ?? [])+[instance]
        // apply evaluates, validates, and creates precisely one undo record.
        // Failure leaves the live sheet, selection and history untouched.
        try apply(next)
        selectedTiles=Set(members)
        selectedGroups=[group]
        canvas.stopGroupMotion()
        if canvas.detail != nil {canvas.inspect(nil)}
        canvas.fit(arranged:true)
        refresh()
        autosave()
        return SkillInsertion(group:group,mapping:mapping,outputs:results)
    }

    private func skillPlacement(for box:Rect)->Pt {
        let objects=sheet.tiles.map(canvas.rect)+(sheet.groups ?? []).map(canvas.groupBox)+(sheet.plots ?? []).map(\.box)
        guard !objects.isEmpty else{return .zero}
        let space=canvas.arrangementArea
        let middle=canvas.world(Pt(x:space.midX,y:space.midY))
        let anchor=Pt(x:middle.x-box.width/2,y:middle.y-box.height/2)
        var candidates=[anchor]
        for r in objects {
            candidates+=[Pt(x:r.maxX+90,y:r.minY),Pt(x:r.minX,y:r.maxY+115),
                         Pt(x:r.minX-box.width-90,y:r.minY),Pt(x:r.minX,y:r.minY-box.height-115)]
        }
        let clear=candidates.filter{p in
            let bounds=Canvas.paddedGroupRect(Rect(origin:p,size:box.size)).insetBy(dx:-24,dy:-20)
            return !objects.contains{bounds.intersects($0)}
        }
        func cost(_ p:Pt)->CGFloat {hypot(p.x-anchor.x,p.y-anchor.y)}
        return clear.min{cost($0)<cost($1)} ?? anchor
    }

}

// Measure downstream effects on an isolated sheet. Each intervention replaces
// just the chosen signal(s) with frozen, shape-identical values. No optimization,
// sampling, mutation of the live frame, or write to the history is involved.
extension Studio {
    func probeSkill(_ skill:ConnectionSkill)throws->(text:String,details:ObjectMap) {
        let members=Set(skill.tiles.map(\.id))
        let escaping=Set(sheet.tiles.filter{!members.contains($0.id)}.flatMap{$0.wires.compactMap{$0}})
        let ids=members.intersection(escaping)
        guard !ids.isEmpty else{throw Issue("选区未连接下游表，请把要观察的结果留在组外")}
        return try probeSignals(ids)
    }

    func probeSignals(_ ids:Set<Int>,observe:Int?=nil,mode:String="zero")throws->(text:String,details:ObjectMap) {
        try checkSkillEditor()
        guard !ids.isEmpty,mode=="zero" || mode=="swap" else{throw Issue("请选择干预表和有效方式")}
        // Identify the last reachable result by dependency order. A target
        // must actually descend from the tested signal, not just share a sheet.
        var candidates=Set(plan.sequence.map(\.id)).subtracting(ids)
        for signal in ids {
            var reached=Set([signal])
            for t in plan.sequence where t.wires.contains(where:{wire in wire.map(reached.contains) ?? false}) {
                reached.insert(t.id)
            }
            candidates.formIntersection(reached)
        }
        if candidates.isEmpty && ids.count>1 {throw Issue("这些信号没有共同的观测结果，请分开测试")}
        let last=plan.sequence.last{candidates.contains($0.id)}?.id
        let target=observe ?? plan.loss.flatMap{candidates.contains($0) ? $0:nil} ?? last
        guard let target,candidates.contains(target),let dest=sheet.at(target),let d=plan.shapes[target],
              let before=frame.values[target] else{throw Issue("请选择已完成计算的下游表作为观测点")}
        var copy=sheet
        var signals=[ObjectMap]()
        for id in ids.sorted() {
            guard let i=copy.tiles.firstIndex(where:{$0.id==id}),let shape=plan.shapes[id],
                  var data=frame.values[id],data.count==shape.count else{throw Issue("干预表尚未完成计算")}
            let t=copy.tiles[i]
            guard !plan.ids.contains(id),t.inputRole==nil,t.op != .target,!t.op.loss else{
                throw Issue("请选连续数值信号，保留词号、语料和监督目标")
            }
            if sheet.tiles.contains(where:{$0.op == .nll && $0.wires.first==id}) {
                throw Issue("概率交叉熵需要原有 Softmax，请改测其输入分数")
            }
            let from=Array(data.prefix(8))
            if mode=="swap" {
                guard shape.c>=2 else{throw Issue("交换需要至少两列数据")}
                for offset in stride(from:0,to:data.count,by:shape.c){data.swapAt(offset,offset+1)}
            }else{data=Array(repeating:0,count:shape.count)}
            signals.append(["id":id,"name":t.name,"before":from,"after":Array(data.prefix(8))])
            copy.tiles[i]=Tile(id,.input,t.name,t.x,t.y,[],shape.r,shape.c,data)
        }
        let modified=try copy.plan()
        guard modified.shapes[target]==d,let after=try engine.run(copy,modified,lossOnly:true,readout:target).1.values[target],
              after.count==before.count,!after.isEmpty else{throw Issue("干预后不能计算原观测点")}
        var peak=0.0,total=0.0,at=0
        for i in after.indices {
            let delta=abs(Double(after[i])-Double(before[i]))
            total+=delta
            if delta>peak {peak=delta;at=i}
        }
        let names=ids.sorted().map{"T\($0)"}.joined(separator:"、")
        let action=mode=="swap" ? "交换前两列":"输出置零"
        let text="第 \(sheet.step) 步，\(names) \(action)。\(dest.name) 第 \(at/d.c+1) 行第 \(at%d.c+1) 列由 \(num(before[at])) 变为 \(num(after[at]))，全表最大绝对差 \(num(peak))。仅反映当前输入及权重下的联合影响。"
        let details:ObjectMap=["step":sheet.step,"mode":mode,"signals":signals,"observe":target,"name":dest.name,
                               "rows":d.r,"cols":d.c,"count":after.count,"maxAbs":peak,"meanAbs":total/Double(after.count),
                               "row":at/d.c+1,"column":at%d.c+1,"before":Array(before.prefix(8)),"after":Array(after.prefix(8)),
                               "peakBefore":before[at],"peakAfter":after[at]]
        return (text,details)
    }
}

