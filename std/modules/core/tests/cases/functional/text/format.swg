#global private

using Swag

#[Swag.EnumFlags]
enum FormatFallbackState
{
    Ready
}

func formatReferencedString(value: String)->String => Format.toString("%", value)

#test
{
    Swag.require(Format.countPercent("") == 0)
    Swag.require(Format.countPercent("%%") == 0)
    Swag.require(Format.countPercent("%/%%/%{X}") == 2)
}

#test
{
    let mixed = Format.toString("%% % %{X} %{D03}", "core", 255, 7)
    Swag.require(isExactString(mixed, "% core FF 007"))

    var replaced: String = "seed"
    Format.replaceString(ref replaced, "%{02}:%{02}", 3, 9)
    Swag.require(isExactString(replaced, "03:09"))
}

#test
{
    let padded = Format.toString("%{04}", 7)
    Swag.require(isExactString(padded, "0007"))

    let forcedPositive = Format.toString("%{+04}", 7)
    Swag.require(isExactString(forcedPositive, "+007"))

    let forcedNegative = Format.toString("%{+04}", -7)
    Swag.require(isExactString(forcedNegative, "-007"))
}

// Decimal integers of every width keep their digits, sign and padding at both ends of the range.
#test
{
    Swag.require(isExactString(Format.toString("%", 0), "0"))
    Swag.require(isExactString(Format.toString("%", Swag.S64.Min), "-9223372036854775808"))
    Swag.require(isExactString(Format.toString("%", Swag.S64.Max), "9223372036854775807"))
    Swag.require(isExactString(Format.toString("%", Swag.U64.Max), "18446744073709551615"))
    Swag.require(isExactString(Format.toString("%", Swag.S8.Min), "-128"))
    Swag.require(isExactString(Format.toString("%", Swag.U8.Max), "255"))
    Swag.require(isExactString(Format.toString("%", Swag.S16.Min), "-32768"))
    Swag.require(isExactString(Format.toString("%", Swag.U32.Max), "4294967295"))
    Swag.require(isExactString(Format.toString("% %", 99, 100), "99 100"))
    Swag.require(isExactString(Format.toString("%{+D022}", Swag.S64.Min), "-009223372036854775808"))
}

struct ShortestFloatCase
{
    value:    f64
    expected: string
}

