#global private

using Core, Gui, Gui.Testing, Viewers

func completeFind(host: *Testing.HeadlessHost, window: *ViewerWindow)
{
    var steps = 0_u32
    while window.searchTimer and steps < 4_096
    {
        host.fireTimer(window.searchTimer)
        if window.searchTimer and not window.searchStream.isOpen()
        {
            Threading.Thread.sleep(1_ms)
        }

        steps += 1
    }

    Swag.require(window.searchTimer == null)
}

// Live typing over a scrolled source counts the matches without returning to the top.
#test
{
    for extension in [".swg", ".txt"]
    {
        let fileName = Testing.tempFilePath("scope-scrolled-search-", extension)
        defer discard catch File.delete(fileName)
        var source = String.from("// maybe at the start\n")
        for line in 4_000
        {
            source += line == 123 ? "// onscreen\n" : "// A line long enough to make this a streamed document.\n"
        }

        source += "// maybe at the end\n"
        discard expect File.writeAllText(fileName, source)

        var host:   HeadlessHost
        let window  = framedViewerWindow(ref host, fileName, extension == ".txt")
        let current = unwrap window.currentView
        var editor: *RichEditCtrl
        if current is Code.Panel as code
        {
            code.setZoom(100, remember: false)
            editor = code.editor
        }
        else
        {
            let prose = assume cast(*PlainText.Panel, current)
            completeTextReads(ref host, prose)
            prose.setZoom(100, remember: false)
            editor = prose.editor
        }

        window.showSearch()
        discard host.render(window)
        let pitch = editor.lineHeight()
        Swag.require(pitch <= (extension == ".swg" ? 20 : 23))
        let caret = editor.caretRect({})
        Swag.require(caret.width == 1 and caret.height < pitch)
        editor.setScrollPosition({0, pitch * 120})
        discard host.render(window)
        let origin = editor.scrollPosition()
        Swag.require(origin.y > 0)

        for query in ["m", "maybe"]
        {
            window.searchBox.setText(query)
            for 32 where window.searchTimer
            {
                host.fireTimer(unwrap window.searchTimer)
                discard host.render(window)
                Swag.require(editor.scrollPosition() == origin)
            }

            Swag.require(window.searchComplete and window.searchMatches.count != 0)
            if query == "m"
            {
                Swag.require(window.searchIndex < window.searchMatches.count and editor.selectedText() == "m")
            }
            else
            {
                Swag.require(window.searchIndex == Swag.U64.Max)
            }
        }

        Swag.require(window.searchMatches.count == 2)
        Swag.require(window.searchCountLabel.text() == "2")
        window.searchBox.setText("onscreen")
        completeFind(ref host, window)
        Swag.require(window.searchCountLabel.text() == "1/1" and editor.selectedText() == "onscreen", extension)
        Swag.require(editor.scrollPosition() == origin)

        window.searchBox.setText("maybe")
        completeFind(ref host, window)
        window.findNext()
        Swag.require(window.searchIndex == 0 and editor.selectedText() == "maybe")
        Swag.require(window.searchCountLabel.text() == "1/2")

        if current is PlainText.Panel as prose
        {
            discard host.render(window)
            let before = editor.scrollPosition()
            window.findPrevious()
            Swag.require(prose.pendingFind)
            window.searchBox.setText("")
            completeTextReads(ref host, prose)
            discard host.render(window)
            Swag.require(not prose.pendingFind and editor.isSelectionEmpty())
            Swag.require(editor.scrollPosition() == before)
        }
    }
}

