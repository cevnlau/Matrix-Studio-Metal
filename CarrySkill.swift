import Foundation

// Native tables from the learned-state addition experiment, step 1280.
// One instance owns exactly two trainable tables. Each digit references
// the same IDs. No training samples, loss history or labels are bundled.
enum CarrySkill {
    static func make() throws -> ConnectionSkill {try build(unrolled:false)}
    static func example() throws -> ConnectionSkill {try build(unrolled:true)}

    private static func build(unrolled:Bool)throws->ConnectionSkill {
        let cases=["甲","乙"],places=["个位","十位","百位","千位"]
        var tiles=[Tile]()
        func source(_ id:Int,_ name:String,_ x:Double,_ y:Double,_ data:[Float],_ rows:[String],_ cols:[String],op:Op = .input){
            var t=Tile(id,op,name,x,y,[],rows.count,cols.count,data)
            t.rowNames=rows;t.columnNames=cols
            if op == .weight {t.tintID="yellow"}
            tiles.append(t)
        }
        func formula(_ id:Int,_ name:String,_ x:Double,_ y:Double,_ inputs:[Int],_ expression:String,_ rows:[String],columns:[String]?=nil){
            let cols=columns ?? cases
            var t=Tile(id,.formula,name,x,y,inputs.map{Optional($0)},rows.count,cols.count)
            t.expression=expression
            t.bindings=Array(["A","B","C","D","E"].prefix(inputs.count))
            t.rowNames=rows;t.columnNames=cols
            tiles.append(t)
        }
        // Decimal literals round-trip the archived Float32 values exactly.
        source(21,"旧状态",960,0,[0,0],["初态"],cases)
        source(23,"状态更新 · 共享权重",1480,0,[0.40867993,-0.20569962,0.99110144],
               ["旧状态","偏移","锐度"],["参数"],op:.weight)
        source(24,"数字读出 · 共享权重",1480,505,[0.50371104,0.111939006,-0.5611509,0.4443514],
               ["输入","旧状态","新特征","偏移"],["参数"],op:.weight)
        formula(25,"共享激活增益",1480,260,[23],"exp(3*A[3,1])",["增益"],columns:["倍率"])
        let left:[[Float]]=[[7,8],[9,9],[4,4]],right:[[Float]]=[[2,2],[0,0],[2,2]]
        for k in 0..<(unrolled ? 4:1) {
            let first=1+2*k,base=30+10*k,prior=k==0 ? 21:base-7
            let name=unrolled ? places[k]+" · ":""
            let y=Double(k)*960
            if k<3 {
                source(first,name+"左数字",0,y,left[k],["左"],cases)
                source(first+1,name+"右数字",480,y,right[k],["右"],cases)
                formula(base,name+"数字缩放",240,y+245,[first,first+1],"(A[1,j]+B[1,j])/4.5-2",["输入"])
            }else{
                // Same scaled blank input as the trained readout position.
                source(60,"千位 · 高位补空",240,y+245,[-2,-2],["空位"],cases)
            }
            formula(base+1,name+"混合旧状态",650,y+480,[base,prior,23],"A[1,j]+0.5*(B[1,j]*C[1,1]+C[2,1])",["混合"])
            formula(base+2,name+"非线性特征",650,y+720,[base+1,25],"tanh(A[1,j]*B[1,1])",["特征"])
            formula(base+3,name+"新状态",960,y+960,[base+2],"(A[1,j]+1)/2",["状态"])
            formula(base+4,name+"本位读数",1440,y+960,[base,prior,base+2,24],
                    "9*(D[1,1]*A[1,j]+D[2,1]*B[1,j]+D[3,1]*C[1,j]+D[4,1])",["读数"])
        }
        if unrolled {
            source(22,"按位排成四行",240,3840,[1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1],places,places)
            formula(70,"四位预测 · 原始读数",960,4140,[22,34,44,54,64],
                    "A[i,1]*B[1,j]+A[i,2]*C[1,j]+A[i,3]*D[1,j]+A[i,4]*E[1,j]",places)
        }
        let title=unrolled ? "自学进位 · 四位联算":"自学进位"
        let plan=try Sheet(title:title,tiles:tiles).plan()
        let sources=unrolled ? [1,2,3,4,5,6,21]:[1,2,21]
        let sinks=unrolled ? [33,43,53,70]:[33,34]
        func port(_ table:Int,_ key:String,_ input:Bool)throws->SkillPort {
            guard let t=tiles.first(where:{$0.id==table}),let shape=plan.shapes[table] else{throw Issue("自学进位缺少端口表")}
            var pins=[SkillPin]()
            if input {
                for tile in tiles {
                    for (i,id) in tile.wires.enumerated() where id==table {pins.append(SkillPin(table:tile.id,slot:i))}
                }
            }
            return SkillPort(id:key,name:t.name,table:table,pins:pins,rows:shape.r,cols:shape.c,embedded:input)
        }
        return ConnectionSkill(id:unrolled ? "carry-example":"carry",name:title,
            summary:unrolled ? "四个数位共用同一组权重。甲、乙两列分别演算 497 + 202 和 498 + 202。":"追踪数字和旧状态如何产生本位读数与新状态。甲、乙两列分别演算 7 + 2 和 8 + 2。",
            evidence:"训练 1280 步，只监督答案各位，没有进位标签。固定高位 49 + 20，交换个位传出的状态，高位读数随之交换。这个结果仅说明这条路径在两道题中的作用。",
            tiles:tiles,words:[],inputs:try sources.enumerated().map{try port($0.element,"in\($0.offset+1)",true)},
            outputs:try sinks.enumerated().map{try port($0.element,"out\($0.offset+1)",false)},tintID:"cyan")
    }

