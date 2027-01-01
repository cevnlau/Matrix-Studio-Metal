import AppKit

extension Studio {
    // Only called on the isolated --verify instance. Exercise the same modal entry as the canvas.
    func verifyGroupDialog() throws {
        guard testing else{throw Issue("请使用测试副本")}
        template(0)
        let before=sheet
        let gradients=frame.grads
        let values=frame.values
        let members:Set<Int>=[1,2]

        func exercise(_ ids:Set<Int>, _ group:TileGroup?=nil, _ edit:@escaping (GroupDialog)throws->Void)throws{
            var outcome:Result<Void,Error>?
            let timer=Timer(timeInterval:0.08,repeats:false){_ in
                MainActor.assumeIsolated {
                    outcome=Result {
                        guard let view=NSApp.modalWindow?.contentView as? GroupDialog else{throw Issue("未找到编组面板")}
                        try edit(view)
                    }
                    if case .failure=outcome{NSApp.abortModal()}
                }
            }
            let watchdog=Timer(timeInterval:2,repeats:false){_ in
                MainActor.assumeIsolated {
                    outcome = .failure(Issue("编组面板超时"))
                    NSApp.abortModal()
                }
            }
            for item in [timer,watchdog]{RunLoop.main.add(item,forMode:.modalPanel)}
            defer{timer.invalidate();watchdog.invalidate()}
            groupDialog(ids,renaming:group)
            guard let outcome else{throw Issue("编组面板提前关闭")}
            try outcome.get()
        }
        try exercise([]){view in
            guard view.choices.count==before.tiles.count,!view.accept.isEnabled else{throw Issue("空白处建组列表异常")}
            for pair in view.choices where members.contains(pair.id){pair.button.state = .on}
            view.validate()
            guard view.accept.isEnabled else{throw Issue("建组确认禁用")}
            view.accept.hit()
        }
        guard let group=sheet.groups?.first,Set(group.members)==members else{throw Issue("未建立测试组")}
        let staged=sheet,undoCount=history.count
        try exercise(members,group){view in
            guard view.choices.isEmpty,view.heading.stringValue=="重命名组",view.bounds.height<180,
                  view.accept.title=="确定",view.cancel.keyEquivalent=="\u{1b}" else{throw Issue("重命名面板布局异常")}
            let editor=view.nameField.currentEditor()
            for bad in ["    ",String(repeating:"字",count:49)]{
                view.nameField.stringValue=bad
                editor?.string=bad
                view.validate()
                guard !view.accept.isEnabled else{throw Issue("无效组名可确认")}
            }
            if let editor=editor as? NSTextView {
                guard view.control(view.nameField,textView:editor,doCommandBy:#selector(NSResponder.cancelOperation(_:))) else{throw Issue("取消键未处理")}
            } else {view.cancel.hit()}
        }
        guard sheet==staged,history.count==undoCount else{throw Issue("取消改名改变了画布")}
        try exercise(members,group){view in
            view.nameField.stringValue="  输入与投影  "
            view.nameField.currentEditor()?.string="  输入与投影  "
            view.validate()
            guard view.accept.isEnabled else{throw Issue("有效组名被拒绝")}
            if let editor=view.nameField.currentEditor() as? NSTextView {
                guard view.control(view.nameField,textView:editor,doCommandBy:#selector(NSResponder.insertNewline(_:))) else{throw Issue("回车未处理")}
            } else {
                let key=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:view.window!.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
                guard view.performKeyEquivalent(with:key) else{throw Issue("回车未触发确认")}
            }
        }
        guard sheet.groups?.first?.name=="输入与投影",sheet.groups?.first?.members==group.members,
              sheet.tiles==before.tiles,frame.grads==gradients,frame.values==values else{throw Issue("改名误改模型")}
        undo()
        guard sheet==staged else{throw Issue("改名撤销失败")}
        undo()
        guard sheet==before else{throw Issue("建组撤销失败")}
        print("Group panel: member selection, rename validation, cancel, confirm, undo, weights and gradients PASS")
    }
}
