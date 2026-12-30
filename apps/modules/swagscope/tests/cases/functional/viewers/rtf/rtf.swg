#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

func loadRtfBytes(source: string)->Rtf.Document fail
{
    let path = tempFilePath("scope-rtf-", ".rtf")
    defer discard catch File.delete(path)
    discard try File.writeAllBytes(path, cast([..] const u8, source))
    return try Rtf.Document.load(path)
}

// RTF identifiers have the full signed 32-bit range.
#test
{
    let maximum = expect Rtf.Control.parse(cast([..] const u8, "\\listid2147483647 "), 0)
    let minimum = expect Rtf.Control.parse(cast([..] const u8, "\\bliptag-2147483648 "), 0)
    Swag.require(maximum.hasNumber and maximum.number == Swag.S32.Max)
    Swag.require(minimum.hasNumber and minimum.number == Swag.S32.Min)

    var overflow: Swag.Error
    discard catch Rtf.Control.parse(cast([..] const u8, "\\listid2147483648 "), 0) into overflow
    Swag.require(overflow.value() != null)

    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/large-control.rtf"))
    Swag.require(Utf8.contains(document.html, "Read the document."))
}

// A long public-domain story retains its narrative scale, opening prose and Unicode typography.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/christmas-carol.rtf"))
    Swag.require(document.paragraphs > 700 and document.paragraphs < 850)
    Swag.require(Utf8.contains(document.html, "Marley was dead") and
                 Utf8.contains(document.html, "A merry Christmas, uncle!"))
    Swag.require(Utf8.contains(document.html, "Scrooge’s nephew"))
}

// Formatted body text becomes a reading page; metadata and styles stay out of its prose.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/sample.rtf"))
    Swag.require(document.paragraphs == 3 and document.omittedObjects == 0)
    Swag.require(Utf8.contains(document.html, "text-align:center;") and Utf8.contains(document.html, "<b>Rich text reading</b>"))
    Swag.require(Utf8.contains(document.html, "This is ") and Utf8.contains(document.html, "<i>formatted</i>"))
    Swag.require(Utf8.contains(document.html, "<u>searchable</u>") and Utf8.contains(document.html, " text."))
    Swag.require(Utf8.contains(document.html, "tab-size:36pt;") and Utf8.contains(document.html, "First\tsecond<br>next line."))
    Swag.require(Utf8.contains(document.html, "font-family:'Arial';") and not Utf8.contains(document.html, "Arial;"))
}

// The registered reader opens an RTF page before generic text and hex alternatives.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("rtf/sample.rtf"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "rtf")
    let view = assume cast(*Rtf.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.view != null and view.document.paragraphs == 3)
}

// ANSI escaped bytes, Unicode fallback text and surrogate pairs each produce one visible character.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/unicode.rtf"))
    Swag.require(Utf8.contains(document.html, "Café, € and 😀 survive."))
    Swag.require(not Utf8.contains(document.html, "?"))
}

// Windows-1251 applies to both raw and escaped bytes without consuming Unicode fallback twice.
#test
{
    var source: Array!{u8}
    source.add(cast([..] const u8, "{\\rtf1\\ansi\\ansicpg1251\\deff0{\\fonttbl{\\f0\\fcharset204 Arial;}}\\uc1\\u1041\\'bf\\'e8\\'e1"))
    source.add(0xEB)
    source.add(cast([..] const u8, "\\'e8\\'ee\\'f2\\'e5\\'ea\\'e0.}"))
    let document = expect loadRtfBytes(cast(string, source.toSlice()))
    Swag.require(Utf8.contains(document.html, "Библиотека.") and not document.unsupportedFontCodePage, document.html)
}

