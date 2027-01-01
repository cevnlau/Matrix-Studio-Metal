import Foundation
import CoreGraphics
import ImageIO
import AudioToolbox

private struct FeatureError: LocalizedError, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    var description: String { message }
}

enum CorpusFeatures {
    static func values(_ record: CorpusRecord, source: String, rows: Int, cols: Int, words: [String]) throws -> [Float] {
        guard (1...4096).contains(rows), (1...4096).contains(cols), rows * cols <= 2_000_000 else {
            throw FeatureError("目标表的行列须在 1 至 4096 之间，总计最多 200 万格")
        }
        let count = rows * cols
        switch source {
        case "text", "text.input", "text.target":
            guard !words.isEmpty else { throw FeatureError("当前项目没有词表，无法把文字转为词号") }
            guard let text = record.text, !text.isEmpty else { throw FeatureError("该记录缺少文字") }
            let expected = source == "text" ? count : count + 1
            guard text.count == expected else { throw FeatureError("\(source) 需要 \(expected) 个字，实际有 \(text.count) 个") }
            var ids = [String: Float]()
            for (i, word) in words.enumerated() {
                guard let id = Float(exactly: i), ids.updateValue(id, forKey: word) == nil else {
                    throw FeatureError("项目词表的第 \(i + 1) 项无法唯一编码")
                }
            }
            var result = [Float]()
            result.reserveCapacity(count)
            for (i, char) in text.enumerated() {
                if source == "text.target" && i == 0 || source == "text.input" && i == count { continue }
                guard let id = ids[String(char)] else { throw FeatureError("第 \(i + 1) 个字「\(char)」不在项目词表中") }
                result.append(id)
            }
            return result
        case "image":
            return try image(try media(record.image, "图像"), rows, cols)
        case "audio":
            return try audio(try media(record.audio, "音频"), count)
        default:
            guard source.hasPrefix("vector:") else { throw FeatureError("不支持的数据源「\(source)」") }
            let key = String(source.dropFirst("vector:".count))
            guard !key.isEmpty, let vector = record.vectors[key] else { throw FeatureError("该记录缺少向量「\(key)」") }
            guard vector.count == count else { throw FeatureError("向量「\(key)」需要 \(count) 个数，实际有 \(vector.count) 个") }
            guard vector.allSatisfy(\.isFinite) else { throw FeatureError("向量「\(key)」包含非有限数值") }
            return vector
        }
    }

    private static func media(_ data: Data?, _ kind: String) throws -> Data {
        guard let data, !data.isEmpty else { throw FeatureError("该记录缺少\(kind)") }
        guard data.count <= 64 * 1024 * 1024 else { throw FeatureError("\(kind)文件超过 64 MiB") }
        return data
    }

    private static func image(_ data: Data, _ rows: Int, _ cols: Int) throws -> [Float] {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = meta[kCGImagePropertyPixelWidth] as? Int, let h = meta[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(w), (1...16384).contains(h), w * h <= 16_777_216 else {
            throw FeatureError("无法读取图片或图片尺寸超限")
        }
        // Scale along the stored axes. Apply orientation to the gray samples:
        // ImageIO's transformed thumbnails can lose rows in small TIFFs.
        let orientation = meta[kCGImagePropertyOrientation] as? Int ?? 1
        let swap = orientation >= 5, flipX = [2,3,7,8].contains(orientation), flipY = [3,4,6,7].contains(orientation)
        let width = swap ? rows : cols, height = swap ? cols : rows
        guard (1...8).contains(orientation), let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let buffer = context.data else { throw FeatureError("无法将图片转换为灰度表格") }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(frame, in: rect)
        let bytes = UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: rows * cols)
        return withExtendedLifetime(context) {
            var result = [Float]()
            result.reserveCapacity(rows * cols)
            for row in 0..<rows {
                for col in 0..<cols {
                    let x = swap ? row : col, y = swap ? col : row
                    let sx = flipX ? width - 1 - x : x
                    let sy = flipY ? height - 1 - y : y
                    result.append(Float(bytes[sy * width + sx]) / 255)
                }
            }
            return result
        }
    }

