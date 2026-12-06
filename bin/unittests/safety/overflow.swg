#global private

// =============================================
// Safety flag configuration
// =============================================

#[Swag.Safety(.Overflow, false)]
func overflowSafetyDisabled()->bool
{
    return #safety(Swag.SafetyWhat.Overflow)
}

#[Swag.Safety(.Overflow, true)]
func overflowSafetyEnabled()->bool
{
    return #safety(Swag.SafetyWhat.Overflow)
}

#[Swag.Safety(.Overflow, false)]
func overflowAllowedByAttribute()->bool
{
    return #safety(Swag.SafetyWhat.Overflow)
}

#[Swag.Safety(.Overflow, false)]
func wrapCompoundU8(value: u8, delta: u8)->u8
{
    var result = value
    result += delta
    return result
}

// These helpers keep runtime safety tests from being reduced to static overflow
// checks in release builds.
#[Swag.NoInline]
func opaqueS8(v: s8)->s8
{
    return v
}

#[Swag.NoInline]
func opaqueS16(v: s16)->s16
{
    return v
}

#[Swag.NoInline]
func opaqueS32(v: s32)->s32
{
    return v
}

#[Swag.NoInline]
func opaqueS64(v: s64)->s64
{
    return v
}

#test
{
    const cfg      = #run deref unwrap Swag.compiler().getBuildCfg()
    const expected = cfg.safetyGuards & Swag.SafetyWhat.Overflow ? true : false
    #assert(#safety(Swag.SafetyWhat.Overflow) == expected)
}

#test
{
    const value = #run overflowSafetyDisabled()
    #assert(value == false)
}

#test
{
    const value = #run overflowSafetyEnabled()
    #assert(value == true)
}

#test
{
    const value = #run overflowAllowedByAttribute()
    #assert(value == false)
}

#test
{
    const value = #run wrapCompoundU8(255_u8, 1_u8)
    #assert(value == 0_u8)
}

#test
{
    const value = #run wrapCompoundU8(255_u8, 255_u8)
    #assert(value == 254_u8)
}