// Font-local pages override the document default until the font or enclosing group changes.
#test
{
    const Source = """
        {\\rtf1\\ansi\\ansicpg1250\\deff0
        {\\fonttbl{\\f0\\fcharset0 Arial;}{\\f1\\fcharset204 Arial CYR;}{\\f2\\fcharset161 Arial Greek;}{\\f3\\fcharset204\\cpg1253 Arial Greek Alt;}}
        Vytvo\\'f8en\\'ed {\\f1\\'cf\\'f0\\'e5\\'e2\\'e5\\'ee} {\\f2\\'ec\\'e5\\'f4\\'dc} {\\f3\\'c5\\'eb\\'eb\\'e7\\'ed\\'e9\\'ea\\'dc} P\\'f8ekladatel\\'e9
        {\\*\\unknown\\ansicpg932 hidden.}}
        """
    let document = expect loadRtfBytes(Source)
    for text in ["Vytvoření", "Превео", "μετά", "Ελληνικά", "Překladatelé"]
    {
        Swag.require(Utf8.contains(document.html, text), document.html)
    }

    Swag.require(not document.unsupportedFontCodePage and not Utf8.contains(document.html, "hidden."))
}

// Each charset of the font table reads its own page: East Asian, Windows and OEM bytes alike.
#test
{
    const Source = """
        {\\rtf1\\ansi\\ansicpg1252{\\fonttbl{\\f0 A;}{\\f1\\fcharset128 MS Mincho;}{\\f2\\fcharset134 SimSun;}{\\f3\\fcharset129 Batang;}{\\f4\\fcharset136 MingLiU;}{\\f5\\fcharset177 David;}{\\f6\\fcharset178 Arabic;}{\\f7\\fcharset186 Baltic;}{\\f8\\fcharset222 Thai;}{\\f9\\cpg437 OEM;}}
        \\f1 \\'93\\'fa\\'96\\'7b\\'8c\\'ea\\'82\\'cc\\'95\\'5c\\'8e\\'a6 \\f2 \\'bc\\'f2\\'cc\\'e5\\'d6\\'d0\\'ce\\'c4 \\f3 \\'c7\\'d1\\'b1\\'b9\\'be\\'ee \\f4 \\'c1\\'63\\'c5\\'e9\\'a4\\'a4\\'a4\\'e5\\'a5\\'5c\\'af\\'e0 \\f5 \\'f9\\'ec\\'e5\\'ed \\f6 \\'d3\\'e1\\'c7\\'e3 \\f7 \\'e0\\'fe\\'75\\'6f\\'6c\\'61\\'73 \\f8 \\'e4\\'b7\\'c2 \\f9 \\'c9\\'cd\\'bb\\par}
        """
    let document = expect loadRtfBytes(Source)
    for text in ["日本語の表示", "简体中文", "한국어", "繁體中文功能", "שלום", "سلام", "ąžuolas", "ไทย", "╔═╗"]
    {
        Swag.require(Utf8.contains(document.html, text), Format.toString("% is missing from %", text, document.html))
    }

    Swag.require(not document.unsupportedFontCodePage)
}

// A character of two bytes survives any mix of raw, escaped and wrapped bytes, and a broken one is replaced alone.
#test
{
    var source: Array!{u8}
    source.add(cast([..] const u8, "{\\rtf1\\ansi\\ansicpg932 "))
    source.add([0x93_u8, 0xFA, 0x96, 0x7B])     // 日本, both bytes raw.
    source.add(cast([..] const u8, "\\'8c\r\n\\'ea"))     // 語, across a line of the file.
    source.add(0x95)
    source.add(cast([..] const u8, "\\'5c \\'95\\\\ \\uc2\\u26085\\'93\\'fa. \\'93{\\b x} \\'93\\par y}"))
    let document = expect loadRtfBytes(cast(string, source.toSlice()))
    Swag.require(Utf8.contains(document.html, "日本語表 表 日. "), document.html)
    Swag.require(Utf8.contains(document.html, "�<b>x</b> �"), document.html)
}

// A byte of a symbol font names a picture, not a letter.
#test
{
    let document = expect loadRtfBytes("""{\\rtf1\\ansi{\\fonttbl{\\f0 A;}{\\f1\\fcharset2 Symbol;}{\\f2\\fcharset2 Wingdings;}}\\f1 abp\\'b7 \\f2\\'fc\\par}""")
    Swag.require(Utf8.contains(document.html, "αβπ•") and Utf8.contains(document.html, "✓"), document.html)
}

