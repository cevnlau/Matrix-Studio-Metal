import Foundation

// Read-only references. They never enter Tile.wires, the Metal plan or the
// traffic calculation. All persisted slice numbers are one-based.
struct TablePlot:Codable,Equatable {
    enum Kind:String,Codable,CaseIterable {
        case line,bar,scatter,heat
        var label:String {
            switch self {case .line:return "折线图";case .bar:return "柱状图";case .scatter:return "散点图";case .heat:return "热力图"}
        }
        var symbol:String {
            switch self {case .line:return "chart.xyaxis.line";case .bar:return "chart.bar.fill";case .scatter:return "chart.dots.scatter";case .heat:return "square.grid.3x3.fill"}
        }
    }
    enum DataMode:String,Codable,CaseIterable {
        case value,gradient,change
        var label:String {self == .value ? "当前值":self == .gradient ? "梯度":"变化量"}
    }
    enum Slice:String,Codable {case all,row,column}
    var id=UUID()
    var kind:Kind
    var sources:[Int]
    var x:Double,y:Double
    static let initialSize=CGSize(width:490,height:300)
    var width=Double(TablePlot.initialSize.width),height=Double(TablePlot.initialSize.height)
    var data:DataMode = .value
    var slice:Slice = .all
    var index=1
    var box:CGRect {CGRect(x:x,y:y,width:width,height:height)}
    var rangeName:String {slice == .all ? "全表":slice == .row ? "第 \(index) 行":"第 \(index) 列"}
    static let maxSeries=8
}
extension Sheet {
    func checkPlots()throws{
        guard let plots else{return}
        guard Set(plots.map(\.id)).count==plots.count else{throw Issue("图表标识重复")}
        let ids=Set(tiles.filter{$0.inputRole != .text && $0.inputRole != .vocabulary}.map(\.id))
        for p in plots {
            guard abs(p.x)<1e6,abs(p.y)<1e6,(380...3600).contains(p.width),(240...3000).contains(p.height),
                  (1...4096).contains(p.index),p.sources.count<=TablePlot.maxSeries,
                  p.sources.count==Set(p.sources).count,Set(p.sources).isSubset(of:ids) else{throw Issue("图表范围或来源无效")}
        }
    }
    mutating func detachPlots(_ ids:Set<Int>){
        guard var updated=plots else{return}
        for i in updated.indices {updated[i].sources.removeAll{ids.contains($0)}}
        plots=updated
    }
}

// A view onto a real matrix. No data for an uncomputed cell or a masked score.
struct PlotSeries {
    let tile:Tile,shape:Shape,values:[Float]?
    let rows:Int,cols:Int,offset:Int,stride:Int
    var count:Int {rows*cols}
    init(tile t:Tile,shape d:Shape,values:[Float]?,plot p:TablePlot){
        tile=t;shape=d
        self.values=values?.count==d.count ? values:nil
        switch p.slice{
        case .all:rows=d.r;cols=d.c;offset=0;stride=1
        case .row:rows=p.index<=d.r ? 1:0;cols=d.c;offset=(p.index-1)*d.c;stride=1
        case .column:rows=d.r;cols=p.index<=d.c ? 1:0;offset=p.index-1;stride=d.c
        }
    }
    func address(_ i:Int)->Cell {Cell(tile.id,offset+i*stride)}
    func value(_ i:Int)->Double? {
        guard i>=0,i<count,let values else{return nil}
        let a=offset+i*stride
        if tile.op == .causal || (tile.op == .formula && tile.maskFuture==true) {
            let r=a/shape.c,c=a%shape.c
            if r>c && (tile.op == .causal || tile.overrides?["\(r),\(c)"]=="0"){return nil}
        }
        return values[a].isFinite ? Double(values[a]):nil
    }
    struct Bin {
        let first,last:Int,mean:Double
    }
    func average(_ lo:Int,_ hi:Int)->Bin? {
        guard lo>=0,hi>lo,lo<count,values != nil else{return nil}
        var total=0.0,n=0
        let end=min(count,hi)
        for i in lo..<end {
            if let v=value(i){total+=v;n+=1}
        }
        return n==0 ? nil:Bin(first:lo,last:end-1,mean:total/Double(n))
    }
}

extension Studio {
    func series(_ p:TablePlot)->[PlotSeries]{
        p.sources.compactMap{id in
            guard let t=sheet.at(id) else{return nil}
            let a:[Float]?
            switch p.data{
            case .value:a=frame.values[id]
            case .gradient:
                if let partial=frame.partialProbability,partial.id==id {
                    var series=partial.values
                    for i in partial.missing {series[i] = .nan}
                    a=series
                }else{a=frame.grads[id]}
            case .change:a=changes[id]
            }
            let d=plan.shapes[id]
            return PlotSeries(tile:t,shape:d ?? Shape(1,1),values:d==nil ? nil:a,plot:p)
        }
    }
    func editPlots(_ edit:(inout [TablePlot])->Void){
        var next=sheet,items=sheet.plots ?? []
        edit(&items)
        next.plots=items.isEmpty ? nil:items
        guard next.plots != sheet.plots else{return}
        do{try next.checkPlots()}catch{tell(error.localizedDescription);return}
        remember();sheet=next;clearSelection();note="";refresh();autosave()
    }
    func editPlot(_ id:UUID,_ edit:(inout TablePlot)->Void){
        let selected=selectedPlots.contains(id)
        editPlots {items in if let i=items.firstIndex(where:{$0.id==id}){edit(&items[i])}}
        if selected {selectedPlots=[id];refresh()}
    }
    func linkPlot(_ id:UUID,_ source:Int){
        guard let t=sheet.at(source),t.inputRole != .text,t.inputRole != .vocabulary else{return}
        guard let p=sheet.plots?.first(where:{$0.id==id}),!p.sources.contains(source) else{return}
        guard p.sources.count<TablePlot.maxSeries else{tell("每张图最多 8 个来源");return}
        editPlot(id){$0.sources.append(source)}
    }
}
