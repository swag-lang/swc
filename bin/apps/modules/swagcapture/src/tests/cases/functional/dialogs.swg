#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// The caption appearance action reaches the standard application about dialog and closes it
// through the normal modal action.
#test
{
    var gui: Gui.Testing.HeadlessHost
    gui.setup(1024, 640)
    gui.bindApplication(ref g_App)
    registerAppStrings(ref g_App.resources)
    registerAppStrings(ref gui.app.resources)
    gui.theme.setDark()
    gui.notify(.ThemeChanged)

    let appIcon = expect Pixel.Image.decode(".png", AppIcon)
    gui.app.setAppIcon(appIcon)

    with let main = MainWnd.create(ref gui.surfaceWnd)
    {
        .setPosition(gui.surfaceWnd.paddedClientRect())
        .applyLayout()
    }

    defer
    {
        main.libWnd.requestClose()
        gui.shutdown()
        g_Main = null
    }

    Swag.require(main.surface == ref gui.surface and main.editWnd.editView.surface == ref gui.surface)
    Swag.require(not main.appearanceButton.sigAboutRequested.isEmpty())
    gui.clickModalButtonWhenShown(Dialog.BtnCancel)
    let actionExecuted = Gui.Testing.actionExecute!{ActionAbout}(main, ActionAbout.About)
    Swag.require(actionExecuted)
    gui.pump()
    Swag.require(gui.autoHandled)
    Swag.require(gui.openedSurfaceCount() == 0)
}