// Unsupported font bytes disclose their code page while saved Unicode and surrounding prose remain readable.
#test
{
    const Source = """{\\rtf1\\ansi{\\fonttbl{\\f0\\fcharset130 Johab;}}\\f0 Read \\uc1\\u26085\\'82 \\u26412\\'82 \\'82.}"""
    let document = expect loadRtfBytes(Source)
    Swag.require(document.unsupportedFontCodePage == 1361 and Utf8.contains(document.details(), "1361"))
    Swag.require(Utf8.contains(document.html, "Read 日 本 �."), document.html)

    // The page of a whole document is named the same way, and only once a byte depends on it.
    let plain = expect loadRtfBytes("""{\\rtf1\\ansi\\ansicpg1361 Read this.}""")
    Swag.require(not plain.unsupportedFontCodePage and Utf8.contains(plain.html, "Read this."))
    let foreign = expect loadRtfBytes("""{\\rtf1\\ansi\\ansicpg1361 Read \\'c5.}""")
    Swag.require(foreign.unsupportedFontCodePage == 1361 and Utf8.contains(foreign.html, "Read �."))
}

// Cells retain reading order and prose resumes after a simple row.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/table.rtf"))
    Swag.require(Utf8.contains(document.html, "<table><tr><td>One</td><td>Two</td></tr></table>"))
    Swag.require(Utf8.contains(document.html, "<p style=\"margin-top:0pt;margin-bottom:0pt\">After the table.</p>"))
}

// A document written outside this repository keeps its repeated prose and paragraph structure.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/libreoffice.rtf"))
    Swag.require(document.paragraphs >= 2)
    Swag.require(Utf8.contains(document.html, "This text should have single line spacing"))
    Swag.require(not Utf8.contains(document.html, "Normal Table Copy"))
}

// Ignorable destinations and binary image bytes never leak into the visible page.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/destinations.rtf"))
    Swag.require(document.omittedObjects == 1)
    Swag.require(Utf8.contains(document.html, "[Image not shown]"))
    Swag.require(Utf8.contains(document.html, "Visible body."))
    Swag.require(not Utf8.contains(document.html, "Hidden destination"))
    Swag.require(not Utf8.contains(document.html, "{}xx"))
}

// Cocoa's backslashed line endings delimit paragraphs, including empty ones.
#test
{
    let document = expect loadRtfBytes("{\\rtf1 First\\\n\\\r\nSecond\r\n line\\\rThird{\\*\\unknown Hidden\\\n\\\r\n} final.}")
    Swag.require(document.paragraphs == 4)
    Swag.require(Utf8.contains(document.html, "<p>First</p><p><br></p><p>Second line</p><p>Third final.</p>"))
}

// A single terminal NUL may follow the closed root group and its trailing whitespace.
#test
{
    let document = expect loadRtfBytes("{\\rtf1 License\\par Body.}\r\n\0")
    Swag.require(document.paragraphs == 2)
    Swag.require(Utf8.contains(document.html, "<p>License</p><p>Body.</p>"))
}

// A terminator neither closes a group nor permits a trailing suffix.
#test
{
    for source in ["{\\rtf1 Body.\0", "{\\rtf1 Body.}\0\0", "{\\rtf1 Body.}\0\r\n", "{\\rtf1 Body.}\0junk"]
    {
        var loadError: Swag.Error
        discard catch loadRtfBytes(source) into loadError
        Swag.require(loadError.value() is Errors.InvalidFormatError)
    }
}

// A truncated group is rejected rather than quietly displaying an incomplete document.
#test
{
    var loadError: Swag.Error
    discard catch Rtf.Document.load(scopeTestFixturePath("rtf/damaged.rtf")) into loadError
    Swag.require(loadError.value() is Errors.InvalidFormatError)
}
