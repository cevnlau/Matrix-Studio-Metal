import Foundation

// All work goes through normal table operations. Keeping the optional labels
// outside the feature graph lets the same block be used several times.
enum ConvSkill {
    static func make(training:Bool=false)throws->ConnectionSkill {
        let samples=["甲","乙"],places=["个位","十位","百位"]
        let features=["特征一","特征二"]
        let patchColumns=places.flatMap{place in samples.map{$0+" · "+place}}
        let digits=["左","右"]
        func channelRows(_ channels:[String])->[String] {
            channels.flatMap{c in places.map{c+" · "+$0}}
        }
        func taps(_ channels:[String])->[String] {
            channels.flatMap{c in [c+" · 低一位",c+" · 本位"]}
        }
        var tables=[Tile]()
        func add(_ id:Int,_ op:Op,_ title:String,_ y:Double,_ rows:[String],_ cols:[String],
                 _ wires:[Int]=[],center:Double=1780,data:[Float]=[],window:Int?=nil) {
            let width=max(313,Double(cols.count+1)*129+23)
            var t=Tile(id,op,title,center-width/2,y,wires.map(Optional.some),rows.count,cols.count,data)
            t.rowNames=rows;t.columnNames=cols
            if width>539 {t.viewW=width}
            if rows.count>6 {t.viewH=Double(rows.count*25+101)}
            if op == .weight {t.tintID="yellow"}
            if op == .scale {t.factor=0.1}
            if op == .concat {t.transform=TensorConfig(axis:.rows)}
            if let window {t.transform=TensorConfig(channels:window,width:2,causal:true)}
            tables.append(t)
        }

        add(1,.input,"左数字",0,places,samples,center:1510,data:[7,2,4,9,3,1])
        add(2,.input,"右数字",0,places,samples,center:2050,data:[5,6,1,2,2,3])
        add(3,.concat,"拼接左右数字",240,channelRows(digits),samples,[1,2])
        add(4,.scale,"数字缩放",550,channelRows(digits),samples,[3])
        add(5,.window,"第一层 · 因果窗口",865,taps(digits),patchColumns,[4],window:2)
        add(6,.weight,"第一层 · 共享卷积核",865,features,taps(digits),center:605,
            data:[0.2,0.4,0.1,-0.3, -0.25,0.3,0.45,0.1])
        add(7,.mat,"第一层 · 投影",1125,features,patchColumns,[6,5])
        add(8,.weight,"第一层 · 偏置",865,features,["偏置"],center:2810,data:[0.05,-0.03])
        add(9,.broadcast,"第一层 · 广播偏置",1125,features,patchColumns,[8],center:2810)
        add(10,.add,"第一层 · 加偏置",1340,features,patchColumns,[7,9])
        add(11,.tanh,"第一层 · 激活",1555,features,patchColumns,[10])
        add(12,.reshape,"逐位特征",1770,channelRows(features),samples,[11])

        let all=digits+features
        add(13,.concat,"拼接数字与特征",2080,channelRows(all),samples,[4,12])
        add(14,.window,"第二层 · 因果窗口",2540,taps(all),patchColumns,[13],window:4)
        add(15,.weight,"第二层 · 共享卷积核",2540,["读数"],taps(all),center:605,
            data:[0.12,-0.3,0.25,0.14,-0.06,0.22,0.31,-0.29])
        add(16,.mat,"第二层 · 投影",2900,["读数"],patchColumns,[15,14])
        add(17,.weight,"第二层 · 偏置",2540,["读数"],["偏置"],center:2810,data:[0.04])
        add(18,.broadcast,"第二层 · 广播偏置",2900,["读数"],patchColumns,[17],center:2810)
        add(19,.add,"第二层 · 加偏置",3090,["读数"],patchColumns,[16,18])
        add(20,.reshape,"逐位预测",3280,places,samples,[19])
        if training {
            add(21,.target,"答案各位",3280,places,samples,center:2490,data:[2,8,6,1,5,5])
            add(22,.mse,"均方误差",3515,["损失"],["平均"],[20,21],center:2135)
        }

        let title=training ? "一维因果卷积 · 训练":"一维因果卷积"
        let plan=try Sheet(title:title,tiles:tables).plan()
        func port(_ id:Int,_ key:String,input:Bool)throws->SkillPort {
            guard let t=tables.first(where:{$0.id==id}),let shape=plan.shapes[id] else{throw Issue("卷积端口缺少来源")}
            var pins=[SkillPin]()
            if input {
                for tile in tables {
                    for (i,source) in tile.wires.enumerated() where source==id {
                        pins.append(SkillPin(table:tile.id,slot:i))
                    }
                }
            }
            return SkillPort(id:key,name:t.name,table:id,pins:pins,rows:shape.r,cols:shape.c,embedded:input)
        }
        let inputs=training ? [1,2,21]:[1,2]
        let note=training ? "只用最终答案各位训练。请在没有其他损失的工程中插入。":"可重复插入，输出为未训练的连续值。"
        return ConnectionSkill(id:training ? "conv1d-train":"conv1d",name:title,
            summary:"甲、乙两列分别计算 347 + 215 和 192 + 326。每层卷积核沿行共享，只看本位和低一位。个位左侧补零。"+note,
            evidence:"第二层同时读取数字与第一层特征。运行干预时，仅改变甲的十位，检查甲的个位和乙的所有读数是否保持不变。",
            tiles:tables,words:[],
            inputs:try inputs.enumerated().map{try port($0.element,"in\($0.offset+1)",input:true)},
            outputs:try [20,12].enumerated().map{try port($0.element,"out\($0.offset+1)",input:false)},tintID:"blue")
    }

    static func run(_ engine:MetalEngine)throws->(text:String,details:ObjectMap) {
        let skill=try make()
        var graph=Sheet(title:skill.name,tiles:skill.tiles)
        func predict(_ s:Sheet)throws->[Float] {
            guard let output=try engine.run(s,s.plan(),lossOnly:true,readout:20).1.values[20],output.count==6
            else{throw Issue("卷积示例缺少预测读数")}
            return output
        }
        let before=try predict(graph)
        graph.edit(1){$0.data[2]=3}
        let after=try predict(graph)
        let past=before[0]==after[0],batch=[1,3,5].allSatisfy{before[$0]==after[$0]}
        let text="""
        甲 · 左十位　4 → 3
        甲 · 个位预测　\(num(before[0])) → \(num(after[0]))
        甲 · 十位预测　\(num(before[2])) → \(num(after[2]))
        甲的个位\(past ? "不变":"发生变化")　·　乙的全部预测\(batch ? "不变":"发生变化")
        """
        let details:ObjectMap=["skill":"conv1d","shape":[3,2],"before":before,"after":after,
            "intervention":["table":1,"row":2,"column":1,"from":4,"to":3],
            "unchangedPast":past,"unchangedBatch":batch]
        return (text,details)
    }
}

extension Studio {
    func runConvDemo()throws->(text:String,details:ObjectMap) {
        try checkSkillEditor()
        return try ConvSkill.run(engine)
    }
}
