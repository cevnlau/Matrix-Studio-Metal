import AppKit
import CoreText

// View-local snapshots in model space. Moving the camera changes only the
// destination transform. Cells remain real hit targets, never image coordinates.
final class CardCache {
    private struct State:Equatable {
        var revision:Int,mode:DisplayMode,step:Int?
    }
    private struct Key:Equatable {
        var box:Rect,offset:Pt,active:Bool,focus:Int?,badge:String?,tint:Int?
    }
    private struct Image {
        var key:Key,rect:Rect,bitmap:CGImage,hits:[(Rect,Hit)]
        var cost:Int {bitmap.bytesPerRow*bitmap.height}
    }
    private var images=[Int:Image]()
    private var state:State?
    private(set) var bytes=0
    private(set) var reused=0
    private static let limit=32*1024*1024
    let digits=SmallNumbers()
    func prepare(_ board:Canvas) {
        let s=board.s
        let next=board.denseCards ? State(revision:s.liveRevision,mode:s.mode,step:s.running ? nil:s.sheet.step):nil
        guard state != next else{return}
        images.removeAll(keepingCapacity:true)
        bytes=0
        state=next
    }
    func draw(_ t:Tile,on board:Canvas){
        let id=t.id,box=board.rect(t)
        guard board.screen(box.insetBy(dx:-24,dy:-10)).intersects(board.bounds) else{
            board.hits.append((box,.tile(id)));return
        }
        let s=board.s
        // Keep hover and source/target outlines in vector space. During a
        // resize the router can move sockets on neighbouring tiles too.
        // Composite the same cached pixels during the fade and at rest.
        // Opacity is applied by Canvas outside this cache, never baked in.
        guard state != nil,!s.isUpdating(id),board.sizePreview==nil,t.sampler==nil,
              board.hoveredSource?.id != id,board.frozenGroups.isEmpty,
              s.highlightedIndices[id]==nil else{
            board.paintTile(t);return
        }
        let key=Key(box:box,offset:board.offsets[id] ?? .zero,
                    active:s.selectedTiles.contains(id) || s.focus==id,focus:s.focus,
                    badge:s.badges[id]?.title,tint:s.badges[id]?.tint)
        let item:Image
        if let cached=images[id],cached.key==key {
            item=cached;reused+=1
        }else{
            if let old=images.removeValue(forKey:id){bytes-=old.cost}
            let rect=box.insetBy(dx:-9,dy:-9)
            let w=Int(ceil(rect.width*0.84)),h=Int(ceil(rect.height*0.84))
            guard w*h<=550000,bytes+w*h*4<=Self.limit,
                  let cg=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                   space:CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{
                board.paintTile(t);return
            }
            cg.translateBy(x:0,y:CGFloat(h))
            cg.scaleBy(x:CGFloat(w)/rect.width,y:-CGFloat(h)/rect.height)
            cg.translateBy(x:-rect.minX,y:-rect.minY)
            let n=board.hits.count
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current=NSGraphicsContext(cgContext:cg,flipped:true)
            board.paintTile(t,omitCells:s.running)
            NSGraphicsContext.restoreGraphicsState()
            let targets=Array(board.hits[n...])
            board.hits.removeSubrange(n...)
            guard let bitmap=cg.makeImage() else{board.paintTile(t);return}
            item=Image(key:key,rect:rect,bitmap:bitmap,hits:targets)
            images[id]=item;bytes+=item.cost
        }
        let out=NSGraphicsContext.current!.cgContext
        out.saveGState()
        out.translateBy(x:item.rect.minX,y:item.rect.maxY)
        out.scaleBy(x:1,y:-1)
        out.interpolationQuality = .low
        out.draw(item.bitmap,in:Rect(origin:.zero,size:item.rect.size))
        out.restoreGState()
        if s.running && !t.folded && t.inputRole != .text && s.plan.shapes[id] != nil {
            // While the weights change, only cache the frame. Keep handles
            // above the cell hit areas, with the background below both.
            board.hits.append(contentsOf:item.hits.prefix(1))
            board.paintCells(t,board.viewport(t),fast:true)
            board.hits.append(contentsOf:item.hits.dropFirst())
        }else{board.hits.append(contentsOf:item.hits)}
    }
}

// Avoid repeated paragraph layout for fixed-pitch numerical cells at small
// scales. Other scripts and long strings keep the standard text renderer.
final class SmallNumbers {
    private let font=mono() as CTFont
    private var lookup=[CGGlyph](repeating:0,count:128)
    private let advance:CGFloat,baseline:CGFloat
    private var glyphs=[CGGlyph](repeating:0,count:20)
    private var pos=[Pt](repeating:.zero,count:20)
    init(){
        let chars=(0..<128).map{UniChar($0)}
        CTFontGetGlyphsForCharacters(font,chars,&lookup,chars.count)
        var zero=lookup[48]
        advance=CTFontGetAdvancesForGlyphs(font,.horizontal,&zero,nil,1)
        baseline=(CTFontGetAscent(font)-CTFontGetDescent(font))/2
        for i in pos.indices {pos[i].x=CGFloat(i)*advance}
    }
    func draw(_ text:String,in rect:Rect,ink:C,context:CGContext)->Bool{
        let n=text.utf8.count
        guard n>0,n<=glyphs.count,CGFloat(n)*advance<rect.width else{return false}
        for (i,byte) in text.utf8.enumerated(){
            guard byte<128,lookup[Int(byte)] != 0 else{return false}
            glyphs[i]=lookup[Int(byte)]
        }
        context.saveGState()
        context.translateBy(x:rect.midX-advance*CGFloat(n)/2,y:rect.midY+baseline)
        context.scaleBy(x:1,y:-1)
        let previous=context.textMatrix
        context.textMatrix = .identity
        context.setFillColor(ink.cgColor)
        CTFontDrawGlyphs(font,glyphs,pos,n,context)
        context.textMatrix=previous
        context.restoreGState()
        return true
    }
}
