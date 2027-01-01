#include <metal_stdlib>
using namespace metal;
struct Meta {uint op,m,n,ar,ac,br,bc,side;float rate;uint picks,columns,channels,width,hop,dilation,left,start,batches;};
// Grid y selects an independent sample, outside the graph's own table axes.
// strides[k] counts floats between samples in binding k. Shared read-only
// inputs use zero. All indexing below stays relative to a single sample.
kernel void evaluate(device const float* a [[buffer(0)]],device const float* b [[buffer(1)]], device float* out [[buffer(2)]],constant Meta& p [[buffer(3)]],device const float* scores [[buffer(4)]],
 constant uint* strides [[buffer(12)]],uint2 grid [[thread_position_in_grid]]){
 uint i=grid.x,lane=grid.y;
 a+=lane*strides[0];b+=lane*strides[1];out+=lane*strides[2];scores+=lane*strides[4];
 uint m=p.m,n=p.n,r=i/n,c=i%n;
 float z=0;
 switch(p.op){
 // window rows = channel * width + tap, columns = position * batch + sample.
 case 22:{
    uint batch=p.columns?p.ar:p.ac, length=(p.columns?p.ac:p.ar)/p.channels;
    uint pos=c/batch*p.hop+(r%p.width)*p.dilation;
    if(pos>=p.left && pos-p.left<length) {
        uint axis=(r/p.width)*length+(pos-p.left),sampleID=c%batch;
        z=a[p.columns?sampleID*p.ac+axis:axis*p.ac+sampleID];
    }
    break;
 }
 case 23:if(p.columns)z=c<p.ac?a[r*p.ac+c]:b[r*p.bc+c-p.ac];
         else z=r<p.ar?a[i]:b[i-p.ar*n];break;
 case 24:z=a[i];break;
 case 25:z=a[(r%p.ar)*p.ac+(c%p.ac)];break;
 case 26:case 27:case 28:{
    uint base=p.columns?r*p.ac:c,step=p.columns?1:p.ac,count=p.columns?p.ac:p.ar;
    z=a[base];
    for(uint j=1;j<count;j++){float v=a[base+j*step];z=p.op==28?max(z,v):z+v;}
    if(p.op==27)z/=count;
    break;
 }
 case 29:z=a[p.columns?r*p.ac+c+p.start:(r+p.start)*p.ac+c];break;
 case 30:{
    uint first=(r/(p.ar/p.batches))*p.ac;
    for(uint j=0;j<p.ac;j++)z+=a[r*p.ac+j]*b[(first+j)*n+c];
    break;
 }
 case 31:{float e=exp(-abs(a[i]));z=(a[i]>=0?1.f:e)/(1.f+e);break;}
 case 33:{
    uint base=p.columns?r*p.ac:c,step=p.columns?1:p.ac,count=p.columns?p.ac:p.ar;
    uint rank=0;
    for(uint j=0;j<count && rank<p.picks;j++){
        uint q=base+j*step;
        if(a[q]>a[i] || (a[q]==a[i] && q<i))rank++;
    }
    z=rank<p.picks?1.f:0.f;
    break;
 }
 case 32:z=a[i]==1.f?b[i]:scores[i];break;
 case 3: for(uint k=0;k<p.ac;k++)z+=a[r*p.ac+k]*b[k*n+c];break;
 case 4:z=a[i]+b[i];break;
 case 5:z=a[i]*b[i];break;
 case 6:z=a[i]/(1+exp(-a[i]));break;
 case 7:z=tanh(a[i]);break;
 case 8:z=max(0.f,a[i]);break;
 case 9:z=a[c*m+r];break;
 case 10:case 11:{
   if(r)return;
   uint h=p.op==11?c+1:m;
   float hi=a[c];
   for(uint j=1;j<h;j++)hi=max(hi,a[j*n+c]);
   float den=0;
   for(uint j=0;j<h;j++)den+=exp(a[j*n+c]-hi);
   for(uint j=0;j<m;j++)out[j*n+c]=j<h?exp(a[j*n+c]-hi)/den:0;
   return;
 }
 case 12:{
   if(r)return;
   for(uint j=0;j<m;j++)z+=a[j*n+c]*a[j*n+c];
   float d=rsqrt(z/m+0.000001f);
   for(uint j=0;j<m;j++)out[j*n+c]=a[j*n+c]*d;
   return;
 }
 case 13:for(uint j=0;j<p.ar*p.ac;j++){float d=a[j]-b[j];z+=d*d;}z/=p.ar*p.ac;break;
 case 14:for(uint k=0;k<p.ac;k++){
    float hi=a[k],s=0;
    for(uint j=1;j<p.ar;j++)hi=max(hi,a[j*p.ac+k]);
    for(uint j=0;j<p.ar;j++)s+=exp(a[j*p.ac+k]-hi);
    z+=log(s)+(hi-a[uint(b[k])*p.ac+k]);
   } z/=p.ac;break;
 case 15:z=a[i];break;
 case 20:for(uint j=0;j<p.ar*p.ac;j++)z+=a[j];z/=p.ar*p.ac;break;
 case 21:z=a[uint(b[c])*p.ac+r];break;
 case 16:z=a[r*p.ac+uint(b[c])];break;
 case 17:z=a[i]*p.rate;break;
 case 18:{
   // A rounded Softmax zero still has a finite log probability.
   for(uint j=0;j<p.ac;j++){
     uint target=uint(b[j])*p.ac+j;
     if(a[target]>=FLT_MIN){z-=log(a[target]);continue;}
     float high=scores[j],sum=0;
     for(uint r=1;r<p.ar;r++)high=max(high,scores[r*p.ac+j]);
     for(uint r=0;r<p.ar;r++)sum+=exp(scores[r*p.ac+j]-high);
     z+=log(sum)+(high-scores[target]);
   }
   z/=p.ac;break;
 }
 }
 out[i]=z;
}
// One dispatch per input edge, with one owner for each accumulated derivative.
// Reused inputs receive the sum of all downstream contributions.
kernel void propagate(device const float* a [[buffer(0)]],device const float* b [[buffer(1)]],device const float* y [[buffer(2)]],constant Meta& p [[buffer(3)]],device const float* g [[buffer(4)]],device float* dx [[buffer(5)]],
 constant uint* strides [[buffer(12)]],uint2 grid [[thread_position_in_grid]]){
 uint i=grid.x,lane=grid.y;
 a+=lane*strides[0];b+=lane*strides[1];y+=lane*strides[2];
 g+=lane*strides[4];dx+=lane*strides[5];
 bool right=p.side!=0;uint n=p.n,k=right?p.bc:p.ac,r=i/k,c=i%k;
 float d=0;
 switch(p.op){
 // One writer per source cell collects every use. Overlaps and broadcast
 // copies contribute independently; repeated ports dispatch in sequence.
 case 22:{
    uint batch=p.columns?p.ar:p.ac,length=(p.columns?p.ac:p.ar)/p.channels;
    uint axis=p.columns?c:r,sampleID=p.columns?r:c,pos=axis%length+p.left;
    uint first=(axis/length)*p.width,windows=n/batch;
    if(p.width<=windows){
        for(uint j=0;j<p.width && j*p.dilation<=pos;j++){
            uint offset=pos-j*p.dilation;
            if(offset%p.hop==0 && offset/p.hop<windows)
                d+=g[(first+j)*n+(offset/p.hop)*batch+sampleID];
        }
    }else{
        for(uint j=0;j<windows && j*p.hop<=pos;j++){
            uint offset=pos-j*p.hop;
            if(offset%p.dilation==0 && offset/p.dilation<p.width)
                d+=g[(first+offset/p.dilation)*n+j*batch+sampleID];
        }
    }
    break;
 }
 case 23:d=g[(r+(!p.columns && right?p.ar:0))*n+c+(p.columns && right?p.ac:0)];break;
 case 24:d=g[i];break;
 case 25:for(uint j=r;j<p.m;j+=p.ar)for(uint q=c;q<n;q+=p.ac)d+=g[j*n+q];break;
 case 26:case 27:case 28:{
    uint idx=p.columns?r:c,count=p.columns?p.ac:p.ar;
    d=g[idx];
    if(p.op==27)d/=count;
    if(p.op==28){
        if(a[i]!=y[idx])d=0;
        else for(uint j=p.columns?r*p.ac:c;j<i;j+=p.columns?1:p.ac)
            if(a[j]==a[i]){d=0;break;} // deterministic first maximum
    }
    break;
 }
 case 29:if(p.columns){if(c>=p.start && c-p.start<n)d=g[r*n+c-p.start];}
         else if(r>=p.start && r-p.start<p.m)d=g[(r-p.start)*n+c];break;
 case 30:{
    uint rows=p.ar/p.batches;
    if(right){
        uint first=r/p.ac*rows;
        for(uint j=first;j<first+rows;j++)d+=a[j*p.ac+r%p.ac]*g[j*n+c];
    }else{
        uint row=r/rows*p.ac+c;
        for(uint j=0;j<n;j++)d+=g[r*n+j]*b[row*n+j];
    }
    break;
 }
 case 31:d=g[i]*y[i]*(1.f-y[i]);break;
 case 32:d=((a[i]==1.f)==(p.side==1))?g[i]:0.f;break;
 case 3:if(right){for(uint j=0;j<p.m;j++)d+=a[j*p.ac+r]*g[j*n+c];}
        else {for(uint j=0;j<n;j++)d+=g[r*n+j]*b[c*n+j];} break;
 case 4:d=g[i];break;
 case 5:d=g[i]*(right?a[i]:b[i]);break;
 case 6:{float s=1/(1+exp(-a[i]));d=g[i]*(s+y[i]*(1-s));break;}
 case 7:d=g[i]*(1-y[i]*y[i]);break;
 case 8:d=a[i]>0?g[i]:0;break;
 case 9:d=g[c*n+r];break;
 case 10:case 11:{
    if(r)return;
    // Only Softmax feeding probability cross entropy has a target binding.
    // Fuse the derivative on underflow columns, without dividing by zero.
    if(p.op==10 && p.side==1){
      uint target=uint(b[c]);
      if(y[target*n+c]<FLT_MIN){
        for(uint j=0;j<p.m;j++){uint q=j*n+c;dx[q]+=(y[q]-(j==target?1.f:0.f))/n;}
        return;
      }
    }
    float dot=0;
    for(uint j=0;j<p.m;j++)dot+=g[j*n+c]*y[j*n+c];
    for(uint j=0;j<p.m;j++){uint q=j*n+c;dx[q]+=y[q]*(g[q]-dot);}
    return;
 }
 case 12:{
    if(r)return;
    float s=0,dot=0;
    for(uint j=0;j<p.m;j++){uint q=j*n+c;s+=a[q]*a[q];dot+=g[q]*y[q];}
    float inv=rsqrt(s/p.m+0.000001f);
    for(uint j=0;j<p.m;j++){uint q=j*n+c;dx[q]+=(g[q]-y[q]*dot/p.m)*inv;}
    return;
 }
 case 13:d=g[0]*(right?-2.f:2.f)*(a[i]-b[i])/(p.ar*p.ac);break;
 case 14:{
    if(right||r)return;
    float hi=a[c],s=0;
    for(uint j=1;j<p.ar;j++)hi=max(hi,a[j*k+c]);
    for(uint j=0;j<p.ar;j++)s+=exp(a[j*k+c]-hi);
    for(uint j=0;j<p.ar;j++){uint q=j*k+c;dx[q]+=g[0]*(exp(a[q]-hi)/s-(j==uint(b[c])?1.f:0.f))/k;}
    return;
 }
 case 15:d=g[i];break;
 case 20:d=g[0]/(p.ar*p.ac);break;
 case 21:if(!right)for(uint j=0;j<n;j++){if(uint(b[j])==r)d+=g[c*n+j];}break;
 case 16:if(!right)for(uint j=0;j<n;j++){if(uint(b[j])==c)d+=g[r*n+j];}break;
 case 17:d=g[i]*p.rate;break;
 case 18:if(r==uint(b[c]) && a[i]>=FLT_MIN)d=-g[0]/a[i]/p.ac;break;
 }
 dx[i]+=d;
}
// Run once after all paths have accumulated their gradients. dim.y is the
// actual number of samples, including the last partial batch. Each thread
// owns a distinct weight and replaces only its lane-zero gradient.
kernel void reduceBatch(device float* g [[buffer(0)]],constant uint2& dim [[buffer(1)]],
 uint i [[thread_position_in_grid]]) {
 if(i>=dim.x || dim.y<2)return;
 float sum=g[i];
 for(uint j=1;j<dim.y;j++)sum+=g[j*dim.x+i];
 g[i]=sum/float(dim.y);
}
kernel void updateWeight(device float* value [[buffer(0)]],device const float* grad [[buffer(1)]],constant float& rate [[buffer(2)]],uint i [[thread_position_in_grid]]) {
 value[i]-=rate*grad[i];
}

