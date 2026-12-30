#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace StrConv

using Globalization, Swag, Errors

// Returns the length of a numeric token as its parser reports it.
private func tokenLength(byteCount: u64)->u32 fail
    where never locks
{
    if byteCount > Swag.U32.Max
    {
        fail OverflowError{"numeric token exceeds the supported length"}
    }

    return cast(u32, byteCount)
}

// Reads the hexadecimal (`Bits` is 4) or binary (`Bits` is 1) digits at the start of `str`.
//
// Once a digit no longer fits, `ovf` is set and `value` keeps the digits read before it.
private func parseBinaryDigits!{Bits: u32}(str: string)->struct { value: u64, eat: u32, ovf: bool } fail
    where never locks
{
    #[Swag.Inline]
    func isAccepted(c: u8)->bool
        where never locks => Bits == 4 ? Latin1.isHexDigit(c) : Latin1.isBinDigit(c)

    var value    = 0_u64
    var overflow = false
    var count    = 0_u64
    while count < str.count and isAccepted(str[count])
    {
        if value >> (64 - Bits)
        {
            overflow = true
        }
        else
        {
            // A letter has bit 6 set, and its low bits count from 1.
            let c     = str[count]
            let digit = (c & 0xF) + (c & 0x40 ? 9 : 0)
            value = value << Bits | digit
        }

        count += 1
    }

    if not count
    {
        fail SyntaxError{}
    }

    return {value, try tokenLength(count), overflow}
}

// Reads the decimal digits at the start of `digits`. Once the value exceeds `maximum`, `overflow`
// is set and `value` stays at `maximum`, which must need at least 19 digits.
private func readDecimal(digits: string, maximum: u64)->struct { value: u64, count: u64, overflow: bool }
    where never locks
{
    const UncheckedDigits = 18_u64
    let unchecked = Math.min(digits.count, UncheckedDigits)
    var value     = 0_u64
    var count     = 0_u64
    while count < unchecked and Latin1.isDigit(digits[count])
    {
        value = value * 10 + cast(u64, digits[count] - '0')
        count += 1
    }

    var overflow = false
    while count < digits.count and Latin1.isDigit(digits[count])
    {
        let digit = cast(u64, digits[count] - '0')
        if value > (maximum - digit) / 10
        {
            value    = maximum
            overflow = true
        }
        else
        {
            value = value * 10 + digit
        }

        count += 1
    }

    return {value, count, overflow}
}

// Parses the hexadecimal digits at the start of `str` as an unsigned integer.
//
// Returns the value, the number of bytes consumed in `eat`, and `ovf` set when the value does not
// fit in a `u64`; the remaining digits are consumed all the same. Fails with
// [[Core.Errors.SyntaxError]] when `str` does not start with a hexadecimal digit.
func parseX64(str: string)->struct { value: u64, eat: u32, ovf: bool } fail
    where never locks => try parseBinaryDigits!{4}(str)

// Parses the binary digits at the start of `str` as an unsigned integer.
//
// Returns the value, the number of bytes consumed in `eat`, and `ovf` set when the value does not
// fit in a `u64`; the remaining digits are consumed all the same. Fails with
// [[Core.Errors.SyntaxError]] when `str` does not start with '0' or '1'.
func parseB64(str: string)->struct { value: u64, eat: u32, ovf: bool } fail
    where never locks => try parseBinaryDigits!{1}(str)

private func parseNarrowUnsigned!{T}(str: string, maximum: T)->struct { value: T, eat: u32, ovf: bool } fail
    where never locks
{
    let {value, eat, ovf} = try parseU64(str)
    if value > cast(u64, maximum)
    {
        return {value: maximum, eat: eat, ovf: true}
    }

    return {value: cast(T, value), eat: eat, ovf: ovf}
}

// Parses the unsigned integer at the start of `str` as a `u8`, like [[Core.StrConv.parseU64]].
//
// A value above `Swag.U8.Max` saturates to it and sets `ovf`.
func parseU8(str: string)->struct { value: u8, eat: u32, ovf: bool } fail
    where never locks => try parseNarrowUnsigned(str, Swag.U8.Max)

