import AppKit

extension Canvas {
    func addModelCommands(_ id:Int,to menu:NSMenu){
        guard let graph=model,let viewer=s.root.studio.assistant.viewer else{return}
        menu.addItem(.separator())
        if let k=s.selected,k.id==id,graph.count(id)>0 {
            menu.act("编辑所选权重…",symbol:"pencil"){viewer.editWeight(k)}
        }
        if let output=graph.outputAnalysis,id==output.probabilityID || id==output.scoreID {
            menu.act("用输出新建可编辑工程…",symbol:"square.on.square"){self.makeModelProject()}
        }
        let ids=s.selectedTiles.contains(id) ? s.selectedTiles.sorted():[id]
        menu.act("用可见数据新建工程…",symbol:"tablecells"){self.makeModelProject(ids)}
        menu.items.last?.toolTip="复制选中表格各自可见的原始行列，在新工程中编辑公式和连线"
    }

    func makeModelProject(_ ids:[Int]?=nil){
        guard let graph=model else{return}
        let host=s.root.studio
        guard host.assistant.viewer?.job==nil else{host.root.notice.show("请等待推理完成或先停止生成",model:graph);return}
        do{
            let snapshot=try ids.map{try graph.editableCells($0)} ?? graph.editableOutput()
            try host.createProject(snapshot)
        }catch is CancellationError{return}
        catch{host.root.notice.show(error.localizedDescription,model:graph)}
    }
}

extension ModelGraph {
    // Bound the snapshot before reading any tensors. Flipping a table never
    // changes the original tensor coordinates used in formulas or weight edits.
    func editableCells(_ ids:[Int])throws->Sheet {
        guard let s=session,!ids.isEmpty,ids.count<=32 else{throw Issue("一次请选择 1 至 32 张表格")}
        var tiles=[Tile]()
        for id in ids {
            guard let t=s.sheet.at(id),let shape=s.plan.shapes[id],!t.folded else{throw Issue("请先展开选中的表格")}
            let v=s.canvas.viewport(t)
            let rows=t.axesFlipped==true ? v.columns:v.rows
            let cols=t.axesFlipped==true ? v.rows:v.columns
            guard !rows.isEmpty,!cols.isEmpty else{throw Issue("没有可见的单元格")}
            var data=[Float]()
            for row in rows {
                for col in cols {
                    guard let x=value(Cell(id,row*shape.c+col)),x.isFinite else{
                        throw Issue(t.name+" 的可见数据不完整，请确认数值已载入")
                    }
                    data.append(x)
                }
            }
            let source=tiles.count+1,y=Double(tiles.count/2)*420+56
            var a=Tile(source,count(id)>0 ? .weight:.input,String(t.name.prefix(48)),48,y,[],rows.count,cols.count,data)
            a.rowNames=rows.map{i in t.rowNames.flatMap{$0.indices.contains(i) ? $0[i]:nil} ?? "行 \(i+1)"}
            a.columnNames=cols.map{i in t.columnNames.flatMap{$0.indices.contains(i) ? $0[i]:nil} ?? "列 \(i+1)"}
            var b=Tile(source+1,.formula,"自定义计算 \(source/2+1)",824,y,[source],rows.count,cols.count)
            b.expression="A[i,j]";b.bindings=["A"]
            b.rowNames=a.rowNames;b.columnNames=a.columnNames
            for var tile in [a,b]{tile.viewW=632;tile.viewH=316;tiles.append(tile)}
        }
        let sheet=Sheet(title:"模型可见数据",tiles:tiles)
        _=try sheet.plan()
        return sheet
    }
}
