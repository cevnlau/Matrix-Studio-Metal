import AppKit
// Only invoked by --verify. This runs with an isolated sheet and no autosaving.
extension Studio {
    func capture(_ v:NSView,_ name:String)throws{
        v.layoutSubtreeIfNeeded();v.displayIfNeeded()
        guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(v.bounds.width),pixelsHigh:Int(v.bounds.height),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else{throw Issue("无法截屏")}
        v.cacheDisplay(in:v.bounds,to:rep)
        guard let data=rep.representation(using:.png,properties:[:]) else{throw Issue("无法写入预览图")}
        try data.write(to:URL(fileURLWithPath:"qa/\(name).png"))
    }
    func validateModeControls()throws {
        let inset=root.modeInset,scope=root.scope,button=root.traceButton
        let action: String?
        if !inverse {action=nil}
        else if assistant.tracing {action="停止计算"}
        else if recoveryMap.edition != nil {action=nil}
        else if assistant.automatic && !assistant.active && !busy && !running && !assistant.models.importing && welcome==nil {
            action=recoveryMap.outdated==nil ? "本地反推":"重新计算"
        }else{action=nil}
        guard root.legend.superview===inset,scope.isHidden == !inverse,scope.showsTrailingDivider == (action != nil),
              root.modePane.frame.maxX < root.mapPane.frame.minX
        else{throw Issue("显示模式与图例未同步")}
        var parts:[NSView]=[root.modes]
        if inverse {
            guard scope.frame.width==TraceSwitch.preferredWidth,
                  scope.picker.frame.width>=scope.picker.traceLabel.width,
                  scope.picker.frame.minX==TraceSwitch.dividerGap else{throw Issue("反推范围宽度异常")}
            parts.append(scope)
        }
        if let action {
            guard !button.isHidden,button.isEnabled,button.title==action,button.frame.width>=36,
                  button.frame.width<=button.traceLabel.width,
                  button.frame.minX-scope.frame.maxX==TraceSwitch.dividerGap,
                  root.modeDivider.frame.minX-button.frame.maxX==TraceSwitch.dividerGap
            else{throw Issue("反推操作不可用 "+action)}
            parts.append(button)
        }else{
            guard button.isHidden,button.frame.isEmpty,button.caption.isEmpty,
                  !inverse || (button.title.isEmpty && root.modeDivider.frame.minX==scope.frame.maxX)
            else{throw Issue("隐藏反推操作后仍有空位")}
        }
        if mode == .none {
            guard root.legend.isHidden,root.modeDivider.isHidden,root.legend.frame.isEmpty,
                  root.modeDivider.frame.isEmpty,root.legendValues.isEmpty,
                  inset.bounds.width==root.modes.frame.maxX+root.modes.frame.minX
            else{throw Issue("关闭着色后图例仍占空间")}
        }else{
            parts += [root.modeDivider,root.legend]
        }
        var edge=inset.bounds.minX
        for view in parts {
            let rect=view.frame
            guard view.superview===inset,!view.isHidden,!rect.isEmpty,inset.bounds.contains(rect),rect.minX>=edge
            else{throw Issue("模式栏内部控件重叠或越界")}
            edge=rect.maxX
        }
    }
    func validateChrome()throws {
        var all=[Rect]()
        for (key,control) in root.buttons {
            let rect=control.convert(control.bounds,to:root)
            if !root.bounds.contains(rect) || rect.width<24 || rect.height<23 {throw Issue("控件越界 "+key+" "+String(describing:rect))}
            if all.contains(where:{$0.insetBy(dx:0.4,dy:0.4).intersects(rect)}){throw Issue("控件重叠 "+key)}
            all.append(rect)
            if control.isEnabled {
                for relative in [0.21,0.5,0.79]{
                    let click=Pt(x:rect.minX+relative*rect.width,y:rect.midY)
                    let target=root.hitTest(root.convert(click,to:root.superview))
                    guard let v=target,v===control || v.isDescendant(of:control) else{
                        throw Issue("按键命中偏移 "+key+" "+String(describing:target))
                    }
                }
            }
        }
        try verifyTrainingLabels()
        let system=NSApp.mainMenu?.items.compactMap{$0.submenu} ?? []
        guard ["文件","编辑","表格"].allSatisfy({title in system.filter{$0.title==title}.count==1}),
              ["file","edit","tables"].allSatisfy({root.buttons[$0]==nil}),
              system.first(where:{$0.title=="文件"})?.item(withTitle:RecentProjects.menuTitle)?.submenu != nil,
              system.first(where:{$0.title=="文件"})?.item(withTitle:"示例工程")?.submenu?.items.map({$0.title}) ==
                ["升维与还原","降维与多解","双支路门控","中文逐字预测","DeepSeek V3 · 双层训练","表格可视化"],
              system.first(where:{$0.title=="表格"})?.item(withTitle:"数据图表")?.submenu?.items.count==4,
              system.first(where:{$0.title=="表格"})?.item(withTitle:"全部展开") != nil
        else{throw Issue("系统菜单迁移不完整")}
        guard let file=system.first(where:{$0.title=="文件"}),
              file.item(withTitle:"新建工程")?.keyEquivalent=="n",file.item(withTitle:"打开工程…")?.keyEquivalent=="o",
              file.item(withTitle:"保存工程")?.keyEquivalent=="s",
              file.item(withTitle:"另存为…")?.keyEquivalentModifierMask==[.command,.shift],
              let recent=file.item(withTitle:RecentProjects.menuTitle)?.submenu else{throw Issue("工程菜单")}
        recent.delegate?.menuNeedsUpdate?(recent)
        guard recent.items.last?.title=="清除菜单",recent.items.count==max(1,recents.files.count)+2 else{throw Issue("最近文件菜单")}
        let picker=root.modes
        let box=picker.convert(picker.bounds,to:root)
        guard box.width>135, abs(box.midY-(root.bounds.height-WorkspaceFloat.topGap-WorkspaceFloat.barHeight/2))<1, root.bounds.contains(box),
              !all.contains(where:{$0.intersects(box)}),picker.itemArray.map({$0.tag})==[0,1,2,3],
              picker.itemTitles==["数值变化","梯度强度","反推来源","无"],
              picker.itemArray.allSatisfy({$0.image != nil}),
              picker.selectedTag()==mode.rawValue else{throw Issue("模式下拉框布局或选项错误")}
        for relative in [0.2,0.5,0.8]{
            let point=Pt(x:box.minX+relative*box.width,y:box.midY)
            guard let hit=root.hitTest(root.convert(point,to:root.superview)),
                  hit === picker || hit.isDescendant(of:picker) else{throw Issue("模式下拉框命中偏移")}
        }
        if !root.modePane.frame.intersection(root.metrics.frame).isNull{throw Issue("状态区重叠")}
        let lower=root.mapPane.frame.maxY-17.5
        let bottom=["zoom","fit","arrange","traffic"].compactMap{root.buttons[$0]}.map{$0.convert($0.bounds,to:root)}
        let training=["lr","step","go"].compactMap{root.buttons[$0]}.map{$0.convert($0.bounds,to:root)}
        guard training.count==3,training.allSatisfy({abs($0.midY-root.top/2)<1 && $0.minX>root.metrics.frame.maxX}) else{throw Issue("训练控件未上移")}
        let projection=root.navigator.convert(root.navigator.mapBounds,to:root)
        guard root.modePane.frame.minX==WorkspaceFloat.edge,root.modePane.frame.height==WorkspaceFloat.barHeight,bottom.count==4,
              bottom.allSatisfy({root.mapPane.frame.contains($0) && $0.minY>projection.maxY}),
              zip(bottom,bottom.dropFirst()).allSatisfy({$0.maxX<$1.minX}),
              ["fit","arrange","traffic"].allSatisfy({root.buttons[$0]?.imagePosition == .imageOnly}),
              system.first(where:{$0.title=="视图"})?.item(withTitle:"自动排布")?.image != nil
        else{throw Issue("小地图工具栏位置或点击区域异常 \(root.bounds) \(root.mapPane.frame) \(projection) \(bottom) \(root.buttons["fit"]!.imagePosition.rawValue) \(root.buttons["traffic"]!.imagePosition.rawValue)")}
        let views=[root.modePane.frame,root.mapPane.frame]
        for (i,r) in views.enumerated() {
            guard root.bounds.contains(r),!views.dropFirst(i+1).contains(where:{r.intersects($0)}) else{throw Issue("训练或缩放控件重叠")}
        }
        try validateModeControls()
        let readout=resources.summary
        guard ["CPU","GPU","内存","Metal"].allSatisfy({readout.stringValue.contains($0)}),
              readout.intrinsicContentSize.width<=readout.frame.width,
              readout.superview===root.readouts,root.readouts.bounds.contains(readout.frame),
              root.readouts.frame.minY>=root.top,abs(root.metrics.frame.midY-root.top/2)<1,
              bottom.allSatisfy({abs($0.midY-lower)<1}),root.archive.frame.maxX<root.metrics.frame.minX,
              root.archive.frame.minX>=92,root.archive.frame.width>=140,
              root.bounds.contains(root.metrics.frame) else{throw Issue("顶部 Loss、存档名或底栏位置异常")}
        for x:CGFloat in [0.05,0.55,0.96] {
            let loc=root.metrics.convert(Pt(x:x*root.metrics.bounds.width,y:18),to:root.superview)
            guard root.hitTest(loc)===root.metrics else{throw Issue("Loss 曲线入口未命中")}
        }
        guard root.deck.has(3) else{throw Issue("表格材质未加载")}
    }
    @MainActor func verify()async throws{
        window.alphaValue=0;window.ignoresMouseEvents=true
        func size(_ w:Int,_ h:Int){
            window.setContentSize(NSSize(width:w,height:h));root.needsLayout=true;root.layoutSubtreeIfNeeded();canvas.fit();window.displayIfNeeded()
        }
        for w in [820,959,1029,1030,1249,1250,1410]{
            size(w, w==820 ? 580:900)
            try validateChrome()
        }
        let originalSheet=sheet
        var wiring=sheet
        wiring.edit(3){$0.wires[1]=nil}
        try apply(wiring,keep:false)
        for w in [820,960,1020,1190,1410]{
            size(w, w==820 ? 580:900)
            try validateChrome()
            guard plan.pending.count==3,!root.subviews.contains(where:{($0 as? NSButton)?.title.hasPrefix("待连线")==true}) else{throw Issue("待连线检查器未更新")}
        }
        locateTable(3)
        guard selectedTiles==[3],focus==3,canvas.bounds.intersects(canvas.screen(canvas.rect(sheet.at(3)!))) else{throw Issue("待连线表未定位")}
        try apply(originalSheet,keep:false)
        size(1410,900)
        guard plan.pending.isEmpty else{throw Issue("检查器未清空")}
        print("Hit testing: 7 widths, all enabled controls; pending state + reveal PASS")
        try capture(root,"start")
        precondition(plan.ready && canvas.bounds.width==1410 && (canvas.mag>0.8))
        let orig=sheet,loss=frame.loss!
        for _ in 0..<5{
            let (new,f)=try engine.trainingStep(sheet,plan,previous:frame)
            update(new,plan,f,true)
        }
        precondition(sheet.step==5 && frame.loss!<loss)
        print("Train",engine.device.name,loss,frame.loss!)
        func pick(_ next:DisplayMode)throws {
            let picker=root.modes
            picker.selectItem(withTag:next.rawValue)
            guard picker.sendAction(picker.action,to:picker.target),mode==next,
                  [heat,inverse,showChange].filter({$0}).count==(next == .none ? 0:1),
                  inverse == !badges.isEmpty,
                  modeItems.allSatisfy({($0.value.state == .on)==($0.key==next)}) else{throw Issue("单选模式不同步")}
        }
        try capture(root,"changes")
        try pick(.recovery)
        root.layoutSubtreeIfNeeded()
        try validateModeControls()
        select(Cell(3,0))
        try capture(root,"inverse")
        guard recoveryMap.tables.isEmpty else{throw Issue("无报告却显示评估")}
        let preserved=sheet,selection=selected
        try pick(.none)
        root.layoutSubtreeIfNeeded()
        try validateModeControls()
        guard sheet==preserved,selected==selection else{throw Issue("关闭着色影响工程或选中项")}
        try pick(.gradient);try capture(root,"gradient")
        size(860,650);try validateChrome();try capture(root,"narrow")
        _=try liveCommand(["command":"mode","value":"none"])
        root.layoutSubtreeIfNeeded()
        guard mode == .none,root.modes.selectedTag()==3,modeItems[DisplayMode.none]?.state == .on
        else{throw Issue("关闭着色时命令行和菜单未同步")}
        try validateChrome()
        try pick(.change)
        try pick(.recovery)
        try pick(.gradient)
        modeItems[.change]?.runBlock()
        guard showChange,root.modes.selectedTag()==DisplayMode.change.rawValue else{throw Issue("系统菜单未同步")}
        try pick(.gradient)
        print("Modes: exclusive choices, image previews and menu sync OK")
        size(1410,900)
        let file=URL(fileURLWithPath:"qa/trial.msm");try write(file)
        let f=frame
        var restoredTrial=try load(file)
        guard restoredTrial.lossState?.points.map({$0.step})==Array(0...5),restoredTrial.lossState!.points.allSatisfy({$0.validation != nil}) else{throw Issue("损失读回异常")}
        restoredTrial.lossState=nil
        guard try load(URL(fileURLWithPath:"qa/regression/v131-step5.json"))==restoredTrial else{throw Issue("旧版五步快照不匹配")}
        print("1.3.1 step 5 snapshot PASS")
        try apply(orig);try apply(load(file))
        precondition(sheet.step==5 && frame.values==f.values)
        template(4)
        template(1);try capture(root,"gate")
        template(2);try capture(root,"language")
        precondition(frame.grads[12]!.filter{$0 != 0}.count==sheet.tiles[0].cols)
        canvas.inspect(7);try capture(root,"table")
        canvas.next.performClick(nil);guard canvas.detail==8 else{throw Issue("切换下表失败")}
        canvas.prev.performClick(nil);guard canvas.detail==7 else{throw Issue("切换上表失败")}
        canvas.inspect(12);try capture(root,"probs")
        canvas.back.performClick(nil);guard canvas.detail==nil else{throw Issue("返回工程失败")}
        for mode in [0,1,2]{
            let d=Sheet.demo(mode),q=try d.plan(),f=try engine.run(d,q).1
            for w in d.tiles where w.op == .weight{
                for j in w.data.indices.prefix(7){
                    func value(_ h:Float)throws->Float{
                        var v=d;v.edit(w.id){$0.data[j]+=h}
                        return try engine.run(v,v.plan()).1.loss!
                    }
                    let e=try (value(0.005)-value(-0.005))/0.01
                    if abs(e-f.grads[w.id]![j])>0.0004{throw Issue("梯度检查失败")}
                }
            }
        }
        print("Verified numerical gradients of all three templates")
        try verifyOps()
        template(3)
        add(.input,.zero);add(.weight,.zero);add(.mul,.zero)
        add(.target,.zero);add(.mse,.zero)
        connect(1,3,0);connect(2,3,1);connect(3,5,0);connect(4,5,1)
        precondition(plan.ready && sheet.tiles.count==5)
        modify{$0.edit(1){$0.data[1]=0.75};$0.edit(4){$0.data[1]=0.4}}
        let before=frame.loss!,out=try engine.trainingStep(sheet,plan,previous:frame)
        precondition(out.1.loss!<before && out.0.at(2)!.data[1] != sheet.at(2)!.data[1])
        canvas.fit();try capture(root,"custom")
        template(0)
        connect(4,3,1);precondition(sheet.at(3)!.wires[1]==1 && !note.isEmpty)
        connect(5,3,1);precondition(sheet.at(3)!.wires[1]==1 && !note.isEmpty)
        modify{$0.edit(3){$0.wires[1]=nil}}
        precondition(!plan.ready)
        window.displayIfNeeded();try capture(root,"missing")
        func send(_ type:NSEvent.EventType,_ pt:Pt){
            let pos=canvas.convert(canvas.screen(Rect(origin:pt,size:.zero)).origin,to:nil)
            let e=NSEvent.mouseEvent(with:type,location:pos,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
            if type == .leftMouseDown{canvas.mouseDown(with:e)}
            else if type == .leftMouseUp{canvas.mouseUp(with:e)}
            else {canvas.mouseDragged(with:e)}
        }
        let a=canvas.pin(sheet.at(1)!,-1),b=canvas.pin(sheet.at(3)!,1)
        guard case .port(1,-1)=canvas.hit(a),case .port(3,1)=canvas.hit(b) else{throw Issue("端口未命中")}
        send(.leftMouseDown,a);send(.leftMouseDragged,b);send(.leftMouseUp,b)
        precondition(plan.ready && sheet.at(3)!.wires[1]==1)
        undo();precondition(!plan.ready);undo(true);precondition(plan.ready)
        print("Verified drag, validation, solve, undo, saved graph.")
        try verifyViewport()
        try verifyStudio()
        try verifyArchives()
        try verifyGroupDialog()
        try verifyLossChart()
        try verifyLossTracking()
        try verifyHeader()
        try verifyInputs()
        try verifyCustomTokens()
        try await verifyValuePanel()
        try verifyDrag()
        try verifyCopies()
        try verifyTraffic()
        try verifyMixedMove()
        try verifyMemberSelection()
        try verifyPlotSelection()
        try checkGestures()
        root.buttons["go"]!.hit()
        checkLoop(0)
    }
    func gesture(_ type:NSEvent.EventType,_ pt:Pt,flags:NSEvent.ModifierFlags=[]){
        let pos=canvas.convert(canvas.screen(Rect(origin:pt,size:.zero)).origin,to:nil)
        let e=NSEvent.mouseEvent(with:type,location:pos,modifierFlags:flags,timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        if type == .leftMouseDown{canvas.mouseDown(with:e)}
        else if type == .leftMouseUp{canvas.mouseUp(with:e)}
        else {canvas.mouseDragged(with:e)}
    }
    func checkGestures()throws {
        template(0)
        let c=canvas
        func draw(){
            c.needsDisplay=true;window.displayIfNeeded();c.displayIfNeeded()
        }
        draw()
        let dimensionRect=c.rect(sheet.at(2)!),beforeZoom=c.mag,beforeOffset=c.pan
        let point=Pt(x:dimensionRect.maxX-68,y:dimensionRect.minY+20)
        gesture(.leftMouseDown,point);gesture(.leftMouseUp,point)
        guard c.detail==nil,c.mag==beforeZoom,c.pan==beforeOffset else{throw Issue("点击尺寸误跳转")}
        print("Size text stable, native file/edit/table menus and 10pt zoom spacing checked")
        select(Cell(4,0))
        let deletion=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"\u{7F}",charactersIgnoringModifiers:"\u{7F}",isARepeat:false,keyCode:51)!
        c.keyDown(with:deletion)
        guard sheet.tiles.count==6 && plan.ready else {throw Issue("选中单格时误删表格")}
        print("Verified Delete cannot remove an inspected cell’s table.")
        let first=c.pin(sheet.at(3)!,-1),second=c.pin(sheet.at(4)!,0)
        guard first.x==second.x,first.y==226,second.y==263 else{throw Issue("上下端口没有对齐")}
        let start=Pt(x:-16,y:-18),end=Pt(x:558,y:490)
        let before=c.pan
        gesture(.leftMouseDown,start);gesture(.leftMouseDragged,end);gesture(.leftMouseUp,end)
        guard selectedTiles==[1,2],c.pan==before else{throw Issue("框选异常")}
        let menu=NSMenu();c.groupActions(menu,ids:selectedTiles)
        precondition(menu.items.first?.title=="建组…")
        let tile3=Pt(x:715,y:22)
        for amount in [3,2] {
            gesture(.leftMouseDown,tile3,flags:.shift);gesture(.leftMouseUp,tile3,flags:.shift)
            precondition(selectedTiles.count==amount)
        }
        let header=Pt(x:100,y:24),shift=Pt(x:116,y:60)
        gesture(.leftMouseDown,header);gesture(.leftMouseDragged,shift);gesture(.leftMouseUp,shift)
        guard abs(sheet.at(1)!.x-16)<0.00001,abs(sheet.at(2)!.y-282)<0.00001,sheet.at(3)!.x==607 else{throw Issue("多选移动错误")}
        undo();precondition(sheet.at(1)!.x==0 && sheet.at(2)!.y==246)
        c.zoom(to:0.65);draw()
        let pan=c.pan
        guard let cg=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:23,wheel2:-18,wheel3:0),
              let scroll=NSEvent(cgEvent:cg) else{throw Issue("滚动测试不可用")}
        c.scrollWheel(with:scroll)
        guard c.pan.x != pan.x,c.pan.y != pan.y,c.mag==0.65 else{throw Issue("工程平移错误")}
        draw()
        gesture(.leftMouseDown,end);gesture(.leftMouseDragged,start);gesture(.leftMouseUp,start)
        guard selectedTiles==[1,2],makeGroup("输入和投影",ids:selectedTiles) else{throw Issue("反向框选或编组异常")}
        c.fit();draw()
        let g=sheet.groups![0],box=c.groupBox(g)
        precondition(sheet.tiles.map(\.parameterCount)==[0,15,0,0,0,0])
        precondition(sheet.parameterCount(in:g)==15)
        var sample=sheet
        sample.edit(1){$0.op = .weight}
        precondition(sample.parameterCount(in:g)==21)
        sample.edit(2){$0.cols=2;$0.data=Tile.seed(5,2,2);$0.folded=true}
        precondition(sample.parameterCount(in:g)==16)
        precondition(sheet.parameterCount(in:g)==15)
        print("Parameter counts: input, trainable, result, resizing and groups PASS")
        try verifyGroupMovement()
        let title=Pt(x:box.minX+70,y:box.minY+15)
        guard case .group=c.hit(title) else{throw Issue("组标题未命中")}
        gesture(.leftMouseDown,title)
        let dest=Pt(x:title.x+7,y:title.y+11)
        gesture(.leftMouseDragged,dest);gesture(.leftMouseUp,dest)
        guard abs(sheet.at(1)!.x-7)<0.00001,abs(sheet.at(2)!.y-257)<0.00001 else{throw Issue("编组移动错误")}
        draw()
        let startSheet=sheet
        for _ in 0..<5 {
            let (trained,output)=try engine.trainingStep(sheet,plan,previous:frame)
            update(trained,plan,output,true)
        }
        precondition(startSheet.at(2)!.data != sheet.at(2)!.data)
        let url=URL(fileURLWithPath:"qa/groupTrial.msm")
        try saveChecked(url)
        let saved=sheet,values=frame.values,grads=frame.grads
        template(1)
        try apply(load(url),keep:false,compare:false)
        precondition(sheet.groups==[g] && sheet.step==5 && sheet.at(2)!.data==saved.at(2)!.data)
        precondition(sheet.parameterCount(in:g)==15)
        precondition(frame.values==values && frame.grads==grads && sheet.at(2)!.y==saved.at(2)!.y)
        let (next,output)=try engine.trainingStep(sheet,plan,previous:frame)
        precondition(next.step==6 && next.groups==sheet.groups && output.loss!<frame.loss!)
        let m=NSMenu();c.groupActions(m,ids:[1,2],header:g.id)
        precondition(m.items.contains{$0.title=="取消编组"})
        try verifyColors()
        ungroup(g);precondition(sheet.groups==nil && sheet.tiles.count==6)
        undo();precondition(sheet.groups==[g])
        remove(1);precondition(sheet.groups==nil && !plan.ready)
        undo();precondition(sheet.groups==[g] && plan.ready)
        let old=try load(URL(fileURLWithPath:"qa/trial.msm"))
        precondition(old.groups==nil && old.at(2)!.data==saved.at(2)!.data)
        template(2)
        let baseline=sheet
        precondition(makeGroup("字表和输入",ids:[1,2]))
        for _ in 0..<5{
            let (model,f)=try engine.trainingStep(sheet,plan,previous:frame)
            update(model,plan,f,true)
        }
        let textArchive=URL(fileURLWithPath:"qa/中文逐字预测-第5步.msm")
        try saveChecked(textArchive)
        precondition(root.archive.stringValue==textArchive.lastPathComponent)
        let trained=sheet,predictions=frame.values[12]!
        for tile in trained.tiles where tile.op == .weight{
            precondition(tile.data != baseline.at(tile.id)!.data)
        }
        let subsequent=try engine.trainingStep(sheet,plan,previous:frame)
        template(0)
        precondition(root.archive.stringValue=="未命名")
        try apply(load(textArchive),keep:false,compare:false)
        precondition(root.archive.stringValue==textArchive.lastPathComponent)
        let resumed=try engine.trainingStep(sheet,plan,previous:frame)
        precondition(sheet==trained && frame.values[12]==predictions && resumed.0==subsequent.0)
        print("Verified text archive including both weight tables, all probabilities and exact next update.")
        template(0);c.fit();draw()
        print("Verified pan, selection, group move, undo, vertical ports, 5-step save, exact reload and resumption.")
    }
    func verifyOps()throws{
        // Independent scalar finite differences also exercise reused and branched inputs.
        for op in [Op.scale,.relu,.rms,.transpose,.output,.softmax,.ce,.add,.mul]{
            let a=Tile(1,.weight,"输入",10,10,[],3,2,[-0.5,0.4,0.6,-0.1,0.7,-0.4])
            let target=Tile(2,.target,"参考",5,5,[],op == .ce ? 1:op == .transpose ? 2:3,op == .transpose ? 3:2,op == .ce ? [1,0]:[0.1,0.6,0.3,0.5,-0.2,0])
            var calc=Tile(3,op,"演算",20,20,op == .ce ? [1,2]:op.ports.count==2 ? [1,1]:[1])
            calc.factor=0.73
            let loss=Tile(4,.mse,"损失",60,90,[3,2])
            let graph=Sheet(title:"梯度校验",tiles:op == .ce ? [a,target,calc]:[a,target,calc,loss])
            let q=try graph.plan(),f=try engine.run(graph,q).1
            for j in a.data.indices{
                func value(_ eps:Float)throws->Float{
                    var v=graph;v.edit(1){$0.data[j]+=eps}
                    return try engine.run(v,v.plan()).1.loss!
                }
                let g=try (value(0.002)-value(-0.002))/0.004
                guard abs(g-f.grads[1]![j])<0.0006 else{throw Issue("梯度校验未通过 "+op.name)}
            }
        }
        print("Additional gradient checks passed")
    }
    func checkLoop(_ tries:Int){
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15){
            if self.sheet.step<3 && tries<25{self.checkLoop(tries+1);return}
            precondition(self.sheet.step>=3 && self.running)
            self.root.buttons["go"]!.hit()
            let n=self.sheet.step
            DispatchQueue.main.asyncAfter(deadline:.now()+0.16){
                precondition(!self.running && !self.busy && self.sheet.step==n)
                self.undo();precondition(self.sheet.step==0)
                print("Verified train, pause and undo",n,"PASS")
                exit(0)
            }
        }
    }
}
