#!/usr/bin/env python3
"""Builds the SPIR-V fixtures of the SoftGpu.Spirv tests.

Every case below holds the GLSL body of a compute shader, the words it reads per invocation, and a
numpy/python reference that computes the exact expected words of the output. Running this script
writes <case>.comp, compiles it with glslangValidator into <case>.spv, and writes the test file
../../cases/functional/spirv.generated.swg that holds the inputs and the expected words.

    python3 build.py

The compile command is the one of the README: glslangValidator -V --target-env vulkan1.3 -S comp.
"""
import struct, subprocess, sys, os
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
LANES = 8
f32 = np.float32


def fb(x):
    return struct.unpack('<I', struct.pack('<f', float(f32(x))))[0]


def bf(u):
    return f32(struct.unpack('<f', struct.pack('<I', u & 0xFFFFFFFF))[0])


def s32(u):
    u &= 0xFFFFFFFF
    return u - (1 << 32) if u & 0x80000000 else u


def u32(v):
    return v & 0xFFFFFFFF


PRELUDE = """#version 450
%(PRE)s
layout(local_size_x = 8) in;
layout(std430, set = 0, binding = 0) readonly buffer In { uint d[]; } inb;
layout(std430, set = 0, binding = 1) buffer Out { uint r[]; } outb;
#define IN(k) inb.d[gl_GlobalInvocationID.x * %(K)du + (k)]
#define inF(k) uintBitsToFloat(IN(k))
#define inU(k) IN(k)
#define inI(k) int(IN(k))
void put(inout uint o, float v) { outb.r[gl_GlobalInvocationID.x * %(M)du + o] = floatBitsToUint(v); o++; }
void put(inout uint o, uint v) { outb.r[gl_GlobalInvocationID.x * %(M)du + o] = v; o++; }
void put(inout uint o, int v) { outb.r[gl_GlobalInvocationID.x * %(M)du + o] = uint(v); o++; }
void put(inout uint o, bool v) { outb.r[gl_GlobalInvocationID.x * %(M)du + o] = v ? 1u : 0u; o++; }
void put(inout uint o, vec2 v) { put(o, v.x); put(o, v.y); }
void put(inout uint o, vec3 v) { put(o, v.x); put(o, v.y); put(o, v.z); }
void put(inout uint o, vec4 v) { put(o, v.x); put(o, v.y); put(o, v.z); put(o, v.w); }
void put(inout uint o, ivec2 v) { put(o, v.x); put(o, v.y); }
void put(inout uint o, ivec3 v) { put(o, v.x); put(o, v.y); put(o, v.z); }
void put(inout uint o, ivec4 v) { put(o, v.x); put(o, v.y); put(o, v.z); put(o, v.w); }
void put(inout uint o, uvec2 v) { put(o, v.x); put(o, v.y); }
void put(inout uint o, uvec3 v) { put(o, v.x); put(o, v.y); put(o, v.z); }
void put(inout uint o, uvec4 v) { put(o, v.x); put(o, v.y); put(o, v.z); put(o, v.w); }
void put(inout uint o, mat2 m) { put(o, m[0]); put(o, m[1]); }
void put(inout uint o, mat3 m) { put(o, m[0]); put(o, m[1]); put(o, m[2]); }
void put(inout uint o, mat4 m) { put(o, m[0]); put(o, m[1]); put(o, m[2]); put(o, m[3]); }
%(EXTRA)s
void main()
{
    uint o = 0u;
%(BODY)s
}
"""

CASES = []


def case(name, nin, body, ref, inputs, extra="", tolerance=None, pre=""):
    CASES.append(dict(name=name, nin=nin, body=body, ref=ref, inputs=inputs, extra=extra, tol=tolerance, pre=pre))


# ---------------------------------------------------------------- float arithmetic
FA = [1.5, -2.25, 0.1, 3.0e7, -0.0, 2.5, 7.0, -100.5]
FB = [0.5, 3.0, -0.3, 2.0, 5.0, 1.0e3, -2.0, 33.25]
FC = [0.25, 0.75, -1.5, 4.0, 0.5, 0.125, 2.0, 0.0625]


def lanes3(a, b, c):
    return [[fb(a[i]), fb(b[i]), fb(c[i])] for i in range(LANES)]


def ref_farith(w):
    a, b, c = bf(w[0]), bf(w[1]), bf(w[2])
    with np.errstate(all='ignore'):
        m = f32(a - f32(b * np.floor(f32(a / b))))
        return [fb(f32(a + b)), fb(f32(a - b)), fb(f32(a * b)), fb(f32(a / b)), fb(-a), fb(m),
                fb(f32(f32(a * b) + c)), fb(f32(f32(a + b) * c))]


case("farith", 3, """    float a = inF(0u), b = inF(1u), c = inF(2u);
    put(o, a + b); put(o, a - b); put(o, a * b); put(o, a / b); put(o, -a); put(o, mod(a, b));
    put(o, a * b + c); put(o, (a + b) * c);""", ref_farith, lanes3(FA, FB, FC))


def rne_half(x):
    # Round half away from zero.
    return f32(np.sign(x) * np.floor(f32(abs(x) + f32(0.5)))) if abs(x) < 8388608 else x


