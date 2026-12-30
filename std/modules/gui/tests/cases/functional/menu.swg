#global private

using Swag, Core

// A detached menu keeps its keyboard selection on actionable rows and cycles matching names.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    defer host.shutdown()

    let menu = MenuCtrl.createPopup(ref host.root)
    menu.addLabel("Capture")
    menu.addItem("Capture Area", "capture.area")
    menu.addItem("Unavailable", "capture.disabled", disabled: true)
    menu.addSeparator()
    menu.addItem("Record Video", "record.video")
    menu.addItem("Record Screen", "record.screen")

    var down = KeyEvent{kind: .Pressed, key: .Down}
    menu.handleKeyboard(ref down)
    Swag.require(down.accepted and menu.selectedIdx == 1)
    menu.handleKeyboard(ref down)
    Swag.require(menu.selectedIdx == 4)

    var letter = KeyEvent{kind: .Character, character: 'r'}
    menu.handleKeyboard(ref letter)
    Swag.require(letter.accepted and menu.selectedIdx == 5)
    menu.handleKeyboard(ref letter)
    Swag.require(menu.selectedIdx == 4)

    var home = KeyEvent{kind: .Pressed, key: .Home}
    menu.handleKeyboard(ref home)
    Swag.require(menu.selectedIdx == 1)
    var end = KeyEvent{kind: .Pressed, key: .End}
    menu.handleKeyboard(ref end)
    Swag.require(menu.selectedIdx == 5)

    var enter = KeyEvent{kind: .Pressed, key: .Return}
    menu.handleKeyboard(ref enter)
    Swag.require(enter.accepted and menu.isModalEnded() and menu.modalResult() == "record.screen")
}

// Alt+character activates a unique menu mnemonic and leaves duplicate or unavailable keys alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    defer host.shutdown()

    let menu = MenuCtrl.createPopup(ref host.root)
    menu.addItem("Open", "document.open").accessKey = 'o'
    var open = KeyEvent{kind: .Character, key: .O, character: 'O', modifiers: .Alt}
    menu.handleKeyboard(ref open)
    Swag.require(open.accepted and menu.isModalEnded() and menu.modalResult() == "document.open")

    let duplicate = MenuCtrl.createPopup(ref host.root)
    duplicate.addItem("Open", "document.open").accessKey       = 'o'
    duplicate.addItem("Options", "document.options").accessKey = 'O'
    var ambiguous = KeyEvent{kind: .Character, key: .O, character: 'o', modifiers: .Alt}
    duplicate.handleKeyboard(ref ambiguous)
    Swag.require(not ambiguous.accepted and not duplicate.isModalEnded())

    let unavailable = MenuCtrl.createPopup(ref host.root)
    unavailable.addItem("Open", "document.open", disabled: true).accessKey = 'o'
    var disabled = KeyEvent{kind: .Character, key: .O, character: 'o', modifiers: .Alt}
    unavailable.handleKeyboard(ref disabled)
    Swag.require(not disabled.accepted and not unavailable.isModalEnded())
}

// Directional keys open a submenu on its shown side and return to the owning row from the child.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    defer host.shutdown()

    let menu    = MenuCtrl.createPopup(ref host.root)
    let submenu = MenuCtrl.createPopup(ref host.root)
    submenu.addItem("Open", "document.open")
    menu.addPopup("More", submenu)
    menu.setSubmenuDirection(.Right)
    menu.computeLayoutPopup()

    var down = KeyEvent{kind: .Pressed, key: .Down}
    menu.handleKeyboard(ref down)
    Swag.require(down.accepted and menu.selectedIdx == 0)

    var right = KeyEvent{kind: .Pressed, key: .Right}
    menu.handleKeyboard(ref right)
    Swag.require(right.accepted and menu.subVisible == submenu)

    var left = KeyEvent{kind: .Pressed, key: .Left}
    submenu.handleKeyboard(ref left)
    Swag.require(left.accepted)
    Swag.require(menu.subVisible == null and menu.selectedIdx == 0)

    let leftMenu    = MenuCtrl.createPopup(ref host.root)
    let leftSubmenu = MenuCtrl.createPopup(ref host.root)
    leftSubmenu.addItem("Open", "document.open")
    leftMenu.addPopup("More", leftSubmenu)
    leftMenu.setSubmenuDirection(.Left)
    leftMenu.items[0]!.submenuOpensLeft = true
    leftMenu.computeLayoutPopup()

    var selectLeft = KeyEvent{kind: .Pressed, key: .Down}
    leftMenu.handleKeyboard(ref selectLeft)
    var openLeft = KeyEvent{kind: .Pressed, key: .Left}
    leftMenu.handleKeyboard(ref openLeft)
    Swag.require(openLeft.accepted and leftMenu.subVisible == leftSubmenu)

    var returnRight = KeyEvent{kind: .Pressed, key: .Right}
    leftSubmenu.handleKeyboard(ref returnRight)
    Swag.require(returnRight.accepted)
    Swag.require(leftMenu.subVisible == null and leftMenu.selectedIdx == 0)
}

