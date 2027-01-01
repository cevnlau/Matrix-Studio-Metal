import Foundation
import Darwin

@main
enum MSM {
    typealias Object = [String:Any]
    private static let limit = 16 << 20

    struct Fault: Error {
        let code:String, message:String
        init(_ message:String,_ code:String="usage") { self.message=message; self.code=code }
    }

    static func main() {
        signal(SIGPIPE,SIG_IGN)
        do { try run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            let fault=error as? Fault
            let code=fault?.code ?? (error is LiveTransportError ? "transport":"error")
            try? emit(["ok":false,"code":code,"error":fault?.message ?? error.localizedDescription])
            exit(1)
        }
    }

    private static func emit(_ object:Object)throws {
        var data=try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes])
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf:data)
    }

    private static func emitTable<T:Encodable>(_ item:T)throws {
        var data=try JSONEncoder().encode(item);data.append(10)
        try FileHandle.standardOutput.write(contentsOf:data)
    }

    private static func json(_ string:String)throws->Any {
        var data=Data()
        if string=="-" {
            while let chunk=try FileHandle.standardInput.read(upToCount:65536),!chunk.isEmpty {
                guard data.count+chunk.count<=limit else{throw LiveTransportError.tooLarge}
                data.append(chunk)
            }
        }else{data=Data(string.utf8)}
        do{return try JSONSerialization.jsonObject(with:data)}
        catch{throw Fault("JSON 格式无效","invalid_json")}
    }

    private static func integer(_ text:String,min:Int=1)throws->Int {
        guard let n=Int(text),n>=min else{throw Fault("整数无效 \(text)")}
        return n
    }

    private static func number(_ text:String)throws->Double {
        guard let x=Double(text),x.isFinite else{throw Fault("数值无效 \(text)")}
        return x
    }

    private static func file(_ path:String,ext:String)throws->URL {
        let url=URL(fileURLWithPath:(path as NSString).expandingTildeInPath).standardizedFileURL
        guard !path.isEmpty,url.pathExtension.lowercased()==ext else{throw Fault("需要 .\(ext) 文件")}
        return url
    }

    private static func help()->Object {
        let actions:[Object]=[
            ["action":"add","id":10,"op":"input","name":"X","rows":1,"cols":2,"values":[1,2],"x":0,"y":0],
            ["action":"add","id":11,"op":"formula","name":"Y","formula":"A[i,j]","sources":[10],"x":400,"y":0],
            ["action":"add","id":12,"op":"window","name":"因果窗口","sources":[10],"x":0,"y":320,
             "transform":["axis":"columns","channels":1,"width":2,"causal":true] as Object],
            ["action":"transform","id":12,"transform":["axis":"columns","width":2,"left":1,"stride":1,"dilation":1] as Object],
            ["action":"add","id":13,"op":"reshape","name":"展开","sources":[12],"rows":4,"cols":1,"x":0,"y":640],
            ["action":"plot","key":"F931555A-EBCC-42C1-B1B3-50CD61B210AF","kind":"line","sources":[10,11],"x":840,"y":0],
            ["action":"unplot","key":"F931555A-EBCC-42C1-B1B3-50CD61B210AF"],
            ["action":"inputSources","id":3],["action":"text","id":4,"value":"它是新一代"],
            ["action":"words","words":["它","是","新"]],
            ["action":"labels","id":10,"rowNames":["词号"],"columnNames":["首字","次字"]],
            ["action":"sample","id":10,"sources":[20,21],"mask":22,"every":1],
            ["action":"sampleInterval","id":10,"every":0],["action":"unsample","id":10],
            ["action":"set","id":10,"row":1,"col":1,"value":0.5],
            ["action":"values","id":10,"values":[2,3]],["action":"resize","id":10,"rows":2,"cols":1],
            ["action":"formula","id":11,"formula":"A[i,j]*2"],["action":"override","id":11,"row":1,"col":1,"formula":NSNull()],
            ["action":"connect","id":11,"port":1,"source":10],["action":"disconnect","id":11,"port":1],
            ["action":"move","id":10,"x":20,"y":45],["action":"rename","id":10,"name":"X"],
            ["action":"color","id":10,"color":"blue"],["action":"rate","value":0.01],["action":"goal","value":NSNull()],
            ["action":"group","id":1,"members":[10,11],"name":"输入"],["action":"groupName","id":1,"name":"组 A"],
            ["action":"groupColor","id":1,"color":"purple"],["action":"assign","id":10,"group":NSNull()],
            ["action":"ungroup","id":1],["action":"remove","id":11]
        ]
        return [
            "ok":true,"usage":"msm [--pid P] [--window N] [--project UUID] [--revision N] [--step N] COMMAND",
            "commands":["help","sessions","windows","new [TITLE]","open PATH.msm","words [JSON|-]","labels ID JSON|-","layout [--strict]",
                        "formula JSON|-","table ID --all","table ID --export PATH.json|PATH.csv","table ID --diff BEFORE.json [--all]",
                        "diff BEFORE.json AFTER.json [--all]","validate [--strict] [JSON|-]","apply --strict JSON|-","status","resources","ops","graph","cell ID ROW COL","table ID [OFFSET LIMIT]","set ID ROW COL VALUE",
                        "move ID X Y","rename ID NAME","color ID COLOR","rate VALUE","goal VALUE|null","batch [N [independent|mask] | show I]","schedule ROUNDS STEPS_PER_ROUND|off","train start|pause|step",
                        "mode gradient|change|recovery|none","flow [on|off]","trace request next|final","trace write JSON|-","trace status","trace list","trace read VERSION","undo","redo","fit","inspect","issues","reveal ID","select ID ROW COL","loss [--offset N] [--limit 1..4096] [--from STEP] [--to STEP]","loss export PATH.csv","apply JSON|-","validate JSON|-",
                        "call JSON|-","watch [resources] [INTERVAL_MS [COUNT]]","export PATH.msm","viewer open PATH.msmc [ID]",
                        "viewer select ID","viewer status|show|close|play|pause",
                        "validation show|open|close|reset","validation preview|set CONFIG|-","validation read [JSON|-]",
                        "skill list","skill show ID","skill demo [ID]","skill probe JSON|-",
                        "skill preview|extract|save JSON|- [--description-file PATH] [--evidence-file PATH]",
                        "skill insert ID [X Y] [JSON|-]",
                        "diffusion open|hide|status|stop|clear-input","diffusion load DIRECTORY","diffusion input IMAGE",
                        "diffusion run PROMPT [--negative TEXT] [--steps N] [--seed N] [--guidance N] [--strength N]",
                        "diffusion noise [--steps N] [--seed N]","diffusion show N [input|decoded|estimate|latent|final|noise]","diffusion save FILE.png",
                        "plugin list","plugin enable ID","plugin disable ID","plugin reload",
                        "preset list","preset create JSON|-","preset show ID","preset from TABLE_ID [NAME]","preset delete ID","preset insert ID X Y"],
            "skill":["extract":["name":"加权组合","tables":[10,11],"description":"两张表的连接关系","evidence":"复测说明"] as Object,
                     "probe":["tables":[33],"observe":70,"mode":"swap"] as Object,
                     "insert":["inputs":["in1":3],"outputs":["out1":["id":9,"port":1]]] as Object],
            "preset":["name":"门控","op":"formula","rows":3,"cols":2,"formula":"silu(A)*B","ports":["门值","特征"]] as Object,
            "corpus":["pack JSON PATH.msmc","check PATH.msmc","list PATH.msmc","get PATH.msmc ID","unpack PATH.msmc DIR",
                      "preview|use PATH.msmc ID MAP","preview|use @ MAP"],
            "maps":[["1":"vector:input","5":"vector:label"],["1":"text.input","5":"text.target"],["1":"text.input"],["1":"vector:tokens"]],
            "sources":["text","text.input","text.target","image","audio","vector:NAME"],
            "call":["command":"cell","id":1,"row":1,"col":1] as Object,
            "apply":[actions[0]],"actions":actions,
            "colors":["default","gray","purple","blue","cyan","green","yellow","orange","pink"],
            "ops":"input weight target mat add mul silu tanh relu transpose softmax causal rms mse ce output lookup scale nll formula meanLoss lookupRows window concat reshape broadcast sumAxis meanAxis maxAxis slice batchMat sigmoid selectMask topK".split(separator:" ").map(String.init)
        ]
    }

    private struct Session {
        let pid:Int32, guards:Object
        func send(_ request:Object,throwOnFailure:Bool=false)throws->Object {
            let body=try request.merging(guards){left,right in
                guard let value=left as? NSObject,value.isEqual(right) else{throw Fault("请求字段与命令行限制冲突")}
                return right
            }
            let bytes=try JSONSerialization.data(withJSONObject:body,options:[.withoutEscapingSlashes])
            let reply=try LiveTransport.call(pid:pid,data:bytes)
            guard let result=try JSONSerialization.jsonObject(with:reply) as? Object,let ok=result["ok"] as? Bool else {
                throw Fault("MSM 返回格式无效","protocol")
            }
            if !ok {
                if throwOnFailure {
                    throw Fault(result["error"] as? String ?? "MSM 请求失败",result["code"] as? String ?? "error")
                }
                try emit(result)
                exit(1)
            }
            return result
        }
    }

    private static func run(_ initial:[String])throws {
        var args=initial,flags=Object(),specified:Int32?
        while let flag=args.first,["--pid","--window","--project","--revision","--step"].contains(flag) {
            guard args.count>=2 else{throw Fault("缺少参数 \(flag)")}
            let key=String(flag.dropFirst(2)),value=args[1]
            guard flags[key]==nil,key != "pid" || specified==nil else{throw Fault("重复参数 \(flag)")}
            switch key {
            case "pid":
                guard let p=Int32(value),p>0 else{throw Fault("PID 无效")}
                specified=p
            case "window":flags[key]=try integer(value)
            case "project":
                guard let project=UUID(uuidString:value) else{throw Fault("项目 UUID 无效")}
                flags[key]=project.uuidString
            default:flags[key]=try integer(value,min:0)
            }
            args.removeFirst(2)
        }
        if args.isEmpty || args==["help"] || args==["--help"] || args==["-h"] {try emit(help());return}
        if args==["sessions"] {try emit(["ok":true,"sessions":try LiveTransport.sessions()]);return}
        if args[0]=="corpus",args.count<2 || !["preview","use"].contains(args[1]) {
            var result=try CorpusCLI.run(Array(args.dropFirst()))
            result["ok"]=true
            try emit(result);return
        }
        let cmd=args[0]
        let a=Array(args.dropFirst())
        func session()throws->Session {
            if let p=specified {return Session(pid:p,guards:flags)}
            let pids=try LiveTransport.sessions()
            guard pids.count==1 else {
                throw pids.isEmpty ? Fault("未发现正在运行的 MSM","no_session"):Fault("多个 MSM 正在运行，请指定 --pid","multiple_sessions")
            }
            return Session(pid:pids[0],guards:flags)
        }
        if cmd=="diff" || (cmd=="table" && a.count>=2 && a[1].hasPrefix("--")) {
            func read(_ path:String)throws->TableSnapshot {try TableSnapshot.read(file(path,ext:"json"))}
            if cmd=="diff" {
                guard (a.count==2 || (a.count==3 && a[2]=="--all")),specified==nil,flags.isEmpty else{throw Fault("diff BEFORE.json AFTER.json [--all]")}
                let before=try read(a[0])
                try emitTable(read(a[1]).compare(to:before,all:a.count==3));return
            }
            let id=try integer(a[0])
            func snapshot()throws->TableSnapshot {try TableSnapshot(session().send(["command":"snapshot","id":id]))}
            if a[1]=="--all",a.count==2 {
                try emitTable(snapshot());return
            }
            if a[1]=="--export",a.count==3 {
                let url=URL(fileURLWithPath:(a[2] as NSString).expandingTildeInPath).standardizedFileURL
                let ext=url.pathExtension.lowercased()
                guard ["json","csv"].contains(ext) else{throw Fault("整表导出需要 .json 或 .csv")}
                let snap=try snapshot()
                let length:Int
                if ext=="csv" {length=try snap.writeCSV(to:url)}
                else {
                    let data=try JSONEncoder().encode(snap)
                    try data.write(to:url,options:.withoutOverwriting);length=data.count
                }
                try emit(["ok":true,"path":url.path,"bytes":length,"id":id,"project":snap.state.project,"step":snap.state.step,"total":snap.total]);return
            }
            if a[1]=="--diff",a.count==3 || (a.count==4 && a[3]=="--all") {
                let before=try read(a[2])
                try emitTable(snapshot().compare(to:before,all:a.count==4));return
            }
            throw Fault("table ID --all | --export PATH.json|PATH.csv | --diff BEFORE.json [--all]")
        }
        if cmd=="watch" {
            let system=a.first=="resources"
            let a=Array(a.dropFirst(system ? 1:0))
            guard a.count<=2 else{throw Fault("watch [resources] [INTERVAL_MS [COUNT]]")}
            let ms=try a.isEmpty ? 1000:integer(a[0])
            let count=try a.count<2 ? Int.max:integer(a[1])
            let connection=try session()
            for i in 0..<count {
                if i>0{Thread.sleep(forTimeInterval:Double(ms)/1000)}
                try autoreleasepool {try emit(connection.send(["command":system ? "resources":"status"]))}
            }
            return
        }
        if cmd=="corpus" {
            guard (a.count==3 && a[1]=="@") || (a.count==4 && a[1] != "@") else {
                throw Fault("corpus preview|use PATH.msmc ID MAP 或 corpus preview|use @ MAP")
            }
            try emit(feed(a,session:session()));return
        }
        if cmd=="loss",a.first=="export" {
            guard a.count==2 else{throw Fault("loss export PATH.csv")}
            let url=try file(a[1],ext:"csv")
            let connection=try session()
            try emit(LossCSV.write(to:url){try connection.send($0,throwOnFailure:true)})
            return
        }
        if cmd=="export" {
            guard a.count==1 else{throw Fault("export PATH.msm")}
            let url=try file(a[0],ext:"msm")
            var result=try session().send(["command":"export"])
            guard let encoded=result.removeValue(forKey:"archive") as? String,let data=Data(base64Encoded:encoded),!data.isEmpty else{
                throw Fault("未收到有效存档","protocol")
            }
            try data.write(to:url,options:.withoutOverwriting)
            result["path"]=url.path;result["bytes"]=data.count
            try emit(result);return
        }
        let request=try makeRequest(cmd,a)
        try emit(session().send(request))
    }

    private static func makeRequest(_ cmd:String,_ a:[String])throws->Object {
        let usage=Fault("命令或参数无效 \(cmd)，请查看 msm help")
        func arity(_ n:Int)throws {guard a.count==n else{throw usage}}
        func edit(_ fields:Object)->Object {
            var change=fields;change["action"]=cmd
            return ["command":"apply","edits":[change]]
        }
        var query:Object=["command":cmd]
        switch cmd {
        case "diffusion":
            guard let sub=a.first else{throw usage}
            query["value"]=sub
            switch sub {
            case "open","hide","status","stop","clear-input":try arity(1)
            case "load","input","save":
                try arity(2)
                guard !a[1].isEmpty else{throw usage}
                query["path"]=URL(fileURLWithPath:(a[1] as NSString).expandingTildeInPath).standardizedFileURL.path
            case "show":
                guard a.count==2 || a.count==3 else{throw usage}
                query["index"]=try integer(a[1],min:0)
                if a.count==3 {query["kind"]=a[2]}
            case "run","noise":
                var i=1
                if sub=="run" {
                    guard a.count>=2 else{throw usage}
                    query["prompt"]=a[1];i=2
                }
                while i<a.count {
                    guard a[i].hasPrefix("--"),i+1<a.count else{throw usage}
                    let key=String(a[i].dropFirst(2)),v=a[i+1]
                    guard query[key]==nil else{throw usage}
                    switch key {
                    case "seed","steps":query[key]=try integer(v,min:0)
                    case "strength","guidance":query[key]=try number(v)
                    case "negative":query[key]=v
                    default:throw usage
                    }
                    i+=2
                }
            default:throw usage
            }
        case "plugin":
            guard let sub=a.first else{throw usage}
            switch sub {
            case "list","reload":try arity(1)
            case "enable","disable":
                try arity(2)
                guard !a[1].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw usage}
                query["id"]=a[1]
            default:throw usage
            }
            query["value"]=sub
        case "skill":return try skillRequest(a)
        case "windows","status","resources","ops","graph","undo","redo","fit","issues","inspect":try arity(0)
        case "loss":
            guard a.count%2==0 else{throw usage}
            for i in stride(from:0,to:a.count,by:2) {
                guard ["--offset","--limit","--from","--to"].contains(a[i]) else{throw usage}
                let key=String(a[i].dropFirst(2))
                guard query[key]==nil else{throw usage}
                query[key]=try integer(a[i+1],min:key=="limit" ? 1:0)
            }
        case "new":
            guard a.count<=1 else{throw usage}
            if let name=a.first{query["title"]=name}
        case "open":
            try arity(1);query["path"]=try file(a[0],ext:"msm").path
        case "layout":
            guard a.isEmpty || a==["--strict"] else{throw usage}
            if !a.isEmpty {query["strict"]=true}
        case "formula":
            try arity(1);query["request"]=try json(a[0])
        case "words":
            if !a.isEmpty {try arity(1);return try edit(["words":json(a[0])])}
        case "labels":
            try arity(2)
            guard var item=try json(a[1]) as? Object,item["action"]==nil,item["id"]==nil else{throw usage}
            item["id"]=try integer(a[0]);return edit(item)
        case "validation":
            let sub=a.first ?? "show"
            query["value"]=sub
            switch sub {
            case "show","open","close","reset":guard a.count<=1 else{throw usage}
            case "set","preview":try arity(2);query["config"]=try json(a[1])
            case "read":
                guard a.count<=2 else{throw usage}
                if a.count==2{query["options"]=try json(a[1])}
            default:throw usage
            }
        case "trace":
            guard let sub=a.first else{throw usage}
            query["value"]=sub
            switch sub {
            case "request":try arity(2);query["scope"]=a[1]
            case "write":try arity(2);query["report"]=try json(a[1])
            case "read":try arity(2);query["version"]=try integer(a[1])
            case "list","status":try arity(1)
            default:throw usage
            }
        case "reveal":try arity(1);query["id"]=try integer(a[0])
        case "table":
            guard a.count==1 || a.count==3 else{throw usage}
            query["id"]=try integer(a[0])
            if a.count==3 {query["offset"]=try integer(a[1],min:0);query["limit"]=try integer(a[2])}
        case "cell","select","set":
            try arity(cmd=="set" ? 4:3)
            var item:Object=["id":try integer(a[0]),"row":try integer(a[1]),"col":try integer(a[2])]
            if cmd=="set" {item["value"]=try number(a[3]);return edit(item)}
            query.merge(item){_,v in v}
        case "move":
            try arity(3)
            return edit(["id":try integer(a[0]),"x":try number(a[1]),"y":try number(a[2])])
        case "rename","color":
            try arity(2)
            return edit(["id":try integer(a[0]),cmd=="rename" ? "name":"color":a[1]])
        case "batch":
            if a.isEmpty {break}
            if a.first=="show" {try arity(2);query["index"]=try integer(a[1])}
            else {
                guard a.count==1 || a.count==2 else{throw usage}
                query["size"]=try integer(a[0]);query["mode"]=a.count==2 ? a[1]:"independent"
            }
        case "schedule":
            if a==["off"] {return edit(["rounds":NSNull()])}
            try arity(2)
            return edit(["rounds":try integer(a[0]),"stepsPerRound":try integer(a[1])])
        case "rate","goal":
            try arity(1)
            if cmd=="goal",a[0]=="null" {return edit(["value":NSNull()])}
            return edit(["value":try number(a[0])])
        case "flow":
            guard a.isEmpty || (a.count==1 && ["on","off"].contains(a[0])) else{throw usage}
            if let arg=a.first{query["value"]=arg}
        case "train","mode":
            try arity(1)
            guard (cmd=="train" ? ["start","pause","step"]:["gradient","change","recovery","none"]).contains(a[0]) else{throw usage}
            query["value"]=a[0]
        case "preset":
            guard let sub=a.first else{throw usage}
            query["value"]=sub
            switch sub {
            case "list":try arity(1)
            case "show","delete":try arity(2);query["id"]=a[1]
            case "create":
                try arity(2)
                guard let item=try json(a[1]) as? Object else{throw Fault("需要预设 JSON 对象")}
                query["preset"]=item
            case "from":
                guard a.count==2 || a.count==3 else{throw usage}
                query["id"]=try integer(a[1])
                if a.count==3 {query["name"]=a[2]}
            case "insert":
                try arity(4);query["id"]=a[1]
                query["x"]=try number(a[2]);query["y"]=try number(a[3])
            default:throw usage
            }
        case "viewer":
            guard let sub=a.first else{throw usage}
            query["value"]=sub
            switch sub {
            case "open":
                guard a.count==2 || a.count==3 else{throw usage}
                query["path"]=try file(a[1],ext:"msmc").path
                if a.count==3 {query["id"]=a[2]}
            case "select":try arity(2);query["id"]=a[1]
            case "status","show","close","play","pause":try arity(1)
            default:throw usage
            }
        case "apply","validate":
            var payload=a
            if payload.first=="--strict" {query["strict"]=true;payload.removeFirst()}
            if cmd=="validate",payload.isEmpty {query["edits"]=[Object]();return query}
            guard payload.count==1,let edits=try json(payload[0]) as? [Object],!edits.isEmpty || cmd=="validate" else{throw Fault("需要 JSON 编辑数组")}
            query["edits"]=edits
        case "call":
            try arity(1)
            guard let raw=try json(a[0]) as? Object,raw["command"] is String else{throw Fault("需要带 command 的 JSON 对象")}
            return raw
        default:throw usage
        }
        return query
    }

    // Resolve note paths in the CLI process. No socket command asks the
    // application to read arbitrary files or to interpret the text as code.
    private static func skillRequest(_ args:[String])throws->Object {
        let usage=Fault("请查看 msm help 中的 skill 命令")
        guard let action=args.first else{throw usage}
        var request:Object=["command":"skill","value":action=="save" ? "extract":action]
        func object(_ raw:String)throws->Object {
            guard let payload=try json(raw) as? Object else{throw Fault("需要连接组 JSON 对象")}
            return payload
        }
        switch action {
        case "list":guard args.count==1 else{throw usage}
        case "show","demo":
            guard args.count==2 || (action=="demo" && args.count==1) else{throw usage}
            if args.count==2 {request["id"]=args[1]}
        case "probe":
            guard args.count==2 else{throw usage}
            request["probe"]=try object(args[1])
        case "preview","extract","save":
            guard [2,4,6].contains(args.count) else{throw usage}
            var spec=try object(args[1])
            for i in stride(from:2,to:args.count,by:2) {
                let key:String
                switch args[i] {
                case "--description-file":key="description"
                case "--evidence-file":key="evidence"
                default:throw usage
                }
                guard spec[key]==nil else{throw Fault("重复指定 "+key)}
                let url=URL(fileURLWithPath:(args[i+1] as NSString).expandingTildeInPath)
                guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile==true else{throw Fault("需要普通 UTF-8 文本文件")}
                let file=try FileHandle(forReadingFrom:url)
                defer{try? file.close()}
                guard let data=try file.read(upToCount:limit+1),data.count<=limit,
                      let text=String(data:data,encoding:.utf8) else{throw Fault("文件为空、过大或不是 UTF-8 文本")}
                spec[key]=text
            }
            request["skill"]=spec
        case "insert":
            guard (2...5).contains(args.count) else{throw usage}
            request["id"]=args[1]
            if args.count>=4 {request["x"]=try number(args[2]);request["y"]=try number(args[3])}
            if args.count==3 || args.count==5 {request["connections"]=try object(args[args.count-1])}
        default:throw usage
        }
        return request
    }

    private static func feed(_ a:[String],session:Session)throws->Object {
        guard let map=try json(a.last!) as? [String:String],!map.isEmpty else{throw Fault("需要表号与数据源的映射")}
        let graph=try session.send(["command":"graph"])
        guard let state=graph["state"] as? Object,let project=state["project"] as? String,let revision=state["revision"] as? Int,
              let tables=graph["tables"] as? [Object] else{throw Fault("项目结构不完整","protocol")}
        let pinned=Session(pid:session.pid,guards:session.guards.merging(["project":project,"revision":revision]){_,v in v})
        let path:String,id:String
        var digest:String?
        if a[1]=="@" {
            let status=try pinned.send(["command":"viewer","value":"status"])
            guard let viewer=status["viewer"] as? Object,let p=viewer["path"] as? String,let i=viewer["id"] as? String else{
                throw Fault("语料查看器尚未选中样本","no_record")
            }
            path=p;id=i;digest=viewer["digest"] as? String
        }else{path=a[1];id=a[2]}
        let snapshot=try CorpusCLI.Library(file(path,ext:"msmc"))
        if let digest,snapshot.digest != digest {throw Fault("磁盘语料已变化，请重新打开","stale_corpus")}
        let record=try snapshot.data(id)
        guard a[0]=="preview" || ["train","validation"].contains(record.split) else{throw Fault("测试集仅可预览","test_split")}
        let words=graph["words"] as? [String] ?? []
        let dual=graph["textTask"] as? String=="dual"
        if dual {
            guard let inputID=graph["textInput"] as? Int else{throw Fault("无法确定前文输入表","protocol")}
            guard map.count==1,["text.input","vector:tokens"].contains(map[String(inputID)] ?? "") else{
                throw Fault("双层项目需将表 \(inputID) 映射到 text.input 或 vector:tokens")
            }
        }
        var edits=[Object](),tokens:[Int]?
        for key in map.keys.sorted() {
            let tid=try integer(key)
            guard String(tid)==key,let t=tables.first(where:{$0["id"] as? Int==tid}),
                  let op=t["op"] as? String,op=="input" || op=="target",
                  let rows=t["rows"] as? Int,let cols=t["cols"] as? Int,
                  (1...4096).contains(rows),(1...4096).contains(cols),rows*cols<=2_000_000 else{throw Fault("表 \(key) 不是可写入的输入或目标表")}
            let source=map[key]!
            let values:[Float]
            if dual {
                var all:[Float]
                if source=="text.input" {
                    all=try CorpusFeatures.values(record,source:source,rows:rows,cols:cols,words:words)
                    let target=try CorpusFeatures.values(record,source:"text.target",rows:rows,cols:cols,words:words)
                    all.append(target.last!)
                }else{
                    all=try CorpusFeatures.values(record,source:source,rows:1,cols:rows*cols+1,words:words)
                }
                tokens=try all.map{ value in
                    guard let i=Int(exactly:value),words.indices.contains(i) else{throw Fault("语料词号无效")}
                    return i
                }
                values=Array(all.dropLast())
            }else{values=try CorpusFeatures.values(record,source:source,rows:rows,cols:cols,words:words)}
            edits.append(["action":"values","id":tid,"values":values])
        }
        var request:Object=["split":record.split,"edits":edits]
        if let tokens {request["tokens"]=tokens}
        if a[0]=="preview" {request["ok"]=true;request["state"]=state;request["id"]=id;return request}
        if let digest{request["viewerDigest"]=digest;request["viewerID"]=id}
        request["command"]="feed"
        return try pinned.send(request)
    }
}
