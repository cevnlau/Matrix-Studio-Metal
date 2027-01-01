import Foundation

// Index one decoder invocation. Keep the existing mapped activations and the
// short token/route lists, never a gradient array the size of a GGUF matrix.
// All offsets and indices below use GGML order (first axis contiguous).
struct ModelWeightGradient {
    private struct Route {
        let input:Int,output:Int
    }
    private enum Rule {
        case matrix(Int,Int,Int,Int)            // activation byte offset, K, M, columns
        case experts(Int,Int,Int,[Int:[Route]])
        case gather(Int,[Int:[Int]])           // embedding width, token -> positions
        case multiply(Int,[Int],[Int])         // activation byte offset, weight and output axes
        case unavailable
    }
    private struct Use {
        let event:Int,count:Int,rule:Rule
    }
    private var uses=[Int:[Use]]()
    private let storage:Data

    init(run:ModelRun,folder:ModelDirectory,path:ModelPath) {
        storage=run.storage ?? Data()
        guard !run.truncated,!run.events.isEmpty else{return}
        // Only use ancestors of the logits. In particular, a parallel mixed
        // embedding lookup can be disconnected even when it shares the table.
        var needed=Set([run.events.count-1])
        for node in path.nodes.reversed() {
            guard let i=node.event,needed.contains(i) else{continue}
            let event=run.events[i]
            if let k=event.cacheSource,k>=0,k<i{needed.insert(k)}
            if event.op=="VIEW",(node.ports.first ?? nil)==nil,
               let k=event.viewSource,k>=0,k<i{needed.insert(k)}
            for (port,id) in node.ports.enumerated() {
                guard let id,path.nodes.indices.contains(id) else{continue}
                let parent=path.nodes[id]
                if let k=parent.event,k>=0,k<i{needed.insert(k)}
                guard let key=parent.weight,folder.weights.indices.contains(key) else{continue}
                let weight=folder.weights[key]
                let rule=Self.rule(run,path,node,i,port,weight) ?? .unavailable
                uses[key,default:[]].append(Use(event:i,count:weight.parameters,rule:rule))
            }
        }
    }

    private static func axes(_ t:ModelTensor)->[Int]? {
        guard (1...4).contains(t.dims.count),t.dims.allSatisfy({$0>0}),t.parameters>0 else{return nil}
        return t.dims+Array(repeating:1,count:4-t.dims.count)
    }