// Parses the unsigned integer at the start of `str` as a `u16`, like [[Core.StrConv.parseU64]].
//
// A value above `Swag.U16.Max` saturates to it and sets `ovf`.
func parseU16(str: string)->struct { value: u16, eat: u32, ovf: bool } fail
    where never locks => try parseNarrowUnsigned(str, Swag.U16.Max)

// Parses the unsigned integer at the start of `str` as a `u32`, like [[Core.StrConv.parseU64]].
//
// A value above `Swag.U32.Max` saturates to it and sets `ovf`.
func parseU32(str: string)->struct { value: u32, eat: u32, ovf: bool } fail
    where never locks => try parseNarrowUnsigned(str, Swag.U32.Max)

// Parses the unsigned integer at the start of `str`.
//
// Accepts decimal digits, or a `0x` or `0b` prefix followed by hexadecimal or binary digits.
// Returns the value, the number of bytes consumed in `eat`, and `ovf` set when the value does not
// fit in a `u64`. Fails with [[Core.Errors.SyntaxError]] when `str` does not start with a digit.
func parseU64(str: string)->struct { value: u64, eat: u32, ovf: bool } fail
    where never locks
{
    if str.count >= 2 and str[0] == '0'
    {
        let prefix = str[1] | 32
        if prefix == 'x' or prefix == 'b'
        {
            let {value, eat, ovf} = prefix == 'x' ? try parseX64(str[2 to]) : try parseB64(str[2 to])
            return {value, try tokenLength(cast(u64, eat) + 2), ovf}
        }
    }

    let {value, count, overflow} = readDecimal(str, Swag.U64.Max)
    if not count
    {
        fail SyntaxError{}
    }

    return {value, try tokenLength(count), overflow}
}

private func parseNarrowSigned!{T}(str: string, minimum, maximum: T)->struct { value: T, eat: u32, ovf: bool } fail
    where never locks
{
    let {value, eat, ovf} = try parseS64(str)
    if value < cast(s64, minimum)
    {
        return {value: minimum, eat: eat, ovf: true}
    }

    if value > cast(s64, maximum)
    {
        return {value: maximum, eat: eat, ovf: true}
    }

    return {value: cast(T, value), eat: eat, ovf: ovf}
}

// Parses the signed decimal integer at the start of `str` as an `s8`, like [[Core.StrConv.parseS64]].
//
// A value outside the `s8` range saturates to the nearest bound and sets `ovf`.
func parseS8(str: string)->struct { value: s8, eat: u32, ovf: bool } fail
    where never locks => try parseNarrowSigned(str, Swag.S8.Min, Swag.S8.Max)

// Parses the signed decimal integer at the start of `str` as an `s16`, like [[Core.StrConv.parseS64]].
//
// A value outside the `s16` range saturates to the nearest bound and sets `ovf`.
func parseS16(str: string)->struct { value: s16, eat: u32, ovf: bool } fail
    where never locks => try parseNarrowSigned(str, Swag.S16.Min, Swag.S16.Max)

// Parses the signed decimal integer at the start of `str` as an `s32`, like [[Core.StrConv.parseS64]].
//
// A value outside the `s32` range saturates to the nearest bound and sets `ovf`.
func parseS32(str: string)->struct { value: s32, eat: u32, ovf: bool } fail
    where never locks => try parseNarrowSigned(str, Swag.S32.Min, Swag.S32.Max)

// Parses the signed decimal integer at the start of `str`.
//
// An optional leading sign is spelled as in the current culture's number format. Returns the
// value, the number of bytes consumed in `eat`, and `ovf` set when the value does not fit in an
// `s64`; on overflow, `value` saturates to the signed bound. Fails with
// [[Core.Errors.ParseIncompleteError]] when `str` holds only a sign, and with
// [[Core.Errors.SyntaxError]] when no digit follows.
func parseS64(str: string)->struct { value: s64, eat: u32, ovf: bool } fail
    where never locks
{
    let format = currentNumberFormat()
    return try parseS64WithSigns(str, format.negativeSign, format.positiveSign)
}

