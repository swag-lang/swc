#global private

using Swag

// A lone sign is incomplete, even when the view it comes from continues with a digit.
#test
{
    let text = "-5"
    var signOnlyOutcome: Swag.Error
    discard catch StrConv.parseS64(text[until 1]) into signOnlyOutcome
    let signOnly = signOnlyOutcome.value()
    Swag.require(signOnly != null)

    let {value, eat, ovf: _} = expect StrConv.parseS64(text)
    Swag.require(value == -5 and eat == 2)

    var floatSignOnlyOutcome: Swag.Error
    discard catch StrConv.parseF64(text[until 1]) into floatSignOnlyOutcome
    let floatSignOnly = floatSignOnlyOutcome.value()
    Swag.require(floatSignOnly != null)
}

// An exponent sign at the end of a bounded view is incomplete even when its backing storage
// continues with a digit that the parser must not read.
#test
{
    let negativeBacking = "1e-7"
    var negativeOutcome: Swag.Error
    discard catch StrConv.parseF64(negativeBacking[until 3]) into negativeOutcome
    let negative = negativeOutcome.value()
    Swag.require(negative is Errors.ParseIncompleteError)

    let positiveBacking = "1e+8"
    var positiveOutcome: Swag.Error
    discard catch StrConv.parseF64(positiveBacking[until 3]) into positiveOutcome
    let positive = positiveOutcome.value()
    Swag.require(positive is Errors.ParseIncompleteError)
}

// A number ending exactly at the slice boundary needs no trailing byte or sentinel.
#test
{
    const Digits: [1] u8 = ['1']
    let text = Swag.makeString(ref Digits[0], Digits.count)
    let {value, eat, ovf: _} = expect StrConv.parseF64(text)
    Swag.require(value == 1 and eat == 1)
}

