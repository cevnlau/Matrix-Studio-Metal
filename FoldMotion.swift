import AppKit
import QuartzCore

// One reversible timeline for the workspace strip and both validation panels.
// Keep the handle/header live. Only the reveal extent and body opacity change.
final class FoldMotion:NSObject {
    private let duration:CFTimeInterval=0.23
    private var link:CADisplayLink?
    private var phase:Double=1,goal:Double=1
    private var last:CFTimeInterval=0
    private var paint:(()->Void)?
    private(set) var progress:CGFloat=1
    var animating:Bool {link != nil}

    func setExpanded(_ expanded:Bool,in view:NSView,animated:Bool=true,update:@escaping ()->Void){
        goal=expanded ? 1:0
        guard animated,phase != goal,view.window != nil,!view.isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{
            finish()
            update()
            return
        }
        link?.invalidate()
        let clock=view.displayLink(target:self,selector:#selector(tick(_:)))
        link=clock
        paint=update
        last=CACurrentMediaTime()
        DisplayCadence.match(clock,to:view.window?.screen)
        clock.add(to:.main,forMode:.common)
        // An occluded/minimized window can stop delivering display callbacks.
        DispatchQueue.main.asyncAfter(deadline:.now()+duration+0.10){[weak self,weak clock] in
            guard let self,let clock,self.link === clock else{return}
            let callback=self.paint
            self.finish()
            callback?()
        }
        update()
    }
    @objc private func tick(_ clock:CADisplayLink){
        guard link === clock else{return}
        let now=max(last,clock.targetTimestamp)
        let delta=(now-last)/duration
        last=now
        phase=goal==1 ? min(1,phase+delta):max(0,phase-delta)
        progress=CGFloat(phase*phase*(3-2*phase))
        let callback=paint
        if phase==goal {finish()}
        callback?()
    }
    private func finish(){
        link?.invalidate()
        link=nil
        paint=nil
        phase=goal
        progress=CGFloat(goal)
    }
}
