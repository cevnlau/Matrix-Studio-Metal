import AppKit

extension Studio {
    func verifyInputs()throws {
        guard testing else{throw Issue("需要隔离画布")}
        let base=try load(URL(fileURLWithPath:"Examples/DeepSeek-V3-双层训练.msm"))
        for original in [base,Sheet.demo(2)] {
            let before=try original.plan(),f=try engine.run(original,before).1
            let graph=original.textGraph!,x=graph.lookup,w=x.wires[0]!,input=graph.input
            var next=original
            try next.applyLiveEdit(["action":"inputSources","id":x.id])
            let plan=try next.plan(),after=try engine.run(next,plan).1
            guard let raw=next.tiles.first(where:{$0.inputRole == .text}),
                  let dict=next.tiles.first(where:{$0.inputRole == .vocabulary}),
                  next.at(input.id)?.wires==[raw.id,dict.id],next.at(w)?.wires==[dict.id],
                  plan.pending.isEmpty,plan.ready,after.loss==f.loss,after.grads==f.grads,
                  f.values.allSatisfy({after.values[$0.key]==$0.value}),
                  next.at(w)?.data==original.at(w)?.data else{throw Issue("输入来源改变了模型数值")}
            let step=try engine.trainingStep(original,before,previous:f)
            let boundStep=try engine.trainingStep(next,plan,previous:after)
            guard step.0.at(w)?.data==boundStep.0.at(w)?.data,step.1.loss==boundStep.1.loss else{throw Issue("更新不一致")}
            if let sample=original.presetValidation() {
                let checked=try engine.validationLoss(next,sample)
                guard try engine.validationLoss(original,sample)==checked else{throw Issue("验证输入不一致")}
            }
            let restored=try MSMArchive.decode(MSMArchive.encode(next))
            guard restored==next else{throw Issue("来源存档恢复不一致")}
            if graph.task != .dual {continue}
            try apply(restored,keep:false,compare:false)
            let measured=sheet
            let p=sources(Cell(input.id,2))
            guard p.contains(Cell(dict.id,117)),p.contains(Cell(raw.id,2)),
                  sources(Cell(w,258*4+3))==[Cell(dict.id,258)] else{throw Issue("词条定位")}
            select(Cell(dict.id,258))
            guard children.contains(Cell(input.id,0)),children.contains(Cell(w,258*4+2)) else{throw Issue("词库去向")}
            var disconnected=restored
            disconnected.edit(w){$0.wires[0]=nil}
            let missing=try disconnected.plan()
            guard !missing.ready,missing.shapes[w]==nil,missing.shapes[x.id]==nil else {throw Issue("缺少词库应暂停查表")}
            disconnected.edit(w){$0.wires[0]=dict.id}
            guard try disconnected.plan().ready else{throw Issue("词库重连")}
            var edited=restored
            try edited.applyLiveEdit(["action":"text","id":raw.id,"value":"杯子比箱子更小"])
            let ids=["杯子","比","箱子","更","小"].map{base.words.firstIndex(of:$0)!}
            let changed=try engine.run(edited,edited.plan()).1
            guard edited.at(input.id)!.data==ids.map(Float.init),
                  TokenSource(edited).targets==Array(ids.dropFirst())+[103],
                  changed.values[x.id] != f.values[x.id],changed.values[w]==f.values[w] else{throw Issue("分词重算")}
            for (col,id) in ids.enumerated(){ for dim in 0..<4 {
                guard changed.values[x.id]![dim*ids.count+col]==f.values[w]![id*4+dim] else{throw Issue("词嵌入取行")}
            }}
            var invalid=edited
            invalid.edit(input.id){$0.data[0]=200}
            guard (try? invalid.plan())==nil else{throw Issue("词号与原文不符未拒绝")}
            invalid=edited
            invalid.edit(w){$0.wires=[raw.id]}
            guard (try? invalid.plan())==nil else{throw Issue("错接原文未拒绝")}
            try apply(edited);undo()
            guard sheet==measured,frame.values==after.values else{throw Issue("撤销原文")}
        }
        template(0);chooseMode(.recovery)
        guard root.legendValues.map(\.1)==[Chrome.recoveredCell,Chrome.multiCell,color(0x272729)],badges[3]?.tint==0 && recoveryMap.tables.isEmpty else{throw Issue("反推图例")}
        chooseMode(.gradient)
        guard root.legendValues.first?.1 != Chrome.recoveredCell,badges.isEmpty else{throw Issue("反推与梯度配色")}
        chooseMode(.change)
        print("Inputs PASS dual & character, rows & columns, vocab links, text, segmentation, labels, detach, invalid edges, undo, serialize, identical values/gradients/validation/update, mode colors")
    }
}

extension Sheet {
    static func customTokenCheck()throws->Sheet {
        let lexicon=["杯子","很","大","不","小","箱子","猫","狗","不一定"]+(9..<100).map{"词\($0)"}
        let ids:[Float]=[0,1,2]
        var doc=Sheet(title:"中文词向量",tiles:[
            Tile(1,.input,"前文词号",0,0,[],1,3,ids),
            Tile(2,.weight,"输入词嵌入 E",0,180,[],100,4),
            Tile(3,.lookupRows,"词向量 X",610,24,[2,1])],words:lexicon)
        try doc.exposeSources(lookup:3)
        return doc
    }
}

extension Studio {
    func verifyCustomTokens()throws{
        var doc=try Sheet.customTokenCheck()
        let weights=doc.at(2)!.data
        let src=TokenSource(doc)
        guard try src.parse("杯子很大")==[0,1,2],try src.parse("箱子不一定小")==[5,8,4],
              (try? src.parse("杯"))==nil,(try? src.parse("杯子？"))==nil else{throw Issue("自定义词表切分错误")}
        try doc.setInputText("箱子很小杯子很大",source:4)
        try apply(doc,keep:false,compare:false)
        guard sheet.at(1)?.data==[5,1,4,0,1,2],sheet.at(2)?.data==weights,
              frame.values[3]?[3]==weights[0],Set(discreteParents(sheet.at(1)!,3))==[Cell(4,4),Cell(4,5),Cell(5,0)],
              try MSMArchive.decode(MSMArchive.encode(doc))==doc else{throw Issue("自定义词表查表或来源不一致")}
        var sample=doc
        sample.words=["杯","子","杯子","子猫","狗"]
        let alternate=TokenSource(sample)
        guard try alternate.parse("杯子")==[2],try alternate.parse("杯子猫狗")==[0,3,4],
              try alternate.matches("杯子",ids:[0,1]),try !alternate.matches("杯子",ids:[1,0])
              else{throw Issue("长词优先、歧义回退或旧词号保留失败")}
        print("Custom tokens PASS: 100 words, row lookup, multi-character tokens, longest valid split, unknown rejection, archive compatibility, original scalar positions")
    }
}
