#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// A run of Arabic takes the face, size, weight and slant of its complex-script properties (`w:cs`, `w:szCs`, `w:bCs`,
// `w:iCs`) whether or not it is flagged `w:rtl`, and the Latin text around it keeps the Latin ones.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/complex-runs.docx"))
    let html     = document.html.toString()
    let latin    = "style=\"font-size:11.0pt;font-family:'Liberation Sans';font-weight:normal;font-style:normal;\""
    Swag.require(Utf8.contains(html, Format.toString("<span %>Latin before </span>", latin).toString()), html)
    Swag.require(Utf8.contains(html, "<span style=\"font-size:20.0pt;font-family:'DejaVu Sans';\"><b><i>مرحبا</i></b></span>"), html)
    Swag.require(Utf8.contains(html, Format.toString("<span %> latin after</span>", latin).toString()), html)

    // A theme slot without a face takes the face the theme names for the script of the run's language.
    Swag.require(Utf8.contains(html, "<span style=\"font-size:18.0pt;font-family:'DejaVu Sans';font-weight:normal;font-style:normal;\">عالم</span>"), html)

    // Without `w:rtl` the Arabic characters of a run still take them, bold from `w:bCs` only.
    Swag.require(Utf8.contains(html, Format.toString("<span %>Mixed LATINRUN </span>", latin).toString()), html)
    Swag.require(Utf8.contains(html, "<span style=\"font-size:20.0pt;font-family:'DejaVu Sans';font-style:normal;\"><b>مرحبا </b></span>"), html)
    Swag.require(Utf8.contains(html, Format.toString("<span %>MIXEDEND</span>", latin).toString()), html)

    // Hebrew takes `w:szCs` and `w:iCs`, and the complex-script face of the document defaults.
    Swag.require(Utf8.contains(html, "<span style=\"font-size:16.0pt;font-family:'Liberation Sans';font-weight:normal;\"><i>שלום </i></span>"), html)

    // Latin letters of a run flagged `w:cs`, or with only `w:szCs`, keep the Latin size, as in Writer.
    Swag.require(Utf8.contains(html, Format.toString("<span %>FLAGGED 12345 digits</span>", latin).toString()), html)
    Swag.require(Utf8.contains(html, Format.toString("<span %>PLAIN latin run with szCs</span>", latin).toString()), html)
}

// The theme reader keeps the complex-script slot and the script faces of both font sets.
#test
{
    var theme = Package.OfficeTheme.defaults()
    theme.read("""<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:themeElements><a:fontScheme name="t"><a:majorFont><a:latin typeface="Calibri Light"/><a:cs typeface="Times New Roman"/><a:font script="Arab" typeface="Times New Roman"/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:cs typeface=""/><a:font script="Arab" typeface="Arial"/><a:font script="Hebr" typeface="Arial Hebrew"/></a:minorFont></a:fontScheme></a:themeElements></a:theme>""")
    Swag.require(theme.majorFont == "Calibri Light" and theme.minorFont == "Calibri")
    Swag.require(theme.complexFont(true, "Arab") == "Times New Roman")
    Swag.require(theme.complexFont(false, "Arab") == "Arial")
    Swag.require(theme.complexFont(false, "Hebr") == "Arial Hebrew")
    Swag.require(theme.complexFont(false, "Syrc").isEmpty())
}
