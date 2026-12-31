#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core

// The byte offset of a space fill and the glyph advances reserved at the sides.
struct AccountingSpacing
{
    split:       u16
    leading:     u8
    trailing:    u8
    reserved:    u8
    fillAtStart: bool
}

impl AccountingSpacing
{
    mtd const hasFill()->bool => .split != 0 or .fillAtStart
}

// A stored value and whether its authored number format could be represented.
struct FormattedCell
{
    text:         String
    omitted:      bool
    calendarDate: bool
    general:      bool
    accounting:   AccountingSpacing
}

const GeneralPrecision = 15_s64

func generalNumber(value: f64, precision = GeneralPrecision, scientific = false)->String
{
    var buffer = ConcatBuffer{granularity: 32}
    let number = value == 0 ? 0.0 : value
    StrConv.Dtoa.appendInvariant(ref buffer, number, scientific ? 'E'_u8 : 'G'_u8, scientific ? precision - 1 : precision, false)
    return buffer.toString()
}

func formatGeneral(stored: string)->FormattedCell
{
    let number = catch StrConv.toF64(stored) { return FormattedCell{String.from(stored)} }
    if not Math.isFinite(number)
    {
        return FormattedCell{String.from(stored)}
    }

    return FormattedCell{text: generalNumber(number), general: true}
}

private struct FormatToken
{
    value:   u8
    literal: bool
}

private struct DecodedFormat
{
    items:           Array!{FormatToken}
    negativeSection: bool
    noMatch:         bool
    valid:           bool
    dateLocale:      string
    systemLongDate:  bool
    accounting:      AccountingSpacing
}

private enum ConditionMatch
{
    None
    Invalid
    Matched
    MatchedNegative
    Unmatched
}

private func matchCondition(option: string, value: f64)->ConditionMatch
{
    if not option.count or (option[0] != '<' and option[0] != '>' and option[0] != '=')
    {
        return .None
    }

    var length = 1_u64
    if option.count > 1 and
       ((option[0] != '=' and option[1] == '=') or (option[0] == '<' and option[1] == '>'))
    {
        length = 2
    }

    let threshold = catch StrConv.toF64(option[length to]) { return .Invalid }
    if not Math.isFinite(threshold)
    {
        return .Invalid
    }

    var matches:      bool
    var negativeOnly: bool
    switch option[0 until length]
    {
    case "<":
        matches      = value < threshold
        negativeOnly = threshold <= 0

    case "<=":
        matches      = value <= threshold
        negativeOnly = threshold < 0

    case ">":
        matches = value > threshold

    case ">=":
        matches = value >= threshold

    case "=":
        matches      = value == threshold
        negativeOnly = threshold < 0

    case "<>":
        matches = value != threshold
    }

    if not matches
    {
        return .Unmatched
    }

    return negativeOnly ? .MatchedNegative : .Matched
}

private const ShortDayNames   = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
private const ShortMonthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                 "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
private const FrenchShortDays   = ["dim.", "lun.", "mar.", "mer.", "jeu.", "ven.", "sam."]
private const FrenchShortMonths = ["janv.", "févr.", "mars", "avr.", "mai", "juin",
                                   "juil.", "août", "sept.", "oct.", "nov.", "déc."]
private const GermanShortDays   = ["So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"]
private const GermanShortMonths = ["Jan", "Feb", "Mär", "Apr", "Mai", "Jun",
                                   "Jul", "Aug", "Sep", "Okt", "Nov", "Dez"]

// Day and month names as LibreOffice Calc 24.2 shows them for the es, it, pt and nl locales.
private const SpanishShortDays      = ["dom", "lun", "mar", "mié", "jue", "vie", "sáb"]
private const SpanishShortMonths    = ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"]
private const SpanishDays           = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"]
private const SpanishMonths         = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]
private const ItalianShortDays      = ["dom", "lun", "mar", "mer", "gio", "ven", "sab"]
private const ItalianShortMonths    = ["gen", "feb", "mar", "apr", "mag", "giu", "lug", "ago", "set", "ott", "nov", "dic"]
private const ItalianDays           = ["domenica", "lunedì", "martedì", "mercoledì", "giovedì", "venerdì", "sabato"]
private const ItalianMonths         = ["gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio", "agosto", "settembre", "ottobre", "novembre", "dicembre"]
private const PortugueseShortDays   = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"]
private const PortugueseShortMonths = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"]
private const PortugueseDays        = ["domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado"]
private const PortugueseMonths      = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"]
private const DutchShortDays        = ["zo", "ma", "di", "wo", "do", "vr", "za"]
private const DutchShortMonths      = ["jan", "feb", "mrt", "apr", "mei", "jun", "jul", "aug", "sep", "okt", "nov", "dec"]
private const DutchDays             = ["zondag", "maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag"]
private const DutchMonths           = ["januari", "februari", "maart", "april", "mei", "juni", "juli", "augustus", "september", "oktober", "november", "december"]

