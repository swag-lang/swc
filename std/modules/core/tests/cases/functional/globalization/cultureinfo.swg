#global #[Swag.StrictSafety]
#global private

using Swag

// The process shares one culture, which is replaced whole: a former value never changes.
#test
{
    let culture0 = Globalization.currentCulture()
    let culture1 = Globalization.currentCulture()
    Swag.require(culture0 == culture1)

    let oldFormat = culture0.numberFormat
    defer Globalization.setCurrentCulture(deref culture0)

    var changed = deref culture0
    changed.numberFormat.negativeSign     = '~'
    changed.numberFormat.positiveSign     = '^'
    changed.numberFormat.decimalSeparator = ','
    Globalization.setCurrentCulture(changed)

    let culture2 = Globalization.currentCulture()
    Swag.require(culture2 != culture0 and culture2 == Globalization.currentCulture())
    Swag.require(culture2.name == culture0.name)
    Swag.require(culture2.numberFormat.negativeSign == '~')
    Swag.require(culture2.numberFormat.positiveSign == '^')
    Swag.require(culture2.numberFormat.decimalSeparator == ',')
    Swag.require(Format.toString("%", -1.5) == "~1,5")

    // Who reads the former value still can.
    Swag.require(culture0.numberFormat.negativeSign == oldFormat.negativeSign)
    Swag.require(culture0.numberFormat.positiveSign == oldFormat.positiveSign)
    Swag.require(culture0.numberFormat.decimalSeparator == oldFormat.decimalSeparator)

    // The culture of the process is another value than the one of the caller.
    changed.numberFormat.negativeSign = '!'
    Swag.require(Globalization.currentCulture().numberFormat.negativeSign == '~')
}

// The culture of the process owns the names that its caller only borrows.
#test
{
    let previous = Globalization.currentCulture()
    defer Globalization.setCurrentCulture(deref previous)

    scope
    {
        var march  = String.from("Meurzh")
        var breton = Globalization.CultureInfo.fromName("fr-FR")
        breton.dateTimeFormat.monthNames[2] = march.toString()
        Globalization.setCurrentCulture(breton)
        march.toSlice()[0] = 'x'
    }

    let current = Globalization.currentCulture()
    Swag.require(current.dateTimeFormat.monthName(3) == "Meurzh")
    Swag.require(current.dateTimeFormat.monthName(8) == "ao\u00FBt")
}

// A culture set by another thread never mixes with the former one inside a number.
#test
{
    const Changes = 400
    let previous = Globalization.currentCulture()
    defer Globalization.setCurrentCulture(deref previous)

    var isDone: Swag.AtomicFlag
    var writer: Threading.Thread
    expect writer.init(func(thread: *const Threading.Thread)
    {
        let dots   = Globalization.CultureInfo.fromName("en-US")
        var commas = dots
        commas.numberFormat.negativeSign     = '~'
        commas.numberFormat.positiveSign     = '^'
        commas.numberFormat.decimalSeparator = ','
        for i in Changes
        {
            Globalization.setCurrentCulture((i & 1) == 0 ? commas : dots)
            Threading.Thread.yield()
        }

        #[Swag.Trusted("The caller passes an AtomicFlag that stays alive until it joins the writer")]
        {
            cast(*Swag.AtomicFlag, unwrap thread.userParam).raise()
        }
    },
                       ref isDone)
    expect writer.start()
    defer writer.wait()

    var isLast = false
    while not isLast
    {
        isLast = isDone.isRaised()

        // The sign and the separator of a number come from the same culture.
        let written = Format.toString("%", -1.5)
        Swag.require(written == "-1.5" or written == "~1,5", written)

        // Under the other culture, the sign alone stops the number before the separator is read.
        let read = catch StrConv.parseF64("~1,5") orelse {value: 0, eat: 0, ovf: false}
        Swag.require(read.eat == 0 or (read.eat == 4 and read.value == -1.5))

        let whole = catch StrConv.parseS64("~15") orelse {value: 0, eat: 0, ovf: false}
        Swag.require(whole.eat == 0 or (whole.eat == 3 and whole.value == -15))
    }
}

