// Adjoint of one captured decoder invocation. All written offsets are byte
// offsets of packed Float32 tensors in GGML order, including strided views.
// We differentiate the continuous, dequantized operators at the recorded
// forward values. No GGUF bytes are writable, and no optimizer is run.
#pragma once
#include <Accelerate/Accelerate.h>
#include <sys/mman.h>
#include <array>
#include <map>
#include <stdexcept>
#include <limits>

namespace msmgrad {
using Dims=std::array<size_t,4>;
static constexpr size_t byteLimit=1ULL<<30;
static constexpr size_t maxElements=byteLimit/sizeof(float);

struct Mapping {
    std::unique_ptr<FILE,decltype(&fclose)> file{nullptr,fclose};
    void *data=MAP_FAILED;
    size_t size=0;
    struct stat info{};
    bool load(const char *path,bool scratch){
        file.reset(fopen(path,"rb"));
        if(!file || fstat(fileno(file.get()),&info)!=0 || !S_ISREG(info.st_mode) ||
           info.st_size<=0 || (scratch && (info.st_size>byteLimit || info.st_size%4)))return false;
        size=info.st_size;
        data=mmap(nullptr,size,PROT_READ,MAP_PRIVATE,fileno(file.get()),0);
        return data!=MAP_FAILED;
    }
    bool unchanged()const{
        struct stat now{};
        return !fstat(fileno(file.get()),&now) && now.st_size==info.st_size &&
            now.st_mtimespec.tv_sec==info.st_mtimespec.tv_sec &&
            now.st_mtimespec.tv_nsec==info.st_mtimespec.tv_nsec;
    }
    ~Mapping(){if(data!=MAP_FAILED)munmap(data,size);}
};

static int source(NSDictionary *e,int index){
    NSArray *sources=e[@"sources"];
    return index>=0 && index<sources.count ? [sources[index] intValue]:-1;
}
static Dims axes(NSDictionary *tensor){
    NSArray *a=tensor[@"dims"];
    Dims d={1,1,1,1};
    if(![a isKindOfClass:NSArray.class] || !a.count || a.count>4)throw std::invalid_argument("rank");
    size_t n=1;
    for(int i=0;i<a.count;i++){
        if(![a[i] isKindOfClass:NSNumber.class])throw std::invalid_argument("shape");
        size_t v=[a[i] unsignedLongLongValue];
        if(!v || v>maxElements || v>(1ULL<<42)/n)throw std::invalid_argument("shape");
        d[i]=v;n*=v;
    }
    return d;
}
static size_t volume(const Dims &d){return d[0]*d[1]*d[2]*d[3];}
static float parameter(NSDictionary *event,int index){
    NSArray *params=event[@"params"];
    if(index<0 || index>=params.count)return NAN;
    int32_t word=[params[index] intValue];float result;
    memcpy(&result,&word,sizeof(float));return result;
}
static NSString *baseName(NSString *name){
    NSArray *parts=[name componentsSeparatedByString:@"#"];
    return parts.count==3 ? parts[1]:name;
}

// Only materialize a small strip of a matrix at once. In routed layers,
// touch only the experts selected in this forward pass.
struct Matrix {
    const unsigned char *bytes=nullptr;
    size_t pitch=0;
    Dims shape{};
    const ggml_type_traits *traits=nullptr;
    void decode(size_t row,size_t rows,float *to)const{
        if(traits)traits->to_float(bytes+row*pitch,to,shape[0]*rows);
        else memcpy(to,bytes+row*pitch,pitch*rows);
    }
};
struct Backward;
static bool attention(Backward &b,int i);

struct Backward {
    NSDictionary *run=nil;
    NSArray<NSDictionary *> *events=nil;
    Mapping model,storage;
    std::unique_ptr<gguf_context,decltype(&gguf_free)> directory{nullptr,gguf_free};
    std::map<std::string,std::vector<float>> small,extras;
    std::vector<Dims> dims;
    std::vector<std::vector<float>> gradients;
    std::vector<char> blocked;
    std::vector<int64_t> offsets;
    NSMutableOrderedSet<NSString *> *unsupported=[NSMutableOrderedSet orderedSet];
    static int source(NSDictionary *e,int index){return msmgrad::source(e,index);}
    void missing(int i){if(i>=0 && i<events.count)blocked[i]=1;}

