import AppKit

extension Studio {
    func verifyLossTracking()throws{
        template(0)
        let s=sheet,f=frame
        guard let sample=s.lossState?.sample,let point=s.lossState?.points.last,
              let val=point.validation,point.train==f.loss,point.step==0,point.train != val else{throw Issue("初始实测")}
        let v=try s.validationSheet(sample)
        let a=v.at(1)!.data,w=v.at(2)!.data,t=v.at(5)!.data
        var expected=0.0
        for r in 0..<5 {
            for c in 0..<2 {
                var z=0.0
                for k in 0..<3{z+=Double(w[3*r+k])*Double(a[2*k+c])}
                let diff=tanh(z)-Double(t[2*r+c])
                expected += diff*diff/10
            }
        }
        guard abs(Double(val)-expected)<0.000001 else{throw Issue("独立复算验证 MSE \(val) 与 \(expected) 有差异")}
        let dry=try engine.run(v,v.plan(),lossOnly:true)
        guard dry.0==v,dry.1.grads.isEmpty,dry.1.values.count==1,dry.1.loss==val else{throw Issue("验证更新了模型")}
        let untracked=try engine.run(s,plan,previous:f)
        try setLoss(goal:0.1,sample:sample)
        let result=try engine.trainingStep(sheet,plan,previous:f)
        guard result.0.tiles==untracked.0.tiles,result.1.values==untracked.1.values,result.1.grads==untracked.1.grads,
              result.0.lossState?.points.count==2,result.0.lossState?.goal==0.1 else{throw Issue("观察影响了训练")}
        let saved=try MSMArchive.decode(MSMArchive.encode(result.0))
        try apply(saved,compare:false)
        guard sheet==saved,frame.loss==result.1.loss else{throw Issue("目标及曲线重开不一致")}
        let stable=sheet
        let form=LossSettings(self)
        form.rate.stringValue="0.0125";form.goal.stringValue="0.025";form.limited.state = .on
        form.rounds.stringValue="3";form.steps.stringValue="0";form.updateSchedule()
        guard (try? form.applyValues())==nil,sheet==stable else{throw Issue("无效步数写入")}
        form.steps.stringValue="50";form.updateSchedule()
        guard form.total.stringValue=="共 150 步" else{throw Issue("轮次合计")}
        try form.applyValues()
        guard sheet.rate==0.0125,sheet.lossState?.goal==0.025,sheet.schedule?.total==150,
              sheet.lossState?.points==stable.lossState?.points, sheet.tiles==stable.tiles else{throw Issue("训练设置误改结果")}
        var mid=sheet;mid.schedule?.completed=77
        let resumed=try MSMArchive.decode(MSMArchive.encode(mid))
        guard resumed==mid,resumed.schedule?.round==2 else{throw Issue("轮次恢复")}
        var bad=mid;bad.schedule?.rounds=Int.max
        guard (try? bad.check())==nil else{throw Issue("非法轮次")}
        undo();guard sheet==stable else{throw Issue("撤销训练设置")}
        print("Training settings PASS rate, goal, validation, 3 x 50, no-op invalid, schedule restore and undo")
        let invalid=ValidationSample(tables:[1:s.at(1)!.data,5:s.at(5)!.data])
        guard (try? setLoss(goal:0,sample:invalid))==nil,(try? setLoss(goal:-1,sample:sample))==nil,sheet==stable else{throw Issue("无效验证输入")}
        try setLoss(goal:0,sample:nil)
        guard sheet.lossState?.points==stable.lossState?.points,sheet.lossState?.current?.validation==nil else{throw Issue("旧验证混入")}
        undo()
        guard sheet==stable else{throw Issue("撤销 Loss 设置")}
        modify{$0.edit(1){$0.data[0]+=0.03}}
        guard sheet.lossState?.points==stable.lossState?.points else{throw Issue("换题丢失历史")}
        undo();guard sheet==stable else{throw Issue("撤销曲线失败")}
        var long=LossState()
        for i in 0...8200{long.record(.init(step:i,train:Float(i),validation:nil))}
        try long.check(step:8200)
        guard long.points.count==8201,long.points.first?.step==0,long.points.last?.step==8200 else{throw Issue("长序列存档")}
        try apply(Sheet.language("这是测试。",width:4),compare:false)
        guard sheet.lossState?.points.last?.validation==nil else{throw Issue("无样本时显示了验证值")}
        let settings=LossSettings(self)
        settings.enable.state = .on;settings.toggle();settings.inputs[0]!.string="这是试。"
        try setLoss(goal:1,sample:settings.sample())
        guard sheet.lossState?.points.last?.validation != nil else{throw Issue("自定义验证文本")}
        let url=URL(fileURLWithPath:"Examples/DeepSeek-V3-双层训练.msm")
        try apply(load(url),compare:false)
        guard let check=sheet.lossState?.sample,let ids=check.tokens,let validation=sheet.lossState?.points.last?.validation else{throw Issue("双层验证样本")}
        let test=try sheet.validationSheet(check)
        let full=try engine.run(test,test.plan()).1
        let prob=full.values[101]!
        var ce=0.0
        for (i,id) in ids.dropFirst().enumerated(){ce -= log(Double(prob[id*5+i]))/5}
        guard abs(Double(validation)-ce)<0.000005,test.at(1)?.data != sheet.at(1)?.data,test.at(102)?.overrides != sheet.at(102)?.overrides else{throw Issue("双层独立验证交叉熵")}
        print("Loss PASS: CPU MSE \(expected), Metal \(val), dual held-out CE \(ce), Metal \(validation), no validation gradients, same SGD, settings/undo, archive, history")
    }
}
