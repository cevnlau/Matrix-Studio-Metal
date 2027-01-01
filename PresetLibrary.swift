import Foundation
import Darwin

// A template deliberately has no canvas ID, wires, group membership, or
// references to a live sheet. A fresh weight with no values uses its new ID.
struct TablePreset {
    let id:String, name:String, op:Op, rows:Int, cols:Int, ports:[String], builtIn:Bool
    private let formula:String?, overrides:[String:String]?, values:[Float]?, factor:Float?
    private let rowNames:[String]?,columnNames:[String]?
    private let maskFuture:Bool?
    private let transform:TensorConfig?

    var summary:ObjectMap {
        var result:ObjectMap=["id":id,"name":name,"op":String(describing:op),"rows":rows,"cols":cols,"ports":ports,"builtIn":builtIn]
        if let transform {result["transform"]=transform.liveConfig(op)}
        return result
    }
    var object:ObjectMap {
        var d=summary
        if let formula {d["formula"]=formula}
        if let overrides {d["overrides"]=overrides}
        if let values {d["values"]=values}
        if let factor {d["factor"]=factor}
        if let rowNames {d["rowNames"]=rowNames}
        if let columnNames {d["columnNames"]=columnNames}
        if let maskFuture {d["maskFuture"]=maskFuture}
        return d
    }

    private static func clean(_ text:String,limit:Int)throws->String {
        let s=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty,s.count<=limit,s.utf8.count<=limit*8,s.rangeOfCharacter(from:.controlCharacters)==nil
        else{throw LiveFault("预设名称或端口名无效")}
        return s
    }

    fileprivate init(id:String,fields d:ObjectMap,builtIn:Bool=false)throws {
        try d.only("name op role rows cols ports formula overrides values factor rowNames columnNames maskFuture transform")
        guard d["op"]==nil || d["role"]==nil else{throw LiveFault("请只使用 op 或 role 之一")}
        let key=try d.text(d["role"] != nil ? "role":"op")
        guard let op=Op.allCases.first(where:{String(describing:$0)==key}) else{throw LiveFault("未知运算 "+key)}
        self.id=id;self.op=op;self.builtIn=builtIn
        name=try Self.clean(d.text("name"),limit:128)
        rows=try d["rows"]==nil ? 3:d.int("rows",1...4096)
        cols=try d["cols"]==nil ? 2:d.int("cols",1...4096)
        guard rows*cols<=2_000_000 else{throw LiveFault("单张表最多 200 万格")}
        guard op.root || d["values"]==nil,op == .formula || (d["formula"]==nil && d["overrides"]==nil),
              op == .scale || d["factor"]==nil,op == .formula || d["maskFuture"]==nil else{
            throw LiveFault("预设字段与运算不匹配")
        }
        if let config=d["transform"] {
            guard op.tensorOptions else{throw LiveFault("该预设不接受 transform")}
            transform=try TensorConfig.fromLive(config,op:op)
        }else{transform=op.tensorOptions ? TensorConfig():nil}
        values=try d["values"]==nil ? nil:d.floats(rows*cols)
        factor=try d["factor"]==nil ? nil:Float(d.number("factor"))
        guard factor?.isFinite != false else{throw LiveFault("缩放系数无效")}
        maskFuture=d["maskFuture"] as? Bool
        if d["maskFuture"] != nil,maskFuture==nil {throw LiveFault("maskFuture 应为布尔值")}
        func names(_ key:String)throws->[String]?{
            guard d[key] != nil else{return nil}
            guard let list=d[key] as? [String],list.count<=4096,
                  list.allSatisfy({$0.utf8.count<=1024 && !$0.contains("\0")}) else{throw LiveFault("列表无效 "+key)}
            return list
        }
        rowNames=try names("rowNames");columnNames=try names("columnNames")
        var defaults=op.ports
        if op == .formula {
            formula=try d["formula"]==nil ? "A[i,j]":d.text("formula",limit:512)
            if let raw=d["overrides"] {
                guard let edits=raw as? [String:String],edits.count<=rows*cols else{throw LiveFault("单格公式无效")}
                for (point,text) in edits {
                    let pair=point.components(separatedBy:",")
                    guard pair.count==2,let r=Int(pair[0]),let c=Int(pair[1]),point=="\(r),\(c)",
                          text.count<=512,!text.contains("\0") else{throw LiveFault("单格公式无效")}
                }
                overrides=edits
            }else{overrides=nil}
            var t=Tile(1,.formula,name,0,0,[],rows,cols)
            t.expression=formula;t.overrides=overrides
            defaults=try Rules(t).bindings
        }else{formula=nil;overrides=nil}
        ports=try (names("ports") ?? defaults).map{try Self.clean($0,limit:48)}
        guard ports.count==defaults.count,Set(ports).count==ports.count else {
            throw LiveFault("需要 \(defaults.count) 个不重复的端口名")
        }
    }

    func makeTile(id:Int,at point:Pt)throws->Tile {
        guard (1...999999).contains(id),abs(point.x)<1e6,abs(point.y)<1e6 else{throw LiveFault("表号或坐标越界")}
        var t=Tile(id,op,name,point.x,point.y,[],rows,cols,values ?? [])
        t.rowNames=rowNames;t.columnNames=columnNames
        t.factor=factor ?? 1;t.maskFuture=maskFuture;t.transform=transform
        if op == .formula {t.expression=formula;t.overrides=overrides;t.bindings=try Rules(t).bindings}
        t.wires=Array(repeating:nil,count:t.ports.count)
        if ports != t.ports {t.portLabels=ports}
        return t
    }
}

