import AppKit

extension Studio {
    func verifyStudio()throws{
        template(0)
        let demo=sheet
        let editor=TableEditor(self,demo.at(3)!)
        editor.role.selectItem(at:editor.opList.firstIndex(of:.formula)!)
        editor.reload();editor.rowNames.stringValue="甲，乙，丙";editor.colNames.stringValue="初, 终"
        let plus=editor.portToggle.frame
        guard !plus.intersects(editor.custom.convert(editor.presets.frame,to:editor)),!plus.intersects(editor.inputs.convert(editor.ports[1].frame,to:editor)) else{throw Issue("来源控件重叠")}
        editor.portToggle.hit()
        guard editor.ports.allSatisfy({!$0.isHidden}) else{throw Issue("未展开全部来源选项")}
        let projected=try editor.candidate()
        guard projected.wires==[2,1],row(projected,1)=="乙",column(projected,1)=="终" else{throw Issue("自由表格设置失败")}
        var sh=demo
        sh.edit(3){$0=projected}
        let cellLink=TableEditor(self,demo.at(1)!)
        try cellLink.mapCell(Cell(2,0),to:Cell(1,3))
        let linked=try cellLink.candidate()
        var wired=demo;wired.edit(1){$0=linked}
        let changed=try engine.run(wired,wired.plan()).1
        var expectedInputs=frame.values[1]!
        expectedInputs[3]=frame.values[2]![0]
        guard changed.values[1]==expectedInputs else{throw Issue("单格接线损坏了原有数据")}
        let q=try sh.plan()
        let f=try engine.run(sh,q).1
        guard abs(f.loss!-frame.loss!)<1e-6 else{throw Issue("投影损失偏差")}
        for id in [1,2,3,4]{
            guard zip(f.grads[id]!,frame.grads[id]!).allSatisfy({abs($0-$1)<1e-5}) else{throw Issue("自定义梯度偏差")}
        }
        editor.single.1.string="[2,1] = tanh(A[1,1] * A[1,1] + B[2,1] / 2)"
        let specific=try editor.candidate()
        let many=TableEditor(self,projected)
        many.fx.stringValue="relu(A[i,1]) + B[1,j] - C[1,j] + D[2,1] / 4 + sqrt(exp(E[1,j])) + log(exp(F[2,j])) + silu(G[3,j]) + H[1,j]"
        for n in 0..<8{many.ports[n].selectItem(withTag:n==0 ? 2:1)}
        let broad=try many.candidate()
        var test=demo;test.edit(3){$0=broad}
        let bp=try test.plan()
        let broadResult=try engine.run(test,bp).1
        let resultValue=bp.programs[3]!.evaluate(0){Double(broadResult.values[$0.id]![$0.i])}.last!
        guard abs(resultValue-Double(broadResult.values[3]![0]))<1e-5 else{throw Issue("八端口计算错误")}
        var dummy=demo
        dummy.edit(3){$0=projected;$0.expression="0.25";$0.wires=[];$0.bindings=[]}
        let constPlan=try dummy.plan(),constFrame=try engine.run(dummy,constPlan).1
        guard constFrame.values[3]![0]==0.25,!constPlan.ready else{throw Issue("常数公式错误")}
        sh.edit(3){$0=specific}
        let prep=try sh.plan(),fresh=try engine.run(sh,prep).1
        for id in [1,2] {
            for j in sh.at(id)!.data.indices{
                func loss(_ delta:Float)throws->Float{
                    var v=sh;v.edit(id){$0.data[j]+=delta}
                    return try engine.run(v,prep).1.loss!
                }
                let grad=try (loss(0.002)-loss(-0.002))/0.004
                guard abs(grad-fresh.grads[id]![j])<0.00015 else{throw Issue("梯度检查失败 \(id) \(j)")}
            }
        }
        let next=try engine.run(sh,prep,previous:fresh)
        guard next.0.at(2)!.data != sh.at(2)!.data,next.1.loss!<fresh.loss! else{throw Issue("公式训练错误")}
        let restored=try JSONDecoder().decode(Sheet.self,from:JSONEncoder().encode(next.0))
        let restoredFrame=try engine.run(restored,restored.plan()).1
        guard next.0==restored,next.1.values==restoredFrame.values else{throw Issue("存档恢复失败")}
        let subsequent=try engine.run(restored,restored.plan(),previous:restoredFrame)
        let expected=try engine.run(next.0,prep,previous:next.1)
        guard subsequent.0==expected.0 else{throw Issue("续训失败")}
        try apply(sh)
        select(Cell(3,2))
        guard parents==[Cell(2,0),Cell(1,2)] else{throw Issue("单格引用异常")}
        for bad in ["A[0,j]","A[i,20]","sum(A[i,j])","tanh(","A[k,1]","sum(A[k,j]*B[k,j])","Q[1,1]"]{
            var invalid=sh;invalid.edit(3){$0.expression=bad}
            if (try? invalid.plan()) != nil {throw Issue("无效公式被接受 "+bad)}
        }
        let calc=Computation(self,Cell(3,2))
        guard abs(calc.evaluate(Cell(2,0),0.73)-tanh(0.73*0.73+Double(fresh.values[1]![2])/2))<1e-6 else{throw Issue("预览重复引用错误")}
        print("Free tables: matrix, override, repeated cells, numeric gradients, reverse without source, resume, invalid rules PASS")
        for sample in [demo,Sheet.demo(1),Sheet.demo(2),sh]{
            try apply(sample)
            for t in plan.sequence where !t.op.root {
                let d=plan.shapes[t.id]!
                for i in 0..<d.count where t.op != .causal || i/d.c<=i%d.c {
                    let model=Computation(self,Cell(t.id,i))
                    for ref in sources(model.cell).prefix(4){
                        let value=model.evaluate(ref,model.v(ref))
                        guard abs(value-model.total)<0.00005 else{throw Issue("曲线偏差 \(t.name) \(i)")}
                    }
                }
            }
        }
        try apply(demo)
        select(Cell(2,6))
        let detail=Detail(self,Cell(2,6))
        guard detail.model.cell==Cell(3,4),detail.model.count==3,let curve=detail.graph else{throw Issue("权重用途未定位")}
        curve.preview(-1.25)
        let ref=Cell(2,6)
        let y=detail.model.total+(-1.25-detail.model.v(ref))*Double(frame.values[1]![0])
        guard abs(Double(curve.readout.y)-y)<0.00001,sheet==demo else{throw Issue("曲线改变了模型")}
        curve.reset();precondition(curve.probe==nil)
        detail.which=1;detail.reload();precondition(detail.model.cell==Cell(3,5))
        detail.jump(Cell(1,1));precondition(selected==Cell(1,1))
        print("Direct operands, weight usage, curve reset and navigation PASS")
        let c=canvas
        modify{$0.edit(4){$0.x=855;$0.y=424};$0.edit(5){$0.x=1345};$0.edit(6){$0.x=1345;$0.y=424}}
        c.fit();window.displayIfNeeded();c.displayIfNeeded()
        let source=c.pin(sheet.at(3)!,-1),target=c.pin(sheet.at(4)!,0)
        guard source.x==target.x,source.y==226,target.y==424 else{throw Issue("错位端口未直连")}
        let middle=Pt(x:source.x,y:325)
        guard c.wire(at:middle)?.0==Cell(4,0) else{throw Issue("线段命中异常")}
        let point=c.convert(c.screen(Rect(origin:middle,size:.zero)).origin,to:nil)
        let hover=NSEvent.mouseEvent(with:.mouseMoved,location:point,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:0,pressure:0)!
        c.mouseMoved(with:hover)
        gesture(.leftMouseDown,middle);gesture(.leftMouseUp,middle)
        guard sheet.at(4)!.wires[0]==3,plan.ready else{throw Issue("单击误断连线")}
        let menu=c.wireMenu(Cell(4,0))
        guard let disconnect=menu.item(withTitle:"断开此连线") as? MenuItem else{throw Issue("缺少断开菜单")}
        disconnect.runBlock()
        guard sheet.at(4)!.wires[0]==nil,!plan.ready else{throw Issue("菜单断开失败")}
        undo();guard plan.ready,sheet.at(4)!.wires[0]==3 else{throw Issue("断开撤销失败")}
        let box=Rect(x:100,y:70,width:80,height:180)
        let wire=WireLayout.detour(Socket(point:Pt(x:0,y:120),normal:Pt(x:1,y:0)),Socket(point:Pt(x:270,y:120),normal:Pt(x:-1,y:0)),[box])
        guard let flat=wire?.flattened else{throw Issue("未找到避让路径")}
        var last=Pt(x:0,y:120)
        for j in 0..<flat.elementCount{
            var points=[Pt](repeating:.zero,count:3)
            _=flat.element(at:j,associatedPoints:&points)
            guard !WireLayout.blocked(last,points[0],box) else{throw Issue("连线穿过遮挡表格")}
            last=points[0]
        }
        print("Offset ports, safe click, context disconnect, undo, obstacle routing PASS")
        template(0)
    }
}
