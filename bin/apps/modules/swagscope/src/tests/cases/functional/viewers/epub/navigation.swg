#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing, Viewers

func pageListEpub()->String
{
    const Container     = """<?xml version="1.0"?><container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"""
    const Package       = """<package><metadata/><manifest>
                   <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                   <item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
                   <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/>
                   </manifest><spine><itemref idref="one"/><itemref idref="two"/></spine></package>"""
    const Navigation    = """<html><body><nav epub:type="toc"><ol>
                       <li><a href="one.xhtml">One</a></li><li><a href="two.xhtml">Two</a></li>
                       </ol></nav><nav epub:type="page-list"><ol>
                       <li><a href="one.xhtml#page-one">i</a></li>
                       <li><a href="two.xhtml#page-two">1</a></li>
                       </ol></nav></body></html>"""
    const FirstChapter  = "<html><body><p id=\"page-one\">First printed page</p></body></html>"
    const SecondChapter = "<html><body><p id=\"page-two\">Second printed page</p></body></html>"
    let bytes = storedZipBytes([{name: "mimetype", bytes: cast([..] const u8, "application/epub+zip")},
                                {name: "META-INF/container.xml", bytes: cast([..] const u8, Container)},
                                {name: "book.opf", bytes: cast([..] const u8, Package)},
                                {name: "nav.xhtml", bytes: cast([..] const u8, Navigation)},
                                {name: "one.xhtml", bytes: cast([..] const u8, FirstChapter)},
                                {name: "two.xhtml", bytes: cast([..] const u8, SecondChapter)}])
    let fileName = Testing.tempFilePath("scope-epub-pages-", ".epub")
    expect File.writeAllBytes(fileName, bytes.toSlice())
    return fileName
}

// EPUB 2 and EPUB 3 expose the same authored titles, nesting, order and fragment destinations.
#test
{
    for name in ["epub/navigation.epub", "epub/navigation-ncx.epub"]
    {
        let book = expect Epub.Book.load(scopeTestFixturePath(name))
        Swag.require(book.navigation.failure.isEmpty())
        Swag.require(book.navigation.entries.count == 3)
        let entries = book.navigation.entries.toSlice()
        Swag.require(entries[0].title == "First & foremost" and entries[0].chapter == 0)
        Swag.require(entries[1].title == "A quiet passage" and entries[1].level == 2)
        Swag.require(entries[1].chapter == 0 and entries[1].fragment == "passage")
        Swag.require(entries[2].chapter == 1 and entries[2].fragment == "arrival")
    }
}

// The real Gutenberg publication's navigation is usable, including nested sections.
#test
{
    let book = expect Epub.Book.load(scopeTestFixturePath("epub/christmas-carol.epub"))
    Swag.require(book.navigation.failure.isEmpty())
    var linked = 0_u64
    var nested = 0_u64
    for entry in book.navigation.entries
    {
        if entry.chapter != Swag.U64.Max
        {
            linked += 1
        }

        if entry.level > 1
        {
            nested += 1
        }
    }

    Swag.require(linked > 10 and nested > 0)
}

// Encoded Unicode and spaces are decoded without permitting a URL to leave the package.
#test
{
    let entry = Epub.NavigationEntry.resolve("OPS/nav/toc.xhtml", "../chapters/part%20one.xhtml#caf%C3%A9")
    Swag.require(entry.path == "OPS/chapters/part one.xhtml" and entry.fragment == "café")
    let same = Epub.NavigationEntry.resolve("OPS/part.xhtml", "#end")
    Swag.require(same.path == "OPS/part.xhtml" and same.fragment == "end")
    let punctuated = Epub.NavigationEntry.resolve("OPS/part.xhtml", "#section:part")
    Swag.require(punctuated.path == "OPS/part.xhtml" and punctuated.fragment == "section:part")
    for reference in ["https://example.org/a", "file:///tmp/private", "//host/a", "../../../secret",
                      "../%2e%2e/../secret", "%2fetc/passwd", "%5csecret", "%66ile:secret", "bad%QQ"]
    {
        let blocked = Epub.NavigationEntry.resolve("OPS/nav.xhtml", reference)
        Swag.require(blocked.path.isEmpty())
    }
}