// Parses XML's ASCII signs or the localized signs written by earlier encoders.
internal func parseS64ForXml(str: string)->struct { value: s64, eat: u32, ovf: bool } fail
    where never locks
{
    if str.count and (Latin1.isDigit(str[0]) or str[0] == '-' or str[0] == '+')
    {
        return try parseS64WithSigns(str, '-', '+')
    }

    return try parseS64(str)
}

private func parseS64WithSigns(str: string, negativeSign, positiveSign: u8)->struct { value: s64, eat: u32, ovf: bool } fail
    where never locks
{
    if not str.count
    {
        fail SyntaxError{}
    }

    let isNegative = str[0] == negativeSign
    let signBytes  = isNegative or str[0] == positiveSign ? 1_u64 : 0_u64
    if signBytes == str.count
    {
        fail ParseIncompleteError{}
    }

    const MinMagnitude = cast(u64, Swag.S64.Max) + 1
    let maximum = isNegative ? MinMagnitude : cast(u64, Swag.S64.Max)
    let {value: magnitude, count, overflow} = readDecimal(str[signBytes to], maximum)
    if not count
    {
        fail SyntaxError{}
    }

    let eat = try tokenLength(signBytes + count)
    if magnitude == MinMagnitude
    {
        return {Swag.S64.Min, eat, overflow}
    }

    let value = cast(s64, magnitude)
    return {isNegative ? -value : value, eat, overflow}
}

// Parses the floating-point number at the start of `str` as an `f32`, like [[Core.StrConv.parseF64]].
//
// A magnitude below `Swag.F32.MinNormal` is kept as the subnormal value it rounds to, or as zero, the way
// [[Core.StrConv.parseF64]] treats an `f64`: every `f32` written with enough digits reads back
// unchanged. A magnitude that rounds past `Swag.F32.Max` saturates to that bound and sets `ovf`.
func parseF32(str: string)->struct { value: f32, eat: u32, ovf: bool } fail
    where never locks => try parseF32WithFormat(str, deref currentNumberFormat())

// Parses an invariant-culture floating-point number as an `f32`.
public func parseF32Invariant(str: string)->struct { value: f32, eat: u32, ovf: bool } fail
    where never locks => try parseF32WithFormat(str, NumberFormatInfo{})

private func parseF32WithFormat(str: string, numberFormat: NumberFormatInfo)->struct { value: f32, eat: u32, ovf: bool } fail
    where never locks
{
    let {value, eat, ovf} = try Atod.parse(str, numberFormat)
    var overflow = ovf
    let rounded  = overflow ? 0 : try Atod.roundF32WithOverflow(value, str, eat, numberFormat, ref overflow)
    if overflow
    {
        return {value: value < 0 ? -Swag.F32.Max : Swag.F32.Max, eat: eat, ovf: true}
    }

    return {value: rounded, eat: eat, ovf: false}
}

// Parses the floating-point number at the start of `str`.
//
// Returns the value, the number of bytes consumed in `eat`, and `ovf` set when the value does not
// fit in an `f64`. Signs and the decimal separator are spelled as in the current culture's number
// format.
func parseF64(str: string)->struct { value: f64, eat: u32, ovf: bool } fail
    where never locks => try StrConv.Atod.parse(str)

// Parses an invariant-culture floating-point number as an `f64`.
public func parseF64Invariant(str: string)->struct { value: f64, eat: u32, ovf: bool } fail
    where never locks => try StrConv.Atod.parse(str, NumberFormatInfo{})