// =============================================
// Addition overflow — signed
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowS8(a, b: s8)->s8
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowS8(127_s8, 1_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowS16(a, b: s16)->s16
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowS16(32767_s16, 1_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowS32(a, b: s32)->s32
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowS32(2147483647_s32, 1_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowS64(a, b: s64)->s64
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowS64(9223372036854775807_s64, 1_s64)
}

// Negative direction: MIN + (-1) underflows
#test
{
    #[Swag.Safety(.Overflow, true)]
    func addUnderflowS8(a, b: s8)->s8
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addUnderflowS8(-128_s8, -1_s8)
}

// =============================================
// Addition overflow — unsigned
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowU8(a, b: u8)->u8
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowU8(255_u8, 1_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowU16(a, b: u16)->u16
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowU16(65535_u16, 1_u16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowU32(a, b: u32)->u32
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowU32(4294967295_u32, 1_u32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addOverflowU64(a, b: u64)->u64
    {
        return a + b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run addOverflowU64(18446744073709551615_u64, 1_u64)
}

// =============================================
// Subtraction overflow — signed
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowS8(a, b: s8)->s8
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowS8(-128_s8, 1_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowS16(a, b: s16)->s16
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowS16(-32768_s16, 1_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowS32(a, b: s32)->s32
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowS32(-2147483648_s32, 1_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowS64(a, b: s64)->s64
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowS64(-9223372036854775808_s64, 1_s64)
}

// Positive direction: MAX - (-1) overflows
#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowPosS8(a, b: s8)->s8
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowPosS8(127_s8, -1_s8)
}

// =============================================
// Subtraction overflow — unsigned
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowU8(a, b: u8)->u8
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowU8(0_u8, 1_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowU16(a, b: u16)->u16
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowU16(0_u16, 1_u16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowU32(a, b: u32)->u32
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowU32(0_u32, 1_u32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subOverflowU64(a, b: u64)->u64
    {
        return a - b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run subOverflowU64(0_u64, 1_u64)
}

// =============================================
// Multiplication overflow — signed
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowS8(a, b: s8)->s8
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowS8(127_s8, 2_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowS16(a, b: s16)->s16
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowS16(32767_s16, 2_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowS32(a, b: s32)->s32
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowS32(2147483647_s32, 2_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowS64(a, b: s64)->s64
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowS64(9223372036854775807_s64, 2_s64)
}

// =============================================
// Multiplication overflow — unsigned
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowU8(a, b: u8)->u8
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowU8(128_u8, 2_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowU16(a, b: u16)->u16
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowU16(32768_u16, 2_u16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowU32(a, b: u32)->u32
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowU32(2147483648_u32, 2_u32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulOverflowU64(a, b: u64)->u64
    {
        return a * b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run mulOverflowU64(9223372036854775808_u64, 2_u64)
}

// =============================================
// Division overflow — signed (MIN / -1)
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func divOverflowS8(a, b: s8)->s8
    {
        return a / b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run divOverflowS8(opaqueS8(-128_s8), opaqueS8(-1))
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func divOverflowS16(a, b: s16)->s16
    {
        return a / b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run divOverflowS16(opaqueS16(-32768_s16), opaqueS16(-1))
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func divOverflowS32(a, b: s32)->s32
    {
        return a / b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run divOverflowS32(opaqueS32(-2147483648_s32), opaqueS32(-1))
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func divOverflowS64(a, b: s64)->s64
    {
        return a / b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run divOverflowS64(opaqueS64(-9223372036854775808_s64), opaqueS64(-1))
}

// =============================================
// Modulo overflow — signed (MIN % -1)
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func modOverflowS8(a, b: s8)->s8
    {
        return a % b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run modOverflowS8(opaqueS8(-128_s8), opaqueS8(-1))
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func modOverflowS16(a, b: s16)->s16
    {
        return a % b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run modOverflowS16(opaqueS16(-32768_s16), opaqueS16(-1))
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func modOverflowS32(a, b: s32)->s32
    {
        return a % b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run modOverflowS32(opaqueS32(-2147483648_s32), opaqueS32(-1))
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func modOverflowS64(a, b: s64)->s64
    {
        return a % b     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run modOverflowS64(opaqueS64(-9223372036854775808_s64), opaqueS64(-1))
}

// =============================================
// Unary negation overflow — signed (-MIN)
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func negOverflowS8(v: s8)->s8
    {
        return -v     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run negOverflowS8(-128_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func negOverflowS16(v: s16)->s16
    {
        return -v     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run negOverflowS16(-32768_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func negOverflowS32(v: s32)->s32
    {
        return -v     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run negOverflowS32(-2147483648_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func negOverflowS64(v: s64)->s64
    {
        return -v     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run negOverflowS64(-9223372036854775808_s64)
}

// =============================================
// Shift left truncation — signed
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesS8(a, count: s8)->s8
    {
        return a << count
    }

    const value = #run shlTruncatesS8(64_s8, 1_s8)
    Swag.require(value == -128_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesS16(a, count: s16)->s16
    {
        return a << count
    }

    const value = #run shlTruncatesS16(16384_s16, 1_s16)
    Swag.require(value == -32768_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesS32(a, count: s32)->s32
    {
        return a << count
    }

    const value = #run shlTruncatesS32(1073741824_s32, 1_s32)
    Swag.require(value == -2147483648_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesS64(a, count: s64)->s64
    {
        return a << count
    }

    const value = #run shlTruncatesS64(4611686018427387904_s64, 1_s64)
    Swag.require(value == -9223372036854775808_s64)
}

// =============================================
// Shift left truncation — unsigned
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesU8(a, count: u8)->u8
    {
        return a << count
    }

    const value = #run shlTruncatesU8(128_u8, 1_u8)
    Swag.require(value == 0_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesU16(a, count: u16)->u16
    {
        return a << count
    }

    const value = #run shlTruncatesU16(32768_u16, 1_u16)
    Swag.require(value == 0_u16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesU32(a, count: u32)->u32
    {
        return a << count
    }

    const value = #run shlTruncatesU32(2147483648_u32, 1_u32)
    Swag.require(value == 0_u32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlTruncatesU64(a, count: u64)->u64
    {
        return a << count
    }

    const value = #run shlTruncatesU64(9223372036854775808_u64, 1_u64)
    Swag.require(value == 0_u64)
}

// Shift left with an amount equal to the bit width
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlLargeCountS8(a, count: s8)->s8
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlLargeCountS8(1_s8, 8_s8)
}

// The amount is checked whatever the value, a zero included
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlLargeCountZero(a, count: u8)->u8
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlLargeCountZero(0_u8, 8_u8)
}

// Right shift with an amount above the bit width
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrLargeCountU32(a: u32, count: u64)->u32
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrLargeCountU32(1_u32, 40_u64)
}

// An amount just below the bit width is valid
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlMaxCountU32(a: u32, count: u32)->u32
    {
        return a << count
    }

    const value = #run shlMaxCountU32(1_u32, 31_u32)
    Swag.require(value == 0x80000000_u32)
}

// =============================================
// Shift left — negative count
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlNegCountS8(a, count: s8)->s8
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlNegCountS8(1_s8, -1_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlNegCountS16(a, count: s16)->s16
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlNegCountS16(1_s16, -1_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlNegCountS32(a, count: s32)->s32
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlNegCountS32(1_s32, -1_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlNegCountS64(a, count: s64)->s64
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlNegCountS64(1_s64, -1_s64)
}

// =============================================
// Shift right — negative count
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrNegCountS8(a, count: s8)->s8
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrNegCountS8(42_s8, -1_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrNegCountS16(a, count: s16)->s16
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrNegCountS16(42_s16, -1_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrNegCountS32(a, count: s32)->s32
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrNegCountS32(42_s32, -1_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrNegCountS64(a, count: s64)->s64
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrNegCountS64(42_s64, -1_s64)
}

// The count's signedness is independent from the shifted value's signedness.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlUnsignedValueNegCount(a: u8, count: s64)->u8
    {
        return a << count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlUnsignedValueNegCount(1_u8, -1_s64)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrUnsignedValueNegCount(a: u8, count: s64)->u8
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrUnsignedValueNegCount(1_u8, -1_s64)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shrSignedValueWideCount(a: s8, count: u64)->s8
    {
        return a >> count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shrSignedValueWideCount(-128_s8, 0xFFFF_FFFF_FFFF_FFFF_u64)
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shlAssignWideCount()->u8
    {
        var value: u8  = 1
        let count: u64 = 256
        value <<= count     // swc-expected-error {{safety_err_large_shift}}
        return value
    }

    const value = #run shlAssignWideCount()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shrAssignUnsignedValueNegCount()->u8
    {
        var value: u8  = 1
        let count: s64 = -1
        value >>= count     // swc-expected-error {{safety_err_negative_shift}}
        return value
    }

    const value = #run shrAssignUnsignedValueNegCount()
}

// =============================================
// Compound assignment overflow
// =============================================

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func addAssignOverflowS8()->s8
    {
        var v: s8 = 127
        v += 1     // swc-expected-error {{safety_err_runtime}}
        return v
    }

    const value = #run addAssignOverflowS8()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func addAssignOverflowU8()->u8
    {
        var v: u8 = 255
        v += 1     // swc-expected-error {{safety_err_runtime}}
        return v
    }

    const value = #run addAssignOverflowU8()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func subAssignOverflowS16()->s16
    {
        var v: s16 = -32768
        v -= 1     // swc-expected-error {{safety_err_runtime}}
        return v
    }

    const value = #run subAssignOverflowS16()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func subAssignOverflowU16()->u16
    {
        var v: u16 = 0
        v -= 1     // swc-expected-error {{safety_err_runtime}}
        return v
    }

    const value = #run subAssignOverflowU16()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func mulAssignOverflowS32()->s32
    {
        var v: s32 = 2147483647
        v *= 2     // swc-expected-error {{safety_err_runtime}}
        return v
    }

    const value = #run mulAssignOverflowS32()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func mulAssignOverflowU32()->u32
    {
        var v: u32 = 2147483648
        v *= 2     // swc-expected-error {{safety_err_runtime}}
        return v
    }

    const value = #run mulAssignOverflowU32()
}

#test
{
    #[Swag.Optimize(false), Swag.Sanity(.Overflow, true)]
    func divAssignOverflowS8()->s8
    {
        var v: s8 = -128
        v /= -1     // swc-expected-error {{sanity_err_integer_overflow}}
        return v
    }

    const value = #run divAssignOverflowS8()
}

#test
{
    #[Swag.Optimize(false), Swag.Sanity(.Overflow, true)]
    func modAssignOverflowS16()->s16
    {
        var v: s16 = -32768
        v %= -1     // swc-expected-error {{sanity_err_integer_overflow}}
        return v
    }

    const value = #run modAssignOverflowS16()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shlAssignTruncatesS8()->s8
    {
        var v: s8 = 64
        v <<= 1
        return v
    }

    const value = #run shlAssignTruncatesS8()
    Swag.require(value == -128_s8)
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shlAssignTruncatesU8()->u8
    {
        var v: u8 = 128
        v <<= 1
        return v
    }

    const value = #run shlAssignTruncatesU8()
    Swag.require(value == 0_u8)
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shrAssignNegCountS32()->s32
    {
        var v: s32 = 42
        v >>= -1     // swc-expected-error {{safety_err_negative_shift}}
        return v
    }

    const value = #run shrAssignNegCountS32()
}

#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shlAssignNegCountS32()->s32
    {
        var v: s32 = 1
        v <<= -1     // swc-expected-error {{safety_err_negative_shift}}
        return v
    }

    const value = #run shlAssignNegCountS32()
}

// =============================================
// Narrowing int-to-int casts — signed to signed
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS16ToS8(v: s16)->s8
    {
        return cast(s8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS16ToS8(128_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS16ToS8Neg(v: s16)->s8
    {
        return cast(s8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS16ToS8Neg(-129_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS32ToS16(v: s32)->s16
    {
        return cast(s16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS32ToS16(32768_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS64ToS32(v: s64)->s32
    {
        return cast(s32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS64ToS32(2147483648_s64)
}

// =============================================
// Narrowing int-to-int casts — unsigned to unsigned
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU16ToU8(v: u16)->u8
    {
        return cast(u8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU16ToU8(256_u16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU32ToU16(v: u32)->u16
    {
        return cast(u16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU32ToU16(65536_u32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU64ToU32(v: u64)->u32
    {
        return cast(u32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU64ToU32(4294967296_u64)
}

// =============================================
// Int casts — signed to unsigned (negative value)
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS8ToU8(v: s8)->u8
    {
        return cast(u8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS8ToU8(-1_s8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS16ToU16(v: s16)->u16
    {
        return cast(u16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS16ToU16(-1_s16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS32ToU32(v: s32)->u32
    {
        return cast(u32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS32ToU32(-1_s32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castS64ToU64(v: s64)->u64
    {
        return cast(u64, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castS64ToU64(-1_s64)
}

// =============================================
// Int casts — unsigned to signed (value too large)
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU8ToS8(v: u8)->s8
    {
        return cast(s8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU8ToS8(128_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU16ToS16(v: u16)->s16
    {
        return cast(s16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU16ToS16(32768_u16)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU32ToS32(v: u32)->s32
    {
        return cast(s32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU32ToS32(2147483648_u32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castU64ToS64(v: u64)->s64
    {
        return cast(s64, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castU64ToS64(9223372036854775808_u64)
}

// =============================================
// Float-to-int cast overflow — f64 to signed
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToS8(v: f64)->s8
    {
        return cast(s8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToS8(128.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToS8Neg(v: f64)->s8
    {
        return cast(s8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToS8Neg(-129.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToS16(v: f64)->s16
    {
        return cast(s16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToS16(32768.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToS32(v: f64)->s32
    {
        return cast(s32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToS32(2147483648.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToS64(v: f64)->s64
    {
        return cast(s64, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToS64(9223372036854775808.0)
}

// =============================================
// Float-to-int cast overflow — f64 to unsigned
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToU8(v: f64)->u8
    {
        return cast(u8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToU8(256.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToU8Neg(v: f64)->u8
    {
        return cast(u8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToU8Neg(-1.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToU16(v: f64)->u16
    {
        return cast(u16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToU16(65536.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToU32(v: f64)->u32
    {
        return cast(u32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToU32(4294967296.0)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF64ToU64(v: f64)->u64
    {
        return cast(u64, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF64ToU64(18446744073709551616.0)
}

// =============================================
// Float-to-int cast overflow — f32
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF32ToS8(v: f32)->s8
    {
        return cast(s8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF32ToS8(128.0_f32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF32ToU8(v: f32)->u8
    {
        return cast(u8, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF32ToU8(256.0_f32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF32ToS16(v: f32)->s16
    {
        return cast(s16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF32ToS16(32768.0_f32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF32ToU16(v: f32)->u16
    {
        return cast(u16, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF32ToU16(65536.0_f32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF32ToS32(v: f32)->s32
    {
        return cast(s32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF32ToS32(2147483648.0_f32)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func castF32ToU32(v: f32)->u32
    {
        return cast(u32, v)     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run castF32ToU32(4294967296.0_f32)
}

// =============================================
// #wrap modifier — suppresses overflow
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addWrapU8(a, b: u8)->u8
    {
        return a + #wrap b
    }

    const value = #run addWrapU8(255_u8, 1_u8)
    Swag.require(value == 0_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subWrapU8(a, b: u8)->u8
    {
        return a - #wrap b
    }

    const value = #run subWrapU8(0_u8, 1_u8)
    Swag.require(value == 255_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulWrapU8(a, b: u8)->u8
    {
        return a * #wrap b
    }

    const value = #run mulWrapU8(128_u8, 2_u8)
    Swag.require(value == 0_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlWrapU8(a, count: u8)->u8
    {
        return a << #wrap count
    }

    const value = #run shlWrapU8(0x81_u8, 7_u8)
    Swag.require(value == 0x80_u8)
}

// #wrap is redundant on << and a negative count still errors.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlWrapNegCount(a, count: s8)->s8
    {
        return a << #wrap count     // swc-expected-error {{safety_err_runtime}}
    }

    const value = #run shlWrapNegCount(1_s8, -1_s8)
}

// #wrap on << keeps the ordinary truncating result.
#test
{
    #[Swag.Safety(.Overflow, true)]
    func shlWrapBitLoss(a, count: s8)->s8
    {
        return a << #wrap count
    }

    const value = #run shlWrapBitLoss(64_s8, 1_s8)
    Swag.require(value == -128_s8)
}

// #wrap on <<= keeps the ordinary truncating result.
#test
{
    #[Swag.Optimize(false), Swag.Safety(.Overflow, true)]
    func shlAssignWrapBitLoss()->u8
    {
        var v: u8 = 128
        v <<= #wrap 1
        return v
    }

    const value = #run shlAssignWrapBitLoss()
    Swag.require(value == 0_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func wrapCastU16ToU8(v: u16)->u8
    {
        return cast #wrap(u8, v)
    }

    const value = #run wrapCastU16ToU8(257_u16)
    Swag.require(value == 1_u8)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func wrapCastS8ToU8(v: s8)->u8
    {
        return cast #wrap(u8, v)
    }

    const value = #run wrapCastS8ToU8(-1_s8)
    Swag.require(value == 255_u8)
}

// =============================================
// #prom modifier — promote to larger type
// =============================================

#test
{
    #[Swag.Safety(.Overflow, true)]
    func addPromS8(a, b: s8)->s32
    {
        return a + #prom b
    }

    const value = #run addPromS8(127_s8, 1_s8)
    Swag.require(value == 128)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func subPromS8(a, b: s8)->s32
    {
        return a - #prom b
    }

    const value = #run subPromS8(-128_s8, 1_s8)
    Swag.require(value == -129)
}

#test
{
    #[Swag.Safety(.Overflow, true)]
    func mulPromS8(a, b: s8)->s32
    {
        return a * #prom b
    }

    const value = #run mulPromS8(127_s8, 2_s8)
    Swag.require(value == 254)
}