    // AudioToolbox reads only the in-memory payload. The backing storage lives
    // through ExtAudioFileDispose and AudioFileClose, even on an early throw.
    private static func audio(_ data: Data, _ count: Int) throws -> [Float] {
        try data.withUnsafeBytes { raw in
            var storage = raw
            return try withUnsafeMutablePointer(to: &storage) { context in
                var file: AudioFileID?
                let status = AudioFileOpenWithCallbacks(context, { client, offset, request, destination, actual in
                    let buffer = client.assumingMemoryBound(to: UnsafeRawBufferPointer.self).pointee
                    actual.pointee = 0
                    guard offset >= 0 else { return kAudio_ParamError }
                    guard offset < buffer.count, let base = buffer.baseAddress else { return noErr }
                    let length = min(Int(request), buffer.count - Int(offset))
                    destination.copyMemory(from: base.advanced(by: Int(offset)), byteCount: length)
                    actual.pointee = UInt32(length)
                    return noErr
                }, nil, { client in
                    Int64(client.assumingMemoryBound(to: UnsafeRawBufferPointer.self).pointee.count)
                }, nil, 0, &file)
                guard status == noErr, let file else { throw FeatureError("音频文件损坏或格式不支持") }
                defer { AudioFileClose(file) }
                var ref: ExtAudioFileRef?
                guard ExtAudioFileWrapAudioFileID(file, false, &ref) == noErr, let ref else {
                    throw FeatureError("无法打开音频解码器")
                }
                defer { ExtAudioFileDispose(ref) }
                return try waveform(ref, count)
            }
        }
    }

    private static func waveform(_ ref: ExtAudioFileRef, _ count: Int) throws -> [Float] {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(ref, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr,
              (1...32).contains(format.mChannelsPerFrame), (1...384_000).contains(format.mSampleRate) else {
            throw FeatureError("音频声道数或采样率超限")
        }
        let channels = Int(format.mChannelsPerFrame), frameBytes = UInt32(channels * MemoryLayout<Float>.stride)
        var client = AudioStreamBasicDescription(mSampleRate: format.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: frameBytes, mFramesPerPacket: 1,
            mBytesPerFrame: frameBytes, mChannelsPerFrame: format.mChannelsPerFrame, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ClientDataFormat, size, &client) == noErr else {
            throw FeatureError("无法解码为浮点波形")
        }
        let block = 4096
        var samples = [Float](repeating: 0, count: channels * block), mono = [Float]()
        try samples.withUnsafeMutableBufferPointer { pcm in
            while true {
                var frames = UInt32(block)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                    mDataByteSize: frames * frameBytes, mData: pcm.baseAddress))
                guard ExtAudioFileRead(ref, &frames, &list) == noErr, frames <= block,
                      list.mBuffers.mDataByteSize >= frames * frameBytes else { throw FeatureError("音频解码失败") }
                guard frames > 0 else { break }
                guard mono.count + Int(frames) <= 16_777_216 else { throw FeatureError("解码后音频超过 16,777,216 帧") }
                for frame in 0..<Int(frames) {
                    var sum = 0.0
                    for c in 0..<channels { sum += Double(pcm[frame * channels + c]) }
                    let value = Float(sum / Double(channels))
                    guard value.isFinite else { throw FeatureError("音频包含非有限数值") }
                    mono.append(value)
                }
            }
        }
        guard !mono.isEmpty else { throw FeatureError("音频没有可用采样") }
        // Include both endpoints. For one requested value take the midpoint.
        return (0..<count).map { i in
            let position = count > 1 ? Double(i * (mono.count - 1)) / Double(count - 1) : Double(mono.count - 1) / 2
            let left = Int(position), right = min(left + 1, mono.count - 1)
            let t = position - Double(left)
            return Float(Double(mono[left]) * (1 - t) + Double(mono[right]) * t)
        }
    }
}
