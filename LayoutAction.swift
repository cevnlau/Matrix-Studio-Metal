import AppKit

// A model's display session cannot undo a training Sheet. Retain only the
// coordinates for this path, tied to the exact revision last shown.
struct ModelArrangement {
    var positions:[Pt]
    var revision:Int
    // Keep only the alternate geometry. WireLayout.update checks all bounds
    // and sources before reuse, even when the model frame has been refreshed.
    var routing:WireLayout
    var redo=false
}

extension Canvas {
    static let arrangementSymbol="square.grid.2x2"

    var canAutoArrange:Bool {
        guard canSelectAll,!s.busy,!s.running else{return false}
        if let model {
            return model.session===s && !model.path.nodes.isEmpty && s.root.modelView?.isWorking != true
        }
        return s.feed==nil && s.canAutosave && !s.projectChanges.closed
    }

    @discardableResult func autoArrange()->Bool {
        guard canAutoArrange,window?.attachedSheet==nil,NSApp.modalWindow==nil else{return false}
        guard let plan=autoLayoutPlan() else {
            let message="排布超出工作区坐标范围，已保留原位置"
            if let model{s.root.notice.show(message,model:model)}else{s.tell(message)}
            return false
        }
        endSelectionMove()
        guard plan.hasChanges else{showArrangement(persist:false);return false}
        if let model {
            let original=s.sheet.tiles.map{Pt(x:$0.x,y:$0.y)}
            plan.apply(to:&s.sheet)
            model.layout.arrangement=ModelArrangement(positions:original,revision:s.liveRevision,routing:routing)
            routing=WireLayout()
        }else{
            s.remember(arranging:true)
            plan.apply(to:&s.sheet)
        }
        showArrangement()
        return true
    }

    func canUndoModelArrangement(_ redo:Bool)->Bool {
        guard canAutoArrange,let action=model?.layout.arrangement else{return false}
        return action.redo==redo && action.revision==s.liveRevision && action.positions.count==s.sheet.tiles.count
    }

    func undoModelArrangement(_ redo:Bool){
        guard canUndoModelArrangement(redo),let layout=model?.layout,var action=layout.arrangement else{return}
        endSelectionMove()
        var tiles=s.sheet.tiles
        for i in tiles.indices {
            let prior=Pt(x:tiles[i].x,y:tiles[i].y)
            tiles[i].x=action.positions[i].x;tiles[i].y=action.positions[i].y
            action.positions[i]=prior
        }
        s.sheet.tiles=tiles
        swap(&routing,&action.routing)
        action.revision=s.liveRevision;action.redo.toggle()
        layout.arrangement=action
        showArrangement()
    }

    func showArrangement(persist:Bool=true) {
        stopGroupMotion()
        s.inspecting?.close()
        s.root.navigator.end()
        clearFlowHover();plotHover=nil;hoveredSource=nil;hits=[]
        s.root.deck.invalidateSurfaces()
        if detail==nil{fit(arranged:true)}else{s.refresh()}
        if persist{s.autosave()}
    }

    // Keep the editor, prompt selection and dock in place. Frame the graph
    // in the remaining space, including when the validation panel is on the left.
    var arrangementArea:Rect {
        let area=workArea
        guard let host=(s.root.modelValidation ?? s.root.validation)?.host,
              !host.isHidden,host.frame.width>0 else{return area}
        let box=convert(host.bounds,from:host)
        let left=box.midX<area.midX
        let x=left ? box.maxX:area.minX
        let width=left ? area.maxX-x:box.minX-x
        return width>100 ? Rect(x:x,y:area.minY,width:width,height:area.height):area
    }
}

extension Root {
    func syncArrangement(){
        let enabled=canvas.canAutoArrange
        if buttons["arrange"]?.isEnabled != enabled {buttons["arrange"]?.isEnabled=enabled}
        arrangementItem?.isEnabled=enabled
    }
}

extension Sheet {
    // Restoring the recorded coordinates leaves the selection, last two
    // numerical frames and any subsequent display-only changes intact.
    func usingPositions(of prior:Sheet)->Sheet? {
        guard tiles.map(\.id)==prior.tiles.map(\.id),plots?.map(\.id)==prior.plots?.map(\.id) else{return nil}
        var next=self
        for i in tiles.indices {
            next.tiles[i].x=prior.tiles[i].x;next.tiles[i].y=prior.tiles[i].y
        }
        if var plots,let saved=prior.plots {
            for i in plots.indices {plots[i].x=saved[i].x;plots[i].y=saved[i].y}
            next.plots=plots
        }
        return next
    }
}
