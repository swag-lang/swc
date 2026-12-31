#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// The master page's columns divide the text area by their relative widths, and an authored
// column break starts the next one.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let second   = Utf8.indexOf(html, "width:25.000%;padding:0 7.087pt 0 14.173pt;")
    let third    = Utf8.indexOf(html, "width:24.999%;padding:0 0.000pt 0 7.087pt;")
    Swag.require(Utf8.contains(html, "display:flex;"))
    Swag.require(Utf8.contains(html, "width:50.001%;padding:0 14.173pt 0 0.000pt;"))
    Swag.require(Utf8.indexOf(html, "Heading one") < second and second < Utf8.indexOf(html, "Heading two"))
    Swag.require(Utf8.indexOf(html, "Second column 03") < third and third < Utf8.indexOf(html, "Heading three"))
    Swag.require(Utf8.indexOf(html, "First column 03") < second)
}

// Text that fills the last column of a page continues on the page that Writer saved the soft
// page break for, below a rule.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let rule     = Utf8.indexOf(html, "<hr>")
    Swag.require(Utf8.indexOf(html, "Flow 16") < rule and rule < Utf8.indexOf(html, "Flow 17"))
    Swag.require(Utf8.indexOf(html, "<hr>", rule + 1) == Swag.U64.Max)
}

// A run-through frame covers its paragraph at the offsets the file records, ahead of the text.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let overlay  = Utf8.indexOf(html, "position:absolute;left:14.173pt;top:7.087pt;")
    Swag.require(overlay != Swag.U64.Max)
    Swag.require(Utf8.indexOf(html, "Opening line") < overlay)
    Swag.require(overlay < Utf8.indexOf(html, "Covering label") and Utf8.indexOf(html, "Covering label") < Utf8.indexOf(html, "Heading one"))
}

// The text overflows from the first column of page two into the second without any saved break,
// so the page-anchored title sits above the paragraph that starts that second column.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/columns.odt"))
    let html     = document.html
    let title    = Utf8.indexOf(html, "Title of page two")
    Swag.require(title != Swag.U64.Max and Utf8.indexOf(html, "Title of page two", title + 1) == Swag.U64.Max)
    Swag.require(Utf8.indexOf(html, "Flow 36") < title and title < Utf8.indexOf(html, "Flow 37"))
    Swag.require(Utf8.indexOf(html, "Opening line") < Utf8.indexOf(html, "Heading one"))
    Swag.require(Utf8.contains(document.details(), "simplified"))
}

// Three columns and the covering heading label sit side by side on Papier.
#[Swag.TestTag("golden")]
#test
{
    picturedViewer(scopeTestFixturePath("odt/columns.odt"), true, "viewer.odt.columns.paper", 1000, 780)
}

// Each paragraph that names a master page starts a page with that master's layout: the columns
// of the second layout apply to its page only, and the page after it is a single column again.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/master-pages.odt"))
    let html     = document.html
    let opening  = Utf8.indexOf(html, "Single column opening")
    let flex     = Utf8.indexOf(html, "display:flex;")
    let second   = Utf8.indexOf(html, "Pair second column")
    let closing  = Utf8.indexOf(html, "Single column closing")
    Swag.require(opening < flex and flex < Utf8.indexOf(html, "Pair first column"))
    Swag.require(Utf8.indexOf(html, "<hr>") < flex and Utf8.indexOf(html, "<hr>") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(html, "display:flex;", flex + 1) == Swag.U64.Max)
    Swag.require(Utf8.contains(html, "width:50.000%;"))
    Swag.require(Utf8.indexOf(html, "<hr>", second) < closing and second < closing)
    Swag.require(not Utf8.contains(document.details(), "simplified"), document.details())
}

// The start of the next column box at or after `from`.
func nextBox(html: string, from: u64)->u64 => Utf8.indexOf(html, "flex:none;", from)

// A text section with columns balances its paragraphs over them, which sit side by side, and the
// text after the section continues below the taller column (`odt/text-sections.odt`).
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/text-sections.odt"))
    let html     = document.html
    let flex     = Utf8.indexOf(html, "display:flex;")
    let one      = nextBox(html, flex)
    let two      = nextBox(html, one + 1)
    Swag.require(Utf8.indexOf(html, "Before the sections") < flex and flex < one)
    Swag.require(one < Utf8.indexOf(html, "Two-column line 01"))
    Swag.require(Utf8.indexOf(html, "Two-column line 03") < two and two < Utf8.indexOf(html, "Two-column line 04"))
    Swag.require(Utf8.indexOf(html, "Two-column line 06") < Utf8.indexOf(html, "Between the sections"))
    Swag.require(Utf8.contains(html, "width:50.000%;padding:0 14.173pt 0 0.000pt;"))

    // Seven paragraphs over three columns make three, three and one.
    let first  = nextBox(html, Utf8.indexOf(html, "Between the sections"))
    let second = nextBox(html, first + 1)
    let third  = nextBox(html, second + 1)
    Swag.require(first < Utf8.indexOf(html, "Three-column line 01"))
    Swag.require(Utf8.indexOf(html, "Three-column line 03") < second and second < Utf8.indexOf(html, "Three-column line 04"))
    Swag.require(Utf8.indexOf(html, "Three-column line 06") < third and third < Utf8.indexOf(html, "Three-column line 07"))
    Swag.require(Utf8.indexOf(html, "Three-column line 07") < Utf8.indexOf(html, "Between again"))
}

