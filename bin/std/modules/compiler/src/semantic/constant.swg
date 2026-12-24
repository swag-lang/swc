#global internal
#global namespace Semantic

using Core

// Holds an integer constant whose type is not settled: a sign and a magnitude.
//
// It covers the values of every integer type, which none of them does alone.
struct WideInteger
{
    magnitude:  u64      // Distance to zero
    isNegative: bool     // Below zero
}

// States how the evaluation of a constant operation ended.
enum FoldResult: u8
{
    Done              // The value is exact
    Overflow          // The value does not fit
    DivideByZero      // The divisor is zero
    NegativeShift     // The shift amount is below zero
    LargeShift        // The shift amount is not below the width
}

impl WideInteger
{
    // Reads the value stored as `bits` in a type of kind `kind`.
    func fromBits(bits: u64, isSigned: bool)->WideInteger
    {
        if isSigned and (bits >> 63) != 0
        {
            return {0_u64 - #wrap bits, true}
        }

        return {bits, false}
    }

    // Returns the two's complement pattern of the value.
    mtd const toBits()->u64 => .isNegative ? 0_u64 - #wrap .magnitude : .magnitude

    // Returns whether the value can be stored in a type of kind `kind`.
    mtd const fits(kind: TypeKind)->bool
    {
        let bits = bitWidth(kind)
        if TypeTable.isSigned(kind)
        {
            let limit = 1_u64 << (bits - 1)
            return .isNegative ? .magnitude <= limit : .magnitude < limit
        }

        return not .isNegative and (bits == 64 or .magnitude >> bits == 0)
    }

    // Returns the kind an integer literal takes when nothing else decides.
    mtd const defaultKind()->TypeKind
    {
        return .fits(.S32) ? .S32 : .fits(.S64) ? .S64 : .U64
    }

    // Adds `other` into this value and returns whether the result can be held.
    mtd add(other: WideInteger)->bool
    {
        if .isNegative == other.isNegative
        {
            let sum  = .magnitude + #wrap other.magnitude
            let isOk = sum >= .magnitude
            .magnitude = sum
            return isOk
        }

        if .magnitude >= other.magnitude
        {
            .magnitude -= other.magnitude
        }
        else
        {
            .magnitude  = other.magnitude - .magnitude
            .isNegative = other.isNegative
        }

        .isNegative = .isNegative and .magnitude != 0
        return true
    }

    // Multiplies this value by `other` and returns whether the result can be held.
    mtd multiply(other: WideInteger)->bool
    {
        let isOk = .magnitude == 0 or other.magnitude <= Swag.U64.Max / .magnitude
        .magnitude  = .magnitude * #wrap other.magnitude
        .isNegative = .isNegative != other.isNegative and .magnitude != 0
        return isOk
    }

    // Returns the negated value.
    mtd const negated()->WideInteger => {.magnitude, not .isNegative and .magnitude != 0}
}

// Returns the width in bits of a scalar kind.
func bitWidth(kind: TypeKind)->u32
{
    switch kind
    {
    case .Bool, .S8, .U8: return 8
    case .S16, .U16:      return 16
    case .Rune, .S32, .U32, .F32, .CharacterLiteral: return 32
    default:              return 64
    }
}

// Cuts `bits` to the width of `kind`, then extends them to 64 bits as the kind does.
func canonicalBits(kind: TypeKind, bits: u64)->u64
{
    let shift = cast(u32, 64 - bitWidth(kind))
    let high  = bits << #wrap shift
    if TypeTable.isSigned(kind)
    {
        return cast #bit (u64, cast #bit (s64, high) >> shift)
    }

    return high >> shift
}

// Evaluates an integer operator on two values of kind `kind`.
//
// `operator` is the token without its `=`. An overflow still gives the exact result when it can be
// held, which the caller wraps if it accepts that.
func foldInteger(kind: TypeKind, operator: TokenKind, left, right: WideInteger, result: *WideInteger)->FoldResult
{
    var value   = left
    var isExact = true
    switch operator
    {
    case .SymPlus:
        isExact = value.add(right)

    case .SymMinus:
        isExact = value.add(right.negated())

    case .SymAsterisk:
        isExact = value.multiply(right)

    case .SymSlash, .SymPercent:
        if right.magnitude == 0
        {
            return .DivideByZero
        }

        // The minimum value modulo -1 overflows the division it comes with.
        let quotient = WideInteger{left.magnitude / right.magnitude, left.isNegative != right.isNegative}
        isExact = kind == .IntegerLiteral or quotient.magnitude == 0 or quotient.fits(kind)
        value   = quotient
        if operator == .SymPercent
        {
            value = {left.magnitude % right.magnitude, left.isNegative}
        }

        value.isNegative = value.isNegative and value.magnitude != 0

    default:
        let a    = left.toBits()
        let b    = right.toBits()
        let bits = operator == .SymAmpersand ? a & b : operator == .SymPipe ? a | b : a ^ b
        deref result = WideInteger.fromBits(bits, left.isNegative or right.isNegative)
        return .Done
    }

    deref result = value
    if kind == .IntegerLiteral
    {
        return isExact and (value.fits(.S64) or value.fits(.U64)) ? .Done : .Overflow
    }

    return isExact and value.fits(kind) ? .Done : .Overflow
}

// Shifts a canonical value of kind `kind` by `amount` bits, read as a signed count when `isSigned`.
func foldShift(kind: TypeKind, isLeft: bool, value, amount: u64, isSigned, wraps: bool, result: *u64)->FoldResult
{
    let width = bitWidth(kind)
    if isSigned and (amount >> 63) != 0
    {
        return .NegativeShift
    }

    if amount >= width and not wraps
    {
        return .LargeShift
    }

    let count = cast(u32, amount % width)
    if not isLeft
    {
        let isArithmetic = TypeTable.isSigned(kind) or kind == .IntegerLiteral
        deref result = isArithmetic ? cast #bit (u64, cast #bit (s64, value) >> count) : value >> count
        return .Done
    }

    deref result = canonicalBits(kind, value << #wrap count)
    return .Done
}

// Evaluates a float operator. The result of an `f32` operation is rounded to 32 bits.
func foldFloat(kind: TypeKind, operator: TokenKind, left, right: f64)->f64
{
    if kind == .F32
    {
        let a = cast(f32, left)
        let b = cast(f32, right)
        switch operator
        {
        case .SymPlus:     return a + b
        case .SymMinus:    return a - b
        case .SymAsterisk: return a * b
        default:           return a / b
        }
    }

    switch operator
    {
    case .SymPlus:     return left + right
    case .SymMinus:    return left - right
    case .SymAsterisk: return left * right
    default:           return left / right
    }
}

// Reads an integer literal: decimal, `0x` or `0b`, with its `_` separators.
//
// Returns false when it does not fit 64 bits.
func parseInteger(text: string, result: *u64)->bool
{
    var base  = 10_u64
    var value = 0_u64
    var start = 0_u64
    if isBased(text)
    {
        base  = text[1] | 0x20 == 'x' ? 16 : 2
        start = 2
    }

    for i in start until text.count where text[i] != '_'
    {
        let c     = text[i]
        let digit = cast(u64, c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10)
        if value > (Swag.U64.Max - digit) / base
        {
            return false
        }

        value = value * base + digit
    }

    deref result = value
    return true
}

// Returns an integer literal in base ten, whatever its size.
func decimalOf(text: string)->String
{
    let base  = not isBased(text) ? 10_u32 : text[1] | 0x20 == 'x' ? 16 : 2
    let start = base == 10 ? 0_u64 : 2
    var digits: Array!{u8}     // The units first
    for i in start until text.count where text[i] != '_'
    {
        let c     = text[i]
        var carry = cast(u32, c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10)
        for ref digit in digits
        {
            carry       += deref digit * base
            deref digit = cast(u8, carry % 10)
            carry       /= 10
        }

        while carry != 0
        {
            digits.add(cast(u8, carry % 10))
            carry /= 10
        }
    }

    var result: String
    for digit in digits.toSlice().reversed()
    {
        result.append(cast(rune, digit + '0'))
    }

    return result
}

// Returns whether an integer literal takes more than the 128 bits that the compiler computes with.
func isBeyondReach(text: string)->bool
{
    const Limit = "340282366920938463463374607431768211455"
    let digits = decimalOf(text)
    if digits.length != Limit.count
    {
        return digits.length > Limit.count
    }

    for c, i in digits.toString() where c != Limit[i]
    {
        return c > Limit[i]
    }

    return false
}

// Returns whether an integer literal states its base.
func isBased(text: string)->bool
{
    return text.count > 2 and text[0] == '0' and (text[1] | 0x20 == 'x' or text[1] | 0x20 == 'b')
}

// Reads a float literal with its `_` separators, and tells whether it is finite.
func parseFloat(text: string, result: *f64)->bool
{
    var digits: String
    for c in text where c != '_'
    {
        digits.append(c)
    }

    let parsed = catch StrConv.Atod.parse(digits.toSlice()) as error
    {
        discard error
        return false
    }

    deref result = parsed.value
    return not parsed.ovf
}

// Reads the escape sequence at `index`, a backslash, and moves `index` to its last character.
func decodeEscape(text: string, index: *u64)->rune
{
    func hexadecimal(text: string, index: *u64, maxDigits: u32)->rune
    {
        var value = 0_u32
        for maxDigits
        {
            let next = deref index + 1
            if next >= text.count or not Latin1.isHexDigit(text[next])
            {
                break
            }

            let c = text[next]
            value       = value * 16 + (c <= '9' ? c - '0' : (c | 0x20) - 'a' + 10)
            deref index = next
        }

        return cast(rune, value)
    }

    deref index += 1
    let c = text[deref index]
    switch c
    {
    case '0': return '\0'
    case 'a': return '\a'
    case 'b': return '\b'
    case 't': return '\t'
    case 'n': return '\n'
    case 'f': return '\f'
    case 'r': return '\r'
    case 'v': return '\v'
    case 'x': return hexadecimal(text, index, 2)
    case 'u': return hexadecimal(text, index, 4)
    case 'U': return hexadecimal(text, index, 8)
    default:  return c
    }
}

// Returns the characters a string literal stands for.
//
// `column` is the byte column of its first character, which the lines of a multi-line literal
// are aligned on.
func decodeString(text: string, flags: TokenFlags, isMultiLine: bool, column: u32)->String
{
    let quotes    = isMultiLine ? 3_u64 : 1_u64
    let body      = text[quotes until text.count - quotes]
    let isEscaped = flags & .Escaped and not (flags & .Raw)
    let isLaidOut = isMultiLine and flags & .EolInside
    var result: String
    if not isEscaped and not isLaidOut
    {
        result.append(body)
        return result
    }

    var i = 0_u64
    while i < body.count
    {
        let c     = body[i]
        let isEol = c == '\n' or c == '\r'
        if isEol or
           (c == '\\' and
            isEscaped and
            i + 1 < body.count and
            (body[i + 1] == '\n' or body[i + 1] == '\r'))
        {
            if isEol
            {
                result.append('\n'_u8)
            }
            else
            {
                i += 1
            }

            i += body[i] == '\r' and i + 1 < body.count and body[i + 1] == '\n' ? 2 : 1
            for column + cast(u32, quotes)
            {
                if i >= body.count or (body[i] != ' ' and body[i] != '\t')
                {
                    break
                }

                i += 1
            }

            continue
        }

        if c == '\\' and isEscaped
        {
            result.append(decodeEscape(body, ref i))
        }
        else
        {
            result.append(c)
        }

        i += 1
    }

    return result
}
