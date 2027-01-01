import AppKit

// The registry accepts local data, never executable code. A plug-in expands
// into regular MSM tables on insertion. Saved instances are self-contained.
final class PluginRegistry {
    static let shared=PluginRegistry()
    private static let operations=Op.allCases.map{String(describing:$0)}
    private struct Entry:Decodable {
        let id:String
        let file:String?
        let factory:String?
    }
    private struct Manifest:Decodable {
        let id,name,version:String
        let api:Int
        let dependencies,operators:[String]
        let skills:[Entry]
        let capabilities:[String]?
    }
    private final class Module {
        let manifest:Manifest, url:URL, trusted:Bool
        var problem:String?
        var content:[ConnectionSkill]?
        init(_ manifest:Manifest,_ url:URL,_ trusted:Bool){
            self.manifest=manifest;self.url=url;self.trusted=trusted
        }
    }
    private var modules=[Module]()
    private var warnings=[String]()
    private var disabled=Set<String>()
    private let bundled:URL, local:URL, preference:URL
    private var resolved=false
    private init(){
        let testing=CommandLine.arguments.contains("--verify")
        let fallback=URL(fileURLWithPath:FileManager.default.currentDirectoryPath,isDirectory:true)
        let base=Bundle.main.resourceURL?.appendingPathComponent("Plugins")
        bundled=testing && (base==nil || !FileManager.default.fileExists(atPath:base!.path))
            ? fallback.appendingPathComponent("Plugins"):(base ?? Bundle.main.bundleURL.appendingPathComponent("Plugins"))
        let home:URL
        if testing {
            let path=ProcessInfo.processInfo.environment["MSM_QA_BACKUPS"]
            home=path.map{URL(fileURLWithPath:$0,isDirectory:true)} ?? FileManager.default.temporaryDirectory.appendingPathComponent("MSM-test-\(getpid())")
        }else{
            home=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("MSM Personal/Workspace")
        }
        local=home.appendingPathComponent("Plugins")
        preference=home.appendingPathComponent("DisabledPlugins.json")
        reload()
    }

    private static func validID(_ s:String)->Bool {
        s.range(of:"^[a-z][a-z0-9.-]{0,79}$",options:.regularExpression) != nil && !s.contains("..") && !s.contains("\n")
    }
    private static func bytes(_ root:URL,_ file:String,limit:Int)throws->Data {
        let url=root.appendingPathComponent(file)
        let attr=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard attr.isRegularFile==true,attr.isSymbolicLink != true,(attr.fileSize ?? Int.max)<=limit else{throw Issue("只接受限定大小的普通文件")}
        let data=try Data(contentsOf:url)
        guard data.count<=limit else{throw Issue("文件超出限制")}
        return data
    }
    func reload(){
        defer {NotificationCenter.default.post(name:SDSession.registryChanged,object:nil)}
        modules.removeAll();warnings.removeAll();resolved=false
        disabled=(try? JSONDecoder().decode(Set<String>.self,from:Data(contentsOf:preference))) ?? []
        var seen=Set<String>()
        for (root,trusted) in [(bundled,true),(local,false)] {
            guard FileManager.default.fileExists(atPath:root.path) else{continue}
            do {
                let urls=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
                    .filter{$0.pathExtension=="msmplugin"}.sorted{$0.lastPathComponent<$1.lastPathComponent}
                if urls.count>64 {warnings.append("每个插件目录最多读取 64 个包")}
                for url in urls.prefix(64) {
                    do {
                        let attr=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
                        guard attr.isDirectory==true,attr.isSymbolicLink != true else{throw Issue("需要独立插件目录")}
                        let data=try Self.bytes(url,"manifest.json",limit:32768)
                        let m=try JSONDecoder().decode(Manifest.self,from:data)
                        guard Self.validID(m.id),(1...48).contains(m.name.count),!m.name.contains("\n"),
                              m.version.range(of:"^[0-9]{1,6}\\.[0-9]{1,6}\\.[0-9]{1,6}$",options:.regularExpression) != nil,
                              (1...8).contains(m.skills.count),m.dependencies.allSatisfy(Self.validID) else{throw Issue("插件标识、名称、版本或依赖格式无效")}
                        guard seen.insert(m.id).inserted else{throw Issue("插件标识冲突 · \(m.id)")}
                        let item=Module(m,url,trusted)
                        if m.api != 1 {item.problem="不兼容的接口版本 \(m.api)，需要 1"}
                        else if let op=m.operators.first(where:{!Self.operations.contains($0)}){item.problem="缺少算子 \(op)"}
                        else if m.skills.contains(where:{!Self.validID($0.id) || UUID(uuidString:$0.id) != nil || ($0.file==nil)==($0.factory==nil)}){item.problem="Skill 标识或定义无效"}
                        modules.append(item)
                    }catch{warnings.append(url.lastPathComponent+" · "+error.localizedDescription)}
                }
            }catch{warnings.append(error.localizedDescription)}
        }
    }

