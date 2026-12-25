#global private

using Core, Viewers

private struct Case
{
    label:    string
    expected: string
}

// Calc 24.2 displayed text (CSV export as shown) for number styles whose cached display strings are absent.
// Three rows follow Excel where Calc differs: -0.004 keeps its sign as 0.00 does in Excel, and the fractions omit Calc's space padding.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/number-styles.ods"))
    let sheet    = ref workbook.sheets[0]
    let cases: [..] const Case = [
        Case{"F1", "12.50"},
        Case{"F2", "1235"},
        Case{"F3", "1,234,567.89"},
        Case{"F4", "-9,876,543"},
        Case{"F5", "0003.142"},
        Case{"F6", "42"},
        Case{"F7", "7.3 kg"},
        Case{"F8", "Qty 15"},
        Case{"F9", "123.5 k"},
        Case{"F10", "-0.00"},
        Case{"F11", "-1,234.50"},
        Case{"P1", "13%"},
        Case{"P2", "12.35%"},
        Case{"P3", "-22.5%"},
        Case{"P4", "150%"},
        Case{"S1", "1.23E+04"},
        Case{"S2", "1.230E-004"},
        Case{"S3", "-9.9E+4"},
        Case{"R1", "3 3/4"},
        Case{"R2", "1/3"},
        Case{"R3", "2 1/2"},
        Case{"R4", "1 5/16"},
        Case{"R5", "-1 1/2"},
        Case{"C1", "$1,234.50"},
        Case{"C2", "1,234.50 €"},
        Case{"C3", "-£1,235"},
        Case{"C4", "CHF 100.00"},
        Case{"D1", "2026-05-18"},
        Case{"D2", "8/5/26"},
        Case{"D3", "Monday, May 18, 2026"},
        Case{"D4", "03 Dec 2026"},
        Case{"D5", "Fri 02.01"},
        Case{"D6", "2026-05-18 14:30:45"},
        Case{"D7", "February 1999"},
        Case{"D8", "18/5/2026 6:05 PM"},
        Case{"D9", "5/26"},
        Case{"T1", "14:30"},
        Case{"T2", "6:00 PM"},
        Case{"T3", "18:01:43"},
        Case{"T4", "01:02:03.46"},
        Case{"T5", "12:15 AM"},
        Case{"T6", "27:30:15"},
        Case{"T7", "100:05"},
        Case{"T8", "165 min"},
        Case{"T9", "00:00:00"},
        Case{"B1", "TRUE"},
        Case{"MC", "-2.5 neg"},
        Case{"MC", "2.5 pos"},
        Case{"MZ", "(1,234)"},
        Case{"MZ", "1,234"}]
    var failures: String
    for item, index in cases
    {
        let label = unwrap sheet.cellAt({cast(u32, index), 0})
        let value = unwrap sheet.cellAt({cast(u32, index), 1})
        if label.text != item.label or value.text != item.expected
        {
            failures += Format.toString("% => [%] expected [%]\n", label.text, value.text, item.expected)
        }
    }

    Swag.require(failures.isEmpty())
}

