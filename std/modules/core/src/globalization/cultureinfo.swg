#global namespace Globalization
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Groups the conventions used to format, compare, and inflect text for one locale.
//
// Values returned by [[Core.Globalization.CultureInfo.fromName]] own their locale name and can be copied
// freely. An unrecognized locale receives invariant English conventions while retaining
// its requested name.
public struct CultureInfo
{
    public
    {
        name:           String     // Owned BCP 47 locale name represented by this value.
        numberFormat:   NumberFormatInfo       // Numeric formatting conventions.
        currencyFormat: CurrencyFormatInfo     // Currency formatting conventions.
        dateTimeFormat: DateTimeFormatInfo     // Date and time names and patterns.
    }
}

public impl CultureInfo
{
    internal mtd const isLanguage(language: string)->bool
    {
        let name = .name.toString()
        if name.count < language.count
        {
            return false
        }

        let languagePrefix    = cast([..] const u8, name[until language.count])
        let requestedLanguage = cast([..] const u8, language)
        if Utf8.compare(languagePrefix, requestedLanguage, .Latin1NoCase) != 0
        {
            return false
        }

        return name.count == language.count or name[language.count] == '-'
    }

    // Returns whether this language distinguishes the dotted and the dotless `i`.
    private mtd const isTurkic()->bool => .isLanguage("tr") or .isLanguage("az")

    internal mtd const isNamed(locale: string)->bool => Utf8.compare(.name.toSlice(), cast([..] const u8, locale), .Latin1NoCase) == 0

    // Groups digits with spaces and writes `symbol` after an amount, as much of Europe does.
    private mtd useSpacedNumbers(symbol: string)
        where .currencyFormat.symbol keeps symbol
    {
        .numberFormat.decimalSeparator  = ','
        .numberFormat.groupSeparator    = 0x00A0
        .currencyFormat.symbol          = symbol
        .currencyFormat.positivePattern = .SymbolAfterWithSpace
    }

