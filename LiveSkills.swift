import Foundation

// The CLI is a thin adapter over the same extraction, library, insertion and
// intervention code used by the AppKit panels. No graph protocol uses slot 0.
private extension SkillPort {
    var livePort:ObjectMap {
        var result:ObjectMap=["id":id,"name":name,"embedded":embedded,
                              "pins":pins.map{["id":$0.table,"port":$0.slot+1]}]
        if let table {result["table"]=table}
        if let rows {result["rows"]=rows}
        if let cols {result["cols"]=cols}
        return result
    }
}

extension SkillInstance {
    // Members can be moved, removed or rewired after insertion. Re-read each
    // source independently. A fan-out that split no longer has one table ID.
    func liveBindings(_ group:TileGroup,_ sheet:Sheet,_ plan:Plan)->ObjectMap {
        let members=Set(group.members)
        let liveInputs=inputs.compactMap { p -> ObjectMap? in
            var sources=Set<Int?>()
            let pins=p.pins.compactMap { pin -> ObjectMap? in
                guard members.contains(pin.table),let tile=sheet.at(pin.table),
                      tile.wires.indices.contains(pin.slot) else{return nil}
                let source=tile.wires[pin.slot]
                sources.insert(source)
                return ["id":pin.table,"port":pin.slot+1,"source":(source as Any?) ?? NSNull()]
            }
            guard !pins.isEmpty else{return nil}
            var input:ObjectMap=["id":p.id,"name":p.name,"pins":pins,"embedded":false]
            if sources.count==1,let id=sources.first ?? nil {
                input["table"]=id
                input["embedded"]=p.embedded && p.table==id && members.contains(id)
                if let shape=plan.shapes[id] {input["rows"]=shape.r;input["cols"]=shape.c}
            }
            return input
        }
        let liveOutputs=outputs.compactMap { p -> ObjectMap? in
            guard let id=p.table,members.contains(id),sheet.at(id) != nil else{return nil}
            var targets=[[String:Int]]()
            for tile in sheet.tiles where !members.contains(tile.id) {
                for (i,source) in tile.wires.enumerated() where source==id {
                    targets.append(["id":tile.id,"port":i+1])
                }
            }
            var output:ObjectMap=["id":p.id,"name":p.name,"table":id,"targets":targets]
            if let shape=plan.shapes[id] {output["rows"]=shape.r;output["cols"]=shape.c}
            return output
        }
        var result:ObjectMap=["id":id,"inputs":liveInputs,"outputs":liveOutputs]
        result["plugin"]=pluginID;result["pluginVersion"]=pluginVersion
        return result
    }
}

private extension ConnectionSkill {
    var liveSummary:ObjectMap {
        var result:ObjectMap=["id":id,"name":name,"builtIn":builtin,"tableCount":tiles.count,
         "parameters":tiles.reduce(0){$0+$1.parameterCount},
         "inputCount":inputs.count,"outputCount":outputs.count]
        result["plugin"]=pluginID;result["pluginVersion"]=pluginVersion
        return result
    }

    var liveSkill:ObjectMap {
        var result=liveSummary
        result["description"]=summary
        result["evidence"]=evidence
        result["inputs"]=inputs.map(\.livePort)
        result["outputs"]=outputs.map(\.livePort)
        result["tables"]=tiles.map{ t -> ObjectMap in
            let sources:[Any]=t.wires.map{($0 as Any?) ?? NSNull()}
            var table:ObjectMap=["id":t.id,"name":t.name,"op":String(describing:t.op),"ports":t.portTitles,
                                 "sources":sources,"rows":t.rows,"cols":t.cols,"x":t.x,"y":t.y,
                                 "parameters":t.parameterCount]
            if let formula=t.expression {table["formula"]=formula}
            if let overrides=t.overrides {table["overrideCount"]=overrides.count}
            if t.op == .scale {table["factor"]=t.factor}
            t.describeLiveTensor(&table)
            if !t.data.isEmpty {
                table["preview"]=Array(t.data.prefix(8))
                table["valueCount"]=t.data.count
            }
            return table
        }
        return result
    }
}