    // A device copy does not always retain a source pointer. As in ModelPath,
    // resolve it only when name and shape identify a single earlier producer.
    void prepare(){
        NSArray *records=run[@"events"];
        NSMutableArray<NSDictionary *> *normalized=[NSMutableArray array];
        NSMutableDictionary<NSString *,NSNumber *> *byName=[NSMutableDictionary dictionary];
        size_t captured=0;
        for(NSDictionary *e in records) {
            NSDictionary *out=e[@"out"];
            NSString *outName=out[@"name"];
            NSArray *raw=e[@"sources"],*in=e[@"inputs"];
            if(![e[@"op"] isKindOfClass:NSString.class] || ![outName isKindOfClass:NSString.class] ||
                ![in isKindOfClass:NSArray.class] || ![raw isKindOfClass:NSArray.class] ||
                in.count>GGML_MAX_SRC || in.count!=raw.count)throw std::invalid_argument("record");
            auto shape=axes(out);dims.push_back(shape);
            if(e[@"offset"]){
                size_t n=volume(shape);
                if(n>maxElements-captured)throw std::invalid_argument("record size");
                captured+=n;
            }
            NSMutableArray *ports=[raw mutableCopy];
            for(int j=0;j<in.count;j++){
                NSDictionary *arg=in[j];
                NSString *name=arg[@"name"];
                if(![raw[j] isKindOfClass:NSNumber.class] || ![name isKindOfClass:NSString.class])
                    throw std::invalid_argument("source");
                int k=[raw[j] intValue];auto required=axes(arg);
                if(k<0 && [name containsString:@"#"]){
                    NSNumber *index=byName[baseName(name)];
                    if(index && index.intValue>=0 && dims[index.intValue]==required){
                        ports[j]=index;k=index.intValue;
                    }
                }
                if(k>=0 && (k>=normalized.count || dims[k]!=required))throw std::invalid_argument("edge");
            }
            if(e[@"cacheSource"] && [e[@"cacheSource"] unsignedLongLongValue]>=normalized.count)
                throw std::invalid_argument("cache");
            NSMutableDictionary *record=[e mutableCopy];
            record[@"sources"]=ports;
            // Expose only the validated packed K/V payload of this invocation.
            // The mapped scratch file outlives the whole backward pass.
            if(e[@"kvOffset"] || e[@"kvBytes"]){
                NSNumber *length=e[@"kvBytes"];
                if(![length isKindOfClass:NSNumber.class] || length.unsignedLongLongValue%4 ||
                   length.unsignedLongLongValue>byteLimit)throw std::invalid_argument("KV length");
                size_t bytes=length.unsignedLongLongValue;
                const float *p=at(e[@"kvOffset"],bytes/4);
                if(!p)throw std::invalid_argument("KV range");
                record[@"kvPayload"]=[NSData dataWithBytesNoCopy:(void *)p length:bytes freeWhenDone:NO];
            }
            if(outName.length)byName[outName]=byName[outName] ? @(-1):@(normalized.count);
            [normalized addObject:record];
        }
        events=normalized;gradients.resize(events.count);
        blocked.assign(events.count,0);offsets.assign(events.count,-1);
    }
    const float *at(NSNumber *offset,size_t n)const{
        if(![offset isKindOfClass:NSNumber.class] || !n || n>maxElements)return nullptr;
        size_t start=offset.unsignedLongLongValue;
        if(start%4 || start>storage.size || n>(storage.size-start)/4)return nullptr;
        return (const float *)storage.data+start/4;
    }
    const float *values(int i)const{
        return i>=0 && i<events.count ? at(events[i][@"offset"],volume(dims[i])):nullptr;
    }
    const float *mask(int i)const{
        if(i<0 || i>=events.count)return nullptr;
        NSArray *in=events[i][@"inputs"];
        return in.count>3 ? at(events[i][@"maskOffset"],volume(axes(in[3]))):nullptr;
    }
    float *grad(int i){
        if(!values(i))return nullptr;
        auto &v=gradients[i];
        if(v.empty())v.resize(volume(dims[i]),0.0f);
        return v.data();
    }
    bool lookup(NSString *name,Matrix &m)const{
        if(!name.length)return false;
        auto *g=directory.get();
        auto id=gguf_find_tensor(g,baseName(name).UTF8String);
        if(id<0)return false;
        const auto *ne=gguf_get_tensor_ne(g,id);
        auto type=gguf_get_tensor_type(g,id);
        auto *t=ggml_get_type_traits(type);
        if(!ne || !t || !t->type_size || t->blck_size<1 || ne[0]%t->blck_size ||
            (type!=GGML_TYPE_F32 && !t->to_float))return false;
        size_t data=gguf_get_data_offset(g),offset=gguf_get_tensor_offset(g,id),size=gguf_get_tensor_size(g,id);
        if(data>=model.size || offset>model.size-data || size>model.size-data-offset)return false;
        size_t n=1;
        for(int a=0;a<4;a++){
            if(ne[a]<=0 || ne[a]>maxElements || ne[a]>(1ULL<<42)/n)return false;
            m.shape[a]=ne[a];n*=ne[a];
        }
        if(n/t->blck_size!=size/t->type_size || size%t->type_size)return false;
        m.pitch=m.shape[0]/t->blck_size*t->type_size;
        m.bytes=(const unsigned char *)model.data+data+offset;
        m.traits=type==GGML_TYPE_F32 ? nullptr:t;
        return true;
    }
    const float *weight(NSString *name,int expectedElements=-1){
        Matrix m;
        if(!lookup(name,m))return nullptr;
        size_t n=volume(m.shape);
        if(n>(1<<20) || (expectedElements>=0 && n!=expectedElements))return nullptr;
        auto &v=small[baseName(name).UTF8String];
        if(v.empty()){v.resize(n);m.decode(0,n/m.shape[0],v.data());}
        return v.data();
    }
    float *auxiliary(NSString *name,int expectedElements){
        if(expectedElements<=0 || expectedElements>65536 || !weight(name,expectedElements))return nullptr;
        auto &v=extras[baseName(name).UTF8String];
        if(v.empty())v.resize(expectedElements);
        return v.data();
    }
    bool project(int i,bool routed);
    bool step(int i);
    NSDictionary *execute(int target,FILE *output);
};
} // namespace msmgrad

