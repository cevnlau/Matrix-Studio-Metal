import AppKit

// A single training loop drives both the canvas and the menu bar. The menu
// survives a pause while the project window is out of sight.
final class TrainingStatus:NSObject,NSMenuDelegate {
    private unowned let studio:Studio
    private(set) var slot:NSStatusItem?
    private var activity:NSObjectProtocol?
    private let menu=NSMenu()
    private let project=NSMenuItem(),progress=NSMenuItem()
    private let toggle=NSMenuItem(title:"暂停训练",action:#selector(pauseOrResume),keyEquivalent:"")
    private var lastRunning:Bool?
    private var lastStep:Int?
    init(_ s:Studio){
        studio=s
        super.init()
        menu.delegate=self
        menu.autoenablesItems=false
        project.isEnabled=false;progress.isEnabled=false
        menu.addItem(project);menu.addItem(progress)
        menu.addItem(.separator())
        toggle.target=self;menu.addItem(toggle)
        menu.act("显示工作室"){[weak s] in s?.showWorkspace()}
        menu.addItem(.separator())
        menu.act("退出 Matrix Studio Metal"){NSApp.terminate(nil)}
    }
    private static func glyph(_ live:Bool)->NSImage {
        let icon=NSImage(size:NSSize(width:24,height:18),flipped:false){ _ in
            NSColor.black.setFill()
            for (i,h) in [6,13,9,16].enumerated(){
                NSBezierPath(roundedRect:Rect(x:CGFloat(1+4*i),y:9-CGFloat(h)/2,width:2.4,height:CGFloat(h)),xRadius:1.2,yRadius:1.2).fill()
            }
            if live {
                let marker=NSBezierPath()
                marker.move(to:Pt(x:17,y:5))
                marker.line(to:Pt(x:23,y:9))
                marker.line(to:Pt(x:17,y:13))
                marker.close();marker.fill()
            }else{
                for x in [17,21] {Rect(x:x,y:5,width:2,height:8).fill()}
            }
            return true
        }
        icon.isTemplate=true
        return icon
    }
    func sync(){
        let s=studio,live=s.running
        if live && activity==nil {
            activity=ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,reason:"MSM · Metal 训练")
        }else if !live {endActivity()}
        if !live && (slot == nil || !s.workspaceInBackground) {stop();return}
        if slot==nil {
            let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
            item.menu=menu
            if s.testing {item.isVisible=false}
            slot=item
        }
        if lastRunning != live {
            slot?.button?.image=Self.glyph(live)
            toggle.title=live ? "暂停训练":"继续训练"
            toggle.image=NSImage(systemSymbolName:live ? "pause.fill":"play.fill",accessibilityDescription:nil)
            lastRunning=live;lastStep=nil
        }
        toggle.isEnabled=live || (s.plan.ready && !s.busy)
        if lastStep != s.sheet.step || project.title != s.windowDisplayName {
            project.title=s.windowDisplayName
            let loss=s.frame.loss.map{num($0)} ?? "—"
            progress.title="第 "+String(s.sheet.step)+" 步    Loss  "+loss
            let label="MSM · "+(live ? "训练中":"已暂停")+" · "+progress.title
            slot?.button?.toolTip=label
            slot?.button?.setAccessibilityLabel(label)
            lastStep=s.sheet.step
        }
    }
    func menuNeedsUpdate(_ menu:NSMenu){sync()}
    @objc private func pauseOrResume(){
        if studio.running {studio.stop()}
        else if !studio.busy && studio.plan.ready {studio.train(true)}
        sync()
    }
    private func endActivity(){
        if let activity {ProcessInfo.processInfo.endActivity(activity);self.activity=nil}
    }
    func stop(){
        endActivity()
        if let slot {NSStatusBar.system.removeStatusItem(slot);self.slot=nil}
        lastRunning=nil;lastStep=nil
    }
}

extension Studio {
    var workspaceInBackground:Bool {
        !window.isVisible || window.isMiniaturized || NSApp.isHidden
    }
    func showWorkspace(){
        if testing {window.presentBehindDesktop();trainingStatus?.sync();return}
        NSApp.unhide(nil)
        if window.isMiniaturized {window.deminiaturize(nil)}
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        trainingStatus?.sync()
    }
    func sendTrainingToBackground(){
        guard running else{return}
        inspecting?.close()
        pendingInspector?.close()
        lossWindow?.close()
        viewer.close()
        autosave()
        canvas.pulses.stop()
        window.orderOut(nil)
        trainingStatus?.sync()
    }
    func windowShouldClose(_ sender:NSWindow)->Bool{
        guard sender===window else{return true}
        if windowGroup==nil,let viewer=assistant.viewer,viewer.isPresented{viewer.close();return false}
        if running {sendTrainingToBackground();return false}
        return confirmChanges(closing:true)
    }
    func windowDidChangeOcclusionState(_ n:Notification) {
        guard !testing,let w=n.object as? NSWindow,w===window else{return}
        if !w.occlusionState.contains(.visible) {canvas.pulses.stop()}
        else {
            if running {canvas.needsDisplay=true}
            root.validation?.sync()
        }
    }
    func windowDidBecomeKey(_ n:Notification){
        windowGroup?.activate(self)
        trainingStatus?.sync()
    }
}
