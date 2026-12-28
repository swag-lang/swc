#global private

using Core, Gui, Viewers

// Notes leave the mark that Writer saved where the text refers to them, and their bodies follow the text with a way back.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/review.odt"))
    let html     = document.html
    for marker in ["<a id=\"odt-footnote-1-ref\" href=\"#odt-footnote-1\"><sup>1</sup></a>",
                   "<a id=\"odt-footnote-2-ref\" href=\"#odt-footnote-2\"><sup>2</sup></a>",
                   "<a id=\"odt-endnote-1-ref\" href=\"#odt-endnote-1\"><sup>i</sup></a>",
                   "<a href=\"#odt-footnote-2-ref\" title=\"Return to the text\">2</a>&nbsp;"]
    {
        Swag.require(Utf8.contains(html, marker), marker)
    }

    // The cell keeps its marker, and the body of its note stands after the table with both paragraphs.
    let cell = Utf8.indexOf(html, "North gauge")
    Swag.require(cell < Utf8.indexOf(html, "1.42 m") and Utf8.indexOf(html, "1.42 m") < Utf8.indexOf(html, "Replaced in 2024."))
    Swag.require(Utf8.indexOf(html, "Replaced in 2024.") < Utf8.indexOf(html, "Its log starts in March."))
    Swag.require(Utf8.indexOf(html, "Its log starts in March.") < Utf8.indexOf(html, "The island is under water in winter."))
    Swag.require(document.paragraphs == 10, document.details())
}

// A comment tints the text that it covers and keeps its author, its time, its answer and its state.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/review.odt"))
    let html     = document.html
    Swag.require(Utf8.contains(html, "background-color:#FFF2B8;\">doubled in a week</span>"), html)
    Swag.require(not Utf8.contains(html, "background-color:#FFF2B8;\"> before the gates opened."))
    Swag.require(Utf8.contains(html, "[1]</a> <strong>Carol Checker</strong> · 2026-03-05 14:20</p>"))
    Swag.require(Utf8.contains(html, "[2]</a> <strong>Alice Author</strong> · 2026-03-05 15:00 · Resolved</p>"))
    Swag.require(Utf8.contains(html, "Is this the spring figure?") and Utf8.contains(html, "0 0 8pt 24pt"))
}

// Tracked changes show with their author, and the text that a deletion took out returns to its place.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/review.odt"))
    let html     = document.html
    Swag.require(document.changes.count == 5 and Utf8.contains(document.details(), "5 tracked changes"))
    Swag.require(document.changes[0].kind == .Insertion and
                 document.changes[0].author == "Alice Author" and
                 document.changes[0].text == "carefully ")
    Swag.require(document.changes[1].kind == .Deletion and
                 document.changes[1].author == "Bob Reviewer" and
                 document.changes[1].text == "and slow ")
    Swag.require(document.changes[2].kind == .RunFormat and document.changes[2].text == "dawn")
    Swag.require(Latin1.trim(document.changes[3].text) == "This tail goes. A whole paragraph goes too.")
    Swag.require(document.changes[4].paragraph + 1 == document.changes[4].lastParagraph)
    Swag.require(Utf8.contains(html, "<s>and slow </s>") and Utf8.contains(html, "<u>carefully </u>"))
    Swag.require(Utf8.contains(html, "color:#0646A2;") and Utf8.contains(html, "color:#C69200;"))

    // The text after the mark goes on in the last deleted paragraph, as Writer shows it.
    let whole = Utf8.indexOf(html, "A whole paragraph goes too.")
    let after = Utf8.indexOf(html, " The next reading is in May.")
    Swag.require(whole < after and Utf8.contains(html[whole until after], "margin-left:24.00pt"), html[whole until after])
}

// The accepted text drops the deletions, keeps the insertions and carries no markup.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("odt/review.odt"))
    let accepted = document.acceptedHtml
    for removed in ["and slow", "This tail goes", "whole paragraph", "<s>", "<u>", "docx-change"]
    {
        Swag.require(not Utf8.contains(accepted, removed), removed)
    }

    for kept in ["carefully ", " until June.", "A second visit is planned", " The next reading is in May.", "odt-footnote-1"]
    {
        Swag.require(Utf8.contains(accepted, kept), kept)
    }

    Swag.require((expect Odt.Document.load(scopeTestFixturePath("odt/sample.odt"))).acceptedHtml.isEmpty())
}

// The review commands toggle the markup and walk the change list, through the same events as the lens.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odt/review.odt"), true)
    let view   = assume cast(*Odt.Panel, window.currentView)
    Swag.require(view.document.showingMarkup and view.document.currentChange == 0)
    view.sendCommandEvent("scope.odt.previousChange")
    Swag.require(view.document.currentChange == 5)
    view.sendCommandEvent("scope.odt.nextChange")
    Swag.require(view.document.currentChange == 1)
    view.sendCommandEvent("scope.odt.setMarkup", ["show: false"])
    Swag.require(not view.document.showingMarkup)
    view.sendCommandEvent("scope.odt.goToChange", ["index: 3"])
    Swag.require(view.document.showingMarkup and view.document.currentChange == 3)
    Swag.require(view.view != null)
    Swag.require(view.view.navigateToFragment("#odt-footnote-2") and view.view.navigateToFragment("#odt-footnote-2-ref"))
}

// Marks without a region, a region read from inside itself and a mark that repeats stay readable and bounded.
#test
{
    const Changes = """<text:tracked-changes><text:changed-region text:id="a"><text:deletion><office:change-info/><text:p>Loop<text:change text:change-id="a"/><text:change text:change-id="b"/></text:p></text:deletion></text:changed-region><text:changed-region text:id="b"><text:deletion><office:change-info/><text:p>Other</text:p></text:deletion></text:changed-region></text:tracked-changes>"""
    var body: String = Changes
    body += """<text:p>One<text:change text:change-id="a"/><text:change text:change-id="a"/><text:change-start text:change-id="none"/><text:change-end text:change-id="none"/><office:annotation-end office:name="none"/> two</text:p>"""
    let path = odtTestPackage(body)
    defer discard catch File.delete(path)
    let document = expect Odt.Document.load(path)
    let first    = Utf8.indexOf(document.html, "<s>Loop</s>")
    Swag.require(document.simplified and first != Swag.U64.Max, document.html)
    Swag.require(Utf8.indexOf(document.html, "<s>Loop</s>", first + 1) == Swag.U64.Max)
    Swag.require(Utf8.contains(document.html, " two") and document.changes.count == 1)
}

// Deleted text whose elements do not close, and asides that nest without end, refuse to open.
#test
{
    const Unclosed = """<text:tracked-changes><text:changed-region text:id="a"><text:deletion><office:change-info/><text:list><text:p>Open</text:deletion></text:changed-region></text:tracked-changes><text:p><text:change text:change-id="a"/></text:p>"""
    var nested: String
    for _ in 12
    {
        nested += "<text:p><text:note><text:note-body>"
    }

    for source in [Unclosed, nested.toString()]
    {
        let path = odtTestPackage(source)
        defer discard catch File.delete(path)
        var error: Swag.Error
        discard catch Odt.Document.load(path) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}
