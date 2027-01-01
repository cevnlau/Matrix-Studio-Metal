// Models are opened read-only. Edits are published to new files only. Optional private scratch file holds transient activations.
// Run separately from assistant jobs: only trace and stream allocate a model.
#import <Foundation/Foundation.h>
#include <llama.h>
#include <gguf.h>
#include <ggml-backend.h>
#include <sys/stat.h>
#include <sys/clonefile.h>
#include <fcntl.h>
#include <signal.h>
#include <algorithm>
#include <bitset>
#include <cmath>
#include <numeric>
#include <memory>
#include <unistd.h>
#include <unordered_map>
#include <vector>
#include <string>

static NSString *str(const char *s) {
    return s ? ([NSString stringWithUTF8String:s] ?: @"�") : @"";
}
static NSDictionary *issue(NSString *message) { return @{@"error":message}; }
static NSArray *shape(const int64_t *ne) {
    NSMutableArray *dims=[NSMutableArray array];
    int n=GGML_MAX_DIMS;
    while(n>1 && ne[n-1]==1) --n;
    for(int i=0;i<n;i++) [dims addObject:@(ne[i])];
    return dims;
}
// One quantization block per visible tensor. Never allocate a row or matrix.
static NSArray *readHead(FILE *fp,ggml_type type,uint64_t offset,size_t available){
    auto *tr=ggml_get_type_traits(type);
    if(!fp || !tr || tr->blck_size<1 || tr->blck_size>4096 || !tr->type_size) return @[];
    size_t blocks=std::min<size_t>(available/tr->type_size,(8+tr->blck_size-1)/tr->blck_size);
    if(!blocks || tr->type_size>4096/blocks || fseeko(fp,offset,SEEK_SET))return @[];
    size_t n=blocks*tr->blck_size;
    alignas(64) unsigned char data[4096];
    alignas(64) float f[4096];
    if(fread(data,tr->type_size,blocks,fp)!=blocks)return @[];
    if(type==GGML_TYPE_F32)memcpy(f,data,n*sizeof(float));
    else if(tr->to_float)tr->to_float(data,f,n);
    else return @[];
    NSMutableArray *out=[NSMutableArray array];
    for(size_t i=0;i<std::min<size_t>(n,8);i++){
        if(!std::isfinite(f[i]))return @[];
        [out addObject:@(f[i])];
    }
    return out;
}
// A page is column-major like GGML. Seek directly to the containing blocks,
// including when ne[0] is less than 32. Never allocate a full weight row.
static NSString *page(FILE *fp,ggml_type type,uint64_t base,size_t bytes,const int64_t *ne,uint64_t row,uint64_t col){
    const auto tr=ggml_get_type_traits(type);
    if(!tr || tr->blck_size<1 || tr->blck_size>4096 || !tr->type_size || tr->type_size>4096 ||
       (type!=GGML_TYPE_F32 && !tr->to_float) || ne[0]<=0 || ne[0]%tr->blck_size) return nil;
    uint64_t block=tr->blck_size,step=tr->type_size;
    if((uint64_t)ne[0]/block>bytes/step)return nil;
    uint64_t pitch=ne[0]/block*step,cols=bytes/pitch;
    if(row>=ne[0] || col>=cols)return nil;
    alignas(64) unsigned char data[4096];
    alignas(64) float unpacked[4096],out[8*32]={};
    for(uint64_t j=col;j<std::min(cols,col+8);j++){
        for(uint64_t i=row;i<std::min<uint64_t>(ne[0],row+32);){
            uint64_t count=std::min<uint64_t>(block-i%block,row+32-i);
            if(fseeko(fp,base+j*pitch+i/block*step,SEEK_SET) || fread(data,1,step,fp)!=step)return nil;
            if(type==GGML_TYPE_F32)memcpy(unpacked,data,4);
            else tr->to_float(data,unpacked,block);
            memcpy(out+32*(j-col)+i-row,unpacked+i%block,count*sizeof(float));
            i+=count;
        }
    }
    return [[NSData dataWithBytes:out length:sizeof(out)] base64EncodedStringWithOptions:0];
}
static NSDictionary *inspect(const char *path,int preview=0) {
    struct stat st;
    if (stat(path,&st) || !S_ISREG(st.st_mode) || st.st_size<24) return issue(@"无法打开模型文件");
    auto *g=gguf_init_from_file(path,{true,nullptr});
    if (!g) return issue(@"无法解析 GGUF");
    auto text=[&](NSString *key)->NSString *{
        auto id=gguf_find_key(g,key.UTF8String);
        return id>=0 && gguf_get_kv_type(g,id)==GGUF_TYPE_STRING ? str(gguf_get_val_str(g,id)) : @"";
    };
    NSString *arch=text(@"general.architecture");
    auto number=[&](NSString *key)->NSNumber *{
        auto id=gguf_find_key(g,[arch stringByAppendingString:key].UTF8String);
        return id>=0 && gguf_get_kv_type(g,id)==GGUF_TYPE_UINT32 ? @(gguf_get_val_u32(g,id)) : @0;
    };
    uint64_t bytes=st.st_size,base=gguf_get_data_offset(g);
    auto count=gguf_get_n_tensors(g);
    bool valid=count>0 && count<=100000 && base<bytes;
    if(preview){
        NSData *data=[[NSFileHandle fileHandleWithStandardInput] readDataOfLength:4097];
        id ids=data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
        NSMutableDictionary *out=[NSMutableDictionary dictionary];
        if(![ids isKindOfClass:NSArray.class] || [ids count]>(preview==2 ? 64:32)) valid=false;
        FILE *fp=valid ? fopen(path,"rb"):nullptr;
        if(!fp)valid=false;
        if(valid) for(__strong id value in ids){
            NSArray *request=nil;
            if(preview==2){
                if(![value isKindOfClass:NSArray.class] || [value count]!=3){valid=false;break;}
                request=value;
                if(![request[1] isKindOfClass:NSNumber.class] || ![request[2] isKindOfClass:NSNumber.class]){valid=false;break;}
                value=request[0];
            }
            if(![value isKindOfClass:NSNumber.class]){valid=false;break;}
            auto i=[value longLongValue];
            if(i<0 || i>=count){valid=false;break;}
            auto offset=gguf_get_tensor_offset(g,i),size=gguf_get_tensor_size(g,i);
            if(offset>bytes-base || size>bytes-base-offset){valid=false;break;}
            if(request){
                NSString *key=[request componentsJoinedByString:@":"];
                out[key]=page(fp,gguf_get_tensor_type(g,i),base+offset,size,gguf_get_tensor_ne(g,i),
                              [request[1] unsignedLongLongValue],[request[2] unsignedLongLongValue]) ?: @"";
                continue;
            }
            out[[value stringValue]]=readHead(fp,gguf_get_tensor_type(g,i),base+offset,size);
        }
        if(fp)fclose(fp);
        gguf_free(g);
        return valid ? out:issue(@"张量读取失败");
    }
    NSMutableArray *items=[NSMutableArray array];
    for(int64_t i=0;valid && i<count;i++){
        auto offset=gguf_get_tensor_offset(g,i),size=gguf_get_tensor_size(g,i);
        auto ne=gguf_get_tensor_ne(g,i);
        if(!size || offset>bytes-base || size>bytes-base-offset){valid=false;break;}
        [items addObject:@{@"name":str(gguf_get_tensor_name(g,i)),@"dims":shape(ne),
                         @"type":str(ggml_type_name(gguf_get_tensor_type(g,i))),@"bytes":@(size)}];
    }
    NSDictionary *result=valid ? @{@"architecture":arch,@"name":text(@"general.name"),
        @"blocks":number(@".block_count"),@"width":number(@".embedding_length"),
        @"heads":number(@".attention.head_count"),@"context":number(@".context_length"),
        @"weights":items} : issue(@"张量目录无效或模型文件不完整");
    gguf_free(g);
    return result;
}

