#global internal
#global namespace Viewers.Ods

using Core

private struct Section
{
    condition: String
    target:    String
}

// The style being read: its Excel-equivalent code grows as the child elements arrive.
private struct Pending
{
    name:      String
    code:      String
    language:  String
    sections:  Array!{Section}
    valid:     bool
    percent:   bool
    elapsed:   bool
    elapsedUsed: bool
    textual:   bool
    inText:    bool
    blank:     String
    text:      String
    country:   String
    currency:  String
}

// Calc number styles translated to the number-format codes the shared XLSX engine renders.
// A name without an entry, or with an empty code, has no supported translation.
struct DataStyles
{
    codes: HashTable!{String, String}
}

private func attributeCount(token: *const Package.Token, name: string, fallback: u64)->u64
{
    let value = token.attribute(name)
    if not value
    {
        return fallback
    }

    return catch StrConv.toU64(value) orelse fallback
}

// The symbol Calc shows for an empty `number:currency-symbol`: the currency of its language and country.
private func localeCurrency(language, country: string)->string
{
    if country == "US" or country == "CA" or country == "AU" or country == "MX" or country == "NZ"
    {
        return "$"
    }

    if country == "GB"
    {
        return "£"
    }

    if country == "JP" or country == "CN"
    {
        return "¥"
    }

    if country == "IN"
    {
        return "₹"
    }

    if country == "KR"
    {
        return "₩"
    }

    if country == "BR"
    {
        return "R$"
    }

    if country == "CH"
    {
        return "CHF"
    }

    if country == "SE" or country == "NO" or country == "DK"
    {
        return "kr"
    }

    if country.count
    {
        return "€"
    }

    return language == "en" or language == "" ? "$" : "€"
}

// Quotes literal text so that format letters and digits keep their plain meaning.
private func literal(text: string)->String
{
    var result: #returntype
    if text.count
    {
        result += "\""
        result += text
        result += "\""
    }

    return result
}

// Days from 1970-01-01 of a proleptic Gregorian date.
private func civilDays(year: s64, month, day: u64)->s64
{
    let shifted = month <= 2 ? year - 1 : year
    let era     = (shifted >= 0 ? shifted : shifted - 399) / 400
    let yoe     = cast(u64, shifted - era * 400)
    let doy     = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    let doe     = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + cast(s64, doe) - 719468
}

// Converts the ISO 8601 date or duration of a cell into the day number the XLSX engine formats, or an empty string.
func spreadsheetSerial(kind, value: string)->String
{
    if kind == "float" or kind == "percentage" or kind == "currency"
    {
        return String.from(value)
    }

    if kind == "date"
    {
        // YYYY-MM-DD with an optional Thh:mm:ss[.fff] time.
        if value.count < 10 or value[4] != '-'_u8 or value[7] != '-'_u8
        {
            return {}
        }

        let year  = catch StrConv.toS64(value[0 until 4]) orelse Swag.S64.Max
        let month = catch StrConv.toU64(value[5 until 7]) orelse 0
        let day   = catch StrConv.toU64(value[8 until 10]) orelse 0
        if year == Swag.S64.Max or month < 1 or month > 12 or day < 1 or day > 31
        {
            return {}
        }

        var seconds: f64
        if value.count > 10
        {
            if value[10] != 'T'_u8 or value.count < 19 or value[13] != ':'_u8 or value[16] != ':'_u8
            {
                return {}
            }

            let hours   = catch StrConv.toU64(value[11 until 13]) orelse Swag.U64.Max
            let minutes = catch StrConv.toU64(value[14 until 16]) orelse Swag.U64.Max
            let whole   = catch StrConv.toF64(value[17 to]) orelse Swag.F64.NaN
            if hours > 23 or minutes > 59 or not Math.isFinite(whole)
            {
                return {}
            }

            seconds = cast(f64, hours * 3600 + minutes * 60) + whole
        }

        let days = civilDays(year, month, day) - civilDays(1899, 12, 30)
        return Xlsx.generalNumber(cast(f64, days) + seconds / 86400, 17)
    }

    if kind == "time"
    {
        // PnDTnHnMnS durations; every field is optional.
        if value.count < 3 or value[0] != 'P'_u8
        {
            return {}
        }

        var total:   f64
        var number: f64
        var start  = 1_u64
        var inTime = false
        for at in 1 until value.count
        {
            let byte = value[at]
            if byte == 'T'_u8
            {
                inTime = true
                start  = at + 1
                continue
            }

            if (byte >= '0'_u8 and byte <= '9'_u8) or byte == '.'_u8
            {
                continue
            }

            number = catch StrConv.toF64(value[start until at]) orelse Swag.F64.NaN
            if not Math.isFinite(number)
            {
                return {}
            }

            switch byte
            {
            case 'D'_u8: total += number * 86400
            case 'H'_u8: total += number * 3600
            case 'M'_u8: total += inTime ? number * 60 : 0
            case 'S'_u8: total += number
            default:     return {}
            }

            start = at + 1
        }

        return Xlsx.generalNumber(total / 86400, 17)
    }

    return {}
}

