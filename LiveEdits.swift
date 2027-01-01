import Foundation
import CoreFoundation

typealias ObjectMap = [String:Any]

struct LiveFault:LocalizedError {
    let code:String, message:String
    var errorDescription:String?{message}
    init(_ msg:String,_ code:String="invalid_request"){self.code=code;message=msg}
}

extension Dictionary where Key==String,Value==Any {
    func only(_ names:String)throws{
        let allowed=Set(names.split(separator:" ").map(String.init))
        if let key=keys.first(where:{!allowed.contains($0)}) {throw LiveFault("未知字段 "+key)}
    }
    func text(_ key:String,limit:Int=128)throws->String {
        guard let v=self[key] as? String, !v.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              v.count<=limit,!v.contains("\0") else{throw LiveFault("字符串无效 "+key)}
        return v
    }
    func number(_ key:String)throws->Double {
        guard let v=self[key] as? NSNumber,CFGetTypeID(v) != CFBooleanGetTypeID(),v.doubleValue.isFinite else{throw LiveFault("数值无效 "+key)}
        return v.doubleValue
    }
    func int(_ key:String,_ bounds:ClosedRange<Int> = 1...999999)throws->Int {
        guard let i=Int(exactly:try number(key)),bounds.contains(i) else{throw LiveFault("整数越界 "+key)}
        return i
    }
    func floats(_ count:Int)throws->[Float] {
        guard let numbers=self["values"] as? [NSNumber],numbers.count==count else{throw LiveFault("需要 \(count) 个数值，按行排列")}
        return try numbers.map { n in
            guard CFGetTypeID(n) != CFBooleanGetTypeID(),n.floatValue.isFinite else{throw LiveFault("无效数据")}
            return n.floatValue
        }
    }
    func colorKey()throws->String? {
        if self["color"] is NSNull{return nil}
        let name=try text("color")
        if name=="default"{return nil}
        guard CanvasColors.isValid(name) else{throw LiveFault("颜色无效")}
        return name
    }
    func cellIndex(_ shape:Shape)throws->Int{
        let r=try int("row",1...shape.r),c=try int("col",1...shape.c)
        return (r-1)*shape.c+c-1
    }
}

// Only expose fields used by this operation. The same shape is accepted by
// add, transform and preset create, and returned by graph and skill show.
extension TensorConfig {
    func liveConfig(_ op:Op)->ObjectMap {
        switch op {
        case .window:
            return ["axis":axis.rawValue,"channels":channels,"width":width,"stride":stride,
                    "dilation":dilation,"left":left,"right":right,"causal":causal]
        case .concat,.sumAxis,.meanAxis,.maxAxis:return ["axis":axis.rawValue]
        case .slice:return ["axis":axis.rawValue,"start":start,"length":length]
        case .topK:return ["axis":axis.rawValue,"length":length]
        case .batchMat:return ["batches":batches]
        default:return [:]
        }
    }

    static func fromLive(_ value:Any,op:Op)throws->TensorConfig {
        guard op.tensorOptions,let fields=value as? ObjectMap else{throw LiveFault("该运算需要适用的 transform 对象")}
        var config=TensorConfig()
        try fields.only(config.liveConfig(op).keys.joined(separator:" "))
        if fields["axis"] != nil {
            guard let axis=TensorAxis(rawValue:try fields.text("axis")) else{throw LiveFault("axis 仅支持 rows 或 columns")}
            config.axis=axis
        }
        if fields["causal"] != nil {
            guard let flag=fields["causal"] as? NSNumber,CFGetTypeID(flag)==CFBooleanGetTypeID() else{throw LiveFault("causal 需要布尔值")}
            config.causal=flag.boolValue
        }
        for (key,path) in [("channels",\Self.channels),("width",\Self.width),("stride",\Self.stride),
                           ("dilation",\Self.dilation),("left",\Self.left),("right",\Self.right),
                           ("start",\Self.start),("length",\Self.length),("batches",\Self.batches)] where fields[key] != nil {
            let minimum=(key=="left" || key=="right") ? 0:1
            config[keyPath:path]=try fields.int(key,minimum...4096)
        }
        guard !config.causal || (config.left==0 && config.right==0) else{throw LiveFault("因果窗口已自动向左补零，请将 left 和 right 留空或设为 0")}
        return config
    }
}

