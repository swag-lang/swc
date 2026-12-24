#global private

using Core, Viewers

// Reading text excludes spacing tokens, but painting keeps the supported prefix and reserves.
#test
{
    let code2    = Xlsx.NumberFormat{String.from("_(\"$\"* #,##0.00_);_(\"$\"* (#,##0.00);_(\"$\"* \"-\"??_);_(@_)")}
    let code     = Xlsx.NumberFormat{String.from("_(\"$\"* #,##0.00_);_(\"$\"* (#,##0.00)")}
    let positive = code.format("12693")
    let negative = code.format("-12693")
    Swag.require(positive.text == "$12,693.00" and positive.accounting == Xlsx.AccountingSpacing{1, '('_u8, ')'_u8})
    Swag.require(negative.text == "$(12,693.00)" and negative.accounting == Xlsx.AccountingSpacing{1, '('_u8, 0})

    // The zero section draws its dash at the right edge and reserves the authored digit positions.
    let zero = code2.format("0")
    Swag.require(zero.text == "$-" and zero.accounting == Xlsx.AccountingSpacing{1, '('_u8, ')'_u8, 2})

    let euro = Xlsx.NumberFormat{String.from("[$€-407]* #,##0.00")}.format("12")
    Swag.require(euro.text == "€12.00" and euro.accounting.split == "€".count)
    let noCurrency = Xlsx.NumberFormat{String.from("_-* #,##0.00_-;_-* -#,##0.00_-;_-* \"-\"??_-")}
    let amount     = noCurrency.format("-12.5")
    let dash       = noCurrency.format("0")
    Swag.require(amount.text == "-12.50" and amount.accounting == Xlsx.AccountingSpacing{0, '-'_u8, '-'_u8, 0, true})
    Swag.require(dash.text == "-" and dash.accounting == Xlsx.AccountingSpacing{0, '-'_u8, '-'_u8, 2, true})
    let unsupported = Xlsx.NumberFormat{String.from("\"$\"*x0.00")}.format("12")
    Swag.require(unsupported.text == "$12.00" and not unsupported.accounting.split)
}

// Common numeric formats display quantities rather than their unformatted stored scalars.
#test
{
    struct Case {code: string; stored: string; expected: string}
    let cases = [
        Case{"0.00", "12.5", "12.50"},
        Case{"#,##0.00", "1234567.895", "1,234,567.90"},
        Case{"0%", "0.255", "26%"},
        Case{"0.00%", "0.125", "12.50%"},
        Case{"\"$\"#,##0.00", "-1250.5", "-$1,250.50"},
        Case{"0.00;(0.00);\"—\"", "-12.5", "(12.50)"},
        Case{"0.00;(0.00);\"—\"", "0", "—"},
        Case{"0.00;[Red](0.00)", "-2", "(2.00)"},
        Case{"0.##", "1.5", "1.5"},
        Case{"0.##", "2", "2"},
        Case{"00000", "42", "00042"},
        Case{"0.0,,\" million\"", "1250000", "1.3 million"},
        Case{"[$€-407]#,##0.00", "2500", "€2,500.00"},
        Case{"0.00;", "-1", ""},
        Case{"[>=1000]0.0,\"k\";0.0", "1008.908", "1.0k"},
        Case{"[>=1000]0.0,\"k\";0.0", "974.679", "974.7"},
        Case{"[>=1000]0.0,\"k\";[<=-1000]0.0,\"k\";0.0", "-1500", "1.5k"},
        Case{"[>1000]0.0;[Red][<0](0.0);\"-\"", "-120", "(120.0)"},
        Case{"[>1000]0.0;[<0](0.0);\"-\"", "1000", "-"},
        Case{"[=0]0.0;[<>0]0.00", "0", "0.0"},
        Case{"[=0]0.0;[<>0]0.00", "1", "1.00"},
        Case{"[>1000]0;[<0]0", "942.139", "942.139"},
        Case{"[<=1000]0;0.0", "-120", "-120"},
        Case{"[<0]0.0", "-120", "120.0"},
        Case{"[<0]0.0", "942.139", "942.139"},
        Case{"# ?/?", "0.178947829324152", "1/6"},
        Case{"# ??/??", "0.178947829324152", "17/95"},
        Case{"# ?/8", "2.25", "2 2/8"},
        Case{"??/??", "2.25", "9/4"},
        Case{"??/??", "0", "0/1"},
        Case{"# ?/?", "-1.33333333333333", "-1 1/3"},
        Case{"# ??/??", "0.997", "1"},
        Case{"# ?/?", "1", "1"},
        Case{"##0.0E+0", "1234567", "1.2E+6"},
        Case{"##0.0E+0", "123456", "123.5E+3"},
        Case{"##0.0E+0", "0.00123456", "1.2E-3"},
        Case{"##0.0E+0", "999.96", "1.0E+3"},
        Case{"##0.0E+0", "9.996", "10.0E+0"},
        Case{"0.00E+00", "3750", "3.75E+03"},
        Case{"0.00E+00", "999.999", "1.00E+03"},
        Case{"0.00E+00", "0", "0.00E+00"},
        Case{"0.00E+00", "-0.00000123", "-1.23E-06"},
        Case{"0.0E-000", "820", "8.2E002"},
        Case{"0.0E-000", "0.00082", "8.2E-004"},
        Case{"General", "1.23E+09", "1230000000"},
        Case{"General", "74.43600000000001", "74.436"},
        Case{"GENERAL", "80.95699999999999", "80.957"},
        Case{"0.00\"%\"", "0.25", "0.25%"},
        Case{"000-00-0000", "123456789", "123-45-6789"},
        Case{"#.00", "0.5", ".50"},
        Case{"#,###", "0", ""},
        Case{"#,###", "1234", "1,234"},
        Case{"mm:ss.0", "0.0012", "01:43.7"},
        Case{"hh:mm:ss.000", "0.5000123", "12:00:01.063"},
        Case{"[$-407]d. mmmm yyyy", "45000", "15. März 2023"},
        Case{"mmmmm", "45000", "M"},
        Case{"##0.00E+0", "12345", "12.35E+3"},
        Case{"0.00E+00", "12345", "1.23E+04"},
        Case{"0.0E+0", "0.000123", "1.2E-4"}]
    for test in cases
    {
        let formatted = Xlsx.NumberFormat{String.from(test.code)}.format(test.stored)
        Swag.require(not formatted.omitted and formatted.text == test.expected)
    }
}

