import Foundation

extension Studio {
    // Intervals use actual cumulative steps. Pagination uses the ordinal
    // among the recorded points in the requested interval, even across gaps.
    func lossPage(_ q:ObjectMap)throws->ObjectMap {
        let points=sheet.lossState?.points ?? []
        let from=try q["from"] == nil ? 0:q.int("from",0...1_000_000_000)
        let to=try q["to"] == nil ? 1_000_000_000:q.int("to",0...1_000_000_000)
        guard from<=to else{throw LiveFault("起始步数不能超过结束步数")}
        let limit=try q["limit"] == nil ? 4096:q.int("limit",1...4096)
        func lower(_ count:Int,_ key:(Int)->Int,_ step:Int)->Int {
            var lo=0,hi=count
            while lo<hi {
                let mid=lo+(hi-lo)/2
                if key(mid)<step {lo=mid+1}else{hi=mid}
            }
            return lo
        }
        let start=lower(points.count,{points[$0].step},from)
        let total=lower(points.count,{points[$0].step},to+1)-start
        let recent=q["from"]==nil && q["to"]==nil
        let offset=try q["offset"] == nil ? (recent ? max(0,total-limit):0):q.int("offset",0...total)
        let end=min(total,offset+limit)
        let records:[ObjectMap]=(start+offset..<start+end).map { i in
            let p=points[i]
            return ["step":p.step,"train":Double(p.train),"validation":nullableLoss(p.validation)]
        }
        // Each gap belongs to the page containing the next real reading.
        // Include unrecorded steps at the tail of legacy archives once.
        let first=offset==0 ? from:points[start+offset-1].step+1
        let upper=end==total ? min(to,sheet.step)+1:points[start+end-1].step+1
        var gaps=[[String:Int]](),boundaries=[ObjectMap]()
        if first<upper && (offset<total || total==0) {
            let marks=points.boundaries
            var b=lower(marks.count,{marks[$0].step},first)
            while b<marks.count && marks[b].step<upper {
                boundaries.append(["step":marks[b].step,"reason":marks[b].reason])
                b+=1
            }
            let missing=points.gaps
            var g=lower(missing.count,{missing[$0].upperBound},first+1)
            while g<missing.count && missing[g].lowerBound<upper {
                gaps.append(["from":max(first,missing[g].lowerBound),"to":min(upper,missing[g].upperBound)-1])
                g+=1
            }
            let tail=max(first,(points.last?.step ?? -1)+1)
            if sheet.step>0 && tail<upper {gaps.append(["from":tail,"to":upper-1])}
        }
        var result:ObjectMap=["points":records,"total":total,"offset":offset,"historyCount":points.count,
                              "boundaries":boundaries,"gaps":gaps,"nextOffset":NSNull()]
        if end<total {result["nextOffset"]=end}
        return result
    }
}

private func nullableLoss(_ value:Float?)->Any {
    if let value {return Double(value)}
    return NSNull()
}
