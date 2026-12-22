#global namespace Usd

using Core, Core.Math

// Reads the long numeric arrays of USDA text, whose elements are independent of one another.
//
// The text of an array is cut in runs between two elements. Counting the elements of each run
// says where it goes, so the runs are then read in parallel straight into the array. This reader
// knows only the plain form exporters write. Whatever else it meets, an error included, it leaves
// to the general reader, which starts the array again: the result and the failures are its own.

private const RunBytes = 64 * 1024_u64

// One part of the text of an array, from `start` until `end`.
private struct TextRun
{
    start:  u64
    end:    u64
    first:  u64      // Index of its first element.
    count:  u64      // Number of elements.
    isRead: bool     // Whether the elements are read, all of them.
}

// How the elements of an array are written.
private struct ElementText
{
    rows:         u64      // Tuples in one element, or zero for a scalar.
    columns:      u64      // Numbers in each tuple.
    isMatrix:     bool     // Whether parentheses enclose the tuples.
    isQuaternion: bool     // Whether the real part, last once packed, is written first.
}

// Returns the bits of the bytes of `block` that `byte` equals.
#[Swag.Inline]
private func matches(block: Simd.U8x32, byte: u8)->u32
{
    return cast(u32, Swag.vecMask(block == Swag.vecSplatWide(byte)))
}

// Returns the offset of the `]` that ends the array whose elements start at `start`, or `U64.Max`
// when anything but plain elements comes before it.
#[Swag.Safety(.BoundCheck | .Overflow, false)]
private func arrayEnd(text: string, start: u64)->u64
{
    #[Swag.Inline]
    func isStop(byte: u8)->bool
    {
        return byte == ']' or byte == '[' or byte == '#' or byte == '/' or byte == '"' or byte == '\''
    }

    let source = text.buffer
    var at     = start
    while text.count - at >= 32
    {
        let block = Simd.loadWide(source + at)
        let stops = matches(block, ']') |
                    matches(block, '#') |
                    matches(block, '/') |
                    matches(block, '"') |
                    matches(block, '\'') |
                    matches(block, '[')
        if stops
        {
            at += Swag.trailingZeros(stops)
            break
        }

        at += 32
    }

    while at < text.count and not isStop(source[at])
    {
        at += 1
    }

    return at < text.count and source[at] == ']' ? at : Swag.U64.Max
}

// Counts the bytes of `text` equal to `byte`.
#[Swag.Safety(.BoundCheck | .Overflow, false)]
private func countByte(text: string, byte: u8)->u64
{
    var result = 0_u64
    var at     = 0_u64
    while text.count - at >= 32
    {
        result += Swag.countOnes(matches(Simd.loadWide(text.buffer + at), byte))
        at     += 32
    }

    while at < text.count
    {
        result += text[at] == byte ? 1 : 0
        at     += 1
    }

    return result
}

#[Swag.Inline, Swag.Safety(.BoundCheck | .Overflow, false)]
private func skipSpaces(source: [*] const u8, at: u64)->u64
{
    // A space after a comma is all there is most of the time.
    var result = at
    while source[result] <= ' ' and
          (source[result] == ' ' or
           source[result] == '\n' or
           source[result] == '\t' or
           source[result] == '\r')
    {
        result += 1
    }

    return result
}

// Returns the end of the element that `at` is in, before the comma that follows it, or `end`.
#[Swag.Safety(.BoundCheck | .Overflow, false)]
private func elementEnd(source: [*] const u8, at, end: u64, layout: ElementText)->u64
{
    var result = at
    if not layout.rows
    {
        while result < end and source[result] != ','
        {
            result += 1
        }

        return result
    }

    while result < end
    {
        let isClosing = source[result] == ')'
        result += 1
        if not isClosing
        {
            continue
        }

        // Another parenthesis ends a matrix.
        if layout.isMatrix
        {
            result = skipSpaces(source, result)
            if result >= end or source[result] != ')'
            {
                continue
            }

            result += 1
        }

        return result
    }

    return end
}

