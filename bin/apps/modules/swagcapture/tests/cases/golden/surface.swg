#global private

using Core.Serialization
using Swag, Core

// A saved-file confirmation follows the visible canvas as the inspector folds away.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false, caption: true)
    defer host.shutdown()
    main.confirm(appStrings().msg_Saved, "capture.png", appStrings().act_Show)
    let visible = main.editArea.surfaceRect()
    let inset   = main.floatingInsets()
    let center  = visible.horzCenter() + (inset.left - inset.right) * 0.5
    Swag.require(main.toast.isVisible() and Math.abs(main.toast.surfaceRect().horzCenter() - center) <= 1)
    Swag.require(main.toast.surfaceRect().right() <= visible.right() - inset.right)
    var image = host.renderSettled(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "edit.toast.saved.encre")

    main.inspector.setFolded(true)
    main.applyLayout()
    let folded = visible.horzCenter() + main.floatingInsets().left * 0.5
    Swag.require(Math.abs(main.toast.surfaceRect().horzCenter() - folded) <= 1)
}

// Opens the shipped library page with the same deterministic dark geometry used by its surface
// golden. Menu snapshots must exercise the real command-bar button and its real modal path: a
// detached MenuCtrl would miss precisely the anchor junction these tests protect.
func testSetupLibrarySurface(host: *Gui.Testing.HeadlessHost)->*MainWnd
{
    let main = testSetupSurfaceMain(host)
    testEmptyTrash()
    g_Library.loaded = true
    main.swapLibraryMode()

    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)
    main.applyLayout()
    host.finishAnimations()
    return main
}

// Presses one real library command, captures its attached popup while the modal loop owns the
// surface, then dismisses it. The full-surface image keeps the button, the junction and the menu
// body in one regression boundary.
func testAssertLibraryMenuGolden(host: *Gui.Testing.HeadlessHost, main: *MainWnd, button: *IconButton, golden: string)
{
    var captured: bool
    host.app.sigFrame += func|host, main, button, golden, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        let menu = host.capturedPopupMenu()
        Swag.require(menu != null)
        Swag.require(not button.icon.isValid())
        Swag.require(menu.themeMetrics().menuPopup_IconSize == themeRowIconSize(main.themeMetrics()))
        var image = host.render(main)
        Pixel.Testing.assertImageGolden(ref image, golden)
        let menuDismissed = host.dismissPopupMenu()
        Swag.require(menuDismissed)
        deref captured = true
    }

    button.sigPressed.call(cast(*Button, button))
    Swag.require(captured)
    host.pump()
}

// Opens the option sheet of `button`, follows the link worded `link` when there is one, and
// compares the library with the sheet open to `golden`.
func testAssertLibrarySheetGolden(host: *Gui.Testing.HeadlessHost, main: *MainWnd, button: *IconButton, golden: string, link: maybe string = null)
{
    var captured: bool
    host.app.sigFrame += func|host, main, golden, link, captured = ref captured|(_)
    {
        let sheet = host.capturedOptionSheet()
        if deref captured or not sheet
        {
            return
        }

        host.finishAnimations()
        if link
        {
            Swag.require(sheet.activateRow(link))
            host.finishAnimations()
        }

        var image = host.render(main)
        Pixel.Testing.assertImageGolden(ref image, golden)
        sheet.close()
        deref captured = true
    }

    button.sigPressed.call(cast(*Button, button))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// Selects the forms `indices` of the capture the editor shows, lays the window out and renders it
// to `golden`; `whole` renders the surface with what floats over the view, such as a popover.
func testAssertEditGolden(host: *Gui.Testing.HeadlessHost, main: *MainWnd, indices: [..] const u64, golden: string, whole = false)
{
    let capture = unwrap main.getCapture()
    capture.selection.clear()
    for i in indices
    {
        capture.selection.add(i)
    }

    capture.selectionHasChanged()
    main.applyLayout()
    host.finishAnimations()

    var image = whole ? host.render(ref host.surfaceWnd) : host.render(main)
    Pixel.Testing.assertImageGolden(ref image, golden)
}

// Collects the colour swatches of the head of the inspector, in display order.
internal func testCollectSwatches(wnd: *Wnd, result: *Array!{*IconButton})
{
    for child in wnd.children
    {
        if child is IconButton as button where button.flags.has(.Popup)
        {
            result.add(button)
        }

        testCollectSwatches(child, result)
    }
}

// Names of the captures of the library golden.
const LibraryGoldenTitles = ["Side panel", "Error bubble", "Swag lexer", "Dark explorer", "Password"]

// The task row and command entrance in the shipped frame, at the minimum width and 125% scale.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false, caption: true, dpiScale: 1.25)
    defer discard catch main.appearanceButton.setAppearanceLanguage(Gui.ReferenceLanguage)
    expect main.appearanceButton.setAppearanceLanguage("fr")
    main.updateState()
    host.finishAnimations()
    let inset = main.themeMetrics().floating_Inset
    let panel = main.inspector.position
    Swag.require(Math.abs(panel.y - main.editArea.stripInset() - inset) <= 1)
    Swag.require(Math.abs(main.editArea.clientRect().bottom() - panel.bottom() - inset) <= 1)
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "tasks.frame.fr.papier")
}