// One disjoint expression tree per output cell. Opcodes match MathOp.
kernel void expressionForward(device const uint4 *code [[buffer(0)]],device const uint *start [[buffer(1)]],
 device float *work [[buffer(2)]],device float *out [[buffer(3)]],
 device const float *a [[buffer(4)]],device const float *b [[buffer(5)]],
 device const float *c [[buffer(6)]],device const float *d [[buffer(7)]],
 device const float *e [[buffer(8)]],device const float *f [[buffer(9)]],
 device const float *g [[buffer(10)]],device const float *h [[buffer(11)]],
 constant uint* strides [[buffer(12)]],uint2 grid [[thread_position_in_grid]]){
 // The instruction stream and cell offsets belong to the shared plan.
 uint i=grid.x,lane=grid.y;
 work+=lane*strides[2];out+=lane*strides[3];
 a+=lane*strides[4];b+=lane*strides[5];c+=lane*strides[6];d+=lane*strides[7];
 e+=lane*strides[8];f+=lane*strides[9];g+=lane*strides[10];h+=lane*strides[11];
 for(uint j=start[i];j<start[i+1];j++){
    uint4 op=code[j];
    float x=op.x>1?work[op.y]:0,y=(op.x>=2 && op.x<=5)?work[op.z]:0,v=0;
    switch(op.x){
      case 0:v=as_type<float>(op.y);break;
      case 1:switch(op.y){
          case 0:v=a[op.z];break;case 1:v=b[op.z];break;case 2:v=c[op.z];break;case 3:v=d[op.z];break;
          case 4:v=e[op.z];break;case 5:v=f[op.z];break;case 6:v=g[op.z];break;case 7:v=h[op.z];break;
        }break;
      case 2:v=x+y;break;case 3:v=x-y;break;case 4:v=x*y;break;case 5:v=x/y;break;
      case 6:v=-x;break;case 7:v=max(0.f,x);break;case 8:v=x/(1+exp(-x));break;
      case 9:v=tanh(x);break;case 10:v=exp(x);break;case 11:v=log(x);break;case 12:v=sqrt(x);break;
    }
    work[j]=v;
 }
 out[i]=work[start[i+1]-1];
}
kernel void expressionBack(device const uint4 *code [[buffer(0)]],device const uint *start [[buffer(1)]],
 device const float *work [[buffer(2)]],device const float *grad [[buffer(3)]],
 device float *delta [[buffer(4)]],constant uint* strides [[buffer(12)]],
 uint2 grid [[thread_position_in_grid]]){
 uint i=grid.x,lane=grid.y;
 work+=lane*strides[2];grad+=lane*strides[3];delta+=lane*strides[4];
 delta[start[i+1]-1]=grad[i];
 for(uint k=start[i+1];k>start[i];k--){
    uint j=k-1;
    uint4 op=code[j];
    if(op.x<2) continue;
    float x=work[op.y],y=op.x<=5?work[op.z]:0,v=work[j],d=delta[j];
    switch(op.x){
      case 2:delta[op.y]=d;delta[op.z]=d;break;
      case 3:delta[op.y]=d;delta[op.z]=-d;break;
      case 4:delta[op.y]=d*y;delta[op.z]=d*x;break;
      case 5:delta[op.y]=d/y;delta[op.z]=-d*v/y;break;
      case 6:delta[op.y]=-d;break;
      case 7:delta[op.y]=x>0?d:0;break;
      case 8:{float s=1/(1+exp(-x));delta[op.y]=d*(s+v*(1-s));break;}
      case 9:delta[op.y]=d*(1-v*v);break;
      case 10:delta[op.y]=d*v;break;
      case 11:delta[op.y]=d/x;break;
      case 12:delta[op.y]=0.5f*d/v;break;
    }
 }
}
kernel void expressionGather(device const uint *refs [[buffer(0)]],device const float *delta [[buffer(1)]],
 device float *dx [[buffer(2)]],constant uint* strides [[buffer(12)]],
 uint2 grid [[thread_position_in_grid]]){
 uint i=grid.x,lane=grid.y;
 delta+=lane*strides[1];dx+=lane*strides[2];
 uint start=refs[i],end=refs[i+1];
 if(start==end)return;
 float d=0;
 for(uint j=start;j<end;j++)d+=delta[refs[j]];
 dx[i]+=d;
}

// Combine the per-hole binary keep masks before any contextual computation.
kernel void mergeKeep(device float* x [[buffer(0)]],constant uint4& dims [[buffer(1)]],
 uint i [[thread_position_in_grid]]) {
    float keep=i<dims.z ? x[i]:0.f;
    for(uint lane=1;lane<dims.y;lane++)keep*=x[lane*dims.x+i];
    x[i]=keep;
}
// Fold the adjoints at the readout/encoder boundary. Propagate the sum
// through the shared encoder once. Only the final parameter reduction divides.
kernel void sumLanes(device float* g [[buffer(0)]],constant uint2& dim [[buffer(1)]],
 uint i [[thread_position_in_grid]]) {
    float sum=g[i];
    for(uint j=1;j<dim.y;j++)sum+=g[j*dim.x+i];
    g[i]=sum;
}