def ref_fmath(w):
    a, b, c = bf(w[0]), bf(w[1]), bf(w[2])
    lo, hi = (b, c) if b <= c else (c, b)
    with np.errstate(all='ignore'):
        sgn = f32(1) if a > 0 else (f32(-1) if a < 0 else f32(0))
        fl = np.floor(a)
        t = f32(f32(a - f32(-1)) / f32(f32(1) - f32(-1)))
        t = min(max(t, f32(0)), f32(1))
        ss = f32(f32(t * t) * f32(f32(3) - f32(f32(2) * t)))
        mn = b if b < a else a
        mx = b if a < b else a
        o = [fb(fl), fb(np.ceil(a)), fb(f32(a - fl)), fb(np.trunc(a)), fb(rne_half(a)), fb(np.rint(a)),
             fb(abs(a)), fb(sgn), fb(np.sqrt(f32(abs(a)))), fb(f32(np.float64(1) / np.sqrt(np.float64(f32(abs(a) + f32(1)))))),
             fb(mn), fb(mx),
             fb(min(max(a, f32(-1)), f32(1))),
             fb(min(max(a, lo), hi)),
             fb(f32(f32(a * f32(f32(1) - c)) + f32(b * c))),
             fb(ss),
             fb(f32(0) if a < b else f32(1)),
             fb(f32(np.float64(a) * np.float64(b) + np.float64(c)))]
    return o


FA2 = [1.5, -2.5, 0.1, 3.0e7, 0.0, 2.5, 7.0, -100.5]
case("fmath", 3, """    float a = inF(0u), b = inF(1u), c = inF(2u);
    put(o, floor(a)); put(o, ceil(a)); put(o, fract(a)); put(o, trunc(a)); put(o, round(a)); put(o, roundEven(a));
    put(o, abs(a)); put(o, sign(a)); put(o, sqrt(abs(a))); put(o, inversesqrt(abs(a) + 1.0));
    put(o, min(a, b)); put(o, max(a, b)); put(o, clamp(a, -1.0, 1.0)); put(o, clamp(a, min(b, c), max(b, c)));
    put(o, mix(a, b, c)); put(o, smoothstep(-1.0, 1.0, a)); put(o, step(b, a)); put(o, fma(a, b, c));""",
     ref_fmath, lanes3(FA2, FB, FC))

# ---------------------------------------------------------------- float comparisons
NAN = 0x7FC00000
INF = 0x7F800000
NINF = 0xFF800000
CA = [fb(1), fb(2), NAN, INF, NINF, fb(0), 0x80000000, fb(5)]
CB = [fb(1), fb(1), fb(1), INF, INF, 0x80000000, 0, NAN]


def ref_fcmp(w):
    a, b = bf(w[0]), bf(w[1])
    with np.errstate(all='ignore'):
        return [int(a < b), int(a <= b), int(a > b), int(a >= b), int(a == b), int(a != b),
                int(bool(np.isnan(a))), int(bool(np.isinf(a))), int(bool(np.isnan(a) or np.isnan(b)))]


case("fcmp", 2, """    float a = inF(0u), b = inF(1u);
    put(o, a < b); put(o, a <= b); put(o, a > b); put(o, a >= b); put(o, a == b); put(o, a != b);
    put(o, isnan(a)); put(o, isinf(a)); put(o, isnan(a) || isnan(b));""",
     ref_fcmp, [[CA[i], CB[i]] for i in range(LANES)])

# ---------------------------------------------------------------- integer arithmetic
IA = [7, -7, 100, -100, 0x7FFFFFFF, -2147483648, 13, -1]
IB = [3, 3, -7, -7, 2, 2, 5, 5]


def cdiv(a, b):
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


def ref_iarith(w):
    a, b = s32(w[0]), s32(w[1])
    return [u32(a + b), u32(a - b), u32(a * b), u32(cdiv(a, b)), u32(a % b), u32(-a),
            u32(abs(a)), u32((a > 0) - (a < 0)), u32(min(a, b)), u32(max(a, b)), u32(min(max(a, -50), 50)),
            int(a < b), int(a <= b), int(a > b), int(a >= b), int(a == b), int(a != b)]


case("iarith", 2, """    int a = inI(0u), b = inI(1u);
    put(o, a + b); put(o, a - b); put(o, a * b); put(o, a / b); put(o, a % b); put(o, -a);
    put(o, abs(a)); put(o, sign(a)); put(o, min(a, b)); put(o, max(a, b)); put(o, clamp(a, -50, 50));
    put(o, a < b); put(o, a <= b); put(o, a > b); put(o, a >= b); put(o, a == b); put(o, a != b);""",
     ref_iarith, [[u32(IA[i]), u32(IB[i])] for i in range(LANES)])

UA = [7, 0xFFFFFFF9, 100, 0x80000000, 0xFFFFFFFF, 0, 13, 0x12345678]
UB = [3, 3, 7, 7, 2, 5, 13, 0x1000]


def ref_uarith(w):
    a, b = w[0], w[1]
    return [u32(a + b), u32(a - b), u32(a * b), a // b, a % b, min(a, b), max(a, b), min(max(a, 10), 1000),
            int(a < b), int(a <= b), int(a > b), int(a >= b), int(a == b), int(a != b), u32(-a)]


case("uarith", 2, """    uint a = inU(0u), b = inU(1u);
    put(o, a + b); put(o, a - b); put(o, a * b); put(o, a / b); put(o, a % b); put(o, min(a, b)); put(o, max(a, b));
    put(o, clamp(a, 10u, 1000u));
    put(o, a < b); put(o, a <= b); put(o, a > b); put(o, a >= b); put(o, a == b); put(o, a != b); put(o, -a);""",
     ref_uarith, [[UA[i], UB[i]] for i in range(LANES)])

# ---------------------------------------------------------------- bit operations
BA = [0x00000000, 0xFFFFFFFF, 0x80000001, 0x12345678, 0xDEADBEEF, 0x0000FF00, 0x7FFFFFFF, 0x00000100]
BB = [0xFFFFFFFF, 0x0000FFFF, 0x00000003, 0x0F0F0F0F, 0x00000020 | 5, 0x0000000C, 0x80000000, 0x00000007]