// A menu-bar mnemonic opens its popup and restores the field that owned focus when the menu closes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    defer host.shutdown()

    let field = EditBox.create(ref host.root, "", {10, 40, 180, 24})
    let bar   = MenuCtrl.createBar(ref host.root, {0, 0, 400, 0})
    let file  = MenuCtrl.createPopup(ref host.root)
    file.addItem("Open", "document.open")
    bar.addPopup("File", file).accessKey = 'f'
    field.setFocus()

    host.sendRune(.F, 'f', .Alt)
    Swag.require(bar.subVisible == file)
    bar.setEndModal(null)
    Swag.require(field.hasFocus())
}

// Dynamic navigation targets remain valid after the source collection has been released.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 240)
    let menu     = MenuCtrl.createPopup(ref host.root)
    let expected = "C:/Projects/A folder path longer than inline string storage/Documents"
    scope
    {
        let target = Core.String.from(expected)
        menu.addItem("Documents", target)
    }

    Swag.require(menu.items[0]!.id == expected)
}

// A submenu keeps its command identifier after the source string changes.
#test
{
    var received: String
    var host:     Testing.HeadlessHost
    host.setup(400, 240)
    let popup    = MenuCtrl.createPopup(ref host.root)
    let submenu  = MenuCtrl.createPopup(ref host.root)
    let expected = "Menu.Submenu.With.An.Allocated.Identifier"
    var source   = Core.String.from(expected)

    let item = popup.addPopup("More", submenu, id: source.toString())
    source[0] = 'X'

    host.root.hookOnEvent = func|received = ref received|(_, event)->bool
    {
        if event is CommandStateEvent as state where state.kind == .Compute
        {
            deref received = String.from(state.id)
            return true
        }

        return false
    }

    popup.updateState()

    Swag.require(item.id == expected and received.toString() == expected)
}

// Updating command visibility removes hidden entries from menu-bar positions.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 120)

    let bar    = MenuCtrl.createBar(ref host.root, {0, 0, 380, 0})
    let hidden = bar.addItem("Hide", "menu.hide")
    let next   = bar.addItem("Next", "menu.next")
    bar.computeLayoutBar()
    bar.dirtyLayout = false
    let originalPosition = next.pos

    host.root.hookOnEvent = func||(_, event)->bool
    {
        if event is CommandStateEvent as state where state.kind == .Compute and state.id == "menu.hide"
        {
            state.updatedFields = .Hidden
            state.hidden        = true
            return true
        }

        return false
    }

    bar.updateState()
    Swag.require(bar.dirtyLayout)
    host.pump()
    bar.computeLayoutBar()
    Swag.require(hidden.hidden)
    Swag.require(next.pos < originalPosition,
                 Format.toString("Next menu item position after hiding prior entry: expected <%, committed %", originalPosition, next.pos).toString())
}

// Refreshing a visible menu bar updates the measured width of command labels.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 120)

    let bar  = MenuCtrl.createBar(ref host.root, {0, 0, 380, 0})
    let item = bar.addItem("Open", "menu.refresh")
    bar.computeLayoutBar()
    bar.dirtyLayout = false
    let originalWidth = item.size

    host.root.hookOnEvent = func||(_, event)->bool
    {
        if event is CommandStateEvent as state where state.kind == .Compute
        {
            state.updatedFields = .Name
            state.name = "Open a much longer document"
            return true
        }

        return false
    }

    bar.updateState()
    Swag.require(bar.dirtyLayout)
    host.pump()
    bar.computeLayoutBar()
    Swag.require(item.size > originalWidth,
                 Format.toString("Menu item width after command update: expected >%, committed %", originalWidth, item.size).toString())
}

// A popup note remains readable information and cannot be selected like a command.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 240)
    let menu = MenuCtrl.createPopup(ref host.root)
    menu.addLabel("Capture keys")
    let note = menu.addNote("PrintScreen is unavailable")
    menu.addItem("Capture Area", "capture.area")

    Swag.require(note.disabled and not note.label)
    Swag.require(note.name.text == "PrintScreen is unavailable" and note.id == "")
    menu.computeLayoutPopup()
    Swag.require(note.size > 0)
}

// An automatically destroyed popup retires its surface-sibling submenus before their owner.
#test
{
    var destroyed: u32
    var host:      Testing.HeadlessHost
    host.setup(360, 240)
    let button = IconButton.create(ref host.surfaceWnd, host.theme.icon(.Appearance, 20), {20, 20, 80, 32})
    let popup  = MenuCtrl.createPopup(button)
    let sub    = MenuCtrl.createPopup(popup)
    let nested = MenuCtrl.createPopup(sub)
    nested.addItem("Command", "Menu.Lifetime.Command")
    sub.addPopup("Nested", nested)
    popup.addPopup("Submenu", sub)
    for menu in [popup, sub, nested]
    {
        menu.hookOnEvent = func|count = ref destroyed|(_, evt)->bool
        {
            if evt is DestroyEvent
            {
                deref count += 1
            }

            return false
        }
    }

    host.app.sigFrame += func|host = ref host|(_) { discard host.dismissPopupMenu() }
    discard popup.doModal(button, autoDestroy: true)
    host.app.sigFrame.clear()
    host.pump()
    Swag.require(destroyed == 3)
    button.destroy()
    host.pump()
}

