import AppKit

// One hit region per dense series. Coordinates and bin bounds are the same for
// rendering, tooltips, and clicks, including a selected column's non-unit stride.
struct HeatArea {
    let rect:Rect,columns:Int,rows:Int,source:Int,sourceRows:Int,sourceColumns:Int,offset:Int,stride:Int
    let dx:CGFloat,dy:CGFloat
    init(_ set:PlotSeries,_ bounds:Rect) {
        rect=bounds;source=set.tile.id;offset=set.offset;stride=set.stride
        sourceRows=set.rows;sourceColumns=set.cols
        columns=max(1,min(set.cols,Int((rect.width+10)/5)))
        rows=max(1,min(set.rows,Int((rect.height+1)/5)))
        dx=rect.width/CGFloat(columns);dy=rect.height/CGFloat(rows)
    }
    var count:Int {columns*rows}
    var exact:Bool {columns==sourceColumns && rows==sourceRows}
    func region(_ i:Int)->(Int,Int,Int,Int) {
        let r=i/columns,c=i%columns
        return (r*sourceRows/rows,(r+1)*sourceRows/rows,c*sourceColumns/columns,(c+1)*sourceColumns/columns)
    }
    func box(_ i:Int)->Rect {
        Rect(x:rect.minX+CGFloat(i%columns)*dx,y:rect.minY+CGFloat(i/columns)*dy,width:dx-1.5,height:dy-1.5)
    }
    func locate(_ point:Pt)->Int? {
        guard rect.contains(point) else{return nil}
        let r=Int((point.y-rect.minY)/dy),c=Int((point.x-rect.minX)/dx)
        let i=r*columns+c
        return r<rows && c<columns && box(i).contains(point) ? i:nil
    }
    func singleCell(_ i:Int)->Cell? {
        let (a,b,l,f)=region(i)
        return b==a+1 && f==l+1 ? Cell(source,offset+(a*sourceColumns+l)*stride):nil
    }
}

final class HeatPlane {
    let means:[Double]
    var image:CGImage?
    init(_ set:PlotSeries,_ area:HeatArea,peak:inout Double) {
        guard let values=set.values,set.count>0 else{means=[];return}
        var result=[Double](repeating:.nan,count:area.count)
        let masked=set.tile.op == .causal || (set.tile.op == .formula && set.tile.maskFuture==true)
        if area.exact && !masked {
            for i in result.indices {
                let v=Double(values[set.offset+i*set.stride])
                if v.isFinite {result[i]=v;peak=max(peak,abs(v))}
            }
        }else{
            for i in result.indices {
                let (a,b,l,f)=area.region(i)
                var sum=0.0,n=0
                for r in a..<b {for c in l..<f {
                    let index=r*set.cols+c
                    if masked {
                        if let value=set.value(index){sum+=value;n+=1}
                    } else {
                        let v=values[set.offset+index*set.stride]
                        if v.isFinite{sum+=Double(v);n+=1}
                    }
                }}
                if n>0{let v=sum/Double(n);result[i]=v;peak=max(peak,abs(v))}
            }
        }
        means=result
    }
    // One texel per visible bin. No per-cell NSColor, NSBezierPath or view.
    func makeImage(_ area:HeatArea,_ data:TablePlot.DataMode,_ peak:Double) {
        guard means.count>1024 else{return}
        var rgba=Data(count:means.count*4)
        rgba.withUnsafeMutableBytes{raw in
            let pixels=raw.bindMemory(to:UInt8.self)
            for (i,v) in means.enumerated() where v.isFinite {
                let rgb:(Double,Double,Double)
                switch data {
                case .value:
                    let l=(0.224+0.62*sqrt(min(1,abs(v)/max(1e-16,peak))))*255
                    rgb=(l,l,l)
                case .change:rgb=changeChannels(Float(v),Float(peak))
                case .gradient:rgb=gradientChannels(Float(v))
                }
                let j=i*4
                pixels[j]=UInt8(rgb.0.rounded());pixels[j+1]=UInt8(rgb.1.rounded())
                pixels[j+2]=UInt8(rgb.2.rounded());pixels[j+3]=255
            }
        }
        guard let provider=CGDataProvider(data:rgba as CFData) else{return}
        image=CGImage(width:area.columns,height:area.rows,bitsPerComponent:8,bitsPerPixel:32,
                      bytesPerRow:4*area.columns,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                      bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
    }
    func drawImage(_ image:CGImage,_ area:HeatArea,scale:CGFloat){
        let ctx=NSGraphicsContext.current!.cgContext,r=area.rect
        ctx.saveGState()
        ctx.translateBy(x:r.minX,y:r.maxY)
        ctx.scaleBy(x:1,y:-1)
        ctx.interpolationQuality = .none
        ctx.draw(image,in:Rect(origin:.zero,size:r.size))
        ctx.restoreGState()
        // A single path for the seams. Fade subpixel seams to avoid aliasing on zoom.
        let density=min(area.dx,area.dy)*scale
        guard density>1.5 else{return}
        ctx.saveGState()
        ctx.setStrokeColor(color(0x1c1c1c).withAlphaComponent(min(1,(density-1.5)/3)).cgColor)
        ctx.setLineWidth(1.5);ctx.beginPath()
        for c in 1...area.columns {
            let x=r.minX+CGFloat(c)*area.dx-0.75
            ctx.move(to:Pt(x:x,y:r.minY));ctx.addLine(to:Pt(x:x,y:r.maxY))
        }
        for row in 1...area.rows {
            let y=r.minY+CGFloat(row)*area.dy-0.75
            ctx.move(to:Pt(x:r.minX,y:y));ctx.addLine(to:Pt(x:r.maxX,y:y))
        }
        ctx.strokePath();ctx.restoreGState()
    }
}

final class HeatCache {
    final class Entry {
        let key:TablePlot,planes:[HeatPlane],peak:Double
        init(_ key:TablePlot,_ sets:[PlotSeries],_ areas:[HeatArea]){
            self.key=key
            var maximum = -1.0
            planes=zip(sets,areas).map{HeatPlane($0,$1,peak:&maximum)}
            peak=maximum
            for (plane,area) in zip(planes,areas){plane.makeImage(area,key.data,maximum)}
        }
    }
    private let entries=NSCache<NSUUID,Entry>()
    private var frame:UInt64?
    private var targets=[UUID:[(HeatArea,HeatPlane)]]()
    init(){entries.countLimit=16;entries.totalCostLimit=32<<20}
    func beginFrame(_ generation:UInt64) {
        targets.removeAll(keepingCapacity:true)
        if generation != frame{entries.removeAllObjects();frame=generation}
    }
    func resolve(_ plot:TablePlot,_ sets:[PlotSeries],_ areas:[HeatArea])->Entry {
        var key=plot;key.x=0;key.y=0
        let id=plot.id as NSUUID
        if let hit=entries.object(forKey:id),hit.key==key{return hit}
        let entry=Entry(key,sets,areas)
        entries.setObject(entry,forKey:id,cost:entry.planes.reduce(0){$0+$1.means.count*12})
        return entry
    }
    func register(_ area:HeatArea,_ plane:HeatPlane,in id:UUID) {
        targets[id,default:[]].append((area,plane))
    }
    func cell(at point:Pt,in id:UUID)->Cell? {
        guard let list=targets[id] else{return nil}
        for (area,plane) in list {
            if let i=area.locate(point),plane.means[i].isFinite{return area.singleCell(i)}
        }
        return nil
    }
}