#include "AttentionGradient.hpp"

namespace msmgrad {
// y = Wᵀ x. Batch independent dot products in strips to keep scratch memory
// bounded. Different strips accumulate into private buffers, reduced in order.
struct Route {size_t input,output;};
struct Product {
    size_t expert;
    std::vector<Route> routes;
};
static void adjoint(const Matrix &w,const std::vector<Product> &products,const float *dy,float *dx){
    const size_t k=w.shape[0],rows=w.shape[1];
    size_t stripes=std::min<size_t>(8,(rows+511)/512);
    if(products.size()>=6)stripes=1;
    const size_t jobs=products.size()*stripes;
    size_t slots=0;
    std::vector<size_t> starts;
    for(auto &p:products){starts.push_back(slots);slots+=p.routes.size()*stripes;}
    if(k>maxElements/slots)throw std::invalid_argument("scratch");
    std::vector<float> partial(slots*k);
    float *sums=partial.data();
    const size_t *base=starts.data();
    auto worker=[&](size_t job){
        size_t index=job/stripes,part=job%stripes;
        const auto &p=products[index];
        const size_t start=rows*part/stripes,end=rows*(part+1)/stripes;
        const size_t span=std::max<size_t>(1,std::min<size_t>(256,262144/k));
        std::vector<float> tile(k*span);
        auto n=p.routes.size();
        float *sum=sums+(base[index]+part*n)*k;
        bool packed=true;
        for(size_t j=1;j<n;j++)if(p.routes[j].output!=p.routes[0].output+j)packed=false;
        for(size_t a=start;a<end;a+=span){
            size_t r=std::min(span,end-a);
            w.decode(rows*p.expert+a,r,tile.data());
            // GGML rows are contiguous; BLAS sees k × r in column-major order.
            if(n>1 && packed){
                cblas_sgemm(CblasColMajor,CblasNoTrans,CblasNoTrans,(int)k,(int)n,(int)r,1,
                            tile.data(),(int)k,dy+rows*p.routes[0].output+a,(int)rows,1,sum,(int)k);
            }else{
                for(size_t j=0;j<n;j++)
                    cblas_sgemv(CblasColMajor,CblasNoTrans,(int)k,(int)r,1,tile.data(),(int)k,
                                dy+rows*p.routes[j].output+a,1,1,sum+j*k,1);
            }
        }
    };
    dispatch_apply(jobs,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t j){worker(j);});
    for(size_t i=0;i<products.size();i++){
        auto &p=products[i];
        for(size_t stripe=0;stripe<stripes;stripe++)for(size_t j=0;j<p.routes.size();j++){
            auto *sum=sums+(base[i]+stripe*p.routes.size()+j)*k;
            cblas_saxpy((int)k,1,sum,1,dx+p.routes[j].input*k,1);
        }
    }
}
bool Backward::project(int i,bool routed){
    auto e=events[i];NSArray *in=e[@"inputs"];
    int x=source(e,1),ids=source(e,2);
    Matrix w;
    if(source(e,0)>=0 || x<0 || in.count!=(routed ? 3:2) ||
        !lookup(in[0][@"name"],w) || w.shape!=axes(in[0]) || w.shape[3]!=1 ||
        w.shape[0]!=dims[x][0] || w.shape[1]!=dims[i][0] ||
        w.shape[0]>(1<<20))return false;
    size_t cols=volume(dims[i])/w.shape[1];
    if(cols>65536)return false;
    std::vector<Product> products;
    if(!routed){
        if(w.shape[2]!=1 || cols!=volume(dims[x])/w.shape[0])return false;
        products.push_back({0,{}});
        for(size_t j=0;j<cols;j++)products[0].routes.push_back({j,j});
    }else{
        const float *routes=values(ids);
        size_t top=dims[i][1],tokens=dims[i][2],stride=dims[x][1];
        if(!routes || dims[i][3]!=1 || dims[x][3]!=1 || dims[x][2]!=tokens ||
           (stride!=top && stride!=1) || dims[ids][0]!=top || volume(dims[ids])!=cols)return false;
        std::map<size_t,size_t> used;
        for(size_t j=0;j<cols;j++){
            float value=routes[j];
            if(!std::isfinite(value) || value<0 || value>=w.shape[2] || floorf(value)!=value)return false;
            auto expert=(size_t)value;
            auto slot=used.emplace(expert,products.size());
            if(slot.second)products.push_back({expert,{}});
            products[slot.first->second].routes.push_back({j/top*stride+j%stride,j});
        }
    }
    auto *dx=grad(x);
    if(!dx)return false;
    adjoint(w,products,grad(i),dx);
    return true;
}

