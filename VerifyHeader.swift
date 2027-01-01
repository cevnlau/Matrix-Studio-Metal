import AppKit

extension Studio {
    func verifyTrainingLabels()throws{
        for (key,label) in [("lr","训练设置"),("step","训练 1 步"),("go",running ? "暂停训练":"连续训练")] {
            guard let button=root.buttons[key],button.title==label,
                  button.imagePosition == (root.bounds.width>=1180 ? .imageLeading:.noImage)
            else{throw Issue("训练操作标题或图标错误 "+label)}
        }
    }
    func verifyHeader() throws {
        guard testing, let w=window as? StudioWindow else{throw Issue("顶栏检查须在隔离窗口运行")}
        let savedFrame=w.frame,original=sheet,oldSelection=selected,oldScale=canvas.mag
        defer {
            w.setFrame(savedFrame,display:false)
            root.layoutSubtreeIfNeeded()
        }
        func size(_ width:Int){
            w.setContentSize(NSSize(width:width,height:580))
            root.needsLayout=true
            root.layoutSubtreeIfNeeded()
        }
        func summary(_ example:Sheet)throws->String{ProjectSummary.project(example,try example.plan()).label}
        var detached=Sheet.demo(0)
        detached.edit(3){$0.wires[1]=nil}
        var parallel=try MSMArchive.read(URL(fileURLWithPath:"Examples/DeepSeek-V3-双层训练.msm"))
        parallel.tiles.reverse()
        for i in parallel.tiles.indices {parallel.tiles[i].name="任意名称"}
        parallel.groups=nil
        guard try summary(.demo(3))=="0 张表 · 0 个参数 · 0 次运算",
              try summary(.demo(0))=="6 张表 · 15 个参数 · 3 次运算",
              try summary(detached)=="6 张表 · 15 个参数 · 0 次运算",
              try summary(.demo(2))=="1 层 · 4 维 · 10 次运算",
              try summary(parallel)=="2 层 · 4 维 · 67 次运算"
        else{throw Issue("结构统计混入待连线表或将并联注意力头计为多层")}
        // Keep all digits visible at the sheet's table and cell limits.
        let probe=ProjectSummaryView()
        probe.display(ProjectSummary(readings:[.init(256,"张表"),.init(5999999,"个参数"),.init(250,"次运算")],help:""))
        probe.prepare()
        guard probe.boxes.count==3,probe.boxes.allSatisfy({$0.maxX<=ResourceLine.lineWidth})
        else{throw Issue("工程大数值超出工作区读数条")}
        print("Project summary PASS empty, weights, pending, lookup columns, shuffled multi-head lookup rows")
        let readout=label("",11,muted)
        let samples=[("15 张表 116 个参数 7 次运算",["15","116","7"]),
                     ("1,048,576 个参数",["1,048,576"]),("2048 × 512",["2048","512"]),
                     ("Δ −3.2e-6  ·  0.5%",["−3.2e-6","0.5"]),("00:54.15 / 01:06.30",["00:54.15","01:06.30"]),
                     ("v11",["11"]),("—",[String]())]
        for (text,expected) in samples {
            metricLabel(readout,text)
            let parsed=Metric.layout(text,ui(11))
            guard parsed.parts.filter(\.number).map(\.text)==expected,
                  readout.stringValue==text,parsed.width>=parsed.natural,
                  readout.font?.pointSize==11,readout.textColor==muted else{
                throw Issue("动态数字分段或读数标签异常 "+text)
            }
        }
        let modelName="正在推理 · Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf"
        let metricType=type(of:readout.cell!)
        metricLabel(readout,modelName,numeric:false)
        guard readout.stringValue==modelName,type(of:readout.cell!) != metricType,
              readout.font?.pointSize==11,readout.textColor==muted else{throw Issue("文件名混入动态读数")}
        metricLabel(readout,"30 词元")
        guard type(of:readout.cell!)==metricType,readout.stringValue=="30 词元" else{throw Issue("动态读数未恢复")}
        print("File label PASS numeric → filename → numeric")
        print("Shared metrics PASS signed, grouped, exponent, dimensions, time, version, missing and label refresh")
        let strip=root.metrics
        let widths=[820,821,868,919,920,945,946,1099,1100,1179,1180,1181,1200,1261,1262,1410]
        for width in widths {
            size(width)
            try verifyTrainingLabels()
            let rect=strip.frame,resources=root.studio.resources.summary
            let summary=root.structure,overlay=root.readouts
            guard summary.superview===overlay,resources.superview===overlay,
                  summary.isHidden==sheet.tiles.isEmpty,
                  sheet.tiles.isEmpty ? summary.content==nil :
                      (summary.content==ProjectSummary.project(sheet,plan) && summary.boxes.count==3 &&
                       summary.boxes.allSatisfy{summary.bounds.contains($0)}),
                  root.bounds.contains(overlay.frame),overlay.frame.minY>=root.top+6,
                  overlay.bounds.contains(resources.frame),overlay.frame.height==34,resources.frame.midY==overlay.bounds.midY,
                  summary.isHidden || (overlay.bounds.contains(summary.frame) &&
                      summary.frame.maxX+8<=resources.frame.minX && summary.frame.midY==resources.frame.midY),
                  overlay.hitTest(Pt(x:overlay.frame.midX,y:overlay.frame.midY))==nil,
                  abs(root.top-root.headerY-52)<0.01,abs(root.archive.frame.midY-root.headerY-26)<0.01
            else{throw Issue("工作区读数遮挡顶栏、截断或未更新，窗口宽度 \(width)")}
            guard abs(rect.midX-root.bounds.midX)<0.01,abs(rect.midY-root.headerY-26)<0.01,
                  root.archive.frame.maxX+10<=rect.minX,
                  resources.frame.width==ResourceLine.lineWidth,
                  strip.preview.isHidden == (strip.sparkWidth==0),
                  strip.sparkWidth==0 || (strip.hasSeries && strip.bounds.contains(strip.preview.frame))
            else{throw Issue("顶栏居中或读数布局错误，窗口宽度 \(width)")}
            let fields=strip.fieldFrames()
            guard fields.count==4, fields.allSatisfy({strip.bounds.contains($0) && $0.width>=52}),
                  zip(fields,fields.dropFirst()).allSatisfy({abs($0.maxX-$1.minX)<0.01}),
                  strip.preview.isHidden || strip.preview.frame.midX < fields[0].midX else{
                throw Issue("B 款读数与短分隔线错位")
            }
            var last:CGFloat?
            for key in ["lr","step","go"] {
                guard let button=root.buttons[key] as? StudioButton,button.superview===root,
                      button.bounds.height==40,button.bounds.width>=42,button.face.height==31,
                      button.image != nil,button.toolTip?.isEmpty==false else{throw Issue("训练操作命中或辅助标签异常")}
                let box=button.convert(button.bounds,to:root)
                if let x=last,abs(box.minX-x-10)>0.01{throw Issue("训练按钮间隔错误")}
                last=box.maxX
                if button.imagePosition != .imageOnly {
                    let iconWidth:CGFloat=button.imagePosition == .noImage ? 0:(button.image?.size.width ?? 0)+6
                    let textWidth=ceil((button.title as NSString).size(withAttributes:[.font:button.font!]).width)
                    guard iconWidth+textWidth+8<=box.width else{throw Issue("训练操作文字被截断")}
                }
                for x in [box.minX+3,box.midX,box.maxX-3] {
                    let pt=Pt(x:x,y:box.midY)
                    guard !root.isZoomArea(pt),root.hitTest(root.convert(pt,to:root.superview))===button else{throw Issue("训练控件边界命中异常")}
                }
                guard box.minX>=rect.maxX+9,!root.isZoomArea(Pt(x:box.midX,y:box.midY)) else{
                    throw Issue("顶栏训练区误触窗口缩放")
                }
            }
            for x in [rect.minX+6,rect.midX,rect.maxX-6]{
                let point=Pt(x:x,y:rect.midY)
                guard !root.isZoomArea(point),root.hitTest(root.convert(point,to:root.superview))===strip
                else{throw Issue("损失面板未完整接收点击")}
            }
            guard !root.isZoomArea(Pt(x:50,y:26)),!root.isZoomArea(Pt(x:130,y:root.top+1)),
                  root.isZoomArea(Pt(x:root.archive.frame.midX,y:16)),root.isZoomArea(Pt(x:rect.minX-6,y:26))
            else{throw Issue("标题栏命中范围错误")}
        }
        size(820)
        w.center()
        func doubleClick(_ point:Pt) throws {
            guard let e=NSEvent.mouseEvent(with:.leftMouseDown,location:root.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:1,clickCount:2,pressure:1)
            else{throw Issue("无法模拟双击标题栏")}
            w.sendEvent(e)
            root.layoutSubtreeIfNeeded()
        }
        let initial=w.frame
        if let screen=w.screen,screen.visibleFrame.width>initial.width+50 {
            try doubleClick(Pt(x:root.archive.frame.midX,y:16))
            guard w.frame.width>initial.width else{throw Issue("双击文件名未放大窗口")}
            try doubleClick(Pt(x:strip.frame.minX-5,y:26))
            guard abs(w.frame.width-initial.width)<1,abs(w.frame.height-initial.height)<1 else{throw Issue("双击空白顶栏未恢复窗口")}
        }
        guard sheet==original,selected==oldSelection,canvas.mag==oldScale else{throw Issue("调整窗口误改画布或训练状态")}
        print("Header PASS 40pt targets and 10pt spacing, centered \(widths.count) widths, controls, Loss, zoom hit zones and unchanged project")
    }
}
