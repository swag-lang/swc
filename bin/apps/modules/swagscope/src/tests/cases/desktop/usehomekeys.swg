#global if #command == Swag.CompilerCommand.Test
#global private

using Gui

// The launch surface receives global keys before any control has been clicked.
#[Swag.TestTag("integration.desktop.input")]
#test
{
    var journey: ScopeJourney
    journey.setup(withWorkspace: true)
    let window = journey.window
    var input  = Testing.DesktopInput.create(ref journey.app, journey.surface)
    journey.waitFor("home without a focused control", func|window|()->bool => window.home.isLocallyVisible() and
                                                                              window.focusedWindow() == null)
    input.shortcut(.Space, .Control)
    journey.waitFor("native lens shortcut", func|window|()->bool => window.lens.isOpen())
    Swag.require(window.lens.query().count == 0, "the opening shortcut typed into the lens")
    input.shortcut(.Escape, .None)
    journey.waitFor("native lens dismissal", func|window|()->bool => not window.lens.isOpen())
    input.shortcut(.F11, .None)
    journey.waitFor("native full screen shortcut", func|window|()->bool => window.fullScreen)
}
