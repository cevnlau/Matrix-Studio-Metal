import Foundation

struct LossBoundary: Codable, Equatable {
    let step:Int
    let reason:String
}

// Closed pages can be shared by the worker, the plot, and undo snapshots.
// The changing tail is at most one page, even after hundreds of thousands of steps.
struct LossSeries: RandomAccessCollection, ExpressibleByArrayLiteral, Equatable, Codable {
    static private let pageSize=512
    private var pages=[[LossPoint]]()
    private var tail=[LossPoint]()
    // Autosave runs every 100 steps. Never convert old pages to bytes again.
    private var sealed=[Data]()
    private(set) var boundaries=[LossBoundary]()
    private(set) var gaps=[Range<Int>]()
    private(set) var validationGaps=[Range<Int>]()
    var startIndex:Int {0}
    var endIndex:Int {pages.count * Self.pageSize + tail.count}
    subscript(_ i:Int)->LossPoint {
        let page=i/Self.pageSize
        return page==pages.count ? tail[i%Self.pageSize]:pages[page][i%Self.pageSize]
    }
    init(_ samples:[LossPoint]=[]) {for p in samples{append(p)}}
    init(arrayLiteral elements:LossPoint...){self.init(elements)}
    static func ==(lhs:Self,rhs:Self)->Bool {
        lhs.endIndex==rhs.endIndex && lhs.boundaries==rhs.boundaries && lhs.tail==rhs.tail && lhs.pages==rhs.pages
    }
    // Index each completed block of 16, 256, 4096, ... measurements. Cache
    // indices, never averaged samples. Zooming/probing always uses the originals.
    private struct Envelope {
        var low = -1, high = -1, startV = -1, endV = -1, lowV = -1, highV = -1
        mutating func include(_ s:LossSeries,_ index:Int){
            let p=s[index]
            if low<0 || p.train<s[low].train {low=index}
            if high<0 || p.train>s[high].train {high=index}
            if let v=p.validation {
                if startV<0 {startV=index}
                endV=index
                if lowV<0 || v<s[lowV].validation! {lowV=index}
                if highV<0 || v>s[highV].validation! {highV=index}
            }
        }
        mutating func include(_ s:LossSeries,_ e:Envelope){
            if low<0 || s[e.low].train<s[low].train {low=e.low}
            if high<0 || s[e.high].train>s[high].train {high=e.high}
            if e.startV>=0 {
                if startV<0 {startV=e.startV}
                endV=e.endV
                if lowV<0 || s[e.lowV].validation!<s[lowV].validation! {lowV=e.lowV}
                if highV<0 || s[e.highV].validation!>s[highV].validation! {highV=e.highV}
            }
        }
    }
    private var levels=[[Envelope]]()
    func extrema(in range:Range<Int>)->[Int] {
        guard !range.isEmpty else{return []}
        if range.count<=2 {return Array(range)}
        var summary=Envelope(),i=range.lowerBound
        while i<range.upperBound {
            var level=0,size=1
            while level<levels.count && size*16<=range.upperBound-i && i%(size*16)==0 {
                level+=1;size*=16
            }
            if level==0 {summary.include(self,i)}
            else {summary.include(self,levels[level-1][i/size])}
            i+=size
        }
        var indices=[range.lowerBound,summary.low,summary.high,range.upperBound-1]
        if summary.startV>=0 {indices += [summary.startV,summary.endV,summary.lowV,summary.highV]}
        indices.sort()
        var result=[Int]()
        for i in indices where result.last != i {result.append(i)}
        return result
    }
    mutating func append(_ point:LossPoint,boundary:String?=nil) {
        let step=point.step
        let expected=(last?.step ?? -1)+1
        if expected<step {gaps.append(expected..<step)}
        if point.validation==nil {
            if let prior=validationGaps.last,prior.upperBound==step {
                validationGaps[validationGaps.count-1]=prior.lowerBound..<(step+1)
            }else{validationGaps.append(step..<(step+1))}
        }
        if let boundary {boundaries.append(LossBoundary(step:step,reason:boundary))}
        tail.append(point)
        if tail.count==Self.pageSize {
            sealed.append(Self.pack(tail));pages.append(tail);tail=[]
        }
        var n=endIndex,level=0
        while n%16==0 {
            var block=Envelope()
            if level==0 {
                for i in n-16..<n {block.include(self,i)}
            }else{
                for e in levels[level-1].suffix(16) {block.include(self,e)}
            }
            if levels.count==level {levels.append([])}
            levels[level].append(block)
            n/=16;level+=1
        }
    }

    // Legacy arrays are still accepted, including non-contiguous steps from
    // old decimation. New archives store exact Float32 bit patterns, not text
    // rounded for the chart. The container continues to compress the payload.
    private enum Keys:String,CodingKey {case format,records,boundaries}
    private static let absent=UInt32.max
    private static func pack(_ block:[LossPoint])->Data {
        var words=[UInt32]()
        words.reserveCapacity(3*block.count)
        for p in block {
            words.append(UInt32(p.step).littleEndian)
            words.append(p.train.bitPattern.littleEndian)
            words.append((p.validation?.bitPattern ?? absent).littleEndian)
        }
        return words.withUnsafeBytes{Data($0)}
    }
    func encode(to encoder:Encoder)throws {
        // Preserve the legacy, small array representation where it is lossless.
        if count<4096 && boundaries.isEmpty && validationGaps.count==1 && validationGaps.first==(0..<count) {
            var old=encoder.unkeyedContainer()
            for p in self {try old.encode(p)}
            return
        }
        var c=encoder.container(keyedBy:Keys.self)
        try c.encode(1,forKey:.format)
        try c.encode(boundaries,forKey:.boundaries)
        var data=Data(capacity:endIndex*12)
        for block in sealed {data.append(block)}
        data.append(Self.pack(tail))
        try c.encode(data,forKey:.records)
    }
    init(from decoder:Decoder)throws {
        if var old=try? decoder.unkeyedContainer() {
            while !old.isAtEnd {try checkedAppend(old.decode(LossPoint.self))}
            return
        }
        let c=try decoder.container(keyedBy:Keys.self)
        guard try c.decode(Int.self,forKey:.format)==1 else{throw Issue("无法识别 Loss 记录版本")}
        let data=try c.decode(Data.self,forKey:.records)
        guard data.count%12==0 else{throw Issue("Loss 记录不完整")}
        try data.withUnsafeBytes{ (raw:UnsafeRawBufferPointer) in
            func word(_ offset:Int)->UInt32 {UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:offset,as:UInt32.self))}
            for i in Swift.stride(from:0,to:data.count,by:12) {
                let v=word(i+8)
                try checkedAppend(LossPoint(step:Int(word(i)),train:Float(bitPattern:word(i+4)),
                                            validation:v==Self.absent ? nil:Float(bitPattern:v)))
            }
        }
        let marks=try c.decode([LossBoundary].self,forKey:.boundaries)
        var i=0
        for mark in marks {
            while i<endIndex && self[i].step<mark.step {i+=1}
            guard i>0,i<endIndex,self[i].step==mark.step,!mark.reason.isEmpty,mark.reason.count<=80 else{throw Issue("Loss 分段无效")}
            i+=1
        }
        boundaries=marks
    }
    private mutating func checkedAppend(_ p:LossPoint)throws {
        guard p.step>(last?.step ?? -1),p.step<=999_999_999,p.train.isFinite,p.validation?.isFinite != false
        else{throw Issue("Loss 记录无效")}
        append(p)
    }
}
