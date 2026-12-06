#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// Requires the short reader behind `Atod.parse` to agree with the general reader on `text`:
// the same bits, consumed bytes and overflow flag, or the same kind of error.
func requireGeneralResult(text: string, numberFormat: Globalization.NumberFormatInfo)
{
    var fastOutcome:    Swag.Error
    var generalOutcome: Swag.Error
    let fast    = catch StrConv.Atod.parse(text, numberFormat) into fastOutcome orelse {0, 0, false}
    let general = catch StrConv.Atod.parseGeneral(text, numberFormat) into generalOutcome orelse {0, 0, false}

    let fastError    = fastOutcome.value()
    let generalError = generalOutcome.value()
    Swag.require((fastError == null) == (generalError == null), text)
    Swag.require((fastError is Errors.SyntaxError) == (generalError is Errors.SyntaxError), text)
    Swag.require((fastError is Errors.ParseIncompleteError) == (generalError is Errors.ParseIncompleteError), text)
    Swag.require(cast #bit (u64, fast.value) == cast #bit (u64, general.value), text)
    Swag.require(fast.eat == general.eat and fast.ovf == general.ovf, text)
}

// Every digit count up to twenty, every point position, each exponent form, sign and trailing
// byte reads as the general reader reads it, across the eight-byte chunk boundaries.
#test
{
    const Digits    = "40000000000000000000123456789"
    const Exponents = ["", "e5", "E-7", "e+12", "e308", "e-308", "e-330", "e400", "e0400", "e", "e+", "e-x", "E+5x"]
    const Edges     = ["", "x", ",5", ".5", " 1"]
    const Signs     = ["", "-", "+"]

    let numberFormat: Globalization.NumberFormatInfo
    for length in 1_u64 to 20
    {
        let digits = Digits[Digits.count - length until Digits.count]
        for point in 0_u64 to length + 1
        {
            let mantissa = point > length ? String.from(digits) : String.join(digits[until point], ".", digits[point until length])
            for exponent in Exponents
            {
                for edge in Edges
                {
                    let sign = Signs[(length + point + edge.count) % Signs.count]
                    let text = String.join(sign, mantissa, exponent, edge)
                    requireGeneralResult(text.toString(), numberFormat)
                }
            }
        }
    }
}

// Leading zeros count against the nineteen digits, and the tokens around the limits of the
// short reader, of exact conversion and of the f64 range convert like the general reader.
#test
{
    const Texts = [
        "0", "-0", "+0", "0.", ".0", "-.0", "0e0", "-0e-999", "0e999", "000000000000000000001",
        "0000000000000000001", "9999999999999999999", "18446744073709551615", "18446744073709551616",
        "9007199254740992", "9007199254740993", "9007199254740993.0", "123456789012345e22", "1e23",
        "1e15", "1e-22", "1e-23", "1.7976931348623157e308", "1.7976931348623159e308", "2e308",
        "4.9e-324", "2.4703282292062328e-324", "2.4703282292062327e-324", "1e-400", "-1e-400",
        "2.2250738585072011e-308", "2.2250738585072014e-308", "0.1", "0.3", "1.5tail", "12.e5",
        "", "-", "+", ".", "-.", "e5", "-e5", "1e", "1e+", "1e-", "1.2.3", "1..2", "Inf", "-inf",
        "NaN", "1x", "1 ", " 1", "1e5e5"]

    let invariant: Globalization.NumberFormatInfo
    let custom = Globalization.NumberFormatInfo{negativeSign: '~'_u8, positiveSign: '^'_u8, decimalSeparator: ','_u8}
    let mixed  = Globalization.NumberFormatInfo{decimalSeparator: '-'_u8}
    for text in Texts
    {
        requireGeneralResult(text, invariant)
        requireGeneralResult(text, mixed)

        var localized = String.from(text)
        localized.replace('.', ",")
        localized.replace('-', "~")
        localized.replace('+', "^")
        requireGeneralResult(localized.toString(), custom)
    }
}

// Clinger's fast path converts every mantissa up to 2^53 with every exponent whose power of ten
// is exact, and the larger exponents a short mantissa absorbs, to the bits the Eisel-Lemire
// conversion finds wherever that one decides.
#test
{
    const Limit     = 1_u64 << 53
    const Mantissas = [1_u64, 7, 999999999999999, 1000000000000001, (Limit >> 1) - 1, Limit >> 1, (Limit >> 1) + 1, 6929919620289543, Limit - 1, Limit]
    for mantissa in Mantissas
    {
        for exponent in -23_s64 to 38
        {
            for neg in [false, true]
            {
                let fast = StrConv.Atod.exact(neg, mantissa, exponent)
                let full = StrConv.Atod.eiselLemire64(neg, mantissa, exponent)
                Swag.require(fast.ok or exponent < -22 or exponent > 22)
                Swag.require(not fast.ok or exponent >= -22 and exponent <= 37)
                if fast.ok and full.ok
                {
                    Swag.require(cast #bit (u64, fast.f) == cast #bit (u64, full.f))
                }
            }
        }
    }

    Swag.require(not StrConv.Atod.exact(false, Limit + 1, 0).ok)
}

// The short reader stops where the general reader stops, and reports the consumed bytes.
#test
{
    let delimited = expect StrConv.Atod.parse("-12.5e-1,7")
    Swag.require(delimited.value == -1.25 and delimited.eat == 8 and not delimited.ovf)

    let point = expect StrConv.Atod.parse("3.25.5")
    Swag.require(point.value == 3.25 and point.eat == 4)

    let exponent = expect StrConv.Atod.parse("2E+2]")
    Swag.require(exponent.value == 200 and exponent.eat == 4)

    var incompleteOutcome: Swag.Error
    discard catch StrConv.Atod.parse("7e+]") into incompleteOutcome
    Swag.require(incompleteOutcome.value() is Errors.SyntaxError)
}
