#global private

using Core, Gui

// The caption button toggles the options. The close button and Escape both clear that state.
#test
{
    defer discard catch g_App.setLanguage(ReferenceLanguage)
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host)

    for tag in [ReferenceLanguage, "fr"]
    {
        expect g_App.setLanguage(tag)
        host.notify(.LanguageChanged)
        window.showPage(.List, animate: false)
        let button = window.optionsButton
        Swag.require(button.isLocallyVisible() and button.isEnabled() and not button.isChecked)
        Swag.require(button.toolTip == appStrings().cmd_Options)
        Swag.require(button.surfaceRect().bottom() <= window.stripInset())

        window.lens.open()
        Swag.require(lensHasEntry(window, appStrings().cmd_Options))
        window.lens.close()
        window.lens.open("options")
        Swag.require(lensHasEntry(window, appStrings().cmd_Options))
        window.lens.close()

        host.clickWnd(button)
        Swag.require(window.page == .Options and window.optionsPage.isLocallyVisible())
        Swag.require(button.isChecked and not window.list.scroll.isLocallyVisible())
        host.clickWnd(button)
        Swag.require(window.page == .List and not button.isChecked)

        host.clickWnd(button)
        let close = window.optionsPage.close
        Swag.require(close.isVisible() and close.toolTip == Gui.strings().dlg_Close)
        host.clickWnd(close)
        Swag.require(window.page == .List and not button.isChecked)

        window.sendCommandEvent(VaultCommands.Options)
        Swag.require(window.page == .Options and button.isChecked)
        host.keyPress(.Escape)
        Swag.require(window.page == .List and not button.isChecked)
    }
}
