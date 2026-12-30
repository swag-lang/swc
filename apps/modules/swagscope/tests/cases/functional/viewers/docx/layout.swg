#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Raised and lowered text, capitals, shading, a doubled strike, special characters and symbol fonts are all shown.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/runs-and-paragraphs.docx"))
    let html     = document.html.toString()
    Swag.require(Utf8.contains(html, "<sup style=\"font-size:0.65em;\">2</sup>") and Utf8.contains(html, "<sub style=\"font-size:0.65em;\">2</sub>"), html)
    Swag.require(Utf8.contains(html, "text-transform:uppercase;font-weight:normal;font-style:normal;\">all caps &amp; more</span>"), html)
    Swag.require(Utf8.contains(html, "S<span style=\"font-size:0.8em;text-transform:uppercase;\">mall</span> C"), html)
    Swag.require(Utf8.contains(html, "background-color:#FFE699;") and Utf8.contains(html, "<s>double</s>"), html)
    Swag.require(Utf8.contains(html, "555&#8209;1234, co&shy;operate, line one<br>line two"), html)
    Swag.require(Utf8.contains(html, "&#10003;</span></span>") and
                 Utf8.contains(html, "&#945;") and
                 Utf8.contains(html, "&#8805;") and
                 Utf8.contains(html, "&#8594;"),
                 html)
}

// A tab inside a run keeps the format of the run, so a filled-in line is underlined, and a margin tab goes to the right edge.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/runs-and-paragraphs.docx"))
    let html     = document.html.toString()
    Swag.require(Utf8.contains(html, "<b>Label\tbold after a tab</b>"), html)
    Swag.require(Utf8.contains(html, "<u>\t</u>"), html)
    Swag.require(Utf8.contains(html, "-swc-tab-stops:481.90pt right;"), html)
}

// Neighbors with the same borders share one box, and paragraphs of one style drop the space between them when they ask to.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/layout/runs-and-paragraphs.docx"))
    let html     = document.html.toString()
    Swag.require(Utf8.contains(html, "border-left:1.00pt solid #2F5496;padding-left:4.00pt;background-color:#DEEAF6;margin-top:0;padding-top:8.00pt;border-top:none;"), html)
    Swag.require(Utf8.contains(html, "line-height:1.079;background-color:#E2EFD9;"), html)

    let first = Utf8.indexOf(html, "Contextual line 1")
    let last  = Utf8.indexOf(html, "Contextual line 3")
    Swag.require(Utf8.contains(html[first - 160 until first], "margin-bottom:0;"), html)
    Swag.require(Utf8.contains(html[last - 160 until last], "margin-bottom:8.00pt;"), html)
}

// Characters of the symbol fonts have a counterpart or are reported as missing.
#test
{
    Swag.require(Docx.symbolText("Symbol", 0xF061) == "&#945;" and Docx.symbolText("Symbol", 0x57) == "&#937;")
    Swag.require(Docx.symbolText("Wingdings", 0xF0FC) == "&#10003;" and Docx.symbolText("wingdings", 0xE0) == "&#8594;")
    Swag.require(Docx.symbolText("Segoe UI", 0x2603) == "&#9731;")
    Swag.require(Docx.symbolText("Wingdings", 0xF021).isEmpty() and Docx.symbolText("Webdings", 0xF061).isEmpty())
}
