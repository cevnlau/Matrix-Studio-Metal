import Foundation
import CryptoKit

struct TokenSource {
    let words:[String],ids:[Int],targets:[Int],title:String,text:String,isOriginal:Bool,isDual:Bool
    private let characterModel:Bool
    init(_ sheet:Sheet) {
        let w=sheet.words
        words=w
        // Compare the whole ordered vocabulary, including punctuation and both base/extension boundaries.
        let dual=w.count==4096 && !w.contains(where:{$0.contains("\0")}) &&
            SHA256.hash(data:Data(w.joined(separator:"\0").utf8)).map{String(format:"%02x",$0)}.joined()=="7a866e9eedd673223b3d0ef23041bd787de8b006cfd0729c5290855d2ac0a12c"
        isDual=dual
        characterModel=sheet.textTask == .character && w.allSatisfy{$0.count==1} && Array(Set(w)).sorted()==w
        title=dual ? "DeepSeek V3 双层训练 · HTML 扩展词表":characterModel ? "中文逐字预测 · 字符去重排序":"当前存档 · 未记录外部来源"
        func read(_ t:Tile?)->[Int]{
            guard let t,t.rows==1,t.data.allSatisfy({$0>=0 && $0<Float(w.count) && $0.rounded()==$0}) else{return []}
            return t.data.map{Int($0)}
        }
        let input=read(sheet.tokenInput)
        ids=input
        let rebuilt=input.map{w[$0]}.joined()
        let saved=sheet.inputText
        isOriginal=saved != nil && saved==rebuilt
        text=isOriginal ? saved!:rebuilt
        if dual,let loss=sheet.textGraph?.labels,loss.op == .formula,loss.cols==input.count {
            let parsed=input.indices.compactMap{ j -> Int? in
                guard let f=loss.overrides?["0,\(j)"] ?? loss.expression,f.hasPrefix("-log(A["),f.hasSuffix(",j])"),
                      let n=Int(f.dropFirst(7).dropLast(4)),n>0,n<=w.count else{return nil}
                return n-1
            }
            targets=parsed.count==input.count ? parsed:[]
        }else if characterModel,let t=sheet.textGraph?.labels,t.op == .target,t.data.count==input.count {targets=read(t)}
        else{targets=[]}
    }
    func group(_ token:Int)->String{
        guard words.indices.contains(token) else{return "—"}
        if isDual{return token<30 ? "基础词表":token<512 ? "补充词表":"扩展词表"}
        return characterModel ? "逐字词表":"存档词表"
    }
    func parse(_ text:String)throws->[Int]{
        guard text.count<=8192 else{throw Issue("文本过长")}
        let chars=Array(isDual ? String(text.filter{!$0.isWhitespace}):text)
        guard !chars.isEmpty else{return []}
        if !isDual && words.contains(where:{$0.count>1}) {return try matchWords(chars)}
        var byWord=[String:Int]()
        for (i,w) in words.enumerated(){byWord[w]=i}
        var a=[Int](),j=0
        while j<chars.count {
            if isDual,j+1<chars.count,let i=byWord[String(chars[j...j+1])]{a.append(i);j+=2}
            else if let i=byWord[String(chars[j])]{a.append(i);j+=1}
            else{throw Issue("“"+String(chars[j])+"” 不在词表中")}
        }
        return a
    }

    // An archived, explicit split remains valid when its tokens spell the
    // stored text. New edits prefer longer tokens without stranding the suffix.
    func matches(_ text:String,ids:[Float])throws->Bool {
        if !isDual && words.contains(where:{$0.count>1}) {
            var restored=""
            for value in ids {
                guard let i=Int(exactly:value),words.indices.contains(i) else{return false}
                restored+=words[i]
            }
            return restored==text
        }
        return try parse(text).map(Float.init)==ids
    }

    private func matchWords(_ chars:[Character])throws->[Int] {
        struct Node {var edges=[Character:Int]();var token:Int?}
        var trie=[Node()]
        for (id,word) in words.enumerated() where !word.isEmpty {
            var node=0
            for c in word {
                if let next=trie[node].edges[c] {node=next}
                else {
                    let next=trie.count
                    trie[node].edges[c]=next;trie.append(Node());node=next
                }
            }
            trie[node].token=id
        }
        // At each offset keep the longest token that reaches the farthest
        // valid boundary. If no complete path exists, report the first gap.
        var reach=Array(0...chars.count)
        var choices=[(token:Int,end:Int)?](repeating:nil,count:chars.count)
        for i in chars.indices.reversed() {
            var node=0
            for j in i..<chars.count {
                guard let next=trie[node].edges[chars[j]] else{break}
                node=next
                if let token=trie[node].token,reach[j+1]>=reach[i] {
                    choices[i]=(token,j+1);reach[i]=reach[j+1]
                }
            }
        }
        if reach[0]<chars.count {throw Issue("“"+String(chars[reach[0]])+"” 不在词表中")}
        var ids=[Int](),i=0
        while i<chars.count,let choice=choices[i] {ids.append(choice.token);i=choice.end}
        return ids
    }
}