// Reads the unsigned decimal digits at `at`, which it moves after them, onto `number`.
#[Swag.Inline, Swag.Safety(.BoundCheck | .Overflow, false)]
private func readDigits(source: [*] const u8, at: *u64, limit: u64, number: u64)->u64
{
    var result = number
    var next   = deref at

    // Eight digits at once. The sum of a digit and 0x46, or its difference with 0x30, has its
    // high bit when the byte is not one.
    while next + 8 <= limit
    {
        var word = cast([*] const u64, source + next)[0]
        if ((word + #wrap 0x4646_4646_4646_4646) | (word - #wrap 0x3030_3030_3030_3030)) & 0x8080_8080_8080_8080
        {
            break
        }

        word -= 0x3030_3030_3030_3030
        word = (word * 10) + (word >> 8)
        word = (((word & 0x0000_00FF_0000_00FF) * #wrap 0x000F_4240_0000_0064) +
                #wrap (((word >> 16) & 0x0000_00FF_0000_00FF) * #wrap 0x0000_2710_0000_0001)) >> 32
        result = result * #wrap 100_000_000 + #wrap word
        next   += 8
    }

    while cast #wrap(u8, source[next] - #wrap '0') < 10
    {
        result = result * #wrap 10 + #wrap cast(u64, source[next] - #wrap '0')
        next   += 1
    }

    deref at = next
    return result
}

// The most digits that always fit 64 bits.
private const MaxDigits = 19_u64

// Reads a number that converts to a double with one exact operation, which is most of them.
// Returns false, without moving `at`, for the others and for what is not a number.
#[Swag.Inline, Swag.Safety(.BoundCheck | .Overflow, false)]
private func readPlainFloat(source: [*] const u8, at: *u64, limit: u64, output: *f64)->bool
{
    const PowersOfTen: [23] f64 = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
                                   1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]
    const ExactMantissa = 1_u64 << 53

    var next       = deref at
    let isNegative = source[next] == '-'
    if isNegative
    {
        next += 1
    }

    let start    = next
    var mantissa = readDigits(source, ref next, limit, 0)
    var digits   = next - start
    if not digits
    {
        return false
    }

    var exponent = 0_s64
    if source[next] == '.'
    {
        next += 1
        let fraction = next
        mantissa = readDigits(source, ref next, limit, mantissa)
        let count = next - fraction
        if not count
        {
            return false
        }

        digits   += count
        exponent = -cast(s64, count)
    }

    if source[next] | 32 == 'e'
    {
        next += 1
        let isDivision = source[next] == '-'
        if isDivision or source[next] == '+'
        {
            next += 1
        }

        let first = next
        let power = readDigits(source, ref next, limit, 0)
        if next == first or next - first > 3
        {
            return false
        }

        exponent += isDivision ? -cast(s64, power) : cast(s64, power)
    }

    if digits > MaxDigits or mantissa > ExactMantissa or exponent < -22 or exponent > 22
    {
        return false
    }

    let whole  = cast(f64, cast(s64, mantissa))
    let result = exponent < 0 ? whole / PowersOfTen[-exponent] : whole * PowersOfTen[exponent]
    deref output = isNegative ? -result : result
    deref at     = next
    return true
}

// Reads one number of `kind`, whose packed form is a `T`.
#[Swag.Inline, Swag.Safety(.BoundCheck | .Overflow, false)]
private func readNumber!{T}(text: string, at: *u64, end: u64, kind: ComponentKind, output: *T)->bool
{
    let source = text.buffer
    if kind == .Half or kind == .Float or kind == .Double
    {
        var number: f64
        if not readPlainFloat(source, at, text.count, ref number)
        {
            // Long numbers, large exponents, infinities and NaN.
            var scanner = TextScanner{text: text[until end], offset: deref at}
            number   = catch readFloatingPoint(ref scanner) { return false; }
            deref at = scanner.offset
        }

        #static if #sizeof(T) == 8
        {
            deref output = cast #wrap(T, cast #bit(u64, number))
        }

        #static if #sizeof(T) == 4
        {
            deref output = cast #wrap(T, cast #bit(u32, toSingle(number)))
        }

        #static if #sizeof(T) == 2
        {
            deref output = cast #wrap(T, floatToHalf(toSingle(number)))
        }

        return true
    }

    let isNegative = source[deref at] == '-'
    if isNegative
    {
        deref at += 1
    }

    let start     = deref at
    let magnitude = readDigits(source, at, text.count, 0)
    let digits    = deref at - start
    if not digits or digits > MaxDigits
    {
        return false
    }

    var maximum = 0_u64
    switch kind
    {
    case .UChar:  maximum = isNegative ? 0 : cast(u64, Swag.U8.Max)
    case .UInt:   maximum = isNegative ? 0 : cast(u64, Swag.U32.Max)
    case .UInt64: maximum = isNegative ? 0 : Swag.U64.Max
    case .Int:    maximum = cast(u64, Swag.S32.Max) + (isNegative ? 1 : 0)
    case .Int64:  maximum = cast(u64, Swag.S64.Max) + (isNegative ? 1 : 0)
    default:      return false
    }

    deref output = cast #wrap(T, isNegative ? 0 - #wrap magnitude : magnitude)
    return magnitude <= maximum
}

// Reads the elements of `run` into `target`, the storage of the whole array. Returns false unless
// the run is nothing but its elements.
#[Swag.Safety(.BoundCheck | .Overflow, false)]
private func readRun!{T}(text: string, run: TextRun, target: [*] T, kind: ComponentKind, layout: ElementText)->bool
{
    let source  = text.buffer
    let rows    = Math.max(layout.rows, 1_u64)
    let columns = layout.columns
    var at      = run.start
    var output  = target + run.first * rows * columns
    for index in run.first until run.first + run.count
    {
        // Skips `byte` and the spaces before it.
        #[Swag.Inline]
        func accept(source: [*] const u8, at: *u64, byte: u8)->bool
        {
            let next = skipSpaces(source, deref at)
            deref at = next + 1
            return source[next] == byte
        }

        if index and not accept(source, ref at, ',')
        {
            return false
        }

        if layout.isMatrix and not accept(source, ref at, '(')
        {
            return false
        }

        for row in rows
        {
            if row and not accept(source, ref at, ',')
            {
                return false
            }

            if layout.rows and not accept(source, ref at, '(')
            {
                return false
            }

            for column in columns
            {
                if column and not accept(source, ref at, ',')
                {
                    return false
                }

                at = skipSpaces(source, at)
                let place = layout.isQuaternion ? (column + 3) & 3 : column
                if at >= run.end or not readNumber(text, ref at, run.end, kind, ref output[place])
                {
                    return false
                }
            }

            if layout.rows and not accept(source, ref at, ')')
            {
                return false
            }

            output += columns
        }

        if layout.isMatrix and not accept(source, ref at, ')')
        {
            return false
        }
    }

    return skipSpaces(source, at) == run.end
}

// Reads the array of numbers of `type` at the current position, a `[`, and returns its packed
// elements. Returns an empty array, without moving, when the general reader has to read it.
func readPlainArray(scanner: *TextScanner, type: ValueType)->Array!{u8} fail
{
    var result: #returntype
    let layout = elementLayout(type)
    let size   = cast(u64, componentSize(layout.kind)) * layout.count
    let text   = scanner.text
    let start  = scanner.offset + 1
    let end    = arrayEnd(text, start)
    if layout.kind == .Bool or end == Swag.U64.Max or skipSpaces(text.buffer, start) == end
    {
        return result
    }

    var element: ElementText
    element.isMatrix     = type == .Matrix2d or type == .Matrix3d or type == .Matrix4d
    element.isQuaternion = type == .Quatd or type == .Quatf or type == .Quath
    element.rows         = element.isMatrix ? (type == .Matrix2d ? 2_u64 : type == .Matrix3d ? 3_u64 : 4_u64) :
                           layout.count > 1 ? 1_u64 : 0_u64
    element.columns = layout.count / Math.max(element.rows, 1_u64)

    // Every run but the first starts at the comma after an element.
    var runs: Array!{TextRun}
    runs.reserve((end - start) / RunBytes + 1)
    var at = start
    while at < end
    {
        let next = end - at > RunBytes ? elementEnd(text.buffer, at + RunBytes, end, element) : end
        runs.add(TextRun{start: at, end: next})
        at = next
    }

    parallel for |ref runs, text, element| index in runs.count
    {
        let run     = ref runs[index]
        let content = text[run.start until run.end]
        if element.rows
        {
            run.count = countByte(content, ')') / (element.isMatrix ? element.rows + 1 : 1)
        }
        else
        {
            run.count = countByte(content, ',') + (index ? 0 : 1)
        }
    }

    var count = 0_u64
    for ref run in runs
    {
        run.first = count
        count     += run.count
    }

    // A number takes two bytes of text at least, so text that is none cannot ask for much memory.
    if count * layout.count > (end - start) / 2 + 1 or count * size > scanner.remainingBytes
    {
        return result
    }

    result.reserve(count * size)
    result.count = count * size
    let target = result.storage()
    parallel for |ref runs, text, element, target, layout| index in runs.count
    {
        if Swag.isCancelled()
        {
            continue
        }

        let run = ref runs[index]
        switch componentSize(layout.kind)
        {
        case 1:  run.isRead = readRun!{u8}(text, deref run, target, layout.kind, element)
        case 2:  run.isRead = readRun!{u16}(text, deref run, cast([*] u16, target), layout.kind, element)
        case 4:  run.isRead = readRun!{u32}(text, deref run, cast([*] u32, target), layout.kind, element)
        default: run.isRead = readRun!{u64}(text, deref run, cast([*] u64, target), layout.kind, element)
        }
    }

    try checkImportCancellation("USD")
    for ref run in runs where not run.isRead
    {
        result.clear()
        return result
    }

    try scanner.charge(result.count)
    scanner.offset = end + 1
    return result
}
