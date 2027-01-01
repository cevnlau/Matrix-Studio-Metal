import AppKit

extension Studio {
    func verifyTraffic()throws {
        func profile(_ doc:Sheet)throws->WireTraffic {WireTraffic(sheet:doc,plan:try doc.plan())}
        for scale in [1,4,100] {
            let v=[0,10,20,30,50].map{FlowVolume(cells:$0*scale,ports:1)}
            let span=FlowScale(v)
            guard v.map({span.position($0.cells)})==[0,0,0.25,0.5,1],
                  v.map({span.relativeLabel($0.cells)})==["","最少","区间 25.0%","区间 50.0%","最多"],
                  FlowScale([v[2],v[2]]).position(v[2].cells)==0.5,
                  FlowScale([v[2]]).relativeLabel(v[2].cells)=="等量",
                  FlowScale([v[0]]).width(v[0])==0 else{throw Issue("最小最大流量比例")}
            for overview in [true,false] {
                let w=v.map{span.width($0,overview:overview)}
                guard w[0]==0,abs(w[3]-(w[1]+w[4])*0.5)<0.00001 else{throw Issue("相对线宽不等距")}
            }
        }
        print("Linear flow PASS: zero, ties, 0/25/50/100%, table and group widths, 1x/4x/100x")
        let example=Sheet.demo(0),input=Cell(3,1),weight=Cell(3,0)
        let basic=try profile(example)
        guard basic.ports.count==5,let x=basic.ports[input],let w=basic.ports[weight],
              x.bytes==24,w.bytes==60,basic.scale.width(x)<basic.scale.width(w),
              basic.scale.width(w,overview:true)>basic.scale.width(x,overview:true)
        else{throw Issue("投影流量")}
        var variant=example
        variant.edit(3){$0.wires[1]=nil}
        let incomplete=try profile(variant)
        guard incomplete.ports[input]==nil,incomplete.ports[weight]?.kind=="pending",
              incomplete.ports[Cell(4,0)]?.bytes==0 else{throw Issue("断线流量")}
        var f=Tile(7,.formula,"重复引用",1600,0,[1]);f.expression="A[1,1]+A[1,1]+A[2,1]"
        variant=example;variant.tiles.append(f)
        guard try profile(variant).ports[Cell(7,0)]?.cells==2 else{throw Issue("自定义公式去重")}
        let words=Sheet.language("甲乙甲丙",width:4),mapped=try profile(words)
        guard mapped.ports[weight]?.cells==8,mapped.ports[input]?.cells==3,
              mapped.ports[Cell(7,0)]?.cells==6,mapped.ports[Cell(14,0)]?.cells==3,
              mapped.ports[Cell(14,1)]?.cells==3 else{throw Issue("查词、因果掩码、逐词损失流量")}
        var rows=words
        rows.edit(3){$0.op = .lookupRows}
        rows.edit(2){let r=$0.rows;$0.rows=$0.cols;$0.cols=r}
        try rows.exposeSources(lookup:3)
        let lookup=try profile(rows)
        guard lookup.ports[weight]?.cells==8,lookup.ports.values.filter({$0.kind=="preparation"}).count==3
        else{throw Issue("按行查词与输入准备流量")}
        try apply(words,keep:false,compare:false)
        let original=sheet,rev=liveRevision,v=frame.values,g=frame.grads
        setTraffic(true)
        guard showsTraffic,liveRevision==rev,sheet==original,frame.values==v,frame.grads==g,forwardTraffic.ports==mapped.ports
        else{throw Issue("切换流量改变训练数据")}
        try apply(.language("甲甲甲丙",width:4))
        guard forwardTraffic.ports[weight]?.cells==4 else{throw Issue("流量缓存未刷新")}
        undo()
        guard forwardTraffic.ports[weight]?.cells==8 else{throw Issue("撤销后流量未恢复")}
        setTraffic(false)
        print("Flow PASS: matrix, partial, formula, dedup, lookup rows/columns, causal, NLL, metadata, cache, undo and numerical isolation")
    }

