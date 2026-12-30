#global public

using Core, Pixel

// Stores one selectable item or separator in a popup list.
struct PopupListCtrlItem
{
    public
    {
        using base:  Item     // Embedded label, icon, identifier, and user data.
        isSeparator: bool     // Whether this entry separates groups and cannot be selected.
        disabled:    bool     // Whether the entry stays visible but cannot be chosen.

        // Optional content painter, called inside this entry's selection ground instead of its
        // icon and wording. It receives Checked for the stored selection and Hot for the row
        // under the pointer, so a visual preset keeps the same interaction language as a text
        // entry without becoming a grid of buttons.
        contentPainter: maybe func||(*PopupListCtrlItem, *PaintContext, Math.Rectangle, PaintItemFlags)
    }

    commandId: String     // Owns a dynamically supplied identifier for as long as this item exists.
}

// Half-open item-index range intersecting a popup list's scroll viewport.
struct PopupListVisibleRange
{
    public
    {
        first: u32     // First visible item index.
        end:   u32     // One past the last visible item index.
    }
}

// Displays a temporary list that commits one highlighted item or reports cancellation.
struct PopupListCtrl
{
    public
    {
        using frameWnd: FrameWnd     // Embedded framed-window behavior and presentation.

        itemHeight:      f32 = 24      // Height of selectable rows in logical units.
        iconSize:        f32 = 16      // Square size used for every item icon; zero uses each descriptor's own size.
        separatorHeight: f32 = 15      // Height of separator rows in logical units.
        minimumWidth:    f32 = 100     // Minimum popup width in logical units.
        maximumHeight:   f32 = 300     // Maximum popup height in logical units.
        fitHorizontally: bool          // Whether fitting may mirror horizontal placement around the owner.
        fitVertically:   bool          // Whether fitting may mirror vertical placement around the owner.

        // Leaves the check mark alone to say which entry is current, so the list opens with
        // nothing highlighted. Use it when the entries are painted samples rather than wording:
        // the opening highlight would put its accent ground behind one of them, and a sample of a
        // stroke drawn on that ground reads as a bar of colour instead of as the stroke it draws.
        markSelectionOnly: bool

        // Emitted when the popup closes; the index is U32.Max when the action was canceled.
        sigClosed: maybe func||(*PopupListCtrl, u32)

        readonly
        {
            items: ArrayPtr!{PopupListCtrlItem}     // Entries in display order.
            selectedIndex = Swag.U32.Max            // Initially highlighted item, or U32.Max.
            #[Swag.View]
            late scrollWnd: *ScrollWnd              // Scrollable viewport owned by the popup.
        }
    }

    maxIconSize: s32     // Widest item icon, used to align labels.
}

public impl PopupListCtrl
{
    // Returns the half-open item range intersecting the current viewport.
    //
    // Separator rows count
    // as items, and partially visible rows are included.
    mtd visibleItemRange()->PopupListVisibleRange
    {
        var result: PopupListVisibleRange
        let top    = .scrollWnd.scrollPosition().y
        let bottom = top + .scrollWnd.paddedClientRect().height
        if bottom <= top or .items.count == 0
        {
            return result
        }

        var y = 0_f32
        for itemIt, i in .items
        {
            let item   = unwrap itemIt
            let height = item.isSeparator ? .separatorHeight : .itemHeight
            if y + height > top and y < bottom
            {
                if result.end == 0
                {
                    result.first = cast(u32, i)
                }

                result.end = cast(u32, i + 1)
            }

            y += height
            if y >= bottom
            {
                break
            }
        }

        return result
    }

    // Replaces an entry's icon after it has been added, then refreshes the visible popup.
    mtd setItemIcon(index: u32, icon: Icon)
        where .items keeps icon
    {
        if index >= .items.count
        {
            return
        }

        .items[index]!.icon = icon
        .maxIconSize        = 0
        for itemIt in .items
        {
            let item = unwrap itemIt
            if item.icon.isValid()
            {
                let iconWidth = .iconSize != 0 ? .iconSize : item.icon.sizeX
                .maxIconSize = Math.max(.maxIconSize, cast(s32, iconWidth))
            }
        }

        .scrollWnd.view.invalidate()
    }
}

