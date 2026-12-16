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


def case(name, nin, body, ref, inputs, extra="", tolerance=None):
    CASES.append(dict(name=name, nin=nin, body=body, ref=ref, inputs=inputs, extra=extra, tol=tolerance))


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
             fb(abs(a)), fb(sgn), fb(np.sqrt(f32(abs(a)))), fb(f32(f32(1) / np.sqrt(f32(abs(a) + f32(1))))),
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
        src = PRELUDE % dict(K=c["nin"], M=m, BODY=c["body"], EXTRA=c["extra"])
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
    requireWords(got.toSlice(), expected)
}
""" % (name, LANES, m, len(flat_in), hexlist(flat_in), len(flat_out), hexlist(flat_out), name, len(flat_out)))
    out = os.path.join(HERE, "..", "..", "cases", "functional", "spirv.generated.swg")
    open(out, "w").write("#global namespace SoftGpuTests\n\nusing Swag, Core\n\n// Generated by tests/fixtures/spirv/build.py; do not edit by hand.\n\n" + "\n".join(tests))


main()
