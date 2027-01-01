import Foundation

// Count units are logical Float32 slots on one receiving port, independent of rendering.
struct FlowVolume:Equatable {
    var cells=0,ports=0,pending=0,preparation=0
    var bytes:Int {cells*MemoryLayout<Float>.stride}
    var kind:String {
        if pending==ports{return "pending"}
        if preparation==ports{return "preparation"}
        return pending+preparation>0 ? "mixed":"forward"
    }
    var label:String {
        if kind=="pending"{return "待连线"}
        if kind=="preparation"{return "输入准备"}
        var value="\(cells.formatted()) 格   \(bytes.formatted()) B"
        if pending>0 {value+="  ·  \(pending) 待连线"}
        if preparation>0 {value+="  ·  \(preparation) 输入准备"}
        return value
    }
    mutating func include(_ value:Self){
        cells+=value.cells;ports+=value.ports
        pending+=value.pending;preparation+=value.preparation
    }
}

struct FlowScale {
    let minimum:Int,maximum:Int
    init(_ items:some Sequence<FlowVolume>){
        var lo=Int.max,hi=0
        for v in items where v.cells>0 {lo=min(lo,v.cells);hi=max(hi,v.cells)}
        minimum=min(lo,hi);maximum=hi
    }
    // Normalize separately for table ports and aggregated group edges.
    func position(_ cells:Int)->CGFloat {
        guard cells>0,maximum>0 else{return 0}
        guard maximum != minimum else{return 0.5}
        return min(1,max(0,CGFloat(cells-minimum)/CGFloat(maximum-minimum)))
    }
    func relativeLabel(_ cells:Int)->String {
        guard cells>0,maximum>0 else{return ""}
        if maximum==minimum {return "等量"}
        if cells<=minimum {return "最少"}
        if cells>=maximum {return "最多"}
        let percent=position(cells)*100
        if percent<0.05 {return "区间 <0.1%"}
        if percent>=99.95 {return "区间 >99.9%"}
        return String(format:"区间 %.1f%%",percent)
    }
    func width(_ volume:FlowVolume,overview:Bool=false)->CGFloat {
        guard volume.cells>0,maximum>0 else{return 0}
        let t=position(volume.cells)
        return overview ? 1.0+3.1*t : 1.15+4.65*t
    }
}

struct WireTraffic {
    let ports:[Cell:FlowVolume]
    let scale:FlowScale
    init(_ ports:[Cell:FlowVolume]) {
        self.ports=ports;scale=FlowScale(ports.values)
    }
}