// Implements painting and input inside a popup list.
internal struct PopupListView
{
    using wnd: Wnd                    // Embedded window behavior and presentation.
    #[Swag.View]
    late list: *PopupListCtrl         // Popup list whose entries this view paints.
    hotIdx:    u32 = Swag.U32.Max     // Highlighted entry, or U32.Max.
    closing:   bool                   // Whether the popup is already closing.
}

internal impl IWnd for PopupListView
{
    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        switch evt.kind
        {
        case .Lost:

            // The focus left the popup (clicked elsewhere, another window, ...):
            // dismiss it.
            if not .closing and evt.other != .parent
            {
                .close(Swag.U32.Max)
            }

        default:
            break
        }
    }

    // Keyboard control of the popup when it holds the focus directly. The property
    // grid keeps the focus and forwards keys via PopupListCtrl.key* instead, but a
    // standalone focused popup still works through this path.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        switch evt.key
        {
        case .Up:             .moveHot(-1)
        case .Down:           .moveHot(1)
        case .Home:           .moveHotEdge(forward: true)
        case .End:            .moveHotEdge(forward: false)
        case .Return, .Space: .close(.hotIdx)
        case .Escape:         .close(Swag.U32.Max)
        default:              return
        }

        evt.accepted = true
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let mouseInRect = .surfaceRect().contains(evt.surfacePos)
        let pos         = .surfaceToLocal(evt.surfacePos)
        let hit         = mouseInRect ? .hitAt(pos) : Swag.U32.Max

        // The popup holds the mouse capture, so a MouseMove is delivered every frame
        // even when the cursor is still. Only let the mouse move the highlight when it
        // actually moves over the popup, otherwise a keyboard-driven highlight would
        // be wiped each frame.
        let mouseMoved = evt.delta.x != 0 or evt.delta.y != 0
        if evt.kind == .Move and mouseMoved and mouseInRect and hit != .hotIdx
        {
            .hotIdx = hit
            .invalidate()
        }

        if evt.kind == .Pressed and evt.button == .Left
        {
            // Click inside selects the item under the cursor; click outside cancels.
            if mouseInRect
            {
                .close(hit)
                return
            }

            if not .parent!.surfaceRect().contains(evt.surfacePos)
            {
                .close(Swag.U32.Max)
                return
            }
        }

        evt.accepted = evt.kind == .Leave
    }

    // Item index under a local position, or U32.Max when over a separator or empty
    // space.
    private mtd hitAt(pos: Math.Point)->u32
    {
        var y = pos.y + .scrollPos.y
        for vIt, i in .list.items
        {
            let v = unwrap vIt
            let h = v.isSeparator ? .list.separatorHeight : .list.itemHeight
            if y <= h
            {
                if v.isSeparator
                {
                    return Swag.U32.Max
                }

                return v.disabled ? Swag.U32.Max : cast(u32, i)
            }

            y -= h
        }

        return Swag.U32.Max
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter

        let theme   = .theme()
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let rects   = .themeRects()

        var clientRect = .clientRect()
        clientRect.offset(.scrollPos)

        var labelPos:  Math.Rectangle
        var colorText: Color

        var y = 0_f32
        for i, idx in .list.items
        {
            let it = unwrap i
            labelPos.x      = clientRect.x
            labelPos.y      = y
            labelPos.width  = clientRect.width
            labelPos.height = .list.itemHeight

            var format: RichStringFormat
            colorText = colors.popupList_Text
            if it.disabled
            {
                colorText = colors.disabled
            }

            // Separator
            if it.isSeparator
            {
                labelPos.height = .list.separatorHeight
                painter.drawLine(labelPos.x + metrics.popupList_SeparatorPadding, labelPos.vertCenter(), labelPos.right() - metrics.popupList_SeparatorPadding, labelPos.vertCenter(), colors.popupList_Separator)
                y += .list.separatorHeight
                continue
            }

            // Back selection
            var colorSel:   Color
            var colorCheck = colors.popupList_CheckMark
            let isHot      = .hotIdx == idx
            var paintFlags: PaintItemFlags = .None
            if it.disabled
            {
                paintFlags.add(.Disabled)
            }

            if idx == .list.selectedIndex
            {
                paintFlags.add(.Checked)
            }

            if isHot
            {
                colorSel   = colors.popupList_HotBk
                colorText  = colors.popupList_HotText
                colorCheck = colors.popupList_HotCheckMark
                paintFlags.add(.Hot)
            }

            theme.drawSubRect(painter, labelPos, ref rects.selectionBox_Bk, colorSel)
            labelPos.moveLeft(metrics.popupList_Padding)

            // The mark leads the row, the way a menu marks a checked entry: it is found before
            // the content it qualifies rather than after crossing the whole row, and one rule
            // then covers every list the application opens.
            //
            // Its lane is kept on every row of a list that has a selection, so all of them start
            // at the same place — reserved on the marked row alone, that row was the one whose
            // wording ran out of room. And the lane is its own, in front of the icon rather than
            // over it: an icon here names the entry, where a menu's only decorates its command.
            let fntHeight = .font().regular!.height
            if .list.selectedIndex < .list.items.count
            {
                if idx == .list.selectedIndex
                {
                    var checkPos = labelPos
                    checkPos.y      = checkPos.vertCenter() - fntHeight * 0.5
                    checkPos.width  = fntHeight
                    checkPos.height = fntHeight
                    theme.drawSubRect(painter, checkPos, ref rects.btnCheck_CheckedMark, colorCheck)
                }

                labelPos.moveLeft(fntHeight + metrics.popupList_IconTextMargin)
            }

            // Icon, plainly centered, because the entry beside it is centered on its capitals: a
            // drop-down shows the very entries the field above it shows, so the two have to place
            // them by the same rule or the list steps away from the field as it opens.
            if it.contentPainter
            {
                it.contentPainter(it, evt.paintContext, labelPos, paintFlags)
            }
            else
            {
                if it.icon.isValid()
                {
                    var icon = it.icon
                    if .list.iconSize != 0
                    {
                        icon.sizeX, icon.sizeY = .list.iconSize
                    }

                    icon.paint(painter, labelPos.x, labelPos.vertCenter() - icon.sizeY * 0.5, colorText)
                }

                if .list.maxIconSize
                {
                    labelPos.moveLeft(.list.maxIconSize + metrics.popupList_IconTextMargin)
                }

                // Text
                theme.setTextColors(ref format, colorText)
                format.horzAlignment = .Left
                format.vertAlignment = .OpticalCenter
                format.flags         = .Clip
                format.font          = .font()
                painter.drawRichString(labelPos, ref it.name, format)
            }

            y += .list.itemHeight
        }
    }
}