// Matches the ASCII spelling at the start of `text`. Text conversions also accept 0/1 and
// the capitalized forms. The JSON scanner can ask for null while skipping an untyped value.
#[Swag.Inline]
internal func booleanLiteralWidth(text: [..] const u8, includeNull = false, legacy = false)->u64
    where never locks
{
    if legacy and text.count and (text[0] == '0' or text[0] == '1')
    {
        return 1
    }

    if text.count < 4
    {
        return 0
    }

    let word = Math.readLittleEndian!{u32}(text, 0)
    if word == 0x6575_7274 or
       (includeNull and word == 0x6C6C_756E) or
       (legacy and (word == 0x4555_5254 or word == 0x6575_7254))
    {
        return 4
    }

    if text.count < 5
    {
        return 0
    }

    let last = text[4]
    if (word == 0x736C_6166 and last == 'e') or
       (legacy and ((word == 0x736C_6146 and last == 'e') or (word == 0x534C_4146 and last == 'E')))
    {
        return 5
    }

    return 0
}

// Parses the boolean word at the start of `str`.
//
// Accepts `1`, `true`, `TRUE` and `True` for true, and `0`, `false`, `FALSE` and `False` for
// false. Returns the value and the number of bytes consumed in `eat`. Fails with
// [[Core.Errors.SyntaxError]] for any other word.
func parseBool(str: string)->struct { value: bool, eat: u32 } fail
    where never locks
{
    if not str.count
    {
        fail SyntaxError{}
    }

    let width = booleanLiteralWidth(str, legacy: true)
    if not width
    {
        fail SyntaxError{}
    }

    if width != str.count
    {
        let first     = str[width]
        let character = Latin1.isAscii(first) ? cast(rune, first) :
                        Utf8.decodeRune(str[width to]).c
        if Unicode.isLatin1(character) and Latin1.isLetterOrDigit(cast(u8, character))
        {
            fail SyntaxError{}
        }
    }

    return {value: width == 4 or (width == 1 and str[0] == '1'), eat: cast(u32, width)}
}

// Decodes the rune at the start of `str` and returns it with the number of bytes it occupies.
//
// An invalid sequence returns [[Core.Utf8.RuneError]] with `eat` 1. Fails with
// [[Core.Errors.SyntaxError]] when `str` is empty.
func parseRune(str: string)->struct { value: rune, eat: u32 } fail
    where never locks
{
    let byteCount = str.count
    if not byteCount
    {
        fail SyntaxError{}
    }

    let decoded = Utf8.decodeRune(str)
    return {value: decoded.c, eat: decoded.eat}
}

// Returns the identifier at the start of `str`.
//
// An identifier starts with '_' or a Latin-1 letter and continues with '_', Latin-1 letters, and
// digits. These characters are decoded from UTF-8. Fails with [[Core.Errors.SyntaxError]] when
// `str` does not start with one.
func parseIdentifier(str: string)->string fail
    where never locks
{
    var endByte = 0_u64
    while endByte < str.count
    {
        let {c, eat}   = Utf8.decodeRune(str[endByte to])
        let isAccepted = c == '_' or
                         (Unicode.isLatin1(c) and
                          (endByte ? Latin1.isLetterOrDigit(cast(u8, c)) : Latin1.isLetter(cast(u8, c))))
        if not isAccepted
        {
            break
        }

        endByte += eat
    }

    if not endByte
    {
        fail SyntaxError{}
    }

    return str[until endByte]
}

// Parses the text at the start of `str` into `result` and returns the number of bytes consumed.
//
// Text that starts with '"' ends at the next '"', and neither quote is stored; other text runs to
// the end of `str`. Fails with [[Core.Errors.SyntaxError]] when `str` is empty, and with
// [[Core.Errors.ParseIncompleteError]] when the closing quote is missing.
func parseString(result: *String, str: string)->u32 fail
    where ends result
{
    if not str.count
    {
        fail SyntaxError{}
    }

    result.clear()

    let isQuoted = str[0] == '"'
    var index    = isQuoted ? 1_u64 : 0_u64
    while index < str.count and not (isQuoted and str[index] == '"')
    {
        var c = str[index]
        if c == '\\'
        {
            index += 1
            if index == str.count
            {
                fail SyntaxError{}
            }

            switch str[index]
            {
            case 't': c = '\t'
            case 'n': c = '\n'
            default:  c = str[index]
            }
        }

        deref result += c
        index        += 1
    }

    if isQuoted
    {
        if index == str.count
        {
            fail ParseIncompleteError{}
        }

        index += 1
    }

    if index > Swag.U32.Max
    {
        fail OverflowError{"string token exceeds the supported length"}
    }

    return cast(u32, index)
}

