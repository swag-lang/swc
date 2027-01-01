#global #[Swag.StrictSafety]

#global private

using Core, Gui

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
