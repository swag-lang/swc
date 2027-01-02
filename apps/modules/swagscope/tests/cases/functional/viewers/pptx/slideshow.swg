#global private

using Core, Gui, Viewers

func writeSlideShowDeck()->String
{
    const Order         = """

        <p:presentation><p:sldIdLst>
        <p:sldId id="256" r:id="first"/><p:sldId id="257" r:id="middle"/><p:sldId id="258" r:id="last"/>
        </p:sldIdLst></p:presentation>

        """
    const Relationships = """

        <Relationships>
        <Relationship Id="first" Type="relationships/slide" Target="slides/first.xml"/>
        <Relationship Id="middle" Type="relationships/slide" Target="slides/middle.xml"/>
        <Relationship Id="last" Type="relationships/slide" Target="slides/last.xml"/>
        </Relationships>

        """
    const Slide         = "<p:sld><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>%</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"
    let first    = Format.toString(Slide, "Beginning")
    let middle   = Format.toString(Slide, "Middle")
    let last     = Format.toString(Slide, "End")
    let contents = storedZipBytes([{name: "ppt/presentation.xml", bytes: cast([..] const u8, Order)},
                                   {name: "ppt/_rels/presentation.xml.rels", bytes: cast([..] const u8, Relationships)},
                                   {name: "ppt/slides/first.xml", bytes: cast([..] const u8, first.toString())},
                                   {name: "ppt/slides/middle.xml", bytes: cast([..] const u8, middle.toString())},
                                   {name: "ppt/slides/last.xml", bytes: cast([..] const u8, last.toString())}])
    let fileName = Testing.tempFilePath("scope-slide-show-", ".pptx")
    discard expect File.writeAllBytes(fileName, contents.toSlice())
    return fileName
}

// A slide show starts on the selected slide, turns both ways, and Escape keeps the slide reached.
#test
{
    let fileName = writeSlideShowDeck()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let deck   = expect cast(*Pptx.Panel, window.currentView)
    deck.showSlide(1)
    window.viewerFocusTarget()?.setFocus()

    host.keyPress(.P, .Control | .Shift)
    host.pump()
    Swag.require(window.fullScreen and window.presents(deck) and deck.presenting and deck.slide == 1)

    // The slide takes the whole panel, without the insets of the reading view.
    let shown = deck.view!.position
    let area  = deck.clientRect()
    Swag.require(Math.abs(shown.width - area.width) < 2 or Math.abs(shown.height - area.height) < 2)

    host.keyPress(.Right)
    Swag.require(deck.slide == 2)
    host.keyPress(.Left)
    Swag.require(deck.slide == 1)
    host.keyPress(.Space)
    Swag.require(deck.slide == 2)
    host.keyPress(.Back)
    Swag.require(deck.slide == 1)
    host.keyPress(.Home)
    Swag.require(deck.slide == 0)
    host.keyPress(.End)
    Swag.require(deck.slide == 2)
    host.keyPress(.PageUp)
    Swag.require(deck.slide == 1)

    host.keyPress(.Escape)
    host.pump()
    Swag.require(not window.fullScreen and not window.presents(deck) and not deck.presenting and deck.slide == 1)
}

// The show is one named command: the lens lists it with its keys, it shows slides over speaker notes,
// and it gives back the notes and the full screen that it started from.
#test
{
    let fileName = writeSlideShowDeck()
    defer discard catch File.delete(fileName)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let deck   = expect cast(*Pptx.Panel, window.currentView)
    deck.showSlide(2)
    deck.showNotes()
    window.setFullScreen(true)

    window.lens.open(">Slide Show")
    var listed = false
    for section in window.lens.results.sections where section
    {
        for ref entry in section.entries where entry.bindId == "scope.pptx.presentation"
        {
            Swag.require(not entry.disabled and entry.defaultKey.key == .P)
            Swag.require(entry.defaultKey.modifiers == (.Control | .Shift))
            listed = true
        }
    }

    Swag.require(listed)
    window.lens.close()
    window.sendCommandEvent("scope.pptx.presentation")
    Swag.require(window.presents(deck) and deck.presenting and not deck.notesMode and deck.slide == 2)

    deck.sendCommandEvent("scope.pptx.presentation")
    Swag.require(window.fullScreen and not window.presents(deck) and deck.notesMode and deck.slide == 2)

    deck.sendCommandEvent("scope.pptx.presentation")
    window.sendCommandEvent(ViewerCommands.FullScreen)
    Swag.require(window.fullScreen and not window.presents(deck) and deck.notesMode)
    window.setFullScreen(false)
}

// OpenDocument decks share the show; drawings do not offer it.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odp/watershed.odp"), false)
    let deck   = expect cast(*Pptx.Panel, window.currentView)
    deck.sendCommandEvent("scope.pptx.presentation")
    Swag.require(window.presents(deck) and window.fullScreen)
    window.sendCommandEvent(ViewerCommands.Dismiss)
    Swag.require(not window.fullScreen and deck.slide == 0)

    var drawingHost: Testing.HeadlessHost
    let drawingWindow = framedViewerWindow(ref drawingHost, scopeTestFixturePath("odg/shapes.odg"), false)
    let drawing       = expect cast(*Pptx.Panel, drawingWindow.currentView)
    Swag.require(not drawing.canStartSlideShow() and drawing.slideShowButton == null)
}
