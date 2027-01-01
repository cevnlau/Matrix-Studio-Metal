import AppKit

// Plots use the same world space as cards. Values come from a single,
 // committed frame. An empty bin stays empty, including in a masked matrix.
struct PlotPainter {
    let board:Canvas,plot:TablePlot
    private var s:Studio {board.s}
    private var box:Rect {plot.box}
    private var cursor:Pt? {board.plotHover.map(board.world)}
    private func target(_ rect:Rect,_ hit:PlotHit){board.hits.append((rect,.plot(plot.id,hit)))}
    private func dot(_ p:Pt,_ radius:CGFloat,_ ink:C){
        ink.setFill()
        NSBezierPath(ovalIn:Rect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2)).fill()
    }
    private func tick(_ v:Double)->String {
        if v==0{return "0"}
        return String(format:abs(v)<0.001 || abs(v)>=10000 ? "%.1e":"%.4g",v)
    }

    func draw(){
        let b=box
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.saveGState()
        ctx.setShadow(offset:CGSize(width:0,height:-3),blur:11,color:C.black.withAlphaComponent(0.5).cgColor)
        roundBox(b,19,Chrome.panel)
        ctx.restoreGState()
        let selected=s.selectedPlots.contains(plot.id)
        panelSurface(b,19,selected:selected,material:false)
        if selected && board.mag<0.9 {
            let border=NSBezierPath(roundedRect:b,xRadius:19,yRadius:19)
            border.lineWidth=1.45/board.mag;Chrome.focus.setStroke();border.stroke()
        }
        target(b,.move)
        let control=Rect(x:b.maxX-45,y:b.minY+4,width:36,height:30)
        txt("···",control,ui(16,.semibold),muted,.center)
        target(control,.menu)
        let title=Rect(x:b.minX+16,y:b.minY+6,width:83,height:28)
        txt(plot.kind.label,title,ui(13,.semibold),white)
        let mode=Rect(x:b.maxX-213,y:b.minY+6,width:160,height:28)
        metricText(plot.data.label+"   ·   "+plot.rangeName,mode,ui(12,.medium),muted,.right)
        target(mode,.menu)
        let series=s.series(plot)
        let cols=max(1,min(series.count,Int((b.width-26)/125)))
        let bands=(series.count+cols-1)/cols
        let w=(b.width-32)/CGFloat(cols)
        for (i,row) in series.enumerated(){
            let tint=TablePlot.palette[i]
            let cell=Rect(x:b.minX+16+CGFloat(i%cols)*w,y:b.minY+38+20*CGFloat(i/cols),width:w-6,height:19)
            dot(Pt(x:cell.minX+4,y:cell.midY),3.3,tint)
            let name=s.sheet.displayName(row.tile)+(row.values==nil || row.count==0 ? "  —":"")
            txt(name,Rect(x:cell.minX+14,y:cell.minY,width:cell.width-14,height:19),ui(11,.medium),cursor.map(cell.contains)==true ? tint:white)
            target(cell,.source(row.tile.id))
            let pin=plot.sourcePin(i)
            dot(pin,7,Chrome.panel);dot(pin,5,tint)
            target(Rect(x:pin.x-9,y:pin.y-9,width:18,height:18),.source(row.tile.id))
        }
        let plus=plot.addPin
        let node=Rect(x:plus.x-8,y:plus.y-8,width:16,height:16)
        roundBox(node,8,Chrome.panel,Chrome.focus,1.5)
        line(Pt(x:plus.x-4,y:plus.y),Pt(x:plus.x+4,y:plus.y),Chrome.link,1.4)
        line(Pt(x:plus.x,y:plus.y-4),Pt(x:plus.x,y:plus.y+4),Chrome.link,1.4)
        target(node.insetBy(dx:-5,dy:-5),.link)
        let top=b.minY+43+CGFloat(bands)*20
        let bg=Rect(x:b.minX+14,y:top,width:b.width-28,height:b.maxY-top-35)
        roundBox(bg,9,color(0x1c1c1c))
        let bottom=Rect(x:b.minX+16,y:b.maxY-31,width:b.width-42,height:25)
        let result:Readout?
        if !series.contains(where:{$0.count>0 && $0.values != nil}){result=nil}
        else if plot.kind == .heat {result=heat(series,bg)}
        else{result=curves(series,bg)}
        if let result {
            board.drawReading(result.stats,after:result.source,in:bottom,font:ui(11,.medium))
        }else{
            txt(series.isEmpty ? "＋  添加来源":"—",bg,ui(13,.medium),Chrome.link,.center)
            if series.isEmpty {target(Rect(x:bg.midX-55,y:bg.midY-17,width:110,height:34),.menu)}
        }
        let p=Pt(x:b.maxX-10,y:b.maxY-10)
        for d:CGFloat in [5,10] {line(Pt(x:p.x-d,y:p.y),Pt(x:p.x,y:p.y-d),muted,1.3)}
        target(Rect(x:p.x-15,y:p.y-15,width:24,height:24),.resize)
    }
    private typealias Readout=(source:String,stats:String)
    private func coordinate(_ series:PlotSeries,_ item:Int)->String {
        let i=series.address(item).i
        return "\(i/series.shape.c+1) 行 \(i%series.shape.c+1) 列"
    }
    private func curves(_ sets:[PlotSeries],_ bg:Rect)->Readout? {
        let r=Rect(x:bg.minX+74,y:bg.minY+16,width:bg.width-93,height:bg.height-40)
        let n=sets.map(\.count).max() ?? 0
        guard n>0 else{return nil}
        let bars=plot.kind == .bar
        let capacity=bars ? max(1,Int(r.width)/max(8,sets.count*5)):Int(r.width*1.5)
        let stride=max(1,(n+capacity-1)/capacity)
        let cols=(n+stride-1)/stride
        let data=sets.map{row in (0..<cols).map{row.average($0*stride,($0+1)*stride)}}
        let values=data.flatMap{$0.compactMap{$0?.mean}}
        guard var lo=values.min(),var hi=values.max() else{return nil}
        if bars {lo=min(0,lo);hi=max(0,hi)}
        if lo==hi {let d=max(abs(lo)*0.1,0.001);lo-=d;hi+=d}
        let unit=r.width/CGFloat(cols)
        func x(_ j:Int)->CGFloat {
            bars || cols==1 ? r.minX+(CGFloat(j)+0.5)*unit:r.minX+r.width*CGFloat(j)/CGFloat(cols-1)
        }
        func y(_ v:Double)->CGFloat {r.maxY-r.height*(v-lo)/(hi-lo)}
        let div=r.height<110 ? 2:4
        if lo<0 && hi>0 {
            let m=max(abs(lo),hi)
            let scale=pow(10.0,floor(log10(m)))
            let end=ceil(m/scale*2)*scale/2
            lo = -end;hi=end
        }
        for j in 0...div {
            let v=lo+(hi-lo)*Double(j)/Double(div),py=y(v)
            line(Pt(x:r.minX,y:py),Pt(x:r.maxX,y:py),color(0x363636),0.7)
            metricText(tick(v),Rect(x:bg.minX+3,y:py-9,width:64,height:18),mono(10),muted,.right)
        }
        if lo<=0 && hi>=0 {line(Pt(x:r.minX,y:y(0)),Pt(x:r.maxX,y:y(0)),color(0x686868),0.9)}
        let marks=min(cols,Int(r.width/65))
        if marks>0 {for i in 0..<marks{
            let j=Int(round(Double(i*(cols-1))/Double(max(1,marks-1))))
            metricText(String(1+j*stride),Rect(x:max(bg.minX,min(bg.maxX-58,x(j)-29)),y:r.maxY+4,width:58,height:18),mono(10),muted,.center)
        }}
        var nearest:(Double,Pt,Int,PlotSeries.Bin)?
        let barWidth=0.78*unit/CGFloat(sets.count)
        for (k,row) in data.enumerated(){
            let ink=TablePlot.palette[k]
            let path=NSBezierPath()
            var last:Pt?
            for (j,item) in row.enumerated(){
                guard let item else{if let last,!bars{dot(last,2.8,ink)};last=nil;continue}
                let px=bars ? x(j)+(CGFloat(k)+0.5-CGFloat(sets.count)/2)*barWidth:x(j)
                let p=Pt(x:px,y:y(item.mean))
                switch plot.kind {
                case .line:
                    if last==nil{path.move(to:p);dot(p,2,ink)}else{path.line(to:p)}
                case .bar:
                    let rect=Rect(x:px-0.46*barWidth,y:min(p.y,y(0)),width:barWidth*0.92,height:max(1,abs(p.y-y(0))))
                    roundBox(rect,min(3,rect.height/2,rect.width/2),ink.withAlphaComponent(0.9))
                case .scatter:dot(p,cols<80 ? 3.3:1.5,ink)
                case .heat:break
                }
                last=p
                if let q=cursor,r.insetBy(dx:-6,dy:-6).contains(q){
                    let d=hypot(q.x-px,(q.y-p.y)*(bars ? 0.01:0.3))
                    if d<(nearest?.0 ?? .infinity){nearest=(d,p,k,item)}
                }
            }
            if plot.kind == .line {
                ink.setStroke();path.lineWidth=1.7;path.lineJoinStyle = .round;path.stroke()
                if let last {dot(last,3.2,ink)}
            }
        }
        if let (_,point,k,bin)=nearest {
            line(Pt(x:point.x,y:r.minY),Pt(x:point.x,y:r.maxY),C.white.withAlphaComponent(0.35))
            dot(point,5,.white);dot(point,3.5,TablePlot.palette[k])
            let series=sets[k]
            if bin.last==bin.first{
                target(Rect(x:point.x-8,y:point.y-8,width:16,height:16),.point(series.address(bin.first)))
            }
            let desc=bin.last==bin.first ? coordinate(series,bin.first):"\(bin.first+1)–\(bin.last+1) 均值"
            return (series.tile.name+"  · ",desc+"    "+num(bin.mean))
        }
        let axis=plot.slice == .all ? "按行展开":plot.slice == .row ? "列号":"行号"
        return ("",axis+"   ·   "+(stride>1 ? "每 \(stride) 格均值":"\(n) 格")+"   ·   第 \(s.sheet.step) 步")
    }

    private func heat(_ sets:[PlotSeries],_ bg:Rect)->Readout? {
        let cols=max(1,min(sets.count,Int(bg.width/132)))
        let rows=(sets.count+cols-1)/cols
        let w=(bg.width-10)/CGFloat(cols),h=(bg.height-10)/CGFloat(rows)
        let areas=sets.enumerated().map{i,set in
            HeatArea(set,Rect(x:bg.minX+10+CGFloat(i%cols)*w,y:bg.minY+14+CGFloat(i/cols)*h,width:w-10,height:h-13))
        }
        let cached=board.heatMaps.resolve(plot,sets,areas)
        let peak=cached.peak
        guard peak>=0 else{return nil}
        let pointer=cursor
        var readout:Readout?,binned=false
        for k in sets.indices {
            let set=sets[k],area=areas[k],plane=cached.planes[k]
            guard !plane.means.isEmpty else{continue}
            binned=binned || !area.exact
            let y=area.rect.minY-4
            line(Pt(x:area.rect.minX,y:y),Pt(x:area.rect.maxX,y:y),TablePlot.palette[k],2)
            let active=pointer.flatMap(area.locate)
            if let image=plane.image {
                plane.drawImage(image,area,scale:board.mag*(board.window?.backingScaleFactor ?? 1))
                board.heatMaps.register(area,plane,in:plot.id)
                if let i=active,plane.means[i].isFinite {
                    let ctx=NSGraphicsContext.current!.cgContext
                    ctx.saveGState();ctx.setStrokeColor(white.cgColor);ctx.stroke(area.box(i),width:1.6);ctx.restoreGState()
                }
            }else{
                for (i,v) in plane.means.enumerated() where v.isFinite {
                    let rect=area.box(i)
                    let fill:C
                    switch plot.data {
                    case .value:fill=C(white:0.224+0.62*sqrt(min(1,abs(v)/max(1e-16,peak))),alpha:1)
                    case .gradient:fill=paint(nil,peak:0,grad:Float(v),heat:true).0
                    case .change:fill=paint(Float(v),peak:Float(peak),grad:nil,heat:false).0
                    }
                    roundBox(rect,min(4,rect.width/2,rect.height/2),fill,active==i ? white:nil,1.6)
                    if let cell=area.singleCell(i){target(rect,.point(cell))}
                }
            }
            if area.dx-1.5>=65 && area.dy-1.5>=20 {
                for (i,v) in plane.means.enumerated() where v.isFinite {
                    let rect=area.box(i)
                    guard board.screen(rect).intersects(board.bounds) else{continue}
                    let ink:C
                    switch plot.data {
                    case .value:ink=C(white:0.224+0.62*sqrt(min(1,abs(v)/max(1e-16,peak))),alpha:1)
                    case .gradient:ink=paint(nil,peak:0,grad:Float(v),heat:true).0
                    case .change:ink=paint(Float(v),peak:Float(peak),grad:nil,heat:false).0
                    }
                    let rgb=ink.usingColorSpace(.deviceRGB) ?? ink
                    let light=rgb.redComponent*0.213+rgb.greenComponent*0.715+rgb.blueComponent*0.072>0.56
                    txt(num(v),rect,mono(11),light ? .black:white,.center)
                }
            }
            if let i=active,plane.means[i].isFinite {
                let (a,b,l,f)=area.region(i)
                let from=coordinate(set,a*set.cols+l)
                let description=(a+1==b && l+1==f) ? from:from+" – "+coordinate(set,(b-1)*set.cols+f-1)+"   均值"
                readout=(set.tile.name+"  · ",description+"    "+num(plane.means[i]))
            }
        }
        return readout ?? ("",(binned ? "分区均值":"逐格")+"   ·   "+(plot.data == .gradient ? "梯度强度":"最大幅值  "+tick(peak))+"   ·   第 \(s.sheet.step) 步")
    }
}
