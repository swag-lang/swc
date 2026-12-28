#global internal
#global namespace Semantic

using Core, Core.Math, Swag

// Holds an integer constant whose type is not settled: a sign and a magnitude.
//
// It covers the values of every integer type, which none of them does alone.
struct WideInteger
{
    magnitude:  u64      // Distance to zero, without what `high` holds
    isNegative: bool     // Below zero
    high:       u64      // Upper half of the distance to zero, which only an untyped number needs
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

    // Reads a number of 128 bits, whose upper half tells the sign.
    func fromWords(low, high: u64)->WideInteger
    {
        let isNegative = (high >> 63) != 0
        if not isNegative
        {
            return {low, false, high}
        }

        return {0_u64 - #wrap low, true, low == 0 ? 0_u64 - #wrap high : ~high}
    }

    // Returns the upper half of the two's complement pattern of the value.
    mtd const upperBits()->u64 => not .isNegative ? .high : .magnitude == 0 ? 0_u64 - #wrap .high : ~.high

    // Returns the lower half of the two's complement pattern of the value.
    mtd const toBits()->u64 => .isNegative ? 0_u64 - #wrap .magnitude : .magnitude

    // Returns whether the value can be stored in a type of kind `kind`.
    mtd const fits(kind: TypeKind)->bool
    {
        let bits = bitWidth(kind)
        if .high != 0
        {
            return false
        }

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

    // Returns whether the value is zero.
    mtd const isZero()->bool => .magnitude == 0 and .high == 0

    // Returns whether 128 bits hold the value with its sign.
    mtd const isHeld()->bool => .high >> 63 == 0

    // Returns whether the distance to zero is below the one of `other`.
    mtd const isNearer(other: WideInteger)->bool
    {
        return .high < other.high or .high == other.high and .magnitude < other.magnitude
    }

    // Returns -1, 0 or 1 when the value is below, equal to or above `other`.
    mtd const orderOf(other: WideInteger)->s32
    {
        if .isNegative != other.isNegative
        {
            return .isNegative ? -1 : 1
        }

        if .isNearer(other)
        {
            return .isNegative ? 1 : -1
        }

        return not other.isNearer(deref me) ? 0 : .isNegative ? -1 : 1
    }

    // Adds `other` into this value and returns whether the result can be held.
    mtd add(other: WideInteger)->bool
    {
        if .isNegative == other.isNegative
        {
            let sum   = .magnitude + #wrap other.magnitude
            let carry = sum < .magnitude ? 1_u64 : 0_u64
            .magnitude = sum
            .high      = .high + #wrap other.high + #wrap carry
            return .isHeld()
        }

        var far  = deref me
        var near = other
        if .isNearer(other)
        {
            far  = other
            near = deref me
        }

        let borrow = far.magnitude < near.magnitude ? 1_u64 : 0_u64
        .magnitude  = far.magnitude - #wrap near.magnitude
        .high       = far.high - near.high - borrow
        .isNegative = far.isNegative and not .isZero()
        return true
    }

    // Multiplies this value by `other` and returns whether the result can be held.
    mtd multiply(other: WideInteger)->bool
    {
        var upper, crossed, spilled: u64
        let low   = Swag.mulWide(.magnitude, other.magnitude, ref upper)
        let first = Swag.mulWide(.high, other.magnitude, ref crossed)
        let then  = Swag.mulWide(.magnitude, other.high, ref spilled)
        let sum   = upper + #wrap first
        let total = sum + #wrap then
        let isOk  = crossed == 0 and
                    spilled == 0 and
                    (.high == 0 or other.high == 0) and
                    sum >= upper and
                    total >= sum
        .magnitude  = low
        .high       = total
        .isNegative = .isNegative != other.isNegative and not .isZero()
        return isOk and .isHeld()
    }

    // Moves the distance to zero by `count` bits to the left, and returns whether the result can be held.
    mtd shiftLeft(count: u64)->bool
    {
        if .isZero()
        {
            return true
        }

        if count >= 128
        {
            return false
        }

        let before = deref me
        let bits   = cast(u32, count % 64)
        if count >= 64
        {
            .high      = .magnitude
            .magnitude = 0
        }

        if bits != 0
        {
            .high      = (.high << #wrap bits) | (.magnitude >> (64 - bits))
            .magnitude = .magnitude << #wrap bits
        }

        var back = deref me
        back.shiftDistance(count)
        return .isHeld() and back.magnitude == before.magnitude and back.high == before.high
    }

    // Moves the value by `count` bits to the right. What is lost rounds it down.
    mtd shiftRight(count: u64)
    {
        let before = deref me
        .shiftDistance(count)
        if not .isNegative
        {
            return
        }

        var back = deref me
        if count >= 128 or
           not back.shiftLeft(count) or
           back.magnitude != before.magnitude or
           back.high != before.high
        {
            discard .add({1, true})
        }
    }

    // Moves the distance to zero by `count` bits to the right.
    mtd shiftDistance(count: u64)
    {
        if count >= 128
        {
            .magnitude = 0
            .high      = 0
            return
        }

        if count >= 64
        {
            .magnitude = .high
            .high      = 0
        }

        let bits = cast(u32, count % 64)
        if bits != 0
        {
            .magnitude = (.magnitude >> bits) | (.high << #wrap (64 - bits))
            .high      >>= bits
        }
    }

    // Divides the distance to zero by the one of `other`, which is not zero, and returns what remains.
    //
    // Neither sign changes.
    mtd divide(other: WideInteger)->WideInteger
    {
        if .high == 0 and other.high == 0
        {
            let rest = WideInteger{.magnitude % other.magnitude, .isNegative}
            .magnitude /= other.magnitude
            return rest
        }

        var rest     = WideInteger{0, .isNegative}
        var quotient = WideInteger{0, .isNegative}
        for i in 128_u64
        {
            var digit = deref me
            digit.shiftDistance(127 - i)
            discard quotient.shiftLeft(1)
            discard rest.shiftLeft(1)
            rest.magnitude |= digit.magnitude & 1
            if not rest.isNearer(other)
            {
                let borrow = rest.magnitude < other.magnitude ? 1_u64 : 0_u64
                rest.magnitude     = rest.magnitude - #wrap other.magnitude
                rest.high          = rest.high - other.high - borrow
                quotient.magnitude |= 1
            }
        }

        .magnitude = quotient.magnitude
        .high      = quotient.high
        return rest
    }

    // Returns the nearest float.
    mtd const toFloat()->f64
    {
        var distance = cast(f64, .magnitude)
        if .high != 0
        {
            // What the lower half loses only decides how the rest rounds.
            let count = cast(u64, 64 - Swag.leadingZeros(.high))
            var short = deref me
            short.shiftDistance(count)
            var back = short
            discard back.shiftLeft(count)
            let lost = back.magnitude != .magnitude ? 1_u64 : 0_u64
            distance = cast(f64, short.magnitude | lost) * Math.pow(2.0_f64, cast(f64, count))
        }

        return .isNegative ? -distance : distance
    }

    // Returns the value in base ten.
    mtd const toText()->String
    {
        // The largest power of ten that 64 bits hold.
        const Group = 10_000_000_000_000_000_000_u64
        var rest = deref me
        var text: String
        while rest.high != 0
        {
            let digits = rest.divide({Group, false})
            let part   = Format.toString("%", digits.magnitude)
            var longer: String
            for _ in 19 - part.count
            {
                longer.append('0'_u8)
            }

            longer.append(part.toString())
            longer.append(text.toString())
            text = #move longer
        }

        return String.join("", .isNegative ? "-" : "", Format.toString("%", rest.magnitude).toString(), text.toString())
    }

    // Returns the negated value.
    mtd const negated()->WideInteger => {.magnitude, not .isNegative and not .isZero(), .high}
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
        if right.isZero()
        {
            return .DivideByZero
        }

        // The minimum value modulo -1 overflows the division it comes with.
        let rest = value.divide(right)
        value.isNegative = left.isNegative != right.isNegative
        isExact = kind == .IntegerLiteral or value.isZero() or value.fits(kind)
        if operator == .SymPercent
        {
            value = rest
        }

        value.isNegative = value.isNegative and not value.isZero()

    default:

        func combine(operator: TokenKind, a, b: u64)->u64
        {
            return operator == .SymAmpersand ? a & b : operator == .SymPipe ? a | b : a ^ b
        }

        let low  = combine(operator, left.toBits(), right.toBits())
        let high = combine(operator, left.upperBits(), right.upperBits())
        deref result = WideInteger.fromWords(low, high)
        return .Done
    }

    deref result = value
    if kind == .IntegerLiteral
    {
        return isExact ? .Done : .Overflow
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
        case .SymPlus:     return addFloats(a, b)
        case .SymMinus:    return a - b
        case .SymAsterisk: return multiplyFloats(a, b)
        default:           return a / b
        }
    }

    switch operator
    {
    case .SymPlus:     return addFloats(left, right)
    case .SymMinus:    return left - right
    case .SymAsterisk: return multiplyFloats(left, right)
    default:           return left / right
    }
}

// Reads an integer literal: decimal, `0x` or `0b`, with its `_` separators.
//
// Returns false when it does not fit 127 bits, the most that a constant without a type has.
func parseInteger(text: string, result: *WideInteger)->bool
{
    var base  = 10_u64
    var value = WideInteger{}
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
        if not value.multiply({base, false}) or not value.add({digit, false})
        {
            return false
        }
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
        for _ in maxDigits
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
// A multi-line literal is made of the lines between its quotes, each without the indentation of the
// closing ones. The line endings after the opening quotes and before the closing ones are no part
// of it. The lexer has checked that layout.
func decodeString(text: string, flags: TokenFlags, isMultiLine: bool)->String
{
    let quotes    = isMultiLine ? 3_u64 : 1_u64
    var body      = text[quotes until text.count - quotes]
    let isEscaped = flags & .Escaped and not (flags & .Raw)
    let isLaidOut = isMultiLine and flags & .EolInside
    var indent    = ""
    if isLaidOut
    {
        var last = body.count
        while last > 0 and isBlankByte(body[last - 1])
        {
            last -= 1
        }

        indent = body[last to]
        var first = 0_u64
        while first < body.count and not isEolByte(body[first])
        {
            first += 1
        }

        first += Utf8.startsWith(body[first to], "\r\n") ? 2 : 1
        var stop = Math.max(last, 1) - 1
        if stop > 0 and body[stop] == '\n' and body[stop - 1] == '\r'
        {
            stop -= 1
        }

        body = first < stop ? body[first until stop] : ""
    }

    var result: String
    if not isEscaped and not isLaidOut
    {
        result.append(body)
        return result
    }

    // Returns the index after the indentation of the line that starts at `at`. A blank line may hold less.
    func pastIndent(body: string, at: u64, indent: string)->u64
    {
        if Utf8.startsWith(body[at to], indent)
        {
            return at + indent.count
        }

        var index = at
        while index < body.count and isBlankByte(body[index])
        {
            index += 1
        }

        return index
    }

    var i = isLaidOut ? pastIndent(body, 0, indent) : 0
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
            if isLaidOut
            {
                i = pastIndent(body, i, indent)
            }

            continue
        }

        // The backslash of the last line joins it with nothing.
        if c == '\\' and isEscaped and i + 1 == body.count
        {
            break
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

private func isBlankByte(c: u8)->bool => c == ' ' or c == '\t'
private func isEolByte(c: u8)->bool => c == '\n' or c == '\r'
