#pragma once
#include <Accelerate/Accelerate.h>

// Included after msmgrad::Backward. All intermediate buffers use the logical
// GGML dimension order (dimension 0 contiguous), as do the trace snapshots.
namespace msmgrad {
namespace attn {

static int dim(NSDictionary *tensor, int axis) {
    NSArray *dims = tensor[@"dims"];
    return axis < dims.count ? [dims[axis] intValue] : 1;
}

static bool shapeIs(NSDictionary *tensor, int x, int y=1, int z=1) {
    NSArray *dims = tensor[@"dims"];
    return dims.count > 0 && dims.count <= 4 && dim(tensor,0)==x &&
           dim(tensor,1)==y && dim(tensor,2)==z && dim(tensor,3)==1;
}

static float param(NSArray *params, int index) {
    int32_t bits = [params[index] intValue];
    float f;
    memcpy(&f, &bits, sizeof(f));
    return f;
}

// Reject an unrecognized layout, mask or scaling rule before publishing
// derivatives. Allow float rounding differences between the GPU and CPU.
struct Replay {
    double squared = 0, norm = 0;
    void check(double estimate, double actual) {
        squared += (estimate-actual)*(estimate-actual);
        norm += actual*actual;
    }
    bool matches() const {
        return std::isfinite(squared) && squared <= 1e-8 * norm + 1e-18;
    }
};

// Normal RoPE pairs adjacent channels. NeoX pairs corresponding channels
// from the two halves. Backpropagate through the transpose of each rotation,
// including its amplitude and (for Llama) the shared GGUF frequency factors.
static bool rope(Backward &b, int i) {
    NSDictionary *e = b.events[i], *out = e[@"out"];
    NSArray *p=e[@"params"], *pos=e[@"positions"], *inputs=e[@"inputs"];
    int src=source(e,0), d=dim(out,0), h=dim(out,1), n=dim(out,2);
    if(src<0 || src>=i || p.count!=16 || (inputs.count!=2 && inputs.count!=3) ||
       d<=0 || d>1024 || h<=0 || h>256 || n<=0 || n>512 || d*h*n>16777216 ||
       pos.count!=n || !shapeIs(out,d,h,n) || !shapeIs(b.events[src][@"out"],d,h,n))return false;
    int r=[p[1] intValue], mode=[p[2] intValue], start=[p[15] intValue];
    double base=param(p,5), scale=param(p,6), amplitude=param(p,8);
    if((mode!=GGML_ROPE_TYPE_NORMAL && mode!=GGML_ROPE_TYPE_NEOX) ||
       [p[0] intValue]!=0 || param(p,7)!=0 || r<=0 || r>d || r%2 || start<0 || start>d-r ||
       !(base>0) || !std::isfinite(base) || !std::isfinite(scale) || !std::isfinite(amplitude))return false;
    const float *x=b.values(src), *y=b.values(i), *dy=b.grad(i), *freq=nullptr;
    if(!x || !y || !dy)return false;
    NSString *name=nil;
    if(inputs.count==3) {
        name=inputs[2][@"name"];
        if(!name.length || !shapeIs(inputs[2],r/2) || source(e,2)>=0 ||
           !(freq=b.weight(name,r/2)))return false;
    }
    std::vector<float> dx(dy,dy+d*h*n);
    std::vector<double> df(r/2);
    Replay replay;
    for(int j=0;j<r/2;j++) {
        double factor=freq ? freq[j] : 1;
        if(!std::isfinite(factor) || factor<=0)return false;
        double rate=scale*std::pow(base,-2.0*j/r)/factor;
        int first=start+(mode==GGML_ROPE_TYPE_NEOX ? j : 2*j);
        int delta=mode==GGML_ROPE_TYPE_NEOX ? r/2 : 1;
        for(int t=0;t<n;t++) {
            double theta=[pos[t] intValue]*rate;
            double c=amplitude*std::cos(theta), s=amplitude*std::sin(theta);
            for(int k=0;k<h;k++) {
                int a=first+d*(k+h*t), z=a+delta;
                replay.check(c*x[a]-s*x[z],y[a]);
                replay.check(s*x[a]+c*x[z],y[z]);
                dx[a]= c*dy[a]+s*dy[z];
                dx[z]=-s*dy[a]+c*dy[z];
                if(freq)df[j]+=(double(dy[a])*y[z]-double(dy[z])*y[a])*theta/factor;
            }
        }
    }
    if(!replay.matches())return false;
    float *gx=b.grad(src), *gf=freq ? b.auxiliary(name,r/2) : nullptr;
    if(!gx || (freq && !gf))return false;
    for(int j=0;j<d*h*n;j++)gx[j]+=dx[j];
    if(gf)for(int j=0;j<r/2;j++)gf[j]+=df[j];
    return true;
}

// Only touched SET_ROWS inputs are known. Track the actual slot numbers,
// including sparse writes, and never read the uninitialized cache allocation.
struct Cache {
    int src=-1;
    std::vector<int> rows;
    std::vector<float> values;

