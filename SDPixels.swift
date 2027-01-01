import Foundation
import CoreGraphics
import ImageIO
import Darwin

/// Forward diffusion on sRGB pixels only. No encoder, sampler or model weights.
enum SDPixels {
    private static let side = 1024
    private static let byteLimit = 64 * 1024 * 1024

    static func normalize(_ input: URL, to output: URL) throws {
        try autoreleasepool {
            let bitmap = try decode(input, normalized: false)
            try save(bitmap, to: output)
        }
    }

    static func noise(_ input: URL, output: URL, seed: Int, steps: Int,
                      cancelled: () -> Bool, emit: (Int, Int, URL) -> Void) throws {
        guard (1...alphaBar.count).contains(steps) else { throw Issue("加噪步数应为 1 到 1000") }
        guard !cancelled() else { return }
        let bitmap = try autoreleasepool { try decode(input, normalized: true) }
        guard let memory = bitmap.data else { throw Issue("无法读取原图像素") }
        let pixels = bitmap.width * bitmap.height
        let clean = Array(UnsafeRawBufferPointer(start: memory, count: 4 * pixels))

        // Draw one epsilon per channel and reuse it across time. Each frame
        // comes from x0 directly, never from a clipped preceding PNG.
        var random = Gaussian(state: UInt64(truncatingIfNeeded: seed))
        var epsilon = [Float](repeating: 0, count: 3 * pixels + 1)
        for i in stride(from: 0, to: 3 * pixels, by: 2) {
            if i & 0xffff == 0, cancelled() { return }
            let pair = random.pair()
            epsilon[i] = pair.0
            epsilon[i + 1] = pair.1
        }
        for frame in 1...steps {
            let t = steps == 1 ? 999 : ((frame - 1) * 999 + (steps - 1) / 2) / (steps - 1)
            let signal = Float(sqrt(alphaBar[t]))
            let sigma = Float(sqrt(1 - alphaBar[t]))
            // A makeImage() snapshot may share its backing store until the next write.
            guard let rgbx = bitmap.data?.assumingMemoryBound(to: UInt8.self) else {
                throw Issue("无法写入预览像素")
            }
            for pixel in 0..<pixels {
                if pixel & 0x3fff == 0, cancelled() { return }
                for c in 0..<3 {
                    let offset = pixel * 4 + c
                    let x0 = Float(clean[offset]) / 127.5 - 1
                    let xt = signal * x0 + sigma * epsilon[pixel * 3 + c]
                    rgbx[offset] = UInt8(clamping: Int(((xt + 1) * 127.5).rounded()))
                }
            }
            guard !cancelled() else { return }
            let url = output.appendingPathComponent("noise-\(frame).png")
            try autoreleasepool { try save(bitmap, to: url) }
            guard !cancelled() else { return }
            emit(frame, t, url)
        }
    }

    // SD 1.x scaled-linear beta schedule. Index 0 already includes beta[0].
    private static let alphaBar: [Double] = {
        let start = sqrt(0.00085), end = sqrt(0.012)
        var alpha = 1.0
        return (0..<1000).map { t in
            let root = start + (end - start) * Double(t) / 999
            alpha *= 1 - root * root
            return alpha
        }
    }()

    // SplitMix64 and Box–Muller with uniforms strictly inside (0, 1).
    private struct Gaussian {
        var state: UInt64
        mutating func uniform() -> Double {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return (Double((z ^ (z >> 31)) >> 12) + 0.5) * 0x1p-52
        }
        mutating func pair() -> (Float, Float) {
            let radius = sqrt(-2 * log(uniform()))
            let angle = 2 * Double.pi * uniform()
            return (Float(radius * cos(angle)), Float(radius * sin(angle)))
        }
    }

    private static func local(_ url: URL) -> Bool {
        url.isFileURL && ((url.host ?? "").isEmpty || url.host == "localhost") && !url.path.utf8.contains(0)
    }

