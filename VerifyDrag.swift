import AppKit

extension Studio {
    func verifyDrag() throws {
        guard testing else{throw Issue("浮窗拖动测试需要隔离画布")}
        guard let tile=plan.sequence.first(where:{$0.op == .mat}) else{throw Issue("缺少投影样例")}
        let key=Cell(tile.id,0)
        let saved=sheet
        let loss=frame.loss
        let anchor=Pt(x:canvas.bounds.midX*0.5,y:canvas.bounds.midY)
        let wasVisible=window.isVisible
        if !wasVisible {window.orderBack(nil)}
        window.layoutIfNeeded()
        defer {if !wasVisible {window.orderOut(nil)}}
        let prior=selected
        defer {
            inspecting?.close()
            if let prior {select(prior)} else{clearSelection();updateBadges();refresh()}
        }
        func show() throws -> (DetailPresentation,Detail) {
            peek(key,anchor)
            guard let popup=inspecting,let view=popup.contentViewController?.view.subviews.first as? Detail,let win=view.window else{throw Issue("算式弹窗未打开")}
            win.alphaValue=0
            win.layoutIfNeeded()
            return (popup,view)
        }
        func event(_ kind:NSEvent.EventType,_ window:NSWindow,_ location:Pt)->NSEvent {
            NSEvent.mouseEvent(with:kind,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        let (popup,view)=try show()
        guard let win=view.window,let chart=view.graph else{throw Issue("算式浮窗缺少曲线")}
        let area=view.dragRegion
        guard !view.subviews.contains(where:{$0 is Tool && $0.frame.intersects(area)}) else{throw Issue("标题拖动挡住按钮")}
        let title=Pt(x:area.midX,y:area.midY)
        let start=view.convert(title,to:nil)
        let before=win.convertPoint(toScreen:start)
        let direction:Double=before.x>(win.screen?.visibleFrame.midX ?? 0) ? -1:1
        let zone=chart.chart
        chart.zoom(1.72,at:Pt(x:zone.midX,y:zone.midY))
        let oldX=chart.xmin
        guard view.acceptsFirstMouse(for:event(.leftMouseDown,win,start)) else{throw Issue("标题栏首次按下未响应")}
        view.mouseDown(with:event(.leftMouseDown,win,start))
        _=popup.handle(event(.leftMouseDragged,win,Pt(x:start.x+1,y:start.y-1)))
        _=popup.handle(event(.leftMouseUp,win,start))
        guard popup.floating==nil && popup.isShown else{throw Issue("微移不应使浮窗脱离")}
        view.mouseDown(with:event(.leftMouseDown,win,start))
        _=popup.handle(event(.leftMouseDragged,win,Pt(x:start.x+direction*50,y:start.y-20)))
        guard let panel=popup.floating,panel.parent===window,view.window===panel,chart.window===panel else{throw Issue("标题未带动算式和曲线")}
        let after=panel.convertPoint(toScreen:view.convert(title,to:nil))
        _=popup.handle(event(.leftMouseUp,panel,view.convert(title,to:nil)))
        guard abs(after.x-before.x)>=5,chart.xmin==oldX,sheet==saved,frame.loss==loss,selected==key else{throw Issue("移动浮窗改变模型、选中格或曲线")}
        let screen=panel.screen?.visibleFrame ?? panel.frame
        let edge=before.x>screen.midX ? screen.minX+1:screen.maxX-1
        view.mouseDown(with:event(.leftMouseDown,panel,view.convert(title,to:nil)))
        _=popup.handle(event(.leftMouseDragged,panel,panel.convertPoint(fromScreen:Pt(x:edge,y:screen.maxY-1))))
        _=popup.handle(event(.leftMouseUp,panel,view.convert(title,to:nil)))
        guard screen.insetBy(dx:-1,dy:-1).contains(panel.frame) else{throw Issue("浮窗标题移出屏幕")}
        let spot=view.list.cards(0)[0]
        view.hoverAt(view.list.convert(Pt(x:spot.0.midX,y:spot.0.midY),to:view))
        guard canvas.hoveredSource != nil,canvas.hoveredSource==spot.1.ref else{throw Issue("拖动后小表悬停失效")}
        let esc=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
        guard popup.handle(esc),!popup.isShown,canvas.hoveredSource==nil,panel.parent==nil,selected==key else{throw Issue("Esc 未复位浮窗")}
        let (next,v)=try show()
        guard let w=v.window else{throw Issue("浮窗未复开")}
        let here=v.convert(title,to:nil)
        v.mouseDown(with:event(.leftMouseDown,w,here))
        _=next.handle(event(.leftMouseDragged,w,Pt(x:here.x+30,y:here.y)))
        _=next.handle(event(.leftMouseUp,window,.zero))
        guard next.floating != nil,!next.handle(event(.leftMouseDown,window,.zero)),!next.isShown else{throw Issue("点击外部未关闭浮窗")}
        print("Detail drag PASS title, threshold, graph state, screen bounds, hover, Esc and outside click")
    }
}
