import Foundation

/// Cursor counts committed examples. Step and the training schedule count SGD
/// updates. Never infer a cursor by multiplying step by the current batch size.
struct TrainingBatch:Codable,Equatable {
    var size:Int
    var cursor:Int
    var index:Int=0
    var mask:MaskBatchSpec?
    var last:Int=0
    var lastMean:Float?
}

extension Sheet {
    var batchSize:Int {batch?.size ?? 1}
    var sampleCursor:Int {batch?.cursor ?? step}
    var batchIndex:Int {batch?.index ?? 0}
    var multiMask:Bool {batch?.mask != nil}
    var maskBatchAvailable:Bool {MaskBatchSpec.detect(self) != nil}
    var sampleCycle:Int? {
        let rows=tiles.filter{$0.sampler != nil}
        guard let first=rows.first,let id=first.wires.last ?? nil,
              rows.allSatisfy({$0.sampler?.every==1 && $0.wires.last==first.wires.last && !$0.wires.contains(nil)}),
              let mask=at(id),mask.data.contains(1) else{return nil}
        return mask.data.reduce(0){$0+($1==1 ? 1:0)}
    }
    func checkedOrdinals()throws->[Int] {
        guard let b=batch else{return [step % (sampleCycle ?? 1)]}
        guard (1...16).contains(b.size),(0...16_000_000_000).contains(b.cursor),
              (0...16).contains(b.last),b.lastMean?.isFinite != false else{throw Issue("批次信息无效")}
        if b.size==1 && b.mask==nil {return [b.cursor % (sampleCycle ?? 1)]}
        guard let n=sampleCycle else{throw Issue("批量训练需要每步取样，所有取样表须连接同一掩码")}
        let start=b.cursor%n
        guard let spec=b.mask else{return Array(start..<min(n,start+b.size))}
        guard b.size>1 else{throw Issue("同段多空至少需要两个空位")}
        var offset=0
        for group in try spec.groups(self,size:b.size) {
            if start==offset {return group}
            offset+=group.count
        }
        throw Issue("当前取样位置不在分组起点，请在新一轮样本开始时切换同段多空")
    }
    var batchOrdinals:[Int] {(try? checkedOrdinals()) ?? []}
    var batchCount:Int {batch == nil ? 1:batchOrdinals.count}
    mutating func configureBatch(_ size:Int,multiMask:Bool=false)throws {
        guard (1...16).contains(size) else{throw Issue("批大小应在 1 到 16 之间")}
        if size==batchSize && multiMask==self.multiMask {return}
        if (multiMask || self.multiMask),let n=sampleCycle,sampleCursor % n != 0 {
            throw Issue("为避免重复或遗漏样本，请在本轮样本全部训练完后切换同段多空或调整空位数")
        }
        let spec=multiMask ? MaskBatchSpec.detect(self):nil
        guard !multiMask || spec != nil else{throw Issue("未找到分段取样和统一遮盖的输入路径")}
        var next=self
        next.batch=size==1 && sampleCursor==step && !multiMask ? nil:TrainingBatch(size:size,cursor:sampleCursor,mask:spec)
        _=try next.checkedOrdinals()
        try next.resolveSamples(at:step)
        self=next
    }
    mutating func advanceBatch(_ prior:Frame)throws->[Int] {
        if var b=batch {
            let count=prior.batchLosses.count
            guard count>0 && count<=b.size && count==batchCount else{throw Issue("批次已变化，请重新计算")}
            b.cursor+=count;b.last=count;b.index=0;b.lastMean=prior.loss
            batch=b
        }
        let order=try batchSize>1 ? checkedOrdinals():[0]
        try resolveSamples(at:step+1,order:order)
        return order
    }
    func prepareBatch(_ p:inout Plan)throws {
        guard let b=batch else{return}
        let ordinals=try checkedOrdinals()
        guard ordinals.indices.contains(b.index) else{throw Issue("所选样本不在当前批次中")}
        let words=p.programs.values.reduce(0){$0+$1.ops.count}
        let cells=p.shapes.values.reduce(0){$0+$1.count}
        guard (words+cells)*b.size<=64*1024*1024 else{throw Issue("批次中间结果超过 512 MiB，请减小批大小")}
        if let mask=b.mask {
            p.shared=try mask.shared(self,p)
            for t in p.sequence where !p.shared.contains(t.id) && !t.op.root {
                p.sharedBoundary.formUnion(t.wires.compactMap{$0}.filter{p.shared.contains($0)})
            }
        }
    }
}

extension Studio {
    func showBatchSample(_ index:Int)throws {
        guard !running && !busy && !editPending else{throw Issue("请先暂停训练再查看批内样本")}
        guard sheet.batchOrdinals.indices.contains(index) else{throw Issue("批内样本序号越界")}
        guard index != sheet.batchIndex else{return}
        var next=sheet
        next.batch?.index=index
        try next.resolveSamples(at:next.step)
        var f=try engine.run(next,plan).1
        f.validationProbabilities=frame.validationProbabilities
        update(next,plan,f,true)
    }
}