// The caption glyph opens the generated application menu beside the mark in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        let menu = host.capturedPopupMenu()
        Swag.require(menu and menu.items.count > 0)
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.root.encre")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// The File menu starts with creating and opening work, followed by output and file actions.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false, caption: true, dpiScale: 1.25)
    defer
    {
        discard catch main.appearanceButton.setAppearanceLanguage(Gui.ReferenceLanguage)
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    expect main.appearanceButton.setAppearanceLanguage("fr")
    main.updateState()

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(appStrings().ui_MenuFile))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.file.fr.papier")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// Common capture actions stay one click from the root; the long settings get separate branches.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(appStrings().ui_MenuCapture))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.capture.encre")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// A nested capture choice stays within the window in Papier and keeps each menu level legible.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(appStrings().ui_MenuCapture))
        Swag.require(host.openPopupSubMenu(appStrings().act_DelayBefore))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.delay.papier")
        Swag.require(host.clickPopupMenuItem(ActionCaptureDelay.Delay0))
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// Image operations use direct rows with one section break, without another popup level.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(appStrings().ui_MenuImage))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.image.papier")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// The View family holds the current surface and zoom actions without old recent-strip sizes.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(appStrings().ui_MenuView))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.view.encre")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// The shared application menu offers each theme directly as an exclusive choice.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(Gui.strings().lens_Application))
        Swag.require(host.openPopupSubMenu(Gui.strings().appearance_Theme))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.theme.encre")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// The language submenu lists the system choice and every registered language in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, caption: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.openPopupSubMenu(Gui.strings().lens_Application))
        Swag.require(host.openPopupSubMenu(Gui.strings().appearance_Language))
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        Pixel.Testing.assertImageGolden(ref image, "appmenu.language.papier")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    main.menuLauncher.sigPressed.call(cast(*Button, main.menuLauncher))
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// Right-clicking a selection opens the editor's contextual actions in Encre.
#[Swag.TestTag("golden")]
#test
{
    let dark = true
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, main, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.capturedPopupMenu() != null)
        var image = host.render(main)
        Pixel.Testing.assertImageGolden(ref image, "edit.context-menu")
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    host.click({300, 300}, Input.MouseButton.Right)
    Swag.require(captured)
}

// Font size opens in the same widget-backed choice popup as the face, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let button = unwrap main.miniBar.sizeButton
    host.clickWnd(button)
    let popup = unwrap main.miniBar.choicePopover
    Swag.require(popup.list.lineCount() == TextChoiceSizes.count)
    host.finishAnimations()
    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.text-size-menu")
    button.hidePopup()
}