    // Resolve in dependency order. Errors stay local to the package and its
    // dependents. A broken package never claims any names from healthy entries.
    private func resolve(){
        guard !resolved else{return}
        resolved=true
        var ready=Set<String>(),ids=Set(["carry","carry-example"]),names=Set(["自学进位","自学进位 · 四位联算"])
        var pending=modules.filter{!disabled.contains($0.manifest.id) && $0.problem==nil}
        while let i=pending.firstIndex(where:{Set($0.manifest.dependencies).isSubset(of:ready)}) {
            let module=pending.remove(at:i),m=module.manifest
            do{
                var reserved=ids,titles=names,items=[ConnectionSkill]()
                for entry in m.skills {
                    var skill=try definition(module,entry)
                    guard skill.id==entry.id,reserved.insert(skill.id).inserted,titles.insert(skill.name).inserted else{throw Issue("Skill 名称或编号冲突 · \(entry.id)")}
                    guard Set(skill.tiles.map{String(describing:$0.op)}).isSubset(of:Set(m.operators)) else{throw Issue("含未声明的算子")}
                    try skill.validate()
                    skill.pluginID=m.id;skill.pluginVersion=m.version
                    items.append(skill)
                }
                ids=reserved;names=titles;module.content=items;ready.insert(m.id)
            }catch{module.problem=error.localizedDescription}
        }
        for item in pending {
            item.problem="依赖不可用或成环 · "+item.manifest.dependencies.filter{!ready.contains($0)}.joined(separator:"、")
        }
    }

    private func definition(_ module:Module,_ entry:Entry)throws->ConnectionSkill {
        if let factory=entry.factory {
            guard module.trusted,module.manifest.id=="msm.convolution",factory==entry.id,
                  ["conv1d","conv1d-train"].contains(factory) else{throw Issue("此包不能加载原生工厂")}
            return try ConvSkill.make(training:factory=="conv1d-train")
        }
        guard let file=entry.file,file.hasSuffix(".json"),Self.validID(String(file.dropLast(5))),
              !["conv1d","conv1d-train"].contains(entry.id) else{throw Issue("使用单个 JSON 文件名，不能引用路径或受保护的编号")}
        let data=try Self.bytes(module.url,file,limit:512*1024)
        guard let spec=try JSONSerialization.jsonObject(with:data) as? ObjectMap,
              let tables=spec["tables"] as? [ObjectMap],(2...64).contains(tables.count) else{throw Issue("每个组件需要 2 至 64 张表")}
        try spec.only("name description evidence tables inputs outputs")
        let name=try spec.text("name",limit:48)
        var sheet=Sheet(title:name,tiles:[])
        for data in tables {
            guard data["action"] as? String=="add",let op=data["op"] as? String,module.manifest.operators.contains(op) else{throw Issue("只允许声明表格与清单内的算子")}
            let r=try data["rows"]==nil ? 1:data.int("rows",1...4096)
            let c=try data["cols"]==nil ? 1:data.int("cols",1...4096)
            guard r*c<=65536,!["input","target","weight"].contains(op) || data["values"] != nil else{throw Issue("请提供完整的表格初值，并将表格限制在 65536 格以内")}
            try sheet.applyLiveEdit(data)
        }
        let plan=try sheet.plan()
        guard plan.pending.isEmpty,plan.count<=262144 else{throw Issue("连接缺失或超过插件的数值容量")}
        for i in sheet.tiles.indices {
            let size=plan.shapes[sheet.tiles[i].id]!
            sheet.tiles[i].rows=size.r;sheet.tiles[i].cols=size.c
        }
        func ports(_ input:Bool)throws->[SkillPort] {
            guard let items=spec[input ? "inputs":"outputs"] as? [ObjectMap],input || !items.isEmpty else{throw Issue("请声明输入及输出端口")}
            var seen=Set<Int>()
            return try items.enumerated().map { i,object in
                try object.only("table name")
                let id=try object.int("table")
                guard let shape=plan.shapes[id],seen.insert(id).inserted else{throw Issue("端口重复或引用了不存在的表格")}
                var pins=[SkillPin]()
                if input {
                    for t in sheet.tiles {for (j,source) in t.wires.enumerated() where source==id {
                        pins.append(SkillPin(table:t.id,slot:j))
                    }}
                }
                return SkillPort(id:(input ? "in":"out")+String(i+1),name:try object.text("name",limit:48),table:id,
                                 pins:pins,rows:shape.r,cols:shape.c,embedded:input)
            }
        }
        return try ConnectionSkill(id:entry.id,name:name,summary:spec.text("description",limit:2000),
                                   evidence:spec.text("evidence",limit:16000),tiles:sheet.tiles,words:[],
                                   inputs:ports(true),outputs:ports(false))
    }

