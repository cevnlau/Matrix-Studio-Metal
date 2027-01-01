import AppKit

extension Studio {
    func verifyViewport()throws{
        let b=canvas
        func draw(){b.needsDisplay=true;window.displayIfNeeded();b.displayIfNeeded()}
        func middle(_ r:Rect)->Pt{Pt(x:r.midX,y:r.midY)}
        func click(_ p:Pt){gesture(.leftMouseDown,p);gesture(.leftMouseUp,p);draw()}
        func move(_ a:Pt,_ z:Pt){gesture(.leftMouseDown,a);gesture(.leftMouseDragged,z);draw();gesture(.leftMouseUp,z);draw()}
        let demo=try MSMArchive.read(URL(fileURLWithPath:"Examples/DeepSeek-V3-双层训练.msm"))
        try apply(demo,compare:false);chooseMode(.change);b.resetView()
        guard root.legendValues.map(\.0)==["增","减","不变"],changes.isEmpty,
              root.canvas.frame.maxY==root.bounds.maxY,root.help.hitTest(.zero)==nil,root.legend.hitTest(.zero)==nil else{throw Issue("观察图例与浮栏")}
        let map=root.navigator
        root.layoutSubtreeIfNeeded();draw()
        guard !root.mapPane.isHidden,map.bounds.width>130 else{throw Issue("小地图不可见")}
        let beforeMap=sheet,beforeLoss=frame.loss,beforeFocus=focus
        let target=middle(b.rect(sheet.at(2)!))
        b.zoom(to:1);draw()
        let marker=map.projection.map(target)
        let hit=root.hitTest(map.convert(marker,to:root.superview))
        guard hit===map, !map.visible.contains(target) else{throw Issue("地图命中范围")}
        map.begin(marker);map.end();draw()
        guard hypot(map.visible.midX-target.x,map.visible.midY-target.y)<0.01 else{throw Issue("地图定位")}
        let m=map.projection,q=m.map(target),delta=Pt(x:11,y:3)
        map.begin(q);map.move(Pt(x:q.x+delta.x,y:q.y+delta.y));map.end();draw()
        guard abs(map.visible.midX-target.x-delta.x/m.scale)<0.01,abs(map.visible.midY-target.y-delta.y/m.scale)<0.01,
              b.mag==1,focus==beforeFocus,beforeMap==sheet,frame.loss==beforeLoss else{throw Issue("地图拖动误改缩放或数据")}
        root.showsMap=false;guard root.mapPane.isHidden else{throw Issue("导航小地图关闭")}
        root.showsMap=true;b.inspect(2);guard root.mapPane.isHidden else{throw Issue("单表仍显示导航")}
        b.resetView();draw();guard !root.mapPane.isHidden else{throw Issue("导航未恢复")}
        print("Navigator PASS hit target, jump, drag, zoom, document/selection/loss, hide/restore, single table")
        let source=TokenSource(sheet)
        guard source.isDual,source.ids==[258,27,117,51,132],source.targets==[27,117,51,132,103],
              try source.parse("它 是新一代")==source.ids,try source.parse("杯子")==[0] else{throw Issue("原词库与切分")}
        let token=Cell(2,258*4+3),original=sheet,loss=frame.loss,grad=frame.grads
        b.locate(token);draw()
        guard let t=sheet.at(2),t.parameterCount==16384,case .cell(token)=b.hit(middle(b.viewport(t).cell(258,3))) else{throw Issue("远行定位")}
        let old=b.rect(t)
        move(Pt(x:old.maxX-14,y:old.maxY-14),Pt(x:old.maxX+122,y:old.maxY+100))
        let sized=sheet.at(2)!
        guard b.rect(sized).height>old.height,b.rect(sized).width>old.width,
              b.viewport(sized).columns.count==4,let v=b.viewport(sized).vertical else{throw Issue("行列自由调整")}
        move(middle(v),Pt(x:v.midX,y:v.midY+400))
        guard b.viewport(sized).rows.last==4095 else{throw Issue("纵向拖动")}
        b.locate(token);draw()
        click(middle(b.viewport(sized).corner))
        let flipped=sheet.at(2)!
        guard b.dims(flipped)==Shape(4,4096),let h=b.viewport(flipped).horizontal,case .cell(token)=b.hit(middle(b.viewport(flipped).cell(3,258))) else{throw Issue("横竖切换后原格")}
        let scrolled=b.viewport(flipped)
        guard scrolled.footer.minY-h.maxY>=7,b.rect(flipped).maxY-scrolled.footer.maxY>=8 else{throw Issue("表尾留白")}
        for width:CGFloat in [313,360,538,539,1200] {
            for rows in [1,6,10,4096] {
                let shape=Shape(rows,3),full=CGFloat(rows)*25
                let extra=TableViewport.scrollGutter(columns:shape.c,width:width,pitch:b.pitch)
                let box=Rect(x:20,y:10,width:width,height:101+min(full,250)+extra)
                let view=TableViewport(box:box,shape:shape,offset:Pt(x:0,y:full),pitch:b.pitch)
                guard box.maxY-view.footer.maxY>=8,view.footer.minY-(view.horizontal?.maxY ?? view.body.maxY)>=5,
                      view.horizontal.map({view.footer.minY-$0.maxY>=7}) ?? (width>=539),
                      view.body.contains(view.cell(rows-1,0)),view.rows.last==rows-1 else{throw Issue("表尾与末行或滑轨重叠")}
            }
        }
        print("Footer PASS 8pt bottom, 7pt after horizontal track, last row, 20 geometries")
        move(middle(h),Pt(x:h.midX+860,y:h.midY))
        guard b.viewport(flipped).columns.last==4095 else{throw Issue("横向拖动")}
        let saved=try MSMArchive.decode(MSMArchive.encode(sheet))
        guard saved.at(2)==flipped,sheet.step==original.step,sheet.sameExperiment(as:original),grad==frame.grads,loss==frame.loss else{throw Issue("表格调整影响计算")}
        b.locate(token);draw()
        click(middle(b.viewport(flipped).corner))
        guard b.dims(sheet.at(2)!)==Shape(4096,4) else{throw Issue("方向恢复")}
        print("Viewport PASS full 4096 x 4, scroll both axes, last row/col, live resize, rotated hit, state/weight round trip, legend & open bottom")
        var raw=try JSONSerialization.jsonObject(with:JSONEncoder().encode(demo)) as! [String:Any]
        let oldTiles=raw["tiles"] as! [[String:Any]]
        func alt(_ id:Int)->Int{95000-id*201}
        raw["groups"]=nil
        raw["tiles"]=oldTiles.reversed().map{ t -> [String:Any] in
            var t=t;t["id"]=alt(t["id"] as! Int);t["wires"]=(t["wires"] as! [Int]).map(alt)
            return t
        }
        let scrambled=try JSONDecoder().decode(Sheet.self,from:JSONSerialization.data(withJSONObject:raw))
        let plan=try scrambled.plan()
        let state=try engine.run(scrambled,plan).1
        let vocab=TokenSource(scrambled)
        guard plan.ready,scrambled.textTask == .dual,let g=scrambled.textGraph,g.input.id==alt(1),
              g.labels.id==alt(102),vocab.ids==source.ids,vocab.targets==source.targets,state.loss==loss,
              plan.sequence.count==103,let validation=scrambled.presetValidation() else{throw Issue("打乱表号后无法解析计算图")}
        for t in demo.tiles {
            let mapped=alt(t.id)
            guard state.values[mapped]==frame.values[t.id] else{throw Issue("表重排后前向结果不符 "+t.name)}
            let a=state.grads[mapped] ?? [],b=grad[t.id] ?? []
            guard a.count==b.count,zip(a,b).allSatisfy({abs($0-$1)<0.00001}) else{throw Issue("表重排后梯度不符 "+t.name)}
        }
        let test=try scrambled.validationSheet(validation)
        guard test.at(alt(1))?.data != g.input.data,try test.plan().ready else{throw Issue("验证集更新错表")}
        print("Scrambled graph PASS 103 renamed internal keys + reversed storage, vocabulary, targets, validation, all forward values and gradients")
        template(0);chooseMode(.change)
    }
}
