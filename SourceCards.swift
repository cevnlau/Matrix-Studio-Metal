import AppKit

extension Studio {
    func expandInputSources(_ selected:Int?=nil){
        do{
            guard let x=sheet.sourceLookup(selected) ?? sheet.sourceLookup() else{throw Issue("请选择已经连接词号和词嵌入的查表节点")}
            if let input=x.wires[1].flatMap(sheet.at),input.inputRole == .tokens,let key=input.wires[0] {
                canvas.reveal(key);return
            }
            var next=sheet
            try next.exposeSources(lookup:x.id)
            try apply(next);canvas.resetView();autosave()
        }catch{tell(error.localizedDescription)}
    }
    func editSource(_ t:Tile){
        if t.inputRole == .vocabulary {showVocabulary();return}
        let key=t.inputRole == .tokens ? t.wires[0]:t.id
        guard let key,let source=editDraft.at(key),let old=source.sourceString else{
            tell("请连接原文输入");return
        }
        let project=liveProject
        _=promptValue(title:source.name,subtitle:"原文",initial:old,numeric:false){[self] value in
            var candidate=editDraft
            guard project==liveProject,var raw=candidate.at(key),raw.sourceString==old else{throw Issue("工程已更改")}
            if old==value {return}
            try raw.storeText(value)
            candidate.edit(key){$0=raw}
            try submitEdit(candidate,id:key)
        }
    }

    func discreteParents(_ tile:Tile,_ index:Int)->[Cell] {
        if let p=sheet.samplePosition(tile),tile.data.indices.contains(index),
           let source=tile.wires[index],let mask=tile.wires[tile.cols] {
            return [Cell(source,p.column),Cell(mask,p.column)]
        }
        guard let role=tile.inputRole,tile.data.indices.contains(index) else{return []}
        switch role {
        case .tokens:
            guard let textID=tile.wires[0],let vocabID=tile.wires[1],
                  let text=sheet.at(textID)?.sourceString else{return []}
            let token=Int(tile.data[index])
            var cells=[Cell(vocabID,token)]
            let start=tile.data.prefix(index).reduce(0){$0+sheet.words[Int($1)].unicodeScalars.count}
            let end=start+sheet.words[token].unicodeScalars.count
            let dual=TokenSource(sheet).isDual
            var consumed=0,offset=0
            for c in text{
                let count=c.unicodeScalars.count
                if !(dual && c.isWhitespace) {
                    if consumed>=start && consumed<end {
                        cells += (offset..<(offset+count)).map{Cell(textID,$0)}
                    }
                    consumed+=count
                    if consumed>=end{break}
                }
                offset+=count
            }
            return cells
        case .rowWeights,.columnWeights:
            guard let v=tile.wires[0] else{return []}
            return [Cell(v,role == .rowWeights ? index/tile.cols:index%tile.cols)]
        default:return []
        }
    }
}

extension Canvas {
    func drawTextSource(_ t:Tile,_ b:Rect){
        let box=Rect(x:b.minX+13,y:b.minY+53,width:b.width-26,height:44)
        let focus=s.selected?.id==t.id || s.parents.contains{$0.id==t.id}
        let ink=s.inverse ? Chrome.recovery:Chrome.focus
        roundBox(box,9,color(0x191919),focus ? ink:Chrome.keyline,focus ? 1.6:0.8)
        txt(s.pendingTile(t.id)?.sourceString ?? t.sourceString ?? "",box.insetBy(dx:13,dy:0),ui(16,.medium),white)
        hits.append((box,.cell(Cell(t.id,0))))
        let tokens=s.sheet.tiles.first{$0.inputRole == .tokens && $0.wires.first==t.id && s.plan.shapes[$0.id] != nil}
        if let pending=pendingCaption(t) {
            txt(pending,Rect(x:box.minX+3,y:box.maxY+3,width:box.width-6,height:20),ui(12,.medium),Chrome.link)
        }else if let tokens {
            let parts=tokens.data.prefix(24).map{s.sheet.words[Int($0)]}
            txt(parts.joined(separator:"   ·   "),Rect(x:box.minX+3,y:box.maxY+3,width:box.width-6,height:20),ui(12,.medium),muted)
        }
    }
}