#test
{
    let rendered = Xlsx.formatGeneral("74.43600000000001")
    Swag.require(rendered.general and Xlsx.generalNumber(74.43600000000001, 4) == "74.44")
    Swag.require(Xlsx.generalNumber(0.0001234, 1, scientific: true) == "1E-04")
    Swag.require(Xlsx.generalNumber(-0.0) == "0")
    Swag.require(not Xlsx.formatGeneral("invalid").general)
}

// General's displayed precision leaves the workbook's stored numbers available for comparisons.
#test
{
    let source = """
                 <worksheet><sheetData>
                   <row r='5'><c r='D5'><v>74.43600000000001</v></c></row>
                   <row r='8'><c r='D8'><v>80.95699999999999</v></c></row>
                 </sheetData></worksheet>
                 """
    let path   = formattedWorkbookVariant("xl/worksheets/one.xml", "", source, replacePart: true)
    defer discard catch File.delete(path)

    let workbook = expect Xlsx.Workbook.load(path)
    let sheet    = ref workbook.sheets[0]
    let d5       = unwrap sheet.cellAt({4, 3})
    let d8       = unwrap sheet.cellAt({7, 3})
    Swag.require(d5.general and d8.general and d5.text == "74.436" and d8.text == "80.957")
    let storedD5 = expect StrConv.toF64("74.43600000000001")
    let storedD8 = expect StrConv.toF64("80.95699999999999")
    Swag.require(d5.number == storedD5 and d8.number == storedD8)
}

// Escaped separators occupy authored digit slots, including leading space and sign positions.
#test
{
    let code   = "#\\ ###\\ ###\\ ##0;\\-#\\ ###\\ ###\\ ##0;0"
    let format = Xlsx.NumberFormat{String.from(code)}
    struct Case {stored: string; expected: string}
    let cases = [
        Case{"4874.4560000000001", "  4 874"},
        Case{"487.456", "   487"},
        Case{"-4874.456", "-  4 874"},
        Case{"0", "0"},
        Case{"1234567890123", "1234 567 890 123"}]
    for test in cases
    {
        let rendered = format.format(test.stored)
        Swag.require(not rendered.omitted and rendered.text == test.expected)
    }

    let padded = Xlsx.NumberFormat{String.from("00\\-00")}
    Swag.require(padded.format("487").text == "04-87")
    let optional = Xlsx.NumberFormat{String.from("0\\-##")}
    Swag.require(optional.format("0").text == "0-" and optional.format("12").text == "0-12")
    let cents = Xlsx.NumberFormat{String.from("#\\ ##0.00")}
    Swag.require(cents.format("4874.456").text == "4 874.46")
    let rate = Xlsx.NumberFormat{String.from("##0.0;\\-##0.0;0")}
    Swag.require(rate.format("-22.159").text == "-22.2" and rate.format("0").text == "0")
}