// A bounded, declarative Excel number format. Conditions compare only numeric scalars.
struct NumberFormat
{
    code: String
}

impl NumberFormat
{
    func builtIn(id: u32)->NumberFormat
    {
        var code: string
        switch id
        {
        case 0:  code = "General"
        case 1:  code = "0"
        case 2:  code = "0.00"
        case 3:  code = "#,##0"
        case 4:  code = "#,##0.00"
        case 5:  code = "\"$\"#,##0;(\"$\"#,##0)"
        case 6:  code = "\"$\"#,##0;[Red](\"$\"#,##0)"
        case 7:  code = "\"$\"#,##0.00;(\"$\"#,##0.00)"
        case 8:  code = "\"$\"#,##0.00;[Red](\"$\"#,##0.00)"
        case 9:  code = "0%"
        case 10: code = "0.00%"
        case 11: code = "0.00E+00"
        case 12: code = "# ?/?"
        case 13: code = "# ??/??"
        case 14: code = "m/d/yy"
        case 15: code = "d-mmm-yy"
        case 16: code = "d-mmm"
        case 17: code = "mmm-yy"
        case 18: code = "h:mm AM/PM"
        case 19: code = "h:mm:ss AM/PM"
        case 20: code = "h:mm"
        case 21: code = "h:mm:ss"
        case 22: code = "m/d/yy h:mm"
        case 37: code = "#,##0;(#,##0)"
        case 38: code = "#,##0;[Red](#,##0)"
        case 39: code = "#,##0.00;(#,##0.00)"
        case 40: code = "#,##0.00;[Red](#,##0.00)"
        case 45: code = "mm:ss"
        case 46: code = "[h]:mm:ss"
        case 48: code = "##0.0E+0"
        case 49: code = "@"
        default: return {}
        }

        return NumberFormat{String.from(code)}
    }