// The font choice has the same attached list and a real search field above it, in Papier.
#[Swag.TestTag("golden")]
#test
{
    // A test run sees no installed font, and a picture must not list the fonts of the machine
    // that recorded it: the families offered are named here, enough of them to scroll.
    g_MiniBarFonts.clear()
    for index in 24
    {
        g_MiniBarFonts.add(Pixel.SystemFontFamilyInfo{name: Format.toString("Test Family %{02}", index + 1)})
    }

    defer g_MiniBarFonts.clear()

    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let button = unwrap main.miniBar.faceButton
    host.clickWnd(button)
    let popup  = unwrap main.miniBar.choicePopover
    let filter = unwrap popup.filter
    Swag.require(popup.list.scrollWnd.scrollSize.y > popup.list.position.height)
    let frameWnd = unwrap popup.parent
    frameWnd.applyLayout()
    let frame = frameWnd.surfaceRect()
    var rows  = popup.list.listView.surfaceRect()
    Swag.require(Math.abs((rows.x - frame.x) - (frame.right() - rows.right())) <= 0.5)
    Swag.require(rows.x == filter.surfaceRect().x and rows.right() == filter.surfaceRect().right())
    host.keyPress(.Tab)
    host.keyPress(.Tab, .Shift)
    Swag.require(filter.hasVisibleFocus())
    host.finishAnimations()
    var allImage = host.render(main)
    Pixel.Testing.assertImageGolden(ref allImage, "edit.font-choice.all.paper")

    let scroll  = popup.list.scrollWnd
    let metrics = scroll.themeMetrics()
    let hit     = scroll.localToSurface(Math.Point{scroll.position.width - metrics.scrollBar_EdgeInset - metrics.scrollBar_HitSize * 0.5,
                                                   scroll.view.position.y + metrics.scrollBar_BoxMinSize * 0.5})
    Swag.require(host.mouseTargetAt(hit) == scroll, "the font scrollbar is outside its parent hit region")
    host.moveMouse(hit)
    host.mouseDown(hit)
    let dragged = Math.Point{hit.x, hit.y + 80}
    host.moveMouse(dragged)
    Swag.require(scroll.scrollPosition().y > 0, "dragging the font scrollbar did not scroll")
    host.mouseUp(dragged)
    scroll.setScrollPos(0, 0)

    filter.setText(main.theme().res.defaultTypeFaceR.familyName())
    Swag.require(popup.list.lineCount() > 0 and filter.hasFocus())
    frameWnd.applyLayout()
    host.finishAnimations()
    rows = popup.list.listView.surfaceRect()
    Swag.require(popup.list.scrollWnd.scrollSize.y <= popup.list.listView.position.height,
                 "a filtered font row should fit without a scrollbar")
    Swag.require(Math.abs((rows.x - frame.x) - (frame.right() - rows.right())) <= 0.5)
    let content = popup.paddedClientRect()
    Swag.require(Math.abs(filter.position.x - TextChoicePadding) <= 0.5)
    Swag.require(Math.abs(content.right() - filter.position.right() - TextChoicePadding) <= 0.5)
    let gutter = popup.themeMetrics().scrollBar_HitSize + popup.themeMetrics().scrollBar_EdgeInset
    Swag.require(Math.abs(content.right() - popup.list.position.right() - TextChoicePadding + gutter) <= 0.5)
    Swag.require(rows.x == filter.surfaceRect().x and rows.right() == filter.surfaceRect().right(),
                 "the font list and search field must keep the same visible edges")
    host.keyPress(.Tab)
    host.keyPress(.Tab, .Shift)
    Swag.require(filter.hasVisibleFocus())
    host.finishAnimations()
    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.font-choice.paper")
    button.hidePopup()
}

// The selection tool leaves the canvas clear until an object is chosen, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    main.editMode = .Selection
    main.updateState()
    Swag.require(not main.inspector.isLocallyVisible())
    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.selection.empty")
}

// An arrow: the inspector with its line ends as glyph rows in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    with let arrow = testAddArrow(unwrap main.getCapture(), 60, 190, 300, 70)
    {
        .borderColor = ColorRed
        .borderSize  = 6
        .endCap      = .ArrowAnchor
    }

    testAssertEditGolden(ref host, main, [0], "edit.arrow.paper")
}

// Several objects: their common settings, the alignment, the order and the layers, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap main.getCapture()
    discard testAddShape(capture, 30, 40, 150, 100)
    discard testAddShape(capture, 210, 40, 150, 100)
    let text = testAddText(capture, 90, 160, 200, 50)
    text.text = "Cards"
    testAssertEditGolden(ref host, main, [0, 1, 2], "edit.multi")

    // Shapes and a text have no preset in common: the row of presets leaves. The head counts
    // each kind, one or several.
    Swag.require(not main.quickWnd.isVisible())
    Swag.require(main.inspector.title == "2 ellipses · 1 text")

    Swag.require(MainWnd.countWords("% étape|% étapes", 1) == "1 étape" and MainWnd.countWords("% étape|% étapes", 3) == "3 étapes")

    // The layers list every object, the selected ones chosen; a row chooses its object alone.
    Swag.require(capture.selection.count == 3)

    // A third kind is named too when the words fit before the actions of the head.
    discard testAddArrow(capture, 20, 200, 120, 220)
    capture.selection.add(3)
    capture.selectionHasChanged()
    main.updateState()
    let kinds = MainWnd.describeKinds(capture)
    Swag.require(kinds == "2 ellipses · 1 text · 1 arrow")
    Swag.require(main.inspector.title == (main.titleFits(kinds) ? kinds.toString() : "4 objects"))
}

