#global namespace SoftGpu.Spirv
#global #[Swag.StrictFloat, Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// Conversions between the components of `ScalarKind`.
//
// The result of a conversion does not depend on the build configuration: a float that does not
// hold the value rounds to nearest even, an integer takes the integral part, and saturates where SPIR-V
// leaves the result undefined, with zero for NaN. A NaN becomes the one of `QuietNaN`.

// Quiet NaN of each float width, the only one that a rounded result holds.
const QuietNaN16 = 0x7E00_u32
const QuietNaN32 = 0x7FC0_0000_u32
const QuietNaN64 = 0x7FF8_0000_0000_0000_u64

// Returns whether a component is a float.
func isFloatKind(kind: ScalarKind)->bool => kind >= .F16 and kind <= .F64

// Rounds a 32-bit float to the bits of the nearest 16-bit one, ties to even.
func toHalf(value: f32)->u32 => Math.isNaN(value) ? QuietNaN16 : Image.floatToHalf(value)

// Rounds a 64-bit float to the bits of the nearest 32-bit one, ties to even.
func toSingle(value: f64)->u32 => Math.isNaN(value) ? QuietNaN32 : cast #bit (u32, cast(f32, value))

// Rounds a 64-bit float to the bits of the nearest 16-bit one, ties to even.
//
// Rounding to 32 bits first could land on a tie that the value is not on, and then round the wrong
// way. The intermediate value is therefore cut towards zero, and its last bit set when the cut lost
// something: it lies on the same side of every tie as the value.
func doubleToHalf(value: f64)->u32
{
    if Math.isNaN(value)
    {
        return QuietNaN16
    }

    let nearest = cast(f32, value)
    let back    = cast(f64, nearest)
    if back == value or not Math.isFinite(nearest)
    {
        return toHalf(nearest)
    }

    var bits = cast #bit (u32, nearest)
    if Math.abs(back) > Math.abs(value)
    {
        bits -= 1
    }

    return toHalf(cast #bit (f32, bits | 1))
}

// Returns the bits of `value` rounded to the float kind `kind`.
func floatBits(value: f64, kind: ScalarKind)->u64
{
    switch kind
    {
    case .F16: return doubleToHalf(value)
    case .F64: return Math.isNaN(value) ? QuietNaN64 : cast #bit (u64, value)
    default:   return toSingle(value)
    }
}

// Returns the value of the bits of a float of the kind `kind`, without loss.
func bitsFloat(bits: u64, kind: ScalarKind)->f64
{
    let word = cast(u32, bits & 0xFFFF_FFFF)
    switch kind
    {
    case .F16: return cast(f64, Image.halfToFloat(word))
    case .F64: return cast #bit (f64, bits)
    default:   return cast(f64, cast #bit (f32, word))
    }
}

// Returns the bits of the positive infinity of the float kind `kind`.
func infinityBits(kind: ScalarKind)->u64
{
    switch kind
    {
    case .F16: return 0x7C00
    case .F64: return 0x7FF0_0000_0000_0000
    default:   return 0x7F80_0000
    }
}

// Returns the bits of component `i` of the kind `kind` at `at`, with the sign of an integer extended to 64 bits.
#[Swag.Inline]
func readScalar(mem: [..] const u32, at: u32, kind: ScalarKind, i: u32)->u64
{
    switch kind
    {
    case .U64, .S64, .F64:
        let word = at + i * 2
        return cast(u64, mem[word]) | (cast(u64, mem[word + 1]) << 32)

    case .S8:  return cast #bit (u64, cast(s64, signExtend(mem[at + i], 8)))
    case .S16: return cast #bit (u64, cast(s64, signExtend(mem[at + i], 16)))
    case .S32: return cast #bit (u64, cast(s64, cast #bit (s32, mem[at + i])))
    default:   return mem[at + i]
    }
}

// Writes the lowest bits of `value` to component `i` of the kind `kind` at `at`.
#[Swag.Inline]
func writeScalar(mem: [..] u32, at: u32, kind: ScalarKind, i: u32, value: u64)
{
    if scalarBits(kind) == 64
    {
        let word      = at + i * 2
        mem[word]     = cast(u32, value & 0xFFFF_FFFF)
        mem[word + 1] = cast(u32, value >> 32)
    }
    else
    {
        mem[at + i] = cast(u32, value & 0xFFFF_FFFF) & widthMask(scalarBits(kind))
    }
}

// Returns component `i` of the float kind `kind` at `at`, without loss.
func readFloat(mem: [..] const u32, at: u32, kind: ScalarKind, i: u32)->f64 => bitsFloat(readScalar(mem, at, kind, i), kind)

// Returns whether the integral part of `value` is an integer of the kind `kind`.
func fitsInteger(value: f64, kind: ScalarKind)->bool
{
    let whole = Math.trunc(value)
    let limit = cast(f64, 1_u64 << (scalarBits(kind) - 2)) * (isSignedKind(kind) ? 2 : 4)
    return isSignedKind(kind) ? whole >= -limit and whole < limit : whole >= 0 and whole < limit
}

// Returns the integral part of `value` as an integer of the kind `kind`, saturating, zero for NaN.
func floatToInteger(value: f64, kind: ScalarKind)->u64
{
    if Math.isNaN(value)
    {
        return 0
    }

    let bits = scalarBits(kind)
    if isSignedKind(kind)
    {
        let highest = (1_u64 << (bits - 1)) - 1
        if not fitsInteger(value, kind)
        {
            return value < 0 ? ~highest : highest
        }

        return cast #bit (u64, cast(s64, value))
    }

    if not fitsInteger(value, kind)
    {
        return value < 0 ? 0 : Swag.U64.Max >> (64 - bits)
    }

    return cast(u64, value)
}

// Returns the bits of the float of the kind `kind` that is the nearest to an integer of the kind `source`.
func integerToFloat(value: u64, source, kind: ScalarKind)->u64
{
    let signed = isSignedKind(source)
    let whole  = cast #bit (s64, value)
    if kind == .F64
    {
        return cast #bit (u64, signed ? cast(f64, whole) : cast(f64, value))
    }

    // An integer that 32 bits round overflows 16 bits either way.
    let nearest = signed ? cast(f32, whole) : cast(f32, value)
    return kind == .F16 ? toHalf(nearest) : cast #bit (u32, nearest)
}

// Converts `lanes` components of the kind `source` at `a` to the kind `target` at `d`.
func execConvert(mem: [..] u32, source, target: ScalarKind, d, a, lanes: u32)
{
    for i in lanes
    {
        var bits = readScalar(mem, a, source, i)
        if isFloatKind(source)
        {
            let value = bitsFloat(bits, source)
            bits = isIntegerKind(target) ? floatToInteger(value, target) : floatBits(value, target)
        }
        else if isFloatKind(target)
        {
            bits = integerToFloat(bits, source, target)
        }

        writeScalar(mem, d, target, i, bits)
    }
}
