import Foundation
import CryptoKit

enum TraceStatus:String {
    case unique,approximate,dictionary,many,unknown,precision,start
    var title:String{
        switch self{
        case .unique:return "可反推"
        case .approximate:return "近似反推"
        case .dictionary:return "词库内匹配"
        case .many:return "多解"
        case .unknown:return "未判定"
        case .precision:return "精度不足"
        case .start:return "结果起点"
        }
    }
    var solved:Bool {self == .unique || self == .approximate || self == .dictionary}
}

// The ticket identifies the mathematical inputs only. Moving, renaming or
// recolouring a card and writing a report do not change the computation.
extension Sheet {
    func traceKey()throws->String {
        var s=Sheet(title:"",tiles:tiles.sorted{$0.id<$1.id},step:step,words:words,inputText:inputText)
        if multiMask {
            // A single visible sample does not identify the other hidden positions.
            s.batch=TrainingBatch(size:batchSize,cursor:sampleCursor,index:batchIndex,mask:batch?.mask)
        }
        var hash=SHA256()
        for i in s.tiles.indices{
            var t=s.tiles[i]
            t.name="";t.x=0;t.y=0;t.rowNames=nil;t.columnNames=nil;t.portLabels=nil;t.reservedSources=nil
            t.viewW=nil;t.viewH=nil;t.axesFlipped=nil;t.tintID=nil;t.folded=false
            t.data.withUnsafeBytes{hash.update(bufferPointer:$0)}
            t.data=[]
            s.tiles[i]=t
        }
        let enc=JSONEncoder();enc.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        hash.update(data:try enc.encode(s))
        return Data(hash.finalize()).base64EncodedString()
    }
}

struct ImportedTrace {
    struct Row {
        var status:TraceStatus,missing:TraceStatus
        var via:[Int],note:String,values:[Double]
        var cut:Int?
    }
    var rows=[Int:Row]()
    init(_ data:Data,plan:Plan)throws{
        guard data.count<=16<<20,let body=try JSONSerialization.jsonObject(with:data) as? ObjectMap,
              let items=body["tables"] as? [ObjectMap],!items.isEmpty,items.count<=plan.sequence.count else{
            throw LiveFault("反推报告为空或过大")
        }
        try body.only("tables author")
        _=try body.text("author",limit:64)
        for item in items {
            try item.only("id rows cols status values missing via note cut")
            let id=try item.int("id")
            guard rows[id]==nil,let d=plan.shapes[id],let t=plan.sequence.first(where:{$0.id==id}),
                  t.inputRole != .text,t.inputRole != .vocabulary,
                  try item.int("rows")==d.r,try item.int("cols")==d.c,
                  let status=TraceStatus(rawValue:try item.text("status")) else{throw LiveFault("反推表重复、状态无效或尺寸不匹配")}
            let note=try item["note"]==nil ? status.title:item.text("note",limit:120)
            var vals=[Double](),via=[Int](),cut:Int?
            let missing=try item["missing"]==nil ? "unknown":item.text("missing")
            guard let m=TraceStatus(rawValue:missing),[TraceStatus.many,.unknown,.precision].contains(m) else{throw LiveFault("缺失格状态无效")}
            if status.solved{
                guard let a=item["values"] as? [Any],a.count==d.count else{throw LiveFault("反推值个数与形状不符")}
                vals=try a.map{v in
                    if v is NSNull{return Double.nan}
                    let x=try (["x":v] as ObjectMap).number("x")
                    guard abs(x)<=Double(Float.greatestFiniteMagnitude) else{throw LiveFault("反推值越界")}
                    return x
                }
                guard vals.contains(where:{$0.isFinite}) else{throw LiveFault("缺少可用的反推值")}
            }else if item["values"] != nil{throw LiveFault("未还原的表不能写入数值")}
            if let raw=item["via"]{
                guard let path=raw as? [Any],path.count<=plan.sequence.count else{throw LiveFault("反推路径错误")}
                for v in path {
                    let next=try (["id":v] as ObjectMap).int("id")
                    guard next != id,plan.shapes[next] != nil,!via.contains(next) else{throw LiveFault("反推路径重复或引用无效")}
                    via.append(next)
                }
            }
            if item["cut"] != nil{
                let p=try item.int("cut")-1
                guard t.wires.indices.contains(p),t.wires[p] != nil else{throw LiveFault("压缩端口无效")}
                cut=p
            }
            rows[id]=Row(status:status,missing:m,via:via,note:note,values:vals,cut:cut)
        }
    }
}