// Excel's two date epochs and fictitious leap day preserve the spreadsheet's own date values.
#test
{
    let iso = Xlsx.NumberFormat{String.from("yyyy-mm-dd")}
    Swag.require(iso.format("0").text == "1900-01-00")
    Swag.require(iso.format("1").text == "1900-01-01")
    Swag.require(iso.format("59").text == "1900-02-28")
    Swag.require(iso.format("60").text == "1900-02-29")
    Swag.require(iso.format("61").text == "1900-03-01")
    Swag.require(iso.format("0", true).text == "1904-01-01")
    Swag.require(iso.format("1462").text == iso.format("0", true).text)
    Swag.require(iso.format("2958465").text == "9999-12-31")
    Swag.require(iso.format("2957003", true).text == "9999-12-31")
    let weekday = Xlsx.NumberFormat{String.from("dddd, d mmmm yyyy")}
    Swag.require(weekday.format("45292").text == "Monday, 1 January 2024")
    Swag.require(weekday.format("61").text == "Thursday, 1 March 1900")
    Swag.require(weekday.format("0", true).text == "Friday, 1 January 1904")
    let frenchWeekday = Xlsx.NumberFormat{String.from("[$-40C]dddd, d mmmm yyyy")}
    Swag.require(frenchWeekday.format("45292").text == "lundi, 1 janvier 2024")
    let germanWeekday = Xlsx.NumberFormat{String.from("[$-407]dddd, d mmmm yyyy")}
    Swag.require(germanWeekday.format("45292").text == "Montag, 1 Januar 2024")
    let locale   = Env.userLocaleName()
    let culture  = Globalization.CultureInfo.fromName(locale.toString())
    let expected = culture.dateTimeFormat.formatDate(Time.DateTime{year: 2024, month: 1, day: 1}, long: true)
    for code in ["[$-F800]dddd, mmmm d, yyyy", "[$-f800]yyyy-mm-dd"]
    {
        let formatted = Xlsx.NumberFormat{String.from(code)}.format("45292")
        Swag.require(not formatted.omitted and formatted.calendarDate and formatted.text == expected)
    }

    let emptyLongDate = Xlsx.NumberFormat{String.from("[$-F800]")}.format("45292")
    Swag.require(emptyLongDate.general and emptyLongDate.text == "45292")
    let shortFrench = Xlsx.NumberFormat{String.from("[$-40C]ddd d mmm")}
    Swag.require(shortFrench.format("45323").text == "jeu. 1 févr.")
    let shortGerman = Xlsx.NumberFormat{String.from("[$-407]ddd d mmm")}
    Swag.require(shortGerman.format("45352").text == "Fr 1 Mär")
    let shortWeekday = Xlsx.NumberFormat{String.from("ddd")}
    Swag.require(shortWeekday.format("45651").text == "Wed")
    let day = Xlsx.NumberFormat{String.from("d-mmm-yyyy")}.format("45292")
    Swag.require(not day.omitted and day.text == "1-Jan-2024")
}

// Time formats distinguish minute tokens from months and support elapsed hours.
#test
{
    struct Case {code: string; stored: string; expected: string}
    let cases = [
        Case{"h:mm", "0.5", "12:00"},
        Case{"h:mm:ss AM/PM", "0.75", "6:00:00 PM"},
        Case{"h:mm AM/PM", "0", "12:00 AM"},
        Case{"[h]:mm:ss", "1.5", "36:00:00"},
        Case{"mm:ss", "0.0625", "30:00"},
        Case{"yyyy-mm-dd h:mm:ss", "45292.5", "2024-01-01 12:00:00"},
        Case{"h:mm m/d/yy", "45292.5", "12:00 1/1/24"}]
    for test in cases
    {
        let formatted = Xlsx.NumberFormat{String.from(test.code)}.format(test.stored)
        Swag.require(not formatted.omitted and formatted.text == test.expected)
    }
}