// A result far along a long source line stays inside the editor after a search jump.
#test
{
    let fileName = Testing.tempFilePath("scope-wide-search-", ".yaml")
    defer discard catch File.delete(fileName)
    let query  = "get a pull request"
    var source = String.from("description: ")
    for 300
    {
        source += "word "
    }

    source += query
    source += " followed by more text"
    discard expect File.writeAllText(fileName, source)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false, width: 1200)
    let code   = assume cast(*Code.Panel, window.currentView)
    code.setZoom(100, remember: false)
    window.showSearch()
    discard host.render(window)
    window.searchBox.setText(query)
    completeFind(ref host, window)
    window.findNext()
    discard host.render(window)

    let editor   = code.editor
    let viewport = editor.localToSurface(editor.clientRect())
    let match    = editor.selectionRect()
    Swag.require(editor.selectedText() == query)
    Swag.require(match.x >= viewport.x)
    Swag.require(match.right() <= viewport.right())
}

// A repeating literal keeps its non-overlapping offsets across the file read boundary.
#test
{
    let fileName = Testing.tempFilePath("scope-find-overlap-", ".txt")
    defer discard catch File.delete(fileName)
    const First = ViewerWindow.SearchChunkSize - 35
    var bytes: Array!{u8}
    bytes.resize(First + 61)
    for ref byte in bytes.toSlice()[until First]
    {
        deref byte = ' '
    }

    for ref byte in bytes.toSlice()[First to]
    {
        deref byte = 'a'
    }

    expect File.writeAllBytes(fileName, bytes.toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    window.showSearch()
    window.searchBox.setText("aaa")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 20)
    for match, index in window.searchMatches
    {
        Swag.require(match.offset == First + index * 3 and match.length == 3)
    }

    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("a{7}$")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].offset == First + 54)
}

// Anchors and whole words are matched on decoded UTF-16 while results keep their file offsets.
#test
{
    let path = Testing.tempFilePath("scope-find-utf16-", ".txt")
    defer discard catch File.delete(path)
    let bytes = expect Text.encode("Été xété été!", .Utf16Le, includeBom: true)
    expect File.writeAllBytes(path, bytes.toSlice())

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.setSearchOption(ViewerCommands.WholeWord)
    window.searchBox.setText("^été")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].offset == 2)

    window.searchBox.setText("été")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 2)
    Swag.require(window.searchMatches[0].offset == 2 and window.searchMatches[0].length == 6)
    Swag.require(window.searchMatches[1].offset == 20 and window.searchMatches[1].length == 6)

    window.searchBox.setText("^|été")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].offset == 20)
}

// Replacing or cancelling an in-flight regexp must never publish matches for the old query.
#test
{
    let path = Testing.tempFilePath("scope-find-queries-", ".txt")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "first second third")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("f.rst")
    Swag.require(window.searchTimer != null and not window.searchStream.isOpen())
    window.searchBox.setText("s.cond")
    window.searchBox.setText("th.rd")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchMatches[0].offset == 13)

    window.searchBox.setText("f.rst")
    window.cancelSearch()
    host.fireTimers()
    Swag.require(window.searchCancelled and window.searchMatches.isEmpty())

    window.searchBox.setText("(")
    completeFind(ref host, window)
    Swag.require(window.searchCountLabel.text() == "!" and not window.searchBox.isValid())

    window.searchBox.setText("does not occur")
    completeFind(ref host, window)
    Swag.require(window.searchCountLabel.text() == "0/0" and window.searchBox.isValid())
}

// A file above the regex input limit reports the limit, even when its prefix has a match.
#[Swag.TestTag("stress")]
#test
{
    let path = Testing.tempFilePath("scope-find-large-regex-", ".txt")
    defer discard catch File.delete(path)
    var file = expect File.open(path, .CreateNew, .Write, .Read)
    const Line = "This line contains the word target.\n"
    for 512
    {
        expect file.writeAll(cast([..] const u8, Line))
    }

    discard expect file.seek(.Begin, FileRegexSearch.SourceByteLimit)
    expect file.writeAll(cast([..] const u8, "x"))
    file.close()

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("target")
    completeFind(ref host, window)
    let size    = StrConv.toDisplaySize(FileRegexSearch.SourceByteLimit)
    let message = Format.toString(appStrings().ui_SearchRegexSourceLimit, size)
    Swag.require(window.searchCountLabel.text() == "!" and window.searchCountLabel.toolTip == message)
    Swag.require(window.searchMatches.isEmpty())
}

