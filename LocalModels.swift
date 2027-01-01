import AppKit
import CryptoKit
import UniformTypeIdentifiers

struct LocalModel {
    let label:String,repo:String,file:String,size:Int,sha:String,license:String
    var url:URL {URL(string:"https://huggingface.co/"+repo+"/"+file)!}
    // Pinned, single-file Q4_K_M artifacts only. Keep imported models independent.
    static let catalog=[
        LocalModel(label:"Qwen2.5 Coder 0.5B",repo:"Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/resolve/ebb2015119c907b064c512bf053e945850b5875f",
                   file:"qwen2.5-coder-0.5b-instruct-q4_k_m.gguf",size:491400064,
                   sha:"1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32",
                   license:"https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct/blob/main/LICENSE"),
        LocalModel(label:"Qwen2.5 Coder 1.5B",repo:"Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF/resolve/f86cb2c1fa58255f8052cc32aeede1b7482d4361",
                   file:"qwen2.5-coder-1.5b-instruct-q4_k_m.gguf",size:1117320768,
                   sha:"cc324af070c2ecbfd324a30884d2f951a7ff756aba85cb811a6ec436933bb046",
                   license:"https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct/blob/main/LICENSE"),
        LocalModel(label:"Qwen2.5 Coder 3B",repo:"Qwen/Qwen2.5-Coder-3B-Instruct-GGUF/resolve/f74adce6aa16316c625447af059dbebe4983757c",
                   file:"qwen2.5-coder-3b-instruct-q4_k_m.gguf",size:2104932800,
                   sha:"724fb256bec1ff062b2f65e4569e871ad2e95ab2a3989723d1769c54294730b7",
                   license:"https://huggingface.co/Qwen/Qwen2.5-Coder-3B-Instruct/blob/main/LICENSE"),
        LocalModel(label:"Qwen2.5 Coder 7B",repo:"Qwen/Qwen2.5-Coder-7B-Instruct-GGUF/resolve/13fb94bfda8c8cf22497dc57b78f391a9acb426a",
                   file:"qwen2.5-coder-7b-instruct-q4_k_m.gguf",size:4683073536,
                   sha:"509287f78cb4d4cf6b3843734733b914b2c158e43e22a7f4bf5e963800894d3c",
                   license:"https://huggingface.co/Qwen/Qwen2.5-Coder-7B-Instruct/blob/main/LICENSE"),
        LocalModel(label:"Qwen2.5 Coder 14B",repo:"Qwen/Qwen2.5-Coder-14B-Instruct-GGUF/resolve/d0a692ef765eefbf2fabb130b3cb2e8917e3d225",
                   file:"qwen2.5-coder-14b-instruct-q4_k_m.gguf",size:8988110272,
                   sha:"c1e659736d89ac1065fb495330fb824d94001974a4bfa78e7270e43476a8d940",
                   license:"https://huggingface.co/Qwen/Qwen2.5-Coder-14B-Instruct/blob/main/LICENSE"),
        LocalModel(label:"Qwen3 Coder 30B A3B",repo:"unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF/resolve/b17cb02dd882d5b6ab62fc777ad2995f19668350",
                   file:"Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf",size:18556689568,
                   sha:"fadc3e5f8d42bf7e894a785b05082e47daee4df26680389817e2093056f088ad",
                   license:"https://huggingface.co/Qwen/Qwen3-Coder-30B-A3B-Instruct/blob/main/LICENSE")
    ]
    static func inspect(_ file:URL,expected:LocalModel?) throws {
        let attributes=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard attributes.isRegularFile==true,attributes.isSymbolicLink != true,(attributes.fileSize ?? 0)>1024 else{throw Issue("模型文件无效")}
        let stream=try FileHandle(forReadingFrom:file)
        defer{try? stream.close()}
        guard try stream.read(upToCount:4)==Data("GGUF".utf8) else{throw Issue("文件不是 GGUF 模型")}
        if let expected {
            guard attributes.fileSize==expected.size else{throw Issue("模型大小不符")}
            try stream.seek(toOffset:0)
            var digest=SHA256()
            while let data=try stream.read(upToCount:1<<20),!data.isEmpty{digest.update(data:data)}
            guard digest.finalize().map({String(format:"%02x",$0)}).joined()==expected.sha else{throw Issue("模型校验未通过")}
        }
    }
}

