import AppKit

extension Tile {
    func isMasked(row:Int,col:Int)->Bool {
        row>col && (op == .causal || (op == .formula && maskFuture == true && overrides?["\(row),\(col)"]=="0"))
    }
}

// All coordinates are in unscaled canvas points. Model indices never change.
struct TableViewport {
    // The horizontal track needs its own row. Keep the last data row intact.
    static func scrollGutter(columns:Int,width:CGFloat,pitch:CGFloat)->CGFloat {
        CGFloat(columns+1)*pitch+23 > width ? 8:0
    }
    static let footerHeight:CGFloat=16
    static let bottomInset:CGFloat=8
    let body:Rect, offset:Pt, limit:Pt
    let footer:Rect
    let columns:Range<Int>, rows:Range<Int>
    let pitch:CGFloat
    let vertical:Rect?,horizontal:Rect?
    init(box:Rect,shape d:Shape,offset wanted:Pt,pitch:CGFloat){
        self.pitch=pitch
        let w=min(CGFloat(d.c)*pitch,box.width-23-pitch)
        let gutter=Self.scrollGutter(columns:d.c,width:box.width,pitch:pitch)
        let h=min(CGFloat(d.r)*25,box.height-101-gutter)
        footer=Rect(x:box.minX,y:box.maxY-Self.bottomInset-Self.footerHeight,width:box.width,height:Self.footerHeight)
        let rect=Rect(x:box.minX+floor((box.width-w-pitch+2)/2)+pitch,y:box.minY+72,width:w,height:h)
        body=rect
        let maximum=Pt(x:max(0,CGFloat(d.c)*pitch-w),y:max(0,CGFloat(d.r)*25-h))
        limit=maximum
        let p=Pt(x:max(0,min(maximum.x,wanted.x)),y:max(0,min(maximum.y,wanted.y)))
        offset=p
        rows=Int(p.y/25)..<min(d.r,Int(ceil((p.y+h)/25)))
        columns=Int(p.x/pitch)..<min(d.c,Int(ceil((p.x+w)/pitch)))
        let vh=min(h*0.75,max(18,h*h/(maximum.y+h))),hw=max(22,w*w/(maximum.x+w))
        vertical=maximum.y>0 ? Rect(x:rect.maxX+2,y:rect.minY+(h-vh)*p.y/maximum.y,width:5,height:vh):nil
        horizontal=maximum.x>0 ? Rect(x:rect.minX+(w-hw)*p.x/maximum.x,y:rect.maxY+2,width:hw,height:4):nil
    }
    var corner:Rect {Rect(x:body.minX-pitch,y:body.minY-23,width:pitch-2,height:21)}
    var region:Rect {corner.union(body)}
    func cell(at i:Int,in t:Tile,shape:Shape)->Rect {
        let r=i/shape.c,c=i%shape.c
        return t.axesFlipped==true ? cell(c,r):cell(r,c)
    }
    func cell(_ row:Int?,_ col:Int?)->Rect{
        Rect(x:col.map{body.minX+CGFloat($0)*pitch-offset.x} ?? corner.minX,
             y:row.map{body.minY+CGFloat($0)*25-offset.y} ?? corner.minY,
             width:pitch-2,height:row==nil ? 21:23)
    }
}

