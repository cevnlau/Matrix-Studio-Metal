import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

private typealias CorpusItem = CorpusCLI.Library.Entry
private let corpusSplit = ["train":"训练", "validation":"验证", "test":"测试"]

private struct ViewerError: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
    var errorDescription: String? { description }
}

private func corpusIcon(_ name:String, _ rect:Rect, _ ink:C = Chrome.link) {
    let image = NSImage(systemSymbolName:name,accessibilityDescription:nil)?
        .withSymbolConfiguration(.init(paletteColors:[ink]))
    guard let image else { return }
    let scale = min(rect.width / image.size.width,rect.height / image.size.height)
    let w=image.size.width*scale,h=image.size.height*scale
    image.draw(in:Rect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h),
               from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
}

private func corpusButton(_ icon:String, _ name:String, _ action:@escaping ()->Void) -> Tool {
    let button=Tool("",icon,action)
    button.setAccessibilityLabel(name)
    button.toolTip=name
    return button
}

// Never materialize a view for every record or every vector element.
private final class CorpusListCell: Overlay {
    var entry:CorpusItem?
    var active=false
    override func draw(_ dirty: Rect) {
        guard let e=entry else { return }
        let r=bounds.insetBy(dx:4,dy:2)
        if active { roundBox(r,10,Chrome.pausedAction,Chrome.focus.withAlphaComponent(0.55),0.8) }
        let ink=active ? white:muted
        txt(e.id,Rect(x:16,y:9,width:r.width-68,height:19),ui(13,.semibold))
        txt(corpusSplit[e.split] ?? e.split,Rect(x:r.maxX-51,y:9,width:38,height:19),ui(11,.medium),ink,.right)
        var x:CGFloat=16
        for (show,symbol) in [(e.text != nil,"text.alignleft"),(e.image,"photo"),(e.audio,"waveform"),(!e.shapes.isEmpty,"square.grid.2x2")] where show {
            corpusIcon(symbol,Rect(x:x,y:35,width:14,height:14),ink)
            x+=22
        }
        let preview=e.text.map{String($0.prefix(48)).replacingOccurrences(of:"\n",with:" ")} ?? e.shapes.keys.sorted().joined(separator:"  ")
        txt(preview,Rect(x:x+3,y:31,width:max(0,r.maxX-x-16),height:20),ui(11),ink)
    }
}

