import Foundation

enum TensorAxis:String,Codable,CaseIterable {
    case rows,columns
    var title:String {self == .rows ? "行":"列"}
}

struct TensorConfig:Codable,Equatable {
    var axis:TensorAxis = .rows
    var channels=1,width=2,stride=1,dilation=1,left=0,right=0
    var causal=false
    var start=1,length=1,batches=1
    var padding:Int {causal ? (width-1)*dilation:left}
}

extension Op {
    var tensor:Bool {
        switch self {
        case .topK,.window,.concat,.reshape,.broadcast,.sumAxis,.meanAxis,.maxAxis,.slice,.batchMat:return true
        default:return false
        }
    }
    var tensorOptions:Bool {tensor && self != .reshape && self != .broadcast}
    var axisReduction:Bool {self == .sumAxis || self == .meanAxis || self == .maxAxis}
}

extension Tile {
    var tensorRule:String {
        let v=transform ?? TensorConfig()
        let axis="沿"+v.axis.title
        switch op {
        case .window:
            let pad=v.causal ? "因果":"补零 \(v.left)/\(v.right)"
            return "\(axis) · \(v.channels) 通道 · 宽 \(v.width) · 步 \(v.stride) · 膨胀 \(v.dilation) · \(pad)"
        case .concat:return axis+"拼接 A、B"
        case .reshape:return "按行重塑为 \(rows) × \(cols)"
        case .broadcast:return "广播到 \(rows) × \(cols)"
        case .sumAxis:return axis+"求和"
        case .meanAxis:return axis+"求平均"
        case .maxAxis:return axis+"取最大值 · 并列取首个"
        case .batchMat:return "\(v.batches) 批 · 各批 A × B"
        case .topK:return "\(axis)取前 \(v.length) 项 · 并列取首个"
        case .slice:return "\(axis) · 从第 \(v.start) 项取 \(v.length) 项"
        case .selectMask:return "1 取真值，0 取假值"
        case .sigmoid:return "1 ÷ (1 + exp(−x))"
        default:return op.rule
        }
    }
}

// Shape and index semantics are shared by planning, CPU inspection and the editor.
// The Metal kernels mirror these coordinates directly; no im2col index buffers
// or per-cell formula programs are constructed, even for very large windows.
enum TensorIndex {
    static func validate(_ t:Tile)throws {
        guard let v=t.transform else{return}
        guard t.op.tensorOptions else{throw Issue(t.name+" 不使用轴或窗口参数")}
        guard [v.channels,v.width,v.stride,v.dilation,v.start,v.length,v.batches].allSatisfy({(1...4096).contains($0)}),
              (0...4096).contains(v.left),(0...4096).contains(v.right) else{
            throw Issue(t.name+" 参数需在 1 至 4096 之间，补零可为 0")
        }
        if v.causal && (v.left != 0 || v.right != 0) {throw Issue(t.name+" 因果模式会自动左补零，请清除手动补零")}
        var allowed=TensorConfig()
        switch t.op {
        case .window:
            allowed.axis=v.axis;allowed.channels=v.channels;allowed.width=v.width;allowed.stride=v.stride
            allowed.dilation=v.dilation;allowed.left=v.left;allowed.right=v.right;allowed.causal=v.causal
        case .topK:allowed.axis=v.axis;allowed.length=v.length
        case .slice:allowed.axis=v.axis;allowed.start=v.start;allowed.length=v.length
        case .batchMat:allowed.batches=v.batches
        default:allowed.axis=v.axis
        }
        guard v==allowed else{throw Issue(t.name+" 当前操作不支持这些参数")}
    }

    static func shape(_ t:Tile,inputs:[Shape])throws->Shape {
        try validate(t)
        guard let a=inputs.first,inputs.count==t.op.ports.count,
              inputs.allSatisfy({(1...4096).contains($0.r) && (1...4096).contains($0.c)})
        else{throw Issue(t.name+" 请连接尺寸有效的输入表")}
        let v=t.transform ?? TensorConfig(),rows=v.axis == .rows
        let axis=rows ? a.r:a.c, batch=rows ? a.c:a.r
        let out:Shape
        switch t.op {
        case .window:
            guard axis%v.channels==0 else{throw Issue(t.name+" 轴长 \(axis) 不能平分为 \(v.channels) 个通道")}
            let remaining=axis/v.channels+v.padding+v.right-1-(v.width-1)*v.dilation
            guard remaining>=0 else{throw Issue(t.name+" 窗口超过每个通道的长度，请减小宽度或增加补零")}
            out=Shape(v.channels*v.width,(remaining/v.stride+1)*batch)
        case .concat:
            let b=inputs[1]
            guard rows ? a.c==b.c:a.r==b.r else{throw Issue(t.name+(rows ? " 按行拼接需要列数一致":" 按列拼接需要行数一致"))}
            out=rows ? Shape(a.r+b.r,a.c):Shape(a.r,a.c+b.c)
        case .topK:
            guard v.length<=axis else{throw Issue(t.name+" K 不得超过轴长")}
            guard a.count*axis<=128_000_000 else{throw Issue(t.name+" 前 K 项比较过多，请缩小表格或分批处理")}
            out=a
        case .slice:
            guard v.start-1+v.length<=axis else{throw Issue(t.name+" 切片超出轴长 \(axis)")}
            out=rows ? Shape(v.length,a.c):Shape(a.r,v.length)
        case .sumAxis,.meanAxis,.maxAxis:out=rows ? Shape(1,a.c):Shape(a.r,1)
        case .batchMat:
            let b=inputs[1]
            guard a.r%v.batches==0,b.r==a.c*v.batches else{throw Issue(t.name+" 两表按行分成相同批数后，A 的列数须等于每批 B 的行数")}
            out=Shape(a.r,b.c)
        case .reshape,.broadcast:
            guard (1...4096).contains(t.rows),(1...4096).contains(t.cols) else{throw Issue(t.name+" 目标行列数需在 1 至 4096 之间")}
            out=Shape(t.rows,t.cols)
            if t.op == .reshape {
                guard a.count==out.count else{throw Issue(t.name+" 重塑前后格数必须相同，当前为 \(a.count) 和 \(out.count)")}
            }else if !((a.r==1 || a.r==out.r) && (a.c==1 || a.c==out.c)) {
                throw Issue(t.name+" 广播只能扩展长度为 1 的轴")
            }
        default:throw Issue("未知的表格变换")
        }
        guard out.r<=4096,out.c<=4096,out.count<=2_000_000 else{
            throw Issue(t.name+" 输出 \(out.info) 超过单轴 4096 或单表 200 万格的限制")
        }
        return out
    }
}

