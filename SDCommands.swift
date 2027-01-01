import AppKit

extension Studio {
    func diffusionCommand(_ q:ObjectMap)throws->ObjectMap {
        let op=try q.text("value")
        let enabled=PluginRegistry.shared.diffusionEnabled
        guard enabled || op=="status" else{throw LiveFault("请先启用内置潜空间扩散插件","plugin_disabled")}
        let session=diffusionSession()
        func fields(_ extra:String="")throws {try q.only("command value revision project step "+extra)}
        func path()throws->URL {
            let path=try q.text("path",limit:4096)
            guard path.hasPrefix("/") else{throw LiveFault("请指定本地绝对路径")}
            return URL(fileURLWithPath:path).standardizedFileURL
        }
        if session.busy && !["status","hide","open","stop","show"].contains(op) {
            throw LiveFault("请先停止当前图像任务","busy")
        }
        switch op {
        case "status":try fields()
        case "open":try fields();session.show(focus:false);if !session.visible {throw LiveFault(session.status)}
        case "hide":try fields();session.hide()
        case "stop":try fields();session.cancel()
        case "load":try fields("path");session.load(try path())
        case "input":try fields("path");session.setInput(try path())
        case "clear-input":try fields();session.setInput(nil)
        case "noise","run":
            let demo=op=="noise"
            try fields(demo ? "steps seed":"steps seed prompt negative guidance strength")
            let seed=try q["seed"]==nil ? session.seed:q.int("seed",0...2147483647)
            let count=try q["steps"]==nil ? session.steps:q.int("steps",1...50)
            if demo {
                guard session.inputImage != nil else{throw LiveFault("请先载入原图")}
            } else {
                guard session.ready else{throw LiveFault("请先载入 SD 1.5 模型")}
                let prompt=try q.text("prompt",limit:4096)
                let negative=try q["negative"]==nil || q["negative"] as? String=="" ? "":q.text("negative",limit:4096)
                let guidance=try q["guidance"]==nil ? session.guidance:q.number("guidance")
                let strength=try q["strength"]==nil ? session.strength:q.number("strength")
                guard (0...20).contains(guidance),(0.01...1).contains(strength) else{throw LiveFault("请核对引导强度和重绘强度")}
                session.prompt=prompt;session.negative=negative;session.guidance=guidance;session.strength=strength
            }
            session.seed=seed;session.steps=count
            session.preview?.syncFields()
            if demo {session.demo()}else{session.run()}
        case "show":
            try fields("index kind")
            let index=try q.int("index",0...50),kind=try q["kind"]==nil ? nil:q.text("kind")
            guard session.hasFrame(index,kind) else{throw LiveFault("没有对应的历史帧")}
            session.select(index,kind)
        case "save":
            try fields("path")
            try session.export(path(),replace:false)
        default:throw LiveFault("未知图像预览操作")
        }
        if ["load","run","noise","input"].contains(op),session.failed {throw LiveFault(session.status)}
        var result=session.summary
        result["enabled"]=enabled
        return ["diffusion":result]
    }
}