// Landmarks stay distinct from the table of contents, and only local spine destinations bind.
#test
{
    let source     = """<html><body><nav epub:type="landmarks"><ol>
                    <li><a href="a.xhtml#section">Landmark</a></li>
                    <li><a href="https://example.org/">External</a></li>
                    <li><a href="../../../secret">Outside the book</a></li>
                    </ol></nav>
                    <nav epub:type="toc"><ol><li><a href="one.xhtml">One <span>chapter</span></a></li></ol></nav>
                    <script>ignored</script></body></html>"""
    var navigation = expect Epub.Navigation.parse(source, "OPS/nav.xhtml", false)
    Swag.require(navigation.entries.count == 1 and navigation.entries[0].title == "One chapter")
    Swag.require(navigation.landmarks.count == 3)
    Swag.require(navigation.landmarks[0].title == "Landmark" and
                 navigation.landmarks[0].path == "OPS/a.xhtml" and
                 navigation.landmarks[0].fragment == "section" and
                 navigation.landmarks[0].landmark)
    Swag.require(navigation.landmarks[1].path.isEmpty() and navigation.landmarks[2].path.isEmpty())

    var chapters: Array!{Epub.Chapter}
    var chapter:  Epub.Chapter
    chapter.path = "OPS/a.xhtml"
    chapters.add(#move chapter)
    navigation.bind(chapters.toSlice())
    Swag.require(navigation.landmarks[0].chapter == 0)
    Swag.require(navigation.landmarks[1].chapter == Swag.U64.Max and
                 navigation.landmarks[2].chapter == Swag.U64.Max)
}

// EPUB 3 print page labels remain separate from the table of contents and bind to spine fragments.
#test
{
    let source     = """<html><body>
                 <nav epub:type="toc"><ol><li><a href="chapter.xhtml">Chapter</a></li></ol></nav>
                 <nav epub:type="page-list"><ol>
                   <li><a href="chapter.xhtml#page-iii">iii</a></li>
                   <li><a href="chapter.xhtml#page-1">1</a></li>
                   <li><a href="https://example.org/2">2</a></li>
                 </ol></nav></body></html>"""
    var navigation = expect Epub.Navigation.parse(source, "OPS/nav.xhtml", false)
    Swag.require(navigation.entries.count == 1 and navigation.landmarks.isEmpty())
    Swag.require(navigation.pages.count == 3)
    Swag.require(navigation.pages[0].pageLabel and
                 navigation.pages[0].title == "iii" and
                 navigation.pages[0].path == "OPS/chapter.xhtml" and
                 navigation.pages[0].fragment == "page-iii")
    var chapter: Epub.Chapter
    chapter.path = "OPS/chapter.xhtml"
    var chapters: Array!{Epub.Chapter}
    chapters.add(#move chapter)
    navigation.bind(chapters.toSlice())
    Swag.require(navigation.pages[0].chapter == 0 and navigation.pages[1].chapter == 0)
    Swag.require(navigation.pages[2].chapter == Swag.U64.Max)
}

// EPUB 2 NCX pageList entries resolve through pageTarget, navLabel and content.
#test
{
    let source     = """<?xml version="1.0"?><ncx><navMap><navPoint>
                 <navLabel><text>Chapter</text></navLabel><content src="chapter.xhtml"/>
                 </navPoint></navMap><pageList>
                 <pageTarget type="normal" value="1"><navLabel><text>1</text></navLabel><content src="chapter.xhtml#p1"/></pageTarget>
                 <pageTarget type="normal" value="2"><navLabel><text>2</text></navLabel><content src="chapter.xhtml#p2"/></pageTarget>
                 </pageList></ncx>"""
    let navigation = expect Epub.Navigation.parse(source, "OPS/toc.ncx", true)
    Swag.require(navigation.entries.count == 1 and navigation.pages.count == 2)
    Swag.require(navigation.pages[0].title == "1" and
                 navigation.pages[0].fragment == "p1" and
                 navigation.pages[1].title == "2" and
                 navigation.pages[1].fragment == "p2")
}

// Print page labels in a complete EPUB appear in the outline and open their spine fragments.
#test
{
    let fileName = pageListEpub()
    defer discard catch File.delete(fileName)

    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, fileName, false)
    let view   = assume cast(*Epub.Panel, window.currentView)
    Swag.require(view.contents.count == 4 and view.outline.headings.count == 4)
    Swag.require(view.outline.headings[2].title == Format.toString(Epub.texts().ui_PrintPage, "i"))
    Swag.require(view.outline.headings[3].title == Format.toString(Epub.texts().ui_PrintPage, "1"))
    view.selectContents(3)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.fragment == "page-two")
}