    func verifyMixedMove()throws {
        let c=canvas
        var doc=Sheet.demo(0)
        doc.groups=[TileGroup(id:1,name:"输入与权重",members:[1,2]),TileGroup(id:2,name:"投影与激活",members:[3,4])]
        func paint(){c.needsDisplay=true;window.displayIfNeeded();c.displayIfNeeded()}
        func drag(_ a:Pt,_ b:Pt){
            gesture(.leftMouseDown,a);gesture(.leftMouseDragged,b);gesture(.leftMouseUp,b);paint()
        }
        func testDrag(_ t:Pt,_ ids:Set<Int>)throws{
            let before=sheet,v=frame.values,g=frame.grads
            let d=Pt(x:32,y:54)
            drag(t,Pt(x:t.x+d.x,y:t.y+d.y))
            guard selectedTiles==ids,sheet.groups==before.groups,frame.values==v,frame.grads==g else{throw Issue("多选移动改变选区或内容 \(selectedTiles)")}
            for old in before.tiles{
                let m=sheet.at(old.id)!,on=ids.contains(old.id)
                guard abs(m.x-old.x-(on ? d.x:0))<0.001,abs(m.y-old.y-(on ? d.y:0))<0.001 else{throw Issue("混合移动位移错误 \(m.id)")}
            }
            undo();paint()
            guard sheet==before else{throw Issue("混合移动撤销")}
        }
        try apply(doc,keep:false,compare:false);c.fit();paint()
        let ids:Set<Int>=[1,2,3,4,5]
        for point in [Pt(x:660,y:c.groupHeader(doc.groups![1]).midY),Pt(x:74,y:19),Pt(x:1170,y:19)]{
            drag(Pt(x:-36,y:-74),Pt(x:1130,y:84))
            guard selectedTiles==ids,selectedGroups==[1,2] else{throw Issue("标题和散表框选 \(selectedTiles)")}
            try testDrag(point,ids)
        }
        let baseline=sheet,first=Pt(x:75,y:20)
        drag(Pt(x:-36,y:-74),Pt(x:1130,y:84))
        drag(first,Pt(x:96,y:34))
        let moved=sheet
        drag(Pt(x:1190,y:34),Pt(x:1196,y:49))
        guard selectedTiles==ids,abs(sheet.at(1)!.x-27)<0.001,abs(sheet.at(4)!.y-292)<0.001,
              sheet.at(6)==baseline.at(6) else{throw Issue("连续移动")}
        undo();guard sheet==moved else{throw Issue("第二次移动撤销")}
        undo();paint()
        guard sheet==baseline else{throw Issue("两次移动撤销")}
        drag(Pt(x:-36,y:-74),Pt(x:1130,y:84))
        gesture(.leftMouseDown,first);gesture(.leftMouseDragged,Pt(x:136,y:60))
        let esc=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
        c.keyDown(with:esc);gesture(.leftMouseUp,Pt(x:136,y:60));paint()
        guard sheet==baseline else{throw Issue("取消混合移动")}
        drag(Pt(x:-36,y:-74),Pt(x:1130,y:84))
        gesture(.leftMouseDown,first);gesture(.leftMouseUp,first)
        guard selectedTiles==[1],sheet==baseline else{throw Issue("单击收窄选区")}
        for i in 0..<6{
            let id=i+7
            doc.tiles.append(Tile(id,.input,"散列\(i)",Double(i%3)*900,Double(i/3)*500+1040))
            doc.groups!.append(TileGroup(id:i+3,name:"组\(i)",members:[id]))
        }
        try apply(doc,keep:false,compare:false);setTraffic(true);c.fit()
        let combined=doc.groups!.prefix(2).map{WorkspaceZoom.groupLimit(c.groupBox($0))}.min()!
        c.zoom(to:combined);paint()
        let cards=c.overviewGraph.cards
        guard c.inOverview,let a=cards.first(where:{$0.id==1}),let b=cards.first(where:{$0.id==2}),
              let target=cards.first(where:{$0.id == -5}),
              let sum=c.overviewGraph.volumes[.init(source:1,target:2)],sum.ports==2,sum.bytes==84
        else{throw Issue("总览组间端口累加")}
        func point(_ x:CGFloat,_ y:CGFloat)->Pt{c.world(Pt(x:x+c.pan.x,y:y+c.pan.y))}
        drag(point(a.box.minX-15,target.box.minY-15),point(target.box.midX,b.box.midY))
        guard selectedTiles==ids,selectedGroups==[1,2] else{throw Issue("缩略卡框选 \(selectedTiles)")}
        try testDrag(point(b.box.minX+17,b.box.midY),ids)
        setTraffic(false)
        print("Marquee PASS: group title, selected member, loose table, overview, mixed selection, once per member, repeat, escape, click, undo and aggregate ports")
    }
}
