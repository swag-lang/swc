#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Reopening a streamed chapter from history exposes the saved passage on its first paint.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/christmas-carol.epub"), false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    panel.showChapter(1)
    completeQueuedViewerFile(ref host, window)

    let scroll = assume cast(*ScrollWnd, panel.view!.children[0])
    scroll.setScrollPos(0, scroll.scrollableClientRect().height * 0.75)
    let progress = panel.view.readingProgress()
    Swag.require(progress > 0.65 and panel.view.readingPosition().isValid())

    panel.showChapter(2)
    completeQueuedViewerFile(ref host, window)
    panel.goBack()
    Swag.require(panel.chapter == 1 and panel.pendingPosition.isValid() and panel.view.presentationOpacity == 0)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.view.presentationOpacity == 1 and not panel.pendingPosition.isValid())
    Swag.require(Math.abs(panel.view.readingProgress() - progress) < 0.02)
}

// A search jump within the open chapter can be undone to the passage the reader left.
#test
{
    var host: Testing.HeadlessHost
    let window  = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let panel   = assume cast(*Epub.Panel, window.instances[window.activeChoiceIndex].view)
    let session = ref window.instances[window.activeChoiceIndex]
    Swag.require(panel.view != null and panel.view.findText("Paragraph 15."))
    let beforeChapter  = panel.chapter
    let beforeProgress = panel.view.readingProgress()

    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(unwrap session.collectMatches, "chapter: Paragraph 0.", ref matches)
    Swag.require(matches.count == 1 and panel.revealSearchMatch(matches[0], "Paragraph 0."))
    Swag.require(panel.history.backVisits.count == 1 and panel.history.backVisits[0].position.isValid())
    Swag.require(panel.view.readingProgress() < beforeProgress)

    panel.goBack()
    Swag.require(panel.chapter == beforeChapter and panel.view.readingProgress() >= beforeProgress - 0.05)
}

// A session bookmark returns to its logical passage across chapters and joins Back/Forward history.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.view != null and panel.view.findText("Paragraph 15."))
    let expectedProgress = panel.view.readingProgress()

    var setResults: Lens.Results
    var setEntries = Viewer.LensEntries.create(ref setResults, "EPUB", host.theme)
    panel.describeLens(ref setEntries)
    var setBookmark: maybe *Lens.Entry
    for ref entry in setResults.sections[0]!.entries where entry.title == Epub.texts().ui_SetBookmark
    {
        setBookmark = entry
    }

    Swag.require(setBookmark != null and not setBookmark.disabled)
    setBookmark.run!()
    Swag.require(panel.hasBookmark and panel.bookmark.chapter == 0 and panel.bookmark.position.isValid())

    panel.showChapter(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1)

    var goResults: Lens.Results
    var goEntries = Viewer.LensEntries.create(ref goResults, "EPUB", host.theme)
    panel.describeLens(ref goEntries)
    let title = Format.toString(Epub.texts().ui_GoToBookmark, 1)
    var goBookmark: maybe *Lens.Entry
    for ref entry in goResults.sections[0]!.entries where entry.title == title
    {
        goBookmark = entry
    }

    Swag.require(goBookmark != null and not goBookmark.disabled)
    goBookmark.run!()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and
                 Math.abs(panel.view.readingProgress() - expectedProgress) < 0.05 and
                 panel.history.canGoBack())

    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1)

    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(Epub.texts().ui_SetBookmark == "Marquer ce passage")
    Swag.require(Format.toString(Epub.texts().ui_GoToBookmark, 2) == "Aller au signet du chapitre 2")
}

// Chapter, fragment and keyboard navigation share the book's back and forward history.
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false)
    let panel  = assume cast(*Epub.Panel, window.currentView)
    Swag.require(panel.history.backVisits.isEmpty() and panel.history.forwardVisits.isEmpty())

    // Blocked or missing destinations leave the history empty.
    for target in ["https://example.invalid", "../../private.html", "missing.xhtml"]
    {
        panel.followLink(target)
    }

    Swag.require(panel.history.backVisits.isEmpty() and panel.history.forwardVisits.isEmpty())

    Swag.require(panel.view != null and panel.view.findText("Paragraph 15."))
    panel.followLink("two.xhtml#arrival")
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and
                 panel.history.backVisits.count == 1 and
                 panel.history.forwardVisits.isEmpty())
    Swag.require(panel.history.backVisits[0].chapter == 0 and panel.history.backVisits[0].position.isValid())
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0 and
                 panel.history.backVisits.isEmpty() and
                 panel.history.forwardVisits.count == 1)
    Swag.require(not panel.pendingPosition.isValid())
    panel.goForward()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1 and
                 panel.history.backVisits.count == 1 and
                 panel.history.forwardVisits.isEmpty())

    // With text focused, Alt+arrow belongs to the book rather than the folder shortcuts.
    Swag.require(panel.view != null)
    panel.view.setFocus()
    host.keyPress(.Left, .Alt)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 0)
    Swag.require(panel.view != null)
    panel.view.setFocus()
    host.keyPress(.Right, .Alt)
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.chapter == 1)

    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    panel.followLink("#passage")
    Swag.require(panel.chapter == 0 and
                 panel.history.backVisits.count == 1 and
                 panel.history.forwardVisits.isEmpty())

    // A new visit drops the forward branch.
    panel.showChapter(1)
    completeQueuedViewerFile(ref host, window)
    panel.goBack()
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.history.forwardVisits.count == 1)
    panel.showChapter(1, "arrival")
    completeQueuedViewerFile(ref host, window)
    Swag.require(panel.history.forwardVisits.isEmpty())
    panel.goForward()
    Swag.require(panel.chapter == 1)

    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(Epub.texts().ui_Back == "Retour dans le livre")
}
