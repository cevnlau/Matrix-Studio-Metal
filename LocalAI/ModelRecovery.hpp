#pragma once
// This file belongs to msm-model only. Aggregate constraints from the actual
// recorded edges. A candidate may read its consumers' observations and fixed
// operands, never its own snapshot or preview. Final mode additionally hides
// all intermediate activations and starts from the terminal log odds.
#include <Accelerate/Accelerate.h>
#include <array>
#include <map>
#include <set>
#include <stdexcept>

namespace msm_recovery {
using Floats = std::vector<float>;
using Dims = std::array<int,4>;
struct Failure { NSString *reason; };
static void require(bool ok,NSString *reason=@"推理记录结构无效") {
    if (!ok) throw Failure{reason};
}
static int64_t integer(id value,int64_t lo=0,int64_t hi=INT32_MAX) {
    require([value isKindOfClass:NSNumber.class]);
    int64_t n=[value longLongValue];
    require(n>=lo && n<=hi && [value doubleValue]==n);
    return n;
}
static std::string nameOf(id s) {
    require([s isKindOfClass:NSString.class] && [s UTF8String]);
    return [s UTF8String];
}
static std::string original(const std::string &s) {
    auto first=s.find('#'),last=s.rfind('#');
    if(first<last && s.find('#',first+1)==last) return s.substr(first+1,last-first-1);
    return s;
}
static std::vector<int> ints(id a,int limit=512) {
    if(!a)return {};
    require([a isKindOfClass:NSArray.class] && [a count]<=limit);
    std::vector<int> v;
    for(id obj in a)v.push_back((int)integer(obj,INT32_MIN));
    return v;
}
struct Tensor {
    std::string name,type;
    Dims dim={1,1,1,1};
    int64_t count=1,view=0;
    std::array<int64_t,4> stride={};
    int source=-1;
    Tensor(NSDictionary *d) {
        require([d isKindOfClass:NSDictionary.class]);
        name=nameOf(d[@"name"]); type=nameOf(d[@"type"]);
        auto shape=ints(d[@"dims"],4);
        require(!shape.empty());
        for(int i=0;i<shape.size();i++){
            require(shape[i]>0 && count<=(1LL<<42)/shape[i]);
            count*=shape[i];dim[i]=shape[i];
        }
        if(d[@"stride"]){
            NSArray *s=d[@"stride"];
            require([s isKindOfClass:NSArray.class] && s.count==4);
            for(int i=0;i<4;i++)stride[i]=integer(s[i],0,1LL<<44);
        }
        if(d[@"viewOffset"])view=integer(d[@"viewOffset"],0,1LL<<44);
    }
    bool dense() const {
        int64_t pitch=stride[0];
        if(pitch<=0 || pitch>8)return false;
        for(int i=0;i<4;i++){
            if(dim[i]>1 && pitch!=stride[i])return false;
            pitch*=dim[i];
        }
        return true;
    }
    int broadcast(int index,const Dims &to) const {
        int n=0,pitch=1;
        for(int j=0;j<4;j++){
            n+=pitch*(index%to[j]%dim[j]);
            index/=to[j]; pitch*=dim[j];
        }
        return n;
    }
};
struct Edge { int dest,port; };
struct Event {
    Tensor out;
    std::string op;
    std::vector<Tensor> inputs;
    std::vector<Edge> uses;
    std::vector<int> params,indices,positions,slots;
    const float *values=nullptr,*mask=nullptr;
    double eps=0;
    Event(NSDictionary *d):out(d[@"out"]),op(nameOf(d[@"op"])),
        params(ints(d[@"params"],32)),indices(ints(d[@"indices"])),
        positions(ints(d[@"positions"])),slots(ints(d[@"slots"])) {
        if(d[@"epsilon"]){
            require([d[@"epsilon"] isKindOfClass:NSNumber.class]);
            eps=[d[@"epsilon"] doubleValue];
        }
    }
    float param(size_t i) const {
        if(i>=params.size())return NAN;
        float v;memcpy(&v,&params[i],sizeof(v));return v;
    }
};

struct Weights {
    std::unique_ptr<FILE,decltype(&fclose)> file;
    std::unique_ptr<gguf_context,decltype(&gguf_free)> gg;
    std::map<std::string,int> ids;
    uint64_t base;
    Weights(const char *path):file(fopen(path,"rb"),fclose),gg(nullptr,gguf_free) {
        struct stat st;
        require(file && !fstat(fileno(file.get()),&st) && S_ISREG(st.st_mode) && st.st_size>=24,@"无法读取模型");
        gg.reset(gguf_init_from_file_ptr(file.get(),{true,nullptr}));
        auto g=gg.get();
        require(g && gguf_get_n_tensors(g)<=100000,@"模型目录无效");
        base=gguf_get_data_offset(g);
        require(base<(uint64_t)st.st_size);
        uint64_t bytes=(uint64_t)st.st_size-base;
        for(int i=0;i<gguf_get_n_tensors(g);i++){
            auto p=gguf_get_tensor_offset(g,i),n=gguf_get_tensor_size(g,i);
            require(p<=bytes && n<=bytes-p && n>0,@"模型数据不完整");
            ids[gguf_get_tensor_name(g,i)]=i;
        }
    }
    bool match(const Tensor &t)const{
        auto p=ids.find(original(t.name));
        if(p==ids.end() || t.source>=0)return false;
        const auto *ne=gguf_get_tensor_ne(gg.get(),p->second);
        return std::equal(t.dim.begin(),t.dim.end(),ne);
    }
    // Decode just the needed rows (including the selected MoE expert).
    bool read(const Tensor &t,int64_t row,int rows,Floats &out)const{
        int n=t.dim[0];
        if(!match(t) || row<0 || rows<=0 || row+rows>t.count/n || rows>33554432/n)return false;
        auto g=gg.get();auto i=ids.at(original(t.name));auto type=gguf_get_tensor_type(g,i);
        const auto tr=ggml_get_type_traits(type);
        if(!tr || tr->blck_size<1 || n%tr->blck_size || !tr->type_size ||
            (type!=GGML_TYPE_F32 && !tr->to_float))return false;
        size_t pitch=n/tr->blck_size*tr->type_size;
        if(!pitch || row+rows>gguf_get_tensor_size(g,i)/pitch)return false;
        uint64_t offset=base+gguf_get_tensor_offset(g,i)+row*pitch;
        out.resize(n*rows);
        std::vector<uint8_t> data;
        void *dst=out.data();
        if(type!=GGML_TYPE_F32){
            data.resize(rows*pitch);dst=data.data();
        }
        if(pread(fileno(file.get()),dst,rows*pitch,offset)!=(ssize_t)(rows*pitch))return false;
        if(!data.empty())tr->to_float(data.data(),out.data(),n*rows);
        return std::all_of(out.begin(),out.end(),[](float f){return std::isfinite(f);});
    }
};

static bool near(double a,double b,double tol=3e-5){
    return std::isfinite(a) && std::isfinite(b) && std::abs(a-b)<=tol*std::max({1.,std::abs(a),std::abs(b)});
}
// Every observation constrains this same source. An unsupported branch can
// never turn a non-unique candidate on another branch into a proof of ambiguity.
struct Result {
    Floats x;
    // Never average a conflict. Exact observations have priority over
    // RMS-derived values if they agree within the scale error tolerance.
    enum : uint8_t { regular, invalid, estimated };
    std::vector<uint8_t> state;
    bool completeSelection=true;
    explicit Result(int n):x(n,NAN),state(n,regular){}
    void reject(int i){state[i]=invalid;}
    void set(int i,double v,bool fromRMS=false){
        if(state[i]==invalid)return;
        if(!std::isfinite((float)v)){reject(i);return;}
        if(std::isfinite(x[i])){
            if(!near(x[i],v,fromRMS || state[i]==estimated ? 0.02:3e-5)){reject(i);return;}
            if(fromRMS && state[i]==regular)return;
        }
        x[i]=(float)v;
        state[i]=fromRMS ? estimated:regular;
    }
    void finish(){
        for(int i=0;i<x.size();i++){
            if(state[i]==invalid)x[i]=NAN;
            else if(completeSelection && std::isnan(x[i]))x[i]=INFINITY;
        }
    }
};
static bool cholesky(std::vector<double> &gram,int n,std::vector<double> &b,int rhs){
    char up='U';int info=0;
    double peak=0;
    for(int i=0;i<n;i++)peak=std::max(peak,gram[i*(n+1)]);
    if(!std::isfinite(peak) || peak<=0)return false;
    dpotrf_(&up,&n,gram.data(),&n,&info);
    if(info)return false;
    // Reject even a successful factorization near numerical rank deficiency.
    for(int i=0;i<n;i++)if(!(gram[i*(n+1)]>sqrt(peak)*1e-5))return false;
    dpotrs_(&up,&n,&rhs,gram.data(),&n,b.data(),&n,&info);
    return info==0 && std::all_of(b.begin(),b.end(),[](double x){return std::isfinite(x);});
}

struct Equation {
    const Tensor *weight;
    int64_t row;
    int rows;
    const float *y;
};
struct Solver {
    Weights weights;
    std::vector<Event> events;
    std::map<std::string,std::vector<Edge>> consumers;
    std::set<std::string> unsupported;
    std::vector<int> tokens;
    int vocab,target;
    bool finalMode,terminal;
    Floats odds;
    NSData *storage;
    Solver(const char *path,NSDictionary *input):weights(path){
        NSDictionary *run=input[@"run"];
        require([run isKindOfClass:NSDictionary.class] && [input[@"storage"] isKindOfClass:NSString.class]);
        std::string scope=nameOf(input[@"scope"] ?: @"next");
        require(scope=="next" || scope=="final");
        finalMode=scope=="final";
        vocab=(int)integer(run[@"vocabulary"],1,2097152);
        target=(int)integer(input[@"target"],0,vocab-1);
        require([run[@"tokens"] isKindOfClass:NSArray.class] && [run[@"tokens"] count]<=512);
        for(NSDictionary *t in run[@"tokens"]){
            require([t isKindOfClass:NSDictionary.class]);
            tokens.push_back((int)integer(t[@"id"],0,vocab-1));
        }
        NSArray *list=run[@"events"];
        require([list isKindOfClass:NSArray.class] && list.count>0 && list.count<=10000);
        storage=[NSData dataWithContentsOfFile:input[@"storage"] options:NSDataReadingMappedAlways error:nil];
        require(storage.length && storage.length<=1LL<<30,@"没有完整推理记录");
        require(!run[@"truncated"] || ([run[@"truncated"] isKindOfClass:NSNumber.class] &&
                ![run[@"truncated"] boolValue]),@"推理记录被截断");
        auto payload=[&](id offset,int64_t n){
            auto at=integer(offset,0,storage.length);
            require(at%4==0 && n<=((int64_t)storage.length-at)/4,@"推理记录范围无效");
            return (const float *)storage.bytes+at/4;
        };
        std::map<std::string,int> names;
        events.reserve(list.count);
        for(int i=0;i<list.count;i++){
            NSDictionary *d=list[i];require([d isKindOfClass:NSDictionary.class]);
            auto &e=events.emplace_back(d);
            auto src=ints(d[@"sources"],16);
            require([d[@"inputs"] isKindOfClass:NSArray.class] && [d[@"inputs"] count]==src.size());
            for(int j=0;j<src.size();j++){
                auto &t=e.inputs.emplace_back(d[@"inputs"][j]);
                require(src[j]>=-1 && src[j]<i);
                t.source=src[j];
                auto name=original(t.name);
                if(t.source<0 && t.name!=name && !weights.match(t)){
                    auto q=names.find(name);
                    if(q!=names.end() && q->second>=0 && events[q->second].out.dim==t.dim)t.source=q->second;
                }
                if(t.source>=0){
                    auto &s=events[t.source];require(s.out.dim==t.dim);
                    s.uses.push_back({i,j});
                }else if(weights.match(t))consumers[name].push_back({i,j});
            }
            if(!e.out.name.empty() && !names.emplace(e.out.name,i).second)names[e.out.name]=-1;
            if(d[@"offset"] && (!finalMode || i+1==list.count))e.values=payload(d[@"offset"],e.out.count);
            if(!finalMode && d[@"maskOffset"] && e.inputs.size()>=4)e.mask=payload(d[@"maskOffset"],e.inputs[3].count);
        }
        auto &last=events.back();
        terminal=![run[@"truncated"] boolValue] && last.out.count==vocab && last.values;
        if(finalMode){
            require(terminal,@"缺少完整词表分数");
            // log softmax(z)_i - log softmax(z)_t is z_i - z_t. Eliminate
            // the same unknown additive constant from every projection row.
            odds.resize(vocab);
            for(int i=0;i<vocab;i++){
                odds[i]=(float)(double(last.values[i])-last.values[target]);
                require(std::isfinite(odds[i]),@"输出分数包含非有限值");
            }
            last.values=nullptr;
        }
    }
    bool depends(int node,int source) const{
        if(node<source)return false;
        std::vector<bool> seen(node-source+1);
        std::vector<int> pending={node};
        while(!pending.empty()){
            int i=pending.back();pending.pop_back();
            if(i==source)return true;
            if(seen[i-source])continue;
            seen[i-source]=true;
            for(auto &t:events[i].inputs)if(t.source>=source)pending.push_back(t.source);
        }
        return false;
    }
    const float *fixed(const Tensor &t,int source,Floats &tmp)const{
        if(t.source>=0)return (source<0 || !depends(t.source,source)) ? events[t.source].values:nullptr;
        if(!weights.match(t) || t.count>4194304 || !weights.read(t,0,(int)t.count/t.dim[0],tmp))return nullptr;
        return tmp.data();
    }