def sar(v, n):
    return u32(s32(v) >> n)


def bitrev(v):
    return int('{:032b}'.format(v)[::-1], 2)


def findmsb_u(v):
    return -1 if v == 0 else v.bit_length() - 1


def findmsb_s(v):
    sv = s32(v)
    if sv < 0:
        v = u32(~v)
    return -1 if v == 0 else v.bit_length() - 1


def findlsb(v):
    return -1 if v == 0 else (v & -v).bit_length() - 1


def ref_bits(w):
    a, b = w[0], w[1]
    sh = b & 31
    sa = s32(a)
    ext_s = s32(((a >> 3) & 0x7F) | (0xFFFFFF80 if (a >> 3) & 0x40 else 0))
    ext_u = (a >> 5) & 0x1FF
    mask = ((1 << 8) - 1) << 4
    ins = (a & ~mask & 0xFFFFFFFF) | ((b << 4) & mask)
    c = 1
    uadd = u32(a + b)
    carry = int(a + b > 0xFFFFFFFF)
    usub = u32(a - b)
    borrow = int(a < b)
    prod = a * b
    iprod = s32(a) * s32(b)
    return [a & b, a | b, a ^ b, u32(~a), u32(a << sh), sar(a, sh), a >> sh, u32(ext_s), ext_u, ins, bitrev(a),
            bin(a).count('1'), u32(findlsb(a)), u32(findmsb_u(a)), u32(findmsb_s(a)),
            uadd, carry, usub, borrow, u32(prod >> 32), u32(prod), u32(iprod >> 32), u32(iprod)]


case("bits", 2, """    uint a = inU(0u), b = inU(1u);
    uint sh = b & 31u;
    int sa = int(a);
    put(o, a & b); put(o, a | b); put(o, a ^ b); put(o, ~a); put(o, a << sh); put(o, sa >> int(sh)); put(o, a >> sh);
    put(o, bitfieldExtract(sa, 3, 7)); put(o, bitfieldExtract(a, 5, 9)); put(o, bitfieldInsert(a, b, 4, 8));
    put(o, bitfieldReverse(a)); put(o, bitCount(a)); put(o, findLSB(a)); put(o, findMSB(a)); put(o, findMSB(sa));
    uint carry, borrow, hi, lo;
    int ihi, ilo;
    put(o, uaddCarry(a, b, carry)); put(o, carry); put(o, usubBorrow(a, b, borrow)); put(o, borrow);
    umulExtended(a, b, hi, lo); put(o, hi); put(o, lo);
    imulExtended(sa, int(b), ihi, ilo); put(o, ihi); put(o, ilo);""",
     ref_bits, [[BA[i], BB[i]] for i in range(LANES)])

# ---------------------------------------------------------------- conversions and packing
CV = [[1.7, -2.3, 0.3, 0.9], [100.25, -0.7, 0.55, -0.2], [0.0, 1.0, 0.5, 0.25], [-1.0, 3.5, 1.0e-5, 0.99],
      [12345.6, -8.4, 0.1, 0.8], [2.0, -2.0, 0.6, 0.45], [0.001, 65504.0, 0.125, 1.5], [-7.5, 0.33, 0.77, 0.02]]


def half_bits(x):
    return int(np.array([x], dtype=np.float32).astype(np.float16).view(np.uint16)[0])


def half_val(h):
    return f32(np.array([h], dtype=np.uint16).view(np.float16).astype(np.float32)[0])


def unorm(x, s):
    x = min(max(f32(x), f32(0)), f32(1))
    return int(np.rint(f32(x * f32(s))))


def snorm(x, s):
    x = min(max(f32(x), f32(-1)), f32(1))
    return int(np.rint(f32(x * f32(s))))


def ref_conv(w):
    a, b, c, d = [bf(x) for x in w]
    out = [u32(int(np.trunc(a))), u32(int(abs(np.trunc(a)))), fb(f32(int(np.trunc(a)))), fb(f32(int(abs(np.trunc(a))))),
           int(a != 0), fb(a), w[0], fb(a)]
    h = half_bits(a) | (half_bits(b) << 16)
    out += [h, fb(half_val(h & 0xFFFF)), fb(half_val(h >> 16))]
    p = unorm(a, 255) | (unorm(b, 255) << 8) | (unorm(c, 255) << 16) | (unorm(d, 255) << 24)
    out += [p] + [fb(f32((p >> (8 * i)) & 0xFF) / f32(255)) for i in range(4)]
    p = (snorm(a, 127) & 0xFF) | ((snorm(b, 127) & 0xFF) << 8) | ((snorm(c, 127) & 0xFF) << 16) | ((snorm(d, 127) & 0xFF) << 24)
    out += [p]
    for i in range(4):
        v = (p >> (8 * i)) & 0xFF
        v = v - 256 if v & 0x80 else v
        out.append(fb(max(f32(v) / f32(127), f32(-1))))
    p = unorm(a, 65535) | (unorm(b, 65535) << 16)
    out += [p, fb(f32(p & 0xFFFF) / f32(65535)), fb(f32(p >> 16) / f32(65535))]
    p = (snorm(c, 32767) & 0xFFFF) | ((snorm(d, 32767) & 0xFFFF) << 16)
    out += [p]
    for v in (p & 0xFFFF, p >> 16):
        v = v - 65536 if v & 0x8000 else v
        out.append(fb(max(f32(v) / f32(32767), f32(-1))))
    return out