var MenuSelectedCount: u32

// Stands for a string table field: a resolver reads it again on every layout.
var MenuResolvedLabel: string = "Open"

func menuResolvedLabel()->string => MenuResolvedLabel

func menuCommandSelected(_: *MenuCtrl, id: WndId)
{
    if id == Menu_Open
    {
        MenuSelectedCount += 1
    }
}

// A menu bar holds items; a popup menu holds items, separators and disabled entries.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let bar = MenuCtrl.createBar(ref host.root, {0, 0, 300, 0})
    bar.addItem("New", Menu_New)
    Swag.require(bar.items.count == 1)
    Swag.require(bar.items[0]!.name.text == "New")
    Swag.require(bar.items[0]!.id == Menu_New)

    let sub = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    sub.addSeparator()
    sub.addItem("Quit", Menu_Quit, disabled: true)

    Swag.require(sub.items.count == 3)
    sub.computeLayoutPopup()
    Swag.require(sub.themeMetrics().menuPopup_IconSize == 16)
    Swag.require(sub.themeMetrics().menuPopup_ItemHeight == 30)
    Swag.require(sub.items[0]!.size + sub.themeMetrics().menuPopup_SpaceLines >= sub.themeMetrics().menuPopup_ItemHeight)
    Swag.require(not sub.items[0]!.separator)
    Swag.require(sub.items[1]!.separator)
    Swag.require(sub.items[2]!.disabled)
    Swag.require(sub.items[2]!.name.text == "Quit")
    Swag.require(sub.itemAt(2).id == Menu_Quit)

    sub.removeItemAt(1)
    Swag.require(sub.items.count == 2)
    sub.clear()
    Swag.require(sub.items.isEmpty())
}

// An entry built from a resolver re-reads its label on every layout; one built from a
// literal keeps the wording it was created with.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)

    MenuResolvedLabel = "Open"
    let bar = MenuCtrl.createBar(ref host.root, {0, 0, 300, 0})
    bar.addItem("New", Menu_New)
    bar.addItem(ref menuResolvedLabel, Menu_Open)

    // The resolver already answers once, so the item is usable before any layout.
    Swag.require(bar.items[1]!.name.text == "Open")

    MenuResolvedLabel = "Ouvrir"
    bar.computeLayoutBar()
    Swag.require(bar.items[1]!.name.text == "Ouvrir")
    Swag.require(bar.items[0]!.name.text == "New")

    // A longer label widens its own entry and pushes the next one along.
    let widened = bar.items[1]!.size
    MenuResolvedLabel = "Ouvrir un fichier"
    bar.computeLayoutBar()
    Swag.require(bar.items[1]!.size > widened)
}

// A submenu carries a resolver the same way, and a language change asks the bar to
// measure itself again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)

    MenuResolvedLabel = "File"
    let sub = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Quit", Menu_Quit)

    let bar = MenuCtrl.createBar(ref host.root, {0, 0, 300, 0})
    bar.addPopup(ref menuResolvedLabel, sub)
    Swag.require(bar.items[0]!.name.text == "File")
    Swag.require(bar.items[0]!.popup == sub)

    bar.computeLayoutBar()
    bar.dirtyLayout = false

    MenuResolvedLabel = "Fichier"
    var evt = NotifyEvent{}
    evt.kind = .LanguageChanged
    bar.sendEvent(ref evt)
    Swag.require(bar.dirtyLayout)

    bar.computeLayoutBar()
    Swag.require(bar.items[0]!.name.text == "Fichier")
}

// A bar entry reserves what its label really occupies at the density it is drawn at.
//
// Laid out at a scale of one and drawn at another, a run comes out wider than the width
// reserved for it and the entry loses its last glyph to the clip — a shortfall that grows
// with the word, so a long translation is where it shows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200, 1.5)

    let bar = MenuCtrl.createBar(ref host.root, {0, 0, 380, 0})
    bar.addItem("Affichage", Menu_New)
    bar.computeLayoutBar()

    var rsf: Pixel.RichStringFormat
    rsf.font = bar.font()

    func measure(text: string, format: Pixel.RichStringFormat, scale: f32)->f32
    {
        var run: Pixel.RichString
        run.set(text)
        run.compute()
        Pixel.Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref run, format, scale)
        return run.boundRect.width
    }

    let drawn = measure("Affichage", rsf, bar.deviceScale())
    Swag.require(bar.deviceScale() == 1.5)
    Swag.require(bar.items[0]!.size >= drawn)

    // The scale is what decides: measuring at one under-counts every glyph advance, which
    // is exactly the width the entry used to be short of.
    Swag.require(measure("Affichage", rsf, 1.0) <= drawn)
}

// Headless tests can drive modal popup menus through the normal mouse pipeline.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("Open", Menu_Open)
    popup.addItem("Quit", Menu_Quit)
    MenuSelectedCount        = 0
    popup.sigCommandSelected += ref menuCommandSelected

    var frameCount: u32
    var didClick:   bool
    host.app.sigFrame += func|host = ref host, popup, frames = ref frameCount, didClick = ref didClick|(_)
    {
        deref frames += 1
        if not deref didClick
        {
            Swag.require(host.capturedPopupMenu() == popup)
            let menuItemClicked = host.clickPopupMenuItem(Menu_Open)
            Swag.require(menuItemClicked)
            deref didClick = true
        }
    }

    let result = popup.doModal({40, 40}, autoDestroy: true)

    Swag.require(result == Menu_Open)
    Swag.require(MenuSelectedCount == 1)
    Swag.require(frameCount == 1)
    Swag.require(didClick)
    Swag.require(host.app.mouseCaptureWnd == null)

    host.pump()
}

