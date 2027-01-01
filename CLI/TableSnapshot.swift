import Foundation

// Snapshots use logical row-major indices, irrespective of scroll, fold and display orientation.
struct TableSnapshot:Codable {
    struct State:Codable {
        let project:String,revision:Int,step:Int,pid:Int
    }
    let ok:Bool,format:String,state:State,id:Int,name:String,op:String,rows:Int,cols:Int,total:Int
    let rowNames:[String],columnNames:[String],values:[Float],gradients:[Float?]?,changes:[Float]?
    private static let schema="msm.table.v1"
    private static let invalid=MSM.Fault("整表快照无效或不完整","invalid_snapshot")

    init(_ reply:MSM.Object)throws {
        guard reply["encoding"] as? String=="float32-le",
              let status=reply["state"] as? MSM.Object,let id=reply["id"] as? Int,
              let name=reply["name"] as? String,let op=reply["op"] as? String,
              let r=reply["rows"] as? Int,let c=reply["cols"] as? Int,
              let rowNames=reply["rowNames"] as? [String],let columnNames=reply["columnNames"] as? [String],
              r>0,c>0,rowNames.count==r,columnNames.count==c,r<=2_000_000/c else{throw Self.invalid}
        func unpack(_ key:String)throws->[Float] {
            guard let text=reply[key] as? String,let bytes=Data(base64Encoded:text),
                  bytes.count==r*c*MemoryLayout<Float>.stride else{throw Self.invalid}
            return [Float](unsafeUninitializedCapacity:r*c){ buffer,count in
                bytes.copyBytes(to:UnsafeMutableRawBufferPointer(buffer))
                count=r*c
            }
        }
        ok=true;format=Self.schema
        state=try JSONDecoder().decode(State.self,from:JSONSerialization.data(withJSONObject:status))
        self.id=id;self.name=name;self.op=op;rows=r;cols=c;total=r*c
        self.rowNames=rowNames;self.columnNames=columnNames
        values=try unpack("values")
        if reply["partialGradients"] != nil {
            guard reply["gradients"]==nil,let missing=reply["missingGradientIndices"] as? [Int],
                  !missing.isEmpty,missing.allSatisfy({(0..<(r*c)).contains($0)}) else{throw Self.invalid}
            var g=try unpack("partialGradients").map(Optional.some)
            for i in missing {g[i]=nil}
            gradients=g
        }else{
            gradients=try reply["gradients"]==nil ? nil:unpack("gradients").map(Optional.some)
        }
        changes=try reply["changes"]==nil ? nil:unpack("changes")
    }

    static func read(_ url:URL)throws->TableSnapshot {
        let info=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard info.isRegularFile==true,(info.fileSize ?? Int.max)<=256<<20 else{throw invalid}
        let data=try Data(contentsOf:url,options:.mappedIfSafe)
        guard let a=try? JSONDecoder().decode(Self.self,from:data),a.ok,a.format==schema,
              a.rows>0,a.cols>0,a.rows<=2_000_000/a.cols,a.rows*a.cols==a.total,
              a.rowNames.count==a.rows,a.columnNames.count==a.cols,a.values.count==a.total,
              (a.gradients?.count ?? a.total)==a.total,(a.changes?.count ?? a.total)==a.total,
              UUID(uuidString:a.state.project) != nil,a.id>0,a.state.step>=0 else{throw invalid}
        return a
    }

    // Stream CSV in blocks. Never publish a partial file or replace an existing export.
    func writeCSV(to url:URL)throws->Int {
        let tmp=url.deletingLastPathComponent().appendingPathComponent(".msm-"+UUID().uuidString+".tmp")
        try Data().write(to:tmp,options:.withoutOverwriting)
        defer{try? FileManager.default.removeItem(at:tmp)}
        let file=try FileHandle(forWritingTo:tmp)
        defer{try? file.close()}
        var length=0
        func quote(_ s:String)->String { "\""+s.replacingOccurrences(of:"\"",with:"\"\"")+"\"" }
        let rr=rowNames.map(quote),cc=columnNames.map(quote)
        var data=Data("step,row,col,rowName,columnName,value,gradient,change\r\n".utf8)
        for i in values.indices {
            let r=i/cols,c=i%cols
            let g=gradients.flatMap{$0[i]}.map{String($0)} ?? "",d=changes.map{String($0[i])} ?? ""
            data.append(contentsOf:"\(state.step),\(r+1),\(c+1),\(rr[r]),\(cc[c]),\(values[i]),\(g),\(d)\r\n".utf8)
            if data.count>=1<<20 {
                try file.write(contentsOf:data);length+=data.count;data.removeAll(keepingCapacity:true)
            }
        }
        try file.write(contentsOf:data);length+=data.count
        try file.close()
        try FileManager.default.moveItem(at:tmp,to:url)
        return length
    }

    struct Change:Encodable {
        let row:Int,col:Int,before:Float,after:Float,delta:Double
    }
    struct Comparison:Encodable {
        let ok=true
        let project:String,id:Int,name:String,rows:Int,cols:Int
        let fromStep:Int,toStep:Int,fromRevision:Int,toRevision:Int
        let total:Int,changed:Int,unchanged:Int,increased:Int,decreased:Int
        let maxAbs:Double,meanAbs:Double,truncated:Bool,maximum:Change?,cells:[Change]
    }

    // Always compare every cell. Bound the normal output even when every parameter changed.
    func compare(to before:TableSnapshot,all:Bool)throws->Comparison {
        guard state.project==before.state.project,id==before.id,op==before.op,rows==before.rows,cols==before.cols else {
            throw MSM.Fault("项目、表或尺寸不同，不能逐格比较","snapshot_mismatch")
        }
        func change(_ i:Int)->Change {
            Change(row:i/cols+1,col:i%cols+1,before:before.values[i],after:values[i],delta:Double(values[i])-Double(before.values[i]))
        }
        var changed=0,increased=0,largest=0.0,sum=0.0,maxIndex=0,indices=[Int]()
        for i in values.indices where values[i] != before.values[i] {
            let delta=Double(values[i])-Double(before.values[i])
            changed+=1
            if delta>0{increased+=1}
            if abs(delta)>largest{largest=abs(delta);maxIndex=i}
            sum+=abs(delta)
            if all || indices.count<10{indices.append(i)}
        }
        return Comparison(project:state.project,id:id,name:name,rows:rows,cols:cols,
                          fromStep:before.state.step,toStep:state.step,
                          fromRevision:before.state.revision,toRevision:state.revision,
                          total:total,changed:changed,unchanged:total-changed,
                          increased:increased,decreased:changed-increased,
                          maxAbs:largest,meanAbs:sum/Double(total),truncated:indices.count<changed,
                          maximum:changed>0 ? change(maxIndex):nil,cells:indices.map(change))
    }
}
