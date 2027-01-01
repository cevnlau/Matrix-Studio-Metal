import AppKit
import QuartzCore

enum WorkspaceZoom {
    // These are display points. A long axis must fit too: an area test would
    // turn a tall narrow column into a tiny card while still several screens high.
    static let cardWidth:CGFloat=194,cardHeight:CGFloat=98
    static func tableLimit(_ box:CGRect)->CGFloat {
        min(overviewLimit,cardWidth/max(1,box.width),cardHeight/max(1,box.height))
    }
    static func groupLimit(_ box:CGRect)->CGFloat {
        min(0.20,tableLimit(box))
    }
    private static let overviewPercent = 35
    static let overviewLimit = CGFloat(overviewPercent) / 100
    // An explicit reveal must clear the overview even for an oversized group.
    static let revealMinimum = CGFloat(overviewPercent + 1) / 100
}

// Use the current window's display, including when it moves between screens.
enum DisplayCadence {
    static func range(for limit:Int)->CAFrameRateRange {
        guard limit>0 else{return .default}
        let maximum=Float(limit)
        return CAFrameRateRange(minimum:min(60,maximum),maximum:maximum,preferred:maximum)
    }
    static func match(_ clock:CADisplayLink?,to screen:NSScreen?) {
        guard let clock else{return}
        let desired=range(for:screen?.maximumFramesPerSecond ?? 0)
        if clock.preferredFrameRateRange != desired {clock.preferredFrameRateRange=desired}
    }
}

// Move the camera and fit the miniature frames first. The representation
// changes only once the projected full-size edges have stopped moving.
struct GroupCamera {
    let origin:Pt
    let worldCenter:Pt
    let destination:Pt
    let startZoom:CGFloat
    let endZoom:CGFloat
    static let labels:TimeInterval=0.10
    static let aligned=labels+0.19
    static let crossfade:TimeInterval=0.19
    static let duration=aligned+crossfade
    // Slow display callbacks must still show intermediate opacities.
    static func advance(from phase:TimeInterval,by dt:TimeInterval,shrinking:Bool)->TimeInterval {
        let step=min(max(0,dt),phase<=labels ? labels/6:crossfade/10)
        let next=phase+(shrinking ? -step:step)
        if (phase<labels && next>=labels) || (phase>labels && next<=labels) {return labels}
        if (phase<aligned && next>=aligned) || (phase>aligned && next<=aligned) {return aligned}
        return min(duration,max(0,next))
    }
    func sample(_ elapsed:TimeInterval)->(mag:CGFloat,pan:Pt,alpha:CGFloat,fit:CGFloat,labels:CGFloat){
        func smooth(_ x:CGFloat)->CGFloat {
            let u=min(1,max(0,x))
            // Zero velocity and acceleration both at the join and at rest.
            return min(1,max(0,u*u*u*(10+u*(6*u-15))))
        }
        let progress=smooth((elapsed-Self.labels)/(Self.aligned-Self.labels))
        let labelAlpha=1-smooth(elapsed/Self.labels)
        let z=progress==1 ? endZoom:startZoom*pow(endZoom/startZoom,progress)
        let x=progress==1 ? destination.x:origin.x+(destination.x-origin.x)*progress
        let y=progress==1 ? destination.y:origin.y+(destination.y-origin.y)*progress
        let fit=endZoom==startZoom ? progress:(z-startZoom)/(endZoom-startZoom)
        let alpha=smooth((elapsed-Self.aligned)/Self.crossfade)
        return (z,Pt(x:x-worldCenter.x*z,y:y-worldCenter.y*z),alpha,min(1,max(0,fit)),labelAlpha)
    }
}

