import Foundation

private extension Dictionary where Key==String,Value==Any {
    func validationValues(_ key:String)throws->[Float]? {
        guard let raw=self[key],!(raw is NSNull) else{return nil}
        guard let list=raw as? [Any],!list.isEmpty else{throw LiveFault(key+" 需要非空数值数组")}
        return try ["values":raw].floats(list.count)
    }
}

private extension ArithmeticReadout {
    var fields:ObjectMap {
        var result:ObjectMap=["operators":operators,"answer":answer,"quotient":quotient,
                              "remainder":remainder,"mode":mode.rawValue]
        if let invalid {result["invalid"]=invalid}
        return result
    }
    static func parse(_ value:Any?)throws->Self? {
        guard let value,!(value is NSNull) else{return nil}
        guard let custom=value as? ObjectMap else{throw LiveFault("arithmetic 需要算式配置对象")}
        try custom.only("operators answer quotient remainder invalid mode")
        let parameters=custom.merging(Self().fields){given,_ in given}
        let data=try JSONSerialization.data(withJSONObject:parameters)
        guard let settings=try? JSONDecoder().decode(Self.self,from:data) else{
            throw LiveFault("请检查运算编号、输出项和算式读数模式 values 或 classes")
        }
        return settings
    }
}

extension ValidationSpec {
    static func fromObject(_ config:ObjectMap)throws->Self {
        try config.only("input output target source labels view metric sampleValues sampleTargets arithmetic")
        let input=try config.int("input"),output=try config.int("output")
        let values=try config.validationValues("sampleValues")
        let targets=try config.validationValues("sampleTargets")
        let arithmetic=try ArithmeticReadout.parse(config["arithmetic"])
        var target:Int?
        if let value=config["target"],!(value is NSNull) {target=try config.int("target")}
        func field(_ key:String,_ defaultName:String)throws->String{
            try config[key]==nil ? defaultName:config.text(key)
        }
        guard let source=Source(rawValue:try field("source",values==nil ? "training":"validation")),
              let labels=Labels(rawValue:try field("labels","rows")),
              let view=View(rawValue:try field("view","bars")),
              let metric=Metric(rawValue:try field("metric","none"))
        else{throw LiveFault("验证来源、标签、图表或指标无效")}
        return Self(input:input,output:output,target:target,view:view,metric:metric,labels:labels,
                    source:source,sampleValues:values,sampleTargets:targets,arithmetic:arithmetic)
    }
    var object:ObjectMap {
        var o:ObjectMap=["input":input,"output":output,"source":source.rawValue,"labels":labels.rawValue,"view":view.rawValue,"metric":metric.rawValue]
        if let target{o["target"]=target}
        if let sampleValues{o["sampleValues"]=sampleValues}
        if let sampleTargets{o["sampleTargets"]=sampleTargets}
        if let arithmetic{o["arithmetic"]=arithmetic.fields}
        return o
    }
}

extension ValidationMode {
    var sourceName:String {
        switch self {case .training:return "training";case .sample:return "validation";case .custom:return "custom"}
    }
}

extension ValidationReport {
    func columnReport(_ index:Int)throws->ObjectMap {
        guard (0..<shape.c).contains(index) else{throw LiveFault("列号超过输出列数")}
        let order=sortedRows(index)
        var o:ObjectMap=["step":step,"config":spec.object,"source":source.sourceName,"column":index+1,
            "rows":shape.r,"cols":shape.c,"labels":names,"values":(0..<shape.r).map{values[$0*shape.c+index]},
            "order":order.map{$0+1},"score":score as Any? ?? NSNull(),"loss":loss as Any? ?? NSNull()]
        o["fixedLoss"]=fixedLoss as Any? ?? NSNull()
        if let equation{o["equation"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(equation))}
        if let classes{o["targetID"]=classes[index]}
        if let target=targets,target.count==shape.count {o["targets"]=(0..<shape.r).map{target[$0*shape.c+index]}}
        return o
    }
}

// No views or mutable Studio state cross into the worker.
extension ValidationComponent {
    var automaticSpec:ValidationSpec? {
        guard let g=sheet.textGraph else{return nil}
        return ValidationSpec(input:g.input.id,output:g.probabilities.id,target:g.labels.id,
            view:.probability,metric:.accuracy,labels:.words,
            source:sheet.lossState?.sample?.tokens==nil ? .training:.validation)
    }
    func evaluateRequest(_ request:ObjectMap)throws->(response:ObjectMap,apply:ValidationBinding?) {
        let op=try request.text("value")
        let base="command project revision step value "
        try request.only(base+(op=="read" ? "options":"config"))
        switch op {
        case "preview","set":
            guard let config=request["config"] as? ObjectMap else{throw LiveFault("需要验证配置对象")}
            let b=try ValidationSpec.fromObject(config).bind(sheet,plan)
            let r=try evaluate(b,mode:b.spec.mode)
            let report=try r.columnReport(r.shape.c-1)
            return (["report":report,"applied":op=="set"],op=="set" ? b:nil)
        case "read":
            guard let q=(request["options"] ?? ObjectMap()) as? ObjectMap else{throw LiveFault("需要读取选项对象")}
            try q.only("column source values targets")
            let binding:ValidationBinding
            if let b=sheet.validationBinding {binding=b}
            else if let spec=automaticSpec {binding=try spec.bind(sheet,plan)}
            else{
                guard q.isEmpty else{throw LiveFault("请先绑定输出表")}
                let fixed=sheet.lossState?.current?.validation as Any? ?? NSNull()
                return (["report":["step":sheet.step,"loss":frame.loss as Any? ?? NSNull(),
                                   "validation":fixed,"fixedLoss":fixed] as ObjectMap],nil)
            }
            let kind=try q["source"]==nil ? (q["values"]==nil ? binding.spec.source.rawValue:"custom"):q.text("source")
            guard let mode=[ValidationMode.training,.sample,.custom].first(where:{$0.sourceName==kind}) else{throw LiveFault("未知验证来源")}
            if mode != .custom && (q["values"] != nil || q["targets"] != nil) {
                throw LiveFault("仅自定义试算接受非空数值数组")
            }
            let r=try evaluate(binding,mode:mode,values:q.validationValues("values"),targets:q.validationValues("targets"))
            let col=try q["column"]==nil ? r.shape.c:q.int("column",1...r.shape.c)
            return (["report":try r.columnReport(col-1)],nil)
        default:throw LiveFault("未知验证操作")}
    }
}

extension Studio {
    func validationCommand(_ request:ObjectMap)throws->ObjectMap {
        let op=try request.text("value")
        if ["preview","set","read"].contains(op) {
            // Internal callers can still use liveCommand directly.
            let result=try validationComponent.evaluateRequest(request)
            if let binding=result.apply {configureValidation(binding)}
            return result.response
        }
        try request.only("command project revision step value")
        switch op {
        case "show":break
        case "open","close":
            if (root.validation != nil) != (op=="open"){root.toggleProjectValidation()}
        case "reset":configureValidation(nil)
        default:throw LiveFault("未知验证操作")
        }
        let sampled=sheet.lossState?.sample != nil || sheet.validationBinding?.spec.sampleValues != nil
        var o:ObjectMap=["open":root.validation != nil,"hasSample":sampled]
        if let binding=sheet.validationBinding {
            o["binding"]="manual";o["config"]=binding.spec.object
            o["stale"]=(try? binding.check(sheet,plan))==nil
        }else{
            o["binding"]="auto";o["stale"]=false
            if let spec=validationComponent.automaticSpec {o["config"]=spec.object}
        }
        return o
    }
}