case("conv", 4, """    float a = inF(0u), b = inF(1u), c = inF(2u), d = inF(3u);
    put(o, int(a)); put(o, uint(abs(a))); put(o, float(int(a))); put(o, float(uint(abs(a)))); put(o, a != 0.0);
    put(o, uintBitsToFloat(floatBitsToUint(a))); put(o, floatBitsToInt(a)); put(o, intBitsToFloat(floatBitsToInt(a)));
    uint h = packHalf2x16(vec2(a, b)); put(o, h); put(o, unpackHalf2x16(h));
    uint p = packUnorm4x8(vec4(a, b, c, d)); put(o, p); put(o, unpackUnorm4x8(p));
    p = packSnorm4x8(vec4(a, b, c, d)); put(o, p); put(o, unpackSnorm4x8(p));
    p = packUnorm2x16(vec2(a, b)); put(o, p); put(o, unpackUnorm2x16(p));
    p = packSnorm2x16(vec2(c, d)); put(o, p); put(o, unpackSnorm2x16(p));""",
     ref_conv, [[fb(x) for x in CV[i]] for i in range(LANES)])
# float(int) of a out-of-spec: floatBitsToInt(a) is written as int, not float: handled by `put(o, int)`.


# ---------------------------------------------------------------- vectors
VA = [[1.0, 2.0, 3.0], [-1.5, 0.5, 2.25], [0.0, 0.0, 1.0], [10.0, -3.0, 0.25], [0.3, 0.4, 0.5], [-2.0, -2.0, -2.0],
      [100.0, 0.001, 7.0], [1.0, 0.0, 0.0]]
VB = [[4.0, 5.0, 6.0], [0.25, -1.0, 3.0], [0.0, 1.0, 0.0], [1.0, 1.0, 1.0], [0.6, -0.1, 0.2], [2.0, 4.0, -8.0],
      [0.5, 200.0, -1.0], [0.0, 1.0, 0.0]]


def vdot(a, b):
    s = f32(a[0] * b[0])
    for i in range(1, len(a)):
        s = f32(s + f32(a[i] * b[i]))
    return s


def ref_vec(w):
    a = [bf(x) for x in w[0:3]]
    b = [bf(x) for x in w[3:6]]
    a = [f32(x) for x in a]
    b = [f32(x) for x in b]
    out = []
    out.append(fb(vdot(a, b)))
    out += [fb(f32(a[1] * b[2]) - f32(a[2] * b[1])), fb(f32(a[2] * b[0]) - f32(a[0] * b[2])), fb(f32(a[0] * b[1]) - f32(a[1] * b[0]))]
    ln = np.sqrt(vdot(a, a))
    out.append(fb(ln))
    out += [fb(f32(x / ln)) for x in a]
    diff = [f32(x - y) for x, y in zip(a, b)]
    out.append(fb(np.sqrt(vdot(diff, diff))))
    d = vdot(b, a)
    t = f32(f32(2) * d)
    out += [fb(f32(x - f32(t * y))) for x, y in zip(a, b)]
    out += [fb(x) if vdot(b, a) < 0 else fb(-x) for x in a]  # faceforward(a, b, a): dot(Nref, I) with N=a, I=b, Nref=a
    eta = f32(0.5)
    k = f32(f32(1) - f32(f32(eta * eta) * f32(f32(1) - f32(d * d))))
    if k < 0:
        out += [0, 0, 0]
    else:
        tt = f32(f32(eta * d) + np.sqrt(k))
        out += [fb(f32(f32(eta * x) - f32(tt * y))) for x, y in zip(a, b)]
    out += [fb(f32(x + y)) for x, y in zip(a, b)] + [fb(f32(x * f32(2))) for x in a]
    out += [fb(a[2]), fb(a[0]), fb(a[0]), fb(a[0]), fb(b[2]), fb(b[2]), fb(a[1])]
    return out


case("vec", 6, """    vec3 a = vec3(inF(0u), inF(1u), inF(2u)), b = vec3(inF(3u), inF(4u), inF(5u));
    put(o, dot(a, b)); put(o, cross(a, b)); put(o, length(a)); put(o, normalize(a)); put(o, distance(a, b));
    put(o, reflect(a, b)); put(o, faceforward(a, b, a)); put(o, refract(a, b, 0.5)); put(o, a + b); put(o, a * 2.0);
    put(o, a.zxy.xy); put(o, vec2(a.xx)); put(o, b.zz); put(o, a.y);""",
     ref_vec, [[fb(x) for x in VA[i] + VB[i]] for i in range(LANES)])


# ---------------------------------------------------------------- matrices
rng = np.random.RandomState(7)


def rmat(n, boost=3.0):
    m = (rng.randint(-8, 9, size=(n, n)) / 4.0).astype(np.float64)
    m += np.eye(n) * boost
    return m  # m[row][col]


def flat_cols(m):
    # Column-major float words.
    return [fb(m[r][c]) for c in range(m.shape[1]) for r in range(m.shape[0])]


def lane_mat4_inputs():
    lanes = []
    for l in range(LANES):
        m = rmat(4)
        m2 = rmat(4, 1.0)
        v = rng.randint(-8, 9, size=4) / 2.0
        lanes.append(flat_cols(m) + flat_cols(m2) + [fb(x) for x in v])
    return lanes


def cols(w, n, base=0):
    return [[bf(w[base + c * n + r]) for r in range(n)] for c in range(n)]


def matvec(m, v):
    n = len(v)
    out = []
    for r in range(len(m[0])):
        s = f32(m[0][r] * v[0])
        for c in range(1, n):
            s = f32(s + f32(m[c][r] * v[c]))
        out.append(s)
    return out


def vecmat(v, m):
    return [vdot(v, m[c]) for c in range(len(m))]


