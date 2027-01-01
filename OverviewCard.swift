import AppKit

extension OverviewGraph {
    // The symbol's natural image bounds include asymmetric padding. Draw all
    // three parts at a common scale, independent of the card's aspect ratio.
    private static func drawZoomGlyph(in lens:Rect) {
        guard let cg=NSGraphicsContext.current?.cgContext else{return}
        let unit=min(1,min(lens.width,lens.height)/21)
        let density=hypot(cg.ctm.a,cg.ctm.b)
        guard unit>0,density>0 else{return}
        // Snap the plus to physical pixels even during fractional pan.
        let pixels=max(1,(unit*density).rounded())
        let phase=pixels.truncatingRemainder(dividingBy:2)*0.5
        let center=cg.convertToDeviceSpace(Pt(x:lens.midX-1.3*unit,y:lens.midY-1.3*unit))
        let origin=cg.convertToUserSpace(Pt(x:(center.x-phase).rounded()+phase,y:(center.y-phase).rounded()+phase))
        cg.saveGState()
        defer{cg.restoreGState()}
        cg.translateBy(x:origin.x,y:origin.y)
        cg.scaleBy(x:unit,y:unit)
        cg.setStrokeColor(Chrome.link.cgColor)
        cg.setLineCap(.round)
        cg.setLineWidth(1.3)
        cg.strokeEllipse(in:Rect(x:-4.55,y:-4.55,width:9.1,height:9.1))
        cg.setLineWidth(pixels/(density*unit))
        cg.strokeLineSegments(between:[Pt(x:-2,y:0),Pt(x:2,y:0),Pt(x:0,y:-2),Pt(x:0,y:2)])
        cg.setLineWidth(1.7)
        cg.strokeLineSegments(between:[Pt(x:3.25,y:3.25),Pt(x:6.95,y:6.95)])
    }

    private static func compactLayerName(_ name:String)->String {
        guard let split=name.firstIndex(of:"·") else{return name}
        let prefix=name[..<split].filter{!$0.isWhitespace}
        guard prefix.first=="第",prefix.last=="层",let layer=Int(prefix.dropFirst().dropLast()) else{return name}
        let suffix=name[name.index(after:split)...].trimmingCharacters(in:.whitespacesAndNewlines)
        return "L\(layer) "+suffix
    }

