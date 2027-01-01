// Single-use inference worker. No HTTP server or shell, no access to the MSM project.
// Emits a choice index or one bounded, grammar-constrained tool call.
#include <llama.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

static int fail(const char *what) { fprintf(stderr, "%s\n", what); return 1; }

// One turn, one tool. The receiving CLI still validates the shape, expression,
// bindings and current revision. Never emit partial commands on timeout/error.
static constexpr int tool_budget=512;
static constexpr const char *tool_grammar=R"GBNF(
root ::= "{\"command\":\"" (formula | lookup | inspect | clarify) "}"
formula ::= "formula\",\"rows\":" number ",\"cols\":" number ",\"expression\":\"" expr "\""
lookup ::= "lookup\",\"indices\":" port ",\"weights\":" port ",\"axis\":\"" ("rows" | "columns") "\""
inspect ::= "inspect\",\"port\":" port ",\"row\":" number ",\"col\":" number
clarify ::= "clarify\",\"message\":\"" [^"\\{}\x00-\x1f]+ "\""
port ::= "\"" [A-H] "\""
number ::= [1-9] | [1-9] [0-9] | [1-9] [0-9] [0-9] | [1-3] [0-9] [0-9] [0-9] | "40" [0-8] [0-9] | "409" [0-6]
decimal ::= ("0" | [1-9] [0-9]*) ("." [0-9]+)?
axis ::= [ij] | number
reference ::= [A-H] "[" axis "," axis "]"
indexed ::= [A-H] "[" ("k," (axis | "k") | axis ",k") "]"
op ::= [+*/-]
fn ::= "relu" | "silu" | "tanh" | "exp" | "sqrt" | "log"
expr ::= atom (op atom)*
atom ::= "-"? (decimal | reference | fn? "(" expr ")" | "sum(" reduction ")")
reduction ::= "-"? (indexed | fn? "(" reduction ")") (op subatom)*
subexpr ::= subatom (op subatom)*
subatom ::= "-"? (decimal | reference | indexed | fn? "(" subexpr ")")
)GBNF";

static int tool_call(llama_context *ctx, const llama_vocab *vocab) {
    std::unique_ptr<llama_sampler,decltype(&llama_sampler_free)> chain(
        llama_sampler_chain_init(llama_sampler_chain_default_params()),llama_sampler_free);
    auto *grammar=llama_sampler_init_grammar(vocab,tool_grammar,"root");
    if (!grammar) return fail("grammar");
    llama_sampler_chain_add(chain.get(),grammar);
    llama_sampler_chain_add(chain.get(),llama_sampler_init_greedy());
    std::string result;
    for (int i=0;i<tool_budget;i++) {
        llama_token tok=llama_sampler_sample(chain.get(),ctx,-1);
        if (tok==LLAMA_TOKEN_NULL || llama_vocab_is_eog(vocab,tok)) return fail("incomplete call");
        char piece[1024];
        int len=llama_token_to_piece(vocab,tok,piece,sizeof(piece),0,false);
        if (len<=0 || result.size()+len>3072) return fail("tool length");
        result.append(piece,len);
        // Neither string rule admits braces, so the first '}' closes the call.
        if (result.back()=='}') {
            std::cout<<result<<'\n';
            return 0;
        }
        auto batch=llama_batch_get_one(&tok,1);
        if (llama_decode(ctx,batch)!=0) return fail("tool decode");
    }
    return fail("tool budget");
}

int main(int argc,char **argv) {
    if (argc!=3) return fail("arguments");
    const bool tool=std::string(argv[2])=="formula-tool";
    int count=atoi(argv[2]);
    if(!tool && (count<1 || count>26)) return fail("choices");
    std::string prompt((std::istreambuf_iterator<char>(std::cin)),{});
    if (prompt.empty() || prompt.size()>32000 || prompt.find('\0')!=std::string::npos) return fail("prompt");
    llama_backend_init();
    auto mp=llama_model_default_params();
    mp.n_gpu_layers=999;
    auto *model=llama_model_load_from_file(argv[1],mp);
    if(!model) return fail("load");
    auto *vocab=llama_model_get_vocab(model);
    const char *tmpl=llama_model_chat_template(model,nullptr);
    llama_chat_message msg={"user",prompt.c_str()};
    std::vector<char> buf(prompt.size()+8192);
    int len=llama_chat_apply_template(tmpl,&msg,1,true,buf.data(),buf.size());
    std::string formatted=(len>0 && len<int(buf.size()))?std::string(buf.data(),len):prompt+"\nAnswer: ";
    // Qwen3 chat templates may otherwise begin the answer with a thinking block.
    if (formatted.size()>=8 && formatted.compare(formatted.size()-8,8,"<think>\n")==0) formatted+="</think>\n\n";
    std::vector<llama_token> input(tool ? 8192-tool_budget : 4096);
    int n=llama_tokenize(vocab,formatted.data(),formatted.size(),input.data(),input.size(),true,true);
    if(n<=0 || (!tool && n>=4096)) return fail("length");
    auto cp=llama_context_default_params();
    cp.n_ctx=std::max(512, ((n+(tool ? tool_budget : 0)+255)/256)*256);
    cp.n_batch=512;
    cp.n_threads=4;cp.n_threads_batch=4;
    auto *ctx=llama_init_from_model(model,cp);
    if(!ctx) return fail("context");
    for(int i=0;i<n;i+=512){
        auto batch=llama_batch_get_one(input.data()+i,std::min(512,n-i));
        if(llama_decode(ctx,batch)!=0)return fail("decode");
    }
    if (tool) {
        int status=tool_call(ctx,vocab);
        llama_free(ctx);llama_model_free(model);llama_backend_free();
        return status;
    }
    auto *logits=llama_get_logits_ith(ctx,-1);
    if(!logits) return fail("logits");
    // Constrained decoding over the allowed single-token labels, including
    // the leading-space variants used by some tokenizers.
    int selected=-1;
    float best=-INFINITY;
    for(int i=0;i<count;i++){
        for(std::string prefix: {std::string(""),std::string(" ")}){
            std::string text=prefix+char('A'+i);
            llama_token tok[8];
            if(llama_tokenize(vocab,text.data(),text.size(),tok,8,false,false)!=1)continue;
            if(std::isfinite(logits[tok[0]]) && logits[tok[0]]>best) {
                best=logits[tok[0]];selected=i;
            }
        }
    }
    llama_free(ctx);llama_model_free(model);llama_backend_free();
    if(selected<0) return fail("choice");
    printf("%d\n",selected);
    return 0;
}