    // Splits only unquoted sections, then decodes literal and display-only format tokens.
    private mtd const tokens(number: f64)->DecodedFormat
    {
        var result  = DecodedFormat{dateLocale: ""}
        let source  = .code.toString()
        var sections: Array!{string}
        var quoted  = false
        var escaped = false
        var start   = 0_u64
        for value, index in source
        {
            if escaped
            {
                escaped = false
                continue
            }

            if value == '\\'_u8
            {
                escaped = true
                continue
            }

            if value == '"'_u8
            {
                quoted = not quoted
            }

            if value == ';'_u8 and not quoted
            {
                sections.add(source[start until index])
                start = index + 1
            }
        }

        sections.add(source[start to])
        if quoted or escaped or sections.count > 4
        {
            return result
        }

        var conditions: [3] ConditionMatch
        let numericSections = Math.min(sections.count, 3)
        for index in numericSections
        {
            let candidate = sections[index]
            var at        = 0_u64
            while at < candidate.count and candidate[at] == '['
            {
                let end = Utf8.indexOf(candidate[at to], ']'_rune)
                if end == Swag.U64.Max
                {
                    return result
                }

                let comparison = matchCondition(candidate[at + 1 until at + end], number)
                if comparison != .None
                {
                    if comparison == .Invalid or conditions[index] != .None or index == 2
                    {
                        return result
                    }

                    conditions[index] = comparison
                }

                at += end + 1
            }
        }

        var section = 0_u64
        if conditions[0] != .None
        {
            while section < numericSections and conditions[section] == .Unmatched
            {
                section += 1
            }

            if section == numericSections
            {
                result.noMatch = true
                return result
            }

            result.negativeSection = conditions[section] == .MatchedNegative or conditions[section] == .None
        }
        else if conditions[1] != .None
        {
            return result
        }
        else if number < 0 and sections.count >= 2
        {
            section = 1
            result.negativeSection = true
        }
        else if number == 0 and sections.count >= 3
        {
            section = 2
        }

        let selected  = sections[section]
        var at        = 0_u64
        var supported = true
        quoted = false
        while at < selected.count
        {
            let value = selected[at]
            at += 1
            if value == '"'_u8
            {
                quoted = not quoted
                continue
            }

            if quoted
            {
                result.items.add(FormatToken{value, true})
                continue
            }

            if value == '\\'_u8
            {
                if at >= selected.count
                {
                    return result
                }

                result.items.add(FormatToken{selected[at], true})
                at += 1
            }
            else if value == '_'_u8 or value == '*'_u8
            {
                if at >= selected.count
                {
                    return result
                }

                let {c, eat} = Utf8.decodeRune(selected[at to])
                if not eat
                {
                    return result
                }

                at += eat

                // Keep one space fill and optional single glyph reserves at the edges.
                if value == '*'_u8
                {
                    if c != ' '_rune or
                       result.accounting.hasFill() or
                       result.items.count > Swag.U16.Max
                    {
                        supported = false
                    }
                    else
                    {
                        result.accounting.split       = cast(u16, result.items.count)
                        result.accounting.fillAtStart = result.items.isEmpty()
                    }
                }
                else if c >= ' '_rune and c < 127
                {
                    if not result.items.count and
                       not result.accounting.leading and
                       not result.accounting.hasFill()
                    {
                        result.accounting.leading = cast(u8, c)
                    }
                    else if at == selected.count
                    {
                        result.accounting.trailing = cast(u8, c)
                    }
                    else
                    {
                        supported = false
                    }
                }
                else
                {
                    supported = false
                }
            }
            else if value == '['_u8
            {
                let end = Utf8.indexOf(selected[at to], ']'_rune)
                if end == Swag.U64.Max
                {
                    return result
                }

                let option = selected[at until at + end]
                at += end + 1
                if option == "h" or
                   option == "hh" or
                   option == "m" or
                   option == "mm" or
                   option == "s" or
                   option == "ss"
                {
                    result.items.add(FormatToken{'['_u8})
                    for byte in option
                    {
                        result.items.add(FormatToken{byte})
                    }

                    result.items.add(FormatToken{']'_u8})
                }
                else if Utf8.startsWith(option, "$")
                {
                    let dash   = Utf8.indexOf(option, '-'_rune)
                    let symbol = dash == Swag.U64.Max ? option[1 to] : option[1 until dash]
                    if not symbol.count
                    {
                        switch option
                        {
                        case "$-409":            result.dateLocale = "en-US"
                        case "$-809":            result.dateLocale = "en-GB"
                        case "$-40C", "$-40c":   result.dateLocale = "fr-FR"
                        case "$-407":            result.dateLocale = "de-DE"
                        case "$-40A", "$-40a", "$-C0A", "$-c0a": result.dateLocale = "es-ES"
                        case "$-410":            result.dateLocale = "it-IT"
                        case "$-416", "$-816":   result.dateLocale = "pt-PT"
                        case "$-413":            result.dateLocale = "nl-NL"
                        case "$-F800", "$-f800": result.systemLongDate = true
                        default:                 return result
                        }
                    }

                    for byte in symbol
                    {
                        result.items.add(FormatToken{byte, true})
                    }
                }
                else if matchCondition(option, number) == .None and
                        option != "Black" and
                        option != "Blue" and
                        option != "Cyan" and
                        option != "Green" and
                        option != "Magenta" and
                        option != "Red" and
                        option != "White" and
                        option != "Yellow"
                {
                    return result
                }
            }
            else
            {
                result.items.add(FormatToken{value})
            }
        }

        if not supported
        {
            result.accounting = {}
        }

        result.valid = not quoted
        return result
    }

