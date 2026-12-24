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

// Scrolling either page leaves the options command and its close button in reach.
#test
{
    var host: Testing.HeadlessHost
    let window = testSetupMainWindow(ref host, 1.25)
    fillPictureList(window)
    for index in 8
    {
        window.vaults.add(KnownVault{Format.toString("/vaults/extra-%", index), "", false})
    }

    window.refreshVaults()
    Swag.require(window.list.position.width < window.clientRect().width)
    let button  = window.optionsButton
    let caption = button.surfaceRect()
    window.list.scroll.setScrollPos(0, window.list.scroll.scrollSize.y)
    Swag.require(button.surfaceRect() == caption)

    host.clickWnd(button)
    let options = window.optionsPage
    Swag.require(options.isVisible() and button.isChecked)
    let cross = options.close.surfaceRect()
    Swag.require(cross.y >= window.stripInset() and cross.bottom() < options.scroll.surfaceRect().y)
    options.scroll.setScrollPos(0, options.scroll.scrollSize.y)
    Swag.require(options.close.surfaceRect() == cross)
    host.clickWnd(options.close)
    Swag.require(window.page == .List and not button.isChecked)
}