    private static func rule(_ run:ModelRun,_ path:ModelPath,_ node:PathStage,
                             _ i:Int,_ port:Int,_ weight:ModelTensor)->Rule? {
        let e=run.events[i]
        guard e.inputs.count==node.ports.count,e.inputs.indices.contains(port),
              let w=axes(weight),axes(e.inputs[port])==w,let y=axes(e.out) else{return nil}
        func producer(_ p:Int)->ModelEvent? {
            guard let id=node.ports[p],path.nodes.indices.contains(id),
                  let k=path.nodes[id].event,k>=0,k<i else{return nil}
            let x=run.events[k]
            guard let dims=axes(x.out),dims==axes(e.inputs[p]) else{return nil}
            return x
        }
        func indices(_ p:Int,_ count:Int,_ limit:Int)->[Int]? {
            guard count<=65536,e.inputs[p].parameters==count,e.inputs[p].kind=="I32" else{return nil}
            if let id=node.ports[p],id==path.prompt {
                guard run.tokens.count==count,run.tokens.allSatisfy({(0..<limit).contains($0.id)}) else{return nil}
                return run.tokens.map(\.id)
            }
            guard let ids=producer(p),ids.out.kind=="I32" else{return nil}
            var result=[Int]()
            for j in 0..<count {
                guard let f=run.read(ids,j),let id=Int(exactly:f),(0..<limit).contains(id) else{return nil}
                result.append(id)
            }
            return result
        }
        let k=w[0],m=w[1]
        if e.op=="GET_ROWS" {
            guard port==0,e.inputs.count==2,w[2]==1,w[3]==1,y[0]==k,y[2]==1,y[3]==1,
                  let ids=indices(1,y[1],m) else{return nil}
            return .gather(k,Dictionary(grouping:ids.indices,by:{ids[$0]}))
        }
        guard e.inputs.count>=2,port<2,let activation=producer(1-port),
              let x=axes(activation.out),let offset=activation.offset,let data=run.storage,
              offset>=0,offset<=data.count,activation.out.parameters<=(data.count-offset)/4 else{return nil}
        if e.op=="MUL" {
            guard e.inputs.count==2,x==y,(0..<4).allSatisfy({y[$0]%w[$0]==0}) else{return nil}
            return .multiply(offset,w,y)
        }
        guard port==0,x[0]==k,y[0]==m,w[3]==1 else{return nil}
        if e.op=="MUL_MAT" {
            guard e.inputs.count==2,w[2]==1,x.dropFirst()==y.dropFirst() else{return nil}
            return .matrix(offset,k,m,e.out.parameters/m)
        }
        // A routed input can be shared across all selected experts, or
        // already split into the selected lanes (the down projection).
        let top=y[1],lanes=x[1]
        guard e.op=="MUL_MAT_ID",e.inputs.count==3,x[3]==1,y[3]==1,x[2]==y[2],
              lanes==1 || lanes==top,axes(e.inputs[2])==[top,y[2],1,1],
              let ids=indices(2,e.out.parameters/m,w[2]) else{return nil}
        var routes=[Int:[Route]]()
        for (j,expert) in ids.enumerated() {
            let column=j/top*lanes+j%lanes
            routes[expert,default:[]].append(Route(input:column*k,output:j*m))
        }
        return .experts(offset,k,m,routes)
    }

    func value(_ key:Int,_ index:Int,gradient:(Int,Int)->Float?)->Float? {
        guard let terms=uses[key],let first=terms.first,index>=0,index<first.count else{return nil}
        return storage.withUnsafeBytes { (bytes:UnsafeRawBufferPointer)->Float? in
            var sum=0.0
            for term in terms {
                let event=term.event
                @inline(__always) func product(_ base:Int,_ input:Int,_ output:Int)->Bool {
                    guard let g=gradient(event,output) else{return false}
                    let x=bytes.loadUnaligned(fromByteOffset:base+4*input,as:Float.self)
                    sum+=Double(x)*Double(g)
                    return true
                }
                switch term.rule {
                case let .matrix(base,k,m,n):
                    let row=index%k,col=index/k
                    for j in 0..<n {
                        guard product(base,j*k+row,j*m+col) else{return nil}
                    }
                case let .experts(base,k,m,routes):
                    let row=index%k,col=index/k%m
                    if let selected=routes[index/k/m] {
                        for r in selected {
                            guard product(base,r.input+row,r.output+col) else{return nil}
                        }
                    }else if gradient(event,0)?.isFinite != true{return nil}
                case let .gather(k,positions):
                    if let found=positions[index/k] {
                        for j in found {
                            guard let g=gradient(event,j*k+index%k) else{return nil}
                            sum+=Double(g)
                        }
                    }else if gradient(event,0)?.isFinite != true{return nil}
                case let .multiply(base,w,y):
                    // GGML repeats the weight independently on each axis.
                    let a=index%w[0],b=index/w[0]%w[1],c=index/w[0]/w[1]%w[2],d=index/w[0]/w[1]/w[2]
                    for t in stride(from:d,to:y[3],by:w[3]) {
                        for z in stride(from:c,to:y[2],by:w[2]) {
                            for j in stride(from:b,to:y[1],by:w[1]) {
                                let start=((t*y[2]+z)*y[1]+j)*y[0]
                                for r in stride(from:a,to:y[0],by:w[0]) {
                                    guard product(base,start+r,start+r) else{return nil}
                                }
                            }
                        }
                    }
                case .unavailable:return nil
                }
            }
            let result=Float(sum)
            return result.isFinite ? result:nil
        }
    }
}