    mtd const format(stored: string, date1904 = false)->FormattedCell
    {
        func dateText(items: [..] const FormatToken, number: f64, date1904: bool, locale: string)->FormattedCell
        {
            var result:    #returntype = {omitted: true}
            let date = catch excelDate(number, date1904) { return result }
            var localized: Globalization.DateTimeFormatInfo
            if locale.count
            {
                localized = Globalization.CultureInfo.fromName(locale).dateTimeFormat
            }

            var shortDays   = ShortDayNames
            var shortMonths = ShortMonthNames
            switch locale
            {
            case "fr-FR":
                shortDays   = FrenchShortDays
                shortMonths = FrenchShortMonths

            case "de-DE":
                shortDays   = GermanShortDays
                shortMonths = GermanShortMonths

            case "es-ES":
                shortDays            = SpanishShortDays
                shortMonths          = SpanishShortMonths
                localized.dayNames   = SpanishDays
                localized.monthNames = SpanishMonths

            case "it-IT":
                shortDays            = ItalianShortDays
                shortMonths          = ItalianShortMonths
                localized.dayNames   = ItalianDays
                localized.monthNames = ItalianMonths

            case "pt-PT":
                shortDays            = PortugueseShortDays
                shortMonths          = PortugueseShortMonths
                localized.dayNames   = PortugueseDays
                localized.monthNames = PortugueseMonths

            case "nl-NL":
                shortDays            = DutchShortDays
                shortMonths          = DutchShortMonths
                localized.dayNames   = DutchDays
                localized.monthNames = DutchMonths
            }

            let totalSeconds = cast(u64, Math.round(number * 86400))
            var hour         = cast(u64, date.hour)
            var minute       = cast(u64, date.minute)
            var second       = cast(u64, date.second)

            // Seconds followed by a decimal point and zeros show a rounded fraction of a second.
            var fractionDigits = 0_u64
            var fractionText: String
            for token, index in items where index and not token.literal and token.value == '.'_u8
            {
                if items[index - 1].literal or items[index - 1].value != 's'_u8
                {
                    continue
                }

                var end = index + 1
                while end < items.count and not items[end].literal and items[end].value == '0'_u8
                {
                    end += 1
                }

                fractionDigits = Math.min(end - index - 1, 6)
                break
            }

            if fractionDigits
            {
                var power = 1.0_f64
                for _ in fractionDigits
                {
                    power *= 10
                }

                let daySeconds = (number - Math.floor(number)) * 86400
                let scaled     = cast(u64, Math.round(daySeconds * power))
                let whole      = scaled / cast(u64, power) % 86400
                let fraction   = scaled % cast(u64, power)
                hour   = whole / 3600
                minute = whole / 60 % 60
                second = whole % 60
                let digits = Format.toString("%", fraction)
                for _ in fractionDigits - digits.count
                {
                    fractionText += '0'
                }

                fractionText += digits
            }

            var amPm = false
            for token, index in items where not token.literal and token.value == 'A'_u8 and index + 4 < items.count
            {
                amPm = items[index + 1].value == 'M'_u8 and
                       items[index + 2].value == '/'_u8 and
                       items[index + 3].value == 'P'_u8 and
                       items[index + 4].value == 'M'_u8
            }

            var afterHour = false
            var at        = 0_u64
            while at < items.count
            {
                let token = items[at]
                if token.literal
                {
                    result.text += token.value
                    at += 1
                    continue
                }

                if token.value == 'A'_u8 and amPm and at + 4 < items.count
                {
                    result.text += hour < 12 ? "AM" : "PM"
                    at += 5
                    continue
                }

                if token.value == '['_u8
                {
                    let start = at + 1
                    at = start
                    while at < items.count and items[at].value != ']'_u8
                    {
                        at += 1
                    }

                    if at >= items.count or start == at
                    {
                        return result
                    }

                    let unit  = items[start].value
                    let value = unit == 'h'_u8 ? totalSeconds / 3600 : unit == 'm'_u8 ? totalSeconds / 60 : totalSeconds
                    result.text += Format.toString("%", value)
                    afterHour   = unit == 'h'_u8
                    at          += 1
                    continue
                }

                var end = at + 1
                while end < items.count and not items[end].literal and items[end].value == token.value
                {
                    end += 1
                }

                let count = end - at
                switch token.value
                {
                case 'y':
                    if count == 2
                    {
                        result.text += Format.toString("%{02}", date.year % 100)
                    }
                    else if count == 4
                    {
                        result.text += Format.toString("%{04}", date.year)
                    }
                    else
                    {
                        return result
                    }

                case 'd':
                    if count == 1
                    {
                        result.text += Format.toString("%", date.day)
                    }
                    else if count == 2
                    {
                        result.text += Format.toString("%{02}", date.day)
                    }
                    else if count == 3 or count == 4
                    {
                        // Excel's weekday sequence includes the fictitious leap day of 1900.
                        let epochDay = date1904 ? 5_u64 : 6_u64
                        let day      = (totalSeconds / 86400 + epochDay) % 7
                        result.text += count == 3 ? shortDays[day] : localized.dayNames[day]
                    }
                    else
                    {
                        return result
                    }

                    afterHour = false

                case 'm':
                    var isMinute = afterHour
                    if end + 1 < items.count and
                       items[end].value == ':'_u8 and
                       items[end + 1].value == 's'_u8
                    {
                        isMinute = true
                    }

                    if isMinute
                    {
                        if count == 1
                        {
                            result.text += Format.toString("%", minute)
                        }
                        else if count == 2
                        {
                            result.text += Format.toString("%{02}", minute)
                        }
                        else
                        {
                            return result
                        }
                    }
                    else if count == 1
                    {
                        result.text += Format.toString("%", date.month)
                    }
                    else if count == 2
                    {
                        result.text += Format.toString("%{02}", date.month)
                    }
                    else if count == 3
                    {
                        result.text += shortMonths[date.month - 1]
                    }
                    else if count == 4
                    {
                        result.text += localized.monthName(date.month)
                    }
                    else if count == 5
                    {
                        let name  = localized.monthName(date.month)
                        let first = Utf8.decodeRune(name)
                        result.text += name[until first.eat]
                    }
                    else
                    {
                        return result
                    }

                    afterHour = false

                case 'h':
                    let displayed = amPm ? (hour % 12 ? hour % 12 : 12) : hour
                    if count == 1
                    {
                        result.text += Format.toString("%", displayed)
                    }
                    else if count == 2
                    {
                        result.text += Format.toString("%{02}", displayed)
                    }
                    else
                    {
                        return result
                    }

                    afterHour = true

                case 's':
                    if count == 1
                    {
                        result.text += Format.toString("%", second)
                    }
                    else if count == 2
                    {
                        result.text += Format.toString("%{02}", second)
                    }
                    else
                    {
                        return result
                    }

                    afterHour = false
                    if fractionDigits
                    {
                        result.text += '.'
                        result.text += fractionText
                        end         += 1 + fractionDigits
                    }

                case '/', '-', ':', ' ', ',', '.':
                    for _ in count
                    {
                        result.text += token.value
                    }

                default:
                    return result
                }

                at = end
            }

            result.omitted      = false
            result.calendarDate = true
            return result
        }

        // Maps rounded digits to integer slots from the right, retaining authored literals.
        func applyIntegerMask(digits: string, mask: [..] const FormatToken, slots: u64)->String
        {
            let dot      = Utf8.indexOf(digits, '.'_rune)
            let wholeEnd = dot == Swag.U64.Max ? digits.count : dot
            let whole    = wholeEnd == 1 and digits[0] == '0'_u8 ? 0 : wholeEnd
            let extra    = whole > slots ? whole - slots : 0

            var result    = String.from(digits[until extra])
            var digit     = extra
            var remaining = slots
            for token in mask
            {
                if token.literal or (token.value != '0'_u8 and token.value != '#'_u8)
                {
                    result += token.value
                    continue
                }

                if whole - digit >= remaining
                {
                    result += digits[digit]
                    digit  += 1
                }
                else if token.value == '0'_u8
                {
                    result += '0'
                }

                remaining -= 1
            }

            result += digits[wholeEnd to]
            return result
        }

        if Utf8.compare(.code, "General", .Latin1NoCase) == 0 and stored.count
        {
            return formatGeneral(stored)
        }

        var result = FormattedCell{String.from(stored)}
        if .code == "@" or not stored.count
        {
            return result
        }

        result.omitted = true
        let number = catch StrConv.toF64(stored) { return result }
        if not Math.isFinite(number) or .code.isEmpty()
        {
            return result
        }

        let decoded = .tokens(number)
        if decoded.noMatch
        {
            return formatGeneral(stored)
        }

        if not decoded.valid
        {
            return result
        }

        let items = decoded.items.toSlice()
        var date  = false
        for token in items where not token.literal and
                                 (token.value == 'y'_u8 or
                                  token.value == 'm'_u8 or
                                  token.value == 'd'_u8 or
                                  token.value == 'h'_u8 or
                                  token.value == 's'_u8)
        {
            date = true
        }

        if decoded.systemLongDate
        {
            if not date
            {
                return formatGeneral(stored)
            }

            let value = catch excelDate(number, date1904) { return result }
            if not value.isValid()
            {
                return result
            }

            let locale  = Env.userLocaleName()
            let culture = Globalization.CultureInfo.fromName(locale.toString())
            return FormattedCell{text: culture.dateTimeFormat.formatDate(value, long: true), calendarDate: true}
        }

        if date
        {
            let formatted = dateText(items, number, date1904, decoded.dateLocale)
            return formatted.omitted ? result : formatted
        }

        if decoded.dateLocale.count
        {
            return result
        }

        var first   = Swag.U64.Max
        var last    = 0_u64
        var percent = 0_u32
        for token, index in items where not token.literal
        {
            if token.value == '/'_u8
            {
                let formatted = fractionFormat(items, index, number, decoded.negativeSection)
                return formatted.omitted ? result : formatted
            }

            if token.value == 'E'_u8 or token.value == 'e'_u8
            {
                let formatted = scientificFormat(items, index, number, decoded.negativeSection)
                return formatted.omitted ? result : formatted
            }

            if token.value == '%'_u8
            {
                percent += 1
            }

            if token.value == '0'_u8 or token.value == '#'_u8
            {
                if first == Swag.U64.Max
                {
                    first = index
                }

                last = index
            }
        }

        if percent > 1
        {
            return result
        }

        // An unescaped fraction, exponent or text placeholder must not masquerade as a suffix.
        for token, index in items where not token.literal and
                                        (first == Swag.U64.Max or index < first or index > last)
        {
            let value = token.value
            if value == ','_u8 and (first == Swag.U64.Max or index < first)
            {
                return result
            }

            if value < 128 and
               value != ' '_u8 and
               value != '$'_u8 and
               value != '%'_u8 and
               value != '('_u8 and
               value != ')'_u8 and
               value != '+'_u8 and
               value != '-'_u8 and
               value != ','_u8 and
               (value != '?'_u8 or first != Swag.U64.Max)
            {
                return result
            }
        }

        if first == Swag.U64.Max
        {
            // Question marks reserve a digit's width without drawing it.
            var reserved = 0_u8
            result.text.clear()
            for token in items
            {
                if not token.literal and token.value == '?'_u8
                {
                    reserved = Math.min(reserved + 1, 8)
                    continue
                }

                result.text += token.value
            }

            if decoded.accounting.hasFill()
            {
                result.accounting = decoded.accounting
                result.accounting.reserved = reserved
            }

            result.omitted = false
            return result
        }

        var decimals         = 0_u8
        var requiredDecimals = 0_u8
        var integerZeros     = 0_u32
        var integerSlots     = 0_u64
        var integerEnd       = last + 1
        var fractional       = false
        var grouped          = false
        var masked           = false
        for index in first until last + 1
        {
            let token = items[index]
            if token.literal
            {
                if fractional
                {
                    return result
                }

                masked = true
                continue
            }

            switch token.value
            {
            case '.':
                if fractional
                {
                    return result
                }

                fractional = true
                integerEnd = index

            case ',':
                if fractional
                {
                    return result
                }

                grouped = true

            case '0', '#':
                if fractional
                {
                    decimals += 1
                    if token.value == '0'_u8
                    {
                        if requiredDecimals + 1 != decimals
                        {
                            return result
                        }

                        requiredDecimals += 1
                    }

                    if decimals > 12
                    {
                        return result
                    }
                }
                else
                {
                    integerSlots += 1
                    if token.value == '0'_u8
                    {
                        integerZeros += 1
                    }
                }

            case '-', ' ', '(', ')', '+':

                // Unquoted separators between digit slots belong to a digit mask.
                if fractional
                {
                    return result
                }

                masked = true

            default:
                return result
            }
        }

        if not integerSlots or
           integerZeros >= 32 or
           (grouped and (integerZeros > 1 or masked)) or
           (masked and not integerZeros)
        {
            return result
        }

        var magnitude   = Math.abs(number) * (percent ? 100.0_f64 : 1.0_f64)
        var suffixStart = last + 1

        // Trailing commas scale thousands; interior commas group digits.
        while suffixStart < items.count and
              not items[suffixStart].literal and
              items[suffixStart].value == ','_u8
        {
            magnitude   /= 1000
            suffixStart += 1
        }

        var scale = 1.0_f64
        for _ in decimals
        {
            scale *= 10
        }

        if magnitude > 1.0e18 / scale
        {
            return result
        }

        let info: Globalization.NumberFormatInfo
        var digits = info.format(magnitude, decimals, grouped)
        if decimals > requiredDecimals
        {
            var end      = digits.count
            var optional = decimals - requiredDecimals
            while optional and end and digits[end - 1] == '0'_u8
            {
                end      -= 1
                optional -= 1
            }

            if end and digits[end - 1] == '.'_u8
            {
                end -= 1
            }

            digits.removeBack(digits.count - end)
        }

        if not integerZeros and digits[0] == '0'_u8 and (digits.count == 1 or digits[1] == '.'_u8)
        {
            digits = digits.count > 1 ? String.from(digits[1 to]) : String{}
        }

        if masked
        {
            digits = applyIntegerMask(digits, items[first until integerEnd], integerSlots)
        }
        else if not grouped and integerZeros > 1
        {
            let dot   = Utf8.indexOf(digits, '.'_rune)
            let whole = dot == Swag.U64.Max ? digits.count : dot
            if whole < integerZeros
            {
                var padded: String
                for _ in integerZeros - whole
                {
                    padded += '0'_u8
                }

                padded += digits
                digits = #move padded
            }
        }

        result.text.clear()
        if number < 0 and not decoded.negativeSection
        {
            result.text += '-'
        }

        for index in 0 until first
        {
            result.text += items[index].value
        }

        result.text += digits
        for index in suffixStart until items.count
        {
            result.text += items[index].value
        }

        // The text before the separator still corresponds byte for byte to the authored affix.
        if decoded.accounting.hasFill() and
           decoded.accounting.split <= first and
           (number >= 0 or decoded.negativeSection or decoded.accounting.fillAtStart)
        {
            result.accounting = decoded.accounting
        }

        result.omitted = false
        return result
    }
}