    private static func read(_ input: URL) throws -> Data {
        guard local(input) else { throw Issue("请选择本机图片文件") }
        let fd = open(input.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Issue("无法打开原图，请选择可读取的普通文件") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size > 0, st.st_size <= byteLimit,
              let data = try file.read(upToCount: Int(st.st_size) + 1), data.count == st.st_size else {
            throw Issue("原图须为不超过 64 MiB 的完整图片文件")
        }
        return data
    }

    // Check the container before asking ImageIO to parse anything. Pass bytes
    // only, never an origin URL. Exclude HEIC data reference tables.
    private static func format(_ data: Data) throws -> String {
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return "public.png" }
        if data.starts(with: [255, 216, 255]) { return "public.jpeg" }
        if data.starts(with: [73, 73, 42, 0]) || data.starts(with: [77, 77, 0, 42]) { return "public.tiff" }
        if data.count >= 16, data[4..<8].elementsEqual("ftyp".utf8),
           ["heic", "heix", "mif1"].contains(String(decoding: data[8..<12], as: UTF8.self)) {
            guard data.range(of: Data("dref".utf8)) == nil else { throw Issue("不支持含数据引用表的 HEIC 图片") }
            return "public.heic"
        }
        throw Issue("请选择 PNG、JPEG、HEIC 或 TIFF 图片")
    }

    private static func decode(_ input: URL, normalized: Bool) throws -> CGContext {
        let data = try read(input)
        let type = try format(data)
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false, kCGImageSourceTypeIdentifierHint: type]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary),
              let actualType = CGImageSourceGetType(source) as String?, actualType == type,
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else {
            throw Issue("图片损坏、格式不符或包含多帧，请选择单张静态图片")
        }
        guard (1...16384).contains(width), (1...16384).contains(height), width * height <= 64_000_000 else {
            throw Issue("原图长边不可超过 16384 像素，总像素不可超过 6400 万")
        }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        let longest = max(width, height)
        guard (1...8).contains(orientation),
              !normalized || (type == "public.png" && longest <= side && orientation == 1) else {
            throw Issue("原图方向或尺寸无效，请重新导入图片")
        }

        // Avoid transformed thumbnails for small TIFFs. Orient the drawing
        // with a single lossless axis swap/reflection for every format.
        var decodeOptions: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true,
                                             kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR]
        let image: CGImage?
        if longest > side {
            decodeOptions[kCGImageSourceCreateThumbnailFromImageAlways] = true
            decodeOptions[kCGImageSourceThumbnailMaxPixelSize] = side
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary)
        }
        guard let image, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw Issue("原图解码失败，请检查文件是否完整")
        }
        let ratio = min(1.0, Double(side) / Double(longest))
        let w = max(1, Int((Double(width) * ratio).rounded()))
        let h = max(1, Int((Double(height) * ratio).rounded()))
        let swap = orientation >= 5
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: swap ? h : w, height: swap ? w : h,
                                  bitsPerComponent: 8, bytesPerRow: (swap ? h : w) * 4,
                                  space: space, bitmapInfo: flags) else { throw Issue("无法创建图片缓冲区") }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        if swap {
            ctx.concatenate(CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: CGFloat(h), ty: CGFloat(w)))
        }
        if [2, 3, 7, 8].contains(orientation) {
            ctx.translateBy(x: CGFloat(w), y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        if [3, 4, 6, 7].contains(orientation) {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx
    }

    private static func save(_ bitmap: CGContext, to output: URL) throws {
        let bytes = NSMutableData()
        guard local(output), let image = bitmap.makeImage(),
              let writer = CGImageDestinationCreateWithData(bytes as CFMutableData, "public.png" as CFString, 1, nil)
        else { throw Issue("无法创建预览图片") }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw Issue("无法编码预览图片") }
        try (bytes as Data).write(to: output, options: .withoutOverwriting)
    }
}