// Two choices post the same command with different owned argument tokens.
#test
{
    var selected: bool
    var host:     Testing.HeadlessHost
    host.setup(320, 200)
    defer host.shutdown()

    let popup = MenuCtrl.createPopup(ref host.root)
    let id    = "document.choose"
    popup.addRadioItem("First choice", id).setArguments(["--choice", "first"])
    let second = popup.addRadioItem("Second choice", id, checked: true)
    scope
    {
        let value = String.from("second choice with spaces and a long name")
        second.setArguments(["--choice", value.toString()])
    }

    host.root.hookOnEvent = func|id|(_, event)
    {
        if event is CommandStateEvent as state where state.id == id
        {
            state.name          = "Choose"
            state.checked       = false
            state.updatedFields |= .Name | .Checked
        }

        return false
    }

    host.app.sigFrame += func|host = ref host, selected = ref selected, second|(_)
    {
        if not deref selected and host.capturedPopupMenu()
        {
            deref selected = true
            Swag.require(second.name == "Second choice" and second.checked)
            host.keyPress(.End)
            host.keyPress(.Return)
        }
    }

    Swag.require(popup.doModal({40, 40}, autoDestroy: true) == id)
    var posted: u32
    for event in host.app.postedEvents
    {
        if event is CommandEvent as command
        {
            posted += 1
            Swag.require(command.id == id)
            Swag.require(command.arguments.count == 2 and
                         command.arguments[0] == "--choice" and
                         command.arguments[1] == "second choice with spaces and a long name")
        }
    }

    Swag.require(posted == 1)
    host.recordCommands()
    host.pumpPostedEvents()
    Swag.require(host.commandCount == 1 and host.lastCommand == id)
}

// A widget row sends a captured menu click to the button inside its layout.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 220)
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("Open", Menu_Open)

    with let choices = StackLayoutCtrl.create(popup, .Left)
    {
        .fitToContent = true
    }

    let choice = IconButton.create(choices, {}, {0, 0, 48, 24}, flags: .Radio)
    choice.setText("3 s")
    popup.addWidget(choices)

    var clicked: bool
    host.app.sigFrame += func|host = ref host, popup, choice, clicked = ref clicked|(_)
    {
        if deref clicked
        {
            return
        }

        deref clicked = true
        Swag.require(host.capturedPopupMenu() == popup)
        var point = choice.surfaceRect().center()
        choice.surface!.surfaceToScreen(ref point)
        host.moveMouse(point)
        Swag.require(choice.isHot, "the captured menu must forward hover to the nested button")
        host.clickWnd(choice)
        Swag.require(choice.isChecked)
        Swag.require(not popup.isModalEnded())
        Swag.require(host.capturedPopupMenu() == popup)
        Swag.require(host.clickPopupMenuItem(Menu_Open))
    }

    let result = popup.doModal({40, 40}, autoDestroy: true)
    Swag.require(clicked and result == Menu_Open)
}

// The same menu embedded in a window leaves the pointer free for its caption.
#test
{
    var host: Testing.HeadlessHost
    host.setup(360, 220)
    defer host.shutdown()

    let menu   = MenuCtrl.createPopup(ref host.root)
    let row    = menu.addItem("Open", Menu_Open)
    let choice = IconButton.create(menu, {}, {0, 0, 48, 24}, flags: .Radio)
    choice.setText("3 s")
    menu.addWidget(choice)
    menu.computeLayoutPopup()
    menu.show()
    host.pump()

    let rowPoint = menu.localToSurface(Math.Point{menu.position.width * 0.5, row.pos + row.size * 0.5})
    host.moveMouse(rowPoint)
    var elapsed = TimerEvent{timer: unwrap menu.timer}
    menu.sendEvent(ref elapsed)
    Swag.require(menu.mouseCapture() == null, "hovering a row must leave pointer capture free")

    host.moveMouse(choice.surfaceRect().center())
    Swag.require(choice.isHot, "hovering a hosted button must reach the button")
    Swag.require(menu.mouseCapture() == null, "hovering a button must leave pointer capture free")
    host.moveMouse(rowPoint)
    Swag.require(not choice.isHot, "leaving a hosted button must clear its hover state")
    host.clickWnd(choice)
    Swag.require(choice.isChecked and menu.mouseCapture() == null)
}

// A modal menu's queued command keeps the identifier selected before its caller changes it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    host.recordCommands()

    for expected in ["Menu.Short", "Menu.Command.With.An.Allocated.Identifier"]
    {
        var id    = String.from(expected)
        let popup = MenuCtrl.createPopup(ref host.root)
        popup.addItem("Open", id.toString())
        host.clickPopupMenuItemWhenShown(expected)

        let before   = host.commandCount
        let selected = popup.doModal({40, 40}, autoDestroy: true)
        Swag.require(selected == expected)
        Swag.require(host.autoHandled and host.autoFailure.isEmpty())
        Swag.require(host.commandCount == before)

        id[0] = 'X'
        host.pump()
        Swag.require(host.commandCount == before + 1)
        Swag.require(host.lastCommand == expected)
    }
}

