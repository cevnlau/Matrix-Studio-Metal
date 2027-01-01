import AppKit

extension Studio {
    func verifyGroupMovement()throws {
        guard let g=sheet.group(for:1) else{throw Issue("编组测试缺失")}
        let before=sheet,values=frame.values,grads=frame.grads
        let c=canvas,base=c.groupBox(g)
        func paint(){c.needsDisplay=true;window.displayIfNeeded();c.displayIfNeeded()}
        func press(_ p:Pt){gesture(.leftMouseDown,p);gesture(.leftMouseUp,p)}
        func move(_ p:Pt,_ x:CGFloat,_ y:CGFloat){
            let dest=Pt(x:p.x+x,y:p.y+y)
            gesture(.leftMouseDown,p);gesture(.leftMouseDragged,dest);gesture(.leftMouseUp,dest)
        }
        let title=Pt(x:base.minX+100,y:base.minY+19)
        paint();press(title);paint()
        let handles=c.hits.compactMap{rect,hit -> (Pt,Int,Int)? in
            if case .resize(_,let x,let y)=hit{return (Pt(x:rect.midX,y:rect.midY),x,y)}
            return nil
        }
        guard handles.count==8 else{throw Issue("控制点缺失")}
        for (point,x,y) in handles {
            move(point,Double(x)*20,Double(y)*20);paint()
            let size=c.groupBox(sheet.groups![0])
            guard abs(size.width-base.width-Double(abs(x)*20))<0.01,
                  abs(size.height-base.height-Double(abs(y)*20))<0.01 else{throw Issue("控制点方向错误")}
            let menu=NSMenu();c.groupActions(menu,ids:Set(g.members))
            guard let action=menu.item(withTitle:"恢复自动贴合") as? MenuItem else{throw Issue("缺少贴合")}
            action.runBlock();paint()
            guard sheet==before else{throw Issue("贴合失败")}
        }
        let corner=Pt(x:base.maxX-6,y:base.maxY-6)
        guard case .resize=c.hit(corner) else{throw Issue("缩放柄未显示")}
        move(corner,32,52);paint()
        let larger=c.groupBox(sheet.groups!.first!)
        guard abs(larger.width-base.width-32)<0.01,abs(larger.height-base.height-52)<0.01,
              sheet.tiles==before.tiles else{throw Issue("编组尺寸异常")}
        let path=URL(fileURLWithPath:"qa/groupResize.msm")
        try MSMArchive.write(sheet,to:path)
        guard try MSMArchive.read(path)==sheet else{throw Issue("组尺寸保存异常")}
        move(Pt(x:larger.maxX-6,y:larger.maxY-6),-72,-92)
        guard sheet==before else{throw Issue("最小尺寸限制失败")}
        undo();undo();paint()
        let t=Pt(x:86,y:20)
        press(t)
        guard selectedTiles==[1],focus==1,activeGroup==nil else{throw Issue("点击成员误选组")}
        move(t,16,12);paint()
        guard sheet.group(for:1)?.id==g.id,sheet.at(2)==before.at(2),sheet.at(1)!.x>15 else{throw Issue("组内移动")}
        undo();paint()
        move(t,0,570);paint()
        guard sheet.group(for:1)==nil,sheet.group(for:2)?.id==g.id else{throw Issue("成员移出")}
        try sheet.check()
        move(Pt(x:t.x,y:t.y+570),0,-570);paint()
        guard sheet.group(for:1)?.id==g.id,sheet.group(for:2)?.id==g.id else{throw Issue("成员拖入")}
        undo();undo()
        guard sheet==before,makeGroup("目的组",ids:[3,4]) else{throw Issue("移动撤销")}
        paint()
        move(t,548,40)
        guard sheet.group(for:1)?.id==sheet.group(for:3)?.id,sheet.group(for:1)?.id != g.id,
              sheet.group(for:2)?.id==g.id else{throw Issue("跨组")}
        undo();undo();paint()
        guard sheet==before,frame.values==values,frame.grads==grads else{throw Issue("跨组撤销")}
        print("Group frames PASS: 8 handles, auto-fit, resize, clamp, save, tile selection, internal move, out, in, regroup and undo")
    }
}