extension Canvas {
    var workArea:Rect {Rect(x:0,y:0,width:bounds.width,height:max(1,bounds.height-83))}
    func viewport(_ t:Tile)->TableViewport {
        let b=rect(t),d=dims(t)
        let v=TableViewport(box:b,shape:d,offset:offsets[t.id] ?? .zero,pitch:pitch)
        // Preview the source only while the pointer is over its operand.
        // User scrolling, selection and model coordinates remain untouched.
        guard let k=hoveredSource,k.id==t.id,let shape=s.plan.shapes[t.id],k.i<shape.count else{return v}
        let (r,c)=(k.i/shape.c,k.i%shape.c)
        let (row,col)=t.axesFlipped==true ? (c,r):(r,c)
        let target=v.cell(row,col)
        if v.body.contains(target){return v}
        var p=v.offset
        if target.minX<v.body.minX || target.maxX>v.body.maxX {p.x+=target.midX-v.body.midX}
        if target.minY<v.body.minY || target.maxY>v.body.maxY {p.y+=target.midY-v.body.midY}
        return TableViewport(box:b,shape:d,offset:p,pitch:pitch)
    }
    func centerCell(_ k:Cell,in t:Tile){
        guard let shape=s.plan.shapes[t.id] else{return}
        let r=k.i/shape.c,c=k.i%shape.c,v=viewport(t)
        let (row,col)=t.axesFlipped == true ? (c,r):(r,c)
        offsets[t.id]=Pt(x:min(v.limit.x,max(0,(CGFloat(col)+0.5)*pitch-v.body.width/2)),
                         y:min(v.limit.y,max(0,(CGFloat(row)+0.5)*25-v.body.height/2)))
    }
    func toggleAxes(_ id:Int) {
        guard let t=s.sheet.at(id),s.plan.shapes[id] != nil else{return}
        frontTile=id
        let p=viewport(t).offset
        if s.feed==nil && !s.running && !s.busy{s.remember()}
        s.sheet.edit(id){$0.axesFlipped = t.axesFlipped == true ? nil:true}
        let next=s.sheet.at(id)!
        let b=viewport(next)
        offsets[id]=Pt(x:min(b.limit.x,p.y/25*pitch),y:min(b.limit.y,p.x/pitch*25))
        if let cell=s.selected,cell.id==id{centerCell(cell,in:next)}
        s.refresh();s.autosave()
    }
    func resizeTile(_ t:Tile,to size:NSSize) {
        let shape=dims(t)
        let w=min(6000,max(313,CGFloat(shape.c+1)*pitch+23),max(313,size.width))
        let gutter=TableViewport.scrollGutter(columns:shape.c,width:w,pitch:pitch)
        let h=min(6000,max(126,CGFloat(shape.r)*25+101)+gutter,max(126+gutter,size.height))
        sizePreview=(t.id,NSSize(width:w,height:h))
        alignPanes();needsDisplay=true
    }
    func finishSize(_ id:Int,_ size:NSSize?){
        sizePreview=nil;frontTile=id
        guard s.sheet.at(id) != nil else{return}
        if !s.running && !s.busy{s.remember()}
        let restored=size ?? (model==nil ? nil:NSSize(width:668,height:209))
        s.sheet.edit(id){$0.viewW=restored.map{Double($0.width)};$0.viewH=restored.map{Double($0.height)}}
        offsets[id]=viewport(s.sheet.at(id)!).offset
        s.refresh();s.autosave()
    }
    func scroll(_ id:Int,to next:Pt){
        guard let t=s.sheet.at(id) else{return}
        let v=viewport(t)
        offsets[id]=Pt(x:max(0,min(v.limit.x,next.x)),y:max(0,min(v.limit.y,next.y)))
        needsDisplay=true
    }
    func scrollTarget(_ p:Pt,delta:Pt)->Int?{
        if let id=detail{return id}
        for t in paintOrder.reversed() where rect(t).contains(p) {
            if showsTableCard(t.id){continue}
            guard !t.folded,s.plan.shapes[t.id] != nil else{return nil}
            let v=viewport(t)
            guard v.region.insetBy(dx:-8,dy:-5).contains(p) else{return nil}
            return (abs(delta.x)>abs(delta.y) ? v.limit.x:v.limit.y)>0 ? t.id:nil
        }
        return nil
    }
    func scrollCanvasOrTable(_ event:NSEvent){
        let pt=convert(event.locationInWindow,from:nil)
        let factor:CGFloat=event.hasPreciseScrollingDeltas ? 1:18
        var dx=event.scrollingDeltaX*factor,dy=event.scrollingDeltaY*factor
        if event.modifierFlags.contains(.shift) && dx==0 && !event.hasPreciseScrollingDeltas {dx=dy;dy=0}
        let delta=Pt(x:dx,y:dy)
        if event.phase.contains(.began) || event.phase.contains(.mayBegin){scrollOwner=nil}
        let discrete=event.phase.isEmpty && event.momentumPhase.isEmpty
        guard dx != 0 || dy != 0 else{return}
        if discrete || scrollOwner==nil {scrollOwner=scrollTarget(world(pt),delta:delta) ?? 0}
        if let id=scrollOwner,id>0,let t=s.sheet.at(id) {
            let p=viewport(t).offset,z=detail==nil ? mag:1
            scroll(id,to:Pt(x:p.x-dx/z,y:p.y-dy/z))
        }else if detail==nil{
            pan=Pt(x:pan.x+dx,y:pan.y+dy);needsDisplay=true
        }
        if discrete || event.momentumPhase.contains(.ended){scrollOwner=nil}
    }
    func drawHandles(_ t:Tile,_ v:TableViewport,_ box:Rect){
        for (y,thumb) in [(true,v.vertical),(false,v.horizontal)] {
            guard let bar=thumb else{continue}
            let track=y ? Rect(x:bar.minX,y:v.body.minY,width:bar.width,height:v.body.height):Rect(x:v.body.minX,y:bar.minY,width:v.body.width,height:bar.height)
            roundBox(track,2,C.white.withAlphaComponent(0.07))
            roundBox(bar,2.5,Chrome.link.withAlphaComponent(0.70))
            hits.append((bar.insetBy(dx:y ? -4:0,dy:y ? 0:-3),.thumb(t.id,y)))
        }
        if detail==nil {
            let p=Pt(x:box.maxX-9,y:box.maxY-9)
            for n:CGFloat in [5,10]{
                line(Pt(x:p.x-n,y:p.y),Pt(x:p.x,y:p.y-n),muted,1.4)
            }
            hits.append((Rect(x:p.x-14,y:p.y-14,width:20,height:20),.tableSize(t.id)))
        }
    }
    func drawFold(_ folded:Bool,in box:Rect) {
        let x=box.midX,y=box.midY,chevron=NSBezierPath()
        chevron.move(to:folded ? Pt(x:x-2,y:y-4):Pt(x:x-4,y:y-2))
        chevron.line(to:folded ? Pt(x:x+2,y:y):Pt(x:x,y:y+2))
        chevron.line(to:folded ? Pt(x:x-2,y:y+4):Pt(x:x+4,y:y-2))
        chevron.lineCapStyle = .round;chevron.lineJoinStyle = .round;chevron.lineWidth=1.9
        muted.setStroke();chevron.stroke()
    }
    func dragTip(_ p:Pt) {
        let r=5.5/mag
        roundBox(Rect(x:p.x-r,y:p.y-r,width:2*r,height:2*r),r,Chrome.focus,Chrome.link,1.4/mag)
    }
}