struct Recording {
    NSMutableArray *events;
    bool active=false;
    bool truncated=false;
    FILE *storage=nullptr;
    std::unordered_map<ggml_tensor *,int> producer;
    std::unordered_map<ggml_tensor *,int> cacheWrites;
    // Cache storage belongs to this one llama_context. Only slot validity
    // survives frame boundaries. The KV bytes stay in the real backend cache.
    bool stream=false;
    std::unordered_map<void *,std::bitset<512>> written;
    std::vector<ggml_fp16_t> rowBuffer;
    // Preserve actual tensor identity, including in-place versions and repeated names.
    NSNumber *snapshot(ggml_tensor *t,float *mask=nullptr) {
        if(!storage || !t->buffer || !t->data || strstr(t->name,"cache_") || t->op==GGML_OP_SET_ROWS ||
           (t->type!=GGML_TYPE_F32 && t->type!=GGML_TYPE_F16 && t->type!=GGML_TYPE_I32) ||
           t->nb[0]!=ggml_type_size(t->type))return nil;
        const auto start=ftello(storage),n=ggml_nelements(t);
        if(start<0 || n<=0 || n>((1LL<<30)-start)/4)return nil;
        alignas(64) float f[4096];
        alignas(64) ggml_fp16_t half[4096];
        alignas(64) int32_t ints[4096];
        const auto span=ggml_is_contiguous(t) ? n:t->ne[0];
        if(n/span>32768)return nil;
        for(int64_t j=0;j<n/span;j++){
            size_t at=(j%t->ne[1])*t->nb[1]+(j/t->ne[1]%t->ne[2])*t->nb[2]+(j/t->ne[1]/t->ne[2])*t->nb[3];
            for(int64_t i=0;i<span;i+=4096){
                size_t m=std::min<int64_t>(4096,span-i);
                if(t->type==GGML_TYPE_F32)ggml_backend_tensor_get(t,f,at+i*4,m*4);
                else if(t->type==GGML_TYPE_F16){
                    ggml_backend_tensor_get(t,half,at+i*2,m*2);
                    for(size_t k=0;k<m;k++)f[k]=ggml_fp16_to_fp32(half[k]);
                }else{
                    ggml_backend_tensor_get(t,ints,at+i*4,m*4);
                    for(size_t k=0;k<m;k++)f[k]=float(ints[k]);
                }
                if(mask)memcpy(mask+j*span+i,f,m*sizeof(float));
                if(fwrite(f,4,m,storage)!=m)return nil;
            }
        }
        return @(start);
    }
    // Incremental decoding has one new query. Read the two permuted F16
    // views in contiguous runs of initialized, unmasked historical rows.
    // Never snapshot a whole cache, including its unused tail.
    void history(ggml_tensor *flash,const float *mask,NSMutableDictionary *entry) {
        auto *k=flash->src[1],*v=flash->src[2];
        if(!k || !v || !ggml_are_same_shape(k,v) || k->ne[0]<=0 || k->ne[0]>1024 ||
           k->ne[2]<=0 || k->ne[2]>256 || k->ne[3]!=1 || k->ne[1]!=flash->src[3]->ne[0])return;
        const int slots=(int)k->ne[1],width=(int)(k->ne[0]*k->ne[2]);
        int current=-1;
        for(auto *view:{k,v}) {
            auto *base=view->view_src;
            auto writer=cacheWrites.find(base);
            if(!base || !view->data || !view->buffer || view->op!=GGML_OP_PERMUTE ||
               view->type!=GGML_TYPE_F16 || view->view_offs || base->data!=view->data ||
               view->nb[0]!=2 || view->nb[1]!=width*2 || view->nb[2]!=k->ne[0]*2 ||
               writer==cacheWrites.end() || writer->second>=events.count)return;
            NSArray *ids=events[writer->second][@"slots"];
            if(ids.count!=1)return;
            int id=[ids[0] intValue];
            if(id<0 || id>=slots || (current>=0 && id!=current))return;
            current=id;
        }
        std::bitset<512> live;
        for(int s=0;s<slots;s++)if(s!=current && std::isfinite(mask[s]))live.set(s);
        if(live.none() || (live & written[k->data] & written[v->data])!=live)return;
        const auto start=ftello(storage);
        const size_t count=live.count()*width;
        if(start<0 || start>(1LL<<30) || count>((1LL<<30)-start)/4)return;
        rowBuffer.resize(count);
        for(auto *view:{k,v}) {
            size_t dst=0;
            for(int s=0;s<slots;) {
                if(!live[s]){++s;continue;}
                int first=s++;
                while(s<slots && live[s])++s;
                size_t size=(s-first)*width;
                ggml_backend_tensor_get(view,rowBuffer.data()+dst,first*view->nb[1],size*2);
                dst+=size;
            }
            if(fwrite(rowBuffer.data(),2,count,storage)!=count)return;
        }
        entry[@"kvOffset"]=@(start);
        entry[@"kvBytes"]=@(count*4);
    }
};
static NSArray *head(ggml_tensor *t) {
    // A KV cache view may include unfilled slots. Expose its shape only.
    if (!t->buffer || !t->data || strstr(t->name,"cache_") || t->op==GGML_OP_SET_ROWS) return @[];
    // Expert routing uses a strided view over the leading ids of a larger row.
    // Only sample within that first row unless the whole tensor is contiguous.
    bool dense=ggml_is_contiguous(t);
    if(!dense && t->nb[0]!=ggml_type_size(t->type))return @[];
    int n=(int)std::min<int64_t>(8,dense ? ggml_nelements(t):t->ne[0]);
    if(n<1) return @[];
    float f[8];
    if(t->type==GGML_TYPE_F32) ggml_backend_tensor_get(t,f,0,n*sizeof(float));
    else if(t->type==GGML_TYPE_F16){
        ggml_fp16_t h[8];
        ggml_backend_tensor_get(t,h,0,n*sizeof(h[0]));
        for(int i=0;i<n;i++) f[i]=ggml_fp16_to_fp32(h[i]);
    }else if(t->type==GGML_TYPE_I32){
        int32_t v[8];
        ggml_backend_tensor_get(t,v,0,n*sizeof(v[0]));
        for(int i=0;i<n;i++) f[i]=float(v[i]);
    }else return @[];
    NSMutableArray *samples=[NSMutableArray array];
    for(int i=0;i<n;i++){
        if(!std::isfinite(f[i])) return @[];
        [samples addObject:@(f[i])];
    }
    return samples;
}
static NSDictionary *tensor(ggml_tensor *t){
    return @{@"name":str(t->name),@"type":str(ggml_type_name(t->type)),@"dims":shape(t->ne),
             @"stride":@[@(t->nb[0]),@(t->nb[1]),@(t->nb[2]),@(t->nb[3])],@"viewOffset":@(t->view_offs)};
}
// These are initialized control inputs of this execution, never the backing
// contents of the KV cache (which also contains unused / uninitialized slots).
static NSArray *indexList(ggml_tensor *t){
    if(!t || !t->buffer || !t->data || !ggml_is_contiguous(t) ||
       (t->type!=GGML_TYPE_I32 && t->type!=GGML_TYPE_I64))return nil;
    auto count=ggml_nelements(t);
    if(count<=0 || count>512)return nil;
    int32_t i32[512];int64_t i64[512];
    bool wide=t->type==GGML_TYPE_I64;
    if(wide)ggml_backend_tensor_get(t,i64,0,count*8);
    else ggml_backend_tensor_get(t,i32,0,count*4);
    NSMutableArray *indices=[NSMutableArray arrayWithCapacity:count];
    for(int i=0;i<count;i++)[indices addObject:@(wide ? i64[i]:i32[i])];
    return indices;
}
static void gradientMetadata(Recording &r,ggml_tensor *t,NSMutableDictionary *entry){
    // Only serialize fields used by known operators. An opaque operator's
    // op_params can contain private backend addresses.
    int count=0;
    switch(t->op){
        case GGML_OP_ROPE:count=16;entry[@"positions"]=indexList(t->src[1]);break;
        case GGML_OP_FLASH_ATTN_EXT:
            count=6;
            if(auto *m=t->src[3]){
                float mask[512];
                bool incremental=r.stream && t->ne[2]==1 && m->ne[0]>0 && m->ne[0]<=512 &&
                    m->ne[0]==ggml_nelements(m) && (m->type==GGML_TYPE_F16 || m->type==GGML_TYPE_F32);
                entry[@"maskOffset"]=r.snapshot(m,incremental ? mask:nullptr);
                if(incremental && entry[@"maskOffset"])r.history(t,mask,entry);
            }
            break;
        case GGML_OP_SOFT_MAX:case GGML_OP_CLAMP:case GGML_OP_GLU:case GGML_OP_SCALE:
            count=2;break;
        case GGML_OP_SET_ROWS:
            if(t->src[2] && strstr(t->src[2]->name,"cache_")){
                entry[@"slots"]=indexList(t->src[1]);
                r.cacheWrites[t->src[2]]=(int)r.events.count;
                auto *base=t->src[2];
                if(r.stream && base->data && base->type==GGML_TYPE_F16 && !t->view_offs &&
                   base->data==t->data && t->nb[0]==2 && t->nb[1]==t->ne[0]*2){
                    auto &slots=r.written[base->data];
                    for(NSNumber *item in entry[@"slots"]){
                        auto s=item.unsignedLongLongValue;
                        if(s<slots.size() && s<t->ne[1])slots.set(s);
                    }
                }
            }
            break;
        case GGML_OP_GET_ROWS:
            if(t->src[1] && strstr(t->src[1]->name,"out_ids"))entry[@"indices"]=indexList(t->src[1]);
            break;
        default:break;
    }
    if(count){
        NSMutableArray *params=[NSMutableArray arrayWithCapacity:count];
        for(int i=0;i<count;i++)[params addObject:@(t->op_params[i])];
        entry[@"params"]=params;
    }
    if(t->view_src){
        auto v=r.producer.find(t->view_src);
        if(v!=r.producer.end())entry[@"viewSource"]=@(v->second);
        auto k=r.cacheWrites.find(t->view_src);
        if(k!=r.cacheWrites.end() && k->second<r.events.count)entry[@"cacheSource"]=@(k->second);
    }
}
static bool record(ggml_tensor *t,bool ask,void *data){
    auto &r=*static_cast<Recording *>(data);
    if(ask){
        if (!r.active) return false;
        if(r.events.count>=10000){r.truncated=true;return false;}
        return true;
    }
    @autoreleasepool {
        NSMutableArray *inputs=[NSMutableArray array];
        NSMutableArray *sources=[NSMutableArray array];
        for(auto *src:t->src) if(src){
            [inputs addObject:tensor(src)];
            auto source=r.producer.find(src);
            [sources addObject:source==r.producer.end() ? @(-1):@(source->second)];
        }
        NSMutableDictionary *entry=[@{@"op":str(ggml_op_desc(t)),@"out":tensor(t),
                              @"sources":sources,@"inputs":inputs,@"values":head(t)} mutableCopy];
        if(r.storage)gradientMetadata(r,t,entry);
        r.producer[t]=(int)r.events.count;
        NSNumber *offset=r.snapshot(t);
        if(offset)entry[@"offset"]=offset;
        if(t->op==GGML_OP_RMS_NORM){
            float eps;memcpy(&eps,t->op_params,sizeof(float));
            if(std::isfinite(eps))entry[@"epsilon"]=@(eps);
        }
        [r.events addObject:entry];
    }
    return true;
}
static std::string pieceBytes(const llama_vocab *v,int id) {
    char b[1024];
    int n=llama_token_to_piece(v,id,b,sizeof(b),0,true);
    if(n>=0)return std::string(b,n);
    if(n==INT32_MIN)return {};
    std::string extended(-n,'\0');
    if(llama_token_to_piece(v,id,extended.data(),-n,0,true)!=-n)return {};
    return extended;
}
static NSString *piece(const llama_vocab *v,int id){
    auto bytes=pieceBytes(v,id);
    NSString *s=[[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding];
    if(s)return s;
    NSMutableString *hex=[NSMutableString string];
    for(unsigned char c:bytes) [hex appendFormat:@"<%02X>",c];
    return hex;
}
// A UTF-8 character (including CJK) can span multiple token pieces. Hold an
// incomplete suffix until it is complete. Never feed this display text back.
static void appendText(NSMutableString *s,std::string &pending,bool last) {
    size_t offset=0;
    while(offset<pending.size()){
        auto p=pending.data()+offset;
        unsigned char c=*p;
        size_t length=c<0xc0 ? 1:c<0xe0 ? 2:c<0xf0 ? 3:4;
        if(length>pending.size()-offset && !last)break;
        NSString *ch=length>pending.size()-offset ? nil:
            [[NSString alloc] initWithBytes:p length:length encoding:NSUTF8StringEncoding];
        [s appendString:ch ?: @"�"];
        offset+=ch ? length:1;
    }
    pending.erase(0,offset);
}
static bool emit(NSDictionary *result){
    NSData *json=[NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    return json && fwrite(json.bytes,1,json.length,stdout)==json.length && putchar('\n')!=EOF && !fflush(stdout);
}
static NSDictionary *frame(llama_context *ctx,const llama_vocab *v,Recording &r,llama_token *ids,int n){
    NSMutableArray *tokens=[NSMutableArray array];
    for(int i=0;i<n;i++) [tokens addObject:@{@"id":@(ids[i]),@"text":piece(v,ids[i])}];
    r.events=[NSMutableArray array];
    r.producer.clear();
    r.cacheWrites.clear();
    r.truncated=false;
    auto batch=llama_batch_get_one(ids,n);
    r.active=true;
    int status=llama_decode(ctx,batch);
    r.active=false;
    auto *scores=status==0 ? llama_get_logits_ith(ctx,-1):nullptr;
    int count=llama_vocab_n_tokens(v);
    if(!scores || !r.events.count || count<1)return issue(@"未能取得推理记录");
    std::vector<int> order(count);
    std::iota(order.begin(),order.end(),0);
    int k=std::min(count,8);
    for(int i=0;i<count;i++)if(std::isnan(scores[i]))return issue(@"输出含无效数值");
    std::partial_sort(order.begin(),order.begin()+k,order.end(),[&](int i,int j){return scores[i]>scores[j];});
    double best=scores[order[0]],sum=0;
    for(int i=0;i<count;i++) sum+=std::exp(scores[i]-best);
    if(!std::isfinite(sum) || sum<=0)return issue(@"概率归一化失败");
    NSMutableArray *top=[NSMutableArray array];
    for(int i=0;i<k;i++){
        int id=order[i];
        [top addObject:@{@"id":@(id),@"text":piece(v,id),@"probability":@(std::exp(scores[id]-best)/sum)}];
    }
    return @{@"tokens":tokens,@"events":r.events,@"top":top,@"vocabulary":@(count),@"truncated":@(r.truncated)};
}

// One context for prompt evaluation and all incremental tokens. Each frame
// has an independent, closed file so readers can map and unlink it at once.
static NSDictionary *decode(llama_model *m,NSData *raw,const char *scratch,bool stream){
    auto *v=llama_model_get_vocab(m);
    std::vector<llama_token> ids(256);
    int n=llama_tokenize(v,(const char *)raw.bytes,(int32_t)raw.length,ids.data(),ids.size(),true,false);
    if(n<=0 || n>256)return issue(@"输入限 256 个 Token");
    Recording r{};
    r.stream=stream;
    auto cp=llama_context_default_params();
    cp.n_threads=cp.n_threads_batch=4;
    cp.n_ctx=cp.n_batch=cp.n_ubatch=512;
    cp.cb_eval=record;cp.cb_eval_user_data=&r;
    std::unique_ptr<llama_context,decltype(&llama_free)> ctx(llama_init_from_model(m,cp),llama_free);
    if(!ctx)return issue(@"模型上下文创建失败");
    std::string pending;
    NSMutableString *generated=[NSMutableString string];
    auto path=[&](int i){return std::string(scratch)+"/"+std::to_string(i);};
    constexpr int limit=128;
    for(int i=0;i<limit;i++) @autoreleasepool {
        // Synchronous pipe writes apply backpressure. Limit outstanding scratch
        // files too, in case the pipe reader buffers ahead of the UI.
        if(stream && i>=2){
            auto prev=path(i-2);
            for(int waits=0;access(prev.c_str(),F_OK)==0;waits++){
                if(waits>=6000)return issue(@"等待上一步推理记录读取超时");
                usleep(10000);
            }
        }
        std::string file=stream ? path(i):(scratch ?: "");
        r.storage=scratch ? fopen(file.c_str(),"wbx"):nullptr;
        if(scratch && !r.storage)return issue(@"无法建立临时推理记录");
        auto result=frame(ctx.get(),v,r,ids.data(),n);
        if(r.storage){
            bool failed=ferror(r.storage);
            if(fclose(r.storage) || failed)result=issue(@"临时推理记录写入失败");
            r.storage=nullptr;
            if(result[@"error"])unlink(file.c_str());
        }
        if(!stream || result[@"error"])return result;
        llama_token chosen=[result[@"top"][0][@"id"] intValue];
        bool eos=llama_vocab_is_eog(v,chosen),last=eos || i+1==limit;
        if(!eos)pending+=pieceBytes(v,chosen);
        appendText(generated,pending,last);
        NSMutableDictionary *line=[result mutableCopy];
        line[@"generated"]=generated;
        line[@"generatedCount"]=@(i+(eos ? 0:1));
        if(last)line[@"finishReason"]=eos ? @"eos":@"limit";
        if(!emit(line)){unlink(file.c_str());return issue(@"无法输出推理记录");}
        if(last)break;
        ids[0]=chosen;
        n=1;
    }
    return nil;
}
static NSDictionary *trace(const char *path,const char *scratch,bool stream){
    struct stat st;
    if(stream && (!scratch || stat(scratch,&st) || !S_ISDIR(st.st_mode)))return issue(@"临时推理记录目录无效");
    char buf[32769];
    size_t len=fread(buf,1,sizeof(buf),stdin);
    if(!len || len>32768 || ferror(stdin))return issue(@"请输入 1 至 256 个 Token");
    NSData *input=[NSData dataWithBytesNoCopy:buf length:len freeWhenDone:NO];
    llama_backend_init();
    auto mp=llama_model_default_params();
    mp.n_gpu_layers=999;
    auto *m=llama_model_load_from_file(path,mp);
    NSDictionary *result=m ? decode(m,input,scratch,stream):issue(@"当前模型不支持推理或内存不足");
    if(m)llama_model_free(m);
    llama_backend_free();
    return result;
}
// A single edit always creates a new model. The original descriptor only ever
// has read access. Publish an independently verified sibling with RENAME_EXCL.
static volatile sig_atomic_t stopEdit=0;
static void stopEditSafely(int){stopEdit=1;}
static NSDictionary *editWeight(const char *source,const char *destination){
    NSString *out=str(destination);
    if(![out.pathExtension.lowercaseString isEqualToString:@"gguf"])return issue(@"请选择新的 .gguf 文件");
    struct stat before,other;
    if(!lstat(destination,&other) || errno!=ENOENT)return issue(@"不能覆盖已有文件，请换一个名称");
    std::unique_ptr<FILE,decltype(&fclose)> input(fopen(source,"rb"),fclose);
    if(!input || fstat(fileno(input.get()),&before) || !S_ISREG(before.st_mode) || before.st_size<24)
        return issue(@"无法打开模型文件");
    char buf[4097];
    size_t len=fread(buf,1,sizeof(buf),stdin);
    if(!len || len>=sizeof(buf) || ferror(stdin))return issue(@"缺少权重编辑参数");
    NSData *json=[NSData dataWithBytesNoCopy:buf length:len freeWhenDone:NO];
    id cmd=[NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    if(![cmd isKindOfClass:NSDictionary.class])return issue(@"需要权重编辑参数");
    NSString *name=cmd[@"tensor"];
    NSNumber *index=cmd[@"index"],*value=cmd[@"value"];
    auto number=[](id obj){
        return [obj isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)obj)!=CFBooleanGetTypeID();
    };
    if(![name isKindOfClass:NSString.class] || !name.length || !name.UTF8String ||
       strlen(name.UTF8String)!=[name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ||
       !number(index) || !number(value) || index.longLongValue<0 ||
       index.doubleValue!=index.longLongValue || !std::isfinite(value.floatValue))
        return issue(@"权重名称、索引或数值无效");
    std::unique_ptr<gguf_context,decltype(&gguf_free)> owner(gguf_init_from_file_ptr(input.get(),{true,nullptr}),gguf_free);
    auto *g=owner.get();
    if(!g)return issue(@"无法解析 GGUF");
    const auto id=gguf_find_tensor(g,name.UTF8String),count=gguf_get_n_tensors(g);
    if(id<0 || count>100000)return issue(@"未找到可编辑的权重");
    const uint64_t fileSize=before.st_size,base=gguf_get_data_offset(g);
    if(base>=fileSize)return issue(@"模型文件不完整");
    for(int64_t i=0;i<count;i++){
        auto at=gguf_get_tensor_offset(g,i),size=gguf_get_tensor_size(g,i);
        if(!size || at>fileSize-base || size>fileSize-base-at)return issue(@"模型文件不完整");
    }
    const auto type=gguf_get_tensor_type(g,id);
    const auto *tr=ggml_get_type_traits(type);
    if(!tr || tr->blck_size<1 || tr->blck_size>4096 || tr->type_size<1 || tr->type_size>4096 ||
       (type!=GGML_TYPE_F32 && (!tr->to_float || !tr->from_float_ref ||
                                ggml_quantize_requires_imatrix(type))))
        return issue(@"该权重编码不支持独立改值");
    const size_t n=tr->blck_size,length=tr->type_size;
    const uint64_t ix=index.unsignedLongLongValue,block=ix/n,slot=ix%n;
    if(gguf_get_tensor_ne(g,id)[0]%n || block>=gguf_get_tensor_size(g,id)/length)
        return issue(@"权重位置超出范围");
    const uint64_t address=base+gguf_get_tensor_offset(g,id)+block*length;
    alignas(64) unsigned char original[4096],encoded[4096]={},verified[4096];
    alignas(64) float old[4096],updated[4096];
    auto unpack=[&](const void *bytes,float *dst){
        if(type==GGML_TYPE_F32)memcpy(dst,bytes,sizeof(float));
        else tr->to_float(bytes,dst,n);
        return std::all_of(dst,dst+n,[](float x){return std::isfinite(x);});
    };
    int src=fileno(input.get());
    if(pread(src,original,length,address)!=(ssize_t)length || !unpack(original,old))
        return issue(@"权重块无法读取或包含非有限值");
    if(old[slot]==value.floatValue)return issue(@"数值未变更");
    std::copy_n(old,n,updated);
    updated[slot]=value.floatValue;
    if(type==GGML_TYPE_F32)memcpy(encoded,updated,sizeof(float));
    else {
        if(n>1 && fabsf(updated[slot])>65504)return issue(@"超出量化权重的数值范围");
        ggml_quantize_init(type);
        tr->from_float_ref(updated,encoded,n);
    }
    if(!unpack(encoded,updated))return issue(@"超出当前精度的数值范围");
    if(updated[slot]==old[slot])return issue(@"写回精度不足，目标权重未改变");

    NSString *dir=out.stringByDeletingLastPathComponent;
    std::string pattern=std::string(dir.length ? dir.fileSystemRepresentation:".")+"/.msm-weight.XXXXXX";
    if(stopEdit)return issue(@"已取消");
    if(!mkdtemp(pattern.data()))return issue(@"无法在目标目录建立副本");
    struct Stage {
        std::string dir,path;
        ~Stage(){unlink(path.c_str());rmdir(dir.c_str());}
    } stage{pattern,pattern+"/model.gguf"};
    auto temp=stage.path.c_str();
    bool cloned=fclonefileat(src,AT_FDCWD,temp,CLONE_NOOWNERCOPY)==0;
    if(!cloned && errno!=ENOTSUP && errno!=EXDEV && errno!=EINVAL)return issue(@"无法克隆模型，请检查目标位置与可用空间");
    if(cloned && chmod(temp,0600))return issue(@"无法修改副本权限");
    const int fd=open(temp,O_RDWR|O_NOFOLLOW|(cloned ? 0:O_CREAT|O_EXCL),0600);
    if(fd<0)return issue(@"无法建立模型副本");
    struct CloseFD{int fd;~CloseFD(){close(fd);}} closeFD{fd};
    if(!cloned){
        // Poll cancellation between chunks, including on another volume. The
        // unpublished temporary file is cleaned even if the UI closes.
        std::vector<unsigned char> chunk(1024*1024);
        for(off_t at=0;at<before.st_size;){
            if(stopEdit)return issue(@"已取消");
            const auto size=std::min<off_t>(chunk.size(),before.st_size-at);
            if(pread(src,chunk.data(),size,at)!=size || pwrite(fd,chunk.data(),size,at)!=size)
                return issue(@"复制失败，请检查目标位置与可用空间");
            at+=size;
        }
    }
    struct stat copy;
    if(fstat(fd,&copy) || copy.st_size!=before.st_size ||
       (copy.st_ino==before.st_ino && copy.st_dev==before.st_dev) ||
       pread(fd,verified,length,address)!=(ssize_t)length || memcmp(original,verified,length))
        return issue(@"模型副本校验失败");
    if(pwrite(fd,encoded,length,address)!=(ssize_t)length || fsync(fd) ||
       pread(fd,verified,length,address)!=(ssize_t)length || memcmp(verified,encoded,length) || !unpack(verified,updated))
        return issue(@"写回权重或读回校验失败");
    if(fstat(src,&other) || before.st_size!=other.st_size ||
       before.st_mtimespec.tv_sec!=other.st_mtimespec.tv_sec ||
       before.st_mtimespec.tv_nsec!=other.st_mtimespec.tv_nsec)
        return issue(@"原模型已变更，请重新打开");
    if(stopEdit)return issue(@"已取消");
    if(renamex_np(temp,destination,RENAME_EXCL))
        return issue(@"无法保存副本，请选择新的文件名");
    size_t changed=0;
    for(size_t i=0;i<n;i++)changed+=updated[i]!=old[i];
    return @{@"previous":@(old[slot]),@"actual":@(updated[slot]),@"type":str(ggml_type_name(type)).uppercaseString,
             @"blockSize":@(n),@"changed":@(changed),@"cloned":@(cloned)};
}

#include "ModelGradient.hpp"
#include "ModelRecovery.hpp"
int main(int argc,char **argv) {
    @autoreleasepool {
        if(argc==4 && !strcmp(argv[1],"gradient"))return modelGradient(argv[2],argv[3]);
        if(argc==4 && !strcmp(argv[1],"recovery"))return modelRecovery(argv[2],argv[3]);
        if(argc==4 && !strcmp(argv[1],"edit")){
            signal(SIGTERM,stopEditSafely);
            NSDictionary *result=editWeight(argv[2],argv[3]);
            if(!emit(result))return 2;
            return result[@"error"] ? 1:0;
        }
        bool stream=argc>=2 && !strcmp(argv[1],"stream"),single=argc>=2 && !strcmp(argv[1],"trace");
        if(!((argc==4 && (stream || single)) || (argc==3 &&
             (single || !strcmp(argv[1],"slice") || !strcmp(argv[1],"inspect") || !strcmp(argv[1],"peek"))))){
            if(stream)emit(issue(@"连续推理需要模型文件和临时目录"));
            else fprintf(stderr,"msm-model inspect|trace|peek|slice MODEL.gguf\nmsm-model stream MODEL.gguf SCRATCH_DIR\nmsm-model edit MODEL.gguf NEW.gguf\nmsm-model gradient|recovery MODEL.gguf RESULT\n");
            return 2;
        }
        NSDictionary *result=inspect(argv[2],!strcmp(argv[1],"slice") ? 2:!strcmp(argv[1],"peek"));
        if(!result[@"error"] && (stream || single))result=trace(argv[2],argc==4 ? argv[3]:nullptr,stream);
        if(result && !emit(result))return 2;
        return result[@"error"] ? 1:0;
    }
}