static bool scatterView(NSDictionary *e,const Dims &a,const Dims &d,const float *dy,float *dx){
    NSDictionary *in=e[@"inputs"][0],*out=e[@"out"];
    NSArray *prior=in[@"stride"],*stride=out[@"stride"];
    if(prior.count!=4 || stride.count!=4 || ![in[@"type"] isEqual:out[@"type"]])return false;
    size_t unit=[prior[0] unsignedLongLongValue],pitch=unit;
    size_t start=[in[@"viewOffset"] unsignedLongLongValue],next=[out[@"viewOffset"] unsignedLongLongValue];
    if((unit!=2 && unit!=4) || next<start || (next-start)%unit)return false;
    size_t offset=(next-start)/unit,maximum=offset;
    Dims step;
    for(int axis=0;axis<4;axis++){
        size_t s=[stride[axis] unsignedLongLongValue];
        if((a[axis]>1 && [prior[axis] unsignedLongLongValue]!=pitch) || s%unit)return false;
        pitch*=a[axis];step[axis]=s/unit;
        if(step[axis]>maxElements || maximum>=volume(a))return false;
        maximum+=(d[axis]-1)*step[axis];
    }
    if(maximum>=volume(a))return false;
    for(size_t z=0;z<d[3];z++)for(size_t y=0;y<d[2];y++)for(size_t x=0;x<d[1];x++){
        size_t p=offset+step[1]*x+step[2]*y+step[3]*z;
        for(size_t r=0;r<d[0];r++)dx[p+r*step[0]]+=*dy++;
    }
    return true;
}

