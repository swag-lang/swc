#global namespace SoftGpu.Spirv
#global #[Swag.StrictFloat]

using Swag, Core

// Conversions between the components of `ScalarKind`.
//
// The result of a conversion does not depend on the build configuration: a float that does not
// hold the value rounds to nearest even, an integer takes the integral part, and saturates where SPIR-V
// leaves the result undefined, with zero for NaN.

// Returns component `i` of the kind `kind` at `at`, a float, without loss.
func readFloat(mem: [*] u32, at: u32, kind: ScalarKind, i: u32)->f64
{
    discard kind
    return cast(f64, asF32(mem)[at + i])
}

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

// Converts `lanes` components of the kind `from` at `a` to the kind `to` at `d`.
func execConvert(mem: [*] u32, source, target: ScalarKind, d, a, lanes: u32)
{
    for i in lanes
    {
        if isIntegerKind(source)
        {
            let value = readInteger(mem, a, source, i)
            if isIntegerKind(target)
            {
                writeInteger(mem, d, target, i, value)
            }
            else
            {
                asF32(mem)[d + i] = isSignedKind(source) ? cast(f32, cast #bit (s64, value)) : cast(f32, value)
            }

            continue
        }

        let value = readFloat(mem, a, source, i)
        writeInteger(mem, d, target, i, floatToInteger(value, target))
    }
}