extension Tile {
    func describeLiveTensor(_ result:inout ObjectMap) {
        if op.tensorOptions {result["transform"]=(transform ?? TensorConfig()).liveConfig(op)}
        if op.tensor || op == .sigmoid || op == .selectMask {result["rule"]=tensorRule}
    }
}

extension Sheet {
    // All mutations here affect a private candidate only. Compile and evaluate once after the batch.
    mutating func applyLiveEdit(_ e:ObjectMap)throws{
        let action=try e.text("action")
        switch action {
        case "plot","unplot":
            guard let id=UUID(uuidString:try e.text("key")) else{throw LiveFault("需要图表 UUID")}
            var items=plots ?? []
            if action=="unplot" {
                try e.only("action key")
                guard let i=items.firstIndex(where:{$0.id==id}) else{throw LiveFault("找不到图表")}
                items.remove(at:i)
            }else{
                try e.only("action key kind sources x y width height data slice index")
                guard let kind=TablePlot.Kind(rawValue:try e.text("kind")),
                      let sources=e["sources"] as? [NSNumber] else{throw LiveFault("图表参数无效")}
                let ids=try sources.map{n in try (["id":n] as ObjectMap).int("id")}
                var p=TablePlot(id:id,kind:kind,sources:ids,x:try e.number("x"),y:try e.number("y"))
                if e["width"] != nil{p.width=try e.number("width")}
                if e["height"] != nil{p.height=try e.number("height")}
                if e["data"] != nil{
                    guard let type=TablePlot.DataMode(rawValue:try e.text("data")) else{throw LiveFault("图表数据类型无效")}
                    p.data=type
                }
                if e["slice"] != nil{
                    guard let scope=TablePlot.Slice(rawValue:try e.text("slice")) else{throw LiveFault("图表范围无效")}
                    p.slice=scope
                }
                if e["index"] != nil{p.index=try e.int("index",1...4096)}
                if let i=items.firstIndex(where:{$0.id==id}){items[i]=p}else{items.append(p)}
            }
            plots=items.isEmpty ? nil:items
            return
        case "words":try setVocabulary(e);return
        case "inputSources":
            try e.only("action id text")
            try exposeSources(lookup:e.int("id"),text:e["text"]==nil ? nil:e.text("text",limit:4096))
            return
        case "text":
            try e.only("action id value")
            try setInputText(e.text("value",limit:4096),source:e.int("id"))
            return
        case "schedule":
            try e.only("action rounds stepsPerRound")
            if e["rounds"] is NSNull,e["stepsPerRound"]==nil {schedule=nil;return}
            let n=TrainingSchedule(rounds:try e.int("rounds"),stepsPerRound:try e.int("stepsPerRound"))
            guard n.valid else{throw LiveFault("训练轮次或步数无效")}
            if schedule?.rounds != n.rounds || schedule?.stepsPerRound != n.stepsPerRound {schedule=n}
            return
        case "rate":
            try e.only("action value");rate=Float(try e.number("value"))
            guard rate>0,rate<=10 else{throw LiveFault("学习率需大于 0 且不超过 10")}
            return
        case "goal":
            try e.only("action value")
            var state=lossState ?? LossState()
            state.goal=e["value"] is NSNull ? nil:Float(try e.number("value"))
            try state.check(step:step);lossState=state;return
        case "add":
            try e.only("action id name op x y rows cols values formula sources factor rowNames columnNames transform")
            let id=try e.int("id")
            guard at(id)==nil,tiles.count<256 else{throw LiveFault("表号已存在或达到上限")}
            let key=try e.text("op")
            guard let op=Op.allCases.first(where:{String(describing:$0)==key}) else{throw LiveFault("未知运算 "+key)}
            let r=try e["rows"] == nil ? 1:e.int("rows",1...4096),c=try e["cols"] == nil ? 1:e.int("cols",1...4096)
            let targetSize=op == .reshape || op == .broadcast
            if targetSize && (e["rows"]==nil || e["cols"]==nil){throw LiveFault("请用 rows 和 cols 指定目标尺寸")}
            guard r*c<=2_000_000,op.root || op == .formula || targetSize || (e["rows"]==nil && e["cols"]==nil) else{throw LiveFault("该运算的尺寸由连线决定或超出容量")}
            let data=try e["values"]==nil ? []:e.floats(r*c)
            guard (op.root || data.isEmpty),op == .formula || e["formula"]==nil,op == .scale || e["factor"]==nil else{throw LiveFault("字段与运算不匹配")}
            var t=Tile(id,op,try e.text("name"),try e.number("x"),try e.number("y"),[],r,c,data)
            if let options=e["transform"] {t.transform=try TensorConfig.fromLive(options,op:op)}
            else if op.tensorOptions {t.transform=TensorConfig()}
            if op == .formula {t.expression=try e.text("formula",limit:512);t.bindings=try Rules(t).bindings;t.wires=Array(repeating:nil,count:t.ports.count)}
            if e["factor"] != nil{t.factor=Float(try e.number("factor"))}
            if e["sources"] != nil {
                guard let list=e["sources"] as? [Any],list.count==t.ports.count else{throw LiveFault("来源数量与端口不匹配")}
                t.wires=try list.map{ v in if v is NSNull{return nil};return try ObjectMap(dictionaryLiteral:("id",v)).int("id") }
            }
            try t.setLabels(e)
            tiles.append(t)
            return
        case "group":
            try e.only("action id name members color")
            let id=try e.int("id")
            guard groups?.contains(where:{$0.id==id}) != true,let list=e["members"] as? [Any],(2...256).contains(list.count) else{throw LiveFault("组号已存在或成员无效")}
            let ids=try list.map{try ObjectMap(dictionaryLiteral:("id",$0)).int("id")}
            guard Set(ids).count==ids.count,ids.allSatisfy({at($0) != nil && group(for:$0)==nil}) else{throw LiveFault("已有归属或成员无效，请先移出")}
            let g=TileGroup(id:id,name:try e.text("name",limit:48),members:ids,tintID:try e["color"]==nil ? nil:e.colorKey())
            groups=(groups ?? [])+[g];return
        case "groupColor","groupName","ungroup":
            let id=try e.int("id")
            guard var gs=groups,let i=gs.firstIndex(where:{$0.id==id}) else{throw LiveFault("未找到组")}
            if action=="groupColor"{try e.only("action id color");gs[i].tintID=try e.colorKey()}
            else if action=="groupName"{try e.only("action id name");gs[i].name=try e.text("name",limit:48)}
            else{try e.only("action id");gs.remove(at:i)}
            groups=gs.isEmpty ? nil:gs;return
        default:break
        }

        let id=try e.int("id")
        guard let i=tiles.firstIndex(where:{$0.id==id}) else{throw LiveFault("未找到表 \(id)","not_found")}
        var tile=tiles[i]
        if tile.sampler != nil && ["set","values","resize"].contains(action){throw LiveFault("请修改来源表或解除取样")}
        if action=="sample" {
            try e.only("action id sources mask every")
            guard tile.canSample,let ids=e["sources"] as? [Any],ids.count==tile.cols else{throw LiveFault("需要单行输入或目标，每列连接一条数据行")}
            let inputs=try ids.map{try ObjectMap(dictionaryLiteral:("id",$0)).int("id")}
            let every=try e["every"]==nil ? 1:e.int("every",0...999999)
            tiles[i].bindSample(inputs,mask:try e.int("mask"),every:every)
            return
        }
        if action=="sampleInterval" {
            try e.only("action id every")
            guard tile.sampler != nil else{throw LiveFault("表格未绑定取样")}
            setSampleInterval(id,every:try e.int("every",0...999999))
            return
        }
        if action=="unsample" {
            try e.only("action id")
            guard tile.sampler != nil else{throw LiveFault("表格未绑定取样")}
            tiles[i].clearSample()
            return
        }
        if tile.inputRole?.discrete==true && ["set","values","resize"].contains(action) {throw LiveFault("请修改原文输入")}
        switch action {
        case "labels":
            try e.only("action id rowNames columnNames")
            guard e["rowNames"] != nil || e["columnNames"] != nil else{throw LiveFault("需要 rowNames 或 columnNames")}
            try tile.setLabels(e)
        case "set","values":
            guard tile.op.root else{throw LiveFault("计算结果需要更改来源或公式","computed_cell")}
            if action=="set" {
                try e.only("action id row col value")
                let offset=try e.cellIndex(Shape(tile.rows,tile.cols))
                tile.data[offset]=Float(try e.number("value"))
            }else{try e.only("action id values");tile.data=try e.floats(tile.data.count)}
        case "transform":
            try e.only("action id transform")
            guard let options=e["transform"] else{throw LiveFault("请指定 transform 参数")}
            tile.transform=try TensorConfig.fromLive(options,op:tile.op)
        case "resize":
            try e.only("action id rows cols")
            let r=try e.int("rows",1...4096),c=try e.int("cols",1...4096)
            guard r*c<=2_000_000,tile.op.root || tile.op == .formula || tile.op == .reshape || tile.op == .broadcast else{throw LiveFault("尺寸不允许")}
            if tile.op.root{tile.resize(r,c)}else{tile.rows=r;tile.cols=c}
            if let names=tile.rowNames {tile.rowNames=Array(names.prefix(r))}
            if let names=tile.columnNames {tile.columnNames=Array(names.prefix(c))}
        case "formula","override":
            guard tile.op == .formula else{throw LiveFault("请选择自由公式表")}
            if action=="formula" {
                try e.only("action id formula")
                tile.expression=try e.text("formula",limit:512)
            }else{
                try e.only("action id row col formula")
                let off=try e.cellIndex(Shape(tile.rows,tile.cols))
                let key="\(off/tile.cols),\(off%tile.cols)"
                var edits=tile.overrides ?? [:]
                edits[key]=e["formula"] is NSNull ? nil:try e.text("formula",limit:512)
                tile.overrides=edits.isEmpty ? nil:edits
            }
            var choices=tile.reservedSources ?? [:]
            for (key,source) in zip(tile.ports,tile.wires){choices[key]=source}
            try tile.bindFormula(choices)
        case "connect","disconnect":
            try e.only(action=="connect" ? "action id port source":"action id port")
            guard !tile.wires.isEmpty else{throw LiveFault("该表没有输入端口")}
            let slot=try e.int("port",1...tile.wires.count)-1
            tile.wires[slot]=action=="connect" ? try e.int("source"):nil
        case "rename":try e.only("action id name");tile.name=try e.text("name")
        case "move":try e.only("action id x y");tile.x=try e.number("x");tile.y=try e.number("y")
        case "color":try e.only("action id color");tile.tintID=try e.colorKey()
        case "assign":
            try e.only("action id group")
            let gid=e["group"] is NSNull ? nil:try e.int("group")
            if group(for:id)?.id==gid{return}
            var gs=groups ?? []
            for j in gs.indices {gs[j].members.removeAll{$0==id}}
            if let gid {
                guard let j=gs.firstIndex(where:{$0.id==gid}) else{throw LiveFault("未找到组")}
                gs[j].members.append(id)
            }
            gs.removeAll{$0.members.isEmpty};groups=gs.isEmpty ? nil:gs
        case "remove":
            try e.only("action id");tiles.remove(at:i);detachPlots([id]);pruneGroups(removing:[id])
            for j in tiles.indices {
                tiles[j].wires=tiles[j].wires.map{$0==id ? nil:$0}
                tiles[j].remapReserved{$0==id ? nil:$0}
            }
            return
        default:throw LiveFault("未知编辑动作 "+action)
        }
        tiles[i]=tile
    }
}
