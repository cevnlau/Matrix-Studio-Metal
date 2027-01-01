import Foundation

// Restrict deterministic correction to one complete elementwise instruction.
// Never infer a constant from a substring of a longer calculation.
struct FormulaIntent {
    private let text:String
    init(_ input:String) {
        var clean=(input.applyingTransform(.fullwidthToHalfwidth,reverse:false) ?? input)
            .lowercased().filter{!$0.isWhitespace}
            .replacingOccurrences(of:"−",with:"-")
            .replacingOccurrences(of:"×",with:"*")
            .replacingOccurrences(of:"÷",with:"/")
        if let end=clean.last,"。｡!.".contains(end){clean.removeLast()}
        text=clean
    }

    func permitsIdentity(_ port:String)->Bool {
        let ref=port.lowercased()
        return text.isEmpty || text==ref || text==ref+"[i,j]" ||
            ["原值","原样","保持原样","保留原值","不变","保持不变","原样输出","复制","复制原值",
             "原样复制","复制"+ref,"原样复制"+ref,"copy","identity"].contains(text)
    }

    private static let digits="0123456789零〇一二两三四五六七八九"
    private static let operators="加上|加|减去|减掉|减|乘以|乘|除以|除|[+*/-]"
    // A noun can stand alone (数加一) or follow a quantifier (每个数加一).
    private static let element=#"(?:(?:每一?个?|各个|所有|全部)的?)?(?:数值|数字|数|值|元素|单元格|格子|格|项|数据|分量)"#
    private static let subject=#"^(?:请|帮我|请帮我)?(?:把|将|给|对|让)?(?:表格|表|来源)?([a-h])?(?:\[i,j\])?(?:中|里|内)?的?(?:\#(element)|逐元素|逐个|逐项|逐格|整表|全表)?(?:都|分别|各自|统一)?("#
    private static let instruction=try! NSRegularExpression(pattern:subject+operators+")(.+)$")

    func scalar(ports:[String])throws->String? {
        let range=NSRange(text.startIndex...,in:text)
        guard let match=Self.instruction.firstMatch(in:text,range:range) else{
            // e.g. “先乘二再减一” cannot be reduced to its last operation.
            if text.range(of:"("+Self.operators+")[正负+-]?[.点"+Self.digits+"十百千万亿]",options:.regularExpression) != nil {
                throw Issue("请一次描述一个标量运算，复合运算可直接填写整表公式")
            }
            return nil
        }
        func part(_ index:Int)->String {
            Range(match.range(at:index),in:text).map{String(text[$0])} ?? ""
        }
        let source=part(1),operation=part(2),amount=part(3)
        guard let first=amount.first,("正负+-.点十百千万亿"+Self.digits).contains(first) else{return nil}
        guard ports.count==1,let port=ports.first else{throw Issue("逐格加减乘除常数需要一个来源，请核对端口")}
        guard source.isEmpty || source==port.lowercased() else{throw Issue("指定的来源未连接，请核对端口")}
        guard let literal=Self.number(amount),let value=Float(literal),value.isFinite,
              value != 0 || literal=="0" || literal=="-0" else{
            throw Issue("请给出一个有效常数，复合运算可直接填写整表公式")
        }
        let symbol:String
        switch operation.first {
        case "加","+":symbol="+"
        case "减","-":symbol="-"
        case "乘","*":symbol="*"
        default:
            guard value != 0 else{throw Issue("除数不能为零")}
            symbol="/"
        }
        return port+"[i,j]"+symbol+(literal.hasPrefix("-") ? "("+literal+")":literal)
    }

    // Canonicalise the integer part by round-tripping Chinese place names.
    // Parse the decimal digits individually to avoid locale-dependent rounding.
    private static func number(_ text:String)->String? {
        guard text.count<=64 else{return nil}
        var raw=text.replacingOccurrences(of:"点",with:".")
            .replacingOccurrences(of:"两",with:"二").replacingOccurrences(of:"〇",with:"零")
        let negative=raw.hasPrefix("-") || raw.hasPrefix("负")
        if let first=raw.first,"正负+-".contains(first){raw.removeFirst()}
        let parts=raw.split(separator:".",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count),!raw.isEmpty else{return nil}
        var integer=String(parts[0])
        if integer.isEmpty{integer="0"}
        if integer.allSatisfy({$0.isASCII && $0.isNumber}) {
            integer=String(integer.drop(while:{$0=="0"}))
            if integer.isEmpty{integer="0"}
        }else{
            guard integer.allSatisfy({"零一二三四五六七八九十百千万亿".contains($0)}) else{return nil}
            let fmt=NumberFormatter()
            fmt.locale=Locale(identifier:"zh_CN")
            fmt.numberStyle = .spellOut
            guard let n=fmt.number(from:integer),let check=fmt.string(from:n),
                  check.replacingOccurrences(of:"〇",with:"零")==integer else{return nil}
            integer=String(n.int64Value)
        }
        var decimal=""
        if parts.count==2{
            guard !parts[1].isEmpty else{return nil}
            for c in parts[1]{
                guard Self.digits.contains(c),let digit=c.wholeNumberValue else{return nil}
                decimal+=String(digit)
            }
            while decimal.last=="0"{decimal.removeLast()}
        }
        return (negative ? "-":"")+integer+(decimal.isEmpty ? "":"."+decimal)
    }
}

// Keep the expression out of a fresh generation. Only a relative edit needs
// its operands, and only the matching editor draft has relevant history.
extension FormulaIntent {
    var editsDraft:Bool {
        ["改成","改为","改用","换成","换为","替换","原公式","原式","上一步","上次","之前的","保留","其余",
         "其他不变","在此基础","上述","原来","刚才","继续","追加","改一下","再乘","再除","再加","再减",
         "replace","instead","previous","existingformula"].contains(where:text.contains)
    }
    func differs(from previous:String?)->Bool {
        guard let previous else{return editsDraft}
        return text != FormulaIntent(previous).text
    }

    // Only constrain a complete, unambiguous pairwise instruction. A product
    // summed across columns also runs, but is not an elementwise product.
    func pointwise(ports:[String])->String? {
        guard ports.count==2 else{return nil}
        let pattern=#"^(?:请|请帮我|帮我)?(?:把|将|让)?(?:表格?|来源)?([a-h])表?(?:与|和|跟|、|,)(?:表格?|来源)?([a-h])表?的?(?:对应位置|对应元素|对应单元格|逐格|逐元素|逐项)(?:逐格|逐元素|分别)?相?([加减乘除])$"#
        guard let re=try? NSRegularExpression(pattern:pattern),
              let match=re.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else{return nil}
        func part(_ i:Int)->String {
            Range(match.range(at:i),in:text).map{String(text[$0]).uppercased()} ?? ""
        }
        let lhs=part(1),rhs=part(2)
        guard Set([lhs,rhs])==Set(ports),let op=["加":"+","减":"-","乘":"*","除":"/"][part(3)] else{return nil}
        return lhs+"[i,j]"+op+rhs+"[i,j]"
    }
}
