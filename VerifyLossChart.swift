import AppKit

extension Studio {
    func verifyLossChart() throws {
        let box=Rect(x:6,y:5,width:100,height:40)
        let steps:LossSeries=[LossPoint(step:3,train:4,validation:nil),
                              LossPoint(step:5,train:3,validation:5),
                              LossPoint(step:11,train:2,validation:4)]
        guard LossScale([],plot:box,goal:0)==nil,
              LossScale(steps,plot:.zero,goal:nil)==nil,
              let scale=LossScale(steps,plot:box,goal:1,steps:3...11),
              scale.x(3)==6,scale.x(5)==31,scale.x(11)==106,
              scale.y(1)==45,scale.y(5)==5,scale.y(3)==25,
              scale.validation==[1,2],scale.train==[0,1,2],
              scale.step(at:6)==3,scale.step(at:31)==5,scale.step(at:106)==11,
              steps.gaps==[0..<3,4..<5,6..<11] else {throw Issue("Loss 图的实际步号或指针读数异常")}
        let single:LossSeries=[LossPoint(step:0,train:0,validation:nil)]
        let tiny:LossSeries=[LossPoint(step:4,train:1e-20,validation:nil),
                             LossPoint(step:5,train:1e-20,validation:nil)]
        guard let point=LossScale(single,plot:box,goal:nil),
              point.x(0)==box.midX,point.y(0)==box.maxY,point.hi==0.001,
              point.validation.isEmpty,
              let flat=LossScale(tiny,plot:box,goal:nil),flat.hi>flat.lo,flat.lo>0,
              flat.y(1e-20).isFinite,flat.validation.isEmpty else {
            throw Issue("单点、微小量或无验证曲线异常")
        }
        var long=LossSeries()
        for i in 0...5000 {
            let train:Float=i==11 ? 99:i==12 ? 0:1
            let val:Float?=i==17 ? 104:i==18 ? 0.5:i<3000 ? 3:nil
            long.append(LossPoint(step:i,train:train,validation:val),boundary:i==3000 ? "验证样本变更":nil)
        }
        guard let sampled=LossScale(long,plot:box,goal:nil),
              sampled.train.first==0,sampled.train.last==5000,sampled.train.count<=800,
              sampled.train.contains(11),sampled.train.contains(12),
              sampled.validation.contains(17),sampled.validation.contains(18),
              sampled.lo==0,sampled.hi==104,sampled.x(5000)==box.maxX else {
            throw Issue("Loss 长曲线的双线峰谷或末步异常")
        }
        let view=LossChart(full:true)
        view.frame=Rect(x:0,y:0,width:640,height:250)
        var picked:LossPoint?
        view.onProbe={picked=$0}
        view.display(steps,goal:1)
        guard let map=view.scale else{throw Issue("Loss 图无刻度")}
        view.probe(at:Pt(x:map.x(5),y:100))
        guard picked==steps[1] else{throw Issue("Loss 悬停定位错误")}
        view.probe(at:Pt(x:map.x(8),y:100))
        guard picked==nil,view.hoverStep==8 else{throw Issue("缺口显示了相邻步的值")}
        view.probe(at:Pt(x:-1,y:100))
        guard picked==nil,view.hoverStep==nil else{throw Issue("Loss 离开后未复位")}
        view.display(long,goal:nil)
        view.showRecent()
        guard view.visibleSteps==4001...5000 else{throw Issue("最近步号范围错误")}
        view.showAll();view.zoom(by:2,anchor:0)
        guard view.visibleSteps==0...2500 else{throw Issue("Loss 锚点缩放错误")}
        view.pan(by:125)
        view.probe(step:133)
        guard picked==long[133],view.visibleSteps==125...2625 else{throw Issue("Loss 平移后原值异常")}
        view.pan(by:5000)
        guard view.visibleSteps==2500...5000 else{throw Issue("平移超出范围")}
        view.showAll()
        guard view.visibleSteps==0...5000 else{throw Issue("Loss 全程复位失败")}
        print("Loss chart: step ranges, extrema, gaps, raw hover, zoom and pan PASS")
    }
}
