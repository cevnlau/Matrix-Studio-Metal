import Foundation

// A single description of direct operands for cell clicks, the CLI and formula
// inspector. Padded positions have no source. Column order preserves batches.
struct TensorPath {
    let t:Tile,a:Shape,d:Shape,v:TensorConfig,ids:[Int]
    let r:Int,c:Int,index:Int
    var rows:Bool {v.axis == .rows}
    var count:Int {
        if t.op == .batchMat{return a.c}
        if t.op.axisReduction || t.op == .topK{return rows ? a.r:a.c}
        return 1
    }
    init(_ t:Tile,_ a:Shape,_ d:Shape,_ index:Int) {
        self.t=t;self.a=a;self.d=d;self.index=index
        r=index/d.c;c=index%d.c;ids=t.wires.compactMap{$0}
        v=t.transform ?? TensorConfig()
    }
    func source(_ n:Int=0)->Cell? {
        let x=ids[0]
        switch t.op {
        case .window:
            let batch=rows ? a.c:a.r,len=(rows ? a.r:a.c)/v.channels
            let position=c/batch*v.stride+(r%v.width)*v.dilation-v.padding
            guard (0..<len).contains(position) else{return nil}
            let axis=r/v.width*len+position,sample=c%batch
            return Cell(x,rows ? axis*a.c+sample:sample*a.c+axis)
        case .slice:return Cell(x,rows ? (r+v.start-1)*a.c+c:r*a.c+c+v.start-1)
        case .broadcast:return Cell(x,(r%a.r)*a.c+c%a.c)
        case .concat:
            if rows{return r<a.r ? Cell(x,index):Cell(ids[1],index-a.count)}
            return c<a.c ? Cell(x,r*a.c+c):Cell(ids[1],r*(d.c-a.c)+c-a.c)
        case .sumAxis,.meanAxis,.maxAxis,.topK:return Cell(x,rows ? n*a.c+c:r*a.c+n)
        case .batchMat:return Cell(x,r*a.c+n)
        default:return Cell(x,index)
        }
    }
    func right(_ n:Int)->Cell {
        Cell(ids[1],(r/(a.r/v.batches)*a.c+n)*d.c+c)
    }
    func direct(_ limit:Int)->[Cell] {
        if t.op == .batchMat {
            return (0..<min(limit/2,count)).flatMap{[source($0)!,right($0)]}
        }
        return (0..<min(limit,count)).compactMap{source($0)}
    }
    // Inverse addressing is O(number of uses or taps), never a whole-table
    // scan. Each occurrence of a repeated port contributes its own targets.
    static func uses(_ t:Tile,source i:Int,side:Int,shape s:Shape,first a:Shape,dst d:Shape,_ mark:(Int)->Void){
        let v=t.transform ?? TensorConfig(),r=i/s.c,c=i%s.c
        let rows=v.axis == .rows
        switch t.op {
        case .window:
            let batch=rows ? s.c:s.r,len=(rows ? s.r:s.c)/v.channels
            let axis=rows ? r:c,sample=rows ? c:r
            for tap in 0..<v.width {
                let start=axis%len+v.padding-tap*v.dilation
                if start>=0,start%v.stride==0,start/v.stride<d.c/batch {
                    mark((axis/len*v.width+tap)*d.c+start/v.stride*batch+sample)
                }
            }
        case .broadcast:
            var remaining=16384
            for y in stride(from:r,to:d.r,by:s.r) {
                for x in stride(from:c,to:d.c,by:s.c) {
                    mark(y*d.c+x);remaining-=1
                    if remaining==0{return}
                }
            }
        case .concat:mark((r+(rows && side==1 ? a.r:0))*d.c+c+(!rows && side==1 ? a.c:0))
        case .slice:
            let pos=(rows ? r:c)-v.start+1
            if (0..<v.length).contains(pos){mark(rows ? pos*d.c+c:r*d.c+pos)}
        case .sumAxis,.meanAxis,.maxAxis:mark(rows ? c:r)
        case .topK:
            for j in 0..<(rows ? s.r:s.c){mark(rows ? j*s.c+c:r*s.c+j)}
        case .batchMat:
            if side==0 {for j in 0..<d.c{mark(r*d.c+j)}}
            else{
                let height=a.r/v.batches,first=r/a.c*height
                for j in first..<first+height{mark(j*d.c+c)}
            }
        default:mark(i)
        }
    }
}