// Unsupported conditions, fractions, excessive precision and damaged formats retain the raw value.
#test
{
    for code in ["[>=bad]0;0", "# ?/????", "0.0000000000000", "\"unclosed", "#0#E+0", "[$-F801]dddd", "0.0.0", "0%%", ".00", "0.#0", "#,##00"]
    {
        let formatted = Xlsx.NumberFormat{String.from(code)}.format("12.5")
        Swag.require(formatted.omitted and formatted.text == "12.5", Format.toString("format % produced %", code, formatted.text))
    }

    for value in ["not a number", "1e99", "NaN", "Infinity"]
    {
        let formatted = Xlsx.NumberFormat{String.from("0.00")}.format(value)
        Swag.require(formatted.omitted and formatted.text == value)
    }
}

// Style XFs resolve custom formats and inherited base formats without evaluating formulas.
#test
{
    let source  = """<styleSheet><numFmts><numFmt numFmtId="164" formatCode="&quot;$&quot;#,##0.00"/></numFmts>
                   <cellStyleXfs><xf numFmtId="9"/></cellStyleXfs><cellXfs><xf numFmtId="0"/><xf numFmtId="164"/>
                   <xf numFmtId="0" xfId="0" applyNumberFormat="0"/></cellXfs></styleSheet>"""
    let formats = expect Xlsx.CellFormats.parse(source)
    Swag.require((expect formats.format("12.5", 0)).text == "12.5")
    Swag.require((expect formats.format("12.5", 1)).text == "$12.50")
    Swag.require((expect formats.format("0.25", 2)).text == "25%")
    var error: Swag.Error
    discard catch formats.format("12.5", 99) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Styles resolve through workbook relationships, including cached formulas and formatted dates.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/formats.xlsx"))
    Swag.require(workbook.sheets.count == 2 and workbook.omittedFormats == 0)
    for displayed in ["$1,250.50", "12.50%", "(45.70)", "12,345", "00042", "1/1/24", "2026-11-15", "36:00:00", "12:00:00", "75.00%"]
    {
        Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), displayed) or Utf8.contains(workbook.sheets[1].readingHtml(), displayed))
    }

    Swag.require(not Utf8.contains(workbook.sheets[0].readingHtml(), "=3/4"))
}

// Real producer number formats turn budget amounts and calculated percentages into readable values.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/monthly-budget.xlsx"))
    Swag.require(workbook.omittedFormats == 0)
    for displayed in ["$2,500.00", "$1,414", "62%"]
    {
        Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), displayed))
    }
}

// Unsupported numeric display codes leave the stored value intact and name the limitation.
#test
{
    let path = formattedWorkbookVariant("xl/styles/book.xml", "&quot;$&quot;#,##0.00", "# ?/????")
    defer discard catch File.delete(path)
    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.omittedFormats == 1)
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), "1250.5"))
    Swag.require(Utf8.contains(workbook.sheets[0].readingHtml(), Xlsx.texts().ui_FormatNotice))
    Swag.require(Utf8.contains(workbook.details(), "1 number formats not shown"))
}

// The workbook's 1904 date-system flag changes dates without changing stored values or formulas.
#test
{
    let path = formattedWorkbookVariant("xl/workbook.xml", "<sheets>", "<workbookPr date1904=\"true\"/><sheets>")
    defer discard catch File.delete(path)
    let workbook = expect Xlsx.Workbook.load(path)
    Swag.require(workbook.omittedFormats == 0)
    Swag.require(Utf8.contains(workbook.sheets[1].readingHtml(), "1/2/28"))
}

// A repository-authored workbook shows the displayed text LibreOffice Calc 24.2 produces, except
// that accounting space fills and reserved digit positions are painted rather than spelled in text.
#test
{
    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("xlsx/number-display.xlsx"))
    let sheet    = ref workbook.sheets[0]
    let expected = ["$-", "$1,234.50", "-", "123-45-6789", ".50", "", "01:43.7", "12:00:01.063", "15. März 2023", "M", "12.35E+3", "1.23E+04"]
    for text, index in expected
    {
        Swag.require(sheet.cellAt({cast(u32, index), 0})!.text == text)
    }

    Swag.require(sheet.cellAt({0, 0})!.accounting == Xlsx.AccountingSpacing{1, '('_u8, ')'_u8, 2})
}