// A submenu label keeps its complete measured run beside the reserved chevron band.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)

    let sub = MenuCtrl.createPopup(ref host.root)
    sub.addItem("System language", Menu_Open)
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.updateFlags(.HideShortcuts)
    let item = popup.addPopup("Language", sub)
    popup.computeLayoutPopup()

    let metrics     = popup.themeMetrics()
    let shadowWidth = 2 * metrics.menuPopup_ShadowSize
    let chromeWidth = metrics.menuPopup_IconSize + metrics.menuPopup_IconMargin + metrics.menuPopup_IconTextMargin + metrics.chevron_Size + popup.padding.x + popup.padding.z + shadowWidth
    Swag.require(metrics.chevron_Size == 12)
    Swag.require(metrics.menuPopup_WindowMargin == 8)
    Swag.require(popup.position.width - chromeWidth + 0.01 >= item.name.boundRect.width)
}

// Headless popup menus can drive nested submenus through hover/timer behavior.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let popup = MenuCtrl.createPopup(ref host.root)
    let sub   = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    popup.addPopup("More", sub)
    popup.setSubmenuDirection(.Right)
    Swag.require(popup.submenuDirection == .Right)

    var didOpen:     bool
    var didClick:    bool
    var hidTogether: bool
    sub.sigCommandSelected += func|popup, sub, hidTogether = ref hidTogether|(_, _)
    {
        deref hidTogether = popup.isHidden() and sub.isHidden()
    }

    host.app.sigFrame += func|host = ref host, popup, sub, opened = ref didOpen, clicked = ref didClick|(_)
    {
        if not deref opened
        {
            let submenuOpened = host.openPopupSubMenu("More")
            Swag.require(submenuOpened)
            Swag.require(sub.position.x >= popup.position.right() - 2 * popup.themeMetrics().menuPopup_ShadowSize)

            // Capture moved to the child, but the pointer is still on the parent row.
            host.moveMouse(host.mousePos)
            host.fireTimer(popup.timer)
            Swag.require(popup.subVisible == sub)
            var point = sub.surfaceRect().center()
            host.surface.surfaceToScreen(ref point)
            host.sendMouseEvent(popup, .Leave, point, .Left, .None)
            Swag.require(popup.selectedIdx == 0)
            deref opened = true
        }
        else if not deref clicked
        {
            let menuItemClicked = host.clickPopupMenuItem(Menu_Open)
            Swag.require(menuItemClicked)
            deref clicked = true
        }
    }

    let result = popup.doModal({40, 40}, autoDestroy: true)

    Swag.require(result == Menu_Open)
    Swag.require(didOpen)
    Swag.require(didClick)
    Swag.require(hidTogether)
    Swag.require(host.app.mouseCaptureWnd == null)

    host.pump()
}

// A centred popup fitted at the right edge keeps its notch under the requested anchor.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)

    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("Actual size", Menu_Open)
    popup.addItem("Fit to view", Menu_Quit)

    let anchor = Math.Point{310, 40}
    var checked: bool
    host.app.sigFrame += func|host = ref host, popup, anchor, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        let margin = popup.themeMetrics().menuPopup_WindowMargin
        Swag.require(popup.position.x >= margin)
        Swag.require(popup.position.right() <= host.root.position.width - margin)
        Swag.require(Math.abs(popup.position.x + popup.anchorPosition - anchor.x) < 0.5)
        let menuItemClicked = host.clickPopupMenuItem(Menu_Open)
        Swag.require(menuItemClicked)
        deref checked = true
    }

    let modalResult = popup.doModal(anchor, .AnchorTopCenter, autoDestroy: true)
    Swag.require(modalResult == Menu_Open)
    Swag.require(checked)
    host.pump()
}

// Clicking outside a captured popup dismisses it without selecting an item.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("Open", Menu_Open)

    var didDismiss: bool
    host.app.sigFrame += func|host = ref host, dismissed = ref didDismiss|(_)
    {
        if not deref dismissed
        {
            let menuDismissed = host.dismissPopupMenu()
            Swag.require(menuDismissed)
            deref dismissed = true
        }
    }

    let result = popup.doModal({40, 40}, autoDestroy: true)

    Swag.require(result == null)
    Swag.require(didDismiss)
    Swag.require(host.app.mouseCaptureWnd == null)

    host.pump()
}

// An anchored menu that is taller than the room above its button keeps its shadow and content
// inside the top edge instead of leaving the menu body glued beyond the window.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let popup = MenuCtrl.createPopup(ref host.root)
    for index in 8
    {
        popup.addItem(Format.toString("Caption %", index).toString(), Menu_Open)
    }

    var checked: bool
    host.app.sigFrame += func|host = ref host, popup, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        let margin = popup.themeMetrics().menuPopup_WindowMargin
        Swag.require(popup.position.x >= margin and popup.position.y >= margin)
        Swag.require(popup.position.right() <= host.root.position.width - margin)
        let menuDismissed = host.dismissPopupMenu()
        Swag.require(menuDismissed)
        deref checked = true
    }

    discard popup.doModal({310, 18}, .AnchorBottomCenter, autoDestroy: true)
    Swag.require(checked)
    host.pump()
}