struct PresetLibrary {
    private let testing:Bool
    private static let qaFolder="MSM-Presets-QA-"+UUID().uuidString
    private static let filename="Presets-v1.json"
    private static let byteLimit=32<<20

    init(testing:Bool) {
        self.testing=testing || ProcessInfo.processInfo.environment["MSM_QA"]=="1"
    }
    private static func builtIns()throws->[TablePreset] {
        try Op.allCases.map { op in
            let key=String(describing:op)
            return try TablePreset(id:"builtin."+key,fields:["name":op.name,"op":key],builtIn:true)
        }
    }

    // Never interpret a CLI-supplied string as a file name. Open only a fixed
    // private directory and fixed basenames, reject links, serialize writers.
    private func directory()throws->Int32 {
        let fm=FileManager.default
        let base=testing ? fm.temporaryDirectory:try fm.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        var path=base.path
        if path.hasPrefix("/var/") {path="/private"+path}
        let parent=open(path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY)
        guard parent>=0 else{throw LiveFault("无法访问预设目录","preset_io")}
        defer{Darwin.close(parent)}
        let folder=testing ? Self.qaFolder:"MSM Personal"
        guard mkdirat(parent,folder,0o700)==0 || errno==EEXIST else{throw LiveFault("无法创建预设目录","preset_io")}
        let fd=openat(parent,folder,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw LiveFault("预设目录无效","preset_io")}
        var st=stat()
        guard fstat(fd,&st)==0,st.st_uid==geteuid(),st.st_mode & 0o022==0,
              flock(fd,LOCK_EX|LOCK_NB)==0 else{Darwin.close(fd);throw LiveFault("预设库不可用或忙碌","preset_io")}
        return fd
    }

    private func read(_ dir:Int32)throws->[TablePreset] {
        let fd=openat(dir,Self.filename,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        if fd<0,errno==ENOENT{return []}
        guard fd>=0 else{throw LiveFault("无法读取预设库","preset_io")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? file.close()}
        var st=stat()
        guard fstat(fd,&st)==0,st.st_uid==geteuid(),st.st_mode & S_IFMT==S_IFREG,st.st_nlink==1,
              st.st_size<=Self.byteLimit,let data=try file.read(upToCount:Self.byteLimit+1),data.count==st.st_size,
              let payload=try JSONSerialization.jsonObject(with:data) as? ObjectMap,
              payload["version"] as? Int==1,let records=payload["presets"] as? [ObjectMap],records.count<=256 else{
            throw LiveFault("预设库格式无效","preset_io")
        }
        var ids=Set<String>()
        return try records.map { item in
            var fields=item
            guard let id=fields.removeValue(forKey:"id") as? String,UUID(uuidString:id) != nil,ids.insert(id).inserted else{
                throw LiveFault("预设编号无效","preset_io")
            }
            return try TablePreset(id:id,fields:fields)
        }
    }

    private func write(_ presets:[TablePreset],to dir:Int32)throws {
        let records=presets.map { p->ObjectMap in var d=p.object;d.removeValue(forKey:"builtIn");return d }
        let bytes=try JSONSerialization.data(withJSONObject:["version":1,"presets":records],options:[.sortedKeys,.withoutEscapingSlashes])
        guard bytes.count<=Self.byteLimit,records.count<=256 else{throw LiveFault("预设库上限为 256 项、32 MiB")}
        let temp=UUID().uuidString+".tmp"
        let fd=openat(dir,temp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{throw LiveFault("无法保存预设库","preset_io")}
        defer{unlinkat(dir,temp,0)}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try file.write(contentsOf:bytes);try file.synchronize();try file.close()
        guard renameat(dir,temp,dir,Self.filename)==0 else{throw LiveFault("更新预设库失败","preset_io")}
    }

    func list()throws->[TablePreset] {
        let dir=try directory();defer{Darwin.close(dir)}
        return try Self.builtIns()+read(dir)
    }
    func show(id:String)throws->TablePreset {
        guard let preset=try list().first(where:{$0.id==id}) else{throw LiveFault("未找到预设","not_found")}
        return preset
    }
    @discardableResult func create(_ fields:ObjectMap)throws->TablePreset {
        let item=try TablePreset(id:UUID().uuidString,fields:fields)
        let dir=try directory();defer{Darwin.close(dir)}
        let stored=try read(dir)
        guard !stored.contains(where:{$0.name==item.name}) else{throw LiveFault("自定义预设名称已存在","duplicate_name")}
        try write(stored+[item],to:dir)
        return item
    }
    @discardableResult func create(from tile:Tile,name:String)throws->TablePreset {
        var fields:ObjectMap=["name":name,"op":String(describing:tile.op),"rows":tile.rows,"cols":tile.cols,"ports":tile.portTitles]
        if tile.op.root {fields["values"]=tile.data}
        if let config=tile.transform {fields["transform"]=config.liveConfig(tile.op)}
        if tile.op == .scale {fields["factor"]=tile.factor}
        if tile.op == .formula {fields["formula"]=tile.expression;fields["overrides"]=tile.overrides}
        fields["rowNames"]=tile.rowNames;fields["columnNames"]=tile.columnNames
        if let mask=tile.maskFuture {fields["maskFuture"]=mask}
        return try create(fields)
    }
    func delete(id:String)throws {
        guard UUID(uuidString:id) != nil else{throw LiveFault("只能删除自定义预设","protected")}
        let dir=try directory();defer{Darwin.close(dir)}
        var stored=try read(dir)
        guard let index=stored.firstIndex(where:{$0.id==id}) else{throw LiveFault("未找到预设","not_found")}
        stored.remove(at:index)
        try write(stored,to:dir)
    }
}

extension Studio {
    var presets:PresetLibrary {PresetLibrary(testing:testing)}
}
