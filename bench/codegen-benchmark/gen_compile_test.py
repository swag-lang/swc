import sys
n=int(sys.argv[1]); out=sys.argv[2]
def p(i): return (i*7919+13)%97+3, (i*104729+5)%251+1, (i%5)+1
c=["#include <stdio.h>\n#include <stdint.h>"]; r=[]; g=["package main\nimport \"fmt\""]; s=[]
for i in range(n):
    m,k,sh=p(i)
    c.append(f"__attribute__((noinline)) static uint64_t g{i}(uint64_t a){{ uint64_t x=a^{i}u; for(int k=0;k<4;k++){{ x=x*{m}u+{k}u; x^=x>>{sh}; }} if((x&1)==1) x+={i}u; return x; }}")
    r.append(f"#[inline(never)] fn g{i}(a:u64)->u64{{ let mut x=a^{i}u64; for _ in 0..4 {{ x=x.wrapping_mul({m}).wrapping_add({k}); x^=x>>{sh}; }} if (x&1)==1 {{ x=x.wrapping_add({i}); }} x }}")
    g.append(f"//go:noinline\nfunc g{i}(a uint64) uint64 {{ x:=a^{i}; for k:=0;k<4;k++ {{ x=x*{m}+{k}; x^=x>>{sh} }}; if (x&1)==1 {{ x+={i} }}; return x }}")
    s.append(f"#[Swag.NoInline]\nfunc g{i}(a: u64)->u64\n{{\n    var x = a ^ {i}\n    for _ in 4\n    {{\n        x = x * {m} + {k}\n        x ^= x >> {sh}\n    }}\n\n    if (x & 1) == 1\n    {{\n        x += {i}\n    }}\n\n    return x\n}}\n")
calls=lambda f: "".join(f(i) for i in range(n))
c.append("int main(void){ uint64_t t=0; "+"".join(f"t+=g{i}({i}u); " for i in range(n))+"printf(\"%llu\\n\",(unsigned long long)t); return 0; }")
r.append("fn main(){ let mut t:u64=0; "+"".join(f"t=t.wrapping_add(g{i}({i})); " for i in range(n))+"println!(\"{}\",t); }")
g.append("func main(){ var t uint64; "+"".join(f"t+=g{i}({i}); " for i in range(n))+"fmt.Println(t) }")
s.append("#main\n{\n    var t = 0_u64\n"+"".join(f"    t += g{i}({i})\n" for i in range(n))+"    Swag.print(t, \"\\n\")\n}\n")
open(out+"/gen.c","w").write("\n".join(c)); open(out+"/gen.rs","w").write("\n".join(r)); open(out+"/gen.go","w").write("\n".join(g)); open(out+"/gen.swg","w").write("\n".join(s))