// A submenu at the right edge chooses the available left side as a complete rectangle.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)

    let popup = MenuCtrl.createPopup(ref host.root)
    let sub   = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    popup.addPopup("More choices", sub)

    var checked: bool
    host.app.sigFrame += func|host = ref host, popup, sub, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        let submenuOpened = host.openPopupSubMenu("More choices")
        Swag.require(submenuOpened)
        Swag.require(sub.position.x >= popup.themeMetrics().menuPopup_WindowMargin)
        Swag.require(sub.position.right() <= popup.position.x + 2 * popup.themeMetrics().menuPopup_ShadowSize)
        let menuItemClicked = host.clickPopupMenuItem(Menu_Open)
        Swag.require(menuItemClicked)
        deref checked = true
    }

    let modalResult = popup.doModal({315, 50}, .AnchorTopCenter, autoDestroy: true)
    Swag.require(modalResult == Menu_Open)
    Swag.require(checked)
    host.pump()
}

// Automatic placement uses one side for every child, chosen for the widest submenu.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 220)

    let narrow = MenuCtrl.createPopup(ref host.root)
    narrow.addItem("Open", Menu_Open)
    let wide = MenuCtrl.createPopup(ref host.root)
    wide.addItem("A child command too wide to fit on the right side of its parent menu", Menu_Open)

    let popup      = MenuCtrl.createPopup(ref host.root)
    let narrowItem = popup.addPopup("Narrow", narrow)
    let wideItem   = popup.addPopup("Wide", wide)

    var stage: u32
    host.app.sigFrame += func|host = ref host, popup, narrow, narrowItem, wideItem, stage = ref stage|(_)
    {
        if deref stage == 0
        {
            Swag.require(narrowItem.submenuOpensLeft)
            Swag.require(wideItem.submenuOpensLeft)
            let narrowWidth = narrow.position.width
            let rightEdge   = popup.position.right() - 2 * popup.themeMetrics().menuPopup_ShadowSize
            let margin      = popup.themeMetrics().menuPopup_WindowMargin
            Swag.require(rightEdge + narrowWidth <= host.root.position.width - margin)

            let submenuOpened = host.openPopupSubMenu("Narrow")
            Swag.require(submenuOpened)
            Swag.require(narrow.position.right() <= rightEdge + 0.5)
            Swag.require(host.dismissPopupMenu())
            deref stage = 1
        }
        else if deref stage == 1
        {
            Swag.require(host.dismissPopupMenu())
            deref stage = 2
        }
    }

    discard popup.doModal({350, 40}, .TopLeft, autoDestroy: true)
    Swag.require(stage == 2)
    host.pump()
}

// A caller can keep child menus and their markers on the left even when the right side also fits.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 220)

    let popup = MenuCtrl.createPopup(ref host.root)
    let sub   = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    popup.addPopup("More choices", sub)
    popup.setSubmenuDirection(.Left)
    Swag.require(popup.submenuDirection == .Left)

    var checked: bool
    host.app.sigFrame += func|host = ref host, popup, sub, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        let submenuOpened = host.openPopupSubMenu("More choices")
        Swag.require(submenuOpened)
        Swag.require(sub.position.right() <= popup.position.x + 2 * popup.themeMetrics().menuPopup_ShadowSize)
        let menuItemClicked = host.clickPopupMenuItem(Menu_Open)
        Swag.require(menuItemClicked)
        deref checked = true
    }

    let modalResult = popup.doModal({280, 50}, autoDestroy: true)
    Swag.require(modalResult == Menu_Open)
    Swag.require(checked)
    host.pump()
}

// Hidden popup rows keep their previous layout values, but they must not
// intercept the row now visible under the mouse.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("Open", Menu_Open)
    popup.addItem("Hidden", "Menu.Hidden")
    popup.addSeparator()
    popup.addSeparator()
    popup.addItem("Quit", Menu_Quit)

    // Consecutive separators collapse into one, so this is Open / Hidden / --- / Quit.
    Swag.require(popup.items.count == 4)

    let hiddenIt = unwrap popup.items[1]
    let quitIt   = unwrap popup.items[3]
    hiddenIt.hidden = true
    popup.computeLayoutPopup()
    popup.setPosition(Math.Rectangle{0, 0, popup.position.width, popup.position.height})

    // Move the hidden row on top of Quit: it keeps its stale layout but must not steal the hit.
    hiddenIt.pos  = quitIt.pos
    hiddenIt.size = quitIt.size

    let pointOnQuit = Math.Point{popup.position.width * 0.5, quitIt.pos + quitIt.size * 0.5}
    Swag.require(popup.hitTestPopup(pointOnQuit) == 3)
}