    // Both the heading and the miniature use display coordinates before pan.
    func renderCard(_ source:Card,board:Canvas,selected:Bool)->Rect? {
        let surface=source.surface(on:board)
        let moving=board.groupMotion?.changes(source.id) ?? false
        let card=moving ? source:Card(id:source.id,members:source.members,name:source.name,box:surface.box,world:source.world)
        let b=surface.box,sheet=board.s.sheet,group=card.id>0
        let tiles=card.members.compactMap{id in
            if board.model != nil,sheet.tiles.indices.contains(id-1){return sheet.tiles[id-1]}
            return sheet.at(id)
        }
        let map=board.s.recoveryMap
        let states=card.members.compactMap{map.tables[$0]?.state}
        let traceInk=states.contains(where:{$0.solved}) ? Chrome.traceSolved:states.contains(.many) ? Chrome.traceMany:muted
        let groupInk=group ? CanvasColors.tint(sheet.groups?.first{$0.id==card.id}?.tintID):nil
        let tint=board.s.inverse ? (states.isEmpty ? nil:traceInk):group ? groupInk:board.model.flatMap{$0.measurements.overview(-card.id,$0)} ?? tableInk(-card.id)
        let base=selected ? color(0x382e4a):color(0x2b2b2b)
        let fill=tint.flatMap{base.blended(withFraction:board.s.inverse ? 0.05:0.15,of:$0)} ?? base
        let border=selected ? Chrome.focus:(tint ?? color(0x606062))
        let radius=surface.radius
        let glass=glassIDs.contains(card.id) && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let shape=NSBezierPath(roundedRect:b,xRadius:radius,yRadius:radius)
        let fit=moving ? (board.groupMotion?.fit ?? 0):0
        if fit<1 {
            if !glass {fill.setFill();shape.fill()}
            else {
                if selected || tint != nil {
                    (tint ?? Chrome.focus).withAlphaComponent(selected ? 0.19:board.s.inverse ? 0.035:0.11).setFill();shape.fill()
                }
                NSGradient(starting:C.white.withAlphaComponent(0.045),ending:C.black.withAlphaComponent(0.14))?.draw(in:shape,angle:90)
            }
        }
        // Composite onto the actual tinted glass, including its highlights.
        // The same progress drives the four edges, corners and surface colour.
        if fit>0 {
            let target=group ? Chrome.groupBackground(groupInk):Chrome.panel
            target.withAlphaComponent(fit).setFill()
            shape.fill()
        }
        let rim=selected || tint != nil ? border:C.white.withAlphaComponent(0.19)
        let endRim=selected ? Chrome.focus:(group ? groupInk?.withAlphaComponent(0.72) ?? color(0x606060):C.white.withAlphaComponent(0.17))
        (rim.blended(withFraction:fit,of:endRim) ?? rim).setStroke()
        let targetWidth:CGFloat=(selected ? 1.6:group ? 1.1:0.8)*board.mag
        shape.lineWidth=(selected ? 1.45:0.8)*(1-fit)+targetWidth*fit;shape.stroke()

        // Use the original header metrics until handoff. An expanding
        // 17-point title must not suddenly grow a second line at 50 points.
        let expanded=card.box.height>=50
        let headerHeight=card.headerHeight,inset=card.labelInset
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.saveGState()
        defer{ctx.restoreGState()}
        if fit>0 {shape.addClip()}
        // Finish positioning the miniature before the title, lens and
        // arrows become legible. The silhouettes keep their own opacity.
        ctx.setAlpha(moving ? (board.groupMotion?.labelAlpha ?? 1):1)
        if board.model != nil,group,card.box.width<78,card.box.width>=26,card.box.height>=8 {
            let title=card.name.split(separator:" ").dropFirst().first.map(String.init) ?? String(card.id)
            txt("L"+title,b,ui(min(10,card.box.height*0.78),.semibold),white,.center)
            return b
        }
        if card.box.width<34 || card.box.height<13 {
            let pad=min(3,min(b.width,b.height)*0.2)
            let stripe=b.insetBy(dx:pad,dy:max(pad,(b.height-3)/2))
            let ink=Chrome.overviewMark(weight:tiles.first?.op == .weight,tint:tint)
            roundBox(stripe,min(1.5,stripe.height/2),ink.withAlphaComponent(0.86))
            return nil
        }
        let lensSize:CGFloat=group ? min(headerHeight,25):0
        let lens=Rect(x:b.maxX-lensSize-1,y:b.minY+(headerHeight-lensSize)/2,width:lensSize,height:lensSize)
        let cuts=card.members.filter{map.cuts[$0] != nil}.count
        let marker:CGFloat=cuts>0 && b.width>=95 ? 14:0
        if marker>0 {
            let m=Pt(x:b.minX+inset+4,y:b.minY+(expanded ? headerHeight*0.29:headerHeight/2))
            let p=NSBezierPath()
            p.move(to:Pt(x:m.x,y:m.y-4));p.line(to:Pt(x:m.x+4,y:m.y))
            p.line(to:Pt(x:m.x,y:m.y+4));p.line(to:Pt(x:m.x-4,y:m.y));p.close()
            Chrome.traceCut.setFill();p.fill()
        }
        let textWidth=max(0,lens.minX-b.minX-inset-(group ? 1:inset)-marker)
        var title=Rect(x:b.minX+inset+marker,y:b.minY+(expanded ? 1:0),width:textWidth,height:expanded ? headerHeight*0.53:headerHeight)
        func width(_ s:String,_ font:NSFont)->CGFloat {
            ceil((s as NSString).size(withAttributes:[.font:font]).width)
        }
        var font=ui(card.box.width>=165 ? 12:10.5,.semibold)
        var name=card.name
        if width(name,font)>title.width {name=Self.compactLayerName(name)}
        if width(name,font)>title.width {font=ui(9.5,.semibold)}
        let tensor=board.model?.diffusion != nil && !group ? tiles.first.flatMap{board.model?.dimension($0.id)}:nil
        let count=tensor ?? parameterLabel(board.model?.total(card.members) ?? tiles.reduce(0){$0+$1.parameterCount})
        let small=ui(10)
        if expanded {
            var detail=(group ? "\(tiles.count) 张表   ":"")+count
            if metricWidth(detail,small)>textWidth {detail=count}
            metricText(detail,Rect(x:title.minX,y:title.maxY,width:textWidth,height:headerHeight*0.41),small,muted)
        }else if width(name,font)+metricWidth(count,small)+9<=title.width {
            metricText(count,title,small,muted,.right)
            title.size.width-=metricWidth(count,small)+9
        }
        txt(name,title,font,white)
        if group {Self.drawZoomGlyph(in:lens)}
        if expanded || (group && fit>0) {
            ctx.setAlpha(expanded ? 1:fit)
            renderMiniature(tiles,card:card,board:board,fit:fit)
        }
        return group ? lens:nil
    }

