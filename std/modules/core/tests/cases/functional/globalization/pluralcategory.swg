#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    let en = Globalization.CultureInfo.fromName("en-US")
    Swag.require(en.ordinalPlural(0) == .Other)
    Swag.require(en.ordinalPlural(4) == .Other)
    Swag.require(en.ordinalPlural(11) == .Other)
    Swag.require(en.ordinalPlural(12) == .Other)
    Swag.require(en.ordinalPlural(13) == .Other)
    Swag.require(en.ordinalPlural(21) == .One)
    Swag.require(en.ordinalPlural(22) == .Two)
    Swag.require(en.ordinalPlural(23) == .Few)
    Swag.require(en.ordinalPlural(111) == .Other)

    let fr = Globalization.CultureInfo.fromName("fr-FR")
    Swag.require(fr.ordinalPlural(1) == .One)
    Swag.require(fr.ordinalPlural(2) == .Other)

    let vi = Globalization.CultureInfo.fromName("vi-VN")
    Swag.require(vi.ordinalPlural(1) == .One)
    Swag.require(vi.ordinalPlural(2) == .Other)
}

// Swedish ordinals depend on the last digit outside eleven and twelve, and the first Hindi ones are irregular.
#test
{
    let sv = Globalization.CultureInfo.fromName("sv-SE")
    for value in [1_u64, 2, 21, 122]
    {
        Swag.require(sv.ordinalPlural(value) == .One)
    }

    for value in [0_u64, 3, 11, 12, 111]
    {
        Swag.require(sv.ordinalPlural(value) == .Other)
    }

    let hi = Globalization.CultureInfo.fromName("hi-IN")
    Swag.require(hi.ordinalPlural(1) == .One)
    Swag.require(hi.ordinalPlural(2) == .Two)
    Swag.require(hi.ordinalPlural(3) == .Two)
    Swag.require(hi.ordinalPlural(4) == .Few)
    Swag.require(hi.ordinalPlural(5) == .Other)
    Swag.require(hi.ordinalPlural(6) == .Many)
    Swag.require(hi.ordinalPlural(21) == .Other)
}

// French counts whole millions apart, as in `un million de`.
#test
{
    let fr = Globalization.CultureInfo.fromName("fr-FR")
    Swag.require(fr.cardinalPlural(0) == .One)
    Swag.require(fr.cardinalPlural(1.5) == .One)
    Swag.require(fr.cardinalPlural(2) == .Other)
    Swag.require(fr.cardinalPlural(1_000_000) == .Many)
    Swag.require(fr.cardinalPlural(2_000_000) == .Many)
    Swag.require(fr.cardinalPlural(1_000_001) == .Other)
    Swag.require(fr.cardinalPlural(1_000_000.5) == .Other)
}

#test
{
    let ar = Globalization.CultureInfo.fromName("ar-EG")
    Swag.require(ar.cardinalPlural(1) == .One)
    Swag.require(ar.cardinalPlural(3) == .Few)
    Swag.require(ar.cardinalPlural(10) == .Few)
    Swag.require(ar.cardinalPlural(11) == .Many)
    Swag.require(ar.cardinalPlural(99) == .Many)
    Swag.require(ar.cardinalPlural(100) == .Other)
    Swag.require(ar.cardinalPlural(1.5) == .Other)

    let ru = Globalization.CultureInfo.fromName("ru-RU")
    Swag.require(ru.cardinalPlural(0) == .Many)
    Swag.require(ru.cardinalPlural(4) == .Few)
    Swag.require(ru.cardinalPlural(14) == .Many)
    Swag.require(ru.cardinalPlural(20) == .Many)
    Swag.require(ru.cardinalPlural(1.5) == .Other)

    let pl = Globalization.CultureInfo.fromName("pl-PL")
    Swag.require(pl.cardinalPlural(0) == .Many)
    Swag.require(pl.cardinalPlural(12) == .Many)
    Swag.require(pl.cardinalPlural(1.5) == .Other)
}

#test
{
    let cs = Globalization.CultureInfo.fromName("cs-CZ")
    Swag.require(cs.cardinalPlural(0) == .Other)
    Swag.require(cs.cardinalPlural(2) == .Few)
    Swag.require(cs.cardinalPlural(4) == .Few)
    Swag.require(cs.cardinalPlural(5) == .Other)
    Swag.require(cs.cardinalPlural(1.5) == .Many)

    let ja = Globalization.CultureInfo.fromName("ja-JP")
    let zh = Globalization.CultureInfo.fromName("zh-CN")
    let ko = Globalization.CultureInfo.fromName("ko-KR")
    let th = Globalization.CultureInfo.fromName("th-TH")
    let vi = Globalization.CultureInfo.fromName("vi-VN")
    Swag.require(ja.cardinalPlural(1) == .Other)
    Swag.require(zh.cardinalPlural(1) == .Other)
    Swag.require(ko.cardinalPlural(1) == .Other)
    Swag.require(th.cardinalPlural(1) == .Other)
    Swag.require(vi.cardinalPlural(1) == .Other)
}