// Decode Excel serials consistently for display and date filters.
func excelDate(number: f64, date1904: bool)->Time.DateTime fail
{
    let maximum = date1904 ? 2_957_003.0 : 2_958_465.0
    if not Math.isFinite(number) or number < 0 or number >= maximum + 1
    {
        fail Errors.InvalidFormatError{}
    }

    let totalSeconds = cast(u64, Math.round(number * 86400))
    let days         = totalSeconds / 86400
    if days > cast(u64, maximum)
    {
        fail Errors.InvalidFormatError{}
    }

    let seconds = totalSeconds % 86400
    var date: Time.DateTime
    if not date1904 and days == 0
    {
        // Excel formats serial zero as day zero of January 1900.
        date = Time.DateTime{year: 1900, month: 1, day: 0}
    }
    else if not date1904 and days == 60
    {
        // Excel intentionally retains Lotus's non-existent 1900 leap day.
        date = Time.DateTime{year: 1900, month: 2, day: 29}
    }
    else
    {
        let epoch    = Time.Timestamp.fromDateTime(date1904 ? Time.DateTime{year: 1904, month: 1, day: 1} : Time.DateTime{year: 1899, month: 12, day: 31})
        let realDays = not date1904 and days > 60 ? days - 1 : days
        date = Time.Timestamp.fromTicks(epoch.ticks + realDays * Time.TicksPerDay).toDateTime()
    }

    date.hour   = cast(u16, seconds / 3600)
    date.minute = cast(u16, seconds / 60 % 60)
    date.second = cast(u16, seconds % 60)
    return date
}

