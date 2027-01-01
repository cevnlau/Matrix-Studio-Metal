import AppKit

extension Studio {
    func verifyCopies()throws {
        guard testing else{throw Issue("仅在隔离测试使用复制检查")}
        let model=Studio(engine)
        try model.start()
        defer{model.resources.stop();model.window.close()}
        try model.testCanvasCopies()
    }

    private func testCanvasCopies()throws {
        let c=canvas
        func paint(){c.needsDisplay=true;window.displayIfNeeded();c.displayIfNeeded()}
        func key(_ ch:String,_ modifier:NSEvent.ModifierFlags){
            let k:UInt16=ch=="c" ? 8:ch=="v" ? 9:53
            let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifier,timestamp:0,windowNumber:window.windowNumber,context:nil,characters:ch,charactersIgnoringModifiers:ch,isARepeat:false,keyCode:k)!
            c.keyDown(with:event)
        }
        func drag(_ a:Pt,_ b:Pt,cancel:Bool=false){
            gesture(.leftMouseDown,a,flags:.option)
            gesture(.leftMouseDragged,b,flags:.option);paint()
            if cancel{key("\u{1b}",[])}
            gesture(.leftMouseUp,b)
        }
        var demo=Sheet.demo(0)
        demo.groups=[TileGroup(id:7,name:"输入组",members:[1,2],tintID:"cyan",margins:GroupMargins(left:20,top:15,right:16,bottom:22))]
        demo.schedule=TrainingSchedule(rounds:3,stepsPerRound:10,completed:5)
        try apply(demo,keep:false,compare:false)
        c.fit();paint()
        let before=sheet,oldLoss=frame.loss,grad=frame.grads[2]
        let group=sheet.groups!.first!,r=c.groupBox(group)
        let header=Pt(x:r.minX+80,y:r.minY+20),tile=Pt(x:80,y:20)
        let dest=Pt(x:header.x+220,y:header.y+48)
        drag(header,dest,cancel:true);paint()
        guard sheet==before,history.isEmpty else{throw Issue("取消拖拷改变项目")}
        gesture(.leftMouseDown,tile,flags:.option);gesture(.leftMouseUp,tile)
        guard sheet==before,history.isEmpty else{throw Issue("Option 点击误复制")}
        let v=c.viewport(sheet.at(1)!).cell(0,0),cell=Pt(x:v.midX,y:v.midY)
        gesture(.leftMouseDown,cell,flags:.option)
        guard case .cell=canvas.drag else{throw Issue("Option 单格手势冲突")}
        gesture(.leftMouseUp,cell)
        drag(header,dest);paint()
        guard sheet.tiles.count==8,sheet.groups?.count==2,sheet.groups?.first==group,
              sheet.groups?.last?.members==[7,8],sheet.groups?.last?.tintID==group.tintID,
              sheet.groups?.last?.margins==group.margins,activeGroup==8,selectedTiles==[7,8],
              abs(sheet.at(7)!.x-220)<0.01,abs(sheet.at(8)!.y-294)<0.01,history.count==1,
              Array(sheet.tiles.prefix(6))==before.tiles,frame.loss==oldLoss,frame.grads[2]==grad,
              sheet.schedule==before.schedule,sheet.lossState==before.lossState else{throw Issue("拖拷组、训练状态或选区异常")}
        undo();paint()
        guard sheet==before,history.isEmpty else{throw Issue("拖拷组无法一次撤销")}
        drag(tile,Pt(x:tile.x+620,y:tile.y+65))
        guard sheet.tiles.count==7,sheet.at(7)?.op == .input,sheet.group(for:7)==nil,
              history.count==1,sheet.at(1)==before.at(1) else{throw Issue("单表拖拷异常")}
        undo();paint()
        selectedTiles=[2,3,4]
        key("c",.control);key("v",.command)
        guard selectedTiles==[7,8,9],sheet.at(8)?.wires==[7,1],sheet.at(9)?.wires==[8],
              sheet.at(7)?.data==before.at(2)?.data,sheet.group(for:7)==nil,
              sheet.at(6)?.wires==[4,5],history.count==1 else{throw Issue("选区内外连线重映射错误")}
        var independentlyEdited=sheet
        independentlyEdited.edit(7){$0.data[0]+=1}
        guard independentlyEdited.at(7)?.data != independentlyEdited.at(2)?.data,
              independentlyEdited.at(2)==before.at(2) else{throw Issue("副本权重未独立")}
        key("v",.control)
        guard sheet.at(11)?.wires==[10,1],sheet.at(12)?.wires==[11],
              sheet.at(10)?.x != sheet.at(7)?.x || sheet.at(10)?.y != sheet.at(7)?.y else{throw Issue("重复粘贴重合")}
        undo();undo();paint()
        guard sheet==before else{throw Issue("多选粘贴撤销失败")}
        selectedTiles=[1,2];key("c",.command);key("v",.control)
        guard sheet.groups==before.groups,selectedTiles==[7,8],selectedGroups.isEmpty else{throw Issue("选中全部成员误复制组")}
        undo()
        selectedTiles=[1,2];activeGroup=group.id;key("c",.command);key("v",.control)
        guard sheet.groups?.last?.members==[7,8],activeGroup==8 else{throw Issue("完整组粘贴错误")}
        undo()
        selectedTiles=Set(sheet.tiles.map(\.id));key("c",.command);key("v",.command)
        guard plan.loss==6,frame.loss==oldLoss,sheet.tiles.count==12,sheet.at(12)?.wires.first == .some(nil) else{throw Issue("复制损失节点影响训练目标")}
        undo()
        selectedTiles=[2,3];c.copyTiles(nil)
        template(1);c.pasteTiles(nil)
        guard sheet.at(11)?.wires==[10,nil],sheet.at(4)?.wires==[2,1] else{throw Issue("跨项目误接输入")}
        print("Copies PASS Cmd/Ctrl C/V, Option drag + cancel, tile/group/multi, independent weights, remap, repeated paste, cross-project, undo and training")
    }
}