    // Work on an isolated graph, including the second forward pass. Replace
    // the signal on both outgoing edges without training or editing the project.
    static func run(_ engine:MetalEngine)throws->(text:String,details:ObjectMap){
        let skill=try example()
        var sheet=Sheet(title:skill.name,tiles:skill.tiles)
        let observed=try engine.run(sheet,sheet.plan()).1
        guard let low=observed.values[33],low.count==2 else{throw Issue("未取得个位状态")}
        let swapped=[low[1],low[0]]
        sheet.tiles.append(Tile(35,.input,"交换后的状态",0,0,[],1,2,swapped))
        for id in [41,44] {sheet.edit(id){$0.wires[1]=35}}
        let changed=try engine.run(sheet,sheet.plan()).1
        guard let readings=observed.values[70],let altered=changed.values[70],readings.count==8,altered.count==8,
              observed.values[34]==changed.values[34],observed.values[33]==changed.values[33] else{throw Issue("未取得完整读数，或干预约束不成立")}
        // Decode the four continuous predictions, units first, by nearest
        // decimal digit. The continuous state is never rounded or thresholded.
        func decode(_ result:[Float],column:Int,first:Int)->Int {
            stride(from:3,through:first,by:-1).reduce(0){n,row in
                n*10+Int(min(9,max(0,result[row*2+column].rounded())))
            }
        }
        let answers=[0,1].map{decode(readings,column:$0,first:0)}
        let high=[0,1].map{decode(readings,column:$0,first:1)}
        let after=[0,1].map{decode(altered,column:$0,first:1)}
        let text="""
        497 + 202 → \(answers[0])　个位状态 \(String(format:"%.4f",low[0]))
        498 + 202 → \(answers[1])　个位状态 \(String(format:"%.4f",low[1]))
        固定高位 49 + 20，只交换个位状态
        高位读数　\(high[0]) → \(after[0])　·　\(high[1]) → \(after[1])
        """
        let details:ObjectMap=["skill":"carry-example","examples":[[497,202],[498,202]],"trainingStep":1280,
            "state":low,"swappedState":swapped,"answers":answers,"highBefore":high,"highAfter":after,
            "readings":readings,"swappedReadings":altered,"shape":[4,2],"order":["个位","十位","百位","千位"]]
        return (text,details)
    }
}