// Parses the text at the start of `str` and returns it with the number of bytes consumed.
//
// The rules are those of the overload that fills a caller's [[Core.String]].
func parseString(str: string)->struct { value: String, eat: u32 } fail
{
    var result: #returntype
    result.eat = try parseString(ref result.value, str)
    return result
}

// Require a complete number, preserving overflow priority over trailing text.
private func requireCompleteNumber!{T}(parsed: struct {value: T, eat: u32, ovf: bool}, byteCount: u64)->T fail
    where never locks
{
    if parsed.ovf
    {
        fail OverflowError{}
    }

    if parsed.eat != byteCount
    {
        fail SyntaxError{}
    }

    return parsed.value
}

// Converts the whole of `str` to an `s8`.
//
// Fails with [[Core.Errors.OverflowError]] when the value does not fit, and with
// [[Core.Errors.SyntaxError]] when `str` holds anything after the number.
func toS8(str: string)->s8 fail
    where never locks => try requireCompleteNumber(try parseS8(str), str.count)

// Converts the whole of `str` to an `s16`, like [[Core.StrConv.toS8]].
func toS16(str: string)->s16 fail
    where never locks => try requireCompleteNumber(try parseS16(str), str.count)

// Converts the whole of `str` to an `s32`, like [[Core.StrConv.toS8]].
func toS32(str: string)->s32 fail
    where never locks => try requireCompleteNumber(try parseS32(str), str.count)

// Converts the whole of `str` to an `s64`, like [[Core.StrConv.toS8]].
func toS64(str: string)->s64 fail
    where never locks => try requireCompleteNumber(try parseS64(str), str.count)

// Converts the whole of `str` to a `u8`, like [[Core.StrConv.toS8]].
func toU8(str: string)->u8 fail
    where never locks => try requireCompleteNumber(try parseU8(str), str.count)

// Converts the whole of `str` to a `u16`, like [[Core.StrConv.toS8]].
func toU16(str: string)->u16 fail
    where never locks => try requireCompleteNumber(try parseU16(str), str.count)

// Converts the whole of `str` to a `u32`, like [[Core.StrConv.toS8]].
func toU32(str: string)->u32 fail
    where never locks => try requireCompleteNumber(try parseU32(str), str.count)

// Converts the whole of `str` to a `u64`, like [[Core.StrConv.toS8]].
func toU64(str: string)->u64 fail
    where never locks => try requireCompleteNumber(try parseU64(str), str.count)

// Converts the whole of `str` to an `f32`, like [[Core.StrConv.toS8]].
func toF32(str: string)->f32 fail
    where never locks => try requireCompleteNumber(try parseF32(str), str.count)

// Converts the whole of `str` to an `f64`, like [[Core.StrConv.toS8]].
func toF64(str: string)->f64 fail
    where never locks => try requireCompleteNumber(try parseF64(str), str.count)

// Converts the whole of `str` to the integer or floating-point type `T`.
//
// The conversion and its failures are those of the matching `toX` function, such as
// [[Core.StrConv.toS32]] for `s32`.
#[Swag.Propagate]
func toNum!{T}(str: string)->T fail
    where never locks
{
    #static switch T
    {
    case u8:  return toU8(str)
    case u16: return toU16(str)
    case u32: return toU32(str)
    case u64: return toU64(str)
    case s8:  return toS8(str)
    case s16: return toS16(str)
    case s32: return toS32(str)
    case s64: return toS64(str)
    case f32: return toF32(str)
    case f64: return toF64(str)
    default:  #error("invalid type")
    }

    return 0
}
