#global namespace Globalization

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

    // Creates formatting and language rules for a BCP 47 locale name.
    //
    // The built-in profiles cover English, French, German, Hindi, Turkish,
    // Russian, Arabic, Japanese, Swedish, Polish, and Czech. Other locale names
    // use invariant English display data and the general plural rules.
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
                result.currencyFormat.symbol = "\u00A3"
                result.currencyFormat.negativePattern = .SignBeforeSymbol
            }

            result.dateTimeFormat.useDayFirst24Hour("dddd, d MMMM yyyy")
        }
        else if result.isLanguage("fr")
        {
            result.numberFormat.decimalSeparator  = ','
            result.numberFormat.groupSeparator    = 0x202F
            result.currencyFormat.symbol          = "\u20AC"
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace
            result.currencyFormat.negativePattern = .SignBeforeNumber

            with result.dateTimeFormat
            {
                .monthNames = [
                    "janvier", "f\u00E9vrier", "mars",
                    "avril", "mai", "juin",
                    "juillet", "ao\u00FBt", "septembre",
                    "octobre", "novembre", "d\u00E9cembre"]
                .dayNames = ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"]

                .useDayFirst24Hour("dddd d MMMM yyyy")
            }
        }
        else if result.isLanguage("de")
        {
            result.numberFormat.decimalSeparator  = ','
            result.numberFormat.groupSeparator    = '.'
            result.currencyFormat.symbol          = "\u20AC"
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace
            result.currencyFormat.negativePattern = .SignBeforeNumber

            with result.dateTimeFormat
            {
                .monthNames = [
                    "Januar", "Februar", "M\u00E4rz",
                    "April", "Mai", "Juni",
                    "Juli", "August", "September",
                    "Oktober", "November", "Dezember"]
                .dayNames = ["Sonntag", "Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag"]

                .useDayFirst24Hour("dddd, d. MMMM yyyy", '.')
            }
        }
        else if result.isLanguage("hi")
        {
            result.numberFormat.groupSizes         = [3, 2]
            result.numberFormat.groupSizeCount     = 2
            result.currencyFormat.symbol           = "\u20B9"
            result.dateTimeFormat.shortDatePattern = "dd/MM/yyyy"
            result.dateTimeFormat.dateOrder        = .DayMonthYear
        }
        else if result.isLanguage("tr")
        {
            result.numberFormat.decimalSeparator  = ','
            result.numberFormat.groupSeparator    = '.'
            result.currencyFormat.symbol          = "\u20BA"
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace

            with result.dateTimeFormat
            {
                .monthNames = [
                    "Ocak", "\u015Eubat", "Mart",
                    "Nisan", "May\u0131s", "Haziran",
                    "Temmuz", "A\u011Fustos", "Eyl\u00FCl",
                    "Ekim", "Kas\u0131m", "Aral\u0131k"]
                .dayNames = ["Pazar", "Pazartesi", "Sal\u0131", "\u00C7ar\u015Famba", "Per\u015Fembe", "Cuma", "Cumartesi"]

                .useDayFirst24Hour("d MMMM yyyy dddd", '.')
            }
        }
        else if result.isLanguage("ru") or result.isLanguage("pl") or result.isLanguage("cs")
        {
            result.numberFormat.decimalSeparator = ','
            result.numberFormat.groupSeparator   = 0x00A0

            let longDatePattern = result.dateTimeFormat.longDatePattern
            result.dateTimeFormat.useDayFirst24Hour(longDatePattern, '.')
        }
        else if result.isLanguage("ja")
        {
            result.currencyFormat.symbol        = "\u00A5"
            result.currencyFormat.decimalDigits = 0

            with result.dateTimeFormat
            {
                .shortDatePattern = "yyyy/MM/dd"
                .longDatePattern  = "yyyy\u5E74M\u6708d\u65E5dddd"
                .shortTimePattern = "H:mm"
                .longTimePattern  = "H:mm:ss"
                .dateOrder        = .YearMonthDay
                .uses24Hour       = true
            }
        }
        else if result.isLanguage("ar")
        {
            result.currencyFormat.symbol = "\u062C.\u0645."
            result.currencyFormat.positivePattern = .SymbolAfterWithSpace

            let longDatePattern = result.dateTimeFormat.longDatePattern
            result.dateTimeFormat.useDayFirst24Hour(longDatePattern)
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

        if .isLanguage("pl")
        {
            if not integral
            {
                return .Many
            }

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

        if .isLanguage("fr") and integer <= 1
        {
            return .One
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
        else if .isLanguage("fr") and value == 1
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
            let letters = (german ? germanLetters(c) : swedish ? swedishLetters(c) : null) orelse baseLetter(c)
            if letters.count
            {
                result.append(letters)
            }
            else
            {
                result.append(c)
            }
        }

        return result
    }

    // Returns the letters a German phonebook files `c` under, or null when it has no rule of its own.
    private func germanLetters(c: rune)->maybe string
    {
        switch c
        {
        case 0x00E4, 0x00C4: return "ae"
        case 0x00F6, 0x00D6: return "oe"
        case 0x00FC, 0x00DC: return "ue"
        case 0x00DF:         return "ss"
        default:             return null
        }
    }

    // Returns the key of a Swedish letter that sorts after `z`, or null for any other one.
    private func swedishLetters(c: rune)->maybe string
    {
        switch c
        {
        case 0x00E5, 0x00C5: return "{a"
        case 0x00E4, 0x00C4: return "{b"
        case 0x00F6, 0x00D6: return "{c"
        default: return null
        }
    }

    // Returns the unaccented form of a Latin-1 letter, or an empty string when it has none.
    private func baseLetter(c: rune)->string
    {
        switch c
        {
        case 0x00E0 to 0x00E5, 0x00C0 to 0x00C5: return "a"
        case 0x00E7, 0x00C7:                     return "c"
        case 0x00E8 to 0x00EB, 0x00C8 to 0x00CB: return "e"
        case 0x00EC to 0x00EF, 0x00CC to 0x00CF: return "i"
        case 0x00F1, 0x00D1:                     return "n"
        case 0x00F2 to 0x00F6, 0x00D2 to 0x00D6: return "o"
        case 0x00F9 to 0x00FC, 0x00D9 to 0x00DC: return "u"
        default: return ""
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

var g_CultureInfo: CultureInfo
var g_CultureInfoInitialized: bool

// Returns the mutable process-wide culture settings, initialized to `en-US` on first use.
public func currentCulture()->*CultureInfo
{
    if not g_CultureInfoInitialized
    {
        g_CultureInfo = #nodrop CultureInfo.fromName("en-US")
        g_CultureInfoInitialized = true
    }

    return ref g_CultureInfo
}