    // Creates formatting and language rules for a BCP 47 locale name.
    //
    // The built-in profiles cover English, French, German, Hindi, Turkish,
    // Russian, Arabic, Japanese, Swedish, Polish, and Czech. Outside English, a profile follows
    // the most common conventions of its language, whatever the region: `de-CH` counts in euros,
    // and Arabic in Egyptian pounds. Other locale names use invariant English display data and
    // the general plural rules.
    func fromName(name: string)->CultureInfo
    {
        // The defaults of every format are the invariant English conventions.
        var result: #returntype
        result.name = name

        let britishEnglish = result.isNamed("en-GB")
        if britishEnglish or result.isNamed("en-AU") or result.isNamed("en-NZ")
        {
            if britishEnglish
            {
                result.currencyFormat.symbol = "£"
                result.currencyFormat.negativePattern = .SignBeforeSymbol
            }

            result.dateTimeFormat.useDayFirst24Hour("dddd, d MMMM yyyy")
        }
        else if result.isLanguage("fr")
        {
            result.numberFormat.decimalSeparator  = ','
            result.numberFormat.groupSeparator    = 0x202F
            result.currencyFormat.symbol          = "€"
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace
            result.currencyFormat.negativePattern = .SignBeforeNumber

            with result.dateTimeFormat
            {
                .monthNames = [
                    "janvier", "février", "mars",
                    "avril", "mai", "juin",
                    "juillet", "août", "septembre",
                    "octobre", "novembre", "décembre"]
                .dayNames = ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"]

                .useDayFirst24Hour("dddd d MMMM yyyy")
            }
        }
        else if result.isLanguage("de")
        {
            result.numberFormat.decimalSeparator  = ','
            result.numberFormat.groupSeparator    = '.'
            result.currencyFormat.symbol          = "€"
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace
            result.currencyFormat.negativePattern = .SignBeforeNumber

            with result.dateTimeFormat
            {
                .monthNames = [
                    "Januar", "Februar", "März",
                    "April", "Mai", "Juni",
                    "Juli", "August", "September",
                    "Oktober", "November", "Dezember"]
                .dayNames = ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"]

                .useDayFirst24Hour("dddd, d. MMMM yyyy", '.')
            }
        }
        else if result.isLanguage("hi")
        {
            result.numberFormat.groupSizes     = [3, 2]
            result.numberFormat.groupSizeCount = 2
            result.currencyFormat.symbol       = "₹"

            with result.dateTimeFormat
            {
                .monthNames = [
                    "जनवरी", "फ़रवरी", "मार्च",
                    "अप्रैल", "मई", "जून",
                    "जुलाई", "अगस्त", "सितंबर",
                    "अक्टूबर", "नवंबर", "दिसंबर"]
                .dayNames = ["रविवार", "सोमवार", "मंगलवार", "बुधवार", "गुरुवार", "शुक्रवार", "शनिवार"]

                .shortDatePattern = "dd/MM/yyyy"
                .longDatePattern  = "dddd, d MMMM yyyy"
                .dateOrder        = .DayMonthYear
            }
        }
        else if result.isLanguage("tr")
        {
            result.numberFormat.decimalSeparator = ','
            result.numberFormat.groupSeparator   = '.'
            result.currencyFormat.symbol         = "₺"

            with result.dateTimeFormat
            {
                .monthNames = [
                    "Ocak", "Şubat", "Mart",
                    "Nisan", "Mayıs", "Haziran",
                    "Temmuz", "Ağustos", "Eylül",
                    "Ekim", "Kasım", "Aralık"]
                .dayNames = ["Pazar", "Pazartesi", "Salı", "Çarşamba", "Perşembe", "Cuma", "Cumartesi"]

                .useDayFirst24Hour("d MMMM yyyy dddd", '.')
            }
        }
        else if result.isLanguage("ru")
        {
            result.useSpacedNumbers("₽")

            with result.dateTimeFormat
            {
                .monthNames = [
                    "января", "февраля", "марта",
                    "апреля", "мая", "июня",
                    "июля", "августа", "сентября",
                    "октября", "ноября", "декабря"]
                .dayNames = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]

                .useDayFirst24Hour("dddd, d MMMM yyyy г.", '.')
            }
        }
        else if result.isLanguage("pl")
        {
            result.useSpacedNumbers("zł")

            with result.dateTimeFormat
            {
                .monthNames = [
                    "stycznia", "lutego", "marca",
                    "kwietnia", "maja", "czerwca",
                    "lipca", "sierpnia", "września",
                    "października", "listopada", "grudnia"]
                .dayNames = ["niedziela", "poniedziałek", "wtorek", "środa", "czwartek", "piątek", "sobota"]

                .useDayFirst24Hour("dddd, d MMMM yyyy", '.')
            }
        }
        else if result.isLanguage("cs")
        {
            result.useSpacedNumbers("Kč")

            with result.dateTimeFormat
            {
                .monthNames = [
                    "ledna", "února", "března",
                    "dubna", "května", "června",
                    "července", "srpna", "září",
                    "října", "listopadu", "prosince"]
                .dayNames = ["neděle", "pondělí", "úterý", "středa", "čtvrtek", "pátek", "sobota"]

                .useDayFirst24Hour("dddd d. MMMM yyyy", '.')
            }
        }
        else if result.isLanguage("sv")
        {
            result.useSpacedNumbers("kr")

            with result.dateTimeFormat
            {
                .monthNames = [
                    "januari", "februari", "mars",
                    "april", "maj", "juni",
                    "juli", "augusti", "september",
                    "oktober", "november", "december"]
                .dayNames = ["söndag", "måndag", "tisdag", "onsdag", "torsdag", "fredag", "lördag"]

                .useDayFirst24Hour("dddd d MMMM yyyy", '-')
                .shortDatePattern = "yyyy/MM/dd"
                .dateOrder        = .YearMonthDay
            }
        }
        else if result.isLanguage("ja")
        {
            result.currencyFormat.symbol        = "¥"
            result.currencyFormat.decimalDigits = 0

            with result.dateTimeFormat
            {
                .monthNames = [
                    "1月", "2月", "3月",
                    "4月", "5月", "6月",
                    "7月", "8月", "9月",
                    "10月", "11月", "12月"]
                .dayNames = ["日曜日", "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日"]

                .shortDatePattern = "yyyy/MM/dd"
                .longDatePattern  = "yyyy年M月d日dddd"
                .shortTimePattern = "H:mm"
                .longTimePattern  = "H:mm:ss"
                .dateOrder        = .YearMonthDay
                .uses24Hour       = true
            }
        }
        else if result.isLanguage("ar")
        {
            result.currencyFormat.symbol = "ج.م."
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace

            with result.dateTimeFormat
            {
                .monthNames = [
                    "يناير", "فبراير", "مارس",
                    "أبريل", "مايو", "يونيو",
                    "يوليو", "أغسطس", "سبتمبر",
                    "أكتوبر", "نوفمبر", "ديسمبر"]
                .dayNames = ["الأحد", "الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت"]

                .useDayFirst24Hour("dddd، d MMMM yyyy")
            }
        }