// Broken navigation and external entities cannot start an unbounded or external parse.
#test
{
    for source in ["<nav epub:type=\"toc\"><ol>", "<html><body></div></html>", "<!DOCTYPE html [<!ENTITY x SYSTEM 'file:///tmp/secret'>]><html/>"]
    {
        var error: Swag.Error
        discard catch Epub.Navigation.parse(source, "OPS/nav.xhtml", false) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }

    var nested: String
    for 65
    {
        nested += "<div>"
    }

    var error: Swag.Error
    discard catch Epub.Navigation.parse(nested, "OPS/nav.xhtml", false) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
}

// A table-of-contents selection can reach a passage in the current or another chapter.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let view   = assume cast(*Epub.Panel, window.currentView)
    Swag.require(view.contents.count == 4 and view.outline.headings.count == 4)
    view.selectContents(2)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.chapterLabel.text() == Viewer.pageReading(.Chapter, 1, 2))
    Swag.require(view.view != null)
    view.selectContents(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0)
    Swag.require(view.outline.headings[1].level == 2)
    view.outline.setFilter("second")
    Swag.require(view.outline.rows.count == 1)
    view.selectContents(99)
    Swag.require(view.chapter == 0)
}

// The contents mark the entry being read from the start, and follow passages, links and turns:
// an entry whose passage is above the text being read is behind the reader.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false)
    let view   = assume cast(*Epub.Panel, window.currentView)
    var chosen = 0
    view.outline.sigSelected += func|ref chosen|(_, _) { chosen += 1 }
    Swag.require(view.outline.markedTarget() == 0)

    view.followLink("one.xhtml#passage")
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.outline.markedTarget() == 1)

    // At the second chapter's start, its landmark comes before the in-chapter passage.
    view.turn(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.outline.markedTarget() == 2)
    view.followLink("two.xhtml#arrival")
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1 and view.outline.markedTarget() == 3)

    view.turn(-1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0 and view.outline.markedTarget() == 0 and chosen == 0)
}