private final class CorpusVector: Overlay {
    let name:String, values:[Float], shape:[Int]
    private var page=0, strideRows=1, strideCols=1, pages=1
    private let back=corpusButton("chevron.left","上一页"){}
    private let next=corpusButton("chevron.right","下一页"){}
    private let number=field("1")
    private var columns:Int {shape.last ?? values.count}
    private var rows:Int {values.count/columns}
    var isSmall:Bool {columns<=2 && rows<=8 && shape.count<=2}
    init(_ title:String, _ vector:[Float], _ dimensions:[Int]) {
        name=title;values=vector;shape=dimensions
        super.init(frame:.zero)
        back.actionBlock={ [weak self] in self?.step(-1) }
        next.actionBlock={ [weak self] in self?.step(1) }
        number.font=mono(11);number.alignment = .right
        number.target=self;number.action=#selector(go)
        number.setAccessibilityLabel("向量页码")
        toolTip=title+"  "+shape.map(String.init).joined(separator:" × ")
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func go(){ page=Int(number.stringValue).map{max(1,min(pages,$0))-1} ?? page; step(0) }
    private func step(_ n:Int){
        page=max(0,min(pages-1,page+n))
        number.stringValue=String(page+1)
        back.isEnabled=page>0;next.isEnabled=page+1<pages
        needsDisplay=true
    }
    func height(_ width:CGFloat)->CGFloat {
        strideRows=min(8,rows)
        strideCols=max(1,min(columns,Int((width-92)/101)))
        pages=((rows+strideRows-1)/strideRows)*((columns+strideCols-1)/strideCols)
        let h=CGFloat(53+25*(strideRows+1)+(pages>1 ? 34:0))
        if pages>1 {
            put(back,width-205,h-39,32,26)
            put(number,width-166,h-37,54,23)
            put(next,width-45,h-39,32,26)
        }
        for v in [back,next,number] as [NSView] { v.isHidden=pages<2 }
        step(0)
        return h
    }
    override func draw(_ dirty:Rect){
        roundBox(bounds.insetBy(dx:0.5,dy:0.5),15,color(0x262626),color(0x383838))
        let dimensions=shape.map(String.init).joined(separator:" × ")
        let w=min(bounds.width*0.55,metricWidth(dimensions,mono(11,true)))
        txt(name,Rect(x:15,y:9,width:bounds.width-w-34,height:22),ui(13,.semibold))
        metricText(dimensions,Rect(x:bounds.width-w-14,y:9,width:w,height:22),mono(11,true),Chrome.link,.right)
        let across=(columns+strideCols-1)/strideCols
        let firstRow=page/across*strideRows,firstCol=page%across*strideCols
        let visibleCols=min(strideCols,columns-firstCol)
        let step=(bounds.width-84)/CGFloat(visibleCols)
        for r in -1..<min(strideRows,rows-firstRow) {
            for c in -1..<visibleCols {
                let box=Rect(x:c<0 ? 13:71+CGFloat(c)*step,y:39+CGFloat(r+1)*25,
                             width:c<0 ? 56:step-2,height:23)
                let head=r<0 || c<0
                roundBox(box,4,color(head ? 0x404040:0x303030))
                let item:String
                if r<0 { item=c<0 ? "行 ↓":"列 "+String(firstCol+c+1) }
                else if c<0 { item=String(firstRow+r+1) }
                else { item=num(values[(firstRow+r)*columns+firstCol+c]) }
                txt(item,box,head ? ui(11,.semibold):mono(11,true),head ? color(0xd7d7d7):white,.center)
            }
        }
        if pages>1 { metricText("/ "+String(pages),Rect(x:bounds.width-108,y:bounds.height-37,width:61,height:23),mono(),muted,.center) }
    }
}

private final class CorpusInspector: Overlay {
    private let textScroll=NSScrollView()
    private let text=NSTextView()
    private let photo=NSImageView()
    private let imageButton=corpusButton("arrow.up.left.and.arrow.down.right","放大图片"){}
    let playButton=corpusButton("play.fill","播放"){}
    let seek=NSSlider(value:0,minValue:0,maxValue:1,target:nil,action:nil)
    private let time=label("",11,muted)
    private var vectors=[CorpusVector]()
    private var textBlock=Rect.zero,imageBlock=Rect.zero,audioBlock=Rect.zero
    private var imageSize="", audioSize=""
    private var expanded=false
    private var hasText=false,hasAudio=false
    private var vectorTop:CGFloat=0
    private var empty="未打开语料"
    var resize:(()->Void)?
    override init(frame:Rect){
        super.init(frame:frame)
        photo.imageScaling = .scaleProportionallyUpOrDown
        photo.imageFrameStyle = .none
        imageButton.actionBlock={ [weak self] in
            guard let self else {return}
            expanded.toggle()
            imageButton.icon=expanded ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right"
            imageButton.toolTip=expanded ? "缩小图片":"放大图片"
            imageButton.setAccessibilityLabel(imageButton.toolTip)
            resize?()
        }
        text.isEditable=false;text.isSelectable=true;text.drawsBackground=false
        text.textContainerInset = .zero;text.textContainer?.lineFragmentPadding=0
        text.isHorizontallyResizable=false;text.isVerticallyResizable=true
        text.textContainer?.widthTracksTextView=true
        text.autoresizingMask = [.width]
        textScroll.drawsBackground=false;textScroll.hasVerticalScroller=true
        textScroll.autohidesScrollers=true;textScroll.documentView=text
        seek.isContinuous=true;seek.trackFillColor=Chrome.focus;seek.setAccessibilityLabel("播放进度")
        time.font=mono(11);time.alignment = .right
        playButton.bezelColor=Chrome.action
    }
    required init?(coder:NSCoder){fatalError()}
    func update(_ e:CorpusItem?,_ record:CorpusRecord?,audio:AVAudioPlayer?,loaded:Bool) {
        for v in vectors { v.removeFromSuperview() }
        vectors=[]
        empty=loaded ? "无匹配记录":"未打开语料"
        hasText=record?.text != nil; hasAudio=record?.audio != nil
        text.string=record?.text ?? ""
        text.font=ui(15);text.textColor=white
        text.setSelectedRange(NSRange(location:0,length:0));text.scrollToBeginningOfDocument(nil)
        expanded=false;photo.image=nil;imageSize=""
        imageButton.icon="arrow.up.left.and.arrow.down.right";imageButton.toolTip="放大图片"
        imageButton.setAccessibilityLabel("放大图片")
        if let bytes=record?.image, let src=CGImageSourceCreateWithData(bytes as CFData,nil) {
            let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2400]
            if let frame=CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) {
                photo.image=NSImage(cgImage:frame,size:.zero)
                if let info=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
                   let w=info[kCGImagePropertyPixelWidth] as? Int,let h=info[kCGImagePropertyPixelHeight] as? Int {
                    let rotated=(info[kCGImagePropertyOrientation] as? Int ?? 1)>=5
                    imageSize=rotated ? "\(h) × \(w)":"\(w) × \(h)"
                }
            }
        }
        playButton.isEnabled=audio != nil; seek.isEnabled=audio != nil
        seek.maxValue=audio?.duration ?? 1
        if let audio {
            audioSize=String(format:"%g kHz",audio.format.sampleRate/1000)+" · \(audio.numberOfChannels) 声道"
        } else { audioSize="无法解码" }
        refresh(audio)
        if let e,let record {
            for key in record.vectors.keys.sorted() {
                guard let values=record.vectors[key], !values.isEmpty else {continue}
                let block=CorpusVector(key,values,e.shapes[key] ?? [values.count])
                if let detail=e.descriptions[key]{block.toolTip=(block.toolTip ?? key)+"\n"+detail}
                vectors.append(block)
            }
        }
    }
    func refresh(_ audio:AVAudioPlayer?) {
        let playing=audio?.isPlaying == true
        playButton.icon=playing ? "pause.fill":"play.fill"
        playButton.toolTip=playing ? "暂停":"播放"
        playButton.setAccessibilityLabel(playButton.toolTip)
        func clock(_ s:Double)->String {String(format:"%02d:%02d.%02d",Int(s)/60,Int(s)%60,Int(s*100)%100)}
        seek.doubleValue=audio?.currentTime ?? 0
        metricLabel(time,audio.map{clock($0.currentTime)+" / "+clock($0.duration)} ?? "—")
    }
    func fit(_ area:NSSize) {
        let pad:CGFloat=20,gap:CGFloat=12,width=max(300,area.width-2*pad)
        let showImage=photo.image != nil, sideBySide=showImage && !expanded && (hasText || hasAudio) && width>=490
        let photoWidth=sideBySide ? min(230,width*0.36):width
        let infoWidth=sideBySide ? width-photoWidth-gap:width
        var y:CGFloat=4
        imageBlock = .zero;textBlock = .zero;audioBlock = .zero
        photo.isHidden = !showImage; imageButton.isHidden = !showImage
        textScroll.isHidden = !hasText
        playButton.isHidden = !hasAudio; seek.isHidden = !hasAudio; time.isHidden = !hasAudio
        if showImage && !sideBySide {
            let h = expanded ? max(360,area.height-26) : min(296,width*0.65)
            imageBlock=Rect(x:pad,y:y,width:width,height:h)
            y+=h+gap
        }
        if hasText {
            let textWidth=infoWidth-32
            let h=ceil((String(text.string.prefix(2500)) as NSString).boundingRect(with:NSSize(width:textWidth,height:480),
                options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:ui(15)]).height)
            let height=max(sideBySide && !hasAudio ? 208:100,min(256,h+62))
            textBlock=Rect(x:pad,y:y,width:infoWidth,height:height)
            put(textScroll,pad+16,y+44,textWidth,height-56)
            text.frame.size.width=textScroll.contentSize.width
            y+=height+gap
        }
        if hasAudio {
            let h:CGFloat=sideBySide && !hasText ? 184:100
            audioBlock=Rect(x:pad,y:y,width:infoWidth,height:h)
            let mid=y+h/2+10
            put(playButton,pad+14,mid-17,39,35)
            put(seek,pad+63,mid-11,infoWidth-77,22)
            put(time,pad+9,y+h-26,infoWidth-25,17)
            y+=h+gap
        }
        if sideBySide {imageBlock=Rect(x:pad+infoWidth+gap,y:4,width:photoWidth,height:y-gap-4)}
        if showImage {
            let b=imageBlock
            put(photo,b.minX+12,b.minY+40,b.width-24,b.height-52)
            put(imageButton,b.maxX-44,b.minY+7,32,25)
        }
        if !vectors.isEmpty {
            vectorTop=y+6;y+=36
            var i=0
            while i<vectors.count {
                let pair=width>=592 && i+1<vectors.count && vectors[i].isSmall && vectors[i+1].isSmall
                let w=pair ? floor((width-gap)/2):width
                var height:CGFloat=0
                for c in 0..<(pair ? 2:1) {
                    let card=vectors[i+c],h=card.height(w)
                    put(card,pad+CGFloat(c)*(w+gap),y,w,h)
                    height=max(height,h)
                }
                y+=height+gap;i+=pair ? 2:1
            }
        }
        frame.size=NSSize(width:area.width,height:max(area.height,y+8))
        needsDisplay=true
    }
    override func draw(_ dirty:Rect) {
        if !hasText && !hasAudio && vectors.isEmpty && photo.image==nil {
            corpusIcon("tray",Rect(x:bounds.midX-18,y:bounds.midY-37,width:36,height:32),muted)
            txt(empty,Rect(x:0,y:bounds.midY+4,width:bounds.width,height:23),ui(14,.medium),muted,.center)
            return
        }
        for (box,title,symbol,meta) in [(textBlock,"文本","text.alignleft","\(text.string.count) 字"),(imageBlock,"图像","photo",imageSize),(audioBlock,"音频","waveform",audioSize)] where !box.isEmpty {
            roundBox(box.insetBy(dx:0.5,dy:0.5),15,color(0x262626),color(0x383838))
            corpusIcon(symbol,Rect(x:box.minX+16,y:box.minY+15,width:14,height:14))
            txt(title,Rect(x:box.minX+38,y:box.minY+11,width:40,height:21),ui(13,.semibold))
            let margin:CGFloat=box==imageBlock ? 51:16
            metricText(meta,Rect(x:box.minX+74,y:box.minY+11,width:box.width-74-margin,height:21),ui(11,.medium),muted,.right)
        }
        if !vectors.isEmpty {
            txt("向量",Rect(x:21,y:vectorTop,width:48,height:22),ui(14,.semibold))
            metricText("\(vectors.count) 组",Rect(x:61,y:vectorTop,width:130,height:22),ui(12),muted)
        }
    }
}

