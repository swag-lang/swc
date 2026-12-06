#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Gui, Viewers

// The empty document opens without a chosen control; caption commands never take focus.
#test
{
    var host: Testing.HeadlessHost
    host.setup(880, 560)
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())

    Swag.require(window.focusedWindow() == null)
    Swag.require(window.outlineCaptionButton.focusPolicy == .None)
    Swag.require(window.informationCaptionButton.focusPolicy == .None)
    Swag.require(window.fullScreenCaptionButton.focusPolicy == .None)
    for child in window.infoSheet.children where child is IconButton
    {
        Swag.require(child.focusPolicy == .None)
    }

    // The Commands glyph after the mark opens the lens without taking focus from the document.
    Swag.require(window.commandsCaptionButton.focusPolicy == .None)
    Swag.require(not window.commandsCaptionButton.hasFocus())
}

// A fresh workspace and a page that cleared focus both receive the first global shortcut.
#test
{
    var host: Testing.HeadlessHost
    let workspace = testWorkspace(ref host)
    defer host.shutdown()
    let window = workspace.primary
    Swag.require(window.home.isLocallyVisible() and window.focusedWindow() == null)

    host.keyPress(.Space, .Control)
    Swag.require(window.lens.isOpen())
    window.lens.close()
    host.surface.clearFocus()
    host.keyPress(.F11)
    Swag.require(window.fullScreen)
}