    bool read(Backward &b, int index, int d, int heads, int n, int slots) {
        NSDictionary *permuted=b.events[index], *out=permuted[@"out"];
        NSArray *stride=out[@"stride"];
        if(![permuted[@"op"] isEqual:@"PERMUTE"] || !permuted[@"cacheSource"] ||
           !shapeIs(out,d,slots,heads) || ![out[@"type"] isEqual:@"f16"] ||
           [out[@"viewOffset"] longLongValue]!=0 || stride.count<3 ||
           [stride[0] intValue]!=2 || [stride[1] intValue]!=2*d*heads ||
           [stride[2] intValue]!=2*d)return false;
        int write=[permuted[@"cacheSource"] intValue];
        if(write<0 || write>=index)return false;
        NSDictionary *set=b.events[write], *buffer=set[@"out"];
        int capacity=dim(buffer,1), width=d*heads;
        NSArray *ids=set[@"slots"], *pitch=buffer[@"stride"];
        src=source(set,0);
        if(![set[@"op"] isEqual:@"SET_ROWS"] || src<0 || src>=write || ids.count!=n ||
           capacity<slots || !shapeIs(buffer,width,capacity) || ![buffer[@"type"] isEqual:@"f16"] ||
           [buffer[@"viewOffset"] longLongValue]!=0 || pitch.count<2 ||
           [pitch[0] intValue]!=2 || [pitch[1] intValue]!=width*2 ||
           !shapeIs(b.events[src][@"out"],width,n))return false;
        rows.assign(slots,-1);
        for(int t=0;t<n;t++) {
            int64_t slot=[ids[t] longLongValue];
            if(slot<0 || slot>=slots || rows[slot]>=0)return false;
            rows[slot]=t;
        }
        const float *x=b.values(src);
        if(!x)return false;
        values.resize(width*n);
        for(int j=0;j<width*n;j++)values[j]=ggml_fp16_to_fp32(ggml_fp32_to_fp16(x[j]));
        return true;
    }
};

// FLASH_ATTN_EXT for one sequence, ordinary masked grouped-query attention.
// ggml_flash_attn_back does not support this operator. Recompute its attention
// probabilities from the recorded Q, the F16 K/V writes and the actual mask.
// As with quantized weights, differentiate the continuous operation evaluated
// at stored operands. The conversion to a discrete encoding is not trained.
static bool flash(Backward &b, int i) {
    NSDictionary *e=b.events[i], *out=e[@"out"];
    NSArray *inputs=e[@"inputs"], *p=e[@"params"];
    int qi=source(e,0), ki=source(e,1), vi=source(e,2);
    if(p.count!=6 || inputs.count!=4 || qi<0 || qi>=i || ki<0 || ki>=i || vi<0 || vi>=i ||
       param(p,1)!=0 || param(p,2)!=0 || [p[4] intValue]!=0 || [p[5] intValue]!=0)return false;
    int d=dim(out,0), h=dim(out,1), n=dim(out,2), kv=dim(inputs[1],2), slots=dim(inputs[1],1);
    float scale=param(p,0);
    if(!std::isfinite(scale) || d<=0 || d>1024 || h<=0 || h>256 || kv<=0 || h%kv ||
       n<=0 || n>512 || slots<n || slots>512 || d*h*n>16777216 ||
       !shapeIs(out,d,h,n) || !shapeIs(b.events[qi][@"out"],d,n,h) ||
       !shapeIs(inputs[3],slots,n))return false;
    Cache key,value;
    if(!key.read(b,ki,d,kv,n,slots) || !value.read(b,vi,d,kv,n,slots) ||
       key.rows!=value.rows)return false;
    const float *mask=b.mask(i), *q=b.values(qi), *y=b.values(i), *dy=b.grad(i);
    if(!mask || !q || !y || !dy)return false;
    // K/V [0,n) are the current SET_ROWS inputs. Historical slots follow
    // in ascending slot order and are constants for this decoder invocation.
    int keys=n;
    for(int t=0;t<n;t++) {
        bool any=false;
        for(int s=0;s<slots;s++) {
            float m=mask[t*slots+s];
            if(m==-INFINITY)continue;
            if(!std::isfinite(m))return false;
            any=true;
            if(key.rows[s]<0)key.rows[s]=keys++;
        }
        if(!any)return false;
    }
    if(keys>n) {
        NSData *history=e[@"kvPayload"];
        size_t len=size_t(keys-n)*d*kv;
        if(n!=1 || ![history isKindOfClass:NSData.class] || history.length!=4*len)return false;
        const auto *p=static_cast<const ggml_fp16_t *>(history.bytes);
        for(auto *cache:{&key,&value}) {
            auto &data=cache->values;
            size_t old=data.size();
            data.resize(old+len);
            for(size_t j=0;j<len;j++)data[old+j]=ggml_fp16_to_fp32(*p++);
        }
    }
    std::vector<float> bias(n*keys);
    for(int t=0;t<n;t++)for(int s=0;s<slots;s++)
        if(key.rows[s]>=0)bias[t*keys+key.rows[s]]=mask[t*slots+s];

    const int pitch=d*h, stride=d*kv;
    std::vector<float> dq(n*pitch),dk(n*stride),dv(n*stride);
    std::vector<float> q16(n*d),prob(n*keys),ds(n*keys),pred(n*d);
    for(int head=0;head<h;head++) {
        int offset=d*(head/(h/kv));
        const float *k=key.values.data()+offset, *v=value.values.data()+offset;
        const float *query=q+head*n*d, *g=dy+head*d;
        for(int j=0;j<n*d;j++)q16[j]=ggml_fp16_to_fp32(ggml_fp32_to_fp16(query[j]));
        auto replay=[&](const float *x, float *a) {
            cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,n,keys,d,scale,x,d,k,stride,0,a,keys);
            for(int t=0;t<n;t++) {
                float *row=a+t*keys;
                for(int j=0;j<keys;j++)row[j]+=bias[t*keys+j];
                float peak=*std::max_element(row,row+keys);
                double sum=0;
                for(int j=0;j<keys;j++)sum+=(row[j]=std::exp(row[j]-peak));
                for(int j=0;j<keys;j++)row[j]/=sum;
            }
            cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasNoTrans,n,d,keys,1,a,keys,v,stride,0,pred.data(),d);
            Replay check;
            for(int t=0;t<n;t++)for(int j=0;j<d;j++)
                check.check(pred[t*d+j],y[t*pitch+head*d+j]);
            return check;
        };
        // Metal can downcast even a nominally F32 Q. Confirm against the
        // backend output; keep the closer of the F16 and F32 replays.
        auto half=replay(q16.data(),prob.data());
        auto full=replay(query,ds.data());
        if(half.matches() && (!full.matches() || half.squared<=full.squared))query=q16.data();
        else if(full.matches())prob.swap(ds);
        else return false;

