import Foundation
import CryptoKit
import Compression
import UniformTypeIdentifiers

// Stable on-disk format. Application and file versions evolve independently.
enum MSMArchive {
    static let fileType = UTType(exportedAs: "local.msm.personal.archive", conformingTo: .data)
    static let version: UInt32 = 2
    private static let magic = Data([0x4d,0x53,0x4d,0x00,0x0d,0x0a,0x1a,0x0a])
    private static let prefixSize = 20
    private static let headerSize = prefixSize + SHA256.byteCount

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && ["msm","json"].contains(url.pathExtension.lowercased())
    }

    static func suggestedName(_ sheet: Sheet) -> String {
        let fallback = sheet.title + "-第" + String(sheet.step) + "步"
        let name = (sheet.archiveName ?? fallback) as NSString
        let base = ["msm","json"].contains(name.pathExtension.lowercased()) ? name.deletingPathExtension : name as String
        return (base.isEmpty ? "未命名" : base.replacingOccurrences(of:"/", with:"-")) + ".msm"
    }

    // Each local source build uses its own ignored, persistent build material.
    // Always keep a backup of .local/ArchiveMaterial.swift with your archives.
    private static let key = LocalArchiveMaterial.value
    private static let ceiling=256 << 20

    static func encode(_ sheet: Sheet) throws -> Data {
        try encodeValue(sheet)
    }

    // Reuse the same compressed, authenticated container for the local
    // library. A Skill is a distinct Codable payload, never a project file.
    static func encodeValue<T:Encodable>(_ value:T)throws->Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let plain = try encoder.encode(value)
        guard plain.count<=ceiling else{throw Issue("存档超过 256 MiB，未写入。")}
        let compressed = try (plain as NSData).compressed(using:.lzfse) as Data
        var bytes = magic
        withUnsafeBytes(of: version.bigEndian) {bytes.append(contentsOf:$0)}
        withUnsafeBytes(of: UInt64(plain.count).bigEndian) {bytes.append(contentsOf:$0)}
        // A fresh nonce for every save. Authenticate the uncompressed length too.
        let sealed=try AES.GCM.seal(compressed,using:key,authenticating:bytes)
        guard let block=sealed.combined else{throw Issue("存档封装失败")}
        bytes.append(block)
        return bytes
    }

    static func decode(_ data: Data, legacyJSON: Bool = false) throws -> Sheet {
        let payload=try decodePayload(data,legacyJSON:legacyJSON)
        do {
            let sheet=try JSONDecoder().decode(Sheet.self,from:payload)
            try sheet.lossState?.check(step:sheet.step)
            return sheet
        }
        catch {throw Issue(legacyJSON ? "无法识别这份旧版 JSON 存档。" : "MSM 工程数据无法读取。")}
    }

    static func decodePayload(_ data:Data,legacyJSON:Bool=false)throws->Data {
        let payload: Data
        if legacyJSON {
            payload = data
        } else {
            guard data.count >= headerSize, data.starts(with:magic) else {throw Issue("不是有效的 MSM 存档。")}
            let (revision,length) = data.withUnsafeBytes { buffer in
                (buffer.loadUnaligned(fromByteOffset:8, as:UInt32.self).bigEndian,
                 buffer.loadUnaligned(fromByteOffset:12, as:UInt64.self).bigEndian)
            }
            switch revision {
            case 1:
                guard length==UInt64(data.count-headerSize) else{throw Issue("MSM 存档长度异常。")}
                payload=Data(data.dropFirst(headerSize))
                guard data[prefixSize..<headerSize].elementsEqual(SHA256.hash(data:payload)) else{throw Issue("MSM 存档校验失败。")}
            case version:
                guard length>0,length<=Self.ceiling,data.count<=Self.ceiling+(16 << 20) else{throw Issue("MSM 存档长度异常。")}
                do {
                    let box=try AES.GCM.SealedBox(combined:data.dropFirst(prefixSize))
                    let compressed=try AES.GCM.open(box,using:key,authenticating:data.prefix(prefixSize))
                    let n=Int(length)
                    var decoded=Data(count:n+1)
                    let count=decoded.withUnsafeMutableBytes { (dst:UnsafeMutableRawBufferPointer) in
                        compressed.withUnsafeBytes{(src:UnsafeRawBufferPointer) in
                            guard let o=dst.bindMemory(to:UInt8.self).baseAddress,let i=src.bindMemory(to:UInt8.self).baseAddress else{return 0}
                            return compression_decode_buffer(o,n+1,i,compressed.count,nil,COMPRESSION_LZFSE)
                        }
                    }
                    guard count==n else{throw Issue("存档解压失败")}
                    decoded.removeLast();payload=decoded
                } catch {throw Issue("MSM 存档损坏或版本不匹配。")}
            default:throw Issue("暂不支持 MSM 存档版本 \(revision)。")
            }
        }
        return payload
    }

    static func read(_ url: URL) throws -> Sheet {
        guard accepts(url),try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {
            throw Issue("请选择 MSM 或旧版 JSON 存档。")
        }
        return try decode(Data(contentsOf:url),legacyJSON:url.pathExtension.lowercased()=="json")
    }

    static func write(_ sheet: Sheet, to url: URL, verify: Bool = true) throws {
        guard url.isFileURL,url.pathExtension.lowercased()=="msm" else {throw Issue("请使用 .msm 扩展名。")}
        let bytes = try encode(sheet)
        if verify {
            let copy = try decode(bytes)
            guard copy == sheet else {throw Issue("存档校验失败，原文件未改动。")}
            _ = try copy.plan()
        }
        try bytes.write(to:url,options:.atomic)
        if verify {
            guard try read(url) == sheet else {throw Issue("存档读回失败，请另存一份。")}
        }
    }
}
