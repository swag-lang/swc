#global private

using Core, Pixel, Gui, Viewers

// Builds the Swag document the highlighting test lexes.
//
// This one fixture is written at run time instead of being stored under `datas`: the compiler
// collects every '.swg' below `src` with no exception for a test folder, so a file keeping the
// extension the lexer is selected by would be compiled into the viewer and would publish its
// declarations as part of it.
func swagSampleSource()->String
{
    var result: #returntype
    result += "#global public\n"
    result += "\n"
    result += "using Core\n"
    result += "\n"
    result += "// Swag lexer verification fixture.\n"
    result += "func answer(value: u32)->u32\n"
    result += "{\n"
    result += "    let doubled = value * 2\n"
    result += "    if doubled > 40 {\n"
    result += "        return doubled + 2\n"
    result += "    }\n"
    result += "    return 0\n"
    result += "}\n"
    return result
}

#[Swag.TestTag("golden")]
#test
{
    let source   = swagSampleSource()
    let fileName = goldenTempFile("scope-code.swg")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    let view = Code.Panel.create(ref host.root, fileName)
    view.setZoom(150)
    Swag.require(view.zoomPercent == 150)
    view.setZoom(100)
    view.resize(640, 360)
    view.applyLayout()
    view.editor.lexAll()

    // RichEdit stores logical line breaks as LF, which is what the document was written with.
    let content  = view.editor.textAndStyles()
    let expected = source.toRuneArray()
    Swag.require(Utf8.fromUnicode(content.text.toSlice()) == Utf8.fromUnicode(expected.toSlice()))
    var colored: bool
    for style in content.styles where style != 0
    {
        colored = true
        break
    }

    Swag.require(colored)

    var image = host.renderSettled(view)
    assertScopeImageGolden(ref image, "viewer.code.document")
}

// The lens as a reader meets it over a code file: opened empty, then typed into, then asked for
// actions with `>`.
#[Swag.TestTag("golden")]
#test
{
    let fileName = goldenTempFile("scope-lens.swg")
    defer discardIsolatedScopeFixture(fileName)
    discard expect File.writeAllText(fileName, swagSampleSource())

    var host: Testing.HeadlessHost
    host.setup(1100, 700)
    shipFrame(ref host)
    host.app.setAppIcon(expect Image.decode(".png", AppIcon))
    var index  = createViewerPluginRegistry()
    let window = ViewerWindow.create(ref host.surfaceWnd, #move index)
    window.resize(1100, 700)
    window.openFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    window.applyLayout()
    host.settleAnimations(window, 4)

    for query, i in ["", "doub", ">"]
    {
        window.lens.open(query)
        host.finishAnimations()

        if i == 2
        {
            Swag.require(window.lens.results.sections.count > 0)
            Swag.require(window.lens.results.sections[0]!.entries.count > 0)
            window.lens.setQuery(">")
        }

        // Typed into, the lens answers first with the lines of the file that hold the query.
        if i == 1
        {
            let first = unwrap window.lens.results.sections[0]
            Swag.require(first.label == appStrings().lens_InFile and first.count >= 1)
            Swag.require(Utf8.contains(first.entries[0].title.toString(), "doubled") and first.entries[0].lead.length)
        }

        var image = host.render(window)
        assertScopeImageGolden(ref image, i == 0 ? "showcase.lens.empty" : (i == 1 ? "showcase.lens.query" : "showcase.lens.actions"))
        window.lens.close()
        host.finishAnimations()
    }

    // A colon and a number go to that line.
    window.lens.open(":3")
    host.finishAnimations()
    let goTo = unwrap window.lens.results.sections[0]
    Swag.require(goTo.label == appStrings().lens_InFile and goTo.entries[0].title == Format.toString(appStrings().lens_GoToLine, 3))
    window.lens.close()
    host.finishAnimations()
}

// The caret beside a brace frames it with its partner.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("cpp/field-station.cpp"), light: false)
    defer host.shutdown()

    let view  = assume cast(*Code.Panel, window.currentView)
    let brace = view.editor.cursorFromLogicalPosition(7, 0)
    view.editor.setSelection(brace, brace)
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.code.brackets.encre")
}

// The open outline of a source file marks the function being read, and the reading line names it.
#[Swag.TestTag("golden")]
#test
{
    var host: Testing.HeadlessHost
    let window = openFramedViewerWindow(ref host, scopeTestFixturePath("cpp/field-station.cpp"), light: true)
    defer host.shutdown()

    let view    = assume cast(*Code.Panel, window.currentView)
    let outline = unwrap view.symbolOutline
    outline.toggle.setChecked(true)
    outline.toggle.sigCheckedChanged.call(outline.toggle)
    window.applyLayout()
    for _ in 3
    {
        view.sendCommandEvent("scope.code.nextSymbol")
        host.pumpPostedEvents()
    }

    Swag.require(view.editor.selectedText() == "needsReview")
    var image = host.renderSettled(window)
    assertScopeImageGolden(ref image, "viewer.code.outline.paper")
}
