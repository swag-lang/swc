#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Format

using Swag

// Checks this formatter's argument use when its format and argument count are known.
//
// Apply to a function whose last two parameters are a string and an untyped variadic pack.
// The format follows the placeholder rules of [[Core.Format.toString]].
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr CheckedArguments()

// Describes the first problem with the arguments of a format string.
enum ArgumentUseKind: u8
{
    Valid
    MalformedIndex
    MissingArgument
    UnusedArgument
}

// An argument check and the zero-based index of a missing or unused argument.
struct ArgumentUse
{
    public
    {
        kind:  ArgumentUseKind
        index: u64
    }
}

// Checks that every placeholder selects a supplied argument and every supplied argument is used.
//
// Escaped percents consume no argument. Indexed placeholders may reorder or reuse arguments
// without advancing the sequential position.
func checkArguments(fmt: string, count: u64)->ArgumentUse
{
    var used:  u64
    var extra: HashSet!{u64}
    var next:  u64
    var at     = 0_u64
    var amount = 0_u64
    while at < fmt.count
    {
        if fmt[at] != '%'_u8
        {
            at += 1
            continue
        }

        let part = readPlaceholder(fmt, at, ref next)
        at       = part.end
        if part.isEscaped
        {
            continue
        }

        if part.hasBadIndex
        {
            return {.MalformedIndex, 0}
        }

        let index = part.index
        if index >= count
        {
            return {.MissingArgument, index}
        }

        if index < 64
        {
            let bit = 1_u64 << index
            amount += (used & bit) == 0 ? 1 : 0
            used   |= bit
        }
        else if not extra.contains(index)
        {
            extra.add(index)
            amount += 1
        }
    }

    if amount == count
    {
        return {}
    }

    for index in count
    {
        if index < 64 ? (used & (1_u64 << index)) == 0 : not extra.contains(index)
        {
            return {.UnusedArgument, index}
        }
    }

    return {}
}

