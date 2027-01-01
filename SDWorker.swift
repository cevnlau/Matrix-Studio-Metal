import Foundation

// The app owns these directories. Neither a manifest nor a JSON event can
// change the executable, the script or a frame's parent directory.
final class SDDirectory {
    let url:URL
    init()throws {
        url=FileManager.default.temporaryDirectory.appendingPathComponent("MSM-Diffusion-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    }
    deinit {try? FileManager.default.removeItem(at:url)}
}

struct SDFrame {
    let kind:String,step:Int,total:Int,time:Int?,url:URL
    let folder:SDDirectory
    init(_ kind:String,_ step:Int,_ total:Int,_ time:Int?,_ url:URL,_ folder:SDDirectory){
        self.kind=kind;self.step=step;self.total=total;self.time=time;self.url=url;self.folder=folder
    }
}

final class SDWorker {
    enum Update {
        case status(String),frame(SDFrame),loaded(String),trace(Int,String,String,[Float])
    }
    private let lock=NSLock()
    private var stopped=false,process:Process?
    var cancelled:Bool {lock.lock();defer{lock.unlock()};return stopped}
    func stop(){
        lock.lock();defer{lock.unlock()}
        stopped=true
        if let process,process.isRunning {process.terminate()}
    }

    func infer(python:URL,request:ObjectMap,source:SDFrame?,emit:(Update)->Void)throws {
        guard let script=Bundle.main.url(forResource:"worker",withExtension:"py",subdirectory:"Diffusion")
        else {throw Issue("缺少内置的 SD 1.5 推理组件")}
        let folder=try SDDirectory()
        var input=request
        input["output"]=folder.url.path
        if let source {input["image"]=source.url.path}
        defer {withExtendedLifetime(source){}}
        let payload=try JSONSerialization.data(withJSONObject:input)+Data([10])
        let child=Process(),writer=Pipe(),reader=Pipe()
        child.executableURL=python
        child.currentDirectoryURL=folder.url
        child.arguments=["-I","-u",script.path]
        child.environment=["HOME":NSHomeDirectory(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory(),
            "PATH":"/usr/bin:/bin","HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","HF_HUB_DISABLE_TELEMETRY":"1",
            "TOKENIZERS_PARALLELISM":"false","PYTORCH_ENABLE_MPS_FALLBACK":"1"]
        child.standardInput=writer;child.standardOutput=reader;child.standardError=FileHandle.nullDevice
        lock.lock()
        guard !stopped else {lock.unlock();return}
        do {try child.run();process=child;lock.unlock()}
        catch {lock.unlock();throw Issue("无法启动 Python，请选择已安装推理依赖的环境")}
        defer {
            if child.isRunning {child.terminate()}
            child.waitUntilExit()
            lock.lock();process=nil;lock.unlock()
        }
        let stream=writer.fileHandleForWriting
        _=fcntl(stream.fileDescriptor,F_SETNOSIGPIPE,1)
        DispatchQueue.global().async {try? stream.write(contentsOf:payload);try? stream.close()}
        var buffer=Data(),done=false,loaded=false,hasFinal=false,frames=Set<String>()
        let inspect=request["action"] as? String=="inspect"
        var total:Int?
        let stdout=reader.fileHandleForReading
        while !cancelled {
            let chunk=stdout.availableData
            if chunk.isEmpty {break}
            buffer.append(chunk)
            while let lf=buffer.firstIndex(of:10) {
                let line=buffer[..<lf]
                guard !done,line.count<=32_768,let obj=try JSONSerialization.jsonObject(with:line) as? ObjectMap
                else{throw Issue("推理组件返回了无效事件")}
                buffer.removeSubrange(...lf)
                switch try obj.text("event") {
                case "error":throw Issue(try obj.text("message",limit:4096))
                case "status":emit(.status(try obj.text("message",limit:1024)))
                case "loaded":
                    guard !loaded else{throw Issue("模型重复加载")}
                    loaded=true;emit(.loaded(try obj.text("device")))
                case "trace":
                    let role=try obj.text("role"),step=try obj.int("step",0...50)
                    guard loaded,!inspect,["tokens","text","noise","encoded","latent","epsilon","clean"].contains(role),
                          let numbers=obj["values"] as? [NSNumber],numbers.count==8,
                          numbers.allSatisfy({$0.floatValue.isFinite}) else{throw Issue("扩散节点读数无效")}
                    emit(.trace(step,role,try obj.text("shape",limit:64),numbers.map(\.floatValue)))
                case "frame":
                    let kind=try obj.text("kind"),n=try obj.int("total",1...50),step=try obj.int("step",0...n)
                    let file=try obj.text("file",limit:180)
                    guard loaded,!inspect,total==nil || total==n,
                          ["decoded","latent","estimate","input","final"].contains(kind),
                          kind != "final" || step==n, kind != "input" || (step==0 && source != nil),
                          frames.insert("\(step)/"+kind).inserted,
                          file.range(of:"^[A-Za-z0-9_-]+[.]png$",options:.regularExpression) != nil
                    else{throw Issue("预览帧类别、文件名或步号无效")}
                    total=n
                    let url=folder.url.appendingPathComponent(file)
                    let attr=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                    guard attr.isRegularFile==true,attr.isSymbolicLink != true,(1...8_388_608).contains(attr.fileSize ?? 0)
                    else{throw Issue("无法读取图像帧")}
                    let t=try obj["timestep"] is NSNumber ? obj.int("timestep",-1...999):nil
                    emit(.frame(SDFrame(kind,step,n,t,url,folder)))
                    if kind=="final"{hasFinal=true}
                case "done":done=true
                default:throw Issue("无法识别推理组件事件")
                }
            }
            if buffer.count>32_768 {throw Issue("推理组件事件过长")}
        }
        if cancelled{return}
        child.waitUntilExit()
        guard loaded,done,buffer.isEmpty,child.terminationStatus==0 else{
            throw Issue("推理组件未完成，请核对 Python 环境和可用内存")
        }
        if !inspect {
            guard hasFinal,let total,(0...total).allSatisfy({ n in
                frames.contains("\(n)/decoded") && frames.contains("\(n)/latent") && (n==0 || frames.contains("\(n)/estimate"))
            }) else{throw Issue("预览序列不完整，未生成最终图像")}
        }
    }
}
