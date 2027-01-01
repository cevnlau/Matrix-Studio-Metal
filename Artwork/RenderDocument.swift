import AppKit

// Draw straight into transparent sRGB pixels, independently at each resolution.
@main enum RenderDocument {
    static func main() throws {
        let out=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        for points in [16,32,128,256,512] {
            for factor in [1,2] {
                let px=points*factor, size=CGFloat(px)
                guard let context=CGContext(data:nil,width:px,height:px,bitsPerComponent:8,bytesPerRow:0,
                   space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
                else {throw CocoaError(.fileWriteUnknown)}
                context.translateBy(x:0,y:size)
                context.scaleBy(x:1,y:-1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current=NSGraphicsContext(cgContext:context,flipped:true)
                // One pixel of margin at 16 px. Keep an even, pixel-aligned silhouette.
                let inset=round(size/16)
                ProjectDocument.draw(in:NSRect(x:0,y:inset,width:size,height:size-2*inset))
                NSGraphicsContext.restoreGraphicsState()
                guard let bitmap=context.makeImage(),let png=NSBitmapImageRep(cgImage:bitmap).representation(using:.png,properties:[:])
                else {throw CocoaError(.fileWriteUnknown)}
                let name="icon_\(points)x\(points)" + (factor==2 ? "@2x":"") + ".png"
                try png.write(to:out.appendingPathComponent(name))
            }
        }
    }
}