// Optional leading digit slots set the exponent step, as in ##0.0E+0.
private func scientificFormat(items: [..] const FormatToken, marker: u64, number: f64, negativeSection: bool)->FormattedCell
{
    let failed: FormattedCell = {omitted: true}
    if not marker or marker + 2 >= items.count or items[marker + 1].literal
    {
        return failed
    }

    let sign = items[marker + 1].value
    if sign != '+'_u8 and sign != '-'_u8
    {
        return failed
    }

    var slots = 0_u64
    while slots < marker and not items[slots].literal and items[slots].value == '#'_u8
    {
        slots += 1
    }

    if slots >= marker or items[slots].literal or items[slots].value != '0'_u8
    {
        return failed
    }

    slots += 1
    if slots > 15
    {
        return failed
    }

    var decimals = 0_s64
    if marker > slots
    {
        if marker <= slots + 1 or marker > 17 or items[slots].literal or items[slots].value != '.'_u8
        {
            return failed
        }

        for token in items[slots + 1 until marker]
        {
            if token.literal or token.value != '0'_u8
            {
                return failed
            }

            decimals += 1
        }
    }

    let places = items.count - marker - 2
    if places > 32
    {
        return failed
    }

    for token in items[marker + 2 to]
    {
        if token.literal or token.value != '0'_u8
        {
            return failed
        }
    }

    let magnitude = Math.abs(number)
    let step      = cast(s64, slots)
    var shift     = 0_s64
    if slots > 1 and magnitude > 0
    {
        // Obtain the decimal exponent even for subnormals, without scaling the input by a power of ten.
        let precise = generalNumber(magnitude, 17, scientific: true)
        let split   = Utf8.indexOf(precise.toString(), 'E'_rune)
        let power   = catch StrConv.toS64(precise.toString()[split + 1 to]) { return failed }
        shift = (power % step + step) % step
    }

    // Excel keeps fifteen significant digits and then rounds halves away from zero in decimal.
    let wanted = cast(u64, decimals + shift + 1)
    var digits = String.from("0")
    var power  = 0_s64
    if magnitude > 0
    {
        let precise  = generalNumber(magnitude, 15, scientific: true)
        let exponent = Utf8.indexOf(precise.toString(), 'E'_rune)
        if exponent == Swag.U64.Max
        {
            return failed
        }

        power = catch StrConv.toS64(precise.toString()[exponent + 1 to]) { return failed }
        digits.clear()
        for byte in precise.toString()[until exponent] where byte != '.'_u8
        {
            digits += byte
        }
    }

    while digits.count <= wanted
    {
        digits += '0'
    }

    let roundUp = digits[wanted] >= '5'_u8
    digits.removeBack(digits.count - wanted)
    if roundUp
    {
        var at = wanted
        while at
        {
            at -= 1
            if digits[at] != '9'_u8
            {
                digits[at] += 1
                break
            }

            digits[at] = '0'_u8
            if not at
            {
                // Rounding carried into a new leading digit.
                digits[0] = '1'_u8
                power     += 1
            }
        }
    }

    // Rounding can carry into the next exponent group.
    let leading         = (power % step + step) % step + 1
    let normalizedPower = power - leading + 1
    var text            = String.from(number < 0 and not negativeSection ? "-" : "")
    for index in 0 until cast(u64, leading + decimals)
    {
        if index == cast(u64, leading)
        {
            text += '.'
        }

        text += index < digits.count ? digits[index] : '0'_u8
    }

    text += items[marker].value
    if normalizedPower < 0 or sign == '+'_u8
    {
        text += normalizedPower < 0 ? '-'_u8 : '+'_u8
    }

    let powerText = Format.toString("%", Math.abs(normalizedPower))
    if powerText.count < places
    {
        for _ in places - powerText.count
        {
            text += '0'
        }
    }

    text += powerText
    return {text: #move text}
}

// Continued fractions give the closest approximation without scanning every denominator.
private func nearestFraction(value: f64, limit: u64)->struct {numerator: u64, denominator: u64}
{
    var p0        = 0_u64
    var q0        = 1_u64
    var p1        = 1_u64
    var q1        = 0_u64
    var remainder = value
    for
    {
        let digit = Math.floor(remainder)
        if q1 and digit > cast(f64, (limit - q0) / q1)
        {
            break
        }

        let integral = cast(u64, digit)
        let p2       = p0 + integral * p1
        let q2       = q0 + integral * q1
        p0        = p1
        q0        = q1
        p1        = p2
        q1        = q2
        remainder -= digit
        if remainder == 0
        {
            return {p1, q1}
        }

        remainder = 1 / remainder
    }

    let multiples       = (limit - q0) / q1
    let edgeNumerator   = p0 + multiples * p1
    let edgeDenominator = q0 + multiples * q1
    let edge            = cast(f64, edgeNumerator) / cast(f64, edgeDenominator)
    let convergent      = cast(f64, p1) / cast(f64, q1)
    if Math.abs(edge - value) < Math.abs(convergent - value)
    {
        return {edgeNumerator, edgeDenominator}
    }

    return {p1, q1}
}

// Formats mixed and improper fractions using question-mark slots or a fixed denominator.
private func fractionFormat(items: [..] const FormatToken, slash: u64, number: f64, negativeSection: bool)->FormattedCell
{
    let failed: FormattedCell = {omitted: true}
    let magnitude = Math.abs(number)
    if not slash or slash + 1 >= items.count or magnitude >= 1.0e15
    {
        return failed
    }

    let mixed = slash > 2 and
                not items[0].literal and
                not items[1].literal and
                (items[0].value == '#'_u8 or items[0].value == '0'_u8) and
                items[1].value == ' '_u8
    let numeratorStart = mixed ? 2_u64 : 0_u64
    for token in items[numeratorStart until slash]
    {
        if token.literal or token.value != '?'_u8
        {
            return failed
        }
    }

    let denominatorSlots = items[slash + 1 to]
    let fixed = denominatorSlots[0].value != '?'_u8
    var bound = 0_u64
    if denominatorSlots.count > (fixed ? 4 : 3)
    {
        return failed
    }

    for token in denominatorSlots
    {
        if token.literal
        {
            return failed
        }

        let digit = token.value
        if fixed
        {
            if digit < '0'_u8 or digit > '9'_u8
            {
                return failed
            }

            bound = bound * 10 + digit - '0'_u8
        }
        else
        {
            if digit != '?'_u8
            {
                return failed
            }

            bound = bound * 10 + 9
        }
    }

    if not bound
    {
        return failed
    }

    var whole       = cast(u64, Math.floor(magnitude))
    let decimal     = magnitude - cast(f64, whole)
    let approximate = fixed ? {numerator: cast(u64, Math.round(decimal * cast(f64, bound))), denominator: bound} : nearestFraction(decimal, bound)
    let denominator = approximate.denominator
    var numerator   = approximate.numerator
    if mixed and numerator == denominator
    {
        whole     += 1
        numerator = 0
    }

    if not mixed
    {
        numerator += whole * denominator
    }

    var text = String.from(number < 0 and not negativeSection and (whole or numerator) ? "-" : "")
    if mixed and (whole or not numerator or items[0].value == '0'_u8)
    {
        text += Format.toString("%", whole)
        if numerator
        {
            text += ' '
        }
    }

    if not mixed or numerator
    {
        text += Format.toString("%/%", numerator, denominator)
    }

    return {text: #move text}
}
