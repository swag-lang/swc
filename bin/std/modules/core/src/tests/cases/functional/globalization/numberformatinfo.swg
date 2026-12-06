#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#test
{
    var info: Globalization.NumberFormatInfo
    Swag.require(info.negativeSign == '-')
    Swag.require(info.positiveSign == '+')
    Swag.require(info.decimalSeparator == '.')
    Swag.require(info.groupSeparator == ',')
    Swag.require(info.groupSizes[0] == 3)
    Swag.require(info.groupSizeCount == 1)

    info.negativeSign     = '~'
    info.positiveSign     = '^'
    info.decimalSeparator = ','

    Swag.require(info.negativeSign == '~')
    Swag.require(info.positiveSign == '^')
    Swag.require(info.decimalSeparator == ',')

    let culture = Globalization.currentCulture()
    Swag.require(culture.numberFormat.negativeSign == '-')
    Swag.require(culture.numberFormat.positiveSign == '+')
    Swag.require(culture.numberFormat.decimalSeparator == '.')
}

#test
{
    let en = Globalization.CultureInfo.fromName("en-US")
    Swag.require(en.numberFormat.format(0_u64) == "0")
    Swag.require(en.numberFormat.format(1234567_u64, grouped: true) == "1,234,567")
    Swag.require(en.numberFormat.format(-9223372036854775807_s64 - 1, grouped: true) == "-9,223,372,036,854,775,808")
    Swag.require(en.numberFormat.format(1234.5, 2, grouped: true) == "1,234.50")
    Swag.require(en.numberFormat.format(18446744073709549568.0, 0) == "18446744073709549568")
    var info             = en.numberFormat
    let infoPointer      = ref info
    let rejectedOverflow = Swag.catchPanic(func|infoPointer|()
    {
        discard (deref infoPointer).format(cast(f64, Swag.U64.Max), 0)
    })
    Swag.require(rejectedOverflow.raised and rejectedOverflow.message() == "numeric value is too large at the requested precision")

    let fr = Globalization.CultureInfo.fromName("fr-FR")
    Swag.require(fr.numberFormat.format(1234567_u64, grouped: true) == "1\u202F234\u202F567")
    Swag.require(fr.numberFormat.format(1234.5, 2, grouped: true) == "1\u202F234,50")

    let hi = Globalization.CultureInfo.fromName("hi-IN")
    Swag.require(hi.numberFormat.format(1234567_u64, grouped: true) == "12,34,567")
}

#test
{
    let en = Globalization.CultureInfo.fromName("en-US")
    Swag.require(en.currencyFormat.format(1234.5, en.numberFormat) == "$1,234.50")
    Swag.require(en.currencyFormat.format(-1234.5, en.numberFormat) == "-$1,234.50")

    let fr = Globalization.CultureInfo.fromName("fr-FR")
    Swag.require(fr.currencyFormat.format(1234.5, fr.numberFormat) == "1\u202F234,50 \u20AC")
    Swag.require(fr.currencyFormat.format(-1234.5, fr.numberFormat) == "-1\u202F234,50 \u20AC")

    let ja = Globalization.CultureInfo.fromName("ja-JP")
    Swag.require(ja.currencyFormat.format(1200.0, ja.numberFormat) == "\u00A51,200")
}

// A negative value that rounds to zero prints without a sign.
#test
{
    var info: Globalization.NumberFormatInfo
    Swag.require(info.format(-0.001) == "0.00")
    Swag.require(info.format(-0.005) == "-0.01")
    Swag.require(info.format(-1.5, decimals: 1) == "-1.5")
}