        return result
    }

    // Returns whether Russian and Polish count `value` like 2, 3 and 4: it ends with one of them,
    // and is not one of the teens.
    private func isSlavicFew(value: u64)->bool
    {
        let mod10  = value % 10
        let mod100 = value % 100
        return mod10 >= 2 and mod10 <= 4 and (mod100 < 12 or mod100 > 14)
    }

    // Returns the cardinal plural category for a number in this locale.
    mtd const cardinalPlural(value: f64)->PluralCategory
    {
        let absolute = Math.abs(value)
        if not Math.isFinite(absolute) or absolute >= cast(f64, Swag.U64.Max)
        {
            return .Other
        }

        let integer  = cast(u64, Math.trunc(absolute))
        let integral = absolute == cast(f64, integer)

        if .isLanguage("ja") or
           .isLanguage("zh") or
           .isLanguage("ko") or
           .isLanguage("th") or
           .isLanguage("vi")
        {
            return .Other
        }

        if .isLanguage("ar") and integral
        {
            switch integer
            {
            case 0: return .Zero
            case 1: return .One
            case 2: return .Two
            }

            let mod100 = integer % 100
            return mod100 < 3 ? .Other : mod100 <= 10 ? .Few : .Many
        }

        if .isLanguage("ru") and integral
        {
            if integer % 10 == 1 and integer % 100 != 11
            {
                return .One
            }

            return isSlavicFew(integer) ? .Few : .Many
        }

        if .isLanguage("pl") and integral
        {
            if integer == 1
            {
                return .One
            }

            return isSlavicFew(integer) ? .Few : .Many
        }

        if .isLanguage("cs") or .isLanguage("sk")
        {
            if not integral
            {
                return .Many
            }

            if integer == 1
            {
                return .One
            }

            return integer >= 2 and integer <= 4 ? .Few : .Other
        }

        if .isLanguage("fr")
        {
            if integer <= 1
            {
                return .One
            }

            return integral and integer % 1_000_000 == 0 ? .Many : .Other
        }

        if .isLanguage("hi") and (integer == 0 or absolute == 1)
        {
            return .One
        }

        return integral and integer == 1 ? .One : .Other
    }

    // Returns the ordinal plural category for a non-negative integer in this locale.
    mtd const ordinalPlural(value: u64)->PluralCategory
    {
        if .isLanguage("en")
        {
            let mod10  = value % 10
            let mod100 = value % 100
            if mod10 == 1 and mod100 != 11
            {
                return .One
            }

            if mod10 == 2 and mod100 != 12
            {
                return .Two
            }

            if mod10 == 3 and mod100 != 13
            {
                return .Few
            }
        }
        else if .isLanguage("sv")
        {
            let mod10  = value % 10
            let mod100 = value % 100
            if (mod10 == 1 or mod10 == 2) and mod100 != 11 and mod100 != 12
            {
                return .One
            }
        }
        else if .isLanguage("hi")
        {
            switch value
            {
            case 1:    return .One
            case 2, 3: return .Two
            case 4:    return .Few
            case 6:    return .Many
            }
        }
        else if value == 1 and (.isLanguage("fr") or .isLanguage("vi"))
        {
            return .One
        }

        return .Other
    }

    // Converts text to upper case with this locale's special casing rules.
    mtd const toUpper(value: string)->String
    {
        var result: #returntype
        let turkic = .isTurkic()
        Utf8.visitRunes(cast([..] const u8, value))
        {
            if turkic and c == 'i'
            {
                result.append(0x0130)
            }
            else if turkic and c == 0x0131
            {
                result.append(cast(rune, 'I'))
            }
            else if c == 0x00DF
            {
                result.append("SS")
            }
            else
            {
                result.append(Unicode.toUpper(c))
            }
        }

        return result
    }

    // Converts text to lower case with this locale's special casing rules.
    mtd const toLower(value: string)->String
    {
        var result: #returntype
        let turkic = .isTurkic()
        Utf8.visitRunes(cast([..] const u8, value))
        {
            if turkic and c == 'I'
            {
                result.append(0x0131)
            }
            else if turkic and c == 0x0130
            {
                result.append(cast(rune, 'i'))
            }
            else
            {
                result.append(Unicode.toLower(c))
            }
        }

        return result
    }

    // Produces a locale-sensitive full Unicode case-folded value for caseless matching.
    //
    // The returned string owns its bytes. Unicode 17.0 mappings can expand one code point to as
    // many as three, so the result can be longer than the input. Turkish and Azerbaijani use the
    // Turkic mappings for U+0049 and U+0130. Folding does not normalize Unicode; normalize
    // separately when canonically equivalent strings must compare equal.
    mtd const caseFold(value: string)->String
    {
        var result: #returntype
        let turkic = .isTurkic()
        Utf8.visitRunes(cast([..] const u8, value))
        {
            Unicode.appendCaseFold(ref result, c, turkic)
        }

        return result
    }

    // Produces a stable primary sort key using this locale's collation tailoring.
    //
    // Compare keys as ordinal UTF-8 bytes. A key owns its storage and remains valid
    // independently of the source string.
    mtd const sortKey(value: string, ignoreCase = false)->String
    {
        let german  = .isLanguage("de")
        let swedish = .isLanguage("sv")
        let source  = ignoreCase ? .caseFold(value) : String.from(value)
        var result: #returntype
        Utf8.visitRunes(source.toSlice())
        {
            let lower   = Unicode.toLower(c)
            let letters = (german ? germanLetters(lower) : swedish ? swedishLetters(lower) : null) orelse baseLetter(lower)
            if not letters.count
            {
                result.append(c)
                continue
            }

            // The key keeps the case, so that an upper-case accented letter stays beside its base letter.
            for letter in letters
            {
                result.append(lower == c ? letter : Latin1.toUpper(letter))
            }
        }

        return result
    }

    // Returns the letters a German phonebook files the lower-case `c` under, or null when it has no rule of its own.
    private func germanLetters(c: rune)->maybe string
    {
        switch c
        {
        case 0x00E4: return "ae"
        case 0x00F6: return "oe"
        case 0x00FC: return "ue"
        case 0x00DF: return "ss"
        default:     return null
        }
    }

    // Returns the key of a lower-case Swedish letter that sorts after `z`, or null for any other one.
    private func swedishLetters(c: rune)->maybe string
    {
        switch c
        {
        case 0x00E5: return "{a"
        case 0x00E4: return "{b"
        case 0x00F6: return "{c"
        default:     return null
        }
    }

    // Returns the unaccented form of a lower-case Latin-1 letter, or an empty string when it has none.
    private func baseLetter(c: rune)->string
    {
        switch c
        {
        case 0x00E0 to 0x00E5: return "a"
        case 0x00E7:           return "c"
        case 0x00E8 to 0x00EB: return "e"
        case 0x00EC to 0x00EF: return "i"
        case 0x00F1:           return "n"
        case 0x00F2 to 0x00F6: return "o"
        case 0x00F9 to 0x00FC: return "u"
        case 0x00FD, 0x00FF:   return "y"
        default:               return ""
        }
    }

    // Compares two strings according to this locale's primary collation order.
    //
    // Diacritics are primary-equivalent in most profiles and are used as a stable
    // tie-breaker. German phonebook and Swedish alphabetic tailoring are applied.
    mtd const compare(left, right: string, ignoreCase = false)->s32
    {
        let leftKey  = .sortKey(left, ignoreCase)
        let rightKey = .sortKey(right, ignoreCase)
        let primary  = Utf8.compare(leftKey.toSlice(), rightKey.toSlice(), .Unicode)
        if primary
        {
            return primary
        }

        return Utf8.compare(cast([..] const u8, left), cast([..] const u8, right), ignoreCase ? .UnicodeNoCase : .Unicode)
    }
}