private final class CorpusRoot: DarkView {
    var resize:(()->Void)?
    var side:CGFloat {min(282,max(218,floor(bounds.width*0.27)))}
    override func layout(){super.layout();resize?()}
    override func draw(_ rect:Rect) {
        super.draw(rect)
        color(0x222222).setFill();Rect(x:0,y:0,width:side,height:bounds.height).fill()
        line(Pt(x:side,y:0),Pt(x:side,y:bounds.height),color(0x393939))
    }
}

final class CorpusViewer: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, AVAudioPlayerDelegate {
    private let panel:NSWindow
    private let root=CorpusRoot(frame:.zero), info=CorpusInspector(frame:.zero)
    private let list=NSTableView(), column=NSTableColumn(identifier:.init("record"))
    private let listScroll=NSScrollView(),detailScroll=NSScrollView()
    private let search=NSSearchField(), segments=NSSegmentedControl(labels:["全部","训练","验证","测试"],trackingMode:.selectOne,target:nil,action:nil)
    private let titleField=label("语料",16), heading=label("语料查看器",17), counter=label("",11,muted)
    private let status=label("",12,Chrome.link), position=label("",12,muted)
    private let folder=corpusButton("folder","打开语料"){}
    private let previous=corpusButton("chevron.up","上一条"){}, next=corpusButton("chevron.down","下一条"){}
    private var library:CorpusCLI.Library?, url:URL?, current:CorpusItem?
    private var audio:AVAudioPlayer?, timer:Timer?
    private var filtered=[CorpusItem](), changing=false

