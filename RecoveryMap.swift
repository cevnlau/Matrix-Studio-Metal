import AppKit

// Only renders supplied labels and values. Never infers recoverability.
struct RecoveryMap {
    struct Table {
        let state: TraceStatus
        var errors: [Double] = []
        var missing:TraceStatus = .unknown
        var maximum:Double?
        var recoveredCount=0
        var first:Int?
        func status(_ i:Int)->TraceStatus{
            errors.indices.contains(i) && !errors[i].isFinite ? missing:state
        }
        func badge(_ index:Int?)->TraceBadge{
            let kind=index.map(status) ?? state
            if let index,errors.indices.contains(index),errors[index].isFinite{
                return TraceBadge(title:"Δ "+String(format:"%.2g",errors[index]),tint:1)
            }
            if index==nil,let maximum {
                let coverage="可还原 \(recoveredCount)/\(errors.count)"
                return TraceBadge(title:recoveredCount<errors.count ? coverage:"最大 Δ "+String(format:"%.2g",maximum),tint:1)
            }
            return TraceBadge(title:kind.title,tint:kind.solved ? 1:kind == .many ? 2:0)
        }
    }
    struct Cut {
        let port:Int, label:String
    }
    var edition:Int?,outdated:Int?
    var rows=[Int:ImportedTrace.Row]()
    var tables=[Int:Table](),cuts=[Int:Cut]()
    var preferred:Cell?
}

extension Studio {
    func scopeRecovery(_ local:Bool){
        localRecovery=local
        updateBadges();refresh();assistant.modeChanged()
    }
    var traceHint:String{
        if assistant.active{return assistant.activity}
        if assistant.automatic {
            if running || busy{return "请先暂停训练"}
            if let v=recoveryMap.edition{return "反推 v\(v)  ·  第 \(sheet.step) 步"}
            if !assistant.failure.isEmpty{return assistant.failure}
            return recoveryMap.outdated == nil ? "本地反推":"反推已过期"
        }
        if running || busy{return "暂停训练后，请 AI 通过 CLI 计算并写入"}
        if let v=recoveryMap.edition{return "反推 v\(v)  ·  第 \(sheet.step) 步  ·  更新请 AI 通过 CLI 写入"}
        if let v=recoveryMap.outdated{return "反推 v\(v) 已过期  ·  请 AI 通过 CLI 重新计算并写入"}
        return "请 AI 通过 CLI 计算并写入反推报告"
    }
    func badgeForSelection(_ id:Int){
        if let table=recoveryMap.tables[id] {
            badges[id]=table.badge(selected?.id==id ? selected?.i:nil)
        }
    }
    var recoveryTarget:Cell?{
        if let selected,recoveryMap.tables[selected.id] != nil {return selected}
        if let id=canvas.detail ?? focus ?? (selectedTiles.count==1 ? selectedTiles.first:nil),
           let table=recoveryMap.tables[id]{return Cell(id,table.first ?? 0)}
        return recoveryMap.preferred
    }
    func openRecovery(){
        guard let cell=recoveryTarget else{
            if assistant.automatic {assistant.trace(localRecovery)}
            return
        }
        tracePanel(cell.id,at:cell)
    }
    func updateBadges(){
        badges.removeAll(keepingCapacity:true)
        recoveryMap=RecoveryMap()
        guard inverse else{return}
        let reports=(sheet.traceReports ?? []).filter{$0.scope==traceScope}
        recoveryMap.outdated=reports.last?.version
        for t in plan.sequence where t.inputRole != .text && t.inputRole != .vocabulary {
            badges[t.id]=TraceBadge(title:reports.isEmpty ? "待 AI 写入":"已过期")
        }
        guard !running,reports.contains(where:{$0.step==sheet.step}),
              let key=try? sheet.traceKey(),
              let entry=reports.last(where:{$0.step==sheet.step && $0.key==key}),
              let imported=try? ImportedTrace(entry.report,plan:plan) else{return}
        recoveryMap.edition=entry.version
        recoveryMap.rows=imported.rows
        for tile in plan.sequence{
            let id=tile.id
            guard let row=imported.rows[id],let raw=frame.values[id] else{
                if badges[id] != nil{badges[id]=TraceBadge(title:"未写入")}
                continue
            }
            var item=RecoveryMap.Table(state:row.status,missing:row.missing)
            if !row.values.isEmpty {
                item.errors=zip(row.values,raw).map{abs($0-Double($1))}
                var peak=0.0
                for error in item.errors where error.isFinite {peak=max(peak,error);item.recoveredCount+=1}
                item.maximum=item.recoveredCount>0 ? peak:nil
                item.first=item.errors.firstIndex(where:{$0.isFinite})
            }
            if let p=row.cut {recoveryMap.cuts[id]=RecoveryMap.Cut(port:p,label:"局部压缩")}
            if recoveryMap.preferred==nil || (row.status.solved && recoveryMap.tables[recoveryMap.preferred!.id]?.state.solved != true){
                recoveryMap.preferred=Cell(id,item.first ?? 0)
            }
            recoveryMap.tables[id]=item
            badgeForSelection(id)
        }
    }
    func recoveryEdge(_ target:Int,_ port:Int,_ source:Int)->C?{
        if recoveryMap.cuts[target]?.port==port {return Chrome.traceCut}
        guard let table=recoveryMap.tables[source] else{return nil}
        if table.state.solved {return Chrome.traceSolved}
        return table.state == .many ? Chrome.traceMany:nil
    }
}

extension TraceStatus {
    var mapInk:C? {solved ? Chrome.traceSolved:self == .many ? Chrome.traceMany:nil}
}