    // A local manifest cannot nominate an executable. Only the bundled
    // diffusion plug-in can opt in to the reviewed image host.
    var diffusionEnabled:Bool {
        resolve()
        return modules.contains{ $0.trusted && $0.manifest.id=="msm.diffusion" &&
            $0.content != nil && $0.manifest.capabilities?.contains("sd15.diffusers.v1")==true }
    }
    var skills:[ConnectionSkill] {
        resolve()
        return modules.flatMap{$0.content ?? []}
    }
    func setEnabled(_ enabled:Bool,id:String)throws {
        guard modules.contains(where:{$0.manifest.id==id}) else{throw Issue("插件不存在")}
        var next=disabled
        if enabled {next.remove(id)}else{next.insert(id)}
        try FileManager.default.createDirectory(at:preference.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(next.sorted()).write(to:preference,options:.atomic)
        reload()
    }
    var report:ObjectMap {
        resolve()
        var diagnostic=warnings
        let entries:[ObjectMap]=modules.map { module in
            let m=module.manifest
            if let problem=module.problem {diagnostic.append(m.name+" · "+problem)}
            return ["id":m.id,"name":m.name,"api":m.api,"version":m.version,"enabled":!disabled.contains(m.id),
                    "loaded":module.content != nil,"diagnostic":module.problem ?? "","dependencies":m.dependencies,
                    "capabilities":module.trusted && m.id=="msm.diffusion" && diffusionEnabled ? ["sd15.diffusers.v1"]:[],
                    "skills":m.skills.map(\.id),"operators":m.operators,"bundled":module.trusted]
        }
        return ["plugins":entries,"diagnostics":diagnostic,"operators":Self.operations,"api":1]
    }

    func appendMenu(_ menu:NSMenu,_ studio:Studio){
        resolve()
        let parent=NSMenuItem(title:"神经网络插件",action:nil,keyEquivalent:"")
        parent.useSymbol("puzzlepiece.extension")
        let list=NSMenu();list.autoenablesItems=false
        for module in modules {
            let m=module.manifest,enabled = !disabled.contains(m.id)
            list.act(m.name+"　"+m.version+(module.problem == nil ? "":"　⚠")){[weak studio] in
                do {
                    try self.setEnabled(!enabled,id:m.id)
                    self.resolve()
                    let problem=self.modules.first{$0.manifest.id==m.id}?.problem
                    studio?.tell(problem ?? (m.name+(enabled ? " 已停用":" 已启用")))
                }catch{studio?.tell(error.localizedDescription)}
            }
            list.items.last?.state=enabled ? .on:.off
            list.items.last?.toolTip=module.problem ?? ([m.id]+m.skills.map(\.id)).joined(separator:" · ")
        }
        if !modules.isEmpty{list.addItem(.separator())}
        for warning in warnings.prefix(5) {
            let item=NSMenuItem(title:"⚠ "+String(warning.prefix(72)),action:nil,keyEquivalent:"")
            item.toolTip=warning;item.isEnabled=false;list.addItem(item)
        }
        list.act("重新加载插件",symbol:"arrow.clockwise"){[weak studio] in
            self.reload();self.resolve()
            studio?.tell("已加载 \(self.modules.filter{$0.content != nil}.count) 个插件")
        }
        parent.submenu=list;menu.addItem(parent)
    }
}

extension Studio {
    func pluginCommand(_ q:ObjectMap)throws->ObjectMap {
        let action=try q.text("value"),registry=PluginRegistry.shared
        try q.only("command value revision project step"+(["enable","disable"].contains(action) ? " id":""))
        switch action {
        case "list":break
        case "reload":registry.reload()
        case "enable","disable":try registry.setEnabled(action=="enable",id:q.text("id"))
        default:throw LiveFault("未知的插件操作")
        }
        return registry.report
    }
}
