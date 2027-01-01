import Foundation

struct PathStage {
    let name:String,block:Int,row:Int,lane:Int,weight:Int?,event:Int?
    // Keep absent inputs in their own slots. Losing a slot changes the formula.
    let ports:[Int?]
    var sources:[Int]{ports.compactMap{$0}}
}

// The directory gives us parameters, not a network. The graph is built once
// per execution from the backend's producers, with no architecture template.
struct ModelPath {
    static let lanes=4
    var nodes=[PathStage]()
    var prompt:Int?,probabilities:Int?
    private static let labels=[
        "token_embd":"词嵌入","attn_q":"查询 Q","attn_k":"键 K","attn_v":"值 V",
        "attn_output":"注意力投影","attn_norm":"注意力归一化","ffn_norm":"前馈归一化",
        "ffn_up":"升维投影","ffn_down":"降维投影","ffn_gate":"门控投影",
        "output_norm":"输出归一化","output":"输出投影","rope_freqs":"旋转频率"
    ]
    static func build(_ folder:ModelDirectory,_ run:ModelRun?)->ModelPath {
        var path=ModelPath(),weights=[String:Int](),row=[Int:Int]()
        let last=max(0,min(511,folder.blocks-1))
        func group(_ b:Int)->Int{b == -2 ? last:min(511,max(0,b))}
        func weightLabel(_ weight:ModelTensor)->String{
            let parts=weight.name.split(separator:".")
            let key=parts.dropLast().last.map(String.init) ?? ""
            return parts.last=="weight" ? labels[key] ?? weight.name:weight.name
        }
        for (i,w) in folder.weights.enumerated() {
            let b=group(w.layer),p=row[b,default:0]
            row[b]=p+1;weights[w.name]=i
            path.nodes.append(PathStage(name:weightLabel(w),block:b,row:p/lanes,lane:p%lanes,weight:i,event:nil,ports:[]))
        }
        guard let run else{return path}
        // Inference fills the free rows below the original weights. Never
        // relocate a weight to its first consumer when the execution changes.
        let input=path.nodes.count
        func place(_ title:String,_ block:Int,_ event:Int?,_ ports:[Int?]) {
            let slot=row[block,default:0],line=slot/lanes
            let lane=line%2==0 ? slot%lanes:lanes-1-slot%lanes
            path.nodes.append(PathStage(name:title,block:block,row:line,lane:lane,weight:nil,event:event,ports:ports))
            row[block]=slot+1
        }
        row=row.mapValues{(($0+lanes-1)/lanes)*lanes}
        path.prompt=input
        place("输入词号",0,nil,[])
        let layers=run.layers,base=path.nodes.count
        var names=[String:Int](),collisions=Set<String>()
        for (i,e) in run.events.enumerated(){
            let b=group(layers[i])
            let ports:[Int?]=e.inputs.enumerated().map{j,x in
                if let a=e.sources,a.indices.contains(j),a[j]>=0,a[j]<i{return base+a[j]}
                // During attention, a cache view reads the most recent SET_ROWS.
                if j==0,e.op=="VIEW",let writer=e.cacheSource ?? e.viewSource,
                   writer>=0,writer<i{return base+writer}
                if let w=weights[x.name]{return w}
                if x.name=="inp_tokens",x.parameters==run.tokens.count{return input}
                // A backend transfer may wrap a tensor in device#name#copy.
                // Resolve only an unambiguous earlier producer of the same shape.
                let parts=x.name.split(separator:"#")
                if parts.count==3 {
                    let key=String(parts[1])
                    if let w=weights[key],folder.weights[w].dims==x.dims{return w}
                    if !collisions.contains(key),let n=names[key],run.events[n].out.dims==x.dims{return base+n}
                }
                return nil
            }
            if !e.out.name.isEmpty,names.updateValue(i,forKey:e.out.name) != nil{collisions.insert(e.out.name)}
            var title=e.out.name
            if title.isEmpty || title.hasPrefix("node_"){title=e.op}
            if e.op=="MUL_MAT" || e.op=="GET_ROWS",
               let w=ports.compactMap({$0}).first(where:{$0<input}) {title=path.nodes[w].name+" · 输出"}
            place(title,b,i,ports)
        }
        // Only connect the final scores if their shape and top logit agree.
        if let top=run.top.first,let e=run.events.last,e.out.parameters==run.vocabulary,
           let value=run.read(e,top.id),top.id>=0,value.isFinite,
           run.top.allSatisfy({(run.read(e,$0.id) ?? .infinity)<=value}) {
            path.probabilities=path.nodes.count
            place("下一词概率 · 前 \(run.top.count) 项",last,nil,[base+run.events.count-1])
        }
        return path
    }
}

extension ModelRun {
    func read(_ e:ModelEvent,_ index:Int)->Float? {
        guard index>=0,index<e.out.parameters,let storage,let offset=e.offset,offset>=0,
              offset<=storage.count,index<(storage.count-offset)/4 else{return nil}
        return storage.withUnsafeBytes{$0.loadUnaligned(fromByteOffset:offset+index*4,as:Float.self)}
    }
}
struct WeightPage:Hashable {
    let tensor:Int,row:Int,column:Int
    init(_ id:Int,_ r:Int,_ c:Int){tensor=id;row=r/32*32;column=c/8*8}
    var spec:[Int]{[tensor,row,column]}
    var key:String{"\(tensor):\(row):\(column)"}
}
