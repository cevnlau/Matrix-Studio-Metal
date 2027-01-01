import Foundation
import Metal

// Belongs to one compiled graph. No global cache, no cross-project weights.
// A cancelled step can finish while a new inspection borrows a second arena.
final class ExecutionCache {
    private let lock=NSLock()
    private var idle:MetalArena?
    private var validation:(ValidationSample,Plan)?
    func checkout(_ device:MTLDevice)->MetalArena {
        lock.withLock {
            defer {idle=nil}
            if let a=idle,a.device === device {return a}
            return MetalArena(device)
        }
    }
    func recycle(_ arena:MetalArena) {lock.withLock{idle=arena}}
    func testPlan(_ sample:ValidationSample,_ make:()throws->Plan)throws->Plan {
        if let hit=lock.withLock({validation}),hit.0==sample {return hit.1}
        let p=try make()
        lock.withLock {validation=(sample,p)}
        return p
    }
}

// Small graphs contain thousands of short tensors. Pack disjoint, aligned
// slices instead of reserving at least one physical page per tensor.
struct MetalSlice {
    let buffer:MTLBuffer
    let offset:Int,length:Int
    func contents()->UnsafeMutableRawPointer {buffer.contents().advanced(by:offset)}
}
final class MetalArena {
    let device:MTLDevice
    init(_ device:MTLDevice){self.device=device}
    private var slots=[Int:MetalSlice]()
    private var chunk:MTLBuffer?
    private var offset=0
    private(set) var allocations=0
    // Table ids are bounded to 999999. Slots 0...4 hold mutable tensors,
    // 5,6 the program and offsets, 7...14 its immutable gather maps.
    func allocate(_ id:Int,_ slot:Int,_ bytes:Int)throws->MetalSlice {
        let key=id*16+slot
        if let buf=slots[key],buf.length>=bytes{return buf}
        guard bytes>0 else{throw Issue("Metal 缓冲区尺寸无效")}
        let aligned=(bytes+255) & ~255
        if chunk == nil || offset+aligned > chunk!.length {
            guard let next=device.makeBuffer(length:max(aligned,256*1024),options:.storageModeShared) else{
                throw Issue("Metal 缓冲区分配失败，请减小批大小")
            }
            chunk=next;offset=0;allocations+=1
        }
        let slice=MetalSlice(buffer:chunk!,offset:offset,length:aligned)
        slots[key]=slice;offset+=aligned
        return slice
    }
    func constant<T>(_ id:Int,_ slot:Int,_ data:[T])throws->MetalSlice {
        if let buf=slots[id*16+slot]{return buf}
        let buf=try allocate(id,slot,data.count*MemoryLayout<T>.stride)
        data.withUnsafeBytes{buf.contents().copyMemory(from:$0.baseAddress!,byteCount:$0.count)}
        return buf
    }
}
