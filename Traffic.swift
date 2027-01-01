import AppKit

extension WireTraffic {
    init(sheet:Sheet,plan:Plan){
        var ports=[Cell:FlowVolume]()
        let tables=Dictionary(uniqueKeysWithValues:sheet.tiles.map{($0.id,$0)})
        for tile in sheet.tiles {
            for (i,source) in tile.wires.enumerated() {
                guard let source else{continue}
                let key=Cell(tile.id,i)
                guard let shape=plan.shapes[source],let output=plan.shapes[tile.id] else{
                    ports[key]=FlowVolume(ports:1,pending:1);continue
                }
                guard !tile.op.root else{
                    ports[key]=FlowVolume(ports:1,preparation:1);continue
                }
                var cells=shape.count
                switch tile.op {
                case .lookup,.lookupRows:
                    if i==0,let index=tile.wires[1],let ids=tables[index] {
                        cells=Set(ids.data).count*output.r
                    }
                case .causal: cells=shape.c*(shape.c+1)/2
                case .nll: if i==0 {cells=shape.c}
                case .formula:
                    // The compiled gather offsets include overrides and repeated references.
                    if let offsets=plan.programs[tile.id]?.gather[i] {
                        cells=0
                        for j in 0..<shape.count where offsets[j] != offsets[j+1] {cells+=1}
                    }
                default: break
                }
                ports[key]=FlowVolume(cells:cells,ports:1)
            }
        }
        self.init(ports)
    }
}

extension Studio {
    // Weight updates leave the structure and discrete indices unchanged.
    var forwardTraffic:WireTraffic {
        if let current=flowCache,current.revision==liveRevision {return current.traffic}
        let traffic=WireTraffic(sheet:sheet,plan:plan)
        flowCache=(liveRevision,traffic)
        return traffic
    }
    func setTraffic(_ enabled:Bool){
        guard showsTraffic != enabled else{return}
        showsTraffic=enabled;flowItem?.state=enabled ? .on:.off
        root.syncTraffic()
        canvas.clearFlowHover();canvas.needsDisplay=true
    }
}

extension Canvas {
    var flowTip:(title:String,volume:FlowVolume,ink:C)? {
        guard let data=traffic else{return nil}
        if inOverview {
            guard let e=hoverGroupEdge,let v=overviewGraph.volumes[e],
                  let from=overviewGraph.cards.first(where:{$0.id==e.source}),
                  let to=overviewGraph.cards.first(where:{$0.id==e.target}) else{return nil}
            return (from.name+" → "+to.name,v,overviewGraph.edgeInk(e,in:s.sheet) ?? Chrome.wire)
        }
        guard let key=hoverWire?.0,let tile=s.sheet.at(key.id),tile.wires.indices.contains(key.i),
              let source=tile.wires[key.i],let orig=s.sheet.at(source),let v=data.ports[key] else{return nil}
        return (orig.name+" → "+tile.name+" · "+tile.portTitles[key.i],v,s.sheet.tileInk(source) ?? Chrome.wire)
    }
    private func flowTipBox(near p:Pt,width w:CGFloat)->Rect {
        let h:CGFloat=54,space:CGFloat=16
        let regions:[Rect]
        if inOverview {
            regions=overviewGraph.cards.map{$0.box.offsetBy(dx:pan.x,dy:pan.y)}
        }else{
            regions=s.sheet.tiles.map{screen(rect($0))}
        }
        let safe=bounds.insetBy(dx:10,dy:8)
        var best=Rect.zero,score=CGFloat.infinity
        // Prefer open canvas next to the wire. Never place the tooltip under the cursor.
        var positions=[(p.x-w/2,p.y-h-space),(p.x-w/2,p.y+space),
                      (p.x+space,p.y-h/2),(p.x-w-space,p.y-h/2),
                      (p.x+space,p.y-h-space),(p.x-w-space,p.y-h-space),
                      (p.x+space,p.y+space),(p.x-w-space,p.y+space),
                      (p.x+space,p.y-h+6),(p.x-w-space,p.y-h+6),
                      (p.x+space,p.y-6),(p.x-w-space,p.y-6)]
        if inOverview,let edge=hoverGroupEdge {
            // A short gap can be narrower than the label. Try the outside
            // edges of the two connected cards before covering their titles.
            let ends=overviewGraph.cards.filter{$0.id==edge.source || $0.id==edge.target}
            for card in ends {
                let r=card.box.offsetBy(dx:pan.x,dy:pan.y)
                if r.insetBy(dx:-110,dy:-65).contains(p) {
                    positions += [(r.maxX+10,p.y-h/2),(r.minX-w-10,p.y-h/2),
                                  (p.x-w/2,r.minY-h-10),(p.x-w/2,r.maxY+10)]
                }
            }
        }
        for (x,y) in positions {
            let box=Rect(x:min(safe.maxX-w,max(safe.minX,x)).rounded(),
                         y:min(safe.maxY-h,max(safe.minY,y)).rounded(),width:w,height:h)
            if box.insetBy(dx:-8,dy:-8).contains(p){continue}
            let padded=box.insetBy(dx:-4,dy:-4)
            var cost:CGFloat = box.maxY>bounds.maxY-62 ? w*h:0
            for r in regions where r.intersects(padded){
                let overlap=padded.intersection(r)
                cost+=overlap.width*overlap.height
            }
            if cost<score{best=box;score=cost}
            if cost==0{break}
        }
        return best
    }
    func drawFlowTip(at point:Pt) {
        guard let tip=flowTip else{return}
        let range=inOverview ? overviewGraph.flowScale:s.forwardTraffic.scale
        let relative=range.relativeLabel(tip.volume.cells)
        let label=(relative.isEmpty ? "":relative+"   ·   ")+tip.volume.label+(tip.volume.ports>1 ? "   ·   \(tip.volume.ports) 条":"")
        let small=ui(11,.medium),large=NSFont.monospacedDigitSystemFont(ofSize:13,weight:.semibold)
        let textWidth=ceil((tip.title as NSString).size(withAttributes:[.font:small]).width)
        let numberWidth=metricWidth(label,large)
        let w=min(max(textWidth,numberWidth)+32,420,bounds.width-20)
        let box=flowTipBox(near:point,width:w)
        pulses.exclude(box)
        roundBox(box,11,color(0x212123).withAlphaComponent(0.98),color(0x56565b),0.8)
        roundBox(Rect(x:box.minX+10,y:box.minY+11,width:3,height:32),1.5,tip.ink)
        txt(tip.title,Rect(x:box.minX+20,y:box.minY+6,width:w-30,height:18),small,muted)
        metricText(label,Rect(x:box.minX+20,y:box.minY+24,width:w-30,height:23),large,white)
    }
}