bool Backward::step(int i){
    NSDictionary *e=events[i];
    NSArray *in=e[@"inputs"],*params=e[@"params"];
    NSString *op=e[@"op"];
    auto is=[&](NSString *name){return [op isEqualToString:name];};
    const auto &d=dims[i];size_t n=volume(d);
    const float *dy=grad(i);
    int a=source(e,0),b=source(e,1);
    if(is(@"ROPE") || is(@"FLASH_ATTN_EXT"))return attention(*this,i);
    if(is(@"MUL_MAT") || is(@"MUL_MAT_ID"))return project(i,is(@"MUL_MAT_ID"));
    if(is(@"GET_ROWS") && a<0){
        // A dictionary lookup ends the continuous path. Its discrete IDs do
        // not receive gradients. Swift reads the selected weight rows lazily.
        Matrix w;return in.count==2 && lookup(in[0][@"name"],w) && w.shape==axes(in[0]);
    }
    if(a<0 || !values(a))return false;
    const auto &ad=dims[a];
    const float *x=values(a);
    auto *dx=grad(a);
    size_t k=ad[0],count=volume(ad);
    if(is(@"RESHAPE") || is(@"DUP") || is(@"CONT") || is(@"CPY")){
        if(n!=count || in.count!=1)return false;
        cblas_saxpy((int)n,1,dy,1,dx,1);return true;
    }
    if(is(@"VIEW") || is(@"PERMUTE") || is(@"TRANSPOSE"))
        return scatterView(e,ad,d,dy,dx);
    if(is(@"GET_ROWS")){
        NSArray *indices=e[@"indices"];const float *ids=values(b);
        if(k!=d[0] || d[2]!=ad[2] || d[3]!=ad[3] ||
           (ids ? volume(dims[b]):indices.count)!=n/k)return false;
        for(size_t j=0;j<n/k;j++){
            double value=ids ? ids[j]:[indices[j] doubleValue];
            if(!std::isfinite(value) || value<0 || value>=ad[1] || floor(value)!=value)return false;
            size_t row=(j/d[1])*ad[1]+(size_t)value;
            cblas_saxpy((int)k,1,dy+j*k,1,dx+row*k,1);
        }
        return true;
    }
    if(is(@"SUM_ROWS")){
        if(n!=count/k || d[0]!=1)return false;
        for(size_t j=0;j<n;j++)for(size_t r=0;r<k;r++)dx[j*k+r]+=dy[j];
        return true;
    }
    if(ad!=d)return false;
    if(is(@"RMS_NORM")){
        double eps=[e[@"epsilon"] doubleValue];
        if(!(eps>0) || !std::isfinite(eps))return false;
        for(size_t j=0;j<n;j+=k){
            double sum=0,dot=0;
            for(size_t r=j;r<j+k;r++){
                sum+=double(x[r])*x[r];dot+=double(x[r])*dy[r];
            }
            double inv=1/sqrt(sum/k+eps),correction=dot*inv*inv/k;
            for(size_t r=j;r<j+k;r++)dx[r]+=float((dy[r]-x[r]*correction)*inv);
        }
        return true;
    }
    if(is(@"SOFT_MAX")){
        auto *p=values(i);
        float scale=parameter(e,0);
        if(in.count!=1 || !std::isfinite(scale) || parameter(e,1)!=0)return false;
        for(size_t j=0;j<n;j+=k){
            double dot=0;
            for(size_t r=j;r<j+k;r++)dot+=double(p[r])*dy[r];
            for(size_t r=j;r<j+k;r++)dx[r]+=float((dy[r]-dot)*p[r]*scale);
        }
        return true;
    }
    if(is(@"CLAMP")){
        float lo=parameter(e,0),hi=parameter(e,1);
        if(!(lo<hi))return false;
        for(size_t r=0;r<n;r++)if(x[r]>lo && x[r]<hi)dx[r]+=dy[r];
        return true;
    }
    if(is(@"SCALE")){
        float scale=parameter(e,0);if(!std::isfinite(scale))return false;
        cblas_saxpy((int)n,scale,dy,1,dx,1);return true;
    }
    if(is(@"SILU") || is(@"SWIGLU")){
        bool gated=is(@"SWIGLU");
        const float *v=values(b);float *dv=grad(b);
        if(gated && (!v || dims[b]!=d || params.count<2 || [params[1] intValue]!=0))return false;
        for(size_t r=0;r<n;r++){
            float sigmoid=1/(1+expf(-x[r])),silu=x[r]*sigmoid;
            dx[r]+=dy[r]*(gated ? v[r]:1)*(sigmoid+silu*(1-sigmoid));
            if(gated)dv[r]+=dy[r]*silu;
        }
        return true;
    }
    if(in.count!=2)return false;
    bool add=is(@"ADD"),sub=is(@"SUB"),mul=is(@"MUL"),div=is(@"DIV");
    if(!(add || sub || mul || div))return false;
    Dims bd=axes(in[1]);
    if(volume(bd)>n)return false;
    for(int j=0;j<4;j++)if(d[j]%bd[j])return false;
    const float *v=b>=0 ? values(b):weight(in[1][@"name"],(int)volume(bd));
    if(!v)return false;
    float *dv=grad(b);
    for(size_t w=0;w<d[3];w++)for(size_t z=0;z<d[2];z++)for(size_t y=0;y<d[1];y++){
        auto p=((w*d[2]+z)*d[1]+y)*d[0];
        auto q=((w%bd[3]*bd[2]+z%bd[2])*bd[1]+y%bd[1])*bd[0];
        for(size_t r=0;r<k;r++){
            auto j=p+r,s=q+r%bd[0];
            if(add || sub){
                dx[j]+=dy[j];if(dv)dv[s]+=sub ? -dy[j]:dy[j];
            }else if(mul){
                dx[j]+=dy[j]*v[s];if(dv)dv[s]+=dy[j]*x[j];
            }else{
                if(v[s]==0)return false;
                dx[j]+=dy[j]/v[s];if(dv)dv[s]-=dy[j]*x[j]/(v[s]*v[s]);
            }
        }
    }
    return true;
}

