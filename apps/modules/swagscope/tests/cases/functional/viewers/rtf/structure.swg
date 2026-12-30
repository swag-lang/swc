#global #[Swag.StrictSafety]
#global private

using Core, Viewers

func decoded(source: string)->Rtf.Document
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, source))
    return expect Rtf.Document.decode(#move bytes)
}

// Requires `texts` in this order, so that a missing or a displaced one is named.
func requireInOrder(html: string, texts: [..] const string)
{
    var at = 0_u64
    for text in texts
    {
        let found = Utf8.indexOf(html, text, at)
        Swag.require(found != Swag.U64.Max, Format.toString("'%' is missing after byte % of %", text, at, html))
        at = found + text.count
    }
}

// Nested labels come from the list table, restart below their parent and follow an override,
// whatever label the file saved beside them.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/lists.rtf"))
    requireInOrder(document.html, [
        "3.\tFirst", "3.a)\tNested a", "3.b)\tNested b", "•\tBullet", "4.\tSecond", "4.a)\tNested restarts",
        "7.\tOverride start", "8.\tStale cached label", "•\tOld bullet", "1.\tOld number"])
    Swag.require(Utf8.contains(document.html, "margin-left:72pt;text-indent:-18pt;"), document.html)
}

// A list that nothing defines keeps the label its file saved.
#test
{
    let document = decoded("""{\\rtf1\\pard{\\listtext\\pard x)\\tab}\\ls9\\ilvl0 Saved\\par}""")
    Swag.require(Utf8.contains(document.html, "x)\tSaved"), document.html)
}

// The levels, the lists and the label templates of a damaged table stay inside their bounds.
#test
{
    for source in [
        """{\\rtf1{\\*\\listtable{\\list{\\listlevel\\levelnfc0{\\leveltext\\'ff\\'00\\'01\\'02;}{\\levelnumbers\\'01\\'63;}}\\listid1}}{\\*\\listoverridetable{\\listoverride\\listid1\\ls1}}\\pard\\ls1\\ilvl8 Text\\par}""",
        """{\\rtf1{\\*\\listtable{\\list\\listid1}}{\\*\\listoverridetable{\\listoverride\\listid1\\listoverridecount9{\\lfolevel\\listoverridestartat\\levelstartat-5}\\ls1}}\\pard\\ls1\\ilvl-4 Text\\par}""",
        """{\\rtf1{\\*\\listtable{\\list{\\listlevel\\levelnfc255\\levelstartat2147483647{\\leveltext\\'01\\'00;}}\\listid1}}{\\*\\listoverridetable{\\listoverride\\listid1\\ls1}}\\pard\\ls1 Text\\par\\pard\\ls1 Text\\par}"""]
    {
        let document = decoded(source)
        Swag.require(Utf8.contains(document.html, "Text"), document.html)
    }
}

// Headings are found by their outline level or by the name of their style, through its ancestors.
#test
{
    let document = decoded("""
        {\\rtf1{\\stylesheet{\\s1 heading 1;}{\\s2\\sbasedon2 Loop;}{\\s3\\outlinelevel2 Mine;}{\\*\\cs4 Strong;}}
        \\pard\\s1 One\\par\\pard\\s3 Three\\par\\pard\\outlinelevel1 Two\\par\\pard\\s2 Looped\\par\\pard {\\cs4 Plain}\\par}
        """)
    requireInOrder(document.html, ["<h1 ", ">One</h1>", "<h3 ", ">Three</h3>", "<h2 ", ">Two</h2>", "<p ", ">Looped</p>", "<p ", ">Plain</p>"])
    Swag.require(not document.simplifiedStyles)
    Swag.require(decoded("""{\\rtf1{\\stylesheet{\\s1 A;}}\\pard\\s9 Text\\par}""").simplifiedStyles)
}

// Sheets repeat their header and their footer, count themselves, and hold their own notes.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/pages.rtf"))
    requireInOrder(document.html, [
        "max-width:666.67px;", "Running header", "Before.", "After the table", "Boxed twice", "The note text.", "Page 1 of 3",
        "Running header", "Second page", "Page 2 of 3",
        "max-width:400px;", "Running header", "New section", "A remark.", "Page 3 of 3"])
    Swag.require(document.notes == 1 and document.comments == 1 and document.tables == 2)
    Swag.require(document.pageWidth == 10000 and document.pageHeight == 9000)
}

// Merged cells span what they cover, a shared edge is painted once, and a nested table stays in its cell.
#test
{
    let document = expect Rtf.Document.load(scopeTestFixturePath("rtf/pages.rtf"))
    requireInOrder(document.html, [
        "width:473.87px;", "<col style=\"width:140.53px;\"><col style=\"width:133.33px;\"><col style=\"width:200px;\">",
        "<td rowspan=\"2\"", "background-color:#DCE6F0;vertical-align:middle;", "Spans down",
        "<td colspan=\"2\"", "border-bottom:2px solid #C80000;", "Wide cell",
        "<p>One</p><p>Two</p>", "Three", "<table", "In a", "In b", "</table>", "<p>after nested</p></td>", "X</td>", "Y</td>"])
}

