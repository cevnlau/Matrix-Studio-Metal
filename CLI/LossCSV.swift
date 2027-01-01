import Foundation

enum LossCSV {
    typealias Object=MSM.Object

    // Capture the first reply's step, revision and project. Additional SGD
    // steps only append. Any edit or project switch invalidates the export.
    static func write(to url:URL,fetch:(Object)throws->Object)throws->Object {
        let fm=FileManager.default
        guard !fm.fileExists(atPath:url.path) else{throw MSM.Fault("目标文件已存在","file_exists")}
        let temp=url.deletingLastPathComponent().appendingPathComponent(".msm-loss-"+UUID().uuidString+".tmp")
        try Data().write(to:temp,options:.withoutOverwriting)
        defer{try? fm.removeItem(at:temp)}
        let file=try FileHandle(forWritingTo:temp)
        defer{try? file.close()}
        let invalid=MSM.Fault("Loss 分页数据不完整或已变化","invalid_loss_page")
        let limit=1024
        var query:Object=["command":"loss","offset":0,"limit":limit]
        var result:Object=["ok":true,"path":url.path,"trailingGap":NSNull()]
        var data=Data("step,train,validation,boundary,gapFrom,gapTo\r\n".utf8)
        var total=0,offset=0,bytes=0,lastStep = -1,boundaryCount=0,gapCount=0
        repeat {
            try autoreleasepool {
                let page=try fetch(query)
                guard let state=page["state"] as? Object,let project=state["project"] as? String,
                      let revision=state["revision"] as? Int,let step=state["step"] as? Int,
                      let n=page["total"] as? Int,n>=0,page["offset"] as? Int==offset,
                      let rows=page["points"] as? [Object],rows.count==min(limit,n-offset),
                      let boundaries=page["boundaries"] as? [Object],let gaps=page["gaps"] as? [[String:Int]]
                else{throw invalid}
                if offset==0 {
                    total=n
                    query["project"]=project;query["revision"]=revision;query["to"]=step
                    result["project"]=project;result["revision"]=revision;result["step"]=step
                }
                guard n==total,let cutoff=query["to"] as? Int,step>=cutoff,
                      project==query["project"] as? String,revision==query["revision"] as? Int else{throw invalid}
                var marks=[Int:[String]]()
                for b in boundaries {
                    guard let at=b["step"] as? Int,let reason=b["reason"] as? String else{throw invalid}
                    marks[at,default:[]].append(reason)
                }
                boundaryCount+=boundaries.count
                gapCount+=gaps.count
                var g=0
                for row in rows {
                    guard let at=row["step"] as? Int,at>lastStep,at<=cutoff,
                          let train=row["train"] as? Double,train.isFinite else{throw invalid}
                    var validation=""
                    if !(row["validation"] is NSNull) {
                        guard let v=row["validation"] as? Double,v.isFinite else{throw invalid}
                        validation=String(v)
                    }
                    var missing=","
                    if at>lastStep+1 {
                        guard g<gaps.count,gaps[g]["from"]==lastStep+1,gaps[g]["to"]==at-1 else{throw invalid}
                        missing="\(lastStep+1),\(at-1)"
                        g+=1
                    }
                    var label=marks[at]?.joined(separator:" · ").replacingOccurrences(of:"\"",with:"\"\"") ?? ""
                    // Imported boundary names are text, never spreadsheet formulas.
                    if let c=label.first(where:{!$0.isWhitespace}),"=+-@".contains(c) {label="'"+label}
                    data.append(contentsOf:"\(at),\(train),\(validation),\"\(label)\",\(missing)\r\n".utf8)
                    lastStep=at
                }
                offset+=rows.count
                if offset==total && lastStep<cutoff && cutoff>0 {
                    guard g<gaps.count,gaps[g]["from"]==lastStep+1,gaps[g]["to"]==cutoff else{throw invalid}
                    result["trailingGap"]=gaps[g]
                    g+=1
                }
                guard g==gaps.count else{throw invalid}
                query["offset"]=offset
                try file.write(contentsOf:data)
                bytes+=data.count
                data.removeAll(keepingCapacity:true)
            }
        } while offset<total
        try file.close()
        try fm.moveItem(at:temp,to:url)
        result["total"]=total;result["bytes"]=bytes
        result["boundaryCount"]=boundaryCount;result["gapCount"]=gapCount
        return result
    }
}
