#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Tracked changes are listed with their kind, author and covered text, and drawn in the colour of their author.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/tracked-changes.docx"))
    Swag.require(document.changes.count == 16)
    Swag.require(document.changes[0].kind == .Insertion and
                 document.changes[0].author == "Alice Author" and
                 document.changes[0].text == "Inserted by Alice. ")
    Swag.require(document.changes[1].kind == .Deletion and document.changes[1].author == "Bob Reviewer")
    Swag.require(document.changes[2].kind == .RunFormat and document.changes[3].kind == .ParagraphFormat)
    Swag.require(document.changes[4].kind == .MovedFrom and document.changes[5].kind == .MovedTo)
    Swag.require(document.changes[6].kind == .ParagraphInserted and document.changes[6].author == "Carol Checker")
    Swag.require(document.changes[12].kind == .RowInserted and document.changes[11].kind == .TableFormat)
    Swag.require(document.changes[0].color() == "C69200" and
                 document.changes[1].color() == "0646A2" and
                 document.changes[6].color() == "579D1C")
    Swag.require(document.changes[4].color() == "008000")
    Swag.require(Utf8.contains(document.html, "color:#C69200;") and Utf8.contains(document.html, "<s>Deleted by Bob. </s>"))
    Swag.require(Utf8.contains(document.html, "<section class=\"docx-changes\"><h2>Tracked changes</h2>"))
    Swag.require(Utf8.contains(document.details(), "16 tracked changes"))
}

// The accepted reading drops deletions, moved-from text and deleted paragraphs, and joins a paragraph whose mark is deleted.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/tracked-changes.docx"))
    let accepted = document.acceptedHtml
    Swag.require(not Utf8.contains(accepted, "Deleted by Bob") and not Utf8.contains(accepted, "A whole deleted paragraph"))
    Swag.require(Utf8.contains(accepted, "Inserted by Alice. ") and Utf8.contains(accepted, "A whole inserted paragraph."))
    Swag.require(Utf8.contains(accepted, "Elsewhere: </span><span style=\"font-size:12.0pt;font-family:'Liberation Serif';font-weight:normal;font-style:normal;\">Moved sentence.") and not Utf8.contains(accepted, "docx-changes"))
    Swag.require(Utf8.contains(accepted, "this paragraph mark is deleted, </span><span style=\"font-size:12.0pt;font-family:'Liberation Serif';font-weight:normal;font-style:normal;\">so this one continues the line."))
}

// A document without tracked changes has neither a list nor an accepted copy.
#test
{
    let document = expect Docx.Document.load(scopeTestFixturePath("docx/sample.docx"))
    Swag.require(document.changes.isEmpty() and document.acceptedHtml.isEmpty())
}

// The reader's commands toggle the markup and walk the change list, through the same events as the lens.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("docx/tracked-changes.docx"), true)
    defer host.shutdown()

    let view = assume cast(*Docx.Panel, window.currentView)
    Swag.require(view.document.showingMarkup and view.document.currentChange == 0)
    view.sendCommandEvent("scope.docx.nextChange")
    Swag.require(view.document.currentChange == 1)
    view.sendCommandEvent("scope.docx.previousChange")
    Swag.require(view.document.currentChange == 16)
    view.sendCommandEvent("scope.docx.goToChange", ["index: 3"])
    Swag.require(view.document.currentChange == 3)
    view.sendCommandEvent("scope.docx.setMarkup", ["show: false"])
    Swag.require(not view.document.showingMarkup)
    view.sendCommandEvent("scope.docx.setMarkup")
    Swag.require(view.document.showingMarkup)
    view.sendCommandEvent("scope.docx.goToChange", ["index: 99"])
    Swag.require(view.document.currentChange == 3)
}
