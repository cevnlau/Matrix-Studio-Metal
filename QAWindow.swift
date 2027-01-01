import AppKit

extension NSWindow {
    // Isolated --verify processes have no reason to take keyboard or mouse focus.
    static var isVerification:Bool {CommandLine.arguments.contains("--verify")}
    func presentBehindDesktop(){
        precondition(NSWindow.isVerification)
        if let panel = self as? NSPanel {
            panel.isFloatingPanel=false
            panel.hidesOnDeactivate=false
        }
        ignoresMouseEvents=true
        animationBehavior = .none
        collectionBehavior = [.ignoresCycle,.transient]
        level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        if !isVisible {orderBack(nil)}
        layoutIfNeeded();displayIfNeeded()
    }
    func prepareVerificationModal(){
        guard Self.isVerification else{return}
        // A modal session may raise the window level. Render only its backing view.
        alphaValue=0
        presentBehindDesktop()
    }
    static func verificationPanel(_ vc:NSViewController)->NSPanel {
        let panel=NSPanel(contentRect:vc.view.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.backgroundColor = .clear
        panel.isOpaque=false
        panel.contentViewController=vc
        panel.center()
        panel.presentBehindDesktop()
        return panel
    }
    func presentStudioWindow(){
        if Self.isVerification {presentBehindDesktop()}
        else {makeKeyAndOrderFront(nil)}
    }
}