// Raises a compiler error when a format selects a missing argument or leaves an argument unused.
//
// `fct` names the formatting function in the message, which points at `values`.
func checkFormat(fct: string, fmt: string, values: ...)
{
    let use = checkArguments(fmt, cast(u64, values.count))
    switch use.kind
    {
    case .MalformedIndex:
        Swag.compilerError(toString("format for '%' needs a valid index after '#'", fct), #location(values))
    case .MissingArgument:
        Swag.compilerError(toString("format for '%' needs argument at index %", fct, use.index), #location(values))
    case .UnusedArgument:
        Swag.compilerError(toString("format for '%' leaves argument at index % unused", fct, use.index), #location(values))
    case .Valid:
        break
    }
}

// Returns the number of '%' placeholders in `fmt`.
//
// '%%' is an escaped '%' and does not count.
#[ConstExpr]
func countPercent(fmt: string)->u32
{
    var placeholderCount = 0_u32
    for var byteIndex = 0_u64; byteIndex < fmt.count; byteIndex += 1_u64
    {
        if fmt[byteIndex] != '%'_u8
        {
            continue
        }

        if byteIndex == fmt.count - 1 or fmt[byteIndex + 1] != '%'_u8
        {
            placeholderCount += 1
        }
        else
        {
            byteIndex += 1
        }
    }

    return placeholderCount
}

// Replaces `dest` with `fmt` formatted with `values`, reusing its capacity when sufficient.
//
// Formatting completes before the destination changes, so `fmt` and `values` may borrow it.
// The destination keeps its allocator and contains a null-terminated string, including when empty.
#[CheckedArguments]
func replaceString(dest: *String, fmt: string, values: ...)
    where ends dest
{
    var buf: ConcatBuffer
    buf.allocator = dest.allocator
    append(ref buf, fmt, values)

    // Nothing to keep when the storage grows, and a text that stays empty is terminated in the storage that it has at the end.
    dest.clear()
    dest.grow(buf.count() + 1)
    dest.clear()
    for bucket in buf
    {
        dest.append(cast(string, bucket.bytes()))
    }
}

// Returns a new [[Core.String]] holding `fmt` with each '%' placeholder replaced by the next value.
//
// Direct calls with a compile-time format and a known argument count check that every
// supplied argument is used and every selected index has a value.
//
// Each '%' stands for the next value of `values`, and '%%' writes a single '%'.
// ```swag
// let x = Format.toString("my life is %", myLife)
// ```
// '%' can be followed by a format option between '{}'.
// ```swag
// let x = Format.toString("my life in hexadecimal is %{X}", myLife)
// ```
// '%{#n}' targets the 0-based argument 'n' instead of the next one, so a translated
// format string can reorder its arguments. An indexed placeholder does not advance the
// running argument position, and it can carry a format option after ':'.
// ```swag
// let x = Format.toString("%{#1} before %{#0:X}", 255, "written")
// ```
// - See [[Core.StrConv.ConvertFormatInt.setFormat]] for the integer format options.
// - See [[Core.StrConv.ConvertFormatFloat.setFormat]] for the floating-point format options.
#[CheckedArguments, Swag.NoInline]
func toString(fmt: string, values: ...)->String
{
    var buf: ConcatBuffer
    append(ref buf, fmt, values)
    return buf.toString()
}

private struct Placeholder
{
    end:         u64
    index:       u64
    options:     maybe string
    isEscaped:   bool
    hasBadIndex: bool
}

// Reads one percent and its optional conversion specifier.
private func readPlaceholder(fmt: string, mark: u64, next: *u64)->Placeholder
    where result from fmt
{
    var part = Placeholder{end: mark + 1}
    if part.end < fmt.count and fmt[part.end] == '%'_u8
    {
        part.isEscaped = true
        part.end      += 1
        return part
    }

    if part.end < fmt.count and fmt[part.end] == '{'_u8
    {
        part.end += 1
        let first = part.end
        while part.end < fmt.count and fmt[part.end] != '}'_u8
        {
            part.end += 1
        }

        part.options = fmt[first until part.end]
        if part.end == fmt.count and first < part.end and fmt[first] == '#'_u8
        {
            part.hasBadIndex = true
            return part
        }

        if part.end < fmt.count
        {
            part.end += 1
        }
    }

    let options = part.options
    if options == null or options.count == 0 or options[0] != '#'_u8
    {
        part.index = deref next
        deref next += 1
        return part
    }

    let index = options[1 to]
    let parsed = catch StrConv.parseU64(index)
    {
        part.hasBadIndex = true
        return part
    }

    if parsed.ovf or parsed.value > Swag.U32.Max
    {
        part.hasBadIndex = true
        return part
    }

    part.index   = parsed.value
    part.options = null
    if parsed.eat < index.count
    {
        if index[parsed.eat] != ':'_u8
        {
            part.hasBadIndex = true
            return part
        }

        part.options = index[parsed.eat + 1 to]
    }

    return part
}

// Appends `fmt` formatted with `values` to `buf`, following the rules of [[Core.Format.toString]].
#[CheckedArguments, Swag.NoInline]
func append(buf: *ConcatBuffer, fmt: string, values: ...)
    where ends buf.firstBucket
    where buf.firstBucket apart from fmt, values
{
    let byteCount = fmt.count

    var literalStart  = 0_u64
    var cursor        = 0_u64
    var nextArgument  = 0_u64
    let argumentCount = cast(u64, values.count)

    let defaultFormat: StrConv.ConvertFormat

    while cursor < byteCount
    {
        if fmt[cursor] != '%'_u8
        {
            cursor += 1
            continue
        }

        if literalStart < cursor
        {
            buf.addBytes(fmt[literalStart until cursor])
        }

        let part = readPlaceholder(fmt, cursor, ref nextArgument)
        cursor       = part.end
        literalStart = cursor
        if part.isEscaped
        {
            buf.addNative('%'_u8)
            continue
        }

        Swag.require(not part.hasBadIndex, "format needs a valid index after '#'")
        Swag.require(part.index < argumentCount, "format selects a missing argument")
        StrConv.convertAny(buf, values[part.index], defaultFormat, part.options)
    }

    // Add the remaining text.
    if literalStart < cursor
    {
        buf.addBytes(fmt[literalStart until cursor])
    }
}

// Formats a byte count as a compact human-readable size, such as `"312 B"`, `"4.10 KB"` or `"13.4 MB"`.
//
// Units are 1024-based with the conventional `KB`/`MB`/`GB`/`TB` labels. Scaled values keep
// three significant digits; exact byte counts below 1 KB are printed unscaled.
func byteSize(bytes: u64)->String
{
    if bytes < 1024
    {
        return toString("% B", bytes)
    }

    var value = cast(f64, bytes)
    var unit  = ""
    for name in ["KB", "MB", "GB", "TB"]
    {
        value /= 1024.0
        unit  = name
        if value < 1023.5
        {
            break
        }
    }

    // Each limit is where rounding to the precision below it would write one more digit.
    if value >= 99.95
    {
        return toString("%{f0} %", value, unit)
    }

    if value >= 9.995
    {
        return toString("%{f1} %", value, unit)
    }

    return toString("%{f2} %", value, unit)
}
