import Foundation

// Plan and execute against value snapshots. No Canvas, NSView or mutable
// Studio state is accessed on the worker, even when validation also runs.
struct EditEvaluation {
    var sheet:Sheet
    var plan:Plan
    let frame:Frame
    var changes=[Int:[Float]]()
    var peaks=[Int:Float]()

    static func evaluate(_ draft:Sheet,engine:MetalEngine,against original:Sheet?,
                         previous:Frame?=nil,check:()throws->Void={})throws->EditEvaluation {
        var candidate=draft
        try candidate.resolveSamples(at:candidate.step)
        let plan=try candidate.plan()
        try check()
        let (_,frame)=try engine.run(candidate,plan)
        try check()
        if let original,!original.sameExperiment(as:candidate) {
            if candidate.step>0,let reason=candidate.lossBoundary(comparedTo:original) {
                candidate.lossState?.markChange(reason)
            }
            candidate.schedule?.completed=0
            if let sample=candidate.lossState?.sample,(try? candidate.validationSheet(sample).plan()) == nil {
                candidate.lossState?.sample=nil
            }
        }
        try check()
        candidate=try engine.measured(candidate,frame:frame,using:plan)
        var result=EditEvaluation(sheet:candidate,plan:plan,frame:frame)
        if let previous {
            for (id,values) in frame.values {
                try check()
                guard let before=previous.values[id],before.count==values.count else{continue}
                let delta=zip(values,before).map(-)
                result.changes[id]=delta
                result.peaks[id]=delta.reduce(0){max($0,abs($1))}
            }
        }
        return result
    }
}

// The only mutable cross-queue state is the cancellation flag. An obsolete
// request may finish its current Metal command, but cannot publish a result.
final class EditRequest {
    let project:String
    let revision:Int
    let base:Sheet
    let edits:[Int:Tile]
    let affected:Set<Int>
    private let lock=NSLock()
    private var cancelled=false

    init(_ base:Sheet,project:String,revision:Int,edits:[Int:Tile]){
        self.base=base;self.project=project;self.revision=revision;self.edits=edits
        var edges=[Int:[Int]]()
        for original in base.tiles {
            let tile=edits[original.id] ?? original
            for source in tile.wires.compactMap({$0}) {edges[source,default:[]].append(tile.id)}
        }
        var seen=Set(edits.keys)
        if edits.values.contains(where:{$0.inputRole == .text}),let labels=base.textGraph?.labels {
            seen.insert(labels.id)
        }
        var todo=Array(seen)
        while let id=todo.popLast() {
            for dst in edges[id] ?? [] where seen.insert(dst).inserted {todo.append(dst)}
        }
        affected=seen
    }
    func cancel(){lock.withLock{cancelled=true}}
    func check()throws{if lock.withLock({cancelled}) {throw CancellationError()}}

    func draft(on sheet:Sheet)->Sheet {
        var result=sheet
        for i in result.tiles.indices {
            let original=sheet.tiles[i]
            guard var edited=edits[original.id] else{continue}
            edited.keepView(of:original)
            result.tiles[i]=edited
        }
        return result
    }

    func calculate(_ engine:MetalEngine,previous:Frame)throws->EditEvaluation {
        try check()
        var next=draft(on:base)
        for tile in edits.values where tile.inputRole == .text {
            guard let value=tile.sourceString else{throw Issue("原文无效")}
            try next.setInputText(value,source:tile.id)
        }
        try check()
        return try EditEvaluation.evaluate(next,engine:engine,against:base,previous:previous,check:check)
    }
}

private extension Tile {
    mutating func keepView(of tile:Tile){
        x=tile.x;y=tile.y;viewW=tile.viewW;viewH=tile.viewH
        tintID=tile.tintID;axesFlipped=tile.axesFlipped;folded=tile.folded
    }
}