extension Studio {
    func skillCommand(_ action:String,_ q:ObjectMap)throws->ObjectMap {
        func fields(_ keys:String="")throws {try q.only("command project revision step value "+keys)}
        switch action {
        case "list":
            try fields()
            return ["skills":try connectionSkills().map(\.liveSummary)]
        case "show":
            try fields("id")
            return ["skill":try connectionSkill(q.text("id")).liveSkill]
        case "demo":
            try fields("id")
            let id=try q["id"]==nil ? "carry":q.text("id")
            let example=try connectionSkill(id)
            guard example.builtin else{throw LiveFault("请选择支持干预演示的内置连接组")}
            let result:(text:String,details:ObjectMap)
            switch example.id {
            case "carry","carry-example":result=try runCarryDemo()
            case "conv1d","conv1d-train":result=try runConvDemo()
            default:throw LiveFault("该连接组没有内置干预演示")
            }
            return ["text":result.text,"details":result.details]
        case "probe":
            try fields("probe")
            guard let spec=q["probe"] as? ObjectMap else{throw LiveFault("需要干预参数 JSON 对象")}
            try spec.only("tables observe mode")
            let ids=try spec.skillIDs("tables")
            guard !ids.isEmpty else{throw LiveFault("请指定要干预的表格")}
            let observer=try spec["observe"]==nil ? nil:spec.int("observe")
            let mode=try spec["mode"]==nil ? "zero":spec.text("mode")
            let result=try probeSignals(Set(ids),observe:observer,mode:mode)
            return ["text":result.text,"details":result.details]
        case "preview","extract":
            try fields("skill")
            guard let spec=q["skill"] as? ObjectMap else{throw LiveFault("需要连接组 JSON 对象")}
            let saving=action=="extract"
            let draft=try liveSkillDraft(spec,saving:saving)
            let skill=try saving ? saveSkill(draft):draft
            return ["skill":skill.liveSkill,"saved":saving]
        case "insert":
            try fields("id x y connections")
            let skill=try connectionSkill(q.text("id"))
            let position:Pt?=try q["x"]==nil && q["y"]==nil ? nil:Pt(x:q.number("x"),y:q.number("y"))
            guard let links=(q["connections"] ?? ObjectMap()) as? ObjectMap else{throw LiveFault("需要连接对象")}
            try links.only("inputs outputs")
            let inputs=try links.skillEntries("inputs").mapValues{try (["id":$0] as ObjectMap).int("id")}
            let outputs=try links.skillEntries("outputs").mapValues{value -> [SkillPin] in
                let targets=value as? [Any] ?? [value]
                guard !targets.isEmpty else{throw LiveFault("输出去向不能为空")}
                return try targets.map { target in
                    guard let pin=target as? ObjectMap else{throw LiveFault("每个输出去向需要 id 和 port")}
                    try pin.only("id port")
                    return SkillPin(table:try pin.int("id"),slot:try pin.int("port")-1)
                }
            }
            let inserted=try insertSkill(skill,at:position,inputs:inputs,outputs:outputs)
            let map=Dictionary(uniqueKeysWithValues:inserted.mapping.map{(String($0.key),$0.value)})
            return ["group":inserted.group,"mapping":map,"outputs":inserted.outputs,"skill":skill.liveSummary]
        default:throw LiveFault("未知连接组动作")
        }
    }

    private func liveSkillDraft(_ spec:ObjectMap,saving:Bool)throws->ConnectionSkill {
        try spec.only("tables groups name description evidence inputs outputs")
        var selected=try Set(spec.skillIDs("tables"))
        for id in try spec.skillIDs("groups") {
            guard let group=sheet.groups?.first(where:{$0.id==id}) else{throw LiveFault("找不到组 \(id)","not_found")}
            selected.formUnion(group.members)
        }
        // An explicitly empty array must not accidentally save the selection.
        if spec["tables"]==nil && spec["groups"]==nil {selected=selectedTiles}
        var draft=try skillDraft(selected)
        if saving || spec["name"] != nil {draft.name=try spec.text("name",limit:48)}
        if spec["description"] != nil {draft.summary=try spec.text("description",limit:2000)}
        if spec["evidence"] != nil {draft.evidence=try spec.text("evidence",limit:16000)}
        func rename(_ key:String,_ ports:inout [SkillPort])throws {
            let names=try spec.skillEntries(key)
            let ids=Set(ports.map(\.id))
            for id in names.keys {
                guard let i=ports.firstIndex(where:{$0.id==id}) else{throw LiveFault("找不到端口 "+id)}
                let name=try names.text(id,limit:48).trimmingCharacters(in:.whitespacesAndNewlines)
                guard !name.contains("\n"),!ids.contains(name) || id==name else{throw LiveFault("端口名称不能换行或占用其他端口编号")}
                ports[i].name=name
            }
            guard Set(ports.map(\.name)).count==ports.count else{throw LiveFault("同类端口名称不能重复")}
        }
        try rename("inputs",&draft.inputs)
        try rename("outputs",&draft.outputs)
        return draft
    }
}

private extension Dictionary where Key==String,Value==Any {
    func skillIDs(_ key:String)throws->[Int] {
        guard let list=(self[key] ?? [Any]()) as? [Any],list.count<=256 else{throw LiveFault(key+" 需要 ID 数组")}
        return try list.map{try (["id":$0] as ObjectMap).int("id")}
    }

    func skillEntries(_ key:String)throws->ObjectMap {
        guard let entries=(self[key] ?? ObjectMap()) as? ObjectMap else{throw LiveFault(key+" 需要端口映射对象")}
        return entries
    }
}