// Exact integers, signed zero, and near integers keep the shortest form and signs.
#test
{
    let previous = Globalization.currentCulture()
    defer Globalization.setCurrentCulture(deref previous)
    var culture = deref previous
    culture.numberFormat.decimalSeparator = ','
    culture.numberFormat.negativeSign     = '~'
    culture.numberFormat.positiveSign     = '!'
    Globalization.setCurrentCulture(culture)

    let cases = [
        ShortestFloatCase{0.0, "!0"},
        ShortestFloatCase{cast #bit (f64, 0x8000_0000_0000_0000_u64), "~0"},
        ShortestFloatCase{-999999.0, "~999999"},
        ShortestFloatCase{999999.0, "!999999"},
        ShortestFloatCase{1.5, "!1,5"},
        ShortestFloatCase{999999.5, "!999999,5"},
        ShortestFloatCase{1000000.0, "!1E+06"}]
    var buffer: ConcatBuffer
    buffer.setBucketSize(5)
    for sample in cases
    {
        buffer.clear()
        StrConv.Dtoa.append(ref buffer, sample.value, 'G', -1, true)
        Swag.require(buffer.toString() == sample.expected)
    }
}

#test
{
    let minimumBinary = Format.toString("%{B}", Swag.S64.Min)
    Swag.require(minimumBinary.count == 65)
    Swag.require(minimumBinary.storage()[0] == '-')
    Swag.require(minimumBinary.storage()[1] == '1')
    for index in 2 until minimumBinary.count
    {
        Swag.require(minimumBinary.storage()[index] == '0')
    }

    Swag.require(Format.toString("%{X}", Swag.S64.Min) == "-8000000000000000")

    let wide = Format.toString("%{D0255}", 7)
    Swag.require(wide.count == 255)
    Swag.require(wide.storage()[0] == '0' and wide.storage()[254] == '7')

    let wideSigned = Format.toString("%{+D0255}", 7)
    Swag.require(wideSigned.count == 255)
    Swag.require(wideSigned.storage()[0] == '+' and wideSigned.storage()[254] == '7')
}

#test
{
    var dest: String
    Format.replaceString(ref dest, "fresh %", "value")
    Swag.require(isExactString(dest, "fresh value"))
    Swag.require(dest.storage()[dest.count] == 0)
}

#test
{
    var dest: String = "small"
    Format.replaceString(ref dest, "a replacement larger than inline storage: %", 42)
    Swag.require(isExactString(dest, "a replacement larger than inline storage: 42"))
    Swag.require(dest.storage()[dest.count] == 0)
}

#test
{
    var dest: String = "original"
    let borrowed     = dest.toString()
    Format.replaceString(ref dest, "[%] %", borrowed, borrowed)
    Swag.require(isExactString(dest, "[original] original"))
}

#test
{
    var dest: String = "abcdefghijklmnopqrstuvwxyz"
    let storage      = dest.buffer
    Format.replaceString(ref dest, "%", "short")
    Swag.require(isExactString(dest, "short"))
    Swag.require(dest.buffer == storage)
    Swag.require(dest.storage()[dest.count] == 0)
    Format.replaceString(ref dest, "")
    Swag.require(dest.isEmpty())
    Swag.require(dest.buffer == storage)
    Swag.require(dest.storage()[0] == 0)
}

#test
{
    var direct: ConcatBuffer
    let fmt:    StrConv.ConvertFormat
    let text = "variable"

    StrConv.convertAny(ref direct, "literal", fmt, null)
    StrConv.convertAny(ref direct, " ", fmt, null)
    StrConv.convertAny(ref direct, text, fmt, null)
    StrConv.convertAny(ref direct, " ", fmt, null)
    StrConv.convertAny(ref direct, true, fmt, null)
    StrConv.convertAny(ref direct, " ", fmt, null)
    StrConv.convertAny(ref direct, cast(rune, 'A'), fmt, null)

    Swag.require(isExactString(direct.toString(), "literal variable true A"))
}

#test
{
    let value = String.from("referenced")
    Swag.require(isExactString(formatReferencedString(value), "referenced"))
}

// An enum value without a declared name uses the documented conversion fallback.
#test
{
    let unknown: FormatFallbackState = cast(FormatFallbackState, 2)
    Swag.require(Format.toString("%", unknown) == "?")
}

// '%{#n}' targets an explicit 0-based argument, so translations can reorder arguments.
#test
{
    let swapped = Format.toString("%{#1} then %{#0}", "first", "second")
    Swag.require(isExactString(swapped, "second then first"))

    let repeated = Format.toString("%{#0} and %{#0} again", "twice")
    Swag.require(isExactString(repeated, "twice and twice again"))

    // An indexed placeholder carries a conversion format after ':' and leaves the
    // running position of plain '%' placeholders untouched.
    let mixed = Format.toString("% %{#2:X} %", "a", "b", 255)
    Swag.require(isExactString(mixed, "a FF b"))
}

// Indexed placeholders can refer to an argument beyond the first machine word.
#test
{
    var fmt: String
    for _ in 64
    {
        fmt.append("% ")
    }

    fmt.append("%{#64} %{#64}")
    Swag.require(Format.checkArguments(fmt.toString(), 65).kind == .Valid)

    let unused = Format.checkArguments(fmt.toString(), 66)
    Swag.require(unused.kind == .UnusedArgument and unused.index == 65)

    let missing = Format.checkArguments(fmt.toString(), 64)
    Swag.require(missing.kind == .MissingArgument and missing.index == 64)
}

// 'byteSize' scales through the 1024-based units and keeps three significant digits.
#test
{
    Swag.require(Format.byteSize(0) == "0 B")
    Swag.require(Format.byteSize(312) == "312 B")
    Swag.require(Format.byteSize(1023) == "1023 B")
    Swag.require(Format.byteSize(1024) == "1.00 KB")
    Swag.require(Format.byteSize(4200) == "4.10 KB")
    Swag.require(Format.byteSize(1024 * 1024) == "1.00 MB")
    Swag.require(Format.byteSize(14_050_000) == "13.4 MB")
    Swag.require(Format.byteSize(650 * 1024 * 1024) == "650 MB")
    Swag.require(Format.byteSize(1024_u64 * 1024 * 1024 * 1024) == "1.00 TB")
}

#test
{
    Swag.require(StrConv.toDisplaySize(0) == "0 bytes")
    Swag.require(StrConv.toDisplaySize(1) == "1 byte")
    Swag.require(StrConv.toDisplaySize(1023) == "1023 bytes")
    Swag.require(StrConv.toDisplaySize(1536) == "1 KB")
    Swag.require(StrConv.toDisplaySize(1024_u64 * 1024) == "1 MB")
    Swag.require(StrConv.toDisplaySize(1024_u64 * 1024 * 1024) == "1 GB")
    Swag.require(StrConv.toDisplaySize(1024_u64 * 1024 * 1024 * 1024) == "1 TB")
    Swag.require(StrConv.toDisplaySize(Swag.U64.Max) == "16777215 TB")
}

// A size speaks the language of the interface that shows it.
#test
{
    let french = StrConv.DisplaySizeUnits{byte: "octet", bytes: "octets", kilo: "Ko", mega: "Mo", giga: "Go", tera: "To"}
    Swag.require(StrConv.toDisplaySize(1, french) == "1 octet")
    Swag.require(StrConv.toDisplaySize(512, french) == "512 octets")
    Swag.require(StrConv.toDisplaySize(2048, french) == "2 Ko")
    Swag.require(StrConv.toDisplaySize(6 * 1024_u64 * 1024, french) == "6 Mo")
    Swag.require(StrConv.toDisplaySize(1024_u64 * 1024 * 1024 * 1024, french) == "1 To")
}

#test
{
    Swag.require(StrConv.toDisplayBitrate(0) == "0 bps")
    Swag.require(StrConv.toDisplayBitrate(999) == "999 bps")
    Swag.require(StrConv.toDisplayBitrate(1000) == "1 Kbps")
    Swag.require(StrConv.toDisplayBitrate(999_999) == "999 Kbps")
    Swag.require(StrConv.toDisplayBitrate(1_234_567) == "1 Mbps")
    Swag.require(StrConv.toDisplayBitrate(1_000_000_000) == "1 Gbps")
    Swag.require(StrConv.toDisplayBitrate(Swag.U64.Max) == "18446744073 Gbps")
}

#test
{
    Swag.require(StrConv.toDisplayDuration(0) == "0s")
    Swag.require(StrConv.toDisplayDuration(59_999) == "59s")
    Swag.require(StrConv.toDisplayDuration(60_000) == "1m 0s")
    Swag.require(StrConv.toDisplayDuration(3_599_000) == "59m 59s")
    Swag.require(StrConv.toDisplayDuration(3_600_000) == "1h 0m 0s")
    Swag.require(StrConv.toDisplayDuration(86_399_000) == "23h 59m 59s")
    Swag.require(StrConv.toDisplayDuration(86_400_000) == "1d 0h 0m 0s")
}

// A character literal formats as the character, and a decimal literal as the double nearest to it.
#test
{
    Swag.require(Format.toString("%", 'A') == "A")
    Swag.require(Format.toString("% %", 'é', '😀') == "é 😀")
    Swag.require(Format.toString("%{f2}", 1.005) == "1.00")
    Swag.require(Format.toString("%", 0.00012) == "0.00012")
}

// Format views need no terminator, including at a final placeholder or escaped percent.
#test
{
    let storage = "text %% % trailing"
    let view    = storage[until 9]
    Swag.require(Format.toString(view, 42) == "text % 42")
    Swag.require(Format.toString("plain text") == "plain text")
    Swag.require(Format.toString("%%") == "%")
    Swag.require(Format.toString("%% tail") == "% tail")
    Swag.require(Format.toString("%", 42) == "42")
    Swag.require(Format.toString("%{#1} % tail", "first", "second") == "second first tail")
}

// A list converts its elements by their own type, with the same text as a value alone.
#test
{
    func isSameInList!{T}(value: T)->bool
    {
        var values: Array!{T}
        values.add(value)
        return Format.toString("%", values).toString() == Format.toString("[%]", value).toString()
    }

    Swag.require(isSameInList(Swag.S8.Min))
    Swag.require(isSameInList(Swag.S16.Min))
    Swag.require(isSameInList(Swag.S32.Min))
    Swag.require(isSameInList(Swag.S64.Min))
    Swag.require(isSameInList(Swag.S64.Max))
    Swag.require(isSameInList(Swag.U8.Max))
    Swag.require(isSameInList(Swag.U64.Max))
    Swag.require(isSameInList(-1.5_f32))
    Swag.require(isSameInList(0.1))

    // A function has no text.
    let half:      func||(u32)->u32 = func(value: u32)->u32 => value / 2
    var functions: Array!{func||(u32)->u32}
    functions.add(half)
    Swag.require(isExactString(Format.toString("%", functions), "[?]"))
}

// An empty text is terminated, in the storage that the string has and in a new one.
#test
{
    var text: String
    Format.replaceString(ref text, "")
    Swag.require(text.toString() == "" and text.storage()[0] == 0)

    text = "some text that needs a block of its own, longer than what is inline"
    Format.replaceString(ref text, "")
    Swag.require(text.toString() == "" and text.storage()[0] == 0)

    Format.replaceString(ref text, "-%", 12)
    Swag.require(text.toString() == "-12" and text.storage()[3] == 0)
}

// Rounding neither adds a digit nor writes 1024 of a unit.
#test
{
    Swag.require(Format.byteSize(10_235) == "10.0 KB")
    Swag.require(Format.byteSize(102_399) == "100 KB")
    Swag.require(Format.byteSize(1023 * 1024) == "1023 KB")
    Swag.require(Format.byteSize(1024 * 1024 - 1) == "1.00 MB")
}

// A base must have two digits at least, and no more than the sixteen that have a character.
#test
{
    for base in [0_u32, 1, 17]
    {
        let failure = Swag.catchPanic(func|base|()
        {
            var buffer: ConcatBuffer
            StrConv.convertInt(ref buffer, 5, {base: base})
        })
        Swag.require(failure.raised and failure.message() == "invalid convert base")
    }
}