// A popup item links a submenu back to its owner.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let bar = MenuCtrl.createBar(ref host.root, {0, 0, 300, 0})
    bar.addItem("New", Menu_New)

    let sub = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    bar.addPopup("File", sub)

    Swag.require(bar.items.count == 2)
    Swag.require(bar.items[1]!.name.text == "File")
    Swag.require(bar.items[1]!.popup == sub)
    Swag.require(sub.ownerMenu == bar)
}

// Opening a menu-bar popup on press must not be cancelled by the release
// captured by the newly shown popup.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let bar = MenuCtrl.createBar(ref host.root, {0, 0, 300, 0})
    let sub = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    bar.addPopup("File", sub)

    bar.computeLayoutBar()
    let barIt0 = unwrap bar.items[0]
    let itemX  = barIt0.pos + barIt0.size * 0.5
    let itemY  = bar.position.height * 0.5

    host.mouseDown(Math.Point{itemX, itemY})

    Swag.require(bar.subVisible == sub)
    Swag.require(sub.ignoreNextRelease)

    host.mouseUp({0, 0})

    Swag.require(bar.subVisible == sub)
    Swag.require(not sub.ignoreNextRelease)
}

// A menu-bar popup carries the opened bar item inside its own themed area.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 200)
    let metrics = host.root.themeMetrics()
    let bar     = MenuCtrl.createBar(ref host.root, {0, 0, 300, 0})
    let sub     = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    bar.addPopup("File", sub)

    bar.computeLayoutBar()
    bar.hotIdx = 0
    bar.showHotPopup()

    Swag.require(bar.subVisible == sub)
    Swag.require(sub.popupBarItemIdx == 0)
    Swag.require(sub.popupBarItemSurfaceRect.height == bar.position.height)
    Swag.require(sub.position.y == -metrics.menuPopup_ShadowSize)
    Swag.require(sub.items[0]!.pos > metrics.menuPopup_ShadowSize + bar.position.height)
}

// A menu opened from the end of a line stands with its top-right corner on the anchor, and an
// entry that destroys something is set apart in the critical ink.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 320)

    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("Keep", Menu_New)
    popup.addSeparator()
    let destroy = popup.addItem("Clear All…", Menu_Quit)
    destroy.critical = true
    Swag.require(destroy.critical and not popup.items[0]!.critical)

    var placed: bool
    host.app.sigFrame += func|host = ref host, popup, placed = ref placed|(_)
    {
        if deref placed
        {
            return
        }

        let shadow = popup.themeMetrics().menuPopup_ShadowSize
        let body   = popup.surfaceRect()
        Swag.require(Math.abs(body.right() - shadow - 400) <= 1 and Math.abs(body.y + shadow - 40) <= 1)
        Swag.require(host.dismissPopupMenu())
        deref placed = true
    }

    discard popup.doModal({400, 40}, .TopRight, autoDestroy: true)
    Swag.require(placed)
    host.pump()
}

// An open popup takes the keys from the focused window, as it takes the pointer: End and Enter
// choose its last row, and Esc closes it without a choice.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    defer host.shutdown()

    let field = EditBox.create(ref host.root, "", {200, 200, 160, 30})
    field.setFocus()
    let button = IconButton.createQuiet(ref host.root)
    button.setIcon(host.theme.icon(.Folder, 16))
    button.setPosition({10, 10, 44, 34})
    for keys in [[Input.Key.End, Input.Key.Return], [Input.Key.Escape, Input.Key.Escape]]
    {
        let popup = MenuCtrl.createPopup(ref host.root)
        popup.addItem("First", "menu.first")
        popup.addItem("Second", "menu.second")
        var pressed: bool
        host.app.sigFrame += func|host = ref host, keys, pressed = ref pressed|(_)
        {
            if deref pressed or not host.capturedPopupMenu()
            {
                return
            }

            deref pressed = true
            host.keyPress(keys[0])
            if keys[1] != keys[0]
            {
                host.keyPress(keys[1])
            }
        }

        let chosen = popup.doModal(button, autoDestroy: true)
        host.app.sigFrame.clear()
        Swag.require(pressed)
        Swag.require(keys[0] == .End ? chosen == "menu.second" : chosen == null)
        Swag.require(field.hasFocus())
    }
}

// A column break opens a second column beside the first: Up and Down stay in a column, Left and
// Right move across at the same height, and a click lands on the column under the pointer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 400)
    defer host.shutdown()

    let menu  = MenuCtrl.createPopup(ref host.root)
    let left  = menu.addColumnHeader("Left", {44, 20}, func(_, _, _) {})
    menu.addItem("Tree", "left.tree")
    menu.addItem("Folder", "left.folder")
    menu.addColumnBreak()
    let right = menu.addColumnHeader("Right", {44, 20}, func(_, _, _) {})
    menu.addItem("Tree", "right.tree")
    menu.addItem("Folder", "right.folder")
    menu.computeLayoutPopup()

    let leftTree  = menu.itemRect(menu.itemAt(1))
    let rightTree = menu.itemRect(menu.itemAt(5))
    Swag.require(leftTree.y == rightTree.y and leftTree.right() < rightTree.x)
    Swag.require(left.pos == right.pos)
    Swag.require(menu.hitTestPopup(menu.localToSurface(Math.Point{rightTree.x + 4, rightTree.y + 4})) == 5)
    Swag.require(menu.hitTestPopup(menu.localToSurface(Math.Point{leftTree.x + 4, leftTree.y + 4})) == 1)

    var down = KeyEvent{kind: .Pressed, key: .Down}
    menu.handleKeyboard(ref down)
    Swag.require(menu.selectedIdx == 1)
    menu.handleKeyboard(ref down)
    menu.handleKeyboard(ref down)
    Swag.require(menu.selectedIdx == 1)

    var across = KeyEvent{kind: .Pressed, key: .Right}
    menu.handleKeyboard(ref across)
    Swag.require(across.accepted and menu.selectedIdx == 5)
    menu.handleKeyboard(ref down)
    Swag.require(menu.selectedIdx == 6)

    var back = KeyEvent{kind: .Pressed, key: .Left}
    menu.handleKeyboard(ref back)
    Swag.require(back.accepted and menu.selectedIdx == 2)

    var enter = KeyEvent{kind: .Pressed, key: .Return}
    menu.handleKeyboard(ref enter)
    Swag.require(menu.modalResult() == "left.folder")
}

