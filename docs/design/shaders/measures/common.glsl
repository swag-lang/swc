// Types, buffers and vector functions of `lights.comp`, in the shapes that a macro chooses:
// `SCALAR` for separate floats, `WORDS` for buffers of `u32`, `COREMATH` for `length` and `normalized`
// as `Core.Math.Vector3` writes them.
#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_scalar_block_layout : require
layout(local_size_x=64) in;
layout(push_constant,std430) uniform P { mat4 m; vec4 eye; uint lights, count, surf, dst; } pc;
#ifdef SCALAR
struct V3{float x,y,z;}; struct V4{float x,y,z,w;};
V3 v3(float a,float b,float c){return V3(a,b,c);}
V3 add(V3 a,V3 b){return V3(a.x+b.x,a.y+b.y,a.z+b.z);}
V3 sub(V3 a,V3 b){return V3(a.x-b.x,a.y-b.y,a.z-b.z);}
V3 mul(V3 a,V3 b){return V3(a.x*b.x,a.y*b.y,a.z*b.z);}
V3 mul(V3 a,float b){return V3(a.x*b,a.y*b,a.z*b);}
float dot3(V3 a,V3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
#else
#define V3 vec3
#define V4 vec4
#define v3 vec3
vec3 add(vec3 a,vec3 b){return a+b;}
vec3 sub(vec3 a,vec3 b){return a-b;}
vec3 mul(vec3 a,vec3 b){return a*b;}
vec3 mul(vec3 a,float b){return a*b;}
float dot3(vec3 a,vec3 b){return dot(a,b);}
#endif
#ifdef COREMATH
// Core.Math.Vector3.length and normalized, as written today
float len3(V3 v){
 if(isnan(v.x)||isnan(v.y)||isnan(v.z)) return uintBitsToFloat(0x7fc00000u);
 if(isinf(v.x)||isinf(v.y)||isinf(v.z)) return uintBitsToFloat(0x7f800000u);
 float s=max(abs(v.x),max(abs(v.y),abs(v.z))); if(s==0) return 0;
 return s*sqrt((v.x/s)*(v.x/s)+(v.y/s)*(v.y/s)+(v.z/s)*(v.z/s)); }
V3 norm3(V3 v){ float s=max(abs(v.x),max(abs(v.y),abs(v.z))); float x=v.x/s,y=v.y/s,z=v.z/s; float n=sqrt(x*x+y*y+z*z); return v3(x/n,y/n,z/n);}
#elif defined(SCALAR)
float len3(V3 v){return sqrt(dot3(v,v));}
V3 norm3(V3 v){return mul(v,inversesqrt(dot3(v,v)));}
#else
float len3(vec3 v){return length(v);}
vec3 norm3(vec3 v){return normalize(v);}
#endif
struct L{V3 pos; float range; V3 color; float cone; V3 dir; float bias;};
struct S{V3 pos; float rough; V3 n; float metal; V3 albedo; float ao;};
#ifdef WORDS
layout(std430,set=0,binding=2) buffer B{uint d[];} b[];
#define F(h,i) uintBitsToFloat(b[nonuniformEXT(h)].d[i])
V3 l3(uint h,uint i){return v3(F(h,i),F(h,i+1),F(h,i+2));}
L light(uint i){uint o=i*12;uint h=pc.lights;L l;l.pos=l3(h,o);l.range=F(h,o+3);l.color=l3(h,o+4);l.cone=F(h,o+7);l.dir=l3(h,o+8);l.bias=F(h,o+11);return l;}
S surf(uint i){uint o=i*12;uint h=pc.surf;S l;l.pos=l3(h,o);l.rough=F(h,o+3);l.n=l3(h,o+4);l.metal=F(h,o+7);l.albedo=l3(h,o+8);l.ao=F(h,o+11);return l;}
void store(uint i,V3 c){uint o=i*4;b[pc.dst].d[o]=floatBitsToUint(c.x);b[pc.dst].d[o+1]=floatBitsToUint(c.y);b[pc.dst].d[o+2]=floatBitsToUint(c.z);b[pc.dst].d[o+3]=0x3f800000u;}
#else
layout(scalar,set=0,binding=2) buffer BL{L d[];} bl[];
layout(scalar,set=0,binding=2) buffer BS{S d[];} bs[];
layout(std430,set=0,binding=2) buffer BD{vec4 d[];} bd[];
L light(uint i){return bl[pc.lights].d[i];}
S surf(uint i){return bs[pc.surf].d[i];}
void store(uint i,V3 c){bd[pc.dst].d[i]=vec4(c.x,c.y,c.z,1);}
#endif
