#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

const PopupHeadless_Item2 = "PopupHeadless.Item2"

var PopupHeadlessChangedCount:        u32
var PopupListContentPaintCount:       u32
var PopupListContentPaintFlags:       PaintItemFlags
var PopupVisibilityOpenCount:         u32
var PopupVisibilityCloseCount:        u32
var PopupVisibilityOpenRange:         PopupListVisibleRange
var PopupVisibilityCloseSawDetached:  bool
var PopupVisibilityCloseSawLivePopup: bool

func popupHeadlessChanged(_: *ComboBox, _: u32)
{
    PopupHeadlessChangedCount += 1
}

func popupListContentPainter(_: *PopupListCtrlItem, _: *PaintContext, _: Math.Rectangle, flags: PaintItemFlags)
{
    PopupListContentPaintCount += 1
    PopupListContentPaintFlags = flags
}

func popupVisibilityChanged(_: *Wnd, popup: *PopupListCtrl, opened: bool)
{
    if opened
    {
        PopupVisibilityOpenCount += 1
        PopupVisibilityOpenRange = popup.visibleItemRange()
    }
    else
    {
        PopupVisibilityCloseCount += 1
    }
}

func popupVisibilityReenterClose(wnd: *Wnd, popup: *PopupListCtrl, opened: bool)
{
    if opened
    {
        return
    }

    let combo = assume cast(*ComboBox, wnd)
    PopupVisibilityCloseSawDetached  = combo.popup == null
    PopupVisibilityCloseSawLivePopup = not popup.isPendingDestroy
    combo.closePopup()
    combo.addItem("Added during close")
    PopupVisibilityCloseCount += 1
}

// The public visible range includes partially visible rows, counts separators, and the combo
// lifecycle signal exposes a popup only while it is alive.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let popup = PopupListCtrl.create(ref host.root)
    popup.itemHeight      = 30
    popup.separatorHeight = 8
    popup.maximumHeight   = 30
    popup.addItem("A")
    popup.addSeparator()
    popup.addItem("B")
    popup.addItem("C")
    popup.show(20, 20, 120)
    var atlasImage = Image.create(8, 8, .RGBA8)
    atlasImage.fill(Argb.Lime)
    var atlas = ImageList.create(host.app.renderer.addImage(ref atlasImage), 8, 8, 1)
    let icon  = Icon.from(ref atlas, 0, 16, 16)
    popup.setItemIcon(0, icon)
    Swag.require(popup.items[0]!.icon == icon)
    popup.scrollWnd.setScrollPos(0, 33)
    let visible = popup.visibleItemRange()
    Swag.require(visible.first == 1 and visible.end == 3,
                 Format.toString("visible range %, %", visible.first, visible.end).toString())
    host.app.setMouseCaptureRaw(null)
    popup.destroy()
    host.pump()
    atlas.release(host.app.renderer)

    PopupVisibilityOpenCount  = 0
    PopupVisibilityCloseCount = 0
    let combo = ComboBox.create(ref host.root, {20, 20, 160, 26})
    combo.popupItemHeight    = 36
    combo.popupIconSize      = 32
    combo.maximumPopupHeight = 72
    combo.sigPopupChanged    += ref popupVisibilityChanged
    for index in 8
    {
        combo.addItem(Format.toString("Entry %", index))
    }

    host.click({100, 33})
    Swag.require(PopupVisibilityOpenCount == 1 and combo.popup != null)
    Swag.require(combo.popup.itemHeight == 36 and combo.popup.iconSize == 32)
    Swag.require(PopupVisibilityOpenRange.first == 0 and PopupVisibilityOpenRange.end > 0)
    combo.closePopup()
    Swag.require(PopupVisibilityCloseCount == 1 and combo.popup == null)
    host.app.setMouseCaptureRaw(null)
    host.pump()
}

// A close observer may close the combo again or mutate its items while the old popup is borrowed.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    PopupVisibilityCloseCount        = 0
    PopupVisibilityCloseSawDetached  = false
    PopupVisibilityCloseSawLivePopup = false

    let combo = ComboBox.create(ref host.root, {20, 20, 160, 26})
    combo.addItem("Before close")
    combo.sigPopupChanged += ref popupVisibilityReenterClose
    host.click({100, 33})
    let closingPopup = combo.popup
    Swag.require(closingPopup != null)

    combo.closePopup()
    Swag.require(PopupVisibilityCloseCount == 1)
    Swag.require(PopupVisibilityCloseSawDetached and PopupVisibilityCloseSawLivePopup)
    Swag.require(combo.popup == null and closingPopup.isPendingDestroy)
    Swag.require(combo.items.count == 2 and combo.items[1]!.name.text == "Added during close")
    host.app.setMouseCaptureRaw(null)
    host.pump()
}

// Clicking a (select) combobox opens its popup; selecting an item closes it
// and updates the selection.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)
    host.recordCommands()
    PopupHeadlessChangedCount = 0

    let combo = ComboBox.create(ref host.root, {20, 20, 160, 26})
    combo.sigChanged += ref popupHeadlessChanged
    combo.addItem("One")
    combo.addItem("Two", PopupHeadless_Item2)
    combo.addItem("Three")

    Swag.require(combo.popup == null)

    host.click({100, 33})
    Swag.require(combo.popup != null)

    // Selecting item 1 via the popup routes back to the combobox.
    let popup = combo.popup
    popup.sigClosed!(popup, 1)
    host.pump()
    Swag.require(combo.popup == null)
    Swag.require(combo.selectedIndex == 1)
    Swag.require(PopupHeadlessChangedCount == 1)
    Swag.require(host.lastCommand == PopupHeadless_Item2)

    host.app.setMouseCaptureRaw(null)
}