    // Simultaneous A_j x = y_j systems, one RHS per token. Factor a bounded
    // subset of the equations, then check every row, including the withheld
    // vocabulary and every expert/branch. Gram accumulation is in Double.
    bool project(const std::vector<Equation> &eq,int n,int rhs,float *dst,int ref=-1){
        if(eq.empty() || n<=0 || n>8192 || rhs<1 || rhs>512)return false;
        int64_t total=0;
        for(auto &a:eq)total+=a.rows;
        if(total<=0 || total>4194304 || (ref>=0 && (eq.size()!=1 || ref>=total)))return false;
        int m=std::min<int64_t>(total,2*n);
        if((int64_t)n*m>16777216)return false;
        bool wide=m<n;
        int rank=std::min(m,n);
        std::vector<double> A(n*m),Y(m*rhs);
        Floats reference,temp;
        if(ref>=0 && !weights.read(*eq[0].weight,ref,1,reference))return false;
        int after=0;
        for(size_t j=0;j<eq.size() && after<m;j++){
            auto &a=eq[j];
            int rows=std::min(a.rows,m-after);
            if(!weights.read(*a.weight,a.row,rows,temp))return false;
            for(int i=0;i<rows;i++){
                for(int k=0;k<n;k++)
                    A[(after+i)*n+k]=double(temp[i*n+k])-(ref>=0 ? reference[k]:0);
                for(int c=0;c<rhs;c++)Y[c*m+after+i]=a.y[c*a.rows+i];
            }
            after+=rows;
        }
        std::vector<double> gram(rank*rank),B(rank*(rhs+wide)),X(n*(rhs+wide));
        cblas_dsyrk(CblasColMajor,CblasUpper,wide ? CblasTrans:CblasNoTrans,
                    rank,wide ? n:m,1,A.data(),n,0,gram.data(),rank);
        if(wide){
            // A real null direction, not just a dimension count. Coordinates
            // with negligible support in the witness remain undecided.
            std::copy(Y.begin(),Y.end(),B.begin());
            auto z=X.data()+rhs*n;
            for(int k=0;k<n;k++)z[k]=sin((k+1)*1.41521356237);
            cblas_dgemv(CblasColMajor,CblasTrans,n,m,-1,A.data(),n,z,1,0,B.data()+rhs*m,1);
        }else{
            cblas_dgemm(CblasColMajor,CblasNoTrans,CblasNoTrans,n,rhs,m,
                        1,A.data(),n,Y.data(),m,0,B.data(),n);
        }
        bool square=total==n;
        double norm=0;
        if(square){
            for(int j=0;j<n;j++){
                double s=0;
                for(int i=0;i<n;i++)s+=std::abs(gram[std::max(i,j)*n+std::min(i,j)]);
                norm=std::max(s,norm);
            }
        }
        if(!cholesky(gram,rank,B,rhs+wide))return false;
        if(square){
            // With no surplus observations a noisy backend can fit perfectly
            // even when the inferred vector is unstable. Bound this condition.
            double reciprocal=0;char up='U';int info=0;
            std::vector<double> work(3*n);std::vector<int> piv(n);
            dpocon_(&up,&n,gram.data(),&n,&norm,&reciprocal,work.data(),piv.data(),&info);
            if(info || !(reciprocal>1e-5))return false;
        }
        if(wide){
            cblas_dgemm(CblasColMajor,CblasNoTrans,CblasNoTrans,n,rhs+1,m,
                        1,A.data(),n,B.data(),m,1,X.data(),n);
        }else X.swap(B);
        for(double &v:X){
            if(!std::isfinite((float)v))return false;
            if(!wide)v=(float)v;
        }
        std::vector<double> loss(rhs+wide),energy(rhs+wide),estimate;
        const int chunk=std::min(4096,4194304/n);
        // Keep the held-out, quantized weight reads bounded even for a large
        // vocabulary. Use the unshifted rows here for ordinary local mode.
        int consumed=0;
        for(auto &a:eq){
            for(int start=0;start<a.rows;){
                int rows=std::min(chunk,a.rows-start);
                bool reused=consumed<m;
                if(reused)rows=std::min(rows,m-consumed);
                else{
                    if(!weights.read(*a.weight,a.row+start,rows,temp))return false;
                    A.resize(rows*n);
                    for(int i=0;i<rows*n;i++)A[i]=double(temp[i])-(ref>=0 ? reference[i%n]:0);
                }
                estimate.resize(rows*(rhs+wide));
                cblas_dgemm(CblasColMajor,CblasTrans,CblasNoTrans,rows,rhs+wide,n,
                    1,A.data()+(reused ? consumed*n:0),n,X.data(),n,0,estimate.data(),rows);
                for(int j=0;j<rhs+wide;j++){
                    for(int i=0;i<rows;i++){
                        double exact=j==rhs ? 0:a.y[j*a.rows+start+i];
                        double err=estimate[j*rows+i]-exact;
                        loss[j]+=err*err;energy[j]+=exact*exact;
                    }
                }
                start+=rows;consumed+=rows;
            }
        }
        if(wide && !(loss[rhs]<=1e-16*m))return false;
        bool solved=false;
        for(int c=0;c<rhs;c++){
            // A solution must reproduce the recorded backend outputs, not
            // simply the reduced normal equations.
            if(!(loss[c]<=1e-9*energy[c]+1e-15*total))continue;
            solved=true;
            for(int k=0;k<n;k++){
                if(!wide)dst[c*n+k]=X[c*n+k];
                else if(std::abs(X[rhs*n+k])>1e-6)dst[c*n+k]=INFINITY;
            }
        }
        return solved;
    }
    bool matrices(int source,Result &r){
        auto &s=events[source];
        int n=s.out.dim[0],rhs=(int)(s.out.count/n);
        auto moe=events[s.uses[0].dest].op=="MUL_MAT_ID";
        for(auto u:s.uses){
            auto &e=events[u.dest];
            if(!e.values || u.port!=1 || e.op!=(moe ? "MUL_MAT_ID":"MUL_MAT") ||
               e.inputs.size()!=(moe ? 3:2) || !weights.match(e.inputs[0]))return false;
            auto &w=e.inputs[0];
            if(w.dim[0]!=n || w.dim[1]!=e.out.dim[0] || w.dim[3]!=1)return false;
            if(!moe && (w.dim[2]!=1 || e.out.count!=int64_t(w.dim[1])*rhs))return false;
        }
        std::vector<Equation> eq;
        if(!moe){
            for(auto u:s.uses){
                auto &e=events[u.dest];
                eq.push_back({&e.inputs[0],0,e.out.dim[0],e.values});
            }
            return project(eq,n,rhs,r.x.data());
        }
        // A broadcast MoE input is shared by the experts chosen for this
        // token. A distinct input per expert is an independent system.
        int lanes=s.out.dim[1],steps=s.out.dim[2];
        if(s.out.dim[3]!=1 || steps>512 || lanes>256)return false;
        bool all=true;
        for(int t=0;t<steps;t++)for(int lane=0;lane<lanes;lane++){
            eq.clear();
            for(auto u:s.uses){
                auto &e=events[u.dest];auto &w=e.inputs[0];auto &ids=e.inputs[2];
                int k=e.out.dim[1],rows=w.dim[1];
                if(ids.source<0 || depends(ids.source,source) || !events[ids.source].values ||
                   e.out.dim[2]!=steps || e.out.dim[3]!=1 || k>256 || k%lanes ||
                   ids.dim[0]!=k || ids.count!=k*steps)return false;
                for(int j=lane;j<k;j+=lanes){
                    int slot=t*k+j;
                    double id=events[ids.source].values[slot];
                    if(!(id>=0 && id<w.dim[2] && id==floor(id)))return false;
                    eq.push_back({&w,int64_t(id)*rows,rows,e.values+slot*rows});
                }
            }
            if(!project(eq,n,1,r.x.data()+(t*lanes+lane)*n))all=false;
        }
        return all;
    }

