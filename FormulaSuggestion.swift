import AppKit

final class FormulaRequest {
    fileprivate let job=LocalJob()
    fileprivate var cancelled=false
    func cancel(){cancelled=true;job.cancel()}
}

struct LookupDirection:LocalizedError {
    let index:String,weight:String
    var title:String {"改用 "+index+" 查 "+weight}
    var prompt:String {"按 "+index+" 的编号取 "+weight+" 的权重"}
    var errorDescription:String? {"\(weight) 不能用作索引。可改由 \(index) 提供编号，从 \(weight) 取权重"}
}

struct FormulaSuggestion {
    struct Input {let port:String,id:Int,shape:Shape}
    let rows:Int,cols:Int,formula:String,op:Op,sources:[Int],preview:[Float]
    var sample:String {preview.prefix(3).map{String(format:"%.5g",$0)}.joined(separator:"，")}
}

// Invoke the same read-only CLI tools as "msm formula", in process.
// Only the constrained JSON returned by the model crosses the process boundary.
private struct FormulaSession {
    let cli:FormulaCLI
    let intent:String,hint:Shape,draft:ObjectMap
    let bin:URL,resources:URL,model:URL

    private func encode(_ object:ObjectMap)throws->String {
        String(decoding:try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]),as:UTF8.self)
    }
    // When the user names an index port explicitly, never swap operands to
    // make an incompatible lookup "work". Table names are not evidence.
    private var namedIndex:String? {
        let text=intent.uppercased().filter{!$0.isWhitespace}
        guard ["查表","对应的权重","对应权重","索引","编号","查找","查取"].contains(where:text.contains),
              let r=text.range(of:#"(?:根据|按照|使用|通过|用|按|以)(?:表格?|来源)?[A-H](?![A-Z])"#,options:.regularExpression),
              let letter=text[r].last else{return nil}
        return String(letter)
    }

    func generate(_ job:LocalJob)throws->FormulaSuggestion {
        if let explicit=try cli.explicit(intent,hint:hint){return explicit}
        guard case .context(let specification)=try cli.invoke(["command":"schema"]) else{throw Issue("缺少来源规范")}
        let rules=try String(contentsOf:resources.appendingPathComponent("LocalAI/formula.txt"),encoding:.utf8)
        let inputs=cli.schema.inputs
        // Destination values are context, never an answer. A self-contained
        // instruction does not need to see the old expression at all.
        var destination=draft
        let old=destination.removeValue(forKey:"formula") as? String ?? ""
        let previous=destination.removeValue(forKey:"previousIntent") as? String
        let revision=FormulaIntent(intent)
        let changed=revision.differs(from:previous)
        let compareDraft=changed || (previous==nil && !old.isEmpty && !intent.isEmpty)
        let previousTerm=compareDraft ? (try? ExpressionReader(old).parse()):nil
        let task=try encode(["intent":intent,"draftRows":hint.r,"draftCols":hint.c,"destination":destination])
        var prompt=rules+"\nMSM schema: "+specification
        if revision.editsDraft && !old.isEmpty {
            let context:ObjectMap=["formula":old,"earlierRequest":String((previous ?? "").prefix(240))]
            prompt+="\nBefore the edit (context only): "+(try encode(context))
        }
        if changed {prompt+="\nRe-evaluate the edited description. Use only the current instruction to decide what to compute."}
        prompt+="\nCurrent request: "+task
        if let matches=try cli.schema.references(intent) {
            prompt+="\nConfirmed label positions (1-based): "+matches+"\nUse fixed [row,column] references for a named cell. Do not inspect already known positions."
        }
        var scalar:String?
        do { scalar=try FormulaIntent(intent).scalar(ports:inputs.map(\.port)) }
        catch let e as Issue where e.message.contains("复合运算") {
            // Compound expressions are handled by the general tool, never by
            // reducing the prompt to one operation.
        }
        let uniform=inputs.allSatisfy{$0.shape==inputs.first?.shape}
        let expected=scalar ?? (uniform ? revision.pointwise(ports:inputs.map(\.port)):nil)
        let requiredTerm=try expected.map{try ExpressionReader($0).parse()}
        if let expected {prompt+="\nExact elementwise expression: "+expected}
        if let index=namedIndex {prompt+="\nRequested indices port: "+index+". Never reverse the direction."}
        var seen=Set<String>(),lastIssue="请补充运算方式或取值位置"
        var rechecked=false,remaining=4
        while remaining>0 {
            remaining-=1
            let bytes=try job.run(bin.appendingPathComponent("msm-infer"),args:[model.path,"formula-tool"],
                                  input:Data(prompt.utf8),resources:resources)
            guard let call=try JSONSerialization.jsonObject(with:bytes) as? ObjectMap else{throw Issue("本地模型未返回公式指令")}
            let key=try encode(call),command=try call.text("command")
            guard seen.insert(key).inserted else{throw Issue(lastIssue)}
            // If the role named by the user is impossible, say which role
            // actually fits. Do not rationalize the opposite operation.
            if command != "inspect",let index=namedIndex,inputs.count==2,
               let ids=inputs.first(where:{$0.port==index}),let table=inputs.first(where:{$0.port != index}),
               !cli.schema.canIndex(ids.id,limit:max(table.shape.r,table.shape.c)) {
                if cli.schema.canIndex(table.id,limit:max(ids.shape.r,ids.shape.c)) {
                    throw LookupDirection(index:table.port,weight:index)
                }
                throw Issue("\(index) 需要一行从 0 开始的整数，请检查 \(table.port) 的行列范围")
            }
            if command=="clarify" {
                throw Issue(try call.text("message",limit:512))
            }
            do {
                if command != "inspect" {
                    if let index=namedIndex,inputs.count==2,let other=inputs.first(where:{$0.port != index}),
                       command != "lookup" || call["indices"] as? String != index {
                        throw Issue("请确认来源。按描述应由 \(index) 提供索引，从 \(other.port) 取权重")
                    }
                    if let expected,let requiredTerm,let source=inputs.first {
                        guard command=="formula",let expr=call["expression"] as? String,
                              try ExpressionReader(expr).parse()==requiredTerm,
                              call["rows"] as? Int==source.shape.r,call["cols"] as? Int==source.shape.c else{
                            throw Issue("请保留来源尺寸并使用 "+expected)
                        }
                    }
                }
                try cli.guardAgainstCopy(call,intent:intent)
                switch try cli.invoke(call) {
                case .result(let result):
                    // A valid trial can still be a stale answer. Check the parsed
                    // expression and shape, never the numbers in the preview.
                    if !rechecked,let previousTerm,result.op == .formula,
                       result.rows==hint.r,result.cols==hint.c,
                       try ExpressionReader(result.formula).parse()==previousTerm {
                        // Even the last normal call may produce the first
                        // candidate after inspections. Reserve one recheck.
                        rechecked=true
                        remaining+=1
                        // Permit a genuine equivalent rewrite after a second pass.
                        // Do not append the rejected expression to the new prompt.
                        seen.remove(key)
                        let prior=previous.map{String($0.prefix(240))} ?? ""
                        let delta=try encode(["earlierRequest":prior,"latestRequest":intent])
                        prompt+="\nThe candidate repeated the previous result. Compare these requests: "+delta +
                            "\nRegenerate for latestRequest, including all changes in operators, references, constants and output shape. If the edit is ambiguous ask a concise clarification. Keep an equivalent formula only when it is actually correct."
                        continue
                    }
                    return result
                case .context(let answer):
                    lastIssue="已读取来源数据，请明确需要的行列或运算"
                    prompt+="\nTool: "+key+"\nMSM: "+answer+"\nNow return the formula or lookup. Re-read the request: "+task
                }
            } catch {
                lastIssue=error.localizedDescription
                if remaining==0 {throw error}
                prompt+="\nRejected: "+key+"\nMSM error: "+String(lastIssue.prefix(220))+"\nCorrect this call. Latest request: "+task
            }
        }
        throw Issue(lastIssue)
    }
}

