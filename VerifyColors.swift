import AppKit

extension Studio {
    func verifyColors()throws {
        guard let g=sheet.group(for:1),let tile=sheet.at(2) else{throw Issue("缺少颜色测试组")}
        let baseline=sheet,values=frame.values,grads=frame.grads
        let mark=Chrome.overviewMark(weight:true,tint:nil)
        let gradient=paint(nil,peak:0,grad:0.003,heat:true).0
        guard mark==Chrome.weightMark,mark==color(0xe8d36d),mark != Chrome.focus,mark != gradient,
              Chrome.overviewMark(weight:false,tint:nil)==muted,
              Chrome.overviewMark(weight:false,tint:nil,neutral:color(0xbfbfbf))==color(0xbfbfbf),
              Chrome.overviewMark(weight:true,tint:CanvasColors.tint("purple"))==CanvasColors.tint("purple"),
              [gradient,Chrome.traceSolved,Chrome.traceMany].allSatisfy({Chrome.overviewMark(weight:true,tint:$0)==$0})
        else{throw Issue("权重缩略色与选中、指定颜色或分析色冲突")}
        let gm=NSMenu()
        canvas.groupActions(gm,ids:Set(g.members),header:g.id)
        guard let menu=gm.items.first(where:{$0.title=="组颜色"})?.submenu else{throw Issue("组颜色菜单")}
        func pick(_ id:String?,from menu:NSMenu?)throws{
            guard let items=menu?.items,items.count==9,items.allSatisfy({$0.image != nil}),
                  let item=items.first(where:{($0.representedObject as? String)==id}) as? MenuItem
            else{throw Issue("色样或默认值缺失")}
            item.runBlock()
            guard item.state == .on,items.filter({$0.state == .on}).count==1 else{throw Issue("色样未单选")}
        }
        try pick("cyan",from:menu)
        guard sheet.tileInk(1)==CanvasColors.tint("cyan"),sheet.tileInk(2)==sheet.tileInk(1),
              Chrome.overviewMark(weight:true,tint:sheet.tileInk(2))==CanvasColors.tint("cyan")
        else{throw Issue("颜色继承")}
        let tableMenu=canvas.tileColorMenu(tile)
        try pick("orange",from:tableMenu.submenu)
        let saved=sheet
        guard sheet.tileInk(2)==CanvasColors.tint("orange"),sheet.tileInk(2) != sheet.tileInk(1),
              sheet.sameExperiment(as:baseline),frame.values==values,frame.grads==grads,
              saved.lossState==baseline.lossState else{throw Issue("指定颜色影响训练")}
        let path=URL(fileURLWithPath:"qa/v150/ColorTrial.msm")
        try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
        try MSMArchive.write(saved,to:path)
        guard try MSMArchive.read(path)==saved else{throw Issue("颜色存档损坏")}
        try pick(nil,from:tableMenu.submenu)
        guard sheet.tileInk(2)==sheet.tileInk(1) else{throw Issue("默认色恢复")}
        undo();guard sheet==saved else{throw Issue("撤销改色")}
        ungroup(g)
        guard sheet.tileInk(1)==nil,sheet.tileInk(2)==saved.tileInk(2) else{throw Issue("取消编组丢失表色")}
        undo();undo();undo()
        guard sheet==baseline,frame.values==values,frame.grads==grads else{throw Issue("撤销组色")}
        var broken=sheet
        broken.edit(2){$0.tintID="unknown"}
        guard (try? broken.check())==nil else{throw Issue("非法颜色")}
        print("Colors PASS: 8 swatches, menu actions, inheritance, override, reset, undo, ungroup, loss, weights, gradients, archive, yellow weight marks and analysis colors")
    }
}