// A step marker: its shapes and its number on the mini-bar, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap main.getCapture()
    discard testAddStep(capture, 40, 40, 40, 40)
    discard testAddStep(capture, 300, 40, 40, 40)
    let third = testAddStep(capture, 160, 140, 40, 40)
    third.index = 3
    testAssertEditGolden(ref host, main, [2], "edit.step")

    // The number on the mini-bar is the number of the selected marker.
    var found = false
    for item in main.miniBar.items
    {
        if item.wnd is Stepper as stepper
        {
            Swag.require(stepper.value == 3)
            found = true
        }
    }

    Swag.require(found)
}

// A mask over varied screenshot pixels: its pixelation, edge, and kind choices in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap main.getCapture()
    capture.backImg.fillGradient(Color.fromArgb(0xFFF2E9DF), Color.fromArgb(0xFF4E79B4), Color.fromArgb(0xFFD5745A), Color.fromArgb(0xFF2A436D))
    capture.backImg.visitPixels()
    {
        if x >= 80 and x < 320 and y >= 98 and y < 146 and x % 28 < 18 and y % 16 < 6
        {
            deref cast(*u32, pix) = Color.fromArgb(0xFF233049).argb
        }
    }

    let mask = testAddImage(capture, 60, 80, 280, 40)
    mask.kind = .Pixelate
    testAssertEditGolden(ref host, main, [0], "edit.mask")

    // Saved styles that do not fit the normal content column stay in the overflow.
    let more = unwrap main.quickWnd.moreButton
    Swag.require(more.isLocallyVisible())
    main.quickWnd.openAllPresets(more)
    host.finishAnimations()
    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "edit.mask.presets")
}

// The colour popover opened from the inspector: the recent colours, the palette, the exact value
// and the opacity, in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap main.getCapture()
    discard testAddShape(capture, 60, 60, 220, 110)
    main.recentColors.add(Color.fromArgb(0xFFE5484D))
    main.recentColors.add(Color.fromArgb(0xFFF59E0B))
    capture.selection.add(0)
    capture.selectionHasChanged()
    main.applyLayout()
    host.finishAnimations()

    var swatches: Array!{*IconButton}
    testCollectSwatches(main.propWnd.topLayout, ref swatches)
    Swag.require(not swatches.isEmpty())
    swatches[0].sigPopupRequested.call(swatches[0])
    host.finishAnimations()

    // The colour being picked shows on the shape it changes: the popover, too tall to stand
    // beside it here, leaves its middle in view, and keeps off the inspector.
    let popover = unwrap testFindColorPopover(ref host.surfaceWnd)
    let frame   = unwrap popover.parent
    Swag.require(not frame.surfaceRect().contains(main.selectionSurfaceRect().center()))
    Swag.require(not frame.surfaceRect().intersects(main.inspector.surfaceRect()))

    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "edit.color.paper")
    swatches[0].hidePopup()
}

// Editing in place, right after a capture: the desktop dimmed, the zone in full light with its
// edge and its size, the one bar under it, and the keys at the foot, in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let editor = testSetupInPlace(ref host, dark: true)
    defer
    {
        g_Main?.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    // The kind joins the size chip above the zone; the bar holds the ten tools, colour,
    // destinations, Copy and the cross.
    Swag.require(editor.bar.isLocallyVisible())
    Swag.require(editor.bar.position.y >= editor.editWnd.editView.getCaptureRect().bottom())
    var image = host.render(editor)
    let golden = ClipboardSurvivesExit ? "inplace" : "inplace.linux"
    Pixel.Testing.assertImageGolden(ref image, golden)
}