extension LocalAssistant {
    func suggestFormula(intent:String,ports:[Int],rows:Int,cols:Int,target:Int,draft:ObjectMap=[:],
                        completion:@escaping (Result<FormulaSuggestion,Error>)->Void)throws->FormulaRequest {
        let text=intent.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.utf8.count<=1536,!text.utf8.contains(0) else{throw Issue("请简短描述所需运算")}
        guard (1...4096).contains(rows),(1...4096).contains(cols),rows*cols<=2_000_000 else{throw Issue("尺寸无效")}
        guard ports.count<=ExpressionReader.letters.count else{throw Issue("最多支持 8 个端口")}
        let s=studio,project=s.liveProject,revision=s.liveRevision,step=s.sheet.step
        guard !models.importing,!active,!s.busy,!s.running,!s.editPending else{throw Issue("请先暂停训练或等待工程更新完成")}
        var sources=ObjectMap()
        for (port,id) in zip(ExpressionReader.letters,ports) where id>0 {sources[port]=id}
        let cli=try FormulaCLI(sheet:s.sheet,plan:s.plan,frame:s.frame,engine:s.engine,ports:sources,target:target)
        guard let model=models.current else{throw Issue("请先在「AI → 本地模型」中选择模型")}
        let session=FormulaSession(cli:cli,intent:text,hint:Shape(rows,cols),draft:draft,bin:executables,resources:resources,model:model)
        let request=FormulaRequest(),store=models
        DispatchQueue.global(qos:.userInitiated).async{
            let result=Result<FormulaSuggestion,Error>{try session.generate(request.job)}
            RunLoop.main.perform(inModes:[.default,.modalPanel]){
                guard !request.cancelled else{return}
                guard s.liveProject==project,s.liveRevision==revision,s.sheet.step==step,!s.projectChanges.closed,
                      !s.editPending,store.current==model else{completion(.failure(Issue("工程或本地模型已变化，请重试")));return}
                completion(result)
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return request
    }
}