// Number format of `en-US`, which is the culture before anything sets one.
private const DefaultNumberFormat = NumberFormatInfo{}

// Address of the culture that the process shares, or zero before the first one. What is there never changes nor ends.
private var g_CurrentCulture: Swag.AtomicValue!{u64}

// Returns the culture that the whole process shares, which is `en-US` until [[Core.Globalization.setCurrentCulture]] replaces it.
//
// Nothing changes this value: what is returned stays valid until the end of the program, and keeps its
// content when another culture replaces it. To change a setting, copy the culture, change the copy and set it.
//
// ```swag
// var culture = deref Globalization.currentCulture()
// culture.numberFormat.decimalSeparator = ','
// Globalization.setCurrentCulture(culture)
// ```
public func currentCulture()->*const CultureInfo
{
    if g_CurrentCulture.load() == 0
    {
        // Another thread can set one first, which stays.
        discard g_CurrentCulture.compareExchange(0, immortalCopy(CultureInfo.fromName("en-US")))
    }

    return unwrap cultureAt(g_CurrentCulture.load())
}

// Replaces the culture that the whole process shares by a copy of `culture`.
//
// Any thread can call it, and the other threads see either the former culture or the whole new one. The names and
// the patterns that `culture` borrows are copied too, so that they can end after the call.
//
// Each culture that is set stays in memory until the end of the program, since a thread can still read it. For
// another culture in one place, use a [[Core.Globalization.CultureInfo]] of its own.
public func setCurrentCulture(culture: CultureInfo)->void => g_CurrentCulture.store(immortalCopy(culture))