#test
{
    let en = Globalization.CultureInfo.fromName("en-US")
    let fr = Globalization.CultureInfo.fromName("fr-FR")
    let de = Globalization.CultureInfo.fromName("de-DE")
    let tr = Globalization.CultureInfo.fromName("tr-TR")

    Swag.require(en.name == "en-US")
    Swag.require(fr.numberFormat.decimalSeparator == ',')
    Swag.require(de.dateTimeFormat.monthName(3) == "M\u00E4rz")
    Swag.require(tr.toUpper("istanbul") == "\u0130STANBUL")
    Swag.require(tr.toLower("I\u0130") == "\u0131i")
    Swag.require(de.caseFold("Stra\u00DFe") == "strasse")
    Swag.require(en.caseFold("\uFB00") == "ff")
    Swag.require(en.caseFold("\u0130") == "i\u0307")
    Swag.require(en.caseFold("\u0390") == "\u03B9\u0308\u0301")
    Swag.require(en.caseFold("\u03C2") == "\u03C3")
    Swag.require(en.caseFold("\u017F") == "s")
    Swag.require(tr.caseFold("I\u0130") == "\u0131i")

    let az = Globalization.CultureInfo.fromName("az-Latn-AZ")
    Swag.require(az.caseFold("I\u0130") == "\u0131i")

    let gb = Globalization.CultureInfo.fromName("en-GB")
    Swag.require(gb.currencyFormat.symbol == "\u00A3")
    Swag.require(gb.dateTimeFormat.dateOrder == .DayMonthYear)
}

#test
{
    for locale in ["EN-au", "en-NZ"]
    {
        let culture = Globalization.CultureInfo.fromName(locale)
        Swag.require(culture.name == locale)
        Swag.require(culture.currencyFormat.symbol == "$")
        Swag.require(culture.dateTimeFormat.shortDatePattern == "dd/MM/yyyy")
        Swag.require(culture.dateTimeFormat.shortTimePattern == "HH:mm")
        Swag.require(culture.dateTimeFormat.dateOrder == .DayMonthYear)
        Swag.require(culture.dateTimeFormat.uses24Hour)
    }

    let unknown = Globalization.CultureInfo.fromName("xx-ZZ")
    Swag.require(unknown.name == "xx-ZZ")
    Swag.require(unknown.numberFormat.decimalSeparator == '.')
    Swag.require(unknown.numberFormat.groupSeparator == ',')
    Swag.require(unknown.currencyFormat.symbol == "$")
    Swag.require(unknown.dateTimeFormat.monthName(1) == "January")
    Swag.require(unknown.dateTimeFormat.dateOrder == .MonthDayYear)
}

#test
{
    // A profile's two-letter language tag must match the whole tag or a hyphen boundary.
    let lookalike = Globalization.CultureInfo.fromName("french")
    Swag.require(lookalike.numberFormat.decimalSeparator == '.')
    Swag.require(lookalike.currencyFormat.symbol == "$")
}

#test
{
    let en = Globalization.CultureInfo.fromName("en-US")
    Swag.require(en.ordinalPlural(1) == .One)
    Swag.require(en.ordinalPlural(2) == .Two)
    Swag.require(en.ordinalPlural(3) == .Few)
    Swag.require(en.ordinalPlural(11) == .Other)
    Swag.require(en.cardinalPlural(1) == .One)
    Swag.require(en.cardinalPlural(2) == .Other)
    Swag.require(en.cardinalPlural(Swag.F64.Max) == .Other)
    Swag.require(en.cardinalPlural(Swag.F64.Inf) == .Other)
    Swag.require(en.cardinalPlural(Swag.F64.NaN) == .Other)

    let fr = Globalization.CultureInfo.fromName("fr-FR")
    Swag.require(fr.cardinalPlural(0) == .One)
    Swag.require(fr.cardinalPlural(1.5) == .One)

    let ru = Globalization.CultureInfo.fromName("ru-RU")
    Swag.require(ru.cardinalPlural(1) == .One)
    Swag.require(ru.cardinalPlural(2) == .Few)
    Swag.require(ru.cardinalPlural(5) == .Many)
    Swag.require(ru.cardinalPlural(11) == .Many)
    Swag.require(ru.cardinalPlural(21) == .One)

    let pl = Globalization.CultureInfo.fromName("pl-PL")
    Swag.require(pl.cardinalPlural(1) == .One)
    Swag.require(pl.cardinalPlural(2) == .Few)
    Swag.require(pl.cardinalPlural(5) == .Many)
    Swag.require(pl.cardinalPlural(1.5) == .Other)

    let ar = Globalization.CultureInfo.fromName("ar-EG")
    Swag.require(ar.cardinalPlural(0) == .Zero)
    Swag.require(ar.cardinalPlural(2) == .Two)
    Swag.require(ar.cardinalPlural(7) == .Few)
    Swag.require(ar.cardinalPlural(15) == .Many)

    let ja = Globalization.CultureInfo.fromName("ja-JP")
    Swag.require(ja.cardinalPlural(1) == .Other)

    let cs = Globalization.CultureInfo.fromName("cs-CZ")
    Swag.require(cs.cardinalPlural(3) == .Few)
    Swag.require(cs.cardinalPlural(1.5) == .Many)
}