// An authored column break inside a section starts its next column.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/text-sections.odt"))
    let html     = document.html
    let first    = nextBox(html, Utf8.indexOf(html, "Between again"))
    let second   = nextBox(html, first + 1)
    Swag.require(first < Utf8.indexOf(html, "Broken line 01"))
    Swag.require(Utf8.indexOf(html, "Broken line 02") < second and second < Utf8.indexOf(html, "Broken line 03"))
    Swag.require(Utf8.indexOf(html, "Broken line 05") < Utf8.indexOf(html, "After the sections"))
    Swag.require(not Utf8.contains(document.details(), "simplified"), document.details())
}

// A paragraph that overflows the first column continues in the second at a line boundary, a table
// takes the height of its rows, and the paragraphs after it follow in the second column
// (`odt/column-flow.odt`, which LibreOffice 24.2 lays out the same way).
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/column-flow.odt"))
    let html     = document.html
    let table    = Utf8.indexOf(html, "<table")
    let second   = nextBox(html, nextBox(html, Utf8.indexOf(html, "display:flex;")) + 1)
    let long     = Utf8.indexOf(html, "alpha bravo charlie delta echo foxtrot golf hotel india")
    let cut      = Utf8.indexOf(html, "text-indent:0;")
    Swag.require(Utf8.indexOf(html, "Intro paragraph") < table and table < long)
    Swag.require(long < second and second < Utf8.indexOf(html, "Tail paragraph 1"), html)
    Swag.require(cut != Swag.U64.Max and second < cut and cut < Utf8.indexOf(html, "Tail paragraph 1"))
    Swag.require(Utf8.indexOf(html, "Tail paragraph 8") != Swag.U64.Max)
}

// The page after a saved soft page break takes the master page that follows the one it ends: the
// two-column page of `First` is followed by single-column text (`odt/next-masters.odt`).
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/next-masters.odt"))
    let html     = document.html
    let flex     = Utf8.indexOf(html, "display:flex;")
    let first    = nextBox(html, flex)
    let second   = nextBox(html, first + 1)
    let rule     = Utf8.indexOf(html, "<hr>")
    Swag.require(Utf8.indexOf(html, "Line 10") < rule and rule < flex and flex < Utf8.indexOf(html, "Line 11"))
    Swag.require(Utf8.indexOf(html, "Line 34") < second and second < Utf8.indexOf(html, "Line 35"))
    Swag.require(Utf8.indexOf(html, "Line 58") < Utf8.indexOf(html, "<hr>", flex) and Utf8.indexOf(html, "<hr>", flex) < Utf8.indexOf(html, "Line 59"))
    Swag.require(Utf8.indexOf(html, "display:flex;", Utf8.indexOf(html, "Line 59")) == Swag.U64.Max)
}

// A frame that runs through the text covers it at the offset from the page that its file records,
// from the character it is anchored to, and a wrapped frame that starts below the top of its
// paragraph lets the lines above it run the full width (`odt/frame-offsets.odt`).
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/frame-offsets.odt"))
    let html     = document.html
    let page     = Utf8.indexOf(html, "position:absolute;left:198.425pt;top:283.465pt;")
    let char     = Utf8.indexOf(html, "top:11.339pt;")
    Swag.require(page != Swag.U64.Max)
    Swag.require(page < Utf8.indexOf(html, "Run on page") and Utf8.indexOf(html, "Run on page") < Utf8.indexOf(html, "Frame offsets"))
    Swag.require(char != Swag.U64.Max and char < Utf8.indexOf(html, "Run at character"))
    Swag.require(Utf8.indexOf(html, "Run at character") < Utf8.indexOf(html, "Character anchor"))

    // The side note floats ahead of the rest of its paragraph, after two full lines.
    let note = Utf8.indexOf(html, "Side note offset down")
    let cut  = Utf8.indexOf(html, "text-indent:0;")
    Swag.require(cut != Swag.U64.Max and Utf8.indexOf(html, "The words of this paragraph") < cut and note < cut)
}