NSDictionary *Backward::execute(int target,FILE *output){
    prepare();
    int last=(int)events.count-1;
    size_t n=[run[@"vocabulary"] unsignedLongLongValue];
    if(!n || n>2097152 || target<0 || target>=n || volume(dims[last])!=n || !values(last))
        return issue(@"输出分数或目标词无效");
    const float *z=values(last);
    float peak=*std::max_element(z,z+n);
    double mass=0;
    for(size_t i=0;i<n;i++)mass+=exp(double(z[i])-peak);
    if(!std::isfinite(mass) || mass<=0 || !std::isfinite(z[target]))return issue(@"目标词概率无效");
    float *seed=grad(last);
    for(size_t i=0;i<n;i++)seed[i]=float(double(i==target)-exp(double(z[i])-peak)/mass);

    size_t cursor=0;
    for(int i=last;i>=0;i--)@autoreleasepool{
        NSDictionary *e=events[i];
        auto &dy=gradients[i];
        bool failed=blocked[i];
        if(!blocked[i] && !dy.empty()){
            if(!std::all_of(dy.begin(),dy.end(),[](float x){return std::isfinite(x);}))
                return issue(@"梯度超出浮点数范围");
            offsets[i]=cursor;
            if(fwrite(dy.data(),4,dy.size(),output)!=dy.size())return issue(@"梯度临时文件写入失败");
            cursor+=4*dy.size();
            failed=!step(i);
            if(failed)[unsupported addObject:e[@"op"]];
        }
        if(failed){
            // One unknown contribution invalidates ALL joins above it. Do
            // not show just the residual or other surviving paths as exact.
            for(NSNumber *src in e[@"sources"])missing(src.intValue);
            if(e[@"cacheSource"])missing([e[@"cacheSource"] intValue]);
        }
        std::vector<float>().swap(dy);
    }
    NSMutableArray *index=[NSMutableArray arrayWithCapacity:offsets.size()];
    for(auto v:offsets)[index addObject:@(v)];
    NSMutableDictionary *aux=[NSMutableDictionary dictionary];
    if(unsupported.count==0)for(const auto &p:extras){
        NSMutableArray *result=[NSMutableArray arrayWithCapacity:p.second.size()];
        for(float value:p.second){
            if(!std::isfinite(value))return issue(@"辅助参数梯度无效");
            [result addObject:@(value)];
        }
        aux[str(p.first.c_str())]=result;
    }
    if(!model.unchanged() || !storage.unchanged())return issue(@"梯度计算期间模型或记录已改变");
    return @{@"offsets":index,@"unsupported":unsupported.array,@"auxiliary":aux};
}