final class CanvasMotion:NSObject {
    private weak var board:Canvas?
    private var link:CADisplayLink?
    private var lastTick:TimeInterval=0
    private let camera:GroupCamera
    private let id:Int?
    private let size:NSSize
    let followsGesture:Bool
    // One timeline, from the overview to the detail view. Retracing the
    // last painted phase keeps both geometry and material continuous.
    private var phase:TimeInterval
    private var from:TimeInterval
    private(set) var shrinking:Bool
    private(set) var startZoom:CGFloat
    // Some tables may still be full size while others are already cards.
    // Cache both endpoint layouts once, just as for a full-detail handoff.
    private(set) var expandedOverview:OverviewGraph?
    private(set) var expandedZoom:CGFloat=1
    private(set) var boundary:CGFloat?
    private(set) var commonCards=[Int:OverviewGraph.Card]()
    private(set) var changing=Set<Int>()
    func configureUpper(boundary:CGFloat,zoom:CGFloat,pan:Pt) {
        guard let board else{return}
        self.boundary=boundary
        expandedZoom=zoom
        if board.usesOverview(at:zoom) {
            let graph=expandedOverview ?? OverviewGraph()
            graph.update(board,at:zoom,pan:pan)
            expandedOverview=graph
        }else{expandedOverview=nil}
        compareLayouts()
    }
    private func compareLayouts(){
        changing.removeAll(keepingCapacity:true)
        commonCards.removeAll(keepingCapacity:true)
        guard let board,let upper=expandedOverview else{return}
        let cards=Dictionary(uniqueKeysWithValues:upper.cards.map{($0.id,$0)})
        for card in board.overviewGraph.cards {
            if let match=cards[card.id],match.detailed==card.detailed{commonCards[card.id]=match}
            else{changing.insert(card.id)}
        }
    }
    func changes(_ id:Int)->Bool {expandedOverview==nil || changing.contains(id)}
    func followMixed(zoom:CGFloat,pan:Pt)->Bool {
        guard let boundary,let board else{return false}
        let small=zoom<=boundary
        if small {
            board.overviewGraph.update(board,at:zoom,pan:pan)
            compareLayouts()
        }else{
            configureUpper(boundary:boundary,zoom:zoom,pan:pan)
        }
        follow(overview:small,zoom:zoom,pan:pan)
        return true
    }
    var targetZoom:CGFloat {followsGesture ? (board?.mag ?? camera.endZoom):camera.endZoom}
    private(set) var applying=false
    private(set) var detailAlpha:CGFloat=0
    private(set) var labelAlpha:CGFloat=1
    private(set) var fit:CGFloat=0