// Clicking an open combobox again hides the popup.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)
    let combo = ComboBox.create(ref host.root, {20, 20, 160, 26})
    combo.addItem("One")
    combo.addItem("Two")

    host.click({100, 33})
    Swag.require(combo.popup != null)

    // The open popup captured the mouse; closing it via its own dismiss path.
    let popup = combo.popup
    popup.sigClosed!(popup, Swag.U32.Max)
    host.pump()
    Swag.require(combo.popup == null)
    Swag.require(combo.selectedIndex == Swag.U32.Max)

    host.app.setMouseCaptureRaw(null)
}

// PopupListCtrl data model: items and separators.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)
    let popup = PopupListCtrl.create(ref host.root)
    Swag.require(popup.itemHeight == 24)
    Swag.require(popup.iconSize == 16)
    popup.addItem("A")
    popup.addSeparator()
    popup.addItem("B")

    Swag.require(popup.items.count == 3)
    Swag.require(not popup.items[0]!.isSeparator)
    Swag.require(popup.items[1]!.isSeparator)
    Swag.require(popup.selectedIndex == Swag.U32.Max)

    popup.itemHeight      = 30
    popup.separatorHeight = 8
    popup.show(20, 20, 100)
    Swag.require(popup.scrollWnd.scrollSize.y == 68)
    host.app.setMouseCaptureRaw(null)

    popup.destroy()
    host.pump()
}

// A popup list item keeps its command identifier after the source string changes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)
    let popup    = PopupListCtrl.create(ref host.root)
    let expected = "PopupList.Dynamic.Command.Identifier"
    var source   = Core.String.from(expected)
    let item     = popup.addItem("Entry", source.toString())
    source[0] = 'X'

    Swag.require(item.id == expected)
}

// The popup lets the scrolling list grow into its right padding without moving its text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)
    let popup = PopupListCtrl.create(ref host.root)
    popup.maximumHeight = 90
    for index in 20
    {
        discard popup.addItem(Format.toString("Entry %", index))
    }

    popup.show(20, 20, 180)

    let scroll = popup.scrollWnd
    let gutter = host.theme.metrics.scrollBar_HitSize + host.theme.metrics.scrollBar_EdgeInset
    Swag.require(scroll.scrollSize.y > scroll.view.position.height)
    Swag.require(scroll.position.x == popup.padding.x)
    Swag.require(scroll.position.width == popup.position.width - popup.padding.x - popup.padding.z + gutter)
    Swag.require(scroll.view.position.x == 0 and scroll.view.position.width == scroll.position.width - gutter)
    scroll.setScrollSize(0, 0)
    Swag.require(scroll.position.x == popup.padding.x and scroll.position.width == popup.position.width - popup.padding.x - popup.padding.z)
    host.app.setMouseCaptureRaw(null)
    popup.destroy()
    host.pump()
}

// A naturally sized popup rounds its committed frame up, so a fractional row height does not
// create a scrollbar for content that is supposed to fit without scrolling.
#test
{
    for scale in [1.0_f32, 1.25_f32, 1.5_f32, 1.75_f32, 2.0_f32]
    {
        var host: Testing.HeadlessHost
        host.setup(320, 240, scale)

        let popup = PopupListCtrl.create(ref host.root)
        popup.maximumHeight = 240
        for count in 8
        {
            popup.itemHeight = 24.1 + cast(f32, count) * 0.1
            popup.addItem("Fractional row")
            popup.show(20, 20, 100)

            Swag.require(popup.scrollWnd.scrollSize.y <= popup.scrollWnd.view.position.height)
        }

        host.app.setMouseCaptureRaw(null)
        popup.destroy()
        host.pump()
    }
}

// A list whose entries are painted samples opens with nothing highlighted.
//
// Its check mark already says which entry is current, and the opening highlight would put the
// accent ground behind that entry's sample as well: a sample of a stroke then reads as a bar of
// colour rather than as the stroke it draws.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)

    let popup = PopupListCtrl.create(ref host.root)
    popup.addItem("A")
    popup.addItem("B")
    popup.setSelectedIndex(1)
    popup.show(20, 20, 100)

    let view = assume cast (*PopupListView, popup.scrollWnd.view)
    Swag.require(view.hotIdx == 1)
    host.app.setMouseCaptureRaw(null)
    popup.destroy()
    host.pump()

    let marked = PopupListCtrl.create(ref host.root)
    marked.markSelectionOnly = true
    marked.addItem("A")
    marked.addItem("B")
    marked.setSelectedIndex(1)
    marked.show(20, 20, 100)

    let markedView = assume cast (*PopupListView, marked.scrollWnd.view)
    Swag.require(markedView.hotIdx == Swag.U32.Max)

    // The keyboard still starts from the selection, so the first step up lands before it.
    marked.moveHighlight(-1)
    Swag.require(markedView.hotIdx == 0)

    host.app.setMouseCaptureRaw(null)
    marked.destroy()
    host.pump()
}

// A visual preset remains a popup-list row: it gets the list's checked and hot state instead of
// borrowing an icon-button rail for a piece of custom content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 200)
    PopupListContentPaintCount = 0
    PopupListContentPaintFlags = .None

    let popup = PopupListCtrl.create(ref host.root)
    let item  = popup.addItem("")
    item.contentPainter = ref popupListContentPainter
    popup.setSelectedIndex(0)
    popup.show(20, 20, 100)
    discard host.render()

    Swag.require(PopupListContentPaintCount == 1)
    Swag.require(PopupListContentPaintFlags.has(.Checked))

    host.app.setMouseCaptureRaw(null)
    popup.destroy()
    host.pump()
}
