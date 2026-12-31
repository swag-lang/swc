#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Turn the pages of a comic with the native pointer and the page keys.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup()
    let window = journey.window
    let file   = journey.copyData("cbz/sample.cbz", "two-pages.cbz")
    window.openFile(file)
    journey.waitForFile(file)
    Swag.require(window.choices[window.activeChoiceIndex].key == "comic")
    let panel = expect cast(*Comic.Panel, window.currentView)
    journey.waitFor("first page", func|panel|()->bool => panel.activePage == 0 and
                                                         panel.pendingPage == Swag.U64.Max and
                                                         panel.nextButton.isEnabled())

    var input = Testing.DesktopInput.create(ref journey.app, journey.surface)
    input.click(ref panel.nextButton.wnd)
    journey.waitFor("native next-page click", func|panel|()->bool => panel.activePage == 1 and
                                                                     panel.previousButton.isEnabled() and
                                                                     not panel.nextButton.isEnabled())
    input.shortcut(.PageUp, .Control)
    journey.waitFor("native previous-page key", func|panel|()->bool => panel.activePage == 0 and
                                                                       not panel.previousButton.isEnabled())
    input.shortcut(.PageDown, .Control)
    journey.waitFor("native next-page key", func|panel|()->bool => panel.activePage == 1)
    input.click(ref panel.previousButton.wnd)
    journey.waitFor("native previous-page click", func|panel|()->bool => panel.activePage == 0)
}
