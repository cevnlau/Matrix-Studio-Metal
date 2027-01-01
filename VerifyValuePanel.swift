import AppKit

extension Studio {
    // Drive the same modal view as the double-click and the calculation popover.
    @MainActor func verifyValuePanel() async throws {
        guard testing else{throw Issue("请使用测试副本")}
        template(0)
        let old=sheet,grads=frame.grads,values=frame.values
        let cell=Cell(2,4)
        func exercise(_ open:()->Void,_ inspect:@escaping (ValuePanel)throws->Void)throws {
            var result:Result<Void,Error>?
            let timer=Timer(timeInterval:0.08,repeats:false){_ in
                MainActor.assumeIsolated {
                    result=Result {
                        guard let panel=NSApp.modalWindow?.contentView as? ValuePanel else{throw Issue("未找到改值面板")}
                        try inspect(panel)
                    }
                    if case .failure=result{NSApp.abortModal()}
                }
            }
            let timeout=Timer(timeInterval:3,repeats:false){_ in
                MainActor.assumeIsolated {
                    result = .failure(Issue("改值超时"))
                    NSApp.abortModal()
                }
            }
            for t in [timer,timeout]{RunLoop.main.add(t,forMode:.modalPanel)}
            defer{timer.invalidate();timeout.invalidate()}
            open()
            guard let result else{throw Issue("未打开改值面板")}
            try result.get()
        }
        func replace(_ p:ValuePanel,_ value:String) {
            p.input.stringValue=value
            p.input.currentEditor()?.string=value
            p.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:p.input))
        }
        let edit={self.editCell(cell)}
        train(true)
        try exercise(edit){p in
            guard !self.busy,!self.running,p.heading.stringValue=="投影权重 W",
                p.position.stringValue=="第 2 行 · 第 2 列",p.input.font?.fontName==mono(14).fontName,
                p.input.stringValue==String(old.at(2)!.data[4]),p.accept.title=="重算",
                p.cancel.keyEquivalent=="\u{1b}", !p.position.frame.intersects(p.heading.frame),
                p.subviews.allSatisfy({p.bounds.contains($0.frame)}) else{throw Issue("改值布局、精度或暂停异常")}
            for bad in ["","nan","infinity","1e80","1.2.3"]{
                replace(p,bad);p.accept.hit()
                guard p.result==nil,!p.errorText.stringValue.isEmpty,self.sheet==old else{throw Issue("非法数值通过")}
            }
            if let editor=p.input.currentEditor() as? NSTextView {
                guard p.control(p.input,textView:editor,doCommandBy:#selector(NSResponder.cancelOperation(_:))) else{throw Issue("Esc 失效")}
            }else{p.cancel.hit()}
        }
        guard sheet==old,grads==frame.grads,values==frame.values else{throw Issue("取消改值误改模型")}
        let revision=liveRevision
        try exercise(edit){$0.accept.hit()}
        guard revision==liveRevision else{throw Issue("同值重算误改画布")}
        try exercise(edit){p in
            replace(p,"  −1.25e-1 ")
            let key=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:p.window!.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
            guard p.performKeyEquivalent(with:key) else{throw Issue("回车失效")}
        }
        let timeout=Date(timeIntervalSinceNow:8)
        while editPending && Date()<timeout {
            try await Task.sleep(nanoseconds:10_000_000)
        }
        guard !editPending,sheet.at(2)?.data[cell.i] == -0.125,frame.values[3] != values[3],frame.grads != grads,
            sheet.step==old.step,history.last==old else{throw Issue("权重更新或重算异常")}
        undo()
        guard sheet==old,grads==frame.grads,values==frame.values else{throw Issue("撤销改值异常")}
        var text:String?
        try exercise({
            text=promptValue(title:"文本输入",subtitle:"原文",initial:"它是新一代",numeric:false){
                if $0.isEmpty{throw Issue("输入为空")}
            }
        }){p in
            replace(p,"");p.accept.hit()
            guard p.result==nil,p.errorText.stringValue=="输入为空" else{throw Issue("文本校验错误")}
            replace(p,"  它是新一代  ");p.accept.hit()
        }
        guard text=="  它是新一代  ",sheet==old else{throw Issue("文本输入异常")}
        print("Value panel PASS · stop, exact values, invalid input, Escape, Return, Metal update, undo, text validation")
    }
}