// Day and month names for es, it, pt and nl follow Calc 24.2 (CSV export as shown), abbreviated and
// in full; the quarter, week and era variants of the same styles are not translated and stay raw.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/number-locales.ods"))
    let sheet    = ref workbook.sheets[0]
    let expected = """

        46082 | dom 1 mar 2026 | domingo 1 marzo 2026 | dom 1 mar 2026 | domenica 1 marzo 2026 | dom 1 mar 2026 | domingo 1 março 2026 | zo 1 mrt 2026 | zondag 1 maart 2026
        46083 | lun 2 mar 2026 | lunes 2 marzo 2026 | lun 2 mar 2026 | lunedì 2 marzo 2026 | seg 2 mar 2026 | segunda-feira 2 março 2026 | ma 2 mrt 2026 | maandag 2 maart 2026
        46084 | mar 3 mar 2026 | martes 3 marzo 2026 | mar 3 mar 2026 | martedì 3 marzo 2026 | ter 3 mar 2026 | terça-feira 3 março 2026 | di 3 mrt 2026 | dinsdag 3 maart 2026
        46085 | mié 4 mar 2026 | miércoles 4 marzo 2026 | mer 4 mar 2026 | mercoledì 4 marzo 2026 | qua 4 mar 2026 | quarta-feira 4 março 2026 | wo 4 mrt 2026 | woensdag 4 maart 2026
        46086 | jue 5 mar 2026 | jueves 5 marzo 2026 | gio 5 mar 2026 | giovedì 5 marzo 2026 | qui 5 mar 2026 | quinta-feira 5 março 2026 | do 5 mrt 2026 | donderdag 5 maart 2026
        46087 | vie 6 mar 2026 | viernes 6 marzo 2026 | ven 6 mar 2026 | venerdì 6 marzo 2026 | sex 6 mar 2026 | sexta-feira 6 março 2026 | vr 6 mrt 2026 | vrijdag 6 maart 2026
        46088 | sáb 7 mar 2026 | sábado 7 marzo 2026 | sab 7 mar 2026 | sabato 7 marzo 2026 | sáb 7 mar 2026 | sábado 7 março 2026 | za 7 mrt 2026 | zaterdag 7 maart 2026
        46023 | jue 1 ene 2026 | jueves 1 enero 2026 | gio 1 gen 2026 | giovedì 1 gennaio 2026 | qui 1 jan 2026 | quinta-feira 1 janeiro 2026 | do 1 jan 2026 | donderdag 1 januari 2026
        46054 | dom 1 feb 2026 | domingo 1 febrero 2026 | dom 1 feb 2026 | domenica 1 febbraio 2026 | dom 1 fev 2026 | domingo 1 fevereiro 2026 | zo 1 feb 2026 | zondag 1 februari 2026
        46082 | dom 1 mar 2026 | domingo 1 marzo 2026 | dom 1 mar 2026 | domenica 1 marzo 2026 | dom 1 mar 2026 | domingo 1 março 2026 | zo 1 mrt 2026 | zondag 1 maart 2026
        46113 | mié 1 abr 2026 | miércoles 1 abril 2026 | mer 1 apr 2026 | mercoledì 1 aprile 2026 | qua 1 abr 2026 | quarta-feira 1 abril 2026 | wo 1 apr 2026 | woensdag 1 april 2026
        46143 | vie 1 may 2026 | viernes 1 mayo 2026 | ven 1 mag 2026 | venerdì 1 maggio 2026 | sex 1 mai 2026 | sexta-feira 1 maio 2026 | vr 1 mei 2026 | vrijdag 1 mei 2026
        46174 | lun 1 jun 2026 | lunes 1 junio 2026 | lun 1 giu 2026 | lunedì 1 giugno 2026 | seg 1 jun 2026 | segunda-feira 1 junho 2026 | ma 1 jun 2026 | maandag 1 juni 2026
        46204 | mié 1 jul 2026 | miércoles 1 julio 2026 | mer 1 lug 2026 | mercoledì 1 luglio 2026 | qua 1 jul 2026 | quarta-feira 1 julho 2026 | wo 1 jul 2026 | woensdag 1 juli 2026
        46235 | sáb 1 ago 2026 | sábado 1 agosto 2026 | sab 1 ago 2026 | sabato 1 agosto 2026 | sáb 1 ago 2026 | sábado 1 agosto 2026 | za 1 aug 2026 | zaterdag 1 augustus 2026
        46266 | mar 1 sep 2026 | martes 1 septiembre 2026 | mar 1 set 2026 | martedì 1 settembre 2026 | ter 1 set 2026 | terça-feira 1 setembro 2026 | di 1 sep 2026 | dinsdag 1 september 2026
        46296 | jue 1 oct 2026 | jueves 1 octubre 2026 | gio 1 ott 2026 | giovedì 1 ottobre 2026 | qui 1 out 2026 | quinta-feira 1 outubro 2026 | do 1 okt 2026 | donderdag 1 oktober 2026
        46327 | dom 1 nov 2026 | domingo 1 noviembre 2026 | dom 1 nov 2026 | domenica 1 novembre 2026 | dom 1 nov 2026 | domingo 1 novembro 2026 | zo 1 nov 2026 | zondag 1 november 2026
        46357 | mar 1 dic 2026 | martes 1 diciembre 2026 | mar 1 dic 2026 | martedì 1 dicembre 2026 | ter 1 dez 2026 | terça-feira 1 dezembro 2026 | di 1 dec 2026 | dinsdag 1 december 2026

        """

    // The serial value, then the abbreviated and full style of each language; the quarter columns are skipped.
    let shown:    [9] u32 = [0, 1, 2, 4, 5, 7, 8, 10, 11]
    var failures: String
    var row = 0_u32
    for line in Tokenize.splitLines(expected)
    {
        let trimmed = Latin1.trim(line)
        if not trimmed.count
        {
            continue
        }

        var index = 0_u64
        for part in Tokenize.split(trimmed, " | ")
        {
            let column = shown[index]
            let cell   = unwrap sheet.cellAt({row, column})
            if cell.text != part
            {
                failures += Format.toString("%:% => [%] expected [%]\n", row, column, cell.text, part)
            }

            index += 1
        }

        row += 1
    }

    Swag.require(row == 19 and failures.isEmpty(), failures.toString())

    // Each quarter style stays unformatted and is reported as omitted.
    Swag.require(workbook.omittedFormats == 19 * 4)
}

// Calc reads an empty currency symbol as the currency of the style's own language and country.
#test
{
    let styles = """<styles><currency-style name="N1"><currency-symbol language="en" country="US"/><number decimal-places="0" grouping="true"/></currency-style><currency-style name="N2"><number decimal-places="2"/><text> </text><currency-symbol language="fr" country="FR"/></currency-style><currency-style name="N3"><currency-symbol language="en" country="GB">GBP </currency-symbol><number decimal-places="0"/></currency-style><style name="C1" family="table-cell" data-style-name="N1"/><style name="C2" family="table-cell" data-style-name="N2"/><style name="C3" family="table-cell" data-style-name="N3"/></styles>"""
    let body   = """<table:table table:name="Currency"><table:table-row><table:table-cell table:style-name="C1" office:value-type="currency" office:value="4000"/><table:table-cell table:style-name="C2" office:value-type="currency" office:value="4.5"/><table:table-cell table:style-name="C3" office:value-type="currency" office:value="12"/></table:table-row></table:table>"""
    let path   = odsTestPackage(body, styles)
    defer discard catch File.delete(path)
    let workbook = expect Ods.load(path)
    let sheet    = ref workbook.sheets[0]
    Swag.require((unwrap sheet.cellAt({0, 0})).text == "$4,000")
    Swag.require((unwrap sheet.cellAt({0, 1})).text == "4,50 €" or (unwrap sheet.cellAt({0, 1})).text == "4.50 €")
    Swag.require((unwrap sheet.cellAt({0, 2})).text == "GBP 12")
}