def ref_mat(w):
    m = cols(w, 4, 0)
    m2 = cols(w, 4, 16)
    v = [bf(x) for x in w[32:36]]
    out = [fb(x) for x in matvec(m, v)]
    out += [fb(x) for x in vecmat(v, m)]
    for c in range(4):
        out += [fb(x) for x in matvec(m, m2[c])]
    for c in range(4):
        out += [fb(m[c][r]) for r in range(4)] if False else []
    out += [fb(m[c][1]) for c in range(4)]  # transpose(m)[1]
    out += [fb(f32(x * f32(2))) for c in range(4) for x in m[c]]
    out += [fb(f32(x + y)) for c in range(4) for x, y in zip(m[c], m2[c])]
    out += [fb(f32(x - y)) for c in range(4) for x, y in zip(m[c], m2[c])]
    out += [fb(f32(x * y)) for c in range(4) for x, y in zip(m[c], m2[c])]
    out += [fb(f32(v[r] * v[c])) for c in range(4) for r in range(4)]
    m3 = [m[c][:3] for c in range(3)]
    out += [fb(x) for x in matvec(m3, v[:3])]
    out += [fb(m[2][3]), fb(v[w[36 - 4 + 0] & 3 if False else 1])]
    return out


case("mat", 36, """    mat4 m = mat4(inF(0u), inF(1u), inF(2u), inF(3u), inF(4u), inF(5u), inF(6u), inF(7u),
                  inF(8u), inF(9u), inF(10u), inF(11u), inF(12u), inF(13u), inF(14u), inF(15u));
    mat4 m2 = mat4(inF(16u), inF(17u), inF(18u), inF(19u), inF(20u), inF(21u), inF(22u), inF(23u),
                   inF(24u), inF(25u), inF(26u), inF(27u), inF(28u), inF(29u), inF(30u), inF(31u));
    vec4 v = vec4(inF(32u), inF(33u), inF(34u), inF(35u));
    put(o, m * v); put(o, v * m); put(o, m * m2); put(o, transpose(m)[1]); put(o, m * 2.0); put(o, m + m2);
    put(o, m - m2); put(o, matrixCompMult(m, m2)); put(o, outerProduct(v, v));
    put(o, mat3(m) * v.xyz); put(o, m[2][3]); put(o, v[int(inU(0u) & 0u) + 1]);""", ref_mat, lane_mat4_inputs())


def ref_inv(w):
    a = np.array(cols(w, 4, 0), dtype=np.float64).T  # a[row][col]
    out = []
    out.append(fb(np.linalg.det(a)))
    out += flat_cols(np.linalg.inv(a))
    a3 = a[:3, :3]
    out.append(fb(np.linalg.det(a3)))
    out += flat_cols(np.linalg.inv(a3))
    a2 = a[:2, :2]
    out.append(fb(np.linalg.det(a2)))
    out += flat_cols(np.linalg.inv(a2))
    return out


case("inv", 16, """    mat4 m = mat4(inF(0u), inF(1u), inF(2u), inF(3u), inF(4u), inF(5u), inF(6u), inF(7u),
                  inF(8u), inF(9u), inF(10u), inF(11u), inF(12u), inF(13u), inF(14u), inF(15u));
    put(o, determinant(m)); put(o, inverse(m));
    mat3 m3 = mat3(m);
    put(o, determinant(m3)); put(o, inverse(m3));
    mat2 m2 = mat2(m);
    put(o, determinant(m2)); put(o, inverse(m2));""", ref_inv,
     [lane_mat4_inputs()[l][:16] for l in range(LANES)], tolerance=2.0e-4)

# ---------------------------------------------------------------- composites, arrays, structs
CI = [[3, 1, 4, 1, 5, 9, 2, 6], [0, 0, 0, 0, 0, 0, 0, 0], [7, 7, 7, 7, 7, 7, 7, 7], [1, 2, 3, 4, 5, 6, 7, 8],
      [9, 8, 7, 6, 5, 4, 3, 2], [2, 7, 1, 8, 2, 8, 1, 8], [5, 5, 0, 0, 5, 5, 0, 0], [8, 6, 4, 2, 1, 3, 5, 7]]


def ref_comp(w):
    k = w[0:8]
    arr = [0] * 8
    for i in range(8):
        arr[(i * 3) & 7] = k[i] + i
    acc = 0
    for i in range(8):
        acc = u32(acc * 31 + arr[i])
    sidx = k[2] & 3
    pts = [[k[i] + j for j in range(3)] for i in range(4)]
    sel = pts[sidx]
    swapped = [pts[3], pts[2], pts[1], pts[0]]
    tot = sum(sum(p) for p in swapped[:2]) + u32(0)
    ba = (k[0] > k[1], k[2] < k[3], k[4] == k[5])
    out = [acc, arr[k[1] & 7], arr[7], sel[0], sel[1], sel[2], tot,
           int(any(ba)), int(all(ba)), int(not ba[0]), u32(k[3]) if ba[1] else u32(k[4]),
           u32(k[0] + k[1]) if ba[0] else u32(k[0] - k[1])]
    # vector select
    sv = [u32(k[0]) if ba[0] else u32(k[4]), u32(k[1]) if ba[1] else u32(k[5]), u32(k[2]) if ba[2] else u32(k[6])]
    out += sv
    # swizzles of a constructed ivec4 / nested constructors
    v = [k[0], k[1], k[2], k[3]]
    out += [v[3], v[2], v[1], v[0], v[1], v[1], k[4], v[0], v[2]]
    return [u32(x) for x in out]