private impl PopupListView
{
    // Close the popup, optionally committing the highlighted item.
    mtd close(idx: u32)
    {
        if .closing
        {
            return
        }

        .closing = true

        if .app().mouseCaptureWnd == cast(*Wnd, me)
        {
            .releaseMouse()
        }

        let list = .list
        if list.sigClosed
        {
            list.sigClosed(list, idx)
        }
        else
        {
            list.destroy()
        }
    }

    mtd revealItem(index: u32)
    {
        if index >= .list.items.count
        {
            return
        }

        let scroll     = .list.scrollWnd
        let viewHeight = scroll.paddedClientRect().height
        if viewHeight <= 0
        {
            return
        }

        var top = 0_f32
        for i in 0 until index
        {
            top += .list.items[i]!.isSeparator ? .list.separatorHeight : .list.itemHeight
        }

        let position = scroll.scrollPosition()
        let bottom   = top + .list.itemHeight
        if top < position.y
        {
            scroll.setScrollPos(position.x, top)
        }
        else if bottom > position.y + viewHeight
        {
            scroll.setScrollPos(position.x, bottom - viewHeight)
        }
    }

    mtd highlight(index: u32)
    {
        .hotIdx = index
        .revealItem(index)
        .invalidate()
    }

    // Move the highlight by 'dir' (+1/-1), skipping separators and clamping. Starts
    // from the current selection when nothing is highlighted yet.
    mtd moveHot(dir: s32)
    {
        if .list.items.isEmpty()
        {
            return
        }

        var idx: s64
        if .hotIdx >= .list.items.count
        {
            if .list.selectedIndex < .list.items.count
            {
                idx = cast(s64, .list.selectedIndex)
            }
            else
            {
                idx = dir > 0 ? -1 : cast(s64, .list.items.count)
            }
        }
        else
        {
            idx = cast(s64, .hotIdx)
        }

        for
        {
            idx += dir
            if idx < 0 or idx >= cast(s64, .list.items.count)
            {
                return
            }

            let item = unwrap .list.items[cast(u64, idx)]
            if not item.isSeparator and not item.disabled
            {
                break
            }
        }

        .highlight(cast(u32, idx))
    }

