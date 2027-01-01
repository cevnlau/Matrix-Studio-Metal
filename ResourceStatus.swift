import AppKit
import Metal

// Column positions stay fixed as utilization changes. Keep the plain text for
// accessibility and the same native field as the popover anchor.
final class ResourceLine:NSTextField {
    static let lineWidth:CGFloat=336
    private var columns=[String]()
    func display(_ items:[String]){
        let label=items.joined(separator:"  ")
        guard label != stringValue else{return}
        stringValue=label
        columns=items.map{item in
            // Leave a little air between the numeric keyline and its unit.
            guard let unit=item.last,"%KMG".contains(unit) else{return item}
            return String(item.dropLast())+"\u{2009}"+String(unit)
        }
        needsDisplay=true
    }
    override func draw(_ dirtyRect:Rect){
        guard columns.count==4,bounds.width>0 else{return}
        let step=bounds.width/CGFloat(columns.count)
        let face:NSFont
        if step>=80 {face=font ?? ui(10.5)}
        else if step>=72 {face = .monospacedDigitSystemFont(ofSize:10,weight:.medium)}
        else {face = .systemFont(ofSize:10,weight:.medium,width:.condensed)}
        // Give Metal and memory more room than the two percentages.
        let compact=step<78
        let edges:[CGFloat]=compact ? [0,0.233,0.466,0.72,1]:[0,0.25,0.50,0.75,1]
        for (i,item) in columns.enumerated() {
            let x=bounds.minX+round(edges[i]*bounds.width)
            if i>0 {
                line(Pt(x:round(x),y:bounds.midY-5),Pt(x:round(x),y:bounds.midY+5),C.white.withAlphaComponent(0.12))
            }
            let cell=Rect(x:x,y:bounds.minY,width:round(edges[i+1]*bounds.width)-x,height:bounds.height)
            metricText(item,cell.insetBy(dx:compact ? 2:3,dy:1),face,muted,.center)
        }
    }
}

final class ResourceStatus:NSObject {
    let sampler:ResourceSampler
    let popover=NSPopover()
    private let panel=ResourceReadout(frame:Rect(x:0,y:0,width:328,height:296))
    let summary=ResourceLine(labelWithString:"")
    private var latest=[String:Any]()
    private var timer:Timer?
    init(device:MTLDevice){
        sampler=ResourceSampler(device:device)
        super.init()
        let controller=NSViewController()
        controller.view=panel
        popover.appearance=NSAppearance(named:.darkAqua)
        popover.contentViewController=controller
        popover.behavior = .transient
    }
    func install(){
        guard timer==nil else{return}
        summary.font = NSFont.monospacedDigitSystemFont(ofSize:10.5,weight:.medium)
        summary.isSelectable=false
        summary.toolTip="整机 CPU 与 GPU 使用率 · 系统已用内存 · MSM 的 Metal 已分配内存"
        refresh()
        let t=Timer(timeInterval:1,repeats:true){[weak self] _ in self?.refresh()}
        t.tolerance=0.12
        RunLoop.main.add(t,forMode:.common)
        timer=t
    }
    func stop(){
        timer?.invalidate();timer=nil
        popover.close()
    }
    private func refresh(){
        latest=sampler.sample()
        panel.data=latest
        fitReadout()
    }
    func fitReadout(){
        let data=latest
        guard !data.isEmpty,summary.bounds.width>0 else{return}
        func usage(_ key:String)->String {
            guard let value=data[key] as? Double,(0...100).contains(value) else{return "—"}
            return String(format:"%.0f%%",value)
        }
        func bytes(_ key:String)->String {
            guard let b=data[key] as? UInt64 else{return "—"}
            let mb=Double(b)/1048576
            if b==0{return "0 B"}
            let value=mb>=1024 ? mb/1024:mb<1 ? mb*1024:mb
            let unit=mb>=1024 ? "G":mb<1 ? "K":"M"
            return String(format:value<99.95 ? "%.1f":"%.0f",value)+unit
        }
        let items=["CPU "+usage("cpuPercent"),"GPU "+usage("gpuPercent"),
                   "内存 "+bytes("memoryUsedBytes"),"Metal "+bytes("metalAllocatedBytes")]
        MainActor.assumeIsolated {summary.display(items)}
    }
    func show(relativeTo anchor:NSView){
        refresh()
        if !popover.isShown {
            popover.show(relativeTo:anchor.bounds,of:anchor,preferredEdge:anchor.isFlipped ? .maxY:.minY)
        }
    }
}
private final class ResourceReadout:Overlay {
    var data=[String:Any](){didSet{needsDisplay=true}}
    override func draw(_ r:Rect){
        let w=bounds.width-36
        func row(_ y:CGFloat,_ left:String,_ right:String,_ major:Bool=false,deviceName:Bool=false){
            let h=Rect(x:18,y:y,width:w,height:20)
            let title=ui(major ? 13:12,major ? .semibold:.medium)
            let ink=major ? white:muted
            let split=min(h.width,metricWidth(left,title)+10)
            let value=Rect(x:h.minX+split,y:y,width:h.width-split,height:h.height)
            metricText(left,h,title,ink)
            if deviceName {
                // The GPU name is a file/device identifier, not telemetry.
                txt(right,value,mono(12,major),ink,.right)
            }else{
                let font=metricWidth(right,mono(12,major))<=value.width ? mono(12,major):mono(10,major)
                metricText(right,value,font,ink,.right)
            }
        }
        func bytes(_ key:String)->String{
            guard let b=data[key] as? UInt64,b>0 else{return data[key] as? UInt64 == 0 ? "0 B":"—"}
            let mb=Double(b)/1048576
            if mb<1 {return String(format:"%.0f KiB",mb*1024)}
            return mb<1024 ? String(format:"%.1f MiB",mb):String(format:"%.2f GiB",mb/1024)
        }
        func percent(_ key:String)->String{(data[key] as? Double).map{String(format:"%.1f%%",$0)} ?? "—"}
        func track(_ y:CGFloat,_ part:String,_ total:String?=nil){
            roundBox(Rect(x:18,y:y,width:w,height:5),2.5,C.white.withAlphaComponent(0.12))
            guard let a=data[part] as? NSNumber else{return}
            let b=total.flatMap{(data[$0] as? NSNumber)?.doubleValue} ?? 100
            guard b>0 && a.doubleValue>0 else{return}
            roundBox(Rect(x:18,y:y,width:min(w,max(1,w*CGFloat(a.doubleValue/b))),height:5),2.5,Chrome.focus)
        }
        row(13,"系统资源",data["device"] as? String ?? "Metal",true,deviceName:true)
        line(Pt(x:18,y:43),Pt(x:w+18,y:43),C.white.withAlphaComponent(0.15))
        row(52,"整机 CPU · "+String(data["cores"] as? Int ?? 0)+" 核",percent("cpuPercent"),true)
        track(78,"cpuPercent")
        row(88,"MSM · CPU",percent("appCPUPercent"))
        row(116,"整机 GPU",percent("gpuPercent"),true)
        row(147,"系统内存",bytes("memoryUsedBytes")+" / "+bytes("memoryTotalBytes"),true)
        track(173,"memoryUsedBytes","memoryTotalBytes")
        row(183,"MSM · 内存",bytes("appMemoryBytes"))
        row(215,"Metal · 已分配",bytes("metalAllocatedBytes"),true)
        row(238,"建议工作集",bytes("metalRecommendedBytes"))
        let therm=["normal":"正常","fair":"温热","serious":"较高","critical":"过热"]
        row(262,"系统热状态",therm[data["thermal"] as? String ?? ""] ?? "—")
    }
}
