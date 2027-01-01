import Foundation

// Display mapping only. No ground truth or calculation of the answer is used.
struct ArithmeticReadout: Codable, Equatable {
    enum Mode:String,Codable {case values, classes}
    var operators:[Int]=[0,1,2,3]
    var answer=1,quotient=1,remainder=2
    var invalid:Int?=nil
    var mode:Mode = .values

    func check(input:Int,shape:Shape)throws {
        guard input==3 else{throw Issue("算式输入需要左数、右数和运算编号三项")}
        guard operators.count==4,Set(operators).count==4,
              operators.allSatisfy({Float(exactly:$0) != nil}) else{throw Issue("请为加减乘除填写四个不同的整数编号")}
        let size=mode == .values ? shape.count:shape.c
        guard mode != .classes || shape.r>=2 else{throw Issue("分类读数每列至少需要两行")}
        guard [answer,quotient,remainder].allSatisfy({(1...size).contains($0)}),
              quotient != remainder else{throw Issue("答案、商、余数需在输出范围内，商与余数要分开")}
        if let invalid {
            guard (1...size).contains(invalid),![answer,quotient,remainder].contains(invalid)
            else{throw Issue("请为无效标记单独选择输出项")}
        }
    }
    func read(_ input:[Float],_ values:[Float],shape:Shape)throws->EquationResult {
        try check(input:input.count,shape:shape)
        guard values.count==shape.count else{throw Issue("算式输出尺寸不符")}
        func read(_ index:Int)->Double {
            let k=index-1
            if mode == .values {return Double(values[k])}
            var best=0
            for r in 1..<shape.r where values[r*shape.c+k]>values[best*shape.c+k] {best=r}
            return Double(best)
        }
        func label(_ f:Float)->String {Int(exactly:f).map(String.init) ?? String(f)}
        guard let code=Int(exactly:input[2]),let op=operators.firstIndex(of:code) else{
            return EquationResult(text:"无效 · 未知运算编号 "+label(input[2]),invalid:true)
        }
        let prefix=label(input[0])+" "+["+","−","×","÷"][op]+" "+label(input[1])
        if op==3 && input[1]==0 {return EquationResult(text:prefix+" · 除数为零",invalid:true)}
        if let invalid,read(invalid)>=0.5 {return EquationResult(text:prefix+" · 模型判为无效",invalid:true)}
        if op==3 {
            let q=read(quotient),r=read(remainder)
            return EquationResult(text:prefix+"   商 "+label(Float(q))+"   余 "+label(Float(r)),invalid:false,quotient:q,remainder:r)
        }
        let a=read(answer)
        return EquationResult(text:prefix+" = "+label(Float(a)),invalid:false,answer:a)
    }
}

struct EquationResult:Codable,Equatable {
    let text:String,invalid:Bool
    var answer:Double?=nil,quotient:Double?=nil,remainder:Double?=nil
}