final class ModelStore {
    let directory:URL
    let defaults:UserDefaults?
    var update:(()->Void)?
    private(set) var selected:String?
    private(set) var automatic:Bool
    private var transfer:UUID?
    private var download:URLSessionDownloadTask?
    private var timer:Timer?
    private(set) var message=""
    var importing:Bool{transfer != nil}
    init(directory:URL?=nil){
        self.directory=directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("MSM Personal/Models",isDirectory:true)
        defaults=directory==nil ? .standard:nil
        automatic=defaults?.bool(forKey:"msm.local.auto") ?? false
        selected=defaults?.string(forKey:"msm.local.selected")
        if selected==nil {
            let available=files
            selected=(available.first{$0.lastPathComponent.localizedCaseInsensitiveContains("coder")} ?? available.first)?.lastPathComponent
        }
    }
    var files:[URL] {
        let paths=(try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)) ?? []
        return paths.filter{ p in
            guard p.pathExtension.lowercased()=="gguf",let v=try? p.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else{return false}
            return v.isRegularFile==true && v.isSymbolicLink != true
        }.sorted{$0.lastPathComponent<$1.lastPathComponent}
    }
    var current:URL?{files.first{$0.lastPathComponent==selected}}
    func select(_ name:String?){
        selected=name
        defaults?.set(name,forKey:"msm.local.selected")
        message="";update?()
    }
    func enable(_ active:Bool){automatic=active;defaults?.set(active,forKey:"msm.local.auto");update?()}
    func discard() throws {
        guard !importing,let url=current else{return}
        try FileManager.default.trashItem(at:url,resultingItemURL:nil)
        enable(false);select(files.first?.lastPathComponent)
    }
    func cancel(){
        timer?.invalidate();timer=nil;transfer=nil;download?.cancel();download=nil;message="已取消";update?()
    }
    func fetch(_ model:LocalModel) {
        guard !importing else{return}
        guard !FileManager.default.fileExists(atPath:directory.appendingPathComponent(model.file).path) else{
            message="该模型文件已存在";update?();return
        }
        let key=UUID();transfer=key;message="正在下载";update?()
        let task=URLSession.shared.downloadTask(with:model.url){[weak self] url,response,error in
            guard let self else{return}
            guard let url,let http=response as? HTTPURLResponse,http.statusCode==200,http.url?.scheme=="https" else{
                self.finish(key,.failure(error ?? Issue("下载失败")));return
            }
            self.store(key,url,model.file,model)
        }
        download=task
        timer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){[weak self] timer in
            guard let self,let job=self.download,self.transfer==key else{timer.invalidate();return}
            self.message="已下载 \(job.countOfBytesReceived/1000000) / \(model.size/1000000) MB";self.update?()
        }
        task.resume()
    }
    func importFile(_ url:URL) {
        guard !importing,url.pathExtension.lowercased()=="gguf" else{return}
        let key=UUID();transfer=key;message="正在导入";update?()
        DispatchQueue.global(qos:.utility).async{self.store(key,url,url.lastPathComponent,nil)}
    }
    private func store(_ key:UUID,_ source:URL,_ name:String,_ catalog:LocalModel?){
        let staged=directory.appendingPathComponent("."+key.uuidString+".partial")
        let result=Result<URL,Error>{
            let fm=FileManager.default
            try fm.createDirectory(at:directory,withIntermediateDirectories:true)
            guard !name.hasPrefix("."),!fm.fileExists(atPath:directory.appendingPathComponent(name).path) else{throw Issue("模型名称无效或已存在")}
            try fm.copyItem(at:source,to:staged)
            do {try LocalModel.inspect(staged,expected:catalog)}
            catch{try? fm.removeItem(at:staged);throw error}
            return staged
        }
        finish(key,result,name)
    }
    private func finish(_ key:UUID,_ result:Result<URL,Error>,_ name:String=""){
        DispatchQueue.main.async{
            defer{if case .success(let temp)=result{try? FileManager.default.removeItem(at:temp)}}
            guard self.transfer==key else{return}
            self.timer?.invalidate();self.timer=nil;self.transfer=nil;self.download=nil
            do {
                let temp=try result.get()
                try FileManager.default.moveItem(at:temp,to:self.directory.appendingPathComponent(name))
                self.select(name);self.message="已添加"
            }catch{self.message=error.localizedDescription}
            self.update?()
        }
    }
}