extension Studio {
    func verifyMemberSelection()throws {
        let c=canvas
        func paint(){c.needsDisplay=true;window.displayIfNeeded();c.displayIfNeeded()}
        func drag(_ a:Pt,_ b:Pt,_ flags:NSEvent.ModifierFlags=[]) {
            gesture(.leftMouseDown,a,flags:flags);gesture(.leftMouseDragged,b,flags:flags);gesture(.leftMouseUp,b,flags:flags);paint()
        }
        func same(_ a:Rect,_ b:Rect)->Bool {
            abs(a.minX-b.minX)<0.001 && abs(a.minY-b.minY)<0.001 &&
                abs(a.width-b.width)<0.001 && abs(a.height-b.height)<0.001
        }
        var demo=Sheet.demo(0)
        let pad=GroupMargins(left:42,top:28,right:40,bottom:54)
        demo.groups=[TileGroup(id:7,name:"输入与投影",members:[1,2],tintID:"cyan",margins:pad)]
        try apply(demo,keep:false,compare:false)
        c.fit();paint()
        let original=sheet,values=frame.values,grads=frame.grads
        let box=c.groupBox(sheet.groups![0]),head=Pt(x:86,y:18)
        func rectangle()->Rect {c.groupBox(sheet.groups![0])}
        let a=Pt(x:-18,y:-10),b=Pt(x:box.maxX-7,y:box.maxY-6)
        drag(a,b)
        func checkCards()throws{
            let m=NSMenu();c.groupActions(m,ids:selectedTiles)
            guard selectedTiles==[1,2],activeGroup==nil,selectedGroups.isEmpty,
                  m.item(withTitle:"取消编组")==nil,CanvasFragment(c,selectedTiles)?.groups.isEmpty==true,
                  !c.hits.contains(where:{if case .resize=$0.1{return true};return false})
            else{throw Issue("仅框选全部成员时误选组")}
        }
        try checkCards()
        drag(b,Pt(x:box.minX-15,y:box.minY-14))
        try checkCards()
        drag(head,Pt(x:head.x+21,y:head.y+31))
        guard same(rectangle(),box),abs(sheet.at(2)!.y-277)<0.001,abs(sheet.at(1)!.x-21)<0.001 else{throw Issue("组内全选移动导致组框变化")}
        try checkCards()
        undo();paint()
        drag(a,b)
        drag(head,Pt(x:head.x+98,y:head.y+102))
        guard same(rectangle(),box),abs(sheet.at(1)!.x-40)<0.01,abs(sheet.at(2)!.y-300)<0.01,
              abs(sheet.at(2)!.y-sheet.at(1)!.y-246)<0.001 else{throw Issue("多表贴边未保持位置")}
        undo();paint()
        drag(head,Pt(x:box.minX+4,y:head.y))
        guard same(rectangle(),box),abs(sheet.at(1)!.x+42)<0.01 else{throw Issue("单表贴边改变了组框")}
        undo();paint()
        drag(a,b)
        let out=Pt(x:head.x-620,y:head.y)
        gesture(.leftMouseDown,head);gesture(.leftMouseDragged,out);paint()
        guard same(rectangle(),box),sheet.groups==original.groups else{throw Issue("多表移出时底板跟随了指针")}
        gesture(.leftMouseUp,out);paint()
        guard sheet.groups==nil,selectedTiles==[1,2],abs(sheet.at(2)!.x+620)<0.001 else{throw Issue("移出最后两张表失败")}
        undo();paint()
        guard sheet==original else{throw Issue("全部成员拖出后撤销失败")}
        demo.groups![0].members.append(3)
        try apply(demo,keep:false,compare:false)
        c.fit();paint()
        let start=sheet,source=rectangle()
        drag(a,Pt(x:62,y:82));drag(Pt(x:-12,y:225),Pt(x:72,y:283),.shift)
        try checkCards()
        drag(head,out)
        guard same(rectangle(),source),sheet.group(for:1)==nil,sheet.group(for:2)==nil,
              sheet.groups![0].members==[3],sheet.parameterCount(in:sheet.groups![0])==0,
              sheet.at(3)==start.at(3),frame.values==values,frame.grads==grads,
              sheet.tiles.map(\.wires)==start.tiles.map(\.wires) else{throw Issue("多表移出改变了剩余组或计算")}
        let removed=sheet
        guard try MSMArchive.decode(MSMArchive.encode(sheet))==removed else{throw Issue("多表移出后存档不一致")}
        drag(out,head)
        guard same(rectangle(),source),Set(sheet.groups![0].members)==[1,2,3],
              sheet.parameterCount(in:sheet.groups![0])==15 else{throw Issue("多表拖回")}
        undo();guard sheet==removed else{throw Issue("批量拖回撤销失败")}
        undo();guard sheet==start else{throw Issue("批量移出撤销失败")}
        undo(true);guard sheet==removed else{throw Issue("批量移出重做失败")}
        undo()
        demo.groups!.append(TileGroup(id:8,name:"目标",members:[5,6],margins:pad))
        try apply(demo,keep:false,compare:false)
        c.fit();paint()
        let prior=sheet
        drag(a,b)
        drag(head,Pt(x:1190,y:22))
        guard same(rectangle(),source),sheet.group(for:1)?.id==8,sheet.group(for:2)?.id==8,
              sheet.group(for:3)?.id==7,selectedGroups.isEmpty else{throw Issue("批量换组错误")}
        undo();guard sheet==prior else{throw Issue("批量换组撤销")}
        print("Member selection PASS: all cards without frame, reverse across title, Shift, stable group bounds, shared edge correction, full/partial detach, return, transfer, archive, weights, wires, undo and redo")
    }
}