// An entry with a detail line stands taller than one without, and the sheet is wide enough for
// the longer of its two lines.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 400)
    defer host.shutdown()

    let menu  = MenuCtrl.createPopup(ref host.root)
    let plain = menu.addItem("Text", "view.text")
    let rich  = menu.addItem("Image", "view.image")
    menu.computeLayoutPopup()
    let width = menu.position.width

    rich.detail = "Recommended for this file, and a long enough explanation"
    menu.computeLayoutPopup()
    Swag.require(rich.size > plain.size)
    Swag.require(menu.position.width > width)
}

// Closing a menu before its hover delay ends keeps the submenu closed.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    let popup = MenuCtrl.createPopup(ref host.root)
    let sub   = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    popup.addPopup("More", sub)
    var pressed: bool
    host.app.sigFrame += func|host = ref host, popup, pressed = ref pressed|(_)
    {
        if not deref pressed
        {
            deref pressed = true
            host.moveMouse(popup.localToSurface(popup.itemRect(popup.itemAt(0))).center())
            Swag.require(popup.timer != null)
            host.keyPress(.Escape)
        }
    }

    Swag.require(popup.doModal({40, 40}) == null)
    Swag.require(pressed)
    host.fireTimers()
    Swag.require(popup.subVisible == null and sub.isHidden())
    Swag.require(host.app.mouseCaptureWnd == null)

    // The next opening starts with nothing chosen.
    host.app.sigFrame.clear()
    host.app.sigFrame += func|popup|(_)
    {
        Swag.require(popup.hotIdx == Swag.U32.Max)
        popup.setEndModal(null)
    }

    discard popup.doModal({40, 40})
}

// Choosing an entry closes the submenu that stands open below it, under a menu bar too.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    let bar  = MenuCtrl.createBar(ref host.root, {0, 0, 400, 0})
    let file = MenuCtrl.createPopup(ref host.root)
    let deep = MenuCtrl.createPopup(ref host.root)
    deep.addItem("Deep", "menu.deep")
    file.addPopup("More", deep)
    file.addItem("Open", Menu_Open)
    bar.addPopup("File", file)
    bar.computeLayoutBar()
    host.click(Math.Point{bar.itemAt(0).pos + 4, bar.position.height * 0.5})
    Swag.require(bar.subVisible == file)
    file.hotIdx = 0
    file.showHotPopup()
    Swag.require(file.subVisible == deep and not deep.isHidden())
    file.setEndModal(Menu_Open)
    Swag.require(file.isHidden() and deep.isHidden() and file.subVisible == null)
    Swag.require(host.app.mouseCaptureWnd == null)
}

// A disabled submenu entry stays closed under the pointer.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    let popup = MenuCtrl.createPopup(ref host.root)
    let sub   = MenuCtrl.createPopup(ref host.root)
    sub.addItem("Open", Menu_Open)
    popup.addPopup("More", sub).disabled = true
    popup.computeLayoutPopup()
    popup.hotIdx = 0
    popup.showHotPopup()
    Swag.require(popup.subVisible == null and sub.isHidden())
}

// Separators show only between two entries: hiding entries leaves no line and no gap behind.
#test
{
    var host: Testing.HeadlessHost
    host.setup(440, 320)
    let popup = MenuCtrl.createPopup(ref host.root)
    popup.addItem("First", "menu.first")
    popup.addSeparator()
    popup.addItem("Middle", "menu.middle")
    popup.addSeparator()
    popup.addItem("Last", "menu.last")
    let alone = MenuCtrl.createPopup(ref host.root)
    alone.addItem("Middle", "menu.middle")
    alone.computeLayoutPopup()
    popup.items[0]!.hidden = true
    popup.items[4]!.hidden = true
    popup.computeLayoutPopup()
    Swag.require(popup.items[2]!.pos == alone.items[0]!.pos)
    Swag.require(popup.position.height == alone.position.height)

    popup.items[0]!.hidden = false
    popup.items[2]!.hidden = true
    popup.items[4]!.hidden = false
    popup.computeLayoutPopup()
    Swag.require(popup.items[1]!.collapsed != popup.items[3]!.collapsed)
}