final class EditPipeline {
    let queue=DispatchQueue(label:"MSM.project.edit",qos:.userInitiated)
    private(set) var current:EditRequest?
    var showing=false
    func cancel(){
        current?.cancel();current=nil;showing=false
    }
    func submit(_ request:EditRequest,engine:MetalEngine,previous:Frame,
                publish:@escaping (EditRequest,Result<EditEvaluation,Error>)->Void) {
        current?.cancel()
        current=request
        // Enqueued obsolete work must not retain a complete draft per keystroke.
        queue.async { [weak self,weak request] in
            guard let request else{return}
            let result=Result{try request.calculate(engine,previous:previous)}
            DispatchQueue.main.async { [weak self] in
                guard let self,self.current===request else{return}
                self.current=nil;self.showing=false
                publish(request,result)
            }
        }
    }
}

extension Studio {
    var editPending:Bool {editPipeline.current != nil}
    var showsEditStatus:Bool {editPipeline.showing}
    var editDraft:Sheet {editPipeline.current?.draft(on:sheet) ?? sheet}
    func isUpdating(_ id:Int)->Bool {editPipeline.current?.affected.contains(id)==true}
    func pendingTile(_ id:Int)->Tile? {editPipeline.current?.edits[id]}

    func submitEdit(_ draft:Sheet,id:Int)throws {
        guard feed==nil,!projectChanges.closed,let tile=draft.at(id),sheet.at(id) != nil else{
            throw Issue("原表已变化，请重新选择")
        }
        stop()
        var edits=editPipeline.current?.edits ?? [:]
        edits[id]=tile
        let request=EditRequest(sheet,project:liveProject,revision:liveRevision,edits:edits)
        note=""
        editPipeline.submit(request,engine:engine,previous:frame){ [weak self] completed,result in
            self?.finishEdit(completed,result)
        }
        if editPipeline.showing {canvas.needsDisplay=true}
        else{
            DispatchQueue.main.asyncAfter(deadline:.now()+0.09){ [weak self,weak request] in
                guard let self,let request,self.editPipeline.current===request else{return}
                self.editPipeline.showing=true
                self.canvas.needsDisplay=true
            }
        }
    }

    private func finishEdit(_ request:EditRequest,_ result:Result<EditEvaluation,Error>){
        guard liveProject==request.project,feed==nil,!projectChanges.closed else{return}
        do {
            var evaluated=try result.get()
            if liveRevision != request.revision {
                // Moving, grouping, resizing or tinting may have happened during the
                // compute. Merge only presentation data from the live project.
                let base=request.base
                guard sheet.step==base.step,sheet.sameExperiment(as:base),
                      sheet.inputText==base.inputText,sheet.lossState==base.lossState,
                      sheet.schedule==base.schedule,sheet.rate==base.rate
                else{throw Issue("工程已变化，已取消本次重算")}
                for i in sheet.tiles.indices {
                    evaluated.sheet.tiles[i].keepView(of:sheet.tiles[i])
                }
                evaluated.sheet.groups=sheet.groups
                evaluated.sheet.plots=sheet.plots
                evaluated.sheet.validationBinding=sheet.validationBinding
                evaluated.sheet.traceReports=sheet.traceReports
                evaluated.sheet.archiveName=sheet.archiveName
                let tiles=Dictionary(uniqueKeysWithValues:evaluated.sheet.tiles.map{($0.id,$0)})
                for i in evaluated.plan.sequence.indices {
                    let id=evaluated.plan.sequence[i].id
                    if let current=tiles[id]{evaluated.plan.sequence[i]=current}
                }
            }
            guard evaluated.sheet != sheet else{refresh();return}
            remember()
            inspecting?.close()
            if let k=selected,!(evaluated.plan.shapes[k.id].map{(0..<$0.count).contains(k.i)} ?? false){
                clearSelection()
            }
            update(evaluated.sheet,evaluated.plan,evaluated.frame,true,edit:evaluated)
            if request.edits.values.contains(where:{$0.inputRole == .text}){autosave()}
        }catch{tell(error.localizedDescription)}
    }
}