    override init() {
        let area=NSScreen.main?.visibleFrame.size ?? NSSize(width:1100,height:800)
        panel=NSWindow(contentRect:Rect(x:0,y:0,width:min(1060,area.width-28),height:min(740,area.height-68)),
                       styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        super.init()
        panel.isReleasedWhenClosed=false;panel.delegate=self
        panel.contentMinSize=NSSize(width:680,height:405)
        panel.appearance=NSAppearance(named:.darkAqua);panel.title="语料查看器"
        panel.titlebarSeparatorStyle = .none;panel.backgroundColor=Chrome.background;panel.contentView=root
        panel.center()
        search.placeholderString="搜索语料";search.sendsSearchStringImmediately=true
        search.target=self;search.action=#selector(filterChanged)
        segments.selectedSegment=0;segments.target=self;segments.action=#selector(filterChanged)
        segments.selectedSegmentBezelColor=Chrome.action
        folder.actionBlock={ [weak self] in self?.browse() }
        previous.actionBlock={ [weak self] in self?.step(-1) }
        next.actionBlock={ [weak self] in self?.step(1) }
        heading.font=ui(17,.semibold);titleField.font=ui(15,.semibold)
        position.font=mono();position.alignment = .right
        column.resizingMask=[.autoresizingMask];list.addTableColumn(column)
        list.headerView=nil;list.rowHeight=59;list.intercellSpacing = .zero
        list.style = .plain;list.selectionHighlightStyle = .none;list.backgroundColor = .clear
        list.allowsMultipleSelection=false;list.allowsEmptySelection=false;list.focusRingType = .none
        list.delegate=self;list.dataSource=self
        for scroll in [listScroll,detailScroll] {
            scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false
            scroll.automaticallyAdjustsContentInsets=false
        }
        listScroll.documentView=list;detailScroll.documentView=info
        info.seek.target=self;info.seek.action=#selector(seek)
        info.playButton.actionBlock={ [weak self] in
            guard let self else{return}
            if audio?.isPlaying==true {pause()} else { do {try play()} catch {report(error)} }
        }
        info.resize={ [weak self] in self?.layout() }
        root.resize={ [weak self] in self?.layout() }
        apply(nil,nil)
        layout()
    }
    private func layout(){
        let b=root.bounds,s=root.side
        guard b.width>0 else{return}
        root.put(titleField,16,16,s-74,25)
        root.put(folder,s-51,12,36,30)
        root.put(search,13,54,s-26,28)
        root.put(segments,12,91,s-24,28)
        root.put(counter,17,126,s-34,18)
        root.put(listScroll,6,150,s-12,b.height-158)
        list.frame.size.width=listScroll.contentSize.width;column.width=list.frame.width
        root.put(heading,s+21,15,b.width-s-240,25)
        root.put(status,s+21,40,b.width-s-240,20)
        root.put(position,b.maxX-215,24,123,23)
        root.put(previous,b.maxX-85,20,31,30)
        root.put(next,b.maxX-48,20,31,30)
        root.put(detailScroll,s+1,68,b.width-s-1,b.height-68)
        info.fit(detailScroll.contentSize)
    }
    private func browse() {
        let dialog=NSOpenPanel()
        if let type=UTType(filenameExtension:"msmc"){dialog.allowedContentTypes=[type]}
        dialog.allowsMultipleSelection=false
        dialog.beginSheetModal(for:panel){ [weak self] response in
            guard response == .OK,let file=dialog.url else{return}
            do {try self?.open(file)} catch {self?.report(error)}
        }
    }
    private func report(_ error:Error) {
        NSAlert(error:error).beginSheetModal(for:panel)
    }

    var state:[String:Any] {
        var result:[String:Any]=["visible":panel.isVisible,"windowNumber":panel.windowNumber,
                                 "count":library?.items.count ?? 0,"playing":audio?.isPlaying==true,
                                 "vectors":current?.shapes.keys.sorted() ?? []]
        if let library {result["digest"]=library.digest}
        if let current {
            result["id"]=current.id;result["split"]=current.split
            result["shapes"]=current.shapes;result["spaces"]=current.descriptions
        }
        if let url {result["path"]=url.path}
        return result
    }
    func open(_ url:URL,id:String?=nil)throws {
        let snapshot=try CorpusCLI.Library(url)
        guard let entry=id.flatMap({wanted in snapshot.items.first{$0.id==wanted}}) ?? (id==nil ? snapshot.items.first:nil) else {
            throw ViewerError("语料 ID 不存在 "+(id ?? ""))
        }
        let record=try snapshot.data(entry.id)
        library=snapshot;self.url=url
        panel.title=url.lastPathComponent+" · 语料查看器"
        titleField.stringValue=snapshot.name;titleField.toolTip=snapshot.name
        resetFilter()
        apply(entry,record)
        show()
    }
    func select(_ id:String)throws {
        guard let library else{throw ViewerError("未打开语料")}
        guard let entry=library.items.first(where:{$0.id==id}) else{throw ViewerError("语料 ID 不存在 "+id)}
        let record=try library.data(id)
        if !filtered.contains(where:{$0.id==id}) {resetFilter()}
        apply(entry,record)
    }
    func show(){
        if panel.isMiniaturized {panel.deminiaturize(nil)}
        panel.presentStudioWindow()
    }
    func close(){pause();panel.close()}
    func windowWillClose(_ notification:Notification){pause()}
    func play()throws {
        guard let audio else {throw ViewerError("当前记录没有可播放的音频")}
        if audio.isPlaying {return}
        if audio.currentTime>=audio.duration {audio.currentTime=0}
        if NSWindow.isVerification {audio.volume=0}
        guard audio.play() else {throw ViewerError("无法播放当前音频")}
        info.refresh(audio)
        timer?.invalidate()
        let pulse=Timer(timeInterval:0.06,repeats:true){ [weak self] timer in
            guard let self else {timer.invalidate();return}
            self.info.refresh(self.audio)
            if self.audio?.isPlaying != true {timer.invalidate()}
        }
        timer=pulse;RunLoop.main.add(pulse,forMode:.common)
    }
    func pause(){timer?.invalidate();timer=nil;audio?.pause();info.refresh(audio)}
    func audioPlayerDidFinishPlaying(_ player:AVAudioPlayer,successfully flag:Bool){
        guard player === audio else{return}
        player.currentTime=0;pause()
    }
    @objc private func seek(){audio?.currentTime=info.seek.doubleValue;info.refresh(audio)}
    private func resetFilter(){
        search.stringValue="";segments.selectedSegment=0;filtered=library?.items ?? []
        reload()
    }
    @objc private func filterChanged(){
        let query=search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let split=[1:"train",2:"validation",3:"test"][segments.selectedSegment]
        filtered=library?.items.filter{item in
            if let split, split != item.split {return false}
            return query.isEmpty || item.id.localizedCaseInsensitiveContains(query)
                || item.text?.localizedCaseInsensitiveContains(query)==true
                || item.shapes.keys.contains{$0.localizedCaseInsensitiveContains(query)}
        } ?? []
        reload()
        if let id=current?.id,filtered.contains(where:{$0.id==id}) {mark(id);return}
        if let first=filtered.first {do{try select(first.id)} catch {report(error)}} else {apply(nil,nil)}
    }
    private func reload(){
        changing=true
        list.reloadData()
        changing=false
        metricLabel(counter,"\(filtered.count) 条记录")
    }
    private func mark(_ id:String?) {
        changing=true
        defer{changing=false}
        let row=filtered.firstIndex{$0.id==id}
        if let row {
            list.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
            list.scrollRowToVisible(row)
            metricLabel(position,"\(row+1) / \(filtered.count)")
        } else {list.deselectAll(nil);position.stringValue=""}
        previous.isEnabled=(row ?? 0)>0;next.isEnabled=(row ?? filtered.count)+1<filtered.count
        let visible=list.rows(in:list.visibleRect)
        for r in visible.location..<NSMaxRange(visible) {
            guard let cell=list.view(atColumn:0,row:r,makeIfNecessary:false) as? CorpusListCell else{continue}
            cell.active=r==row;cell.needsDisplay=true
        }
    }
    private func step(_ delta:Int){
        let row=list.selectedRow+delta
        guard filtered.indices.contains(row) else{return}
        do {try select(filtered[row].id)} catch {report(error)}
    }
    private func apply(_ entry:CorpusItem?,_ record:CorpusRecord?) {
        pause();audio?.delegate=nil;audio?.stop();audio=nil
        current=entry
        if let data=record?.audio {audio=try? AVAudioPlayer(data:data);audio?.delegate=self}
        heading.stringValue=entry?.id ?? "语料查看器";heading.toolTip=entry?.id
        status.stringValue=entry.flatMap{corpusSplit[$0.split]}.map{$0+"集"} ?? ""
        info.update(entry,record,audio:audio,loaded:library != nil)
        layout()
        info.scroll(.zero)
        mark(entry?.id)
    }
    func numberOfRows(in tableView:NSTableView)->Int { filtered.count }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView?{
        guard filtered.indices.contains(row) else{return nil}
        let identifier=NSUserInterfaceItemIdentifier("CorpusListCell")
        let cell=tableView.makeView(withIdentifier:identifier,owner:self) as? CorpusListCell ?? CorpusListCell(frame:.zero)
        cell.identifier=identifier;cell.entry=filtered[row];cell.active=filtered[row].id==current?.id
        cell.toolTip=filtered[row].id;cell.needsDisplay=true
        cell.setAccessibilityElement(true);cell.setAccessibilityLabel(filtered[row].id)
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification){
        let row=list.selectedRow
        guard !changing,filtered.indices.contains(row),filtered[row].id != current?.id else{return}
        do {try select(filtered[row].id)} catch {report(error)}
    }
}