    mtd moveHotEdge(forward: bool)
    {
        if forward
        {
            for vIt, idx in .list.items
            {
                let item = unwrap vIt
                if not item.isSeparator and not item.disabled
                {
                    .highlight(cast(u32, idx))
                    return
                }
            }
        }
        else
        {
            for var i = cast(s64, .list.items.count) - 1; i >= 0; i -= 1
            {
                if not .list.items[cast(u64, i)]!.isSeparator and not .list.items[cast(u64, i)]!.disabled
                {
                    .highlight(cast(u32, i))
                    return
                }
            }
        }
    }
}

impl PopupListCtrl
{
    // Creates a hidden popup list owned by the top view of `owner`.
    func create(owner: *Wnd)->*PopupListCtrl
        where ends any Wnd.children
    {
        with let popup = Wnd.create!{PopupListCtrl}(owner.topView(), owner.position, owner.id)
        {
            .setFrameFlags(.SmallShadow)
            .setFrameForm(.Square)

            // The scrolling child grows into the trailing padding without moving its text.
            let gutter = .themeMetrics().scrollBar_HitSize + .themeMetrics().scrollBar_EdgeInset
            .setPadding(gutter, .themeMetrics().frameWnd_SquarePadding, gutter, .themeMetrics().frameWnd_SquarePadding)
            .scrollWnd = .createView!{ScrollWnd}()
            .scrollWnd.dockStyle = .Center
            let popupView = .scrollWnd.createView!{PopupListView}()
            popupView.list = popup
        }

        return popup
    }

    // Returns the view that paints the entries and tracks the highlight.
    private mtd listView()->*PopupListView => assume cast (*PopupListView, .scrollWnd.view)

    // Moves the highlighted item by a signed distance, skipping separators.
    mtd moveHighlight(direction: s32)->void => .listView().moveHot(direction)

    // Highlights the first selectable item.
    mtd highlightFirst()->void => .listView().moveHotEdge(forward: true)

    // Highlights the last selectable item.
    mtd highlightLast()->void => .listView().moveHotEdge(forward: false)

    // Closes the popup and reports cancellation.
    mtd cancel()->void => .listView().close(Swag.U32.Max)

    // Closes the popup and commits the highlighted item, if any.
    mtd commitHighlighted()
    {
        let view = .listView()
        view.close(view.hotIdx)
    }