extension Studio {
    var traceScope:String{localRecovery ? "next":"final"}
    func traceCommand(_ q:ObjectMap)throws->ObjectMap{
        let action=try q.text("value")
        let all=sheet.traceReports ?? []
        let key=try sheet.traceKey()
        func meta(_ entry:TraceEdition)->ObjectMap{
            ["version":entry.version,"scope":entry.scope,"step":entry.step,"current":entry.key==key,"bytes":entry.report.count]
        }
        func fields(_ extras:String="")throws{try q.only("command value project step revision "+extras)}
        switch action {
        case "list","status":
            try fields()
            return ["reports":all.map(meta),"scope":traceScope,"schema":1]
        case "read":
            try fields("version")
            let v=try q.int("version")
            guard let entry=all.first(where:{$0.version==v}) else{throw LiveFault("报告版本不存在","not_found")}
            return ["edition":meta(entry),"report":try JSONSerialization.jsonObject(with:entry.report)]
        case "request":
            try fields("scope")
            guard !running,!busy else{throw LiveFault("请先暂停训练","busy")}
            let scope=try q.text("scope")
            guard ["next","final"].contains(scope) else{throw LiveFault("反推范围无效")}
            let ticket:ObjectMap=["schema":1,"project":liveProject,"scope":scope,"step":sheet.step,"key":key,"base":all.count]
            let tables:[ObjectMap]=plan.sequence.compactMap{ t in
                guard let d=plan.shapes[t.id] else{return nil}
                return ["id":t.id,"name":t.name,"op":String(describing:t.op),"rows":d.r,"cols":d.c,
                        "sources":t.wires.map{v -> Any in if let v{return v};return NSNull()}]
            }
            return ["ticket":ticket,"tables":tables,"statuses":["unique","approximate","dictionary","many","unknown","precision","start"]]
        case "write":
            try fields("report")
            guard !running,!busy else{throw LiveFault("请先暂停训练","busy")}
            guard var report=q["report"] as? ObjectMap,let ticket=report.removeValue(forKey:"ticket") as? ObjectMap else{throw LiveFault("缺少反推请求凭据")}
            try ticket.only("schema scope project key step base")
            guard try ticket.int("schema")==1 else{throw LiveFault("报告协议不兼容","schema")}
            guard try ticket.text("project")==liveProject else{throw LiveFault("已切换项目","stale_project")}
            let scope=try ticket.text("scope")
            guard ["next","final"].contains(scope) else{throw LiveFault("反推范围无效")}
            guard try ticket.int("step",0...Int.max)==sheet.step,try ticket.text("key")==key else{throw LiveFault("计算内容已改，请 AI 重新计算","stale_snapshot")}
            guard try ticket.int("base",0...Int.max)==all.count else{throw LiveFault("已有更新的反推报告","stale_version")}
            let bytes=try JSONSerialization.data(withJSONObject:report,options:[.sortedKeys,.withoutEscapingSlashes])
            guard all.count<2048,all.reduce(bytes.count,{$0+$1.report.count})<=64<<20 else{throw LiveFault("反推版本空间不足，原记录已保留","limit")}
            _=try ImportedTrace(bytes,plan:plan)
            let entry=TraceEdition(version:all.count+1,step:sheet.step,scope:scope,key:key,report:bytes)
            var copy=sheet;copy.traceReports=all+[entry]
            if !testing && canAutosave {try writeRecovery(copy)}
            sheet=copy
            // Preserve the version ledger through undo/redo within this project.
            for i in history.indices where historyIDs.indices.contains(i) && historyIDs[i]==liveProject {history[i].traceReports=copy.traceReports}
            for i in future.indices where futureIDs.indices.contains(i) && futureIDs[i]==liveProject {future[i].traceReports=copy.traceReports}
            updateBadges();refresh()
            return ["edition":meta(entry)]
        default:throw LiveFault("反推操作无效")
        }
    }
}
