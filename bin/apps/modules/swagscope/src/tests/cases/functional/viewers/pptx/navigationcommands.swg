#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func presentationAction(window: *ViewerWindow, id: string)->maybe *const Lens.Entry
{
    for section in window.lens.results.sections where section
    {
        for ref entry in section.entries where entry.bindId == id
        {
            return entry
        }
    }

    return null
}

// Slide commands are available by name and key, and share the transport's boundary state.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("pptx/geometry.pptx"), false)
    let deck   = expect cast(*Pptx.Panel, window.currentView)
    Swag.require(deck.slide == 0 and not deck.previousButton.isEnabled() and deck.nextButton.isEnabled())

    window.lens.open(">First Slide")
    let first = unwrap presentationAction(window, "scope.pptx.first")
    Swag.require(first.disabled and first.defaultKey.key == .Home and first.defaultKey.modifiers == .Control)
    window.lens.close()

    window.lens.open(">Last Slide")
    let last = unwrap window.lens.chosenEntry()
    Swag.require(last.bindId == "scope.pptx.last" and not last.disabled and last.defaultKey.key == .End)
    window.lens.runChosen()
    Swag.require(deck.slide == 1 and deck.previousButton.isEnabled() and not deck.nextButton.isEnabled())

    window.lens.open(">Last Slide")
    Swag.require(presentationAction(window, "scope.pptx.last")!.disabled)
    window.lens.close()
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Home, .Control)
    Swag.require(deck.slide == 0)
}

// Draw uses page wording in the active language, with the same keys as a slide deck.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("odg/shapes.odg"), true)
    registerAppStrings(ref host.app.resources)
    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")

    window.lens.open(">Dernière page")
    let last = unwrap window.lens.chosenEntry()
    Swag.require(last.title == "Dernière page" and last.bindId == "scope.pptx.last" and not last.disabled)
    window.lens.runChosen()

    let drawing = expect cast(*Pptx.Panel, window.currentView)
    Swag.require(drawing.slide == 1 and drawing.navigation.currentPage == 1)
    window.viewerFocusTarget()?.setFocus()
    host.keyPress(.Home, .Control)
    Swag.require(drawing.slide == 0 and drawing.navigation.currentPage == 0)
}