// A fresh zone shows its kind beside the dimensions and offers the other icon-marked kinds in Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let editor = testSetupInPlace(ref host, dark: false)
    defer
    {
        g_Main?.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    var captured: bool
    host.app.sigFrame += func|host = ref host, captured = ref captured|(_)
    {
        if deref captured
        {
            return
        }

        Swag.require(host.capturedPopupMenu() != null)
        host.finishAnimations()
        var image = host.render(ref host.surfaceWnd)
        let golden = ClipboardSurvivesExit ? "inplace.kind-menu" : "inplace.kind-menu.linux"
        Pixel.Testing.assertImageGolden(ref image, golden)
        Swag.require(host.dismissPopupMenu())
        deref captured = true
    }

    host.clickWnd(unwrap editor.kindButton)
    host.app.sigFrame.clear()
    Swag.require(captured)
    host.pump()
}

// A callout whose words are typed in place: the field over its body, the hint of the tail, in
// Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture      = unwrap main.getCapture()
    with let callout = testAddCallout(capture, 60, 120, 220, 64)
    {
        .text      = "New panel"
        .backColor = ColorRed
        .tailX     = 180
        .tailY     = 60
    }

    capture.selection.add(0)
    capture.selectionHasChanged()
    main.applyLayout()
    main.editWnd.editView.beginTextEdit(callout)
    host.finishAnimations()
    Swag.require(main.editWnd.editView.isEditingText() and callout.editingText)

    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.callout")

    // Ending keeps the words as one step of the history.
    main.editWnd.editView.textLines[0].setText("New panels")
    main.editWnd.editView.endTextEdit()
    Swag.require(callout.text == "New panels" and not callout.editingText)
    capture.undo()
    Swag.require(callout.text == "New panel")
}

// A turned text of two lines set against the left edge, its words typed in place: the text
// stands level, each line a field against the left edge, in its face, its size and its ink, in
// Papier.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture   = unwrap main.getCapture()
    with let text = testAddText(capture, 60, 50, 260, 130)
    {
        .text      = "Release\nnotes"
        .fontSize  = 40
        .backColor = ColorRed
        .alignHorz = .LeftTop
        .rotate    = 20
    }

    capture.selection.add(0)
    capture.selectionHasChanged()
    main.applyLayout()
    main.editWnd.editView.beginTextEdit(text)
    host.finishAnimations()
    Swag.require(main.editWnd.editView.textLines.count == 2 and Math.isZeroEpsilon(text.rotate))

    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.text.paper")

    let scroll = main.propWnd.grid.scrollWnd
    Swag.require(not main.propWnd.scrollEdges().above)
    scroll.setScrollPos(0, scroll.scrollSize.y)
    host.finishAnimations()
    Swag.require(scroll.scrollPosition().y > 0)

    // The settings passing under the presets are cut by a hairline, and none waits below.
    Swag.require(main.propWnd.scrollEdges().above and not main.propWnd.scrollEdges().below)
    image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "edit.text.scrolled.paper")
    main.editWnd.editView.endTextEdit(keep: false)
}

// The library of the charter: the page title over the folder tabs and the tag chips, the quiet
// menus and the search beside the title, the captures with their names and facts under them.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupSurfaceMain(ref host)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    host.theme.setDark()
    host.theme.metrics.surfaceWnd_ShadowSize   = 0
    host.theme.metrics.surfaceWnd_CornerRadius = 0
    host.notify(.ThemeChanged)
    testEmptyTrash()

    g_Library.loaded = true
    main.swapLibraryMode()
    main.applyLayout()
    host.finishAnimations()

    // A few captures with names, tags and ratings, one of them chosen.
    let lib = main.libWnd
    for i in 5
    {
        with let it = testAddLibraryItem(lib.view, Format.toString("capture%.scc", i), 1000, cast(u16, 20 + i), title: LibraryGoldenTitles[i])
        {
            .capture!.width = 1280
            .capture.height = i == 0 ? 256 : 800
            .capture.rating = cast(u8, i % 3)
            .capture.tags.add(i % 2 == 0 ? "gui" : "scope")
            var preview = Image.create(64, .capture.height / 20, .BGRA8)
            preview.fill(i % 2 == 0 ? Argb.White : Argb.DarkGray)
            .texture = host.app.renderer.addImage(preview)
        }
    }

    lib.view.selModel.select(1)
    lib.view.hotItem = 2
    lib.setSortMethod(.Modified)
    lib.refreshAutomaticFilters(force: true)
    main.applyLayout()

    // The page stands on the ground of the window, its header clear of the strip.
    Swag.require(main.libWnd.backgroundStyle == .Window)
    Swag.require(main.libWnd.captureHost.backgroundStyle == .Transparent)
    Swag.require(main.libWnd.header.surfaceRect().y >= main.libWnd.surfaceRect().y + main.libWnd.stripInset())

    var image = host.render(main)
    for item in lib.view.items
    {
        Swag.require(item.rect.right() <= lib.view.paddedClientRect().right() + 0.5,
                     "a library thumbnail overlaps the scrollbar gutter")
    }

    Pixel.Testing.assertImageGolden(ref image, "library.surface")
}