        // dV += Pᵀ G, dS = scale P ⊙ (G Vᵀ − sum(P ⊙ (G Vᵀ))).
        float *a=prob.data(), *s=ds.data();
        cblas_sgemm(CblasRowMajor,CblasTrans,CblasNoTrans,n,d,n,1,a,keys,g,pitch,1,dv.data()+offset,stride);
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasTrans,n,keys,d,1,g,pitch,v,stride,0,s,keys);
        for(int t=0;t<n;t++) {
            double mean=0;
            for(int j=t*keys;j<(t+1)*keys;j++)mean+=double(a[j])*s[j];
            for(int j=t*keys;j<(t+1)*keys;j++)s[j]=scale*a[j]*(s[j]-mean);
        }
        // dQ = dS K, dK += dSᵀ Q. Shared K/V heads sum contributions.
        cblas_sgemm(CblasRowMajor,CblasNoTrans,CblasNoTrans,n,d,keys,1,s,keys,k,stride,0,dq.data()+head*n*d,d);
        cblas_sgemm(CblasRowMajor,CblasTrans,CblasNoTrans,n,d,n,1,s,keys,query,d,1,dk.data()+offset,stride);
    }
    float *gq=b.grad(qi), *gk=b.grad(key.src), *gv=b.grad(value.src);
    if(!gq || !gk || !gv)return false;
    for(int j=0;j<n*pitch;j++)gq[j]+=dq[j];
    for(int j=0;j<n*stride;j++){gk[j]+=dk[j];gv[j]+=dv[j];}
    return true;
}

} // namespace attn

static bool attention(Backward &b, int i) {
    NSString *op=b.events[i][@"op"];
    if([op isEqual:@"ROPE"])return attn::rope(b,i);
    if([op isEqual:@"FLASH_ATTN_EXT"])return attn::flash(b,i);
    return false;
}
} // namespace msmgrad
