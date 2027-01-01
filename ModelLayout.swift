import AppKit
import CryptoKit

// Display state only. Never encode Tile, Sheet, trace contents or user input.
final class ModelLayout {
    private struct Position:Codable {
        var x:Double,y:Double,w:Double,h:Double
        var folded:Bool,flipped:Bool,tint:String?,group:Int?
        init(_ t:Tile,_ g:Int?) {
            x=t.x;y=t.y;w=t.viewW ?? 668;h=t.viewH ?? 209
            folded=t.folded;flipped=t.axesFlipped==true;tint=t.tintID;group=g
        }
        func apply(to t:inout Tile) {
            t.x=x;t.y=y;t.viewW=w;t.viewH=h
            t.folded=folded;t.axesFlipped=flipped ? true:nil;t.tintID=tint
        }
        var valid:Bool {
            abs(x)<1e7 && abs(y)<1e7 && (313...6000).contains(w) && (126...6000).contains(h) && CanvasColors.isValid(tint)
        }
    }
    private struct Record:Codable {
        var version=1
        var items=[String:Position]()
        // Group members live only on Position, by stable tensor/operation key.
        var groups=[Int:TileGroup]()
    }
    private static let scratch=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var record=Record(),keys=[String]()
    private(set) var file:URL?
    var navigationBounds=Rect.null
    var arrangement:ModelArrangement?
    var nextGroupID:Int {max(513,(record.groups.keys.max() ?? 0)+1)}

    private func location(_ url:URL,directory:URL?)->URL {
        let path=url.standardizedFileURL.resolvingSymlinksInPath().path
        let id=SHA256.hash(data:Data(path.utf8)).map{String(format:"%02x",$0)}.joined()
        let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        let root=directory ?? (CommandLine.arguments.contains("--verify") ? Self.scratch:support.appendingPathComponent("MSM Personal/Workspace/模型布局"))
        return root.appendingPathComponent(id+".json")
    }
    func copy(to url:URL)throws {
        let target=location(url,directory:file?.deletingLastPathComponent())
        try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(record).write(to:target,options:.atomic)
    }
    func open(_ url:URL,directory:URL?=nil) {
        let target=location(url,directory:directory)
        navigationBounds = .null;arrangement=nil
        file=target;keys=[];record=Record()
        guard let data=try? Data(contentsOf:target),let r=try? JSONDecoder().decode(Record.self,from:data),r.version==1,
              r.items.values.allSatisfy({$0.valid}),
              r.groups.allSatisfy({id,g in id==g.id && (1..<1_000_000).contains(id) && g.members.isEmpty &&
                  (1...48).contains(g.name.count) && CanvasColors.isValid(g.tintID) && g.margins?.valid != false}) else{return}
        record=r
    }

    func save(_ graph:ModelGraph) {
        guard let s=graph.session,keys.count==s.sheet.tiles.count,!keys.isEmpty else{return}
        if let action=arrangement,action.revision != s.liveRevision {arrangement=nil}
        var membership=[Int:Int]()
        for var group in s.sheet.groups ?? [] {
            for id in group.members {membership[id]=group.id}
            group.members=[]
            record.groups[group.id]=group
        }
        for (key,t) in zip(keys,s.sheet.tiles) {
            record.items[key]=Position(t,membership[t.id])
        }
        guard let file else{return}
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONEncoder().encode(record).write(to:file,options:.atomic)
        } catch {
            s.root.notice.show("模型布局未保存 · "+error.localizedDescription,model:graph)
        }
    }

    private func identities(_ graph:ModelGraph)->[String] {
        var result=[String](),seen=[String:Int]()
        for (i,node) in graph.path.nodes.enumerated() {
            let key:String
            if let w=node.weight,let tensor=graph.folder?.weights[w] {
                key="w:"+tensor.name
            }else if let e=node.event,let op=graph.run?.events[e] {
                let name=op.out.name.hasPrefix("node_") ? "":op.out.name
                key="e:\(node.block):\(op.op):\(name)"
            }else{key=i==graph.path.prompt ? "prompt":"probability"}
            let ordinal=seen[key,default:0]
            seen[key]=ordinal+1
            result.append("\(ordinal):"+key)
        }
        return result
    }

    func restore(in graph:ModelGraph,same:Bool,previous:Sheet) {
        guard let s=graph.session else{return}
        if same,previous.tiles.count==s.sheet.tiles.count {
            // Do not touch disk or reset a live drag as each token arrives.
            var sheet=s.sheet
            for i in previous.tiles.indices {
                Position(previous.tiles[i],nil).apply(to:&sheet.tiles[i])
            }
            sheet.groups=previous.groups
            s.sheet=sheet
            return
        }
        keys=identities(graph)
        var groups=record.groups,tiles=s.sheet.tiles
        for var g in s.sheet.groups ?? [] where groups[g.id]==nil {
            g.members=[];groups[g.id]=g
        }
        var fresh=[Int](),movements=[Int:[Pt]]()
        for i in tiles.indices {
            let block=graph.path.nodes[i].block+1
            if let position=record.items[keys[i]] {
                if let g=position.group,g==block,graph.path.nodes[i].weight != nil {
                    movements[g,default:[]].append(Pt(x:position.x-tiles[i].x,y:position.y-tiles[i].y))
                }
                position.apply(to:&tiles[i])
                if let g=position.group{groups[g]?.members.append(i+1)}
            }else{
                groups[block]?.members.append(i+1)
                if graph.path.nodes[i].weight==nil {fresh.append(i)}
            }
        }
        // New operations follow a moved layer. Check against resized weights,
        // prior manual placements and adjacent layers before assigning a slot.
        if !fresh.isEmpty {
            let shifts=movements.mapValues{values -> Pt in
                let median=values.count/2
                return Pt(x:values.map(\.x).sorted()[median],y:values.map(\.y).sorted()[median])
            }
            let pending=Set(fresh)
            var occupied=[PtKey:[Rect]]()
            func bounds(_ t:Tile)->Rect {
                Rect(x:t.x,y:t.y,width:t.viewW ?? 668,height:max(t.viewH ?? 209,Double(t.wires.count*25+24)))
            }
            func occupy(_ t:Tile) {
                let rect=bounds(t).insetBy(dx:-10,dy:-10)
                for p in PtKey.bins(rect){occupied[p,default:[]].append(rect)}
            }
            for i in tiles.indices where !pending.contains(i){occupy(tiles[i])}
            for i in fresh {
                let shift=shifts[graph.path.nodes[i].block+1] ?? .zero
                tiles[i].x+=shift.x;tiles[i].y+=shift.y
                var rect=bounds(tiles[i])
                while let bottom=PtKey.bins(rect).flatMap({occupied[$0] ?? []}).filter({$0.intersects(rect)}).map(\.maxY).max(){
                    rect.origin.y=bottom+16
                }
                tiles[i].y=rect.origin.y
                occupy(tiles[i])
            }
        }
        let active=groups.values.filter{!$0.members.isEmpty}.sorted{$0.id<$1.id}
        s.sheet.tiles=tiles;s.sheet.groups=active.isEmpty ? nil:active
    }
    private struct PtKey:Hashable {
        let x:Int,y:Int
        static func bins(_ r:Rect)->[PtKey] {
            var bins=[PtKey]()
            for x in Int(floor(r.minX/760))...Int(floor(r.maxX/760)){
                for y in Int(floor(r.minY/235))...Int(floor(r.maxY/235)){bins.append(PtKey(x:x,y:y))}
            }
            return bins
        }
    }
}
