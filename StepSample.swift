import AppKit

// One data row per output column, followed by the shared eligibility mask.
// Only committed optimizer steps advance the cursor. No random state or timer.
struct StepSample: Codable, Equatable {
    var every: Int
    let fixed: [Float]
}

extension Tile {
    var canSample: Bool {
        (op == .input || op == .target) && inputRole == nil && rows == 1 && (1...8).contains(cols)
    }
    mutating func bindSample(_ inputs:[Int?],mask:Int?,every:Int) {
        sampler=StepSample(every:every,fixed:sampler?.fixed ?? data)
        wires=inputs+[mask]
        portLabels=nil
    }
    mutating func clearSample(){
        guard let rule=sampler else{return}
        data=rule.fixed;sampler=nil;wires=[];portLabels=nil
    }
}

extension Sheet {
    func checkSample(_ t:Tile)throws {
        guard let rule=t.sampler else{return}
        guard t.canSample,t.wires.count==t.cols+1,rule.fixed.count==t.cols,
              rule.fixed.allSatisfy(\.isFinite),(0...999999).contains(rule.every) else{throw Issue(t.name+" 取样设置无效")}
        var width:Int?
        for (j,wire) in t.wires.enumerated(){
            guard let wire else{continue}
            guard let row=at(wire),row.sampler==nil,row.inputRole==nil,row.rows==1,
                  row.op == .input || row.op == .target,row.data.count==row.cols,
                  width==nil || width==row.cols else{throw Issue(t.name+" 请连接等长的单行输入或目标表")}
            width=row.cols
            if j==t.cols && (!row.data.contains(1) || !row.data.allSatisfy({$0==0 || $0==1})){
                throw Issue(t.name+" 掩码仅支持 0 和 1，至少保留一列")
            }
        }
    }
    func samplePosition(_ t:Tile,at step:Int?=nil)->(index:Int,count:Int,column:Int)? {
        guard let rule=t.sampler,rule.every>0,let id=t.wires.last ?? nil,let mask=at(id),
              !t.wires.contains(nil) else{return nil}
        let columns=mask.data.indices.filter{mask.data[$0]==1}
        guard !columns.isEmpty else{return nil}
        let current=batch.map{ b in
            if b.size==1 {return b.cursor}
            let order=batchOrdinals
            return order.indices.contains(b.index) ? order[b.index]:b.cursor
        }
        let i=(max(0,current ?? step ?? self.step)/rule.every)%columns.count
        return (i,columns.count,columns[i])
    }
    mutating func resolveSamples(at step:Int,order supplied:[Int]?=nil)throws {
        if let b=batch,b.size != 1 || b.mask != nil {
            let order=try supplied ?? checkedOrdinals()
            guard order.indices.contains(b.index) else{throw Issue("批次取样位置无效")}
            for t in tiles where t.sampler != nil {try checkSample(t)}
            let values=try sampleValues([order[b.index]])
            for i in tiles.indices where tiles[i].sampler != nil {
                if let row=values[tiles[i].id] { tiles[i].data=row }
            }
            return
        }
        for i in tiles.indices where tiles[i].sampler != nil {
            let t=tiles[i]
            try checkSample(t)
            if let p=samplePosition(t,at:step) {
                tiles[i].data=try t.wires.dropLast().map { wire in
                    guard let id=wire,let row=at(id),row.data.indices.contains(p.column) else{throw Issue("取样列越界")}
                    return row.data[p.column]
                }
            } else {tiles[i].data=t.sampler!.fixed}
        }
    }
    func sampleValues(_ order:[Int])throws->[Int:[Float]] {
        guard let first=tiles.first(where:{$0.sampler != nil}),let id=first.wires.last ?? nil,let mask=at(id) else{throw Issue("缺少取样掩码")}
        let columns=mask.data.indices.filter{mask.data[$0]==1}
        guard order.allSatisfy({columns.indices.contains($0)}) else{throw Issue("取样列越界")}
        var rows=[Int:[Float]]()
        for t in tiles where t.sampler != nil {
            var values=[Float]()
            let sources=try t.wires.dropLast().map{wire -> [Float] in
                guard let id=wire,let row=at(id),row.data.count==mask.data.count else{throw Issue("批次取样来源不完整")}
                return row.data
            }
            for i in order {for row in sources {values.append(row[columns[i]])}}
            rows[t.id]=values
        }
        return rows
    }
    // Metal's lookup kernels consume integer indices. Validate the whole playlist
    // before scheduling the first update, not just whichever item is visible now.
    func validIndices(_ t:Tile,limit:Int)->Bool {
        func valid(_ x:Float)->Bool{x>=0 && x<Float(limit) && x.rounded()==x}
        guard t.data.allSatisfy(valid) else{return false}
        guard let rule=t.sampler,rule.every>0,let id=t.wires.last ?? nil,let mask=at(id) else{return true}
        return t.wires.dropLast().allSatisfy{wire in
            guard let id=wire,let row=at(id) else{return false}
            return mask.data.indices.allSatisfy{mask.data[$0]==0 || valid(row.data[$0])}
        }
    }
    mutating func setSampleInterval(_ id:Int,every:Int) {
        guard let tile=at(id),tile.sampler != nil else{return}
        let mask=tile.wires.last ?? nil
        for i in tiles.indices where tiles[i].sampler != nil {
            if tiles[i].id==id || (mask != nil && tiles[i].wires.last==tile.wires.last) {
                tiles[i].sampler?.every=every
            }
        }
    }
}

extension Canvas {
    func samplingMenu(_ t:Tile)->NSMenuItem {
        let item=NSMenuItem(title:"按步取样",action:nil,keyEquivalent:"")
        item.useSymbol("repeat")
        let menu=NSMenu()
        item.submenu=menu
        if let rule=t.sampler {
            for (n,label) in [(1,"每步"),(5,"每 5 步"),(10,"每 10 步"),(20,"每 20 步"),(0,"固定值")] {
                menu.act(label){[weak self] in
                    guard let s=self?.s else{return}
                    var next=s.sheet
                    next.setSampleInterval(t.id,every:n)
                    do{try s.apply(next,changingInterval:true);s.autosave()}catch{s.tell(error.localizedDescription)}
                }
                menu.items.last?.state=rule.every==n ? .on:.off
            }
            menu.addItem(.separator())
            menu.act("解除取样"){[weak self] in self?.s.modify{$0.edit(t.id){$0.clearSample()}}}
        }else{
            menu.act("连接样本行与掩码"){[weak self] in
                self?.s.modify{$0.edit(t.id){$0.bindSample(Array(repeating:nil,count:t.cols),mask:nil,every:1)}}
            }
        }
        return item
    }
}
