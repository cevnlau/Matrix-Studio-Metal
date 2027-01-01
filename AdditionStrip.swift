import AppKit

// A row (or a column) summed in source order. Only fold the exact left-to-right
// addition emitted by Program. Parenthesized right branches keep their own steps.
struct AdditionStrip {
    let cells:[Cell]
    let across:Bool
    let columns:Int
    let subtotals:[Float]
    var rows:Int {(cells.count+columns-1)/columns}

    init?(_ model:Computation,studio:Studio,width:CGFloat) {
        guard let code=model.code else{return nil}
        let span=code.range(model.cell.i)
        guard span.count>=3,span.count%2==1,code.ops[span.lowerBound].x==MathOp.source.rawValue else{return nil}
        let first=code.source(code.ops[span.lowerBound])
        guard let shape=studio.plan.shapes[first.id],!studio.plan.ids.contains(first.id) else{return nil}
        var refs=[first],sameRow=true,sameColumn=true
        for i in stride(from:span.lowerBound+2,to:span.upperBound,by:2) {
            let add=code.ops[i],term=code.ops[i-1]
            guard add.x==MathOp.plus.rawValue,Int(add.y)==i-2,Int(add.z)==i-1,
                  term.x==MathOp.source.rawValue else{return nil}
            let k=code.source(term)
            guard k.id==first.id else{return nil}
            sameRow = sameRow && k.i/shape.c==first.i/shape.c
            sameColumn = sameColumn && k.i%shape.c==first.i%shape.c
            guard sameRow || sameColumn else{return nil}
            refs.append(k)
        }
        // Leave room for a signed scientific-notation value, even on a narrow panel.
        let capacity=max(1,min(4,Int((width-172)/110)))
        let lines=(refs.count+capacity-1)/capacity
        cells=refs;across=sameRow;columns=(refs.count+lines-1)/lines
        var partial=[Float]()
        if lines>1 {
            var value:Float=0
            for j in refs.indices {
                value += Float(model.v(refs[j]))
                if (j+1)%columns==0 {partial.append(value)}
            }
        }
        subtotals=partial
    }
    func range(_ row:Int)->Range<Int>{
        let start=row*columns
        return start..<min(start+columns,cells.count)
    }
}

extension EquationList {
    func sourceBoxes(_ strip:AdditionStrip,_ row:Int)->[(Rect,Operand)] {
        let gap:CGFloat=20,axis:CGFloat=68
        let count=strip.range(row).count
        let width=floor((bounds.width-axis-122-gap*CGFloat(count-1))/CGFloat(count))
        return strip.range(row).enumerated().map{ slot,i in
            (Rect(x:axis+CGFloat(slot)*(width+gap),y:CGFloat(row)*strideY+24,width:width,height:45),Operand(strip.cells[i]))
        }
    }
    func drawAddition(_ strip:AdditionStrip,_ row:Int) {
        let refs=strip.range(row),source=strip.cells[refs.lowerBound]
        guard let t=s.sheet.at(source.id),let shape=s.plan.shapes[t.id] else{return}
        let rects=sourceBoxes(strip,row),y=CGFloat(row)*strideY+2
        let first=rects[0].0,end=rects[rects.count-1].0.maxX
        let outer=Rect(x:2,y:y,width:end,height:69)
        let shared=strip.across ? s.row(t,source.i/shape.c):s.column(t,source.i%shape.c)
        let kind=t.op == .weight ? "权重":t.op == .target ? "目标":t.op.loss ? "损失":"分量"
        let header=color(0x3b3b3b)
        roundBox(outer,7,Chrome.background)
        let title=Rect(x:4,y:y+1,width:end-4,height:20)
        roundBox(title,5,color(0x303030))
        txt(s.sheet.displayName(t),title.insetBy(dx:7,dy:0),ui(11,.semibold),white)
        let axis=Rect(x:4,y:first.minY,width:first.minX-6,height:21.5)
        let axisValue=axis.offsetBy(dx:0,dy:23.5)
        roundBox(axis,4,header);roundBox(axisValue,4,header)
        txt(kind,axis,ui(11,.semibold),muted,.center)
        txt(shared,axisValue.insetBy(dx:2,dy:0),ui(11,.semibold),white,.center)
        for (slot,pair) in rects.enumerated() {
            let box=pair.0,k=strip.cells[refs.lowerBound+slot]
            let caption=strip.across ? s.column(t,k.i%shape.c):s.row(t,k.i/shape.c)
            let top=Rect(x:box.minX,y:box.minY,width:box.width,height:21.5)
            let bottom=top.offsetBy(dx:0,dy:23.5)
            let hot=s.canvas.hoveredSource==k,selected=variable==k
            let (fill,ink)=paint(s.showChange ? s.changes[k.id]?[k.i]:nil,peak:s.peaks[k.id] ?? 0,
                                 grad:s.frame.gradient(k.id,k.i),heat:s.heat)
            roundBox(top,4,hot ? Chrome.action:selected ? Chrome.pausedAction:header)
            txt(caption,top.insetBy(dx:3,dy:0),ui(11,.semibold),hot || selected ? white:muted,.center)
            roundBox(bottom,4,fill)
            if hot || selected || t.op == .weight {
                roundBox(bottom.insetBy(dx:0.65,dy:0.65),3,.clear,hot || selected ? .white:Chrome.keyline,hot ? 2:1.2)
            }
            txt(precise(model.v(k)),bottom,mono(11,true),ink,.center)
            if slot>0 {
                txt("+",Rect(x:box.minX-20,y:bottom.minY,width:20,height:bottom.height),ui(14,.semibold),muted,.center)
            }
        }
        let last=refs.upperBound==strip.cells.count
        let result=last ? model.total:Double(strip.subtotals[row])
        let label=Rect(x:end+22,y:first.minY,width:98,height:21.5)
        let number=label.offsetBy(dx:0,dy:23.5)
        txt(last ? "合计":"累计",label,ui(11,.medium),muted,.center)
        txt(row==0 ? "=":"Σ",Rect(x:end+2,y:number.minY,width:20,height:number.height),ui(13,.semibold),muted,.center)
        let resultText=precise(result)
        let font=metricWidth(resultText,mono(12,true))<=number.width ? mono(12,true):mono(10,true)
        metricText(resultText,number,font,last ? white:muted,.center)
        if !last {
            txt("+",Rect(x:first.midX-10,y:y+66,width:20,height:15),ui(12,.semibold),Chrome.link,.center)
        }
    }
}
