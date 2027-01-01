import Foundation

extension Tile {
    // The text buffer contains real Unicode scalar values, never a trainable vector.
    var sourceString:String? {
        guard inputRole == .text else{return nil}
        var text=String()
        for n in data {
            guard let code=UInt32(exactly:n),let scalar=Unicode.Scalar(code),code != 0 else{return nil}
            text.unicodeScalars.append(scalar)
        }
        return text
    }
    mutating func storeText(_ value:String)throws{
        let scalars=value.unicodeScalars
        guard (1...4096).contains(scalars.count),!value.contains("\0") else{throw Issue("原文需 1 至 4096 个字符")}
        rows=1;cols=scalars.count;data=scalars.map{Float($0.value)}
    }
}

extension Sheet {
    func sourceLookup(_ id:Int?=nil)->Tile? {
        let matches=tiles.filter { t in
            guard t.op.embedding,t.wires.count==2,let a=t.wires[0],let b=t.wires[1],
                  let w=at(a),let ids=at(b),ids.op == .input,w.op == .weight,ids.rows==1,
                  (t.op == .lookupRows ? w.rows:w.cols)==words.count else{return false}
            return id == nil || t.id==id || a==id || b==id
        }
        return matches.count==1 ? matches[0]:nil
    }

    // These edges define discrete preparation and the vocabulary axis. Only the
    // numeric lookup differentiates, and only with respect to the weight table.
    func checkSource(_ t:Tile)throws {
        func require(_ valid:Bool) throws {if !valid {throw Issue(t.name+" 的来源、词库或数据不匹配")}}
        guard let role=t.inputRole else{throw Issue("原文和词库需连接到词号或嵌入表")}
        try require(!words.isEmpty && t.op == (role.discrete ? .input:.weight))
        for (port,key) in t.wires.enumerated(){
            guard let key else{continue}
            try require(at(key)?.inputRole == (role == .tokens && port==0 ? .text:.vocabulary))
        }
        switch role {
        case .vocabulary:
            try require(t.cols==1 && t.rows==words.count && t.data.enumerated().allSatisfy{Float($0.offset)==$0.element})
        case .text:try require(t.rows==1 && t.sourceString != nil)
        case .tokens:
            try require(t.rows==1)
            if let text=t.wires[0].flatMap(at)?.sourceString,t.wires[1] != nil {
                try require(TokenSource(self).matches(text,ids:t.data))
            }
        case .rowWeights:try require(t.rows==words.count)
        case .columnWeights:try require(t.cols==words.count)
        }
    }

    mutating func exposeSources(lookup id:Int,text:String?=nil)throws {
        guard let x=sourceLookup(id),x.id==id,let a=x.wires[0],let b=x.wires[1],
              let e=at(a),let input=at(b),e.inputRole==nil,input.inputRole==nil,
              !words.isEmpty,words.count<=4096,input.data.allSatisfy({$0>=0 && $0<Float(words.count) && $0.rounded()==$0})
        else{throw Issue("需要一个连接词号和词嵌入的查表节点")}
        let restored=input.data.map{words[Int($0)]}.joined()
        let original=text ?? (inputText==restored ? inputText:nil) ?? restored
        guard try TokenSource(self).matches(original,ids:input.data) else{
            throw Issue("原文分词和现有词号不一致，已保留原表")
        }
        let x0=(tiles.map(\.x).min() ?? 0)-436
        let textID=next,vocabID=next+1
        var raw=Tile(textID,.input,"原文输入",x0,input.y)
        raw.inputRole = .text
        try raw.storeText(original)
        var dictionary=Tile(vocabID,.input,"词库",x0,max(input.y+174,e.y),[],words.count,1,words.indices.map(Float.init))
        dictionary.inputRole = .vocabulary
        tiles.append(contentsOf:[raw,dictionary])
        edit(b){t in
            t.inputRole = .tokens;t.wires=[textID,vocabID];t.portLabels=nil
        }
        edit(a){t in
            t.inputRole=x.op == .lookupRows ? .rowWeights:.columnWeights
            t.wires=[vocabID];t.portLabels=nil
        }
        if let idx=groups?.firstIndex(where:{$0.members.contains(x.id) && $0.members.contains(a) && $0.members.contains(b)}) {
            groups?[idx].members.append(contentsOf:[textID,vocabID])
        }
        if text != nil {inputText=text}
    }

    // A continuous text edit is one transaction, including shifted targets.
    mutating func setInputText(_ text:String,source:Int)throws{
        guard at(source)?.inputRole == .text else{throw Issue("需选择原文输入")}
        let ids=try TokenSource(self).parse(text)
        guard (1...4096).contains(ids.count) else{throw Issue("请输入有效文本")}
        let affected=tiles.filter{$0.inputRole == .tokens && $0.wires.first==source && $0.wires[1] != nil}
        let graph=textGraph
        if let g=graph,affected.contains(where:{$0.id==g.input.id}){
            let target=TokenSource(self).targets
            guard ids.count==g.input.cols,let last=target.last else{throw Issue("当前模型需要 \(g.input.cols) 个词位")}
            let shifted=Array(ids.dropFirst())+[last]
            edit(g.labels.id) { tile in
                switch g.task {
                case .character:tile.data=shifted.map(Float.init)
                case .dual:
                    tile.expression="-log(A[\(shifted[0]+1),j])"
                    tile.overrides=Dictionary(uniqueKeysWithValues:shifted.indices.dropFirst().map{("0,\($0)","-log(A[\(shifted[$0]+1),j])")})
                }
            }
        }
        var raw=at(source)!
        try raw.storeText(text)
        edit(source){$0=raw}
        let names=ids.enumerated().map{"\($0.offset+1)·"+words[$0.element]}
        for input in affected {
            let old=input.columnNames
            edit(input.id){t in t.data=ids.map(Float.init);t.cols=ids.count;t.columnNames=names}
            for j in tiles.indices where tiles[j].op.embedding && tiles[j].wires[1]==input.id {tiles[j].columnNames=names}
            if let graph,graph.input.id==input.id,let old {
                let active=try plan().active
                for j in tiles.indices where active.contains(tiles[j].id) {
                    if tiles[j].columnNames==old {tiles[j].columnNames=names}
                    if tiles[j].rowNames==old {tiles[j].rowNames=names}
                }
                let labels=TokenSource(self).targets
                if labels.count==names.count && graph.task == .dual {
                    let titles=names.indices.map{names[$0]+" → "+words[labels[$0]]}
                    edit(graph.labels.id){$0.columnNames=titles}
                }
            }
        }
        if let input=tokenInput,affected.contains(where:{$0.id==input.id}) {inputText=text}
    }

    // Corpus and validation data arrive pre-tokenized. Mirror their text only in
    // the corresponding candidate, never touch the training view for validation.
    mutating func syncSourceText(for id:Int)throws{
        guard let ids=at(id),ids.inputRole == .tokens else{return}
        guard let key=ids.wires[0],var raw=at(key),raw.inputRole == .text,
              ids.data.allSatisfy({$0>=0 && $0<Float(words.count) && $0.rounded()==$0}) else{throw Issue("词号或原文连线无效")}
        let value=ids.data.map{words[Int($0)]}.joined()
        try raw.storeText(value);edit(key){$0=raw}
        inputText=nil
    }
}