    bool view(Result &r,const Tensor &t,const Event &e){
        auto &o=e.out;
        if(!e.values || t.type!=o.type)return false;
        if(e.op=="RESHAPE" || e.op=="DUP" || e.op=="CONT"){
            if(t.count!=o.count)return false;
            for(int i=0;i<t.count;i++)r.set(i,e.values[i]);
            return true;
        }
        if(!t.dense() || t.stride[0]<1 || !o.stride[0] || t.view>o.view)return false;
        int64_t first=o.view-t.view,last=first;
        for(int j=0;j<4;j++){
            if(o.stride[j]%t.stride[0] || o.stride[j]>INT32_MAX)return false;
            last+=(o.dim[j]-1)*o.stride[j];
        }
        if(first%t.stride[0] || last/t.stride[0]>=t.count)return false;
        for(int i=0;i<o.count;i++){
            int64_t address=first;
            int v=i;
            for(int j=0;j<4;j++){
                address+=v%o.dim[j]*o.stride[j];v/=o.dim[j];
            }
            r.set((int)(address/t.stride[0]),e.values[i]);
        }
        return true;
    }
    bool rows(Result &r,int source,const Event &e,int port){
        if(!e.values || e.inputs.size()!=2)return false;
        auto &a=e.inputs[0];auto &b=e.inputs[1];
        int n=a.dim[0],m=a.dim[1],k=b.dim[0];
        if(e.out.dim[0]!=n || e.out.dim[1]!=k || e.out.count/n!=b.count ||
            a.dim[2]!=b.dim[1] || a.dim[3]!=b.dim[2] || b.dim[3]!=1)return false;
        Floats tmp;
        if(port==0){
            const float *ids=fixed(b,source,tmp);
            if(!ids && b.source<0 && e.indices.size()==b.count){
                tmp.assign(e.indices.begin(),e.indices.end());ids=tmp.data();
            }
            if(!ids)return false;
            for(int j=0;j<b.count;j++){
                double id=ids[j];
                if(!(id>=0 && id<m && id==floor(id)))return false;
                int row=j/k*m+(int)id;
                for(int i=0;i<n;i++)r.set(row*n+i,e.values[j*n+i]);
            }
        }else{
            const float *table=fixed(a,source,tmp);
            if(!table || a.count>33554432/k)return false;
            for(int j=0;j<b.count;j++){
                int match=-1;
                for(int row=0;row<m;row++){
                    auto v=table+(j/k*m+row)*n;
                    if(!std::equal(v,v+n,e.values+j*n))continue;
                    if(match>=0){match=-2;break;}
                    match=row;
                }
                if(match>=0)r.set(j,match);
                else if(match==-1)r.reject(j);
            }
        }
        return true;
    }
    bool rms(Result &r,const Event &e){
        int n=e.out.dim[0];
        if(!e.values || e.out.count!=r.x.size() || !(e.eps>0) || e.inputs[0].dim!=e.out.dim)return false;
        bool ok=true;
        for(int at=0;at<e.out.count;at+=n){
            double sum=0;
            for(int i=0;i<n;i++)sum+=double(e.values[at+i])*e.values[at+i];
            double gap=1-sum/n;
            // When 1-E[y^2] approaches the rounding error, scale is lost.
            // Error amplified from a previous solve is larger in final mode.
            if(!(gap>(finalMode ? 3e-5:1e-5))){ok=false;continue;}
            double scale=sqrt(e.eps/gap),check=0;
            for(int i=0;i<n;i++){
                float x=scale*e.values[at+i];
                check+=double(x)*x;
            }
            double den=sqrt(check/n+e.eps);
            for(int i=0;i<n;i++){
                float x=scale*e.values[at+i];
                if(near(x/den,e.values[at+i],1e-6))r.set(at+i,x,true);
                else ok=false;
            }
        }
        return ok;
    }
    bool rope(Result &r,const Event &e,int source){
        int n=e.out.dim[0],heads=e.out.dim[1],steps=e.out.dim[2];
        if(!e.values || e.inputs.empty() || e.inputs[0].dim!=e.out.dim ||
           e.params.size()<9 || e.positions.size()!=steps || e.out.dim[3]!=1 ||
           e.inputs.size()<2 || e.inputs.size()>3)return false;
        int d=e.params[1],mode=e.params[2];
        double base=e.param(5),scale=e.param(6),gain=e.param(8);
        if(!(base>0 && scale>0 && gain>0 && d>0 && d<=n && d%2==0 &&
             e.param(7)==0 && (mode==0 || mode==2)))return false;
        Floats tmp;
        const float *freq=nullptr;
        if(e.inputs.size()==3){
            freq=fixed(e.inputs[2],source,tmp);
            if(!freq || e.inputs[2].count<d/2)return false;
        }
        for(int t=0;t<steps;t++){
            for(int i=0;i<d/2;i++){
                double theta=e.positions[t]*scale*pow(base,-2.*i/d)/(freq ? freq[i]:1);
                double c=cos(theta),s=sin(theta);
                if(!std::isfinite(theta))return false;
                for(int h=0;h<heads;h++){
                    int a=(t*heads+h)*n+(mode==2 ? i:i*2),b=a+(mode==2 ? d/2:1);
                    double u=e.values[a],v=e.values[b];
                    float x=(u*c+v*s)/gain,y=(v*c-u*s)/gain;
                    if(!near(gain*(x*c-y*s),u) || !near(gain*(x*s+y*c),v))continue;
                    r.set(a,x);r.set(b,y);
                }
            }
            for(int h=0;h<heads;h++)for(int j=d;j<n;j++){
                int i=(t*heads+h)*n+j;r.set(i,e.values[i]);
            }
        }
        return true;
    }