    // Returns the width needed to show the widest worded entry, including its lanes and frame.
    //
    // Entries with their own painter are not measured; their painter receives the list's width.
    mtd contentWidth()->f32
    {
        let metrics = .themeMetrics()
        let font    = .scrollWnd.view.font()
        var text    = 0_f32
        for item in .items
        {
            let it = unwrap item
            if it.isSeparator or it.contentPainter
            {
                continue
            }

            text = Math.max(text, Painter.measureString(it.name.text, unwrap font.regular).width)
        }

        if text == 0
        {
            return 0
        }

        var lanes = 2 * metrics.popupList_Padding
        if .selectedIndex < .items.count
        {
            lanes += font.regular!.height + metrics.popupList_IconTextMargin
        }

        if .maxIconSize
        {
            lanes += .maxIconSize + metrics.popupList_IconTextMargin
        }

        return Math.ceil(text + lanes + .padding.x + .padding.z + metrics.scrollBar_Size)
    }

    // Shows the popup with its top-left corner at the surface position (`x`, `y`).
    //
    // The popup is as wide as `width`, [[Gui.PopupListCtrl.minimumWidth]] and its widest entry
    // ([[Gui.PopupListCtrl.contentWidth]]) ask, as tall as its entries up to
    // [[Gui.PopupListCtrl.maximumHeight]], and moved to fit inside its parent.
    mtd show(x, y: f32, width: f32 = 10)
    {
        var contentHeight: f32
        for item in .items
        {
            contentHeight += item!.isSeparator ? .separatorHeight : .itemHeight
        }

        .scrollWnd.setScrollSize(0, contentHeight)

        // Highlight the current selection as the keyboard starting point. A list whose entries
        // are painted samples says which one is current with its check mark instead: filling that
        // row as well turns the sample into a bar of accent, which is the one thing a sample of a
        // stroke must not become. The keyboard still starts from the selection, which `moveHot`
        // reads on its own while nothing is highlighted.
        .listView().hotIdx = .markSelectionOnly ? Swag.U32.Max : .selectedIndex

        let pt     = .parent!.surfaceToLocal(Math.Point{x, y})
        var pos    = Math.Rectangle{pt.x, pt.y, 0, 0}
        let gutter = .themeMetrics().scrollBar_HitSize + .themeMetrics().scrollBar_EdgeInset
        pos.width  = Math.max(width + gutter, .minimumWidth + gutter, .contentWidth(), 0)
        pos.height = Math.min(.scrollWnd.scrollSize.y, Math.max(.maximumHeight, 0))
        pos.height += .padding.y + .padding.w
        pos.height = Math.ceil(pos.height)
        .setPosition(pos)
        let sdw = .themeMetrics().frameWnd_SmallShadowSize
        .fitPosInParent(sdw.z, sdw.w, .fitHorizontally, .fitVertically)
        .listView().revealItem(.selectedIndex)
        .scrollWnd.view.captureMouse()
    }

    // Appends a selectable item and returns its stable heap object.
    #[Swag.Discardable]
    mtd addItem(name: string, id: maybe WndId = null, icon: Icon = {}, userData0: maybe *void = null, userData1: maybe *void = null)->*PopupListCtrlItem
        where result keeps icon.imageList
        where result keeps .items
        where .items keeps icon.imageList
        where ends .items
    {
        with let item = .items.allocate()
        {
            .name      = name
            .icon      = icon
            .commandId = id orelse ""
            .id        = id ? .commandId.toString() : null
            .userData0 = userData0
            .userData1 = userData1
        }

        if item.icon.isValid()
        {
            let iconWidth = .iconSize != 0 ? .iconSize : item.icon.sizeX
            .maxIconSize = Math.max(.maxIconSize, cast(s32, iconWidth))
        }

        .items.add(item)
        return item
    }

    // Appends a non-selectable separator and returns its stable heap object.
    #[Swag.Discardable]
    mtd addSeparator()->*PopupListCtrlItem
        where ends .items
    {
        let item = .items.allocate()
        item.isSeparator = true
        .items.add(item)
        return item
    }

    // Sets the item highlighted when the popup opens, or clears it with U32.Max.
    mtd setSelectedIndex(index: u32)
    {
        Swag.assert(index == Swag.U32.Max or index < .items.count and not .items[index]!.isSeparator and not .items[index]!.disabled)
        .selectedIndex = index
    }
}
