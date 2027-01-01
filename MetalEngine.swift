import Metal
import Foundation
struct Meta {
    var op,m,n,ar,ac,br,bc,side:UInt32
    var rate:Float
    var picks:UInt32=1
    var columns:UInt32=0,channels:UInt32=1,width:UInt32=2,hop:UInt32=1
    var dilation:UInt32=1,left:UInt32=0,start:UInt32=0,batches:UInt32=1
}
final class MetalEngine {
    let device:MTLDevice,queue:MTLCommandQueue
    let expr,derivative,gather:MTLComputePipelineState
    let meanGrad,sumGrad,mergeKeep:MTLComputePipelineState
    let forward,back,update:MTLComputePipelineState
    init() throws {
        guard let d=MTLCreateSystemDefaultDevice(),let q=d.makeCommandQueue() else {throw Issue("未发现可用的 Metal 设备")}
        device=d;queue=q
        let url=Bundle.main.url(forResource:"Flow",withExtension:"metal") ?? URL(fileURLWithPath:"Flow.metal")
        let lib=try d.makeLibrary(source:String(contentsOf:url,encoding:.utf8),options:nil)
        func build(_ name:String)throws->MTLComputePipelineState{
            guard let fn=lib.makeFunction(name:name) else {throw Issue("缺少计算函数 "+name)}
            return try d.makeComputePipelineState(function:fn)
        }
        expr=try build("expressionForward");derivative=try build("expressionBack");gather=try build("expressionGather")
        meanGrad=try build("reduceBatch");sumGrad=try build("sumLanes");mergeKeep=try build("mergeKeep")
        forward=try build("evaluate");back=try build("propagate");update=try build("updateWeight")
    }
    func run(_ sheet:Sheet,_ p:Plan,previous:Frame?=nil,lossOnly:Bool=false,readout:Int?=nil)throws->(Sheet,Frame){
        if lossOnly && previous != nil {throw Issue("验证不能更新权重")}
        if previous != nil && !p.ready {throw Issue("请将可训练权重接入完整的损失支路")}
        func now()->Double {ProcessInfo.processInfo.systemUptime}
        let started=now()
        var result=sheet,frame=Frame()
        let order:[Int]
        if let previous {order=try result.advanceBatch(previous)}
        else {order=try result.batchSize>1 ? result.checkedOrdinals():[0]}
        if p.sequence.isEmpty{return (result,frame)}
        let count=order.count,lane=result.batchIndex
        guard count>0,order.indices.contains(lane) else{throw Issue("批次没有可用样本")}
        let inputs=try count>1 ? result.sampleValues(order):[:]
        let gate=result.batch?.mask?.gate
        let valid=try result.batch?.mask?.validLength(result,ordinal:order[0])
        let arena=p.cache.checkout(device),before=arena.allocations
        defer {p.cache.recycle(arena)}
        var vs=[Int:MetalSlice](),gs=[Int:MetalSlice](),strides=[Int:Int]()
        func span(_ id:Int)->Int {strides[id] ?? 0}
        func copy(_ x:[Float],_ buf:MetalSlice){
            x.withUnsafeBytes{buf.contents().copyMemory(from:$0.baseAddress!,byteCount:$0.count)}
        }
        for t in p.sequence {
            let n=p.shapes[t.id]!.count,len=n*4
            let split=count>1 && !p.shared.contains(t.id) && (!t.op.root || inputs[t.id] != nil)
            if split {strides[t.id]=n}
            let v=try arena.allocate(t.id,0,len*(split || t.id==gate ? count:1))
            if t.op.root {
                let values=split ? inputs[t.id]! : result.at(t.id)!.data
                guard values.count==(split ? count:1)*n else{throw Issue("批量输入与表格尺寸不一致")}
                copy(values,v)
            }
            vs[t.id]=v
            if !lossOnly {
                let g=try arena.allocate(t.id,1,len*count)
                memset(g.contents(),0,len*count)
                if t.op.loss {copy(Array(repeating:Float(1),count:count),g)}
                gs[t.id]=g
            }
        }
        guard let cmd=queue.makeCommandBuffer(),let enc=cmd.makeComputeCommandEncoder() else {throw Issue("Metal 命令创建失败")}
        func bindSlice(_ slice:MetalSlice?,index:Int) {
            enc.setBuffer(slice?.buffer,offset:slice?.offset ?? 0,index:index)
        }
        func dispatch(_ fn:MTLComputePipelineState,_ size:Int,_ height:Int=1,_ offsets:[Int]=[]){
            enc.setComputePipelineState(fn)
            if !offsets.isEmpty {
                var strides=SIMD16<UInt32>(repeating:0)
                if height>1 {for (i,n) in offsets.enumerated(){strides[i]=UInt32(n)}}
                enc.setBytes(&strides,length:48,index:12)
            }
            let width=min(128,fn.maxTotalThreadsPerThreadgroup)
            // Let small table kernels fill a SIMD group with several samples.
            let x=min(size,width),y=min(height,width/x)
            enc.dispatchThreads(MTLSize(width:size,height:height,depth:1),threadsPerThreadgroup:MTLSize(width:x,height:y,depth:1))
        }
        func reduce(_ fn:MTLComputePipelineState,_ id:Int) {
            let n=p.shapes[id]!.count
            var dim=SIMD2<UInt32>(UInt32(n),UInt32(count))
            bindSlice(gs[id],index:0)
            enc.setBytes(&dim,length:8,index:1)
            dispatch(fn,n)
        }
        if let previous=previous {
            for t in p.sequence where t.op == .weight && p.active.contains(t.id) {
                guard let gradient=previous.grads[t.id],gradient.count==t.data.count else {throw Issue("梯度与权重表不匹配")}
                let temp=try arena.allocate(t.id,2,gradient.count*4)
                copy(gradient,temp)
                var rate=sheet.rate
                bindSlice(vs[t.id],index:0);bindSlice(temp,index:1)
                enc.setBytes(&rate,length:4,index:2)
                dispatch(update,t.data.count)
            }
            result.step+=1
        }
        var custom=[Int:[MetalSlice]]()
        // Plan guarantees one loss and an ordinary Softmax immediately before NLL.
        // Bind the score and label buffers without changing the visible graph.
        let nll=p.loss.flatMap{sheet.at($0)}.flatMap{$0.op == .nll ? $0:nil}
        let probability=nll.flatMap{$0.wires[0]}
        let labels=nll.flatMap{$0.wires[1]}
        func encode(_ t:Tile,reverse:Bool)throws{
            let lanes=p.shared.contains(t.id) && t.id != gate ? 1:count
            if let program=p.programs[t.id] {
                let n=p.shapes[t.id]!.count
                func bind(_ inputs:[MetalSlice]){
                    for (i,b) in inputs.enumerated(){bindSlice(b,index:i)}
                }
                if !reverse{
                    let bytes=4*program.ops.count
                    let tmp=try arena.allocate(t.id,3,bytes*lanes)
                    let base=try [arena.constant(t.id,5,program.ops),arena.constant(t.id,6,program.starts),tmp]
                    if !lossOnly {
                        let grad=try arena.allocate(t.id,4,bytes*lanes)
                        custom[t.id]=base+[grad]
                    }
                    var buffers=program.inputs.map{vs[$0]!}
                    while buffers.count<8{buffers.append(base[1])}
                    bind(base+[vs[t.id]!]+buffers);dispatch(expr,n,lanes,[0,0,program.ops.count,n]+program.inputs.map(span))
                }else{
                    let b=custom[t.id]!
                    bind([b[0],b[1],b[2],gs[t.id]!,b[3]])
                    dispatch(derivative,n,lanes,[0,0,program.ops.count,n,program.ops.count])
                    for (j,id) in program.inputs.enumerated(){
                        bind([try arena.constant(t.id,7+j,program.gather[j]),b[3],gs[id]!])
                        dispatch(gather,p.shapes[id]!.count,lanes,[0,program.ops.count,p.shapes[id]!.count])
                    }
                }
                return
            }
            let ids=t.wires.compactMap{$0},a=ids[0],b=ids.last!,sa=p.shapes[a]!,sb=p.shapes[b]!,sz=p.shapes[t.id]!
            var meta=Meta(op:UInt32(t.op.rawValue),m:UInt32(sz.r),n:UInt32(sz.c),ar:UInt32(sa.r),ac:UInt32(sa.c),br:UInt32(sb.r),bc:UInt32(sb.c),side:0,rate:t.factor)
            if let v=t.transform {
                meta.picks=UInt32(v.length)
                meta.columns=v.axis == .columns ? 1:0
                meta.channels=UInt32(v.channels);meta.width=UInt32(v.width);meta.hop=UInt32(v.stride)
                meta.dilation=UInt32(v.dilation);meta.left=UInt32(v.padding)
                meta.start=UInt32(v.start-1);meta.batches=UInt32(v.batches)
            }
            bindSlice(vs[a],index:0);bindSlice(vs[t.op == .selectMask ? ids[1]:b],index:1);bindSlice(vs[t.id],index:2)
            let second=t.op == .selectMask ? ids[1]:b
            let byColumn=[Op.softmax,.causal,.rms].contains(t.op)
            if !reverse {
                enc.setBytes(&meta,length:MemoryLayout<Meta>.stride,index:3)
                let scores=t.op == .nll ? sheet.at(a)!.wires[0]!:(t.op == .selectMask ? b:a)
                bindSlice(vs[scores],index:4)
                dispatch(forward,byColumn ? sz.c:sz.count,lanes,[span(a),span(second),sz.count,0,span(scores)])
            }else{
                bindSlice(gs[t.id],index:4)
                for (i,id) in ids.enumerated(){
                    if t.op == .topK || (t.op == .selectMask && i==0) {continue}
                    if (t.op == .ce || t.op == .nll || t.op.embedding) && i==1 {continue}
                    meta.side=UInt32(i)
                    if t.id==probability,let labels {
                        meta.side=1
                        bindSlice(vs[labels],index:1)
                    }
                    enc.setBytes(&meta,length:MemoryLayout<Meta>.stride,index:3)
                    bindSlice(gs[id],index:5)
                    let other=t.id==probability ? (labels ?? second):second
                    dispatch(back,byColumn || t.op == .ce ? sa.c:p.shapes[id]!.count,lanes,
                             [span(a),span(other),span(t.id),0,sz.count,p.shapes[id]!.count])
                }
            }
        }
        for t in p.sequence where !t.op.root {
            try encode(t,reverse:false)
            if t.id==gate,let valid {
                let n=p.shapes[t.id]!.count
                var dim=SIMD4<UInt32>(UInt32(n),UInt32(count),UInt32(valid),0)
                bindSlice(vs[t.id],index:0)
                enc.setBytes(&dim,length:16,index:1)
                dispatch(mergeKeep,n)
            }
        }
        for t in p.sequence.reversed() where !lossOnly && !t.op.root && p.active.contains(t.id) {
            if count>1 && p.sharedBoundary.contains(t.id) {reduce(sumGrad,t.id)}
            // The combined keep mask is discrete and has no trained parents.
            if t.id != gate {try encode(t,reverse:true)}
        }
        if !lossOnly && count>1 {
            for t in p.sequence where t.op.root && p.active.contains(t.id) {
                if t.op == .weight {reduce(meanGrad,t.id)}
                else if p.sharedBoundary.contains(t.id) && !p.ids.contains(t.id) {
                    reduce(sumGrad,t.id)
                }
            }
        }
        enc.endEncoding()
        let committed=now()
        cmd.commit();cmd.waitUntilCompleted()
        let ready=now()
        if let e=cmd.error {throw e}
        func read(_ t:Tile,_ buffer:MetalSlice,gradient:Bool=false)throws->[Float]{
            let d=p.shapes[t.id]!
            let shared=p.shared.contains(t.id)
            let split=gradient ? (!shared && t.op != .weight):span(t.id)>0
            let data=UnsafeBufferPointer(start:buffer.contents().assumingMemoryBound(to:Float.self),count:d.count*(split ? count:1))
            if let bad=data.firstIndex(where:{!$0.isFinite}) {
                let i=bad%d.count
                let phase=gradient ? "反向梯度":(previous != nil && t.op == .weight ? "更新后权重":"前向值")
                let context=lossOnly ? "验证 · ":""
                let action=previous == nil ? "":"，已保留上一步"
                throw Issue("\(context)\(t.name) 第 \(i/d.c+1) 行第 \(i%d.c+1) 列\(phase)超出范围\(action)")
            }
            let offset=split ? lane*d.count:0
            let slice=data[offset..<(offset+d.count)]
            if gradient && shared && t.op != .weight && count>1 {return slice.map{$0/Float(count)}}
            return Array(slice)
        }
        // Report a bad forward value before its downstream effects. Check
        // gradients in backpropagation order, not in weight declaration order.
        for t in p.sequence where !lossOnly || t.op.loss || t.id==readout {
            let x=try read(t,vs[t.id]!)
            frame.values[t.id]=x
            if previous != nil && t.op == .weight {result.edit(t.id){$0.data=x}}
            if t.op.loss {
                let losses=vs[t.id]!.contents().assumingMemoryBound(to:Float.self)
                frame.batchLosses=(0..<count).map{losses[$0*span(t.id)]}
                frame.loss=Float(frame.batchLosses.reduce(0.0){$0+Double($1)}/Double(count))
            }
        }
        if !lossOnly {
            for t in p.sequence.reversed() where p.active.contains(t.id) && !p.ids.contains(t.id) {
                var g=try read(t,gs[t.id]!,gradient:true)
                if t.id==probability,let labels,let target=frame.values[labels] {
                    let cols=target.count
                    var missing=Set<Int>()
                    for j in target.indices {
                        let index=Int(target[j])*cols+j
                        guard frame.values[t.id]![index]<Float.leastNormalMagnitude else{continue}
                        // The score gradient is already computed on Metal. Recover
                        // dL/dP for inspection only if it fits the Float32 readout.
                        let scores=frame.values[t.wires[0]!]!
                        let magnitude=exp(scoreLoss(scores,columns:cols,index:index))/Double(cols)
                        if magnitude<=Double(Float.greatestFiniteMagnitude){g[index] = -Float(magnitude)}
                        else{missing.insert(index)}
                    }
                    if !missing.isEmpty {
                        frame.partialProbability=(t.id,g,missing)
                        continue
                    }
                }
                frame.grads[t.id]=g
            }
        }
        frame.timing=["encodeMs":(committed-started)*1000,"waitMs":(ready-committed)*1000,
            "gpuMs":max(0,cmd.gpuEndTime-cmd.gpuStartTime)*1000,
            "readMs":(now()-ready)*1000,"newBuffers":Double(arena.allocations-before)]
        return (result,frame)
    }
}
