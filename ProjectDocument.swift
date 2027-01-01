import AppKit

/// Single artwork for the save sheet, recent projects and macOS document icons.
/// The paper is 34 by 43 units with a top-left origin in a flipped context.
enum ProjectDocument {
    private static func color(_ rgb:Int)->NSColor {
        NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,
                blue:CGFloat(rgb&255)/255,alpha:1)
    }
    static func image(_ side:CGFloat)->NSImage {
        NSImage(size:NSSize(width:side,height:side),flipped:true){rect in
            draw(in:rect)
            return true
        }
    }
    static func draw(in frame:NSRect){
        NSGraphicsContext.saveGraphicsState()
        defer{NSGraphicsContext.restoreGraphicsState()}
        let scale=min(frame.width/34,frame.height/43)
        var transform=AffineTransform()
        transform.translate(x:frame.midX,y:frame.midY)
        transform.scale(scale)
        transform.translate(x:-41,y:-42.5)
        (transform as NSAffineTransform).concat()
        let paper=NSBezierPath()
        paper.move(to:NSPoint(x:30,y:21))
        paper.line(to:NSPoint(x:47,y:21))
        paper.line(to:NSPoint(x:58,y:32))
        paper.line(to:NSPoint(x:58,y:58))
        paper.curve(to:NSPoint(x:52,y:64),controlPoint1:NSPoint(x:58,y:62),controlPoint2:NSPoint(x:56,y:64))
        paper.line(to:NSPoint(x:30,y:64))
        paper.curve(to:NSPoint(x:24,y:58),controlPoint1:NSPoint(x:26,y:64),controlPoint2:NSPoint(x:24,y:62))
        paper.line(to:NSPoint(x:24,y:27))
        paper.curve(to:NSPoint(x:30,y:21),controlPoint1:NSPoint(x:24,y:23),controlPoint2:NSPoint(x:26,y:21))
        paper.close()
        NSGradient(starting:color(0xf4f0ff),ending:color(0xc3b1ef))?.draw(in:paper,angle:90)
        let fold=NSBezierPath()
        fold.move(to:NSPoint(x:47,y:21));fold.line(to:NSPoint(x:47,y:28))
        fold.curve(to:NSPoint(x:51,y:32),controlPoint1:NSPoint(x:47,y:31),controlPoint2:NSPoint(x:48,y:32))
        fold.line(to:NSPoint(x:58,y:32));fold.close()
        color(0x9983cf).setFill();fold.fill()
        for (offset,tone) in [0x552e9f,0x8953dd,0xb080ff].enumerated(){
            let y=51.0-Double(offset)*5
            let plane=NSBezierPath()
            plane.move(to:NSPoint(x:41,y:y-5.5));plane.line(to:NSPoint(x:51,y:y))
            plane.line(to:NSPoint(x:41,y:y+5.5));plane.line(to:NSPoint(x:31,y:y));plane.close()
            color(tone).setFill();plane.fill()
        }
    }
}