    private func renderMiniature(_ tiles:[Tile],card:Card,board:Canvas,fit:CGFloat) {
        let boxes=tiles.map{board.rect($0)}
        let union=boxes.reduce(Rect.null){$0.union($1)}
        guard !union.isEmpty else{return}
        let area=card.miniatureArea(for:union,on:board)
        guard !area.isEmpty else{return}
        let sx=area.width/union.width,sy=area.height/union.height,z=board.mag
        for (tile,box) in zip(tiles,boxes) {
            let frame=Rect(x:area.minX+(box.minX-union.minX)*sx,y:area.minY+(box.minY-union.minY)*sy,
                           width:box.width*sx,height:box.height*sy)
            let unit=min(frame.width,frame.height)
            let pad=min(0.75,unit*0.1)*(1-fit)
            let tint=board.model==nil ? board.s.sheet.tileInk(tile.id):board.model.flatMap{$0.measurements.overview(tile.id,$0)} ?? CanvasColors.tint(tile.tintID)
            let ink=board.s.inverse ? (board.s.recoveryMap.tables[tile.id]?.state.mapInk ?? muted)
                : Chrome.overviewMark(weight:tile.op == .weight,tint:tint)
            roundBox(frame.insetBy(dx:pad,dy:pad),min(2.5,unit*0.22)*(1-fit)+19*z*fit,ink.withAlphaComponent(0.54-0.25*fit))
        }
    }
}

extension OverviewGraph.Card {
    static let headerEnd:CGFloat=0.44
    var headerHeight:CGFloat {box.height>=50 ? min(36,30+(box.height-50)*0.2):box.height}
    var labelInset:CGFloat {box.width<96 ? 4:7}

    // Interpolate padding *inside* the moving frame, so member silhouettes
    // stay under the title until it fades and respect custom group margins.
    func miniatureArea(for hull:Rect,on board:Canvas)->Rect {
        let moving=board.groupMotion.flatMap{$0.changes(id) ? $0:nil}
        let b=moving==nil ? box:surface(on:board).box,z=board.mag
        let fit=moving?.fit ?? 0
        let release=max(0,(fit-Self.headerEnd)/(1-Self.headerEnd))
        let top=(headerHeight+2)*(1-release)+(hull.minY-world.minY)*z*release
        let left=labelInset*(1-fit)+(hull.minX-world.minX)*z*fit
        let right=labelInset*(1-fit)+(world.maxX-hull.maxX)*z*fit
        let bottom=5*(1-fit)+(world.maxY-hull.maxY)*z*fit
        return Rect(x:b.minX+left,y:b.minY+top,width:max(0,b.width-left-right),height:max(0,b.height-top-bottom))
    }
}
