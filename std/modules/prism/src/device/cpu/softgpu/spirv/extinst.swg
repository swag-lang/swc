#global namespace SoftGpu.Spirv

using Swag, Core

// Reverses the bits of a word.
func reverseBits(value: u32)->u32
{
    var v = value
    v = ((v >> 1) & 0x5555_5555) | ((v & 0x5555_5555) << 1)
    v = ((v >> 2) & 0x3333_3333) | ((v & 0x3333_3333) << 2)
    v = ((v >> 4) & 0x0F0F_0F0F) | ((v & 0x0F0F_0F0F) << 4)
    v = ((v >> 8) & 0x00FF_00FF) | ((v & 0x00FF_00FF) << 8)
    return (v >> 16) | (v << 16)
}

// Converts a float to a signed normalized integer of `bits` bits, as a word.
func packSnorm(x: f32, scale: f32)->u32
{
    var v = x
    if Math.isNaN(v)
    {
        v = 0.0
    }

    v = Math.clamp(v, -1.0, 1.0)
    return cast #bit (u32, cast(s32, Math.roundEven(v * scale)))
}

// Converts a float to an unsigned normalized integer.
func packUnorm(x: f32, scale: f32)->u32
{
    var v = x
    if Math.isNaN(v)
    {
        v = 0.0
    }

    v = Math.clamp(v, 0.0, 1.0)
    return cast(u32, Math.roundEven(v * scale))
}

// Executes one of the few extended instructions that shaders use most, in each of the memories `mems`.
// Returns false for another one, left to `execExtInst`. The record is the same.
#[Swag.NoInline, Swag.Safety(.All, false)]
func execCommonExt(mems: [*] const u64, count: u32, rec: [*] u32)->bool
{
    let d  = rec[1]
    let n  = rec[3]
    let a  = rec[5]
    let b  = rec[7]
    let op = cast(GlslOp, rec[2])
    if op != .Sqrt and op != .FMin and op != .FMax and op != .FClamp and op != .Normalize
    {
        return false
    }

    for lane in count
    {
        let f = asF32(groupPtr(mems[lane]))
        switch op
        {
        case .Sqrt:
            for i in n
            {
                f[d + i] = Math.sqrt(f[a + i])
            }

        case .FMin:
            for i in n
            {
                f[d + i] = f[b + i] < f[a + i] ? f[b + i] : f[a + i]
            }

        case .FMax:
            for i in n
            {
                f[d + i] = f[a + i] < f[b + i] ? f[b + i] : f[a + i]
            }

        case .FClamp:
            let c = rec[9]
            for i in n
            {
                let low = f[a + i] < f[b + i] ? f[b + i] : f[a + i]
                f[d + i] = f[c + i] < low ? f[c + i] : low
            }

        default:     // Normalize
            var sum = f[a] * f[a]
            for i in 1 until n
            {
                sum = Math.mulAdd(f[a + i], f[a + i], sum)
            }

            let len = Math.sqrt(sum)
            for i in n
            {
                f[d + i] = f[a + i] / len
            }
        }
    }

    return true
}