    static double silu(double x){return x/(1+exp(-x));}
    static void gate(Result &r,int index,double output,double factor,bool only){
        if(factor==0){
            if(only && output==0)r.x[index]=INFINITY;
            return;
        }
        double z=output/factor;
        // SiLU has two preimages strictly between its minimum and zero.
        // Avoid classifying the rounded turning point or underflow as a root.
        if(z<0){
            if(only && z>-0.2784645427610738+2e-7)r.x[index]=INFINITY;
        }else if(z>0 && std::isfinite(z)){
            double x=z<1 ? 2*z:z;
            for(int j=0;j<6;j++){
                double p=1/(1+exp(-x));
                x-=(x*p-z)/(p*(1+x*(1-p)));
            }
            if(near(factor*silu((float)x),output,1e-6))r.set(index,x);
        }else if(z==0)r.set(index,0);
    }
    bool element(Result &r,const Event &e,int port,int source,bool only){
        if(!e.values || e.inputs.size()!=2 || port>1)return false;
        auto &t=e.inputs[port];auto &b=e.inputs[1-port];
        if(t.count!=r.x.size() || b.count>INT32_MAX || e.out.count>INT32_MAX)return false;
        for(int j=0;j<4;j++)
            if(e.out.dim[j]%t.dim[j] || e.out.dim[j]%b.dim[j])return false;
        Floats tmp;
        bool same=source>=0 && b.source==source;
        auto other=same ? nullptr:fixed(b,source,tmp);
        // For p / clamp(sum(p)), the sum is itself a *direct* observation.
        // Re-evaluate the clamp from that sum instead of reading a dependent
        // branch as though it were an independently known denominator.
        if(!other && e.op=="DIV" && port==0 && b.source>=0 && source>=0){
            auto &clamp=events[b.source];
            if(clamp.op=="CLAMP" && clamp.inputs.size()==1 && clamp.inputs[0].source>=0 &&
               clamp.inputs[0].count==b.count && clamp.param(0)<=clamp.param(1)){
                auto &sum=events[clamp.inputs[0].source];
                if(sum.op=="SUM_ROWS" && sum.inputs.size()==1 && sum.inputs[0].source==source && sum.values){
                    tmp.resize(b.count);
                    for(int i=0;i<b.count;i++)tmp[i]=std::clamp(sum.values[i],clamp.param(0),clamp.param(1));
                    other=tmp.data();
                }
            }
        }
        if(!other && !(same && e.op=="ADD"))return false;
        bool swiglu=e.op=="SWIGLU",add=e.op=="ADD",sub=e.op=="SUB",div=e.op=="DIV";
        if(swiglu && (t.dim!=e.out.dim || b.dim!=e.out.dim || (e.params.size()>=2 && e.params[1]!=0)))return false;
        if(!swiglu && !add && !sub && !div && e.op!="MUL")return false;
        std::vector<uint8_t> flat(t.count,0);
        for(int i=0;i<e.out.count;i++){
            int ix=t.dim==e.out.dim ? i:t.broadcast(i,e.out.dim);
            double y=e.values[i],v=same ? 0:other[b.dim==e.out.dim ? i:b.broadcast(i,e.out.dim)];
            if(!std::isfinite(y) || !std::isfinite(v)){r.reject(ix);continue;}
            if(same){r.set(ix,0.5*y);continue;}
            if(add){r.set(ix,y-v);continue;}
            if(sub){r.set(ix,port ? v-y:y+v);continue;}
            if(div && !port){
                if(v && near((float)(y*v)/v,y))r.set(ix,y*v);
                continue;
            }
            if(swiglu && !port){gate(r,ix,y,v,only);continue;}
            if(swiglu)v=silu(v);
            double den=div ? y:v,num=div ? v:y;
            if(den!=0){
                float x=num/den;
                if(near(div ? v/x:v*x,y,1e-6))r.set(ix,x);
                else r.reject(ix);
            }else if(num==0)flat[ix]=1;
            else r.reject(ix);
        }
        if(only)for(int i=0;i<t.count;i++)if(flat[i] && std::isnan(r.x[i]))r.x[i]=INFINITY;
        return true;
    }
    bool solveEdge(int source,Edge u,Result &r,bool only){
        auto &e=events[u.dest];
        auto &t=e.inputs[u.port];
        auto &op=e.op;
        if(op=="RESHAPE" || op=="VIEW" || op=="DUP" || op=="PERMUTE" || op=="CONT" || op=="TRANSPOSE")
            return !u.port && view(r,t,e);
        if(op=="GET_ROWS")return rows(r,source,e,u.port);
        if(op=="RMS_NORM")return !u.port && rms(r,e);
        if(op=="ROPE")return !u.port && rope(r,e,source);
        if(op=="SOFT_MAX" && only && e.values && e.out.dim==t.dim && !u.port){
            std::fill(r.x.begin(),r.x.end(),INFINITY);return true;
        }
        if(op=="FLASH_ATTN_EXT" && only && e.values && !u.port && e.mask && e.inputs.size()==4){
            // When exactly one key is unmasked, the attention weight is one
            // irrespective of every query coordinate.
            auto &mask=e.inputs[3];
            if(mask.dim[1]!=t.dim[1] || mask.dim[2]!=1 || mask.dim[3]!=1 || t.dim[3]!=1)return false;
            int n=t.dim[0],k=mask.dim[0];
            for(int j=0;j<t.dim[1];j++){
                int valid=0;
                for(int l=0;l<k;l++){
                    auto v=e.mask[j*k+l];
                    if(std::isfinite(v))valid++;
                    else if(v!=-INFINITY)return false;
                }
                if(valid==1)for(int h=0;h<t.dim[2];h++)
                    std::fill_n(r.x.data()+(h*t.dim[1]+j)*n,n,INFINITY);
            }
            return false;
        }
        if(op=="SET_ROWS" && u.port==0 && only && t.type=="f32" && e.out.type=="f16" &&
           !e.slots.empty() && e.slots.size()==t.count/t.dim[0]){
            // Every finite binary16 bin contains multiple binary32 values.
            // No KV contents are sampled to prove this loss of precision.
            std::fill(r.x.begin(),r.x.end(),INFINITY);return true;
        }
        if(!e.values)return false;
        if(op=="SUM_ROWS" && !u.port && t.count/t.dim[0]==e.out.count){
            if(t.dim[0]==1)for(int i=0;i<t.count;i++)r.set(i,e.values[i]);
            else if(only)std::fill(r.x.begin(),r.x.end(),INFINITY);
            return true;
        }
        if(op=="ARGSORT" && !u.port){
            if(only)std::fill(r.x.begin(),r.x.end(),INFINITY);
            return true;
        }
        if(e.out.count==t.count && !u.port && (op=="CLAMP" || op=="SCALE" || op=="SILU")){
            double a=e.param(0),b=e.param(1);
            if(op=="CLAMP" && !(a<=b))return false;
            for(int i=0;i<t.count;i++){
                double y=e.values[i];
                if(op=="CLAMP"){
                    if(y>a && y<b)r.set(i,y);
                    else if(only && (y==a || y==b))r.x[i]=INFINITY;
                }else if(op=="SCALE"){
                    if(a==0 && b==y && only)r.x[i]=INFINITY;
                    else if(a!=0)r.set(i,(y-b)/a);
                }else gate(r,i,y,1,only);
            }
            return true;
        }
        return element(r,e,u.port,source,only);
    }
    Floats local(int source){
        auto &s=events[source];
        Result r((int)s.out.count);
        if(s.uses.empty()){
            if(source+1==events.size() && terminal)std::fill(r.x.begin(),r.x.end(),INFINITY);
            return std::move(r.x);
        }
        auto matrix=[&](Edge u){auto &op=events[u.dest].op;return op=="MUL_MAT" || op=="MUL_MAT_ID";};
        if(std::all_of(s.uses.begin(),s.uses.end(),matrix)){
            if(!matrices(source,r))unsupported.insert(events[s.uses.front().dest].op);
            return std::move(r.x);
        }
        for(auto u:s.uses){
            auto &e=events[u.dest];
            bool selection=e.op=="VIEW" || e.op=="GET_ROWS" || e.op=="PERMUTE" || e.op=="RESHAPE";
            if(!selection || (e.op=="GET_ROWS" && u.port))r.completeSelection=false;
            if(!solveEdge(source,u,r,s.uses.size()==1)){
                r.completeSelection=false;
                if(!matrix(u) && e.op!="ADD")unsupported.insert(e.op);
            }
        }
        r.finish();
        return std::move(r.x);
    }
    // Prove that each coefficient of W in W X can vary. Two disjoint
    // full-rank subsets of X's features suffice: changing any feature can be
    // offset by features in the other subset. No weight values are read.
    bool freeCoefficients(int n,const std::vector<const float *> &xs){
        int k=(int)xs.size();
        if(!k)return true;
        if(k>n/2 || k>512 || int64_t(k)*k*n>200000000)return false;
        for(int phase=0;phase<2;phase++){
            std::vector<double> gram(k*k),rhs(k);
            for(int i=0;i<k;i++)for(int j=i;j<k;j++){
                double sum=0;
                for(int l=phase;l<n;l+=2)sum+=double(xs[i][l])*xs[j][l];
                gram[j*k+i]=sum;
            }
            if(!cholesky(gram,k,rhs,1))return false;
        }
        return true;
    }
    static NSNumber *write(FILE *f,const Floats &values){
        auto at=ftello(f);
        require(at>=0 && at<=1LL<<31 && fwrite(values.data(),4,values.size(),f)==values.size(),@"反推报告写入失败");
        return @(at);
    }
    NSDictionary *weightReport(FILE *file,const std::vector<Edge> &uses){
        auto &w=events[uses.front().dest].inputs[uses.front().port];
        int n=w.dim[0];
        if(uses.size()==1 && events[uses.front().dest].op=="MUL"){
            if(w.count>4194304)return nil;
            Result r((int)w.count);
            auto u=uses[0];
            if(!element(r,events[u.dest],u.port,-1,true))return nil;
            r.completeSelection=false;r.finish();
            return @{@"mode":@"dense",@"offset":write(file,r.x)};
        }
        std::map<int,const float *> rows;
        std::map<int,std::vector<const float *>> systems;
        for(auto u:uses){
            auto &e=events[u.dest];
            if(u.port || e.inputs.size()<2)return nil;
            auto &other=e.inputs[1];
            if(e.op=="GET_ROWS"){
                // The uninitialized mixed-input path has no downstream user
                // for plain-text inference. It supplies no index observation.
                if(original(other.name)=="inp_mixed_tokens" && e.uses.size()==1 &&
                   events[e.uses[0].dest].op=="SET_ROWS" && events[e.uses[0].dest].uses.empty())continue;
                auto &idx=original(other.name)=="inp_tokens" ? tokens:e.indices;
                if(!e.values || w.dim[2]!=1 || w.dim[3]!=1 || idx.empty() ||
                   e.out.count!=int64_t(idx.size())*n || e.out.dim[0]!=n)return nil;
                for(int j=0;j<idx.size();j++){
                    if(idx[j]<0 || idx[j]>=w.dim[1])return nil;
                    auto p=e.values+j*n;
                    auto &prior=rows[idx[j]];
                    if(prior && !std::equal(p,p+n,prior))return nil;
                    prior=p;
                }
            }else if(e.op=="MUL_MAT" || e.op=="MUL_MAT_ID"){
                if(other.source<0 || other.dim[0]!=n || !events[other.source].values || other.dim[3]!=1 ||
                   w.dim[3]!=1 || e.out.dim[0]!=w.dim[1] || !e.values)return nil;
                auto x=events[other.source].values;
                if(e.op=="MUL_MAT"){
                    if(w.dim[2]!=1 || other.count/n>512 || e.out.count/w.dim[1]!=other.count/n)return nil;
                    for(int j=0;j<other.count/n;j++)systems[0].push_back(x+j*n);
                }else{
                    if(e.inputs.size()!=3 || e.inputs[2].source<0)return nil;
                    auto &idx=events[e.inputs[2].source];
                    int k=e.out.dim[1],lanes=other.dim[1];
                    if(!idx.values || idx.out.count>131072 || k%lanes || idx.out.count!=int64_t(k)*other.dim[2] ||
                       idx.out.count!=e.out.count/w.dim[1])return nil;
                    for(int j=0;j<idx.out.count;j++){
                        double id=idx.values[j];
                        if(!(id>=0 && id<w.dim[2] && id==floor(id)))return nil;
                        systems[(int)id].push_back(x+((j/k)*lanes+j%lanes)*n);
                    }
                }
            }else return nil;
        }
        if(rows.empty() && systems.empty())return nil;
        for(auto &p:systems)if(!freeCoefficients(n,p.second))return nil;
        if(rows.empty())return @{@"mode":@"multiple"};
        NSMutableArray *keys=[NSMutableArray array];
        Floats data;
        for(auto &p:rows){
            [keys addObject:@(p.first)];
            data.insert(data.end(),p.second,p.second+n);
        }
        return @{@"mode":@"rows",@"rows":keys,@"offset":write(file,data)};
    }
    void final(FILE *file,NSMutableArray *offsets){
        int index=(int)events.size()-1;
        auto &last=events[index];
        offsets[index]=write(file,Floats(vocab,INFINITY));
        if(last.op!="MUL_MAT" || last.inputs.size()!=2 || !weights.match(last.inputs[0]) ||
           last.inputs[1].source<0 || last.inputs[0].dim[1]!=vocab ||
           last.inputs[1].count!=last.inputs[0].dim[0]){
            unsupported.insert(last.op);return;
        }
        int n=last.inputs[0].dim[0];
        if(n>8192){unsupported.insert(last.op);return;}
        Floats v(n,NAN);
        if(!project({{&last.inputs[0],0,vocab,odds.data()}},n,1,v.data(),target)){
            unsupported.insert(last.op);return;
        }
        index=last.inputs[1].source;
        while(index>=0){
            if(!std::all_of(v.begin(),v.end(),[](float x){return std::isfinite(x);}))break;
            offsets[index]=write(file,v);
            auto &e=events[index];
            int port=-1;
            for(int j=0;j<e.inputs.size();j++)if(e.inputs[j].source>=0){
                if(port>=0){unsupported.insert(e.op);return;}
                port=j;
            }
            if(port<0)return;
            auto src=e.inputs[port].source;
            if(events[src].out.count>4194304){unsupported.insert(e.op);return;}
            Result r((int)events[src].out.count);
            r.completeSelection=false;
            // Only the just-reconstructed observation is visible here.
            e.values=v.data();
            bool ok=solveEdge(src,{index,port},r,true);
            e.values=nullptr;
            if(!ok){unsupported.insert(e.op);return;}
            r.finish();
            if(!std::all_of(r.x.begin(),r.x.end(),[](float x){return std::isfinite(x);})){
                unsupported.insert(e.op);return;
            }
            index=src;v=std::move(r.x);
        }
    }
    // Input IDs are unknown here. Search the actual embedding dictionary
    // for the observed value vector, including tied vocabularies. Inspect
    // every row; only an exact unique match identifies a token.
    NSNumber *prompt(FILE *file){
        const Event *lookup=nullptr;
        for(auto &e:events)for(auto &t:e.inputs)if(t.source<0 && original(t.name)=="inp_tokens"){
            if(lookup || !e.values || e.inputs.size()!=2 || e.op!="GET_ROWS" || &t!=&e.inputs[1] ||
               t.count!=tokens.size() || !weights.match(e.inputs[0]))return nil;
            lookup=&e;
        }
        if(!lookup || tokens.empty())return nil;
        auto &w=lookup->inputs[0];
        int n=w.dim[0];
        if(w.dim[1]!=vocab || w.dim[2]!=1 || w.dim[3]!=1 || n>16384 ||
           lookup->out.dim[0]!=n || lookup->out.count/n!=tokens.size())return nil;
        Floats found(tokens.size(),NAN),block;
        std::multimap<float,int> first;
        for(int j=0;j<tokens.size();j++){
            float v=lookup->values[j*n];
            if(std::isfinite(v))first.emplace(v,j);
        }
        for(int start=0;start<vocab;){
            int len=std::min(1048576/n,vocab-start);
            if(!weights.read(w,start,len,block))return nil;
            for(int j=0;j<len;j++){
                const float *p=block.data()+j*n;
                auto group=first.equal_range(*p);
                for(auto it=group.first;it!=group.second;it++){
                    int k=it->second;
                    if(std::equal(p,p+n,lookup->values+k*n))found[k]=std::isnan(found[k]) ? (start+j):INFINITY;
                }
            }
            start+=len;
        }
        return write(file,found);
    }
    NSDictionary *report(FILE *file){
        NSMutableArray *offsets=[NSMutableArray arrayWithCapacity:events.size()];
        for(size_t i=0;i<events.size();i++)[offsets addObject:@(-1)];
        NSMutableDictionary *parameters=[NSMutableDictionary dictionary];
        if(finalMode)final(file,offsets);
        else{
            for(int i=0;i<events.size();i++)@autoreleasepool{
                auto &s=events[i];
                if(!s.values || s.out.count>33554432)continue;
                offsets[i]=write(file,local(i));
            }
            for(auto &p:consumers)@autoreleasepool{
                auto item=weightReport(file,p.second);
                if(item)parameters[str(p.first.c_str())]=item;
            }
        }
        NSMutableArray *ops=[NSMutableArray array];
        for(auto &op:unsupported)[ops addObject:str(op.c_str())];
        NSNumber *promptOffset=finalMode ? nil:prompt(file);
        return @{@"offsets":offsets,@"unsupported":ops,@"weights":parameters,
                 @"promptOffset":promptOffset ?: @(-1)};
    }
};
}