case("composite", 8, """    uint k[8];
    for (uint i = 0u; i < 8u; i++) k[i] = inU(i);
    uint arr[8];
    for (uint i = 0u; i < 8u; i++) arr[0u] = 0u;
    for (uint i = 0u; i < 8u; i++) arr[(i * 3u) & 7u] = k[i] + i;
    uint acc = 0u;
    for (uint i = 0u; i < 8u; i++) acc = acc * 31u + arr[i];
    uint sidx = k[2] & 3u;
    uvec3 pts[4];
    for (uint i = 0u; i < 4u; i++) pts[i] = uvec3(k[i], k[i] + 1u, k[i] + 2u);
    uvec3 sel = pts[sidx];
    uvec3 swapped[4] = uvec3[4](pts[3], pts[2], pts[1], pts[0]);
    uint tot = swapped[0].x + swapped[0].y + swapped[0].z + swapped[1].x + swapped[1].y + swapped[1].z;
    bvec3 ba = bvec3(k[0] > k[1], k[2] < k[3], k[4] == k[5]);
    put(o, acc); put(o, arr[k[1] & 7u]); put(o, arr[7]); put(o, sel); put(o, tot);
    put(o, any(ba)); put(o, all(ba)); put(o, !ba.x); put(o, ba.y ? k[3] : k[4]);
    put(o, ba.x ? k[0] + k[1] : k[0] - k[1]);
    put(o, mix(uvec3(k[4], k[5], k[6]), uvec3(k[0], k[1], k[2]), ba));
    uvec4 v = uvec4(k[0], k[1], k[2], k[3]);
    put(o, v.wzyx); put(o, v.yy); put(o, k[4]); put(o, uvec2(v.x, v.z));""",
     ref_comp, [[u32(x) for x in CI[i]] for i in range(LANES)])


# ---------------------------------------------------------------- control flow
CF_EXTRA = """
uint collatz(uint n) { uint s = 0u; while (n != 1u && s < 500u) { n = (n & 1u) != 0u ? 3u * n + 1u : n >> 1u; s++; } return s; }
int nested(int n)
{
    int t = 0;
    for (int i = 0; i < n; i++)
    {
        for (int j = 0; j <= i; j++)
        {
            if (((i ^ j) & 1) == 1) continue;
            if (i * j > 30) break;
            t += i * j;
        }
    }
    return t;
}
int sw(int x)
{
    switch (x & 7)
    {
    case 0: return 10;
    case 1:
    case 2: x += 5; break;
    case 3: x *= 2;
    case 4: x -= 1; break;
    default: x = -x;
    }
    return x;
}
float early(float a)
{
    if (a < 0.0) return -1.0;
    for (int i = 0; i < 10; i++) { a *= 1.5; if (a > 20.0) return a; }
    return 0.0;
}
void swapIO(inout int a, inout int b, out int s) { int t = a; a = b; b = t; s = a + b; }
uint gcd(uint a, uint b) { while (b != 0u) { uint t = a % b; a = b; b = t; } return a; }
int dowhile(int n) { int c = 0; do { c += n; n -= 3; } while (n > 0); return c; }
bool tick(inout int c, bool v) { c++; return v; }
"""


def ref_cf(w):
    n = w[0]
    out = []
    # collatz
    m, s_ = n, 0
    while m != 1 and s_ < 500:
        m = u32(3 * m + 1) if m & 1 else m >> 1
        s_ += 1
    out.append(s_)
    # nested
    ni, t = s32(n), 0
    for i in range(ni):
        for j in range(i + 1):
            if (i ^ j) & 1:
                continue
            if i * j > 30:
                break
            t += i * j
    out.append(u32(t))
    # switch
    x = s32(n)
    k = x & 7
    if k == 0:
        r = 10
    elif k in (1, 2):
        r = x + 5
    elif k == 3:
        r = x * 2 - 1
    elif k == 4:
        r = x - 1
    else:
        r = -x
    out.append(u32(r))
    # early return
    a = f32(float(n)) - f32(3.0)
    res = None
    if a < 0:
        res = f32(-1.0)
    else:
        for _ in range(10):
            a = f32(a * f32(1.5))
            if a > 20.0:
                res = a
                break
        if res is None:
            res = f32(0.0)
    out.append(fb(res))
    # inout / out parameters
    p, q = s32(n), 7
    p, q = q, p
    out += [u32(p), u32(q), u32(p + q)]
    # gcd
    a_, b_ = u32(n * 12), n + 18
    while b_:
        a_, b_ = b_, a_ % b_
    out.append(a_)
    # do/while
    c, nn = 0, s32(n)
    while True:
        c += nn
        nn -= 3
        if not nn > 0:
            break
    out.append(u32(c))
    # short circuit with side effects
    cnt = 0
    def tick(v):
        nonlocal cnt
        cnt += 1
        return v
    r = (tick(n > 1) and tick(n > 5)) or tick(False)
    out += [int(r), cnt]
    # phi swap
    x, y = s32(n), 3
    for i in range(5):
        x, y = y, x + i
    out += [u32(x), u32(y)]
    return out


case("controlflow", 1, """    uint n = inU(0u);
    put(o, collatz(n)); put(o, nested(int(n))); put(o, sw(int(n))); put(o, early(float(n) - 3.0));
    int p = int(n), q = 7, s;
    swapIO(p, q, s);
    put(o, p); put(o, q); put(o, s);
    put(o, gcd(n * 12u, n + 18u)); put(o, dowhile(int(n)));
    int c = 0;
    bool r = (tick(c, n > 1u) && tick(c, n > 5u)) || tick(c, false);
    put(o, r); put(o, c);
    int x = int(n), y = 3;
    for (int i = 0; i < 5; i++) { int t = x; x = y; y = t + i; }
    put(o, x); put(o, y);""", ref_cf, [[x] for x in [1, 6, 7, 27, 97, 0, 3, 12]], extra=CF_EXTRA)