// The first page and the pages on the left of a spread have running texts of their own.
#test
{
    let document = decoded("""
        {\\rtf1\\paperw8000\\paperh8000\\facingp\\titlepg{\\headerf First head}{\\headerl Left head}{\\headerr Right head}
        One\\par\\page Two\\par\\page Three\\par}
        """)
    requireInOrder(document.html, ["First head", "One", "Left head", "Two", "Right head", "Three"])
}

// A link opens an address or a place of the document, and never another scheme.
#test
{
    let document = decoded("""
        {\\rtf1{\\field{\\*\\fldinst HYPERLINK "https://example.org/a?b=1&c=2"}{\\fldrslt Web}} {\\field{\\*\\fldinst HYPERLINK \\\\l "here"}{\\fldrslt Local}}
        {\\field{\\*\\fldinst HYPERLINK "file:///etc/passwd"}{\\fldrslt File}} {\\field{\\*\\fldinst HYPERLINK "javascript:run()"}{\\fldrslt Script}}
        {\\*\\bkmkstart here}Target{\\*\\bkmkend here}\\par}
        """)
    Swag.require(Utf8.contains(document.html, "href=\"https://example.org/a?b=1&amp;c=2\""), document.html)
    Swag.require(Utf8.contains(document.html, "href=\"#rtf-bookmark-here\"") and Utf8.contains(document.html, "id=\"rtf-bookmark-here\""), document.html)
    Swag.require(Utf8.contains(document.html, "File") and Utf8.contains(document.html, "Script"))
    Swag.require(not Utf8.contains(document.html, "file:") and not Utf8.contains(document.html, "javascript:"), document.html)
}

// Notes keep their formatting and gather where the document puts them.
#test
{
    let document = decoded("""
        {\\rtf1 Text{\\super\\chftn}{\\footnote {\\super\\chftn} A {\\b strong} note.\\par Second paragraph.\\par}
        more{\\super\\chftn}{\\footnote\\ftnalt {\\super\\chftn} At the end.\\par}.\\par Last line.\\par}
        """)
    requireInOrder(document.html, ["id=\"rtf-noteref-1\"", "Last line.", "<b>strong</b>", "Second paragraph.", "At the end."])
    Swag.require(document.notes == 2, document.html)
}

// A comment tints the words it covers and names its author.
#test
{
    let document = decoded("""{\\rtf1 Before {\\*\\atrfstart 1}covered words{\\*\\atrfend 1}{\\*\\atnid AB}{\\*\\atnauthor Ann <Bee>}\\chatn{\\*\\annotation{\\*\\atnref 1}\\pard Check {\\i this}.\\par} after.\\par}""")
    requireInOrder(document.html, ["Before ", "background-color:", "covered words", "#rtf-comment-1", " after.", "Ann &lt;Bee&gt;", "Check ", "<i>this</i>"])
}

// Tracked changes show who added a passage and keep a removed one struck through.
#test
{
    let document = decoded("""{\\rtf1{\\*\\revtbl{Unknown;}{Ann;}}Kept {\\revised\\revauth1 added} {\\deleted\\revauthdel1 removed}.\\par}""")
    Swag.require(document.revisions, document.html)
    requireInOrder(document.html, ["Kept ", "text-decoration-line:underline;\">added", "text-decoration-line:line-through;\">removed"])
}

// The words of a drawn box are read in place, once.
#test
{
    let document = decoded("""{\\rtf1 Before.\\par {\\shp{\\*\\shpinst\\shpleft100\\shptop100\\shpright3100\\shpbottom1100{\\sp{\\sn shapeType}{\\sv 202}}{\\shptxt \\pard Boxed words.\\par}}{\\shprslt{\\*\\do\\dptxbx{\\dptxbxtext\\pard Boxed words.\\par}}}}\\pard After.\\par}""")
    let first    = Utf8.indexOf(document.html, "Boxed words.")
    Swag.require(first != Swag.U64.Max and Utf8.indexOf(document.html, "Boxed words.", first + 1) == Swag.U64.Max, document.html)
}

// The alternate name and the family of a font say which face stands for a missing one.
#test
{
    let document = decoded("""
        {\\rtf1\\deff1{\\fonttbl{\\f0\\fmodern\\fcharset0 Nimbus Mono L{\\*\\falt Courier New};}{\\f1\\froman{\\*\\falt Times New Roman}Nimbus Roman No9 L;}{\\f2\\fswiss Unheard Of;}}
        {\\f0 Title}\\par Body {\\f2 label}\\par}
        """)
    requireInOrder(document.html, ["font-family:'Nimbus Roman No9 L','Times New Roman',serif;",
                                   "font-family:'Nimbus Mono L','Courier New',monospace;", "Title",
                                   "font-family:'Unheard Of',sans-serif;", "label"])
}
