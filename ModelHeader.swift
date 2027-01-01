import AppKit

// The model owns these controls so its controller keeps the prompt delegate and
// actions even when the shared validation panel is hidden or reopened.
final class ModelHeader:Overlay {
    let graph=ModelGraph()
    let showValidation=StudioButton(.secondary,"实时验证","chart.bar.fill"){}
    let go=StudioButton(.secondary,"推理一步","forward.end.fill"){}
    let continuous=StudioButton(.primary,"连续推理","play.fill"){}
    var streaming=false
    private(set) var isWorking=false
    private(set) var awaitingFirstFrame=false
    let prompt=PromptEditor()
    weak var validation:ValidationPanel?
    let structure=ProjectSummaryView()
    let heading=label("打开模型",13,white)
    private let notice=label("",11,Chrome.multiple)
    private(set) var output:String?
    private(set) var progress=""
    private(set) var failure:String?
    private(set) var folder:ModelDirectory?
    private(set) var run:ModelRun?
    private var evaluatedPrompt:String?
    private var weights:ModelSnapshot?
    override init(frame:Rect){
        super.init(frame:frame)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.font=ui(13,.semibold)
        for v in [heading,notice,showValidation] as [NSView]{addSubview(v)}
        working(nil)
    }
    required init?(coder:NSCoder){fatalError()}
    override func layout(){
        super.layout()
        let w=bounds.width,x:CGFloat=frame.minY>40 ? 16:92
        put(showValidation,w-129,7,114,38)
        let edge=showValidation.isHidden ? w:showValidation.frame.minX
        let width=max(0,edge-x-16)
        let noticeWidth=notice.isHidden ? 0:min(width*0.45,ceil(notice.intrinsicContentSize.width)+6)
        let nameWidth=max(0,width-noticeWidth-(noticeWidth>0 ? 16:0))
        put(heading,x,bounds.midY-10,nameWidth,20)
        put(notice,x+width-noticeWidth,bounds.midY-10,noticeWidth,20)
    }
    func working(_ state:String?,error:String?=nil){
        let busy=state != nil,ready=folder != nil && !prompt.stringValue.isEmpty
        isWorking=busy
        (superview as? Root)?.syncArrangement()
        let stopping=busy && streaming
        go.title=busy && !streaming ? "停止":"推理一步"
        go.icon=busy && !streaming ? "stop.fill":"forward.end.fill"
        continuous.title=stopping ? "停止":"连续推理"
        continuous.icon=stopping ? "stop.fill":"play.fill"
        go.isEnabled=busy ? !streaming:ready
        continuous.isEnabled=busy ? streaming:ready
        for button in [go,continuous]{button.setAccessibilityLabel(button.title);button.toolTip=button.title}
        prompt.isEnabled = !busy && folder != nil
        let status=error ?? state ?? ""
        notice.textColor=error==nil ? muted:Chrome.multiple
        notice.stringValue=status;notice.toolTip=status
        notice.isHidden=notice.stringValue.isEmpty
        needsLayout=true
        if !busy {awaitingFirstFrame=false}
        failure=error
        if output==nil {progress=state ?? ""}
        validation?.sync()
    }
    func presentGenerated(_ text:String,count:Int,reason:String?,refresh:Bool=true){
        output=text
        let status:String
        switch reason {
        case "eos":status="生成完成"
        case "limit":status="达到上限"
        case "stopped":status="已停止"
        default:status="生成中"
        }
        progress="\(status)   ·   \(count) 词元"
        if refresh{validation?.sync()}
    }
    private func clearGenerated(){
        output=nil;progress="";failure=nil
    }
    private func summary(){
        guard let folder else{return}
        structure.display(.model(folder,run))
    }
    func reset(){
        streaming=false;awaitingFirstFrame=false;clearGenerated()
        folder=nil;run=nil;weights=nil;evaluatedPrompt=nil
        heading.stringValue="打开模型";heading.toolTip=nil;structure.display(nil)
        working(nil)
    }
    func present(_ folder:ModelDirectory,file:URL,run:ModelRun?=nil){
        let base=ModelSnapshot(folder,nil)
        present(run.map{ModelSnapshot(folder,$0)} ?? base,file:file,weights:base)
    }
    func present(_ initial:ModelSnapshot,file:URL,weights:ModelSnapshot){
        clearGenerated()
        self.weights=weights
        folder=initial.directory;run=initial.trace
        evaluatedPrompt=run == nil ? nil:prompt.stringValue
        heading.stringValue=file.deletingPathExtension().lastPathComponent;heading.toolTip=file.path
        needsLayout=true
        graph.install(initial,reset:true);summary()
        validation?.sync()
    }
    func present(_ run:ModelRun){
        guard let folder else{return}
        present(ModelSnapshot(folder,run))
    }
    func present(_ snapshot:ModelSnapshot,predecessor:ModelRun?=nil,prepared:ModelMeasurements.PreparedGradient?=nil){
        guard let next=snapshot.trace else{return}
        awaitingFirstFrame=false
        let continuing=streaming && run != nil
        run=next;evaluatedPrompt=prompt.stringValue
        // Publish text, probability table and path together on this UI turn.
        if streaming,let text=next.generated,let count=next.generatedCount {
            presentGenerated(text,count:count,reason:next.finishReason,refresh:false)
        } else {clearGenerated()}
        graph.install(snapshot,reset:false,stream:continuing,predecessor:predecessor,prepared:prepared)
        summary()
        validation?.sync()
    }
    func prepareRun(){
        // Keep a complete last frame until this request actually publishes.
        // A restart may be cancelled before even the first token is available.
        if evaluatedPrompt != prompt.stringValue {clearRun()}
        awaitingFirstFrame=true
    }
    func clearRun(){
        awaitingFirstFrame=false;evaluatedPrompt=nil
        clearGenerated()
        if run != nil,let weights {
            run=nil;graph.install(weights,reset:false);summary()
        }
        validation?.sync()
    }
}