// The Library lens paints a selected rating with the theme's filled star glyph.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupLibrarySurface(ref host)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = testAddLibraryItem(main.libWnd.view, "rating.scc", 1000, 22)
    capture.capture!.rating = 3
    main.libWnd.view.selModel.select(0)
    main.libWnd.view.focusItem = 0
    main.lens.open()
    var ratingRow = Swag.U64.Max
    var steps     = 0_u64
    for row, index in main.lens.rows
    {
        if row.entry == Lens.InlineRow and row.section.label == appStrings().act_Rating
        {
            ratingRow = index
            break
        }

        if row.entry == Lens.InlineRow or row.entry < row.section.entries.count
        {
            steps += 1
        }
    }

    Swag.require(ratingRow != Swag.U64.Max)
    for steps
    {
        host.keyPress(.Down)
    }

    Swag.require(main.lens.chosen == ratingRow)
    host.finishAnimations()

    var rating: maybe *Lens.Section
    for section in main.lens.results.sections where section and section.label == appStrings().act_Rating
    {
        rating = section
    }

    Swag.require(rating and rating.entries[3].paint != null)

    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "library.lens.rating")
    main.lens.close()
    host.finishAnimations()
}

// The quiet menus of the library open their sheet or their menu joined to the word that opened it.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupLibrarySurface(ref host)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    testAssertLibrarySheetGolden(ref host, main, main.libWnd.viewBtn, "library.options.view")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupLibrarySurface(ref host)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    testAssertLibrarySheetGolden(ref host, main, main.libWnd.viewBtn, "library.options.sort", appStrings().ui_SortBy)
}

#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupLibrarySurface(ref host)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    testAssertLibrarySheetGolden(ref host, main, main.libWnd.filterBtn, "library.options.filter")
}

#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupLibrarySurface(ref host)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    testAssertLibraryMenuGolden(ref host, main, main.libWnd.folderBtn, "library.menu.folders")
}

// The quick styles of every tool with saved presets, as the inspector shows the row of the tool in
// hand: each preset a small picture of the shape it draws, in its own colours, on the raised
// ground, the preset in force ringed in Arc, then the cell that keeps a new one; in Encre.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    // Two columns of tools, as the picture lays them out.
    const Modes = [EditMode.Shape, EditMode.Arrow, EditMode.Line, EditMode.Polygon, EditMode.Draw, EditMode.Highlight,
                   EditMode.Text, EditMode.Callout, EditMode.Step, EditMode.Image, EditMode.PixSel]
    const Second     = 6
    const LabelWidth = 108.0
    const Pad        = 24.0
    let metrics    = main.themeMetrics()
    let strip      = 6 * QuickChipWidth
    with let panel = Wnd.create!{Wnd}(main, null, {0, 0, 1024, 640})
    {
        .backgroundStyle = .Window
    }

    var hoverCell: maybe *QuickButton
    var x = Pad
    var y = Pad
    for mode, index in Modes
    {
        if index == Second
        {
            x += LabelWidth + strip + 2 * Pad
            y = Pad
        }

        main.editMode = mode
        let quick = QuickWnd.create(panel, main)
        quick.setDefault()
        quick.setPosition(Math.Rectangle{x + LabelWidth, y, strip, QuickChipHeight})
        quick.updateQuickStyles(forceRebuild: true)
        Swag.require(quick.layout.children.count > 1)
        if mode == .Shape
        {
            hoverCell = quick.rowCells()[0]
        }

        Label.create(panel, mode.name(), Math.Rectangle{x, y, LabelWidth, QuickChipHeight}, flags: .SecondaryText)
        y += quick.position.height + metrics.inspector_RowGap
        Swag.require(y <= panel.position.height)
    }

    host.finishAnimations()
    var image  = host.render(panel)
    var golden = String.from("presets")
    #static if #os == Swag.TargetOs.Linux
    {
        golden += ".linux"
    }

    Pixel.Testing.assertImageGolden(ref image, golden)

    let cell = unwrap hoverCell
    host.moveMouse(cell.surfaceRect().center())
    host.finishAnimations()
    image  = host.render(panel)
    golden = String.from("presets.hover")
    #static if #os == Swag.TargetOs.Linux
    {
        golden += ".linux"
    }

    Pixel.Testing.assertImageGolden(ref image, golden)
}