# ---------------------------------------------------------------- transcendental functions (reproducible math is
# provided by SoftGpu.Det; they are checked against float64 within a tolerance)
TA = [0.1, 0.5, 1.0, 2.0, 3.5, 0.75, 10.0, 0.01]
TB = [0.2, 0.9, -0.5, 1.5, 2.0, -0.25, 0.5, 4.0]


def ref_trans(w):
    a, b = np.float64(bf(w[0])), np.float64(bf(w[1]))
    o = [np.sin(a), np.cos(a), np.tan(a), np.arcsin(b), np.arccos(b), np.arctan(a), np.arctan2(b, a), np.sinh(b), np.cosh(b),
         np.tanh(a), np.arcsinh(a), np.arccosh(a + 1), np.arctanh(b / 4), np.exp(b), np.exp2(a), np.log(a), np.log2(a),
         np.power(a, b), np.sqrt(a)]
    return [fb(x) for x in o]


case("trans", 2, """    float a = inF(0u), b = inF(1u);
    put(o, sin(a)); put(o, cos(a)); put(o, tan(a)); put(o, asin(b)); put(o, acos(b)); put(o, atan(a)); put(o, atan(b, a));
    put(o, sinh(b)); put(o, cosh(b)); put(o, tanh(a)); put(o, asinh(a)); put(o, acosh(a + 1.0)); put(o, atanh(b / 4.0));
    put(o, exp(b)); put(o, exp2(a)); put(o, log(a)); put(o, log2(a)); put(o, pow(a, b)); put(o, sqrt(a));""",
     ref_trans, [[fb(TA[i]), fb(0.0 if False else [0.2, 0.9, -0.5, 0.5, 0.75, -0.25, 0.5, 0.1][i])] for i in range(LANES)], tolerance=3.0e-5)


# ---------------------------------------------------------------- no fused multiply-add
# a * b rounds to 1 + 2^-11 and c is its negation: a fused multiply-add would leave 2^-24 behind.
E = bf(0x3F800800)


def ref_nofma(w):
    a, b, c = bf(w[0]), bf(w[1]), bf(w[2])
    out = [fb(vdot([a, c], [b, f32(1)]))]
    out += [fb(f32(f32(a * f32(1)) * f32(1)) * f32(1))] if False else []
    out.append(fb(f32(f32(a * f32(-1)) - f32(c * b))))                 # cross style a*d - c*b
    out += [fb(x) for x in matvec([[a, f32(0)], [c, f32(0)]], [b, f32(1)])]
    out.append(fb(f32(f32(a * b) + c)))
    out.append(fb(f32(f32(a * f32(f32(1) - f32(0))) + f32(c * f32(0)))))  # mix(a, c, 0)
    t = min(max(f32(b - f32(0)), f32(0)), f32(1))
    out.append(fb(f32(f32(t * t) * f32(f32(3) - f32(f32(2) * t)))))        # smoothstep style
    return out


case("nofma", 3, """    float a = inF(0u), b = inF(1u), c = inF(2u);
    put(o, dot(vec2(a, c), vec2(b, 1.0)));
    put(o, cross(vec3(a, c, 0.0), vec3(b, -1.0, 0.0)).z);
    put(o, mat2(a, 0.0, c, 0.0) * vec2(b, 1.0));
    put(o, a * b + c);
    put(o, mix(a, c, 0.0));
    put(o, smoothstep(0.0, 1.0, b));""", ref_nofma,
     [[0x3F800800, 0x3F800800, 0xBF801000] for _ in range(LANES)])


# ---------------------------------------------------------------- 64-bit integers
M64 = (1 << 64) - 1
I64A = [(0x00000001, 0x00000002), (0xFFFFFFFF, 0xFFFFFFFF), (0x89ABCDEF, 0x01234567), (0x00000000, 0x80000000),
        (0x12345678, 0x00000000), (0xDEADBEEF, 0x0000CAFE), (0x00000003, 0xFFFFFFF0), (0xFFFFFFFE, 0x7FFFFFFF)]
I64B = [(0x00000005, 0x00000000), (0x00000003, 0x00000000), (0x00010001, 0x00000007), (0x00000001, 0x00000001),
        (0x00000040, 0x00000000), (0x0F0F0F0F, 0x00000100), (0x00000007, 0x00000003), (0x00000002, 0x00000000)]


def j64(lo, hi):
    return lo | (hi << 32)


def sgn64(v):
    v &= M64
    return v - (1 << 64) if v >> 63 else v


def words64(v):
    v &= M64
    return [v & 0xFFFFFFFF, v >> 32]


def cdiv64(a, b):
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


def ref_int64(w):
    a, b = j64(w[0], w[1]), j64(w[2], w[3])
    sa, sb = sgn64(a), sgn64(b)
    o = []
    for v in (a + b, a - b, a * b, a // b, a % b, a << (b & 63), a >> (b & 63), sa >> (b & 63), -sa,
              cdiv64(sa, sb), sa - sb * cdiv64(sa, sb), a & b | a ^ b, ~a):
        o += words64(v)
    o += [int(a < b), int(a <= b), int(a > b), int(a >= b), int(a == b), int(a != b), int(sa < sb), int(sa >= sb)]
    for v in (min(a, b), max(a, b), min(sa, sb)):
        o += words64(v)
    o += [a & 0xFFFFFFFF, u32(sa >> 32)]
    o += words64(w[0])
    o += words64(sgn64(s32(w[0])))
    o += [fb(f32(float(a & 0xFFFFFFFFFFFF))), fb(f32(float(sa >> 20)))]
    o += words64(int(f32(float(a & 0xFFFFFFFF)) * f32(65536.0)))
    o += words64(sgn64(-1234))
    o += words64(a + 1) + words64(b + 2) + words64(a * 3)
    o += words64(a if a < b else b)
    o += words64(b if sa < sb else a)
    # Atomics on the last two words of the lane.
    cell = 0
    cell0 = cell
    o += words64(cell0); cell = (cell + a) & M64
    o += words64(cell);  cell = max(cell, b)
    o += words64(cell);  cell = min(cell, a ^ b)
    o += words64(cell);  cell ^= b
    o += words64(cell);  cell = (a + 1) & M64
    o += words64(cell);  cell = b if cell == ((a + 1) & M64) else cell
    o += words64(cell)
    o += words64(cell)   # the final value of the cell, which is also the last pair of words of the lane
    return o