// Every profile writes amounts and dates in its own language.
#test
{
    struct Case
    {
        name:   string
        amount: string
        short:  string
        long:   string
    }

    let cases: [..] const Case = [
        {"fr-FR", "-1\u202F234\u202F567,50 €",  "29/02/2024", "jeudi 29 février 2024"},
        {"de-DE", "-1.234.567,50 €",            "29.02.2024", "Donnerstag, 29. Februar 2024"},
        {"tr-TR", "-₺1.234.567,50",             "29.02.2024", "29 Şubat 2024 Perşembe"},
        {"hi-IN", "-₹12,34,567.50",             "29/02/2024", "गुरुवार, 29 फ़रवरी 2024"},
        {"ru-RU", "-1\u00A0234\u00A0567,50 ₽",  "29.02.2024", "четверг, 29 февраля 2024 г."},
        {"pl-PL", "-1\u00A0234\u00A0567,50 zł", "29.02.2024", "czwartek, 29 lutego 2024"},
        {"cs-CZ", "-1\u00A0234\u00A0567,50 Kč", "29.02.2024", "čtvrtek 29. února 2024"},
        {"sv-SE", "-1\u00A0234\u00A0567,50 kr", "2024-02-29", "torsdag 29 februari 2024"},
        {"ja-JP", "-¥1,234,568",                "2024/02/29", "2024年2月29日木曜日"},
        {"ar-EG", "-1,234,567.50 ج.م.",         "29/02/2024", "الخميس، 29 فبراير 2024"}]

    let value = Time.DateTime{2024, 2, 29, 13, 5, 9, 0}
    for ref item in cases
    {
        let culture = Globalization.CultureInfo.fromName(item.name)
        Swag.require(culture.currencyFormat.format(-1_234_567.5, culture.numberFormat) == item.amount, item.name)
        Swag.require(culture.dateTimeFormat.formatDate(value) == item.short, item.name)
        Swag.require(culture.dateTimeFormat.formatDate(value, long: true) == item.long, item.name)
    }
}

#test
{
    let de = Globalization.CultureInfo.fromName("de-DE")
    Swag.require(de.sortKey("\u00C4pfel", ignoreCase: true) == "aepfel")
    Swag.require(de.compare("\u00C4pfel", "Azalee", ignoreCase: true) < 0)

    let sv = Globalization.CultureInfo.fromName("sv-SE")
    Swag.require(sv.compare("zebra", "\u00E5l", ignoreCase: true) < 0)
    Swag.require(sv.compare("\u00E5l", "\u00E4lg", ignoreCase: true) < 0)
    Swag.require(sv.compare("\u00E4lg", "\u00F6l", ignoreCase: true) < 0)
}

// An accented letter sorts with its base letter of the same case.
#test
{
    let en = Globalization.CultureInfo.fromName("en-US")
    Swag.require(en.sortKey("\u00C0\u00E0\u00DD\u00FF") == "AaYy")
    Swag.require(en.compare("\u00C0", "B") < 0 and en.compare("\u00FDb", "yc") < 0)

    let de = Globalization.CultureInfo.fromName("de-DE")
    Swag.require(de.sortKey("\u00C4pfel") == "AEpfel")

    let sv = Globalization.CultureInfo.fromName("sv-SE")
    Swag.require(sv.compare("Zebra", "\u00C5l") < 0 and sv.compare("\u00C5l", "\u00C4l") < 0)
}