// Find uses the matched text to paint a regexp occurrence in rendered documents.
#test
{
    for extension in [".md", ".html"]
    {
        let fileName = Testing.tempFilePath("scope-find-rendered-", extension)
        defer discard catch File.delete(fileName)
        let source = extension == ".md" ? "# Letters\n\n**alpha7** and alpha88\n" :
                     "<!doctype html><html><body><p><strong>alpha7</strong> and alpha88</p></body></html>"
        discard expect File.writeAllText(fileName, source)

        var host: HeadlessHost
        let window = framedViewerWindow(ref host, fileName, false)
        window.showSearch()
        window.setSearchOption(ViewerCommands.RegularExpression)
        window.searchBox.setText("alpha[0-9]+")
        completeFind(ref host, window)
        let deadline = Time.monotonicMilliseconds() + 10_000
        while (window.searchMatches.count != 2 or
               window.searchCountLabel.text() != "1/2" or
               not window.searchOverlay.isLocallyVisible()) and
              Time.monotonicMilliseconds() < deadline
        {
            host.fireTimers()
            discard host.render(window)
            Threading.Thread.sleep(1_ms)
        }

        Swag.require(window.searchMatches.count == 2 and window.searchCountLabel.text() == "1/2",
                     Format.toString("% search: % matches, readout '%', complete %, error '%'",
                                     extension,
                                     window.searchMatches.count,
                                     window.searchCountLabel.text(),
                                     window.searchComplete,
                                     window.searchError))
        Swag.require(window.searchOverlay.isLocallyVisible(), extension)
        window.findNext()
        Swag.require(window.searchIndex == 1 and window.searchCountLabel.text() == "2/2")
    }
}

// A rendered viewer can reveal a search match after the host reuses its path buffer.
#test
{
    for extension in [".md", ".html"]
    {
        let isMarkdown = extension == ".md"
        let fileName   = Testing.tempFilePath("scope-find-source-", extension)
        defer discard catch File.delete(fileName)
        let source = isMarkdown ? "# alpha7\n" : "<p>alpha7</p>"
        discard expect File.writeAllText(fileName, source)

        var host: HeadlessHost
        host.setup(640, 360)
        defer host.shutdown()

        var hostPath = String.from(fileName)
        let plugin   = isMarkdown ? MarkdownText.viewerPlugin() : Html.viewerPlugin()
        let session  = openTestViewer(plugin, ref host.root, hostPath)
        hostPath.clear()

        let match = Viewer.SearchMatch{offset: isMarkdown ? 2 : 3, length: 6}
        Swag.require(session.revealMatch!(match, "alpha[0-9]+"), extension)
    }
}

// The table's search callbacks follow the displayed row order after sorting.
#test
{
    var document = expect Table.parseDocument("Name,Quantity\nTarget A,28\nTarget B,4\nTarget C,19\n", ',')

    var host: HeadlessHost
    host.setup(900, 600)
    let view = Table.Panel.createDocument(ref host.root, #move document)
    view.dockStyle = .Center
    host.root.applyLayout()
    view.sortBy(1)
    var matches: Array!{Viewer.SearchMatch}
    view.collectMatches("Target", {}, ref matches)
    Swag.require(matches.count == 3)
    for row, index in [1_u64, 2, 0]
    {
        Swag.require(matches[index].major == row and view.revealMatch(matches[index], "Target"))
        Swag.require(view.searchRow == row and view.list.focusIndex == index)
    }
}

// Find started while EPUB reloads keeps polling until the book can answer.
#test
{
    var host: HeadlessHost
    host.setup(900, 600)
    let window   = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    var fileName = scopeTestFixturePath("epub/navigation.epub")
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*Epub.Panel, window.currentView)

    var entered = Sync.Event.create()
    var release = Sync.Event.create()
    view.load.start(func|view, ref fileName, ref entered, ref release|()->Epub.Book fail
    {
        entered.signal()
        discard try release.waitFor(5_s)
        return try Epub.Book.load(fileName, func|view|(progress) { view.publishLoadingProgress(progress) })
    },
                    view)
    defer release.signal()
    Swag.require(expect entered.waitFor(5_s))
    Swag.require(view.load.isPending())
    window.showSearch()
    window.searchBox.setText("Paragraph 0.")
    Swag.require(window.searchTimer != null and not window.searchComplete)
    release.signal()
    completeViewerBackgroundLoad(ref host, ref view.load)
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 2 and window.searchCountLabel.text() == "1/2")
}

