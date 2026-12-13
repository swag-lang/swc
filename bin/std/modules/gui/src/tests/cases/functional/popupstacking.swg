#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Popup menus stay in front of topmost chrome siblings when opened.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    defer host.shutdown()

    let chrome = Wnd.create!{Wnd}(ref host.root)
    chrome.wndFlags.add(.TopMost)
    let menu = MenuCtrl.createPopup(ref host.root)
    menu.addItem("Open", "popup.open")
    menu.show()
    menu.bringToFront()

    Swag.require(menu.wndFlags.has(.TopMost))
    Swag.require(host.root.children.back() == menu)
}