// Short decimals and exponent-form decimals must round to the same bit pattern.
#test
{
    for text in ["0", "-0", "-.0", ".03125", "+0001.27", "25.", "123456.78901234", "999999999999999"]
    {
        let short       = expect StrConv.parseF64(text)
        let exponential = Format.toString("%e0", text)
        let full        = expect StrConv.toF64(exponential.toString())
        Swag.require(cast #bit (u64, short.value) == cast #bit (u64, full))
        Swag.require(short.eat == text.count and not short.ovf)
    }

    let numberFormat = Globalization.NumberFormatInfo{negativeSign: '~'_u8, positiveSign: '^'_u8, decimalSeparator: ','_u8}
    let negative     = expect StrConv.Atod.parse("~000,125", numberFormat)
    let positive     = expect StrConv.Atod.parse("^1,25", numberFormat)
    let prefix       = expect StrConv.Atod.parse("^1,25tail", numberFormat)
    Swag.require(negative.value == -0.125 and negative.eat == 8)
    Swag.require(positive.value == 1.25 and positive.eat == 5)
    Swag.require(prefix.value == positive.value and prefix.eat == positive.eat)
}

// Bounded and delimited decimal tokens keep identical rounding and consumed byte counts.
#test
{
    struct Sample
    {
        text: string
        bits: u64
    }

    const Samples: [?] Sample = [
        Sample{"1.2345678901234567e+12", 0x4271_F71F_B04C_B74F},
        Sample{"-123456789012345678E-17", 0xBFF3_C0CA_428C_59FB},
        Sample{"+9999999999999999999e-18", 0x4024_0000_0000_0000},
        Sample{"12345678901234567", 0x4345_EE2A_2EB5_A5C4},
        Sample{"-0.00e+07", 0x8000_0000_0000_0000},
        // The extra twentieth digit crosses the rounding midpoint above 1.
        Sample{"1000000000000000111e-18", 0x3FF0_0000_0000_0000},
        Sample{"10000000000000001111e-19", 0x3FF0_0000_0000_0001}]

    for sample in Samples
    {
        let complete  = expect StrConv.parseF64Invariant(sample.text)
        let delimited = String.join(sample.text, ",7")
        let prefix    = expect StrConv.parseF64Invariant(delimited)
        let bits      = cast #bit (u64, complete.value)
        Swag.require(bits == sample.bits and cast #bit (u64, prefix.value) == bits)
        Swag.require(complete.eat == sample.text.count and prefix.eat == complete.eat)
        Swag.require(not complete.ovf and not prefix.ovf)
    }
}

// Digits read eight at a time round and stop like the general decimal reader, wherever the
// point, an exponent or a stray byte falls against the eight-byte boundary.
#test
{
    const Digits = "98765432109876543210"
    let comma = Globalization.NumberFormatInfo{negativeSign: '-'_u8, positiveSign: '+'_u8, decimalSeparator: ','_u8}
    for length in 1_u64 to 20
    {
        for point in 0_u64 to length
        {
            for suffix in ["", "e-3", "x7"]
            {
                let dotted   = String.join(Digits[until point], ".", Digits[point until length], suffix)
                let general  = String.join(Digits[until point], ",", Digits[point until length], suffix)
                let fast     = expect StrConv.parseF64Invariant(dotted.toString())
                let expected = expect StrConv.Atod.parse(general.toString(), comma)
                Swag.require(cast #bit (u64, fast.value) == cast #bit (u64, expected.value))
                Swag.require(fast.eat == expected.eat and fast.ovf == expected.ovf)
            }

            let plain    = String.join(Digits[until length], "x7")
            let fast     = expect StrConv.parseF64Invariant(plain.toString())
            let expected = expect StrConv.Atod.parse(plain.toString(), comma)
            Swag.require(cast #bit (u64, fast.value) == cast #bit (u64, expected.value) and fast.eat == length)
            Swag.require(expected.eat == length)
        }
    }
}

// Integer zeros beyond the decimal digit buffer still contribute to the exponent scale.
#test
{
    var integerZeros: ConcatBuffer
    integerZeros.addBytes("1")
    for 800
    {
        integerZeros.addNative('0'_u8)
    }

    integerZeros.addBytes("e-800")
    let integerBytes = unwrap integerZeros.toSlice()
    let integerText  = Swag.makeString(integerBytes.buffer, integerBytes.count)
    Swag.require(expect StrConv.toF64(integerText) == 1)

    var decimalZeros: ConcatBuffer
    decimalZeros.addBytes("1")
    for 800
    {
        decimalZeros.addNative('0'_u8)
    }

    decimalZeros.addBytes(".000e-800")
    let decimalBytes = unwrap decimalZeros.toSlice()
    let decimalText  = Swag.makeString(decimalBytes.buffer, decimalBytes.count)
    Swag.require(expect StrConv.toF64(decimalText) == 1)
}

// An empty text is not a number, whatever its type.
#test
{
    var emptyIntOutcome: Swag.Error
    discard catch StrConv.toS32("") into emptyIntOutcome
    let emptyInt = emptyIntOutcome.value()
    var emptyFloatOutcome: Swag.Error
    discard catch StrConv.toF64("") into emptyFloatOutcome
    let emptyFloat = emptyFloatOutcome.value()
    Swag.require(emptyInt != null)
    Swag.require(emptyFloat != null)
    Swag.require(expect StrConv.toF64("2.5") == 2.5)
}

// A backslash escapes the next character, inside or outside quotes.
#test
{
    let {value, eat} = expect StrConv.parseString("\"a\\tb\\\"c\" tail")
    Swag.require(value == "a\tb\"c")
    Swag.require(eat == 9)

    let plain = expect StrConv.parseString("x\"y")
    Swag.require(plain.value == "x\"y")
}

// A trailing escape byte has no character to quote and is a syntax error.
#test
{
    var text = String.from("unfinished escape")
    text.append('\\'_u8)

    var outcome: Swag.Error
    discard catch StrConv.parseString(text.toString()) into outcome
    Swag.require(outcome.value() is Errors.SyntaxError)
}

// Superscripts and fractions are Latin-1 numbers but not decimal digits.
#test
{
    Swag.require(Latin1.isDigit('7'))
    Swag.require(not Latin1.isDigit(0xB2))
    Swag.require(Latin1.isNumber(0xB2))
    Swag.require(not Unicode.isDigit('²'))
    Swag.require(Unicode.isNumber('¾'))
}

// Overflow keeps the sign of the decimal magnitude and the exact token length.
#test
{
    const Positive = "1.7976931348623159e308"
    const Negative = "-1.7976931348623159e308"
    let positive = expect StrConv.parseF64Invariant(Positive)
    let negative = expect StrConv.parseF64Invariant(Negative)
    Swag.require(positive.eat == Positive.count and positive.ovf)
    Swag.require(negative.eat == Negative.count and negative.ovf)
    Swag.require(cast #bit(u64, positive.value) == 0x7FF0000000000000_u64)
    Swag.require(cast #bit(u64, negative.value) == 0xFFF0000000000000_u64)

    let wide = expect StrConv.parseF64Invariant("+1e400,")
    Swag.require(wide.eat == 6 and wide.ovf)
    Swag.require(cast #bit(u64, wide.value) == 0x7FF0000000000000_u64)

    let narrowed = expect StrConv.parseF32Invariant("1e400")
    Swag.require(narrowed.value == Swag.F32.Max and narrowed.ovf)
}

// An f32 below the smallest normal value is a subnormal, not an overflow: it reads back exactly.
#test
{
    let subnormal = expect StrConv.parseF32("9.999999350456404e-39")
    Swag.require(cast #bit (u32, subnormal.value) == 0x6CE3EE and not subnormal.ovf)
    let smallest = expect StrConv.parseF32("1.401298464324817e-45")
    Swag.require(cast #bit (u32, smallest.value) == 1 and not smallest.ovf)
    let negative = expect StrConv.parseF32("-1e-40")
    Swag.require(negative.value < 0 and negative.value > -Swag.F32.MinNormal)
    let zero = expect StrConv.parseF32("1e-50")
    Swag.require(zero.value == 0)
    let huge = expect StrConv.parseF32("1e39")
    Swag.require(huge.value == Swag.F32.Max and huge.ovf)
}

// Decimal inputs at or near binary32 midpoints round directly to f32.
#test
{
    struct Sample
    {
        text: string
        bits: u32
    }

    const Samples: [?] Sample = [
        Sample{"1.000000059604644775390626", 0x3F80_0001},
        Sample{"1.000000059604644775390625", 0x3F80_0000},
        Sample{"1.000000178813934326171874", 0x3F80_0001},
        // Decimal magnitudes just above and below the zero-to-subnormal midpoint, 2^-150.
        Sample{"7.00649232162408536e-46", 0x0000_0001},
        Sample{"-7.00649232162408535e-46", 0x8000_0000}]

    let culture  = Globalization.currentCulture()
    let previous = culture.numberFormat
    defer culture.numberFormat = previous
    culture.numberFormat = Globalization.NumberFormatInfo{decimalSeparator: ','_u8}

    for sample in Samples
    {
        let invariant = expect StrConv.parseF32Invariant(sample.text)
        Swag.require(cast #bit (u32, invariant.value) == sample.bits, sample.text)
        Swag.require(invariant.eat == sample.text.count and not invariant.ovf, sample.text)

        var localized = String.from(sample.text)
        localized.replace('.', ",")
        localized.append(";next")
        let prefix = expect StrConv.parseF32(localized)
        Swag.require(cast #bit (u32, prefix.value) == sample.bits, localized)
        Swag.require(prefix.eat == sample.text.count and not prefix.ovf, localized)
    }
}

// The invariant float parsers keep the dot decimal separator under a comma culture.
#test
{
    let culture = Globalization.currentCulture()
    let previousNumberFmt = culture.numberFormat
    defer culture.numberFormat = previousNumberFmt
    culture.numberFormat = Globalization.CultureInfo.fromName("fr-FR").numberFormat

    let single = expect StrConv.parseF32Invariant("1.5tail")
    Swag.require(single.value == 1.5 and single.eat == 3 and not single.ovf)

    let double = expect StrConv.parseF64Invariant("-2.25tail")
    Swag.require(double.value == -2.25 and double.eat == 5 and not double.ovf)
}

func checkCompleteNumberConversion!{T}(overflowText: string)
{
    let value = expect StrConv.toNum!{T}("12")
    Swag.require(value == cast(T, 12))

    var trailingOutcome: Swag.Error
    discard catch StrConv.toNum!{T}("12x") into trailingOutcome
    let trailing = trailingOutcome.value()
    Swag.require(trailing is Errors.SyntaxError)

    var overflowOutcome: Swag.Error
    discard catch StrConv.toNum!{T}(overflowText) into overflowOutcome
    let overflow = overflowOutcome.value()
    Swag.require(overflow is Errors.OverflowError)

    // Overflow keeps priority when unconsumed text follows the number too.
    var overflowWithSuffix = String.from(overflowText)
    overflowWithSuffix.append("x")
    var bothOutcome: Swag.Error
    discard catch StrConv.toNum!{T}(overflowWithSuffix.toString()) into bothOutcome
    let both = bothOutcome.value()
    Swag.require(both is Errors.OverflowError)
}

#test
{
    checkCompleteNumberConversion!{s8}("128")
    checkCompleteNumberConversion!{s16}("32768")
    checkCompleteNumberConversion!{s32}("2147483648")
    checkCompleteNumberConversion!{s64}("9223372036854775808")
    checkCompleteNumberConversion!{u8}("256")
    checkCompleteNumberConversion!{u16}("65536")
    checkCompleteNumberConversion!{u32}("4294967296")
    checkCompleteNumberConversion!{u64}("18446744073709551616")
    checkCompleteNumberConversion!{f32}("1e39")
    checkCompleteNumberConversion!{f64}("1e400")
}

// Decimal accumulation detects overflow before multiplication, even when wrapping would increase
// the intermediate value and leave an apparently representable result.
#test
{
    let unsigned = expect StrConv.parseU64("30000000000000000000")
    Swag.require(unsigned.ovf and unsigned.eat == 20)

    // Nineteen digits always fit; the twentieth is the first that can overflow.
    let nineteen = expect StrConv.parseU64("9999999999999999999x")
    Swag.require(nineteen.value == 9999999999999999999 and not nineteen.ovf and nineteen.eat == 19)
    let largest = expect StrConv.parseU64("18446744073709551615")
    Swag.require(largest.value == Swag.U64.Max and not largest.ovf and largest.eat == 20)
    let beyond = expect StrConv.parseU64("18446744073709551616")
    Swag.require(beyond.value == Swag.U64.Max and beyond.ovf and beyond.eat == 20)
    let short = expect StrConv.parseU64("0042,")
    Swag.require(short.value == 42 and not short.ovf and short.eat == 4)
    let padded = expect StrConv.parseU64("00000000000000000000123")
    Swag.require(padded.value == 123 and not padded.ovf and padded.eat == 23)

    let positive = expect StrConv.parseS64("25000000000000000000")
    Swag.require(positive.ovf and positive.eat == 20)

    let negative = expect StrConv.parseS64("-25000000000000000000")
    Swag.require(negative.ovf and negative.eat == 21)

    // Eighteen digits always fit; the nineteenth is the first that can overflow either bound.
    let eighteen = expect StrConv.parseS64("-999999999999999999,")
    Swag.require(eighteen.value == -999999999999999999 and not eighteen.ovf and eighteen.eat == 19)
    let signedLargest = expect StrConv.parseS64("9223372036854775807")
    Swag.require(signedLargest.value == Swag.S64.Max and not signedLargest.ovf and signedLargest.eat == 19)
    let smallest = expect StrConv.parseS64("-9223372036854775808")
    Swag.require(smallest.value == Swag.S64.Min and not smallest.ovf and smallest.eat == 20)
    let above = expect StrConv.parseS64("+9223372036854775808")
    Swag.require(above.value == Swag.S64.Max and above.ovf and above.eat == 20)
    let below = expect StrConv.parseS64("-9223372036854775809")
    Swag.require(below.value == Swag.S64.Min and below.ovf and below.eat == 20)
    let zeros = expect StrConv.parseS64("-0000000000000000000000042")
    Swag.require(zeros.value == -42 and not zeros.ovf and zeros.eat == 26)

    let narrowPositive = expect StrConv.parseS8("999999999999999999999999")
    Swag.require(narrowPositive.value == Swag.S8.Max and narrowPositive.ovf)
    let narrowNegative = expect StrConv.parseS8("-999999999999999999999999")
    Swag.require(narrowNegative.value == Swag.S8.Min and narrowNegative.ovf)

    let signed16 = expect StrConv.parseS16("-32769tail")
    Swag.require(signed16.value == Swag.S16.Min and signed16.ovf and signed16.eat == 6)

    let signed32 = expect StrConv.parseS32("2147483648tail")
    Swag.require(signed32.value == Swag.S32.Max and signed32.ovf and signed32.eat == 10)
}

// Unsigned parsing recognizes both prefixed bases, consumes only the digits, and saturates on overflow.
#test
{
    let hexadecimal = expect StrConv.parseU64("0XfFtail")
    Swag.require(hexadecimal.value == 255 and hexadecimal.eat == 4 and not hexadecimal.ovf)

    let unsigned8 = expect StrConv.parseU8("0x100tail")
    Swag.require(unsigned8.value == Swag.U8.Max and unsigned8.ovf and unsigned8.eat == 5)

    let unsigned16 = expect StrConv.parseU16("65535x")
    Swag.require(unsigned16.value == Swag.U16.Max and not unsigned16.ovf and unsigned16.eat == 5)

    let unsigned32 = expect StrConv.parseU32("4294967296tail")
    Swag.require(unsigned32.value == Swag.U32.Max and unsigned32.ovf and unsigned32.eat == 10)

    let binary = expect StrConv.parseU64("0b10101!")
    Swag.require(binary.value == 21 and binary.eat == 7 and not binary.ovf)

    let overflow = expect StrConv.parseU64("0xFFFFFFFFFFFFFFFFF")
    Swag.require(overflow.value == Swag.U64.Max and overflow.ovf and overflow.eat == 19)

    var missingDigitsOutcome: Swag.Error
    discard catch StrConv.parseU64("0x") into missingDigitsOutcome
    Swag.require(missingDigitsOutcome.value() is Errors.SyntaxError)
}

// Boolean words are case-sensitive to three supported spellings, and parsing leaves suffixes alone.
#test
{
    const TrueWords = ["1", "true", "TRUE", "True"]
    for word in TrueWords
    {
        let parsed = expect StrConv.parseBool(word)
        Swag.require(parsed.value and parsed.eat == word.count)
    }

    const FalseWords = ["0", "false", "FALSE", "False"]
    for word in FalseWords
    {
        let parsed = expect StrConv.parseBool(word)
        Swag.require(not parsed.value and parsed.eat == word.count)
    }

    let prefixed = expect StrConv.parseBool("true,rest")
    Swag.require(prefixed.value and prefixed.eat == 4)

    let punctuation    = expect StrConv.parseBool("True_tail")
    let nonLatin       = expect StrConv.parseBool("1\u0100")
    let zeroTerminated = expect StrConv.parseBool("FALSE\0tail")
    Swag.require(punctuation.value and punctuation.eat == 4)
    Swag.require(nonLatin.value and nonLatin.eat == 1)
    Swag.require(not zeroTerminated.value and zeroTerminated.eat == 5)

    for word in ["yes", "true\u00E9", "true\u00B2", "truE", "FALSE0"]
    {
        var outcome: Swag.Error
        discard catch StrConv.parseBool(word) into outcome
        Swag.require(outcome.value() is Errors.SyntaxError)
    }
}

#test
{
    let identifier = expect StrConv.parseIdentifier("_name9-rest")
    Swag.require(identifier == "_name9")

    let latin1Identifier = expect StrConv.parseIdentifier("caf\u00E99-tail")
    Swag.require(latin1Identifier == "caf\u00E99")

    var invalidOutcome: Swag.Error
    discard catch StrConv.parseIdentifier("9name") into invalidOutcome
    Swag.require(invalidOutcome.value() is Errors.SyntaxError)

    const InvalidRune: [1] u8 = [0xFF]
    let invalidText = Swag.makeString(ref InvalidRune[0], InvalidRune.count)
    let invalidRune = expect StrConv.parseRune(invalidText)
    Swag.require(invalidRune.value == Utf8.RuneError and invalidRune.eat == 1)

    var incompleteStringOutcome: Swag.Error
    discard catch StrConv.parseString("\"unfinished") into incompleteStringOutcome
    Swag.require(incompleteStringOutcome.value() is Errors.ParseIncompleteError)
}