private func zeros(count: u64, filler: string)->String
{
    var result: #returntype
    for count
    {
        result += filler
    }

    return result
}

private impl Pending
{
    mtd integerDigits(minimum: u64, grouping: bool)->String
    {
        var result: #returntype
        if grouping
        {
            switch minimum
            {
            case 0: result = "#,###"
            case 1: result = "#,##0"
            case 2: result = "#,#00"
            case 3: result = "#,000"
            default:
                result = zeros(minimum - 3, "0")
                result += ",000"
            }

            return result
        }

        return minimum ? zeros(minimum, "0") : String.from("#")
    }

    mtd fractionDigits(places, minimum: u64)->String
    {
        var result: #returntype
        if places
        {
            result += "."
            result += zeros(minimum, "0")
            result += zeros(places - minimum, "#")
        }

        return result
    }

    mtd readNumber(token: *const Package.Token)
    {
        let grouping = token.attribute("grouping") == "true"
        let minimum  = attributeCount(token, "min-integer-digits", 1)
        let general  = not token.attribute("decimal-places")
        if general and not grouping and minimum <= 1
        {
            .code += "General"
            return
        }

        let places = attributeCount(token, "decimal-places", 3)
        let lowest = Math.min(attributeCount(token, "min-decimal-places", places), places)
        .code += .integerDigits(minimum, grouping)
        if general
        {
            .code += ".###############"
        }
        else
        {
            .code += .fractionDigits(places, lowest)
        }

        let factor = token.attribute("display-factor") orelse "1"
        if factor == "1000"
        {
            .code += ","
        }
        else if factor == "1000000"
        {
            .code += ",,"
        }
        else if factor != "1"
        {
            .valid = false
        }
    }

    mtd readScientific(token: *const Package.Token)
    {
        let places   = attributeCount(token, "decimal-places", 2)
        let lowest   = Math.min(attributeCount(token, "min-decimal-places", places), places)
        let exponent = Math.max(attributeCount(token, "min-exponent-digits", 2), 1)
        .code += zeros(Math.max(attributeCount(token, "min-integer-digits", 1), 1), "0")
        .code += .fractionDigits(places, lowest)
        .code += token.attribute("forced-exponent-sign") == "false" ? "E-" : "E+"
        .code += zeros(exponent, "0")
    }

    mtd readFraction(token: *const Package.Token)
    {
        let integer     = attributeCount(token, "min-integer-digits", 0)
        let numerator   = Math.max(attributeCount(token, "min-numerator-digits", 1), 1)
        let denominator = Math.max(attributeCount(token, "min-denominator-digits", 1), 1)
        let fixed       = token.attribute("denominator-value")
        if integer
        {
            .code += "# "
        }

        .code += zeros(numerator, "?")
        .code += "/"
        .code += fixed ? String.from(fixed) : zeros(denominator, "?")
    }

    // The first elapsed unit of a duration style, such as the hours of 27:30:15, carries the brackets.
    mtd readTime(token: *const Package.Token, letter: string)
    {
        let long = token.attribute("style") == "long"
        var unit = String.from(letter)
        if long
        {
            unit += letter
        }

        if .elapsed and not .elapsedUsed
        {
            .elapsedUsed = true
            .code += "["
            .code += unit
            .code += "]"
        }
        else
        {
            .code += unit
        }

        let places = attributeCount(token, "decimal-places", 0)
        if places and letter == "s"
        {
            .code += "."
            .code += zeros(places, "0")
        }
    }

    mtd readDate(token: *const Package.Token)
    {
        let long = token.attribute("style") == "long"
        if token.isElement("day")
        {
            .code += long ? "dd" : "d"
        }
        else if token.isElement("day-of-week")
        {
            .code += long ? "dddd" : "ddd"
        }
        else if token.isElement("month")
        {
            .textual = .textual or token.attribute("textual") == "true"
            if token.attribute("textual") == "true"
            {
                .code += long ? "mmmm" : "mmm"
            }
            else
            {
                .code += long ? "mm" : "m"
            }
        }
        else if token.isElement("year")
        {
            .code += long ? "yyyy" : "yy"
        }
        else if token.isElement("hours")
        {
            .readTime(token, "h")
        }
        else if token.isElement("minutes")
        {
            .readTime(token, "m")
        }
        else if token.isElement("seconds")
        {
            .readTime(token, "s")
        }
        else if token.isElement("am-pm")
        {
            .code += "AM/PM"
        }
        else if token.isElement("era") or token.isElement("quarter") or token.isElement("week-of-year")
        {
            .valid = false
        }
    }

    mtd addText(blank: string)
    {
        if blank.count == 1
        {
            .code += "_"
            .code += blank
            .text.clear()
            .inText = false
            return
        }

        if blank.count > 1
        {
            .valid = false
        }

        if Utf8.contains(.text, "\"")
        {
            .valid = false
        }

        if .percent
        {
            // A percent sign scales the value; the text around it stays literal.
            let text  = .text.toSlice()
            var start = 0_u64
            for byte, at in text where byte == '%'_u8
            {
                .code += literal(cast(string, text[start until at]))
                .code += "%"
                start  = at + 1
            }

            .code += literal(cast(string, text[start to ]))
        }
        else
        {
            .code += literal(.text)
        }

        .text.clear()
        .inText = false
    }
}

