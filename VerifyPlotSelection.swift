import AppKit

extension Studio {
    func verifyPlotSelection()throws {
        guard testing else{throw Issue("仅供隔离窗口使用")}
        let c=canvas
        var doc=Sheet.demo(0)
        let g=TileGroup(id:5,name:"输入与权重",members:[1,2])
        let heat=TablePlot(kind:.heat,sources:[2],x:1690,y:0)
        let line=TablePlot(kind:.line,sources:[3,5],x:1690,y:370)
        doc.groups=[g];doc.plots=[heat,line]
        try apply(doc,keep:false,compare:false)
        history=[];historyIDs=[];future=[];futureIDs=[]
        func paint(){c.needsDisplay=true;window.displayIfNeeded();c.displayIfNeeded()}
        func gesturePair(_ a:Pt,_ b:Pt?=nil,_ flags:NSEvent.ModifierFlags=[]) {
            gesture(.leftMouseDown,a,flags:flags)
            if let b {gesture(.leftMouseDragged,b,flags:flags)}
            gesture(.leftMouseUp,b ?? a,flags:flags);paint()
        }
        func key(_ text:String,_ code:UInt16,_ flags:NSEvent.ModifierFlags=[]) {
            let e=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,
                windowNumber:window.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
            c.keyDown(with:e);paint()
        }
        let ids:Set<UUID>=[heat.id,line.id],tables=Set(doc.tiles.map(\.id))
        let h=Pt(x:heat.x+160,y:18),l=Pt(x:line.x+160,y:388)
        let base=sheet,values=frame.values,grads=frame.grads
        c.fit();paint()
        guard case .plot(_,.move)=c.hit(h) else{throw Issue("图表头命中")}
        gesturePair(h)
        guard selectedPlots==[heat.id],selectedTiles.isEmpty else{throw Issue("图表选中未保持")}
        gesturePair(l,nil,.shift)
        guard selectedPlots==ids else{throw Issue("图表加选")}
        gesturePair(h,nil,.shift)
        guard selectedPlots==[line.id] else{throw Issue("图表减选")}
        gesturePair(Pt(x:2210,y:690),Pt(x:1620,y:-19))
        guard selectedPlots==ids,selectedTiles.isEmpty,frame.grads==grads,sheet==base,history.isEmpty else{throw Issue("反向框选多图")}
        gesturePair(l,Pt(x:l.x+26,y:l.y+19))
        guard selectedPlots==ids,abs(sheet.plots![0].x-heat.x-26)<0.001,
              abs(sheet.plots![1].y-line.y-19)<0.001,history.count==1,sheet.tiles==base.tiles else{throw Issue("多图移动或历史异常")}
        undo();paint()
        let tile=Pt(x:1160,y:20)
        gesturePair(Pt(x:1070,y:-18),Pt(x:1750,y:140))
        guard selectedPlots==[heat.id],selectedTiles==[5] else{throw Issue("混合框选")}
        gesturePair(tile,Pt(x:tile.x+17,y:tile.y+22))
        guard abs(sheet.plots![0].x-heat.x-17)<0.001,abs(sheet.at(5)!.y-22)<0.001,
              selectedPlots==[heat.id],selectedTiles==[5],sheet.plots![1]==line else{throw Issue("从表头拖图表混选")}
        undo();paint()
        gesturePair(h)
        gesturePair(tile,nil,.shift)
        guard selectedTiles==[5],selectedPlots==[heat.id] else{throw Issue("表格加选保留图表")}
        gesture(.leftMouseDown,h);gesture(.leftMouseDragged,Pt(x:h.x+38,y:h.y+17));paint()
        guard abs(c.visiblePlot(heat).x-heat.x-38)<0.001,abs(sheet.at(5)!.y-17)<0.001 else{throw Issue("拖动预览不同步")}
        key("\u{1b}",53);gesture(.leftMouseUp,h);paint()
        guard sheet==base,history.isEmpty else{throw Issue("取消混合移动")}
        key("a",0,.command)
        guard selectedTiles==tables,selectedGroups==[5],selectedPlots==ids,sheet==base else{throw Issue("Command 全选")}
        key("\u{1b}",53)
        guard selectedTiles.isEmpty,selectedGroups.isEmpty,selectedPlots.isEmpty else{throw Issue("清除全选")}
        key("\u{01}",0,.control)
        guard selectedTiles==tables,selectedGroups==[5],selectedPlots==ids else{throw Issue("Control 全选")}
        gesturePair(h,Pt(x:h.x+45,y:h.y+43))
        guard selectedPlots==ids,selectedTiles==tables,selectedGroups==[5],sheet.groups==base.groups,
              abs(sheet.plots![1].y-line.y-43)<0.001,abs(sheet.at(1)!.x-45)<0.001,frame.values==values,
              frame.grads==grads,try MSMArchive.decode(MSMArchive.encode(sheet))==sheet else{throw Issue("图表拖动全选或存档")}
        undo();paint()
        let action=NSSelectorFromString("selectAll:")
        guard NSApp.sendAction(action,to:c,from:nil),selectedPlots==ids,selectedTiles==tables else{throw Issue("菜单全选命令")}
        gesturePair(l)
        guard selectedPlots==[line.id],selectedTiles.isEmpty,selectedGroups.isEmpty else{throw Issue("图表单击收窄")}
        key("c",8,.command);key("v",9,.command)
        guard sheet.plots?.count==3,selectedPlots==[sheet.plots!.last!.id],sheet.plots!.last!.sources==[3,5],
              sheet.tiles==base.tiles,frame.values==values else{throw Issue("单独复制图表")}
        undo();paint()
        gesturePair(h,Pt(x:h.x+38,y:h.y+42),.option)
        guard sheet.plots?.count==3,sheet.plots![0]==heat,sheet.plots![2].sources==heat.sources,
              abs(sheet.plots![2].x-heat.x-38)<0.001 else{throw Issue("Option 图表拖拷")}
        undo();paint()
        key("a",0,.command);key("c",8,.command);key("v",9,.command)
        guard selectedPlots.count==2,selectedTiles.count==6,sheet.plots?.count==4,
              sheet.plots?[2].sources==[8],sheet.plots?[3].sources==[9,11],sheet.groups?.count==2 else{throw Issue("全选复制来源重映射")}
        undo();paint()
        gesturePair(h)
        key("\u{7F}",51)
        guard sheet.plots==[line],sheet.tiles==base.tiles,history.count==1 else{throw Issue("只删除所选图表")}
        undo();paint()
        key("a",0,.command);key("\u{7F}",51)
        guard sheet.tiles.isEmpty,sheet.plots==nil,sheet.groups==nil else{throw Issue("全部对象删除")}
        undo();paint()
        let field=NSTextView(frame:Rect(x:0,y:0,width:200,height:50))
        field.string="文本选择";field.setSelectedRange(NSRange(location:1,length:0))
        guard NSApp.sendAction(action,to:field,from:nil),field.selectedRange().length==4,
              selectedPlots.isEmpty,selectedTiles.isEmpty,sheet==base,frame.values==values,frame.grads==grads else{throw Issue("编辑器与画布选择隔离")}
        print("Plot selection PASS: click, Shift, reverse and mixed marquee, Ctrl+A, Cmd+A, responder, editor, dragging from table/plot, undo, Escape, copy, Option, delete, archive, values and gradients")
    }
}