static NSDictionary *compute(const char *modelPath,const char *outputPath){
    NSMutableData *data=[NSMutableData data];
    unsigned char block[32768];
    for(;;){
        size_t n=fread(block,1,sizeof(block),stdin);
        if(data.length+n>(32u<<20))return issue(@"推理记录过大");
        [data appendBytes:block length:n];
        if(n<sizeof(block))break;
    }
    NSDictionary *request=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if(![request isKindOfClass:NSDictionary.class] || ![request[@"run"] isKindOfClass:NSDictionary.class] ||
       ![request[@"storage"] isKindOfClass:NSString.class] || ![request[@"target"] isKindOfClass:NSNumber.class])
        return issue(@"缺少推理记录或目标词");
    Backward b;
    b.run=request[@"run"];
    NSArray *events=b.run[@"events"];
    if(![events isKindOfClass:NSArray.class] || !events.count || events.count>10000 ||
       [b.run[@"truncated"] boolValue])return issue(@"推理记录不完整");
    if(!b.storage.load([request[@"storage"] fileSystemRepresentation],true) ||
       !b.model.load(modelPath,false))return issue(@"无法只读映射模型或推理记录");
    b.directory.reset(gguf_init_from_file_ptr(b.model.file.get(),{true,nullptr}));
    if(!b.directory)return issue(@"无法读取 GGUF 权重目录");
    FILE *out=fopen(outputPath,"wbx");
    if(!out)return issue(@"无法新建梯度临时文件");
    struct Scratch {
        const char *path;FILE *fp;bool keep=false;
        ~Scratch(){if(fp)fclose(fp);if(!keep)unlink(path);}
    } scratch{outputPath,out};
    if(fchmod(fileno(out),0600))return issue(@"无法保护临时文件");
    auto *result=b.execute([request[@"target"] intValue],out);
    bool success=fclose(out)==0;
    scratch.fp=nullptr;
    if(!success)return issue(@"梯度临时文件写入失败");
    scratch.keep=result[@"error"]==nil;
    return result;
}
} // namespace msmgrad

static int modelGradient(const char *path,const char *output){
    NSDictionary *result=nil;
    @try{
        try {result=msmgrad::compute(path,output);}
        catch(const std::bad_alloc &){result=issue(@"可用内存不足，无法计算梯度");}
        catch(const std::exception &){result=issue(@"梯度记录的维度、大小或来源无效");}
    }@catch(NSException *exception){result=issue(@"无法解析梯度记录");}
    if(!emit(result))return 2;
    return result[@"error"] ? 1:0;
}