// The shape overflow in Papier shows the light, dark, filled and outlined choices on one
// consistent chip ground, with the same menu geometry as the editor.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    main.editMode = .Shape
    main.updateState()
    main.quickWnd.updateQuickStyles(forceRebuild: true)
    let more = unwrap main.quickWnd.moreButton
    Swag.require(more.isLocallyVisible())
    main.quickWnd.openAllPresets(more)
    host.finishAnimations()
    Swag.require((assume cast(*PresetPopover, unwrap main.quickWnd.allPresets)).columns == 4)

    var image = host.render(ref host.surfaceWnd)
    Pixel.Testing.assertImageGolden(ref image, "edit.shape.presets.paper")
}

// A selected form whose properties are not saved leads the QuickStyle strip, ahead of saved
// presets, with a separate plus that keeps that style. Papier shows the state.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let capture = unwrap main.getCapture()
    let shape   = testAddShape(capture, 64, 48, 72, 48)
    shape.borderColor = Argb.Blue
    capture.selection.add(capture.forms.count - 1)
    capture.selectionHasChanged()
    main.quickWnd.updateQuickStyles(forceRebuild: true)
    host.finishAnimations()

    var image = host.render(main)
    Pixel.Testing.assertImageGolden(ref image, "quickstyle.selection.paper")
}

// The lens as a reader meets it in the editor, with its stable capture and output actions.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    for query, index in ["", "arr"]
    {
        main.lens.open(query)
        host.finishAnimations()
        var image = host.render(main)
        Pixel.Testing.assertImageGolden(ref image, index == 0 ? "showcase.lens.empty" : "showcase.lens.query")
        main.lens.close()
        host.finishAnimations()
    }
}

// Quiet readings at the bottom of the real editor open upward without joining the window edge.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: false, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    testAssertLibraryMenuGolden(ref host, main, main.sizeReading, "editor.menu.size.paper")
    host.app.sigFrame.clear()
    testAssertLibraryMenuGolden(ref host, main, main.zoomReading, "editor.menu.zoom.paper")
}

// The strip of recent captures at the foot of the editor, in Encre: pictures of several shapes,
// the one being edited, one under the pointer, and one whose linked image changed since.
#[Swag.TestTag("golden")]
#test
{
    var host: Gui.Testing.HeadlessHost
    let main = testSetupEditorSurface(ref host, dark: true, text: false)
    defer
    {
        main.libWnd.requestClose()
        host.shutdown()
        g_Main = null
    }

    let sizes: [5] Math.Point = [{320, 200}, {200, 200}, {956, 189}, {160, 240}, {320, 180}]
    let inks:  [5] u32        = [0xFF3A6EA5, 0xFFE8E6E1, 0xFF2A2C33, 0xFFB0532B, 0xFF4F7A4A]
    for size, i in sizes
    {
        var preview = Image.create(cast(s32, size.x), cast(s32, size.y), .BGRA8)
        preview.fill(Color.fromArgb(inks[i]))
        if i == 2
        {
            // Keep a visible landmark at each end of the panoramic capture.
            preview.visitPixels()
            {
                if x < 100 or x >= 856
                {
                    deref cast(*u32, pix) = x < 100 ? 0xFF3A6EA5 : 0xFFB0532B
                }
            }
        }

        // Untyped: a short String declared with its type from a call reads zeroed (compiler.core.094).
        var file = Format.toString("recent%", i)
        file += ".scc"
        main.recentWnd.addRecent(file, preview, front: false, linkedUpToDate: i != 3, linked: i == 3 ? "linked.png" : "")
    }

    main.recentWnd.recentView.selected = 1
    main.recentWnd.recentView.hotItem  = 2
    main.showRecentBar(true)
    host.finishAnimations()
    main.applyLayout()

    var image = host.renderSettled(main)
    Pixel.Testing.assertImageGolden(ref image, "recent.bar")
}