// Windows shell folder descriptions are UTF-16 INI documents. Search must select the actual occurrence.
#test
{
    let file = Testing.tempFilePath("scope-music-", ".ini")
    defer discard catch File.delete(file)
    let prefix = "\r\n[.ShellClassInfo]\r\nInfoTip=Musique 🎵\r\n"
    let source = Format.toString("%IconResource=shell32.dll\r\n[LocalizedFileNames]\r\nItem=shell32.dll\r\n", prefix)
    let bytes  = expect Text.encode(source, .Utf16Le, includeBom: true)
    expect File.writeAllBytes(file, bytes.toSlice())
    var entry = ExplorerEntry{name: "desktop.ini", path: file, size: bytes.count}
    Swag.require(probeEntry(ref entry) and entry.lines == 6)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, file, true)
    Swag.require(window.currentView is Code.Panel)
    let view = assume cast(*Code.Panel, window.currentView)
    Swag.require(view.encoding == .Utf16Le and view.languageName == "Configuration")
    window.showSearch()
    window.searchBox.setText("shell32.dll")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count == 2)
    let first = expect Text.encode(Format.toString("%IconResource=", prefix), .Utf16Le, includeBom: true)
    Swag.require(window.searchMatches[0].offset == first.count and window.searchMatches[0].length == 22)
    Swag.require(view.editor.selectedText() == "shell32.dll")
    host.click(window.searchNext.surfaceRect().center())
    Swag.require(view.editor.selectedText() == "shell32.dll" and view.editor.cursorLogicalLineIndex() == 5)
    host.keyPress(.G, .Control)
    Swag.require(window.lens.isOpen())
    window.lens.setQuery(":4:5")
    host.finishAnimations()
    let line = unwrap window.lens.chosenEntry()
    Swag.require(line.commandId() == ViewerCommands.RevealOffset)
    window.lens.runChosen()
    host.pumpPostedEvents()
    Swag.require(view.editor.cursorLogicalLineIndex() == 3 and view.editor.cursorLogicalCharPos() == 4)
}