// The child receives stdin over an anonymous pipe. No prompt file, listening
// port, generated command, shell expansion, or editable executable path.
final class LocalJob {
    private let lock=NSLock()
    private var terminated=false
    private var child:Process?
    func cancel(){
        lock.lock();defer{lock.unlock()}
        terminated=true
        if let child,child.isRunning{child.terminate()}
    }
    func run(_ url:URL,args:[String],input:Data,resources:URL,onLine:((Data)throws->Void)?=nil)throws->Data{
        let p=Process(),inbox=Pipe(),outbox=Pipe()
        p.executableURL=url;p.arguments=args;p.currentDirectoryURL=resources
        p.standardInput=inbox;p.standardOutput=outbox;p.standardError=FileHandle.nullDevice
        p.environment=["LANG":"en_US.UTF-8","PATH":"/usr/bin:/bin","HOME":NSHomeDirectory(),"TMPDIR":NSTemporaryDirectory()]
        lock.lock()
        if terminated{lock.unlock();throw Issue("已取消")}
        do {try p.run();child=p;lock.unlock()} catch{lock.unlock();throw error}
        let expiry=DispatchWorkItem{[weak self,weak p] in
            guard let self,let p else{return}
            self.lock.lock();defer{self.lock.unlock()}
            if self.child===p && p.isRunning {p.terminate()}
        }
        DispatchQueue.global().asyncAfter(deadline:.now()+(onLine == nil ? 120:900),execute:expiry)
        defer{expiry.cancel();lock.lock();child=nil;lock.unlock()}
        let writer=inbox.fileHandleForWriting
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        DispatchQueue.global().async {
            try? writer.write(contentsOf:input)
            try? writer.close()
        }
        let reader=outbox.fileHandleForReading
        if let onLine {
            // Frame files are independent and consumed in order. Backpressure on
            // stdout keeps the producer from outpacing rendering or filling RAM.
            var pending=Data()
            do {
                while true {
                    let chunk=reader.availableData
                    if chunk.isEmpty{break}
                    var start=chunk.startIndex
                    while let newline=chunk[start...].firstIndex(of:10){
                        pending.append(chunk[start..<newline])
                        if !pending.isEmpty{try onLine(pending);pending=Data()}
                        start=chunk.index(after:newline)
                    }
                    pending.append(chunk[start...])
                    if pending.count>64*1024*1024{throw Issue("单步记录过大")}
                }
                p.waitUntilExit()
                guard p.terminationStatus==0 && pending.isEmpty else{throw Issue("连续推理中断")}
                return Data()
            }catch{
                cancel();try? reader.close();p.waitUntilExit();throw error
            }
        }
        let bytes=reader.readDataToEndOfFile()
        p.waitUntilExit()
        if url.lastPathComponent=="msm-model" && (p.terminationStatus != 0 || bytes.isEmpty) {
            let message=(try? JSONDecoder().decode([String:String].self,from:bytes))?["error"]
            throw Issue(message ?? "模型读取或推理失败")
        }
        guard p.terminationStatus==0,!bytes.isEmpty else{throw Issue(url.lastPathComponent=="msm-infer" ? "模型推理失败，请检查 GGUF 兼容性或可用内存":"数值工具未完成，未写入报告")}
        return bytes
    }
    func select(_ model:URL,_ name:String,_ summary:String,_ options:[String],_ bin:URL,_ resources:URL)throws->Int{
        guard (1...26).contains(options.count) else{throw Issue("没有适用的工具")}
        let instructions=try String(contentsOf:resources.appendingPathComponent("LocalAI/"+name+".txt"),encoding:.utf8)
        let choices=options.enumerated().map{String(UnicodeScalar(65+$0.offset)!) + ". "+$0.element}.joined(separator:"\n")
        let prompt=instructions+"\n"+summary+"\n"+choices+"\nAnswer with a single letter."
        let result=try run(bin.appendingPathComponent("msm-infer"),args:[model.path,String(options.count)],input:Data(prompt.utf8),resources:resources)
        guard let i=Int(String(decoding:result,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),options.indices.contains(i) else{throw Issue("模型未选择有效工具")}
        return i
    }
}