    init(_ board:Canvas,camera:GroupCamera,group:Int?=nil,gesture:Bool=false,shrinking:Bool=false){
        self.board=board
        self.camera=camera
        self.id=group
        self.followsGesture=gesture
        self.shrinking=shrinking
        startZoom=camera.startZoom
        phase=shrinking ? GroupCamera.duration:0
        from=phase
        fit=shrinking ? 1:0
        detailAlpha=fit
        labelAlpha=1-fit
        size=board.workArea.size
    }
    func begin(){
        guard let board else{return}
        let clock=board.displayLink(target:self,selector:#selector(frame(_:)))
        link=clock
        matchScreen()
        lastTick=CACurrentMediaTime()
        clock.add(to:.main,forMode:.common)
    }
    func matchScreen(){DisplayCadence.match(link,to:board?.window?.screen)}
    func invalidate(){
        link?.invalidate()
        link=nil
    }

    func follow(overview:Bool,zoom:CGFloat,pan:Pt){
        if shrinking != overview {
            from=phase
            lastTick=CACurrentMediaTime()
            shrinking=overview
        }
        if overview {startZoom=zoom}
        setCamera(zoom:zoom,pan:pan)
    }
    // A held pinch keeps its own world anchor. It never restarts the border clock.
    func setCamera(zoom:CGFloat,pan:Pt) {
        guard let board else{return}
        applying=true
        let stationary=board.pan==pan
        board.mag=zoom
        board.pan=pan
        if stationary {board.alignPanes()}
        applying=false
        board.s.root.buttons["zoom"]?.title=zoom<0.01 ? String(format:"%.1f%%",zoom*100):"\(Int((zoom*100).rounded()))%"
        board.needsDisplay=true
    }
    func render(at elapsed:TimeInterval){
        present(min(GroupCamera.duration,max(0,from+(shrinking ? -elapsed:elapsed))))
    }
    private func present(_ time:TimeInterval){
        guard let board,board.groupMotion===self else{return}
        phase=time
        let sample=camera.sample(phase)
        // The glass backings are laid out by pan.didSet, so both values
        // must be updated before the camera for this same frame.
        labelAlpha=sample.labels
        detailAlpha=sample.alpha
        fit=sample.fit
        if followsGesture {setCamera(zoom:board.mag,pan:board.pan)}
        else {setCamera(zoom:sample.mag,pan:sample.pan)}
    }
    @objc private func frame(_ clock:CADisplayLink){
        guard let board,board.groupMotion===self else{invalidate();return}
        let group=id.flatMap{key in board.s.sheet.groups?.first{$0.id==key}}
        guard (id==nil || group != nil),board.workArea.size==size,board.window?.isVisible==true else {
            board.stopGroupMotion();return
        }
        let next=GroupCamera.advance(from:phase,by:clock.targetTimestamp-lastTick,shrinking:shrinking)
        lastTick=clock.targetTimestamp
        present(next)
        if shrinking ? next==0:next==GroupCamera.duration {
            board.stopGroupMotion()
            if !shrinking,let group {board.focusGroup(group)}
        }
    }
}

extension Canvas {
    func stopGroupMotion(refreshHits:Bool=false){
        guard let motion=groupMotion else{return}
        motion.invalidate()
        groupMotion=nil
        alignPanes()
        needsDisplay=true
        if refreshHits {displayIfNeeded()}
    }
    var supportsOverviewMotion:Bool {
        window?.isVisible==true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var canAnimateOverview:Bool {inOverview && supportsOverviewMotion}
    // Respect the actual display size of each item. A change of scale
    // inside one representation should not start or reset an animation.
    func animatePartialOverview(to z:CGFloat,offset:Pt,anchor:Pt,gesture:Bool)->Bool {
        guard inOverview,mag != z,usesOverview(at:z),supportsOverviewMotion else{return false}
        let shrinking=z<mag,small=min(mag,z),large=max(mag,z)
        var boundary:CGFloat?
        func crossing(_ limit:CGFloat){
            guard small<=limit,limit<large else{return}
            if let old=boundary {boundary=shrinking ? max(old,limit):min(old,limit)}
            else{boundary=limit}
        }
        for table in s.sheet.tiles {crossing(WorkspaceZoom.tableLimit(rect(table)))}
        for group in s.sheet.groups ?? [] {crossing(WorkspaceZoom.groupLimit(groupBox(group)))}
        guard let boundary else{return false}
        let lowPan=shrinking ? offset:pan,highPan=shrinking ? pan:offset
        let world=world(anchor)
        let lower=Pt(x:world.x*small+lowPan.x,y:world.y*small+lowPan.y)
        let upper=Pt(x:world.x*large+highPan.x,y:world.y*large+highPan.y)
        overviewGraph.update(self,at:small,pan:lowPan)
        let camera=GroupCamera(origin:lower,worldCenter:world,destination:upper,startZoom:small,endZoom:large)
        let motion=CanvasMotion(self,camera:camera,gesture:gesture,shrinking:shrinking)
        motion.configureUpper(boundary:boundary,zoom:large,pan:highPan)
        groupMotion=motion
        if gesture {motion.setCamera(zoom:z,pan:offset)}
        motion.begin()
        return true
    }
    func enterGroup(_ group:TileGroup){
        stopGroupMotion()
        let box=groupBox(group)
        guard !box.isEmpty else{return}
        guard canAnimateOverview else{focusGroup(group);return}
        animateOverviewEntry(box,groupID:group.id)
    }
    func animateOverviewEntry(_ box:Rect,groupID:Int?=nil){
        let projected=screen(box)
        let camera=GroupCamera(origin:Pt(x:projected.midX,y:projected.midY),
            worldCenter:Pt(x:box.midX,y:box.midY),destination:Pt(x:bounds.midX,y:workArea.midY),
            startZoom:mag,endZoom:groupZoom(for:box))
        arrangePorts()
        let motion=CanvasMotion(self,camera:camera,group:groupID)
        groupMotion=motion
        motion.begin()
    }
}