// Markdown and the other viewers reserve a strip for find; its arrows act on the document.
#test
{
    var host: Testing.HeadlessHost
    host.setup(960, 680)

    let fileName = Path.combine(testSourceRoot(#curlocation), "fixtures/md/comprehensive.md")
    var index    = createViewerPluginRegistry()
    let window   = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.resize(960, 680)
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    window.applyLayout()

    window.showSearch()
    let area = window.documentArea()
    let top  = window.stripInset() + window.themeMetrics().floating_Inset * 0.5
    Swag.require(window.searchBar.position.bottom() <= area.y + window.currentView!.padding.y)
    Swag.require(window.searchBar.position.y >= top - 1)
    Swag.require(window.searchBar.backgroundStyle == .Transparent)
    Swag.require(window.searchCloseButton.isVisible())

    window.searchBox.setText("Heading")
    completeFind(ref host, window)
    Swag.require(window.searchMatches.count > 1 and
                 window.searchNext.isEnabled() and
                 window.searchPrevious.isEnabled())
    host.click(window.searchNext.surfaceRect().center())
    Swag.require(window.searchIndex == 1)
    host.click(window.searchPrevious.surfaceRect().center())
    Swag.require(window.searchIndex == 0)

    // A changed option must appear checked in the next search menu.
    Swag.require(window.searchOptionsButton.isVisible() and window.searchOptionsButton.isEnabled())
    window.setSearchOption(ViewerCommands.MatchCase)
    Swag.require(window.searchMatchCaseOption)
    completeFind(ref host, window)

    let menu = window.createSearchOptionsMenu()
    var matchCaseChecked = false
    for maybeItem in menu.items
    {
        let item = unwrap maybeItem
        if item.id != ViewerCommands.MatchCase
        {
            continue
        }

        Swag.require(item.checked)
        matchCaseChecked = true
    }

    Swag.require(matchCaseChecked)
}

// A colon and a number in the lens move a text or a code reader to that line: the caret stands
// at its start and the line is in view, however far down the file it is.
#test
{
    for extension in [".txt", ".swg"]
    {
        let fileName = Testing.tempFilePath("scope-lens-line-", extension)
        defer discard catch File.delete(fileName)
        var source: String
        for i in 600
        {
            source += Format.toString("// Line % of a file longer than the view.\n", i + 1)
        }

        discard expect File.writeAllText(fileName, source)

        var host: HeadlessHost
        let window = framedViewerWindow(ref host, fileName, extension == ".txt")
        window.lens.open(":450")
        host.finishAnimations()
        let section = unwrap window.lens.results.sections[0]
        Swag.require(section.entries[0].title == Format.toString(appStrings().lens_GoToLine, 450))
        window.lens.runChosen()
        host.pumpPostedEvents()
        host.finishAnimations()

        let view = window.instances[window.activeChoiceIndex].view
        var editor: *RichEditCtrl
        if extension == ".txt"
        {
            let text = assume cast(*PlainText.Panel, view)
            completeTextReads(ref host, text)
            Swag.require(text.currentLine() == 450, Format.toString("line %", text.currentLine()))
            editor = text.editor
        }
        else
        {
            let code = assume cast(*Code.Panel, view)
            discard host.render(code)
            Swag.require(code.editor.cursorLogicalLineIndex() == 449, Format.toString("line %", code.editor.cursorLogicalLineIndex() + 1))
            editor = code.editor
        }

        Swag.require(editor.cursorLogicalCharPos() == 0)
        let caret = editor.cursorDisplayPosition(editor.selectionStart())
        let top   = editor.scrollPosition().y
        Swag.require(caret.y > top and caret.y <= top + editor.paddedClientRect().height, "the line is out of view")

        // A column after a second colon places the caret on that character of the line; one past
        // its end stops at the end, and the row says so.
        for typed, index in [":451:4", ":452:999"]
        {
            window.lens.open(typed)
            host.finishAnimations()
            let columns = unwrap window.lens.results.sections[0]
            let column  = index == 0 ? 4_u64 : 44
            Swag.require(columns.entries[0].title == Format.toString(appStrings().lens_GoToLineColumn, 451 + index, column), columns.entries[0].title)
            window.lens.runChosen()
            host.pumpPostedEvents()
            host.finishAnimations()
            if extension == ".txt"
            {
                completeTextReads(ref host, assume cast(*PlainText.Panel, view))
            }
            else
            {
                discard host.render(unwrap view)
            }

            Swag.require(editor.cursorLogicalLineIndex() == 450 + index or extension == ".txt")
            Swag.require(editor.cursorLogicalCharPos() == column - 1, Format.toString("column %", editor.cursorLogicalCharPos() + 1))
        }
    }
}

// Plain-text positions use the selected decoder, and byte offsets land on a character boundary.
#test
{
    let fileName = Testing.tempFilePath("scope-lens-text-position-", ".txt")
    defer discard catch File.delete(fileName)
    let bytes = [0xFF_u8, 0xFE_u8,
                 'o'_u8, 0, 'n'_u8, 0, 'e'_u8, 0, 10, 0,
                 0xE9, 0, '!'_u8, 0, 10, 0,
                 'l'_u8, 0, 'a'_u8, 0, 's'_u8, 0, 't'_u8, 0]
    discard expect File.writeAllBytes(fileName, bytes)

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    let view   = assume cast(*PlainText.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.encoding == .Utf16Le)

    window.lens.open(":3:2")
    host.finishAnimations()
    let column = unwrap window.lens.results.sections[0]
    Swag.require(column.entries[0].title == Format.toString(appStrings().lens_GoToLineColumn, 3, 2))
    window.lens.runChosen()
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    Swag.require(view.residentStart == 16 and view.currentLine() == 3)
    Swag.require(view.editor.cursorLogicalCharPos() == 1)
    Swag.require(Utf8.contains(view.detailsText().toSlice(), Format.toString(PlainText.texts().ui_CurrentColumn, 2).toSlice()))
    Swag.require(Utf8.contains(view.detailsText().toSlice(), Format.toString(PlainText.texts().ui_CurrentByte, "12").toSlice()))

    window.lens.open(":0d12")
    host.finishAnimations()
    let offset = unwrap window.lens.results.sections[0]
    Swag.require(offset.entries[0].title == Viewer.jumpRowText(appStrings().lens_GoToOffset, "0xC", "0d12"))
    window.lens.runChosen()
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    let offsetPosition = Format.toString("start %, line %, column %",
                                         view.residentStart,
                                         view.currentLine(),
                                         view.editor.cursorLogicalCharPos())
    Swag.require(view.residentStart == 10 and view.currentLine() == 2 and view.editor.cursorLogicalCharPos() == 1,
                 offsetPosition)

    window.lens.open(":50%")
    host.finishAnimations()
    let percent = unwrap window.lens.results.sections[0]
    Swag.require(percent.entries[0].title == Viewer.jumpRowText(appStrings().lens_GoToOffset, "0xA", "50%"))
    window.lens.runChosen()
    host.pumpPostedEvents()
    completeTextReads(ref host, view)
    Swag.require(view.residentStart == 10)
}

// A viewer that fails while the lens is open takes its rows with it. The lens asks the error
// surface that replaced it, which offers none, instead of keeping commands that would run on the
// viewer that is gone.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("txt/sample.txt"), false)
    window.openFile(scopeTestFixturePath("xlsx/damaged.xlsx"))
    completeViewerWindowClassification(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "xlsx")

    window.lens.open()
    let workbook = Xlsx.texts().ui_Name
    var listed   = false
    for section in window.lens.results.sections where section and section.label == workbook
    {
        listed = true
    }

    Swag.require(listed)

    completeQueuedViewerFile(ref host, window)
    Swag.require(window.lens.isOpen() and not window.instances[window.activeChoiceIndex].failureReason.isEmpty())
    for section in window.lens.results.sections where section
    {
        Swag.require(section.label != workbook)
    }

    window.lens.close()
}

// The lens finds the lines of the open file as the file is now: each line holding the query once,
// led by its number, and `:` with a number the start of that line. A reload reads the file again.
#test
{
    func inFile(window: *ViewerWindow)->maybe *Lens.Section
    {
        for section in window.lens.results.sections where section!.label == appStrings().lens_InFile
        {
            return section
        }

        return null
    }

    let fileName = Testing.tempFilePath("scope-lens-reload-", ".txt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "first ALPHA alpha\r\nsecond beta\r\nthird alpha\r\n")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, fileName, true)
    window.lens.open("alpha")
    host.finishAnimations()
    let found = unwrap inFile(window)
    Swag.require(found.count == 2 and found.entries.count == 2)
    Swag.require(found.entries[0].lead == "1" and found.entries[0].title == "first ALPHA alpha")
    Swag.require(found.entries[1].lead == "3" and found.entries[1].title == "third alpha")
    window.lens.close()
    host.finishAnimations()

    window.lens.open(":4")
    host.finishAnimations()
    Swag.require((unwrap inFile(window)).entries[0].title == Format.toString(appStrings().lens_GoToLine, 4))
    window.lens.close()
    host.finishAnimations()

    window.lens.open(":5")
    host.finishAnimations()
    Swag.require(inFile(window) == null)
    window.lens.close()
    host.finishAnimations()

    discard expect File.writeAllText(fileName, "beta\nalpha first\nalpha\nmore\nlast\n")
    window.reloadCurrentFile()
    completeQueuedViewerFile(ref host, window)
    window.lens.open("alpha")
    host.finishAnimations()
    let reloaded = unwrap inFile(window)
    Swag.require(reloaded.count == 2 and reloaded.entries[0].lead == "2" and reloaded.entries[1].lead == "3")
    window.lens.close()
    host.finishAnimations()

    window.lens.open(":5")
    host.finishAnimations()
    Swag.require((unwrap inFile(window)).entries[0].title == Format.toString(appStrings().lens_GoToLine, 5))
    window.lens.close()
    host.finishAnimations()
}

// A search that found nothing in a document of pictures of pages says why: there are no words to
// find, not none that match. A document with text keeps the plain answer.
#test
{
    for name, index in ["pdf/jpeg.pdf", "pdf/sample.pdf"]
    {
        var host: HeadlessHost
        host.setup(960, 680)
        let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
        window.resize(960, 680)
        window.openFile(scopeTestFixturePath(name))
        completeQueuedViewerFile(ref host, window)
        window.applyLayout()

        window.showSearch()
        window.searchBox.setText("qqzzxx")
        completeFind(ref host, window)
        Swag.require(window.searchComplete and window.searchMatches.isEmpty())
        let toolTip = window.searchCountLabel.toolTip.toString()
        if index == 0
        {
            Swag.require(Utf8.contains(toolTip, PdfDocument.texts().ui_NoTextLayer), toolTip)
        }
        else
        {
            Swag.require(toolTip == appStrings().ui_NoMatch, toolTip)
        }
    }
}

// A count of matches over a document some pages of which hold no text says what it leaves out.
#test
{
    var host: HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(scopeTestFixturePath("pdf/mixed-text-scan.pdf"))
    completeQueuedViewerFile(ref host, window)
    window.applyLayout()

    window.showSearch()
    window.searchBox.setText("alpha")
    completeFind(ref host, window)
    Swag.require(window.searchComplete and window.searchMatches.count == 1)
    Swag.require(window.searchCountLabel.text() == "1/1*")
    let toolTip = window.searchCountLabel.toolTip.toString()
    Swag.require(Utf8.contains(toolTip, Format.toString(PdfDocument.texts().ui_OneNoText, 2).toString()), toolTip)
}

// Text extraction and search keep using the reader's snapshot after its source path is removed.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-pdf-unreadable-", ".pdf")
    defer discard catch File.delete(fileName)
    var document = Pdf.Document.create()
    var page     = Pdf.Page.create(320, 220)
    page.addText("lost words", 32, 28, 24, Color.fromArgb(Argb.Black))
    document.addPage(#move page)
    expect document.save(fileName)

    var host: HeadlessHost
    host.setup(960, 680)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.resize(960, 680)
    window.openFile(fileName)
    completeQueuedViewerFile(ref host, window)
    let view = assume cast(*PdfDocument.Panel, window.instances[window.activeChoiceIndex].view)
    view.pdfView.extractText()
    expect File.delete(fileName)
    var attempts = 0
    while not view.pdfView.textCoverage().complete and attempts < 5_000
    {
        Threading.Thread.sleep(1_ms)
        host.pump()
        attempts += 1
    }

    host.pump()
    let coverage = view.pdfView.textCoverage()
    Swag.require(not File.exists(fileName))
    Swag.require(coverage.complete and coverage.pictures == 0 and coverage.unreadable == 0)

    window.showSearch()
    window.searchBox.setText("lost")
    completeFind(ref host, window)
    Swag.require(window.searchComplete and window.searchMatches.count == 1)
    Swag.require(window.searchCountLabel.text() == "1/1")
}