// Executes another extended instruction of the GLSL.std.450 set.
//
// `rec` is `[op, d, glslOp, resultWords, argCount, (slot, words)*]`.
#[Swag.Safety(.All, false)]
func execExtInst(mod: *const Module, m: *Machine, lane: *Lane, rec: [*] u32)
{
    let mem = lane.mem.storage()
    let f   = asF32(mem)
    let s   = asS32(mem)
    let d   = rec[1]
    let n   = rec[3]
    let a   = rec[5]
    let b   = rec[7]
    let c   = rec[9]
    switch cast(GlslOp, rec[2])
    {
    case GlslOp.InterpolateAtCentroid, GlslOp.InterpolateAtSample, GlslOp.InterpolateAtOffset:
        m.interpolate(mod, lane, rec)

    case GlslOp.Round:
        for i in n
        {
            f[d + i] = Math.round(f[a + i])
        }

    case GlslOp.RoundEven:
        for i in n
        {
            f[d + i] = Math.roundEven(f[a + i])
        }

    case GlslOp.Trunc:
        for i in n
        {
            f[d + i] = Math.trunc(f[a + i])
        }

    case GlslOp.FAbs:
        for i in n
        {
            mem[d + i] = mem[a + i] & 0x7FFF_FFFF
        }

    case GlslOp.SAbs:
        for i in n
        {
            s[d + i] = s[a + i] < 0 ? 0 - s[a + i] : s[a + i]
        }

    case GlslOp.FSign:
        for i in n
        {
            f[d + i] = f[a + i] > 0.0 ? 1.0 : (f[a + i] < 0.0 ? -1.0 : 0.0)
        }

    case GlslOp.SSign:
        for i in n
        {
            s[d + i] = s[a + i] > 0 ? 1 : (s[a + i] < 0 ? -1 : 0)
        }

    case GlslOp.Floor:
        for i in n
        {
            f[d + i] = Math.floor(f[a + i])
        }

    case GlslOp.Ceil:
        for i in n
        {
            f[d + i] = Math.ceil(f[a + i])
        }

    case GlslOp.Fract:
        for i in n
        {
            f[d + i] = Math.fract(f[a + i])
        }

    case GlslOp.Radians:
        for i in n
        {
            f[d + i] = f[a + i] * 0.017453292
        }

    case GlslOp.Degrees:
        for i in n
        {
            f[d + i] = f[a + i] * 57.29578
        }

    case GlslOp.Sin:
        for i in n
        {
            f[d + i] = cast(f32, Math.sin(cast(f64, f[a + i])))
        }

    case GlslOp.Cos:
        for i in n
        {
            f[d + i] = cast(f32, Math.cos(cast(f64, f[a + i])))
        }

    case GlslOp.Tan:
        for i in n
        {
            f[d + i] = Math.tan(f[a + i])
        }

    case GlslOp.Asin:
        for i in n
        {
            f[d + i] = Math.asin(f[a + i])
        }

    case GlslOp.Acos:
        for i in n
        {
            f[d + i] = Math.acos(f[a + i])
        }

    case GlslOp.Atan:
        for i in n
        {
            f[d + i] = Math.atan(f[a + i])
        }

    case GlslOp.Sinh:
        for i in n
        {
            f[d + i] = Math.sinh(f[a + i])
        }

    case GlslOp.Cosh:
        for i in n
        {
            f[d + i] = Math.cosh(f[a + i])
        }

    case GlslOp.Tanh:
        for i in n
        {
            f[d + i] = Math.tanh(f[a + i])
        }

    case GlslOp.Asinh:
        for i in n
        {
            f[d + i] = Math.asinh(f[a + i])
        }

    case GlslOp.Acosh:
        for i in n
        {
            f[d + i] = Math.acosh(f[a + i])
        }

    case GlslOp.Atanh:
        for i in n
        {
            f[d + i] = Math.atanh(f[a + i])
        }

    case GlslOp.Atan2:
        for i in n
        {
            // Irradiance integrates differences of solid angles, where a one-bit
            // error from the host's float atan2 can survive the subtraction.
            f[d + i] = cast(f32, Math.atan2(cast(f64, f[a + i]), cast(f64, f[b + i])))
        }

    case GlslOp.Pow:
        for i in n
        {
            f[d + i] = Math.pow(f[a + i], f[b + i])
        }

    case GlslOp.Exp:
        for i in n
        {
            f[d + i] = Math.exp(f[a + i])
        }

    case GlslOp.Log:
        for i in n
        {
            f[d + i] = Math.log(f[a + i])
        }

    case GlslOp.Exp2:
        for i in n
        {
            f[d + i] = Math.exp2(f[a + i])
        }

    case GlslOp.Log2:
        for i in n
        {
            f[d + i] = Math.log2(f[a + i])
        }

    case GlslOp.InverseSqrt:
        for i in n
        {
            f[d + i] = 1.0 / Math.sqrt(f[a + i])
        }

    case GlslOp.Determinant:
        let w = rec[6]
        if w == 16
        {
            f[d] = determinant4(f + a)
        }
        else if w == 9
        {
            f[d] = determinant3(f + a)
        }
        else
        {
            f[d] = Math.mulAdd(f[a], f[a + 3], -(f[a + 2] * f[a + 1]))
        }

    case GlslOp.MatrixInverse:
        let w = rec[6]
        if w == 16
        {
            inverse4(f + d, f + a)
        }
        else if w == 9
        {
            inverse3(f + d, f + a)
        }
        else
        {
            let det = Math.mulAdd(f[a], f[a + 3], -(f[a + 2] * f[a + 1]))
            let inv = 1.0 / det
            let m00 = f[a]
            let m10 = f[a + 1]
            let m01 = f[a + 2]
            let m11 = f[a + 3]
            f[d]     = m11 * inv
            f[d + 1] = -m10 * inv
            f[d + 2] = -m01 * inv
            f[d + 3] = m00 * inv
        }

    case GlslOp.Modf:

        // The whole part goes through the pointer, the fraction is the result. Both have the sign of
        // the operand, even when they are zero.
        let tmp  = m.tmp.storage()
        let tmpf = asF32(tmp)
        for i in n
        {
            let whole = Math.trunc(f[a + i])
            tmpf[i]  = whole
            f[d + i] = cast #bit (f32, (cast #bit (u32, f[a + i] - whole) & 0x7FFF_FFFF) | (mem[a + i] & 0x8000_0000))
        }

        m.storeValue(mod, lane, mem[b], mem[b + 1], n, NoValue, 0, tmp)

    case GlslOp.Frexp:
        let tmp = m.tmp.storage()
        for i in n
        {
            let value       = f[a + i]
            var exponent    = 0_s32
            var significand = value
            if value != 0 and Math.isFinite(value)
            {
                exponent = cast(s32, Math.floor(Math.log2(cast(f64, Math.abs(value))))) + 1
                let magnitude = cast(f64, Math.abs(value)) / Math.exp2(cast(f64, exponent))
                if magnitude < 0.5
                {
                    exponent -= 1
                }
                else if magnitude >= 1
                {
                    exponent += 1
                }

                significand = cast(f32, cast(f64, value) / Math.exp2(cast(f64, exponent)))
            }

            f[d + i] = significand
            tmp[i]   = cast #bit (u32, exponent)
        }

        m.storeValue(mod, lane, mem[b], mem[b + 1], n, NoValue, 0, tmp)

    case GlslOp.ModfStruct:
        for i in n / 2
        {
            let whole = Math.trunc(f[a + i])
            f[d + n / 2 + i] = whole
            f[d + i]         = cast #bit (f32, (cast #bit (u32, f[a + i] - whole) & 0x7FFF_FFFF) | (mem[a + i] & 0x8000_0000))
        }

    case GlslOp.FrexpStruct:
        for i in n / 2
        {
            let value       = f[a + i]
            var exponent    = 0_s32
            var significand = value
            if value != 0 and Math.isFinite(value)
            {
                exponent = cast(s32, Math.floor(Math.log2(cast(f64, Math.abs(value))))) + 1
                let magnitude = cast(f64, Math.abs(value)) / Math.exp2(cast(f64, exponent))
                if magnitude < 0.5
                {
                    exponent -= 1
                }
                else if magnitude >= 1
                {
                    exponent += 1
                }

                significand = cast(f32, cast(f64, value) / Math.exp2(cast(f64, exponent)))
            }

            f[d + i]         = significand
            s[d + n / 2 + i] = exponent
        }

    case GlslOp.UMin:
        for i in n
        {
            mem[d + i] = mem[b + i] < mem[a + i] ? mem[b + i] : mem[a + i]
        }

    case GlslOp.UMax:
        for i in n
        {
            mem[d + i] = mem[a + i] < mem[b + i] ? mem[b + i] : mem[a + i]
        }

    case GlslOp.SMin:
        for i in n
        {
            s[d + i] = s[b + i] < s[a + i] ? s[b + i] : s[a + i]
        }

    case GlslOp.SMax:
        for i in n
        {
            s[d + i] = s[a + i] < s[b + i] ? s[b + i] : s[a + i]
        }

    case GlslOp.NMin:
        for i in n
        {
            let lhs = f[a + i]
            let rhs = f[b + i]
            f[d + i] = Math.isNaN(lhs) ? rhs : (Math.isNaN(rhs) ? lhs : Math.min(lhs, rhs))
        }

    case GlslOp.NMax:
        for i in n
        {
            let lhs = f[a + i]
            let rhs = f[b + i]
            f[d + i] = Math.isNaN(lhs) ? rhs : (Math.isNaN(rhs) ? lhs : Math.max(lhs, rhs))
        }

    case GlslOp.UClamp:
        for i in n
        {
            let low = mem[a + i] < mem[b + i] ? mem[b + i] : mem[a + i]
            mem[d + i] = mem[c + i] < low ? mem[c + i] : low
        }

    case GlslOp.SClamp:
        for i in n
        {
            let low = s[a + i] < s[b + i] ? s[b + i] : s[a + i]
            s[d + i] = s[c + i] < low ? s[c + i] : low
        }

    case GlslOp.NClamp:
        for i in n
        {
            f[d + i] = Math.clamp(f[a + i], f[b + i], f[c + i])
        }

    case GlslOp.FMix:
        for i in n
        {
            // x * (1 - a) + y * a, each product rounded before the sum.
            let one = 1.0 - f[c + i]
            let q   = f[b + i] * f[c + i]
            f[d + i] = Math.mulAdd(f[a + i], one, q)
        }

    case GlslOp.Step:
        for i in n
        {
            f[d + i] = f[b + i] < f[a + i] ? 0.0 : 1.0
        }

    case GlslOp.SmoothStep:
        for i in n
        {
            let q = (f[c + i] - f[a + i]) / (f[b + i] - f[a + i])
            let t = q < 0.0 ? 0.0 : (q > 1.0 ? 1.0 : q)
            let u = Math.mulAdd(-2.0, t, 3.0)
            f[d + i] = t * t * u
        }

    case GlslOp.Fma:
        for i in n
        {
            f[d + i] = Math.fma(f[a + i], f[b + i], f[c + i])
        }

    case GlslOp.Ldexp:
        for i in n
        {
            f[d + i] = cast(f32, cast(f64, f[a + i]) * Math.exp2(cast(f64, s[b + i])))
        }

    case GlslOp.PackSnorm4x8:
        mem[d] = (packSnorm(f[a], 127.0) & 0xFF) | ((packSnorm(f[a + 1], 127.0) & 0xFF) << 8) |
                 ((packSnorm(f[a + 2], 127.0) & 0xFF) << 16) | ((packSnorm(f[a + 3], 127.0) & 0xFF) << 24)

    case GlslOp.PackUnorm4x8:
        mem[d] = packUnorm(f[a], 255.0) | (packUnorm(f[a + 1], 255.0) << 8) |
                 (packUnorm(f[a + 2], 255.0) << 16) | (packUnorm(f[a + 3], 255.0) << 24)

    case GlslOp.PackSnorm2x16:
        mem[d] = (packSnorm(f[a], 32767.0) & 0xFFFF) | ((packSnorm(f[a + 1], 32767.0) & 0xFFFF) << 16)

    case GlslOp.PackUnorm2x16:
        mem[d] = packUnorm(f[a], 65535.0) | (packUnorm(f[a + 1], 65535.0) << 16)

    case GlslOp.PackHalf2x16:
        mem[d] = Image.floatToHalf(f[a]) | (Image.floatToHalf(f[a + 1]) << 16)

    case GlslOp.UnpackSnorm2x16:
        let w = mem[a]
        f[d]     = Math.max(cast(f32, cast #bit (s16, cast(u16, w & 0xFFFF))) / 32767.0, -1.0)
        f[d + 1] = Math.max(cast(f32, cast #bit (s16, cast(u16, w >> 16))) / 32767.0, -1.0)

    case GlslOp.UnpackUnorm2x16:
        let w = mem[a]
        f[d]     = cast(f32, w & 0xFFFF) / 65535.0
        f[d + 1] = cast(f32, w >> 16) / 65535.0

    case GlslOp.UnpackHalf2x16:
        let w = mem[a]
        f[d]     = Image.halfToFloat(w & 0xFFFF)
        f[d + 1] = Image.halfToFloat(w >> 16)

    case GlslOp.UnpackSnorm4x8:
        let w = mem[a]
        for i in 4
        {
            f[d + i] = Math.max(cast(f32, cast #bit (s8, cast(u8, (w >> (i * 8)) & 0xFF))) / 127.0, -1.0)
        }

    case GlslOp.UnpackUnorm4x8:
        let w = mem[a]
        for i in 4
        {
            f[d + i] = cast(f32, (w >> (i * 8)) & 0xFF) / 255.0
        }

    case GlslOp.Length:
        let w   = rec[6]
        var sum = f[a] * f[a]
        for i in 1 until w
        {
            sum = Math.mulAdd(f[a + i], f[a + i], sum)
        }

        f[d] = Math.sqrt(sum)

    case GlslOp.Distance:
        let w    = rec[6]
        var diff = f[a] - f[b]
        var sum  = diff * diff
        for i in 1 until w
        {
            diff = f[a + i] - f[b + i]
            sum  = Math.mulAdd(diff, diff, sum)
        }

        f[d] = Math.sqrt(sum)

    case GlslOp.Cross:
        let x = Math.mulAdd(f[a + 1], f[b + 2], -(f[a + 2] * f[b + 1]))
        let y = Math.mulAdd(f[a + 2], f[b], -(f[a] * f[b + 2]))
        let z = Math.mulAdd(f[a], f[b + 1], -(f[a + 1] * f[b]))
        f[d]     = x
        f[d + 1] = y
        f[d + 2] = z

    case GlslOp.FaceForward:
        var dot = f[b] * f[c]
        for i in 1 until n
        {
            dot = Math.mulAdd(f[b + i], f[c + i], dot)
        }

        for i in n
        {
            f[d + i] = dot < 0.0 ? f[a + i] : -f[a + i]
        }

    case GlslOp.Reflect:
        var dot = f[b] * f[a]
        for i in 1 until n
        {
            dot = Math.mulAdd(f[b + i], f[a + i], dot)
        }

        let t = 2.0 * dot
        for i in n
        {
            f[d + i] = Math.mulAdd(-t, f[b + i], f[a + i])
        }

    case GlslOp.Refract:
        let eta = f[c]
        var dot = f[b] * f[a]
        for i in 1 until n
        {
            dot = Math.mulAdd(f[b + i], f[a + i], dot)
        }

        let k = Math.mulAdd(-(eta * eta), Math.mulAdd(-dot, dot, 1.0), 1.0)
        if k < 0.0
        {
            for i in n
            {
                f[d + i] = 0.0
            }
        }
        else
        {
            let t = Math.mulAdd(eta, dot, Math.sqrt(k))
            for i in n
            {
                f[d + i] = Math.mulAdd(eta, f[a + i], -(t * f[b + i]))
            }
        }

    case GlslOp.FindILsb:
        for i in n
        {
            s[d + i] = mem[a + i] == 0 ? -1 : cast(s32, Swag.trailingZeros(mem[a + i]))
        }

    case GlslOp.FindUMsb:
        for i in n
        {
            s[d + i] = mem[a + i] == 0 ? -1 : 31 - cast(s32, Swag.leadingZeros(mem[a + i]))
        }

    case GlslOp.FindSMsb:
        for i in n
        {
            let v = s[a + i]
            let w = v < 0 ? ~mem[a + i] : mem[a + i]
            s[d + i] = w == 0 ? -1 : 31 - cast(s32, Swag.leadingZeros(w))
        }

    default:
        break
    }
}

// Returns `a * b - c * d`, each product rounded before the subtraction.
#[Swag.Inline]
func diff2(a, b, c, d: f32)->f32 => Math.mulAdd(a, b, -(c * d))

// Returns `a * x - b * y + c * z`, evaluated left to right with each product rounded first.
#[Swag.Inline]
func tri(a, x, b, y, c, z: f32)->f32 => Math.mulAdd(c, z, Math.mulAdd(-b, y, a * x))

// Returns the determinant of a 3 by 3 matrix stored by columns.
func determinant3(m: [*] f32)->f32
{
    let c0 = diff2(m[4], m[8], m[7], m[5])
    let c1 = diff2(m[7], m[2], m[1], m[8])
    let c2 = diff2(m[1], m[5], m[4], m[2])
    return Math.mulAdd(m[6], c2, Math.mulAdd(m[3], c1, m[0] * c0))
}

// Returns the determinant of a 4 by 4 matrix stored by columns.
func determinant4(m: [*] f32)->f32
{
    let s0  = diff2(m[0], m[5], m[4], m[1])
    let s1  = diff2(m[0], m[6], m[4], m[2])
    let s2  = diff2(m[0], m[7], m[4], m[3])
    let s3  = diff2(m[1], m[6], m[5], m[2])
    let s4  = diff2(m[1], m[7], m[5], m[3])
    let s5  = diff2(m[2], m[7], m[6], m[3])
    let c5  = diff2(m[10], m[15], m[14], m[11])
    let c4  = diff2(m[9], m[15], m[13], m[11])
    let c3  = diff2(m[9], m[14], m[13], m[10])
    let c2  = diff2(m[8], m[15], m[12], m[11])
    let c1  = diff2(m[8], m[14], m[12], m[10])
    let c0  = diff2(m[8], m[13], m[12], m[9])
    var acc = s0 * c5
    acc = Math.mulAdd(-s1, c4, acc)
    acc = Math.mulAdd(s2, c3, acc)
    acc = Math.mulAdd(s3, c2, acc)
    acc = Math.mulAdd(-s4, c1, acc)
    acc = Math.mulAdd(s5, c0, acc)
    return acc
}

// Writes the inverse of a 3 by 3 matrix stored by columns.
func inverse3(out, m: [*] f32)
{
    let c00 = diff2(m[4], m[8], m[7], m[5])
    let c01 = diff2(m[7], m[2], m[1], m[8])
    let c02 = diff2(m[1], m[5], m[4], m[2])
    let det = Math.mulAdd(m[6], c02, Math.mulAdd(m[3], c01, m[0] * c00))
    let inv = 1.0 / det
    let r0  = c00 * inv
    let r1  = c01 * inv
    let r2  = c02 * inv
    let r3  = diff2(m[6], m[5], m[3], m[8]) * inv
    let r4  = diff2(m[0], m[8], m[6], m[2]) * inv
    let r5  = diff2(m[3], m[2], m[0], m[5]) * inv
    let r6  = diff2(m[3], m[7], m[6], m[4]) * inv
    let r7  = diff2(m[6], m[1], m[0], m[7]) * inv
    let r8  = diff2(m[0], m[4], m[3], m[1]) * inv
    out[0] = r0
    out[1] = r1
    out[2] = r2
    out[3] = r3
    out[4] = r4
    out[5] = r5
    out[6] = r6
    out[7] = r7
    out[8] = r8
}

// Writes the inverse of a 4 by 4 matrix stored by columns.
func inverse4(out, m: [*] f32)
{
    let a2323 = diff2(m[10], m[15], m[14], m[11])
    let a1323 = diff2(m[6], m[15], m[14], m[7])
    let a1223 = diff2(m[6], m[11], m[10], m[7])
    let a0323 = diff2(m[2], m[15], m[14], m[3])
    let a0223 = diff2(m[2], m[11], m[10], m[3])
    let a0123 = diff2(m[2], m[7], m[6], m[3])
    let a2313 = diff2(m[9], m[15], m[13], m[11])
    let a1313 = diff2(m[5], m[15], m[13], m[7])
    let a1213 = diff2(m[5], m[11], m[9], m[7])
    let a2312 = diff2(m[9], m[14], m[13], m[10])
    let a1312 = diff2(m[5], m[14], m[13], m[6])
    let a1212 = diff2(m[5], m[10], m[9], m[6])
    let a0313 = diff2(m[1], m[15], m[13], m[3])
    let a0213 = diff2(m[1], m[11], m[9], m[3])
    let a0312 = diff2(m[1], m[14], m[13], m[2])
    let a0212 = diff2(m[1], m[10], m[9], m[2])
    let a0113 = diff2(m[1], m[7], m[5], m[3])
    let a0112 = diff2(m[1], m[6], m[5], m[2])

    let t0  = tri(m[5], a2323, m[9], a1323, m[13], a1223)
    let t1  = tri(m[1], a2323, m[9], a0323, m[13], a0223)
    let t2  = tri(m[1], a1323, m[5], a0323, m[13], a0123)
    let t3  = tri(m[1], a1223, m[5], a0223, m[9], a0123)
    let det = Math.mulAdd(-m[12], t3, Math.mulAdd(m[8], t2, Math.mulAdd(-m[4], t1, m[0] * t0)))
    let inv = 1.0 / det
    let r00 = t0 * inv
    let r01 = -t1 * inv
    let r02 = t2 * inv
    let r03 = -t3 * inv
    let r10 = -tri(m[4], a2323, m[8], a1323, m[12], a1223) * inv
    let r11 = tri(m[0], a2323, m[8], a0323, m[12], a0223) * inv
    let r12 = -tri(m[0], a1323, m[4], a0323, m[12], a0123) * inv
    let r13 = tri(m[0], a1223, m[4], a0223, m[8], a0123) * inv
    let r20 = tri(m[4], a2313, m[8], a1313, m[12], a1213) * inv
    let r21 = -tri(m[0], a2313, m[8], a0313, m[12], a0213) * inv
    let r22 = tri(m[0], a1313, m[4], a0313, m[12], a0113) * inv
    let r23 = -tri(m[0], a1213, m[4], a0213, m[8], a0113) * inv
    let r30 = -tri(m[4], a2312, m[8], a1312, m[12], a1212) * inv
    let r31 = tri(m[0], a2312, m[8], a0312, m[12], a0212) * inv
    let r32 = -tri(m[0], a1312, m[4], a0312, m[12], a0112) * inv
    let r33 = tri(m[0], a1212, m[4], a0212, m[8], a0112) * inv
    out[0]  = r00
    out[1]  = r01
    out[2]  = r02
    out[3]  = r03
    out[4]  = r10
    out[5]  = r11
    out[6]  = r12
    out[7]  = r13
    out[8]  = r20
    out[9]  = r21
    out[10] = r22
    out[11] = r23
    out[12] = r30
    out[13] = r31
    out[14] = r32
    out[15] = r33
}