ref_sample = ref_int64([1, 0, 1, 0])
I64M = len(ref_sample)
assert I64M % 2 == 0

case("int64", 4, """    uint64_t a = (uint64_t(inU(1u)) << 32) | uint64_t(inU(0u));
    uint64_t b = (uint64_t(inU(3u)) << 32) | uint64_t(inU(2u));
    int64_t sa = int64_t(a), sb = int64_t(b);
    put(o, a + b); put(o, a - b); put(o, a * b); put(o, a / b); put(o, a % b); put(o, a << (b & 63ul));
    put(o, a >> (b & 63ul)); put(o, uint64_t(sa >> int(b & 63ul))); put(o, uint64_t(-sa));
    put(o, uint64_t(sa / sb)); put(o, uint64_t(sa - sb * (sa / sb))); put(o, a & b | a ^ b); put(o, ~a);
    put(o, a < b); put(o, a <= b); put(o, a > b); put(o, a >= b); put(o, a == b); put(o, a != b); put(o, sa < sb); put(o, sa >= sb);
    put(o, min(a, b)); put(o, max(a, b)); put(o, uint64_t(min(sa, sb)));
    put(o, uint(a)); put(o, uint(sa >> 32));
    put(o, uint64_t(inU(0u))); put(o, uint64_t(int64_t(inI(0u))));
    put(o, float(a & 0xFFFFFFFFFFFFul)); put(o, float(sa >> 20));
    put(o, uint64_t(float(a & 0xFFFFFFFFul) * 65536.0)); put(o, uint64_t(int64_t(-1234.5)));
    u64vec2 v = u64vec2(a, b) + u64vec2(1ul, 2ul);
    put(o, v.x); put(o, v.y); put(o, a * 3ul);
    put(o, (a < b) ? a : b);
    put(o, (sa < sb) ? b : a);
    uint64_t t0 = atomicAdd(cell, a); put(o, t0);
    uint64_t t1 = atomicMax(cell, b); put(o, t1);
    uint64_t t2 = atomicMin(cell, a ^ b); put(o, t2);
    uint64_t t3 = atomicXor(cell, b); put(o, t3);
    uint64_t t4 = atomicExchange(cell, a + 1ul); put(o, t4);
    uint64_t t5 = atomicCompSwap(cell, a + 1ul, b); put(o, t5);
    put(o, atomicOr(cell, 0ul));
    put(o, atomicAnd(cell, ~0ul));""", ref_int64,
     [[I64A[i][0], I64A[i][1], I64B[i][0], I64B[i][1]] for i in range(LANES)],
     extra="""void put(inout uint o, uint64_t v) { put(o, uvec2(uint(v), uint(v >> 32))); }
layout(std430, set = 0, binding = 1) buffer Out64 { uint64_t q[]; } outq;
#define cell outq.q[gl_GlobalInvocationID.x * %du + %du]""" % (I64M // 2, I64M // 2 - 1),
     pre="#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n#extension GL_EXT_shader_atomic_int64 : require")


# ---------------------------------------------------------------- driver
def hexlist(words, per=8):
    rows = []
    for i in range(0, len(words), per):
        rows.append("        " + ", ".join("0x%08X" % u32(w) for w in words[i:i + per]))
    return ",\n".join(rows)


def main():
    only = sys.argv[1:]
    tests = []
    for c in CASES:
        name = c["name"]
        outs = [[u32(x) for x in c["ref"](c["inputs"][l])] for l in range(LANES)]
        m = len(outs[0])
        assert all(len(o) == m for o in outs), name
        src = PRELUDE % dict(K=c["nin"], M=m, BODY=c["body"], EXTRA=c["extra"], PRE=c["pre"])
        path = os.path.join(HERE, name + ".comp")
        open(path, "w").write(src)
        subprocess.check_call(["glslangValidator", "-V", "--target-env", "vulkan1.3", "-S", "comp", path, "-o",
                               os.path.join(HERE, name + ".spv")], stdout=subprocess.DEVNULL)
        flat_in = [x for l in c["inputs"] for x in l]
        flat_out = [x for o in outs for x in o]
        tests.append("""// Opcode family `%s`: %d invocations, %d words each.
#test
{
    var input: [%d] u32 = [
%s]
    var expected: [%d] u32 = [
%s]
    let got = runWords("%s.spv", input, %d)
    %s
}
""" % (name, LANES, m, len(flat_in), hexlist(flat_in), len(flat_out), hexlist(flat_out), name, len(flat_out), ("requireClose(got.toSlice(), expected, %s)" % c["tol"] if c["tol"] else "requireWords(got.toSlice(), expected)")))
    out = os.path.join(HERE, "..", "..", "cases", "functional", "spirv.generated.swg")
    open(out, "w").write("#global namespace SoftGpuTests\n\nusing Swag, Core\n\n// Generated by tests/fixtures/spirv/build.py; do not edit by hand.\n\n" + "\n".join(tests))


main()