impl DataStyles
{
    mtd read(source: string)
    {
        var scan = Package.Scanner.create(source)
        var token: Package.Token
        var style: Pending
        var inside = false
        while scan.next(ref token)
        {
            if token.kind == .Text
            {
                if inside and style.inText and style.text.count < 256
                {
                    style.text += token.text
                }

                continue
            }

            if token.kind == .Start
            {
                if (token.isElement("number-style") or
                                             token.isElement("percentage-style") or
                                             token.isElement("currency-style") or
                                             token.isElement("date-style") or
                                             token.isElement("time-style"))
                {
                    style             = {}
                    inside            = true
                    style.valid       = true
                    style.name        = String.from(token.attribute("name") orelse "")
                    style.percent     = token.isElement("percentage-style")
                    style.elapsed     = token.attribute("truncate-on-overflow") == "false"
                    style.language    = String.from(token.attribute("language") orelse "")
                            }
                else if inside
                {
                    if token.isElement("text")
                    {
                        style.inText = true
                        style.blank  = String.from(token.attribute("blank-width-char") orelse "")
                    }
                    else if token.isElement("fill-character")
                    {
                        style.inText = true
                    }
                    else if token.isElement("number")
                    {
                        style.readNumber(ref token)
                    }
                    else if token.isElement("scientific-number")
                    {
                        style.readScientific(ref token)
                    }
                    else if token.isElement("fraction")
                    {
                        style.readFraction(ref token)
                    }
                    else if token.isElement("currency-symbol")
                    {
                        style.inText   = true
                        style.currency = String.from(token.attribute("language") orelse "")
                        style.country  = String.from(token.attribute("country") orelse "")
                    }
                    else if token.isElement("map")
                    {
                        style.sections.add(Section{String.from(token.attribute("condition") orelse ""),
                                                   String.from(token.attribute("apply-style-name") orelse "")})
                    }
                    else if token.isElement("embedded-text")
                    {
                        style.valid = false
                    }
                    else
                    {
                        style.readDate(ref token)
                    }
                }
            }

            if token.kind == .End or token.empty
            {
                if inside and token.isElement("fill-character")
                {
                    style.code += "* "
                    style.text.clear()
                    style.inText = false
                }
                else if inside and (token.isElement("text") or token.isElement("currency-symbol"))
                {
                    if token.isElement("currency-symbol") and style.text.isEmpty()
                    {
                        style.text = String.from(localeCurrency(style.currency, style.country))
                    }

                    style.addText(style.blank)
                    style.blank.clear()
                }
                else if inside and (token.isElement("number-style") or
                                                             token.isElement("percentage-style") or
                                                             token.isElement("currency-style") or
                                                             token.isElement("date-style") or
                                                             token.isElement("time-style"))
                {
                    inside = false
                    .finishStyle(ref style)
                }
            }
        }
    }

    private mtd finishStyle(style: *Pending)
    {
        var code: String
        if style.valid and style.code.count < 512
        {
            code = style.code
            if style.language == "fr"
            {
                code = Format.toString("[$-40C]%", code)
            }
            else if style.language == "de"
            {
                code = Format.toString("[$-407]%", code)
            }
            else if style.language == "es"
            {
                code = Format.toString("[$-40A]%", code)
            }
            else if style.language == "it"
            {
                code = Format.toString("[$-410]%", code)
            }
            else if style.language == "pt"
            {
                code = Format.toString("[$-816]%", code)
            }
            else if style.language == "nl"
            {
                code = Format.toString("[$-413]%", code)
            }
            else if style.textual and not style.language.isEmpty() and style.language != "en"
            {
                code.clear()
            }
        }

        // Each map becomes a conditional section ahead of the base style, as Excel orders its sections.
        if not code.isEmpty() and not style.sections.isEmpty()
        {
            var combined: String
            if style.sections.count > 2
            {
                code.clear()
            }

            for section in style.sections where not code.isEmpty()
            {
                let condition = section.condition
                var target: String
                if let entry = .codes.tryFind(section.target)
                {
                    target = entry.value
                }

                if not Utf8.startsWith(condition, "value()") or condition.count == 7 or target.isEmpty() or Utf8.contains(target, ";")
                {
                    code.clear()
                    break
                }

                combined += "["
                combined += condition[7 to]
                combined += "]"
                combined += target
                combined += ";"
            }

            if not code.isEmpty()
            {
                combined += code
                code      = #move combined
            }
        }

        if style.name.isEmpty()
        {
            return
        }

        if let entry = .codes.tryFind(style.name)
        {
            entry.value = #move code
        }
        else
        {
            .codes.add(style.name, #move code)
        }
    }

    // Returns the code of a named data style, or an empty string when it cannot be translated.
    mtd const code(name: string)->String
    {
        if let entry = .codes.tryFind(String.from(name))
        {
            return entry.value
        }

        return {}
    }
}