// A closed outline does not follow the chapter as it scrolls; it marks the entry in view as it
// opens again, and follows the scroll while open. The reading line still tracks authored titles.
#test
{
    var host: HeadlessHost
    let window  = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let view    = assume cast(*Epub.Panel, window.currentView)
    let outline = view.outline
    let details = ref window.instances[window.activeChoiceIndex].details
    let prefix  = Epub.texts().ui_Name
    Swag.require(deref details == Format.toString("% · First & foremost", prefix))
    view.followLink("one.xhtml#passage")
    completeQueuedViewerFile(ref host, window)
    Swag.require(outline.markedTarget() == 1)
    Swag.require(deref details == Format.toString("% · A quiet passage", prefix))
    Swag.require(view.chapterLabel.text() == Viewer.pageReading(.Chapter, 0, 2))

    let chapter = unwrap view.view
    Swag.require(chapter.navigateToFragment("#"))
    Swag.require(outline.markedTarget() == 1 and view.readingTimer)
    host.fireTimer(view.readingTimer)
    Swag.require(not view.readingTimer and outline.markedTarget() == 1)
    Swag.require(deref details == Format.toString("% · First & foremost", prefix))
    outline.toggle.setChecked(true)
    outline.toggle.sigCheckedChanged.call(outline.toggle)
    Swag.require(outline.markedTarget() == 0)

    Swag.require(chapter.navigateToFragment("#passage"))
    Swag.require(outline.markedTarget() == 1)
    Swag.require(deref details == Format.toString("% · A quiet passage", prefix))

    view.turn(1)
    completeQueuedViewerFile(ref host, window)
    Swag.require(deref details == prefix)
    view.followLink("two.xhtml#arrival")
    completeQueuedViewerFile(ref host, window)
    Swag.require(deref details == Format.toString("% · The second chapter", prefix))
}

// Book-owned link navigation updates the chapter counter and keeps external targets local.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), false)
    let view   = assume cast(*Epub.Panel, window.currentView)
    view.followLink("two.xhtml#arrival")
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1)
    view.followLink("one.xhtml#passage")
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 0)
    for url in ["https://example.org", "../../secret.html", "missing.xhtml"]
    {
        view.followLink(url)
        Swag.require(view.chapter == 0)
    }
}

// EPUB 2's ordinary external DOCTYPE is ignored without loading its external DTD.
#test
{
    let source     = """<?xml version="1.0"?>
                    <!DOCTYPE ncx PUBLIC "-//NISO//DTD ncx 2005-1//EN" "http://www.daisy.org/z3986/2005/ncx-2005-1.dtd">
                    <ncx><navMap><navPoint><navLabel><text>Chapter</text></navLabel><content src="one.xhtml"/></navPoint></navMap></ncx>"""
    let navigation = expect Epub.Navigation.parse(source, "OPS/toc.ncx", true)
    Swag.require(navigation.entries.count == 1 and navigation.entries[0].title == "Chapter")
}

// The lens turns to a numbered chapter and its chapter rows stop at the ends of the spine.
#test
{
    var host: HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("epub/navigation.epub"), true)
    let view   = assume cast(*Epub.Panel, window.currentView)
    Swag.require(view.chapter == 0 and view.book.chapters.count == 2)

    func chapterRows(window: *ViewerWindow, host: *HeadlessHost)->{previous: bool, next: bool}
    {
        var result: #returntype
        window.lens.open()
        host.finishAnimations()
        defer
        {
            window.lens.close()
            host.finishAnimations()
        }

        for section in window.lens.results.sections
        {
            for ref entry in section!.entries
            {
                if entry.title == Epub.texts().ui_Previous
                {
                    result.previous = not entry.disabled
                }
                else if entry.title == Epub.texts().ui_Next
                {
                    result.next = not entry.disabled
                }
            }
        }

        return result
    }

    let first = chapterRows(window, ref host)
    Swag.require(not first.previous and first.next)

    window.lens.open(":2")
    host.finishAnimations()
    let section = unwrap window.lens.results.sections[0]
    Swag.require(section.entries[0].title == Format.toString(appStrings().lens_GoToChapter, 2) and section.entries[0].lead == "2")
    let arguments = CommandLine.argumentViews(section.entries[0].arguments.toSlice())
    window.sendCommandEvent(section.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    completeQueuedViewerFile(ref host, window)
    Swag.require(view.chapter == 1)

    let last = chapterRows(window, ref host)
    Swag.require(last.previous and not last.next)

    window.lens.open(":3")
    host.finishAnimations()
    Swag.require(window.lens.results.sections.isEmpty())
    window.lens.close()
    host.finishAnimations()
}