// Returns the number format of the current culture.
//
// An operation reads it once, so that a culture set meanwhile does not mix with the former one in a number.
#[Swag.Inline]
internal func currentNumberFormat()->*const NumberFormatInfo
{
    let culture = cultureAt(g_CurrentCulture.load())
    return culture ? ref culture.numberFormat : ref DefaultNumberFormat
}

// Returns the culture at an address of `g_CurrentCulture`, or null for zero.
#[Swag.Inline]
private func cultureAt(address: u64)->maybe *const CultureInfo
{
    #[Swag.Trusted("These addresses come from 'immortalCopy' alone, and nothing changes nor releases what it makes")]
    {
        return cast(maybe *const CultureInfo, address)
    }
}

// Returns the address of a copy of `culture`, with the texts that it borrows, which stays until the end of the program.
private func immortalCopy(culture: CultureInfo)->u64
{
    // The allocator of the caller can end before the program.
    Memory.withAllocator(Swag.getContext().defaultAllocator)
    {
        var copy = culture
        copy.currencyFormat.symbol = immortalText(culture.currencyFormat.symbol)
        with copy.dateTimeFormat
        {
            for ref name in .monthNames
            {
                deref name = immortalText(deref name)
            }

            for ref name in .dayNames
            {
                deref name = immortalText(deref name)
            }

            .shortDatePattern = immortalText(.shortDatePattern)
            .longDatePattern  = immortalText(.longDatePattern)
            .shortTimePattern = immortalText(.shortTimePattern)
            .longTimePattern  = immortalText(.longTimePattern)
            .amDesignator     = immortalText(.amDesignator)
            .pmDesignator     = immortalText(.pmDesignator)
        }

        let result = Memory.new!{CultureInfo}()
        deref result = copy
        return cast(u64, result)
    }
}

private func immortalText(text: string)->string
    where result from nothing
{
    #[Swag.Trusted("The block has the size of the text, which the copy fills, and nothing gives it back")]
    {
        let copy = cast([*] u8, Memory.alloc(text.count + 1))
        Memory.copy(copy, text.buffer, text.count)
        return Swag.makeString(copy, text.count)
    }
}