static int modelRecovery(const char *modelPath,const char *reportPath){
    using namespace msm_recovery;
    bool created=false;
    @try{
    try{
        NSMutableData *data=[NSMutableData data];
        unsigned char chunk[65536];
        for(;;){
            auto n=fread(chunk,1,sizeof(chunk),stdin);
            require(data.length+n<=64*1024*1024 && !ferror(stdin),@"反推参数读取失败");
            [data appendBytes:chunk length:n];
            if(n<sizeof(chunk))break;
        }
        require(data.length>0 && data.length<=64*1024*1024,@"反推参数大小无效");
        id request=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        require([request isKindOfClass:NSDictionary.class],@"反推需要运行记录");
        Solver solver(modelPath,request);
        int fd=open(reportPath,O_CREAT|O_EXCL|O_NOFOLLOW|O_WRONLY,0600);
        require(fd>=0,@"无法新建反推报告");
        created=true;
        std::unique_ptr<FILE,decltype(&fclose)> file(fdopen(fd,"wb"),fclose);
        if(!file){close(fd);throw Failure{@"无法打开反推报告"};}
        auto result=solver.report(file.get());
        require(!fclose(file.release()),@"反推报告写入失败");
        require(emit(result),@"无法输出反推报告");
        return 0;
    }catch(const Failure &err){emit(issue(err.reason));}
    catch(...){emit(issue(@"反推失败，请检查记录与可用内存"));}
    }@catch(NSException *e){emit(issue(@"反推参数无效"));}
    if(created)unlink(reportPath);
    return 1;
}

