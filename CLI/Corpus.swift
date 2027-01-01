import Foundation
import CryptoKit
import ImageIO
import AudioToolbox
import Darwin

struct CorpusRecord {
    let text:String?
    let audio:Data?
    let image:Data?
    let vectors:[String:[Float]]
    let split:String
}

private struct CorpusError:LocalizedError, CustomStringConvertible {
    let description:String
    init(_ value:String){description=value}
    var errorDescription:String? {description}
}

enum CorpusCLI {
    private static let magic=Data([0x4d,0x53,0x4d,0x43,13,10,26,10])
    private static let mib=1024*1024
    private static let indexLimit=32*mib, jsonLimit=128*mib, payloadLimit=512*mib
    private static let valueLimit=4*mib

    private struct Slice:Codable {
        let offset:Int, bytes:Int, sha256:String
    }
    private struct Media:Codable,Equatable {
        let format:String
        var width:Int?,height:Int?
        var sampleRate:Double?,channels:Int?,duration:Double?
    }
    private struct Asset:Codable {
        let path:String,kind:String,metadata:Media,storage:Slice
    }
    private struct Vector:Codable {
        let shape:[Int],space:String,version:String
        var semantic:String?
        var values:[Float]?
        var storage:Slice?
    }
    private struct Item:Codable {
        let id:String,split:String
        let text:String?,image:String?,audio:String?
        var vectors:[String:Vector]?
    }
    private struct Manifest:Codable {
        let version:Int
        let name:String?
        var records:[Item]
        var files:[Asset]?
    }
    private struct Package {
        let manifest:Manifest
        let payload:Data
        let assets:[String:Asset]
        let digest:String
        func point(_ id:String)throws->Item {
            guard let item=manifest.records.first(where:{$0.id==id}) else{throw CorpusError("语料 ID 不存在 "+id)}
            return item
        }
        func summary()->[String:Any] {
            var splits=["train":0,"validation":0,"test":0]
            for item in manifest.records {splits[item.split,default:0]+=1}
            return ["format":"MSMC","version":1,"name":manifest.name ?? "","count":manifest.records.count,
                    "splits":splits,"files":assets.count,"payloadBytes":payload.count,"sha256":digest]
        }
        func vector(_ value:Vector)->[Float] {
            // Only reachable after the complete manifest and every byte range have been checked.
            let slice=value.storage!
            return payload.withUnsafeBytes { raw in
                stride(from:slice.offset,to:slice.offset+slice.bytes,by:4).map {
                    Float(bitPattern:UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:$0,as:UInt32.self)))
                }
            }
        }
        func media(_ name:String?)->Data? {
            guard let name=name,let file=assets[name] else{return nil}
            let range=file.storage
            return payload.subdata(in:range.offset..<(range.offset+range.bytes))
        }
    }

    private static func encoder()->JSONEncoder {
        let enc=JSONEncoder()
        enc.outputFormatting=[.sortedKeys,.withoutEscapingSlashes]
        return enc
    }
    private static func object<T:Encodable>(_ value:T)throws->Any {
        try JSONSerialization.jsonObject(with:encoder().encode(value))
    }
    private static func hex(_ digest:SHA256.Digest)->String {
        digest.map{String(format:"%02x",$0)}.joined()
    }
    private static func nonempty(_ s:String,_ limit:Int)->Bool {
        !s.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && s.utf8.count<=limit &&
        s.rangeOfCharacter(from:.controlCharacters)==nil
    }
    private static func validPath(_ name:String)throws {
        let components=name.components(separatedBy:"/")
        guard nonempty(name,1024),components.count<=32,
              !name.contains("\\"),!name.contains(":"),
              components.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count<=255}),
              components[0].lowercased() != "manifest.json" else{throw CorpusError("素材路径无效 "+name)}
    }

    // Open media relative to the manifest directory. Reject links in any path component,
    // including a symlinked parent, and never follow paths from an archive during extraction.
    private static func read(_ path:String,relativeTo root:Int32=AT_FDCWD,limit:Int)throws->Data {
        guard !path.utf8.contains(0) else {throw CorpusError("路径无效")}
        var flags=O_CLOEXEC | O_RDONLY | O_NONBLOCK
        if root != AT_FDCWD {flags |= O_NOFOLLOW_ANY}
        let fd=openat(root,path,flags)
        guard fd>=0 else{throw CorpusError("无法读取文件 "+path)}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? file.close()}
        var info=stat()
        guard fstat(fd,&info)==0,(info.st_mode & S_IFMT)==S_IFREG,info.st_size>0,info.st_size<=limit else {
            throw CorpusError("文件类型或长度不符合限制 "+path)
        }
        var contents=Data()
        while contents.count<info.st_size {
            guard let part=try file.read(upToCount:min(4*mib,Int(info.st_size)-contents.count)),!part.isEmpty else {
                throw CorpusError("读取时文件被截断")
            }
            contents.append(part)
        }
        return contents
    }

    // Publish completed files/directories in one step. RENAME_EXCL also rejects
    // pre-existing symlinks and another process creating the destination concurrently.
    private static func publish(_ url:URL,isDirectory:Bool=false,write:(URL)throws->Void)throws {
        let base=url.deletingLastPathComponent()
        let work=base.appendingPathComponent(".MSMC-"+UUID().uuidString,isDirectory:true)
        guard !url.path.utf8.contains(0),!url.lastPathComponent.isEmpty,mkdir(work.path,0o700)==0 else{
            throw CorpusError("无法在输出目录创建临时文件")
        }
        defer{try? FileManager.default.removeItem(at:work)}
        let tmp=isDirectory ? work:work.appendingPathComponent("data")
        try write(tmp)
        guard renamex_np(tmp.path,url.path,UInt32(RENAME_EXCL))==0 else {
            throw CorpusError(errno==EEXIST ? "输出路径已存在":"无法写入输出路径")
        }
    }

    private static func imageInfo(_ bytes:Data)throws->Media {
        let formats=["public.png":"image/png","public.jpeg":"image/jpeg","public.tiff":"image/tiff",
                     "public.heic":"image/heic","public.heif":"image/heif","org.webmproject.webp":"image/webp",
                     "com.compuserve.gif":"image/gif","public.avif":"image/avif","com.microsoft.bmp":"image/bmp"]
        guard let src=CGImageSourceCreateWithData(bytes as CFData,nil),
              let kind=CGImageSourceGetType(src) as String?,
              let mime=formats[kind],
              CGImageSourceGetCount(src)>0,CGImageSourceGetStatus(src) == .statusComplete,
              let props=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let width=props[kCGImagePropertyPixelWidth] as? Int,
              let height=props[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width),(1...16384).contains(height),width*height<=16_777_216,
              CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(src,0) == .statusComplete else {throw CorpusError("图像无效或像素数超限")}
        return Media(format:mime,width:width,height:height)
    }

    private static func audioInfo(_ bytes:Data)throws->Media {
        let blob=bytes as NSData
        return try withExtendedLifetime(blob) {
            let context=Unmanaged.passUnretained(blob).toOpaque()
            var handle:AudioFileID?
            let status=AudioFileOpenWithCallbacks(context,{ ptr,position,count,buffer,actual in
                let data=Unmanaged<NSData>.fromOpaque(ptr).takeUnretainedValue()
                guard position>=0,position<Int64(data.length) else{actual.pointee=0;return noErr}
                let amount=min(Int(count),data.length-Int(position))
                data.getBytes(buffer,range:NSRange(location:Int(position),length:amount))
                actual.pointee=UInt32(amount)
                return noErr
            },nil,{ptr in Int64(Unmanaged<NSData>.fromOpaque(ptr).takeUnretainedValue().length)},nil,0,&handle)
            guard status==noErr,let file=handle else{throw CorpusError("音频格式无效")}
            defer{AudioFileClose(file)}
            func property<T>(_ id:AudioFilePropertyID,_ result:inout T)throws {
                var size=UInt32(MemoryLayout<T>.size)
                let resultCode=withUnsafeMutableBytes(of:&result){AudioFileGetProperty(file,id,&size,$0.baseAddress!)}
                guard resultCode==noErr,size==MemoryLayout<T>.size else{throw CorpusError("无法解析音频属性")}
            }
            var desc=AudioStreamBasicDescription(),kind=UInt32(0),duration=Double(0)
            try property(kAudioFilePropertyDataFormat,&desc)
            try property(kAudioFilePropertyFileFormat,&kind)
            try property(kAudioFilePropertyEstimatedDuration,&duration)
            guard (1...384000).contains(desc.mSampleRate),(1...32).contains(desc.mChannelsPerFrame),
                  duration.isFinite,duration>0,duration<=86400 else{throw CorpusError("音频声道、时长或采样率不符合限制")}
            let format=withUnsafeBytes(of:kind.bigEndian){String(decoding:$0,as:UTF8.self)}
            return Media(format:format,sampleRate:desc.mSampleRate,channels:Int(desc.mChannelsPerFrame),duration:duration)
        }
    }
    private static func metadata(_ data:Data,kind:String)throws->Media {
        try autoreleasepool { try kind=="image" ? imageInfo(data):audioInfo(data) }
    }
    private static func validate(_ manifest:Manifest,packed:Bool)throws {
        guard manifest.version==1, (1...100_000).contains(manifest.records.count),
              manifest.name.map({nonempty($0,1024)}) ?? true,
              packed == (manifest.files != nil) else{throw CorpusError("语料版本、清单或记录数无效")}
        var ids=Set<String>(),total=0
        for item in manifest.records {
            guard nonempty(item.id,256),ids.insert(item.id).inserted,
                  ["train","validation","test"].contains(item.split),
                  item.text != nil || item.image != nil || item.audio != nil || item.vectors?.isEmpty==false else{
                throw CorpusError("记录为空、ID 重复或分区无效 "+item.id)
            }
            if let text=item.text {
                guard text.utf8.count<=mib,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                    throw CorpusError("文本为空或过长 "+item.id)
                }
            }
            if let path=item.image {try validPath(path)}
            if let path=item.audio {try validPath(path)}
            guard let vectors=item.vectors else{continue}
            guard (1...128).contains(vectors.count) else{throw CorpusError("每条记录的向量组数应为 1 至 128")}
            for (name,v) in vectors {
                guard nonempty(name,128),nonempty(v.space,256),nonempty(v.version,128),
                      v.semantic.map({nonempty($0,1024)}) ?? true,(1...8).contains(v.shape.count) else {
                    throw CorpusError("向量名称、空间、版本或维数无效 "+item.id)
                }
                var size=1
                for dim in v.shape {
                    guard dim>0,dim<=mib/size else {throw CorpusError("向量形状无效 "+item.id)}
                    size *= dim
                }
                total+=size
                guard total<=valueLimit else{throw CorpusError("向量总量超限")}
                if packed {
                    guard v.values==nil,v.storage?.bytes==size*4 else{throw CorpusError("向量字节数有误 "+item.id)}
                } else {
                    guard v.storage==nil,let values=v.values,values.count==size,values.allSatisfy(\.isFinite) else{
                        throw CorpusError("向量形状与数值不匹配 "+item.id)
                    }
                }
            }
        }
    }
    private static func encode(_ url:URL)throws->Data {
        var m=try JSONDecoder().decode(Manifest.self,from:read(url.path,limit:jsonLimit))
        try validate(m,packed:false)
        let root=open(url.deletingLastPathComponent().path,O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard root>=0 else{throw CorpusError("无法读取清单目录")}
        defer{close(root)}
        var payload=Data(),files=[Asset](),seen=[String:String]()
        func append(_ bytes:Data)throws->Slice {
            guard bytes.count<=payloadLimit-payload.count else{throw CorpusError("语料正文超过 512 MiB")}
            let slice=Slice(offset:payload.count,bytes:bytes.count,sha256:hex(SHA256.hash(data:bytes)))
            payload.append(bytes)
            return slice
        }
        for item in m.records {
            for (kind,path) in [("image",item.image),("audio",item.audio)] {
                guard let path=path else{continue}
                if let existing=seen[path] {
                    guard existing==kind else{throw CorpusError("同一路径的素材类型冲突 "+path)}
                    continue
                }
                let bytes=try read(path,relativeTo:root,limit:64*mib)
                let info=try metadata(bytes,kind:kind)
                files.append(Asset(path:path,kind:kind,metadata:info,storage:try append(bytes)))
                seen[path]=kind
            }
        }
        m.files=files
        for i in m.records.indices {
            guard var vectors=m.records[i].vectors else{continue}
            for key in vectors.keys.sorted() {
                var v=vectors[key]!
                let bits=v.values!.map{$0.bitPattern.littleEndian}
                v.storage=try append(bits.withUnsafeBytes{Data($0)})
                v.values=nil
                vectors[key]=v
            }
            m.records[i].vectors=vectors
        }
        let index=try encoder().encode(m)
        guard index.count<=indexLimit else{throw CorpusError("语料清单超过 32 MiB")}
        var digest=SHA256()
        digest.update(data:index);digest.update(data:payload)
        var bytes=magic
        bytes.reserveCapacity(64+index.count+payload.count)
        withUnsafeBytes(of:UInt32(1).bigEndian){bytes.append(contentsOf:$0)}
        bytes.append(contentsOf:[0,0,0,0])
        for n in [index.count,payload.count] {
            withUnsafeBytes(of:UInt64(n).bigEndian){bytes.append(contentsOf:$0)}
        }
        bytes.append(contentsOf:digest.finalize())
        bytes.append(index);bytes.append(payload)
        return bytes
    }

    private static func openPackage(_ url:URL)throws->Package {
        let raw=try read(url.path,limit:64+indexLimit+payloadLimit)
        guard raw.count>=64,raw.starts(with:magic) else{throw CorpusError("MSMC 标识或长度错误")}
        let sizes=try raw.withUnsafeBytes{ buf -> (Int,Int) in
            let version=UInt32(bigEndian:buf.loadUnaligned(fromByteOffset:8,as:UInt32.self))
            let flags=buf.loadUnaligned(fromByteOffset:12,as:UInt32.self)
            let a=UInt64(bigEndian:buf.loadUnaligned(fromByteOffset:16,as:UInt64.self))
            let b=UInt64(bigEndian:buf.loadUnaligned(fromByteOffset:24,as:UInt64.self))
            guard version==1,flags==0 else{throw CorpusError("不支持的 MSMC 版本或标志")}
            guard a>0,a<=indexLimit,b<=payloadLimit,Int(a+b)+64==raw.count else{throw CorpusError("MSMC 长度错误")}
            return (Int(a),Int(b))
        }
        let digest=SHA256.hash(data:raw[64...])
        guard raw[32..<64].elementsEqual(digest) else{throw CorpusError("MSMC 完整性检查失败")}
        let edge=64+sizes.0
        let manifest=try JSONDecoder().decode(Manifest.self,from:raw[64..<edge])
        try validate(manifest,packed:true)
        let payload=raw.subdata(in:edge..<raw.endIndex)
        var cursor=0,assets=[String:Asset](),paths=Set<String>()
        func consume(_ slice:Slice)throws {
            guard slice.offset==cursor,slice.bytes>0,slice.bytes<=sizes.1-cursor else{
                throw CorpusError("MSMC 数据段偏移或长度有误")
            }
            let end=cursor+slice.bytes
            guard hex(SHA256.hash(data:payload[cursor..<end]))==slice.sha256 else{throw CorpusError("数据段校验失败")}
            cursor=end
        }
        for file in manifest.files ?? [] {
            try validPath(file.path)
            guard file.storage.bytes<=64*mib,paths.insert(file.path.lowercased()).inserted,
                  file.kind=="image" || file.kind=="audio" else{throw CorpusError("重复路径、文件过大或模态无效")}
            try consume(file.storage)
            let actual=try metadata(payload.subdata(in:file.storage.offset..<cursor),kind:file.kind)
            guard actual==file.metadata else{throw CorpusError("媒体元数据不匹配 "+file.path)}
            assets[file.path]=file
        }
        let package=Package(manifest:manifest,payload:payload,assets:assets,digest:hex(digest))
        var referenced=Set<String>()
        for item in manifest.records {
            for (kind,path) in [("image",item.image),("audio",item.audio)] {
                guard let path=path else{continue}
                guard assets[path]?.kind==kind else{throw CorpusError("缺少素材 "+path)}
                referenced.insert(path)
            }
            guard let vectors=item.vectors else{continue}
            for key in vectors.keys.sorted() {
                let vector=vectors[key]!
                try consume(vector.storage!)
                guard package.vector(vector).allSatisfy(\.isFinite) else{throw CorpusError("向量存在非有限数值")}
            }
        }
        guard referenced.count==assets.count,cursor==payload.count else{throw CorpusError("语料中存在未引用的内容")}
        return package
    }

    private static func unpack(_ pkg:Package,_ folder:URL)throws {
        try publish(folder,isDirectory:true){work in
            var m=pkg.manifest
            for file in m.files ?? [] {
                let target=work.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                try pkg.media(file.path)!.write(to:target,options:.withoutOverwriting)
            }
            m.files=nil
            for i in m.records.indices {
                m.records[i].vectors=m.records[i].vectors?.mapValues { v in
                    var result=v
                    result.values=pkg.vector(v)
                    result.storage=nil
                    return result
                }
            }
            let source=try encoder().encode(m)
            guard source.count<=jsonLimit else{throw CorpusError("导出的清单超过 128 MiB")}
            try source.write(to:work.appendingPathComponent("manifest.json"),options:.withoutOverwriting)
        }
    }

    // Keep a verified snapshot for browsing and repeated training reads. No file
    // handles, temporary extracted media or per-selection archive rescans are needed.
    struct Library {
        struct Entry {
            let id:String, split:String, text:String?
            let image:Bool, audio:Bool
            let shapes:[String:[Int]]
            let descriptions:[String:String]
        }
        let name:String
        let items:[Entry]
        var digest:String {package.digest}
        private let package:Package
        private let indices:[String:Int]
        init(_ url:URL)throws {
            let checked=try CorpusCLI.openPackage(url)
            package=checked
            name=checked.manifest.name ?? url.deletingPathExtension().lastPathComponent
            items=checked.manifest.records.map { r in
                Entry(id:r.id,split:r.split,text:r.text,image:r.image != nil,audio:r.audio != nil,
                      shapes:r.vectors?.mapValues(\.shape) ?? [:],
                      descriptions:r.vectors?.mapValues{v in [v.semantic,v.space,"v"+v.version].compactMap{$0}.joined(separator:" · ")} ?? [:])
            }
            indices=Dictionary(uniqueKeysWithValues:items.enumerated().map{($0.element.id,$0.offset)})
        }
        func data(_ id:String)throws->CorpusRecord {
            guard let index=indices[id] else{throw CorpusError("语料 ID 不存在 "+id)}
            let item=package.manifest.records[index]
            return CorpusRecord(text:item.text,audio:package.media(item.audio),image:package.media(item.image),
                                vectors:item.vectors?.mapValues(package.vector) ?? [:],split:item.split)
        }
    }
    static func data(_ url:URL,id:String)throws->CorpusRecord {
        try Library(url).data(id)
    }

    static func run(_ args:[String])throws->[String:Any] {
        guard let command=args.first,let arity=["pack":3,"check":2,"list":2,"get":3,"unpack":3][command],
              args.count==arity,args.dropFirst().allSatisfy({!$0.isEmpty}) else {
            throw CorpusError("corpus pack in.json out.msmc | check file | list file | get file ID | unpack file directory")
        }
        let url=URL(fileURLWithPath:args[1])
        if command=="pack" {
            let out=URL(fileURLWithPath:args[2])
            guard out.pathExtension.lowercased()=="msmc" else{throw CorpusError("输出扩展名应为 .msmc")}
            var result=[String:Any]()
            try publish(out){ tmp in
                try encode(url).write(to:tmp,options:.withoutOverwriting)
                result=try openPackage(tmp).summary()
            }
            return result
        }
        let pkg=try openPackage(url)
        var result=pkg.summary()
        switch command {
        case "list":
            result["records"]=pkg.manifest.records.map { item -> [String:Any] in
                var kinds=[String]()
                if item.text != nil{kinds.append("text")}
                if item.image != nil{kinds.append("image")}
                if item.audio != nil{kinds.append("audio")}
                if item.vectors != nil{kinds.append("vectors")}
                return ["id":item.id,"split":item.split,"modalities":kinds,
                        "vectors":item.vectors?.keys.sorted() ?? []]
            }
        case "get":
            let item=try pkg.point(args[2])
            result["id"]=item.id
            result["split"]=item.split
            if let text=item.text{result["text"]=text}
            if let path=item.image{result["image"]=try object(pkg.assets[path]!)}
            if let path=item.audio{result["audio"]=try object(pkg.assets[path]!)}
            if let vectors=item.vectors {
                result["vectors"]=try object(vectors.mapValues{ v in
                    var x=v;x.values=pkg.vector(v);return x
                })
            }
        case "unpack":try unpack(pkg,URL(fileURLWithPath:args[2],isDirectory:true))
        default:break
        }
        return result
    }
}
