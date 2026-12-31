#global public

using Core, Pixel

// Selects header background and border presentation.
enum HeaderForm
{
    Transparent     // Draws only the bottom separator.
    Flat            // Draws a square background and border.
    Round           // Draws a rounded background and border.
}

// Describes one column displayed by a header.
struct HeaderItem
{
    public
    {
        name:   RichString          // Displayed column label.
        icon:   Icon                // Optional icon drawn before the label.
        isResizable = true          // Whether the trailing separator can resize the column.
        isClickable = true          // Whether the column can emit click actions.
        reservesIconSpace: bool     // Whether list rows reserve the header icon column.
        horzAlign   = StringHorzAlignment.Left     // Alignment of the title, which follows its column's cells.
        detail: String              // Faint mono line under the title, such as the kind of values the column holds; empty for none.
    }

    width:        f32     // Effective width in logical units.
    minimumWidth: f32     // Inclusive minimum width.
    maximumWidth: f32     // Inclusive maximum width, or zero when unbounded.
    column:       u32     // Stable logical column identifier.
}

// Configures header interaction.
#[Swag.EnumFlags]
enum HeaderFlags
{
    None = 0       // Disables column click actions and separator-based resizing.
    Clickable      // Enables click actions for individually clickable columns.
    Separators     // Draws column separators and lets resizable columns be dragged.
    Movable        // Lets a clickable column be dragged to another place; the owner moves it.
}

// Indicates the direction displayed by a column sort marker.
enum HeaderSortDirection
{
    None           // No sort marker is displayed.
    Ascending      // Displays an ascending sort marker.
    Descending     // Displays a descending sort marker.
}

// Distance a pressed column travels before the gesture moves it instead of clicking it.
private const ColumnDragDistance = 6.0_f32

// Distance from a separator, on either side, at which the pointer takes it.
private const SeparatorGrab = 5.0_f32

// Largest share of the header its frozen columns take, so the others keep room to scroll.
private const FrozenShare = 0.7_f32

// Height of the faint line a column's detail takes under its title.
private const DetailBand = 16.0_f32

// Displays named, optionally sortable and resizable columns.
struct Header
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        form = HeaderForm.Flat                                       // Background and border presentation.
        itemPadding:           f32 = 5                               // Horizontal inset applied to each item label.
        ruleInset:             f32                                   // Inset of the rule under the header from each side, so it spans what the rows under it span.
        sigLayoutChanged:      SigArray!{func||(*Wnd)}               // Emitted after an effective column width changes.
        sigColumnClicked:      SigArray!{func||(*Wnd, u32)}          // Emitted after the user clicks a column.
        sigColumnRightClicked: SigArray!{func||(*Wnd, u32)}          // Emitted after the user right-clicks a column.
        sigColumnMoved:        SigArray!{func||(*Wnd, u32, u32)}     // Emitted after a column is dropped, with its logical identifier and the display index it asks for.

        // The columns the header shows, and which one it sorts on. Add columns through the methods
        // so the layout and the owning list stay in step.

        readonly
        {
            flags         = HeaderFlags.Clickable | .Separators     // Active interaction and separator options.
            items:          ArrayPtr!{HeaderItem}         // Columns in display order.
            sortColumn    = Swag.U32.Max     // Logical column carrying the sort marker.
            sortDirection = HeaderSortDirection.None      // Direction of the sort marker.
            frozenColumns:  u32     // Leading display columns asked to stay in place while the others scroll.
            clickModifiers: Input.KeyModifiers = None     // Modifiers held during the last column click.
        }
    }

    // Hover and drag state of one gesture over the header.
    hotIdx   = Swag.U32.Max     // Column under the mouse.
    hotSeparator:  bool         // Whether the mouse is over a separator.
    moving:        bool         // Whether a separator drag is in progress.
    clicked:       bool         // Whether a click gesture started on a column.
    correctMoving: f32          // Grab offset inside the separator, kept for the drag.
    pressX:        f32          // Local position a column was pressed at.
    dropSlot = Swag.U32.Max     // Gap a dragged column would land in, or none while it is only pressed.
}

impl IWnd for Header
{
    // Reports the room the configured columns occupy, and the height of the bar.
    //
    // The width is what the columns are set to, not what their labels need: a column width
    // is chosen by the owning list or dragged by the reader, and a column deliberately
    // narrower than its label is a state the header supports rather than a misfit. Use
    // [[Gui.Header.setItemWidthLimits]] to keep a label from being squeezed out.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        let metrics = .themeMetrics()
        return Math.Point{.contentWidth() + .padding.z, metrics.header_Height + .detailBand()}
    }

    private mtd paintItem(bc: PaintContext, item: *HeaderItem, idx: u32, x: f32)
    {
        let painter = bc.painter

        let clientRect = .clientRect()
        var labelPos   = clientRect
        labelPos.x     = x
        labelPos.width = item.width

        let theme   = .theme()
        let metrics = .themeMetrics()
        let colors  = .themeColors()

        if .hotIdx == idx and not .hotSeparator
        {
            var labelPosBk = labelPos
            labelPosBk.x     -= (metrics.header_Separator * 0.5)
            labelPosBk.width += metrics.header_Separator
            theme.drawSubRect(painter, labelPosBk, ref theme.rects.selectionBox_Bk, .clicked ? colors.headerItem_ClickedBk : colors.headerItem_HotBk)
        }

        labelPos.moveLeft(.itemPadding)
        if item.horzAlign != .Left
        {
            labelPos.width = Math.max(labelPos.width - .itemPadding, 0)
        }

        var colorText: Color
        switch
        {
        case bc.isDisabled:  colorText = colors.headerItem_DisabledText
        case idx == .hotIdx: colorText = colors.headerItem_HotText
        default: colorText = colors.headerItem_Text
        }

        // Sort mark. It stands right after the words of the title: at the far end of a wide column
        // it read as the mark of the column beside it. A title set to the right gives up the room
        // the mark takes at its end.
        //
        // The marker points the way the column is ordered: up for ascending, down for
        // descending. It named the two the right way round and drew them the wrong way
        // round, so a column sorted A to Z carried the marker of a column sorted Z to A.
        if .sortDirection != .None and .sortColumn == item.column
        {
            let glyph = .sortDirection == .Ascending ? ThemeIcons.ChevronUp : ThemeIcons.ChevronDown
            let icon  = theme.icon(glyph, metrics.chevron_Size)
            let gap   = metrics.btnIcon_SpacingArrowH
            if labelPos.width > icon.sizeX + gap
            {
                var markX: f32
                if item.horzAlign == .Right
                {
                    labelPos.width -= icon.sizeX + gap
                    markX = labelPos.right() + gap
                }
                else
                {
                    var words = Painter.measureString(item.name.text, nnFont(.font().regular)).width
                    if item.icon.isValid()
                    {
                        words += item.icon.sizeX + metrics.iconText_Margin
                    }

                    markX = Math.min(labelPos.x + words + gap, labelPos.right() - icon.sizeX)
                    labelPos.width -= icon.sizeX
                }

                icon.paint(painter, markX, opticalTop(.font(), labelPos.vertCenter(), icon.sizeY), colorText)
            }
        }

        // A detail stands under the title, in faint mono, aligned as the title is.
        let band = .detailBand()
        if band > 0
        {
            labelPos.height -= band
            if not item.detail.isEmpty()
            {
                let mono  = theme.createDefaultFontFs(metrics.defaultFontSize - 3)
                let width = Painter.measureString(item.detail, mono).width
                var left  = labelPos.x
                if item.horzAlign == .Right
                {
                    left = labelPos.right() - width
                }
                else if item.horzAlign == .Center
                {
                    left = labelPos.horzCenter() - width * 0.5
                }

                painter.drawString(Math.round(left), mono.opticalLineTop(labelPos.bottom() + band * 0.5 - 4), item.detail, mono, colors.faintText)
            }
        }

        var format: RichStringFormat
        theme.setTextColors(ref format, colorText)
        format.horzAlignment = item.horzAlign
        format.vertAlignment = band > 0 ? .Bottom : .Center
        format.flags         = .Clip
        format.font          = .font()
        Theme.drawIconText(painter, labelPos, item.icon, ref item.name, format, metrics.iconText_Margin)
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let theme   = .theme()
        let metrics = .themeMetrics()
        let colors  = .themeColors()
        let rects   = .themeRects()

        // Background bar
        var clientRect = .clientRect()
        clientRect.offset(.scrollPos)
        switch .form
        {
        case .Flat:        theme.drawSubRect(painter, clientRect, ref rects.header_FlatBk, colors.header_Bk)
        case .Round:       theme.drawSubRect(painter, clientRect, ref rects.header_RoundBk, colors.header_Bk)
        case .Transparent: break
        }

        // Every header stands on one hairline: its labels are faint, and the rule is what tells
        // them from the first row.
        let lineSize = metrics.separator_HairlineSize
        painter.fillRect(Math.Rectangle{clientRect.x + .ruleInset, clientRect.bottom() - lineSize, Math.max(clientRect.width - 2 * .ruleInset, 0), lineSize}, colors.headerItem_Separator)

        // The painter already translates by the scroll offset. Express the viewport clip in
        // the items' local content coordinates, including inside a presented ancestor.
        clientRect = .paddedClientRect()
        clientRect.offset(.scrollPos)
        painter.pushClippingRect(clientRect)
        defer painter.popClippingRect()

        let frozen = .frozenCount()
        .paintItems(evt.paintContext, clientRect, 0, frozen)
        if frozen
        {
            // The other columns scroll under the edge of the frozen ones.
            let edge = .frozenExtent()
            clientRect.moveLeft(edge - .padding.x)
            painter.fillRect(Math.Rectangle{.scrollPos.x + edge, clientRect.y, metrics.separator_HairlineSize, clientRect.height}, colors.headerItem_Separator)
        }

        painter.pushClippingRect(clientRect)
        .paintItems(evt.paintContext, clientRect, frozen, cast(u32, .items.count))
        painter.popClippingRect()

        if .dropSlot != Swag.U32.Max
        {
            let mark = .scrollPos.x + .slotPosition(.dropSlot)
            painter.fillRect(Math.Rectangle{mark - 1, clientRect.y, 2, clientRect.height}, colors.arc)
        }
    }

    // Paints the columns from display index `first` up to `end`, in content coordinates.
    private mtd paintItems(bc: PaintContext, bounds: Math.Rectangle, first, end: u32)
    {
        let metrics = .themeMetrics()
        for idx in first until end
        {
            let item = .itemAt(idx)
            var x    = .scrollPos.x + .itemViewPositionForColumn(item.column)
            .paintItem(bc, item, idx, x)
            x += item.width

            // The rules between heads are a resize affordance, not a frame: they show while the
            // pointer is over the header, the way the work shows nothing it does not need.
            // A column that cannot be resized has none.
            if .flags.has(.Separators) and
               item.isResizable and
               (.hotIdx != Swag.U32.Max or .hotSeparator or .moving)
            {
                x += metrics.header_Separator * 0.5
                bc.painter.drawLine(x, bounds.y, x, bounds.bottom(), .themeColors().headerItem_Separator, metrics.separator_HairlineSize)
            }
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.button == .Right and not .sigColumnRightClicked.isEmpty()
        {
            let hit = .hitTest(evt.surfacePos).idx
            evt.accepted = hit != Swag.U32.Max
            if evt.accepted and evt.kind == .Released and not .moving and not .clicked
            {
                .sigColumnRightClicked.call(me, .items[hit]!.column)
            }

            return
        }

        if evt.kind == .Released and evt.button == .Left and (.moving or .clicked)
        {
            // The gesture is over before its owner answers: it can replace the columns.
            let source  = .hotIdx
            let clicked = .clicked and source < .items.count
            let slot    = .dropSlot
            .moving, .clicked = false
            .dropSlot         = Swag.U32.Max
            .releaseMouse()
            .invalidate()

            if clicked and slot != Swag.U32.Max
            {
                let place = slot > source ? slot - 1 : slot
                if place != source
                {
                    .sigColumnMoved.call(me, .items[source]!.column, place)
                }
            }
            else if clicked and not .sigColumnClicked.isEmpty()
            {
                let {idx: hit, sep: _} = .hitTest(evt.surfacePos)
                if hit == source
                {
                    .clickModifiers = evt.modifiers
                    .sigColumnClicked.call(me, .items[hit]!.column)
                }
            }
        }

        if not .moving and not .clicked
        {
            let {idx: hitr, sep} = .hitTest(evt.surfacePos)
            var hit = hitr

            // Hot, if not a separator, is disabled if item is not clickable
            if hit != Swag.U32.Max
            {
                if not .flags.has(.Clickable) and not sep
                {
                    hit = Swag.U32.Max
                }
                else if not .items[hit]!.isClickable
                {
                    hit = Swag.U32.Max
                }
            }

            if hit != .hotIdx
            {
                .hotIdx = hit
                .invalidate()
            }

            if .hotSeparator != sep
            {
                .hotSeparator = sep
                .invalidate()
            }

            if .hotSeparator
            {
                .cursor = Cursor.from(CursorShape.ResizeHorizontal)
            }
            else
            {
                .cursor.clear()
            }
        }

        if .hotIdx == Swag.U32.Max
        {
            evt.accepted = false
            return
        }

        switch evt.kind
        {
        case .Move:
            if .moving
            {
                var move = .surfaceToLocal(evt.surfacePos).x - .itemViewPositionForColumn(.items[.hotIdx]!.column)
                move -= .correctMoving
                .setItemWidth(.hotIdx, move)
            }
            else if .clicked and .flags.has(.Movable)
            {
                let x = .surfaceToLocal(evt.surfacePos).x
                if .dropSlot != Swag.U32.Max or Math.abs(x - .pressX) >= ColumnDragDistance
                {
                    .dropSlot = .slotAt(x)
                    .invalidate()
                }
            }

        case .Leave:
            if .hotIdx != Swag.U32.Max
            {
                .hotIdx = Swag.U32.Max
                .invalidate()
            }

        case .Pressed:
            if evt.button == .Left and .hotIdx != Swag.U32.Max
            {
                if .hotSeparator
                {
                    .moving        = true
                    .correctMoving = .surfaceToLocal(evt.surfacePos).x - .itemViewPositionForColumn(.items[.hotIdx]!.column)
                    .correctMoving -= .itemWidthAt(.hotIdx)
                    .captureMouse()
                }
                else if .items[.hotIdx]!.isClickable
                {
                    .clicked = true
                    .pressX  = .surfaceToLocal(evt.surfacePos).x
                    .captureMouse()
                    .invalidate()
                }
            }

        default:
            break
        }
    }
}

private impl Header
{
    mtd hitTest(surfacePos: Math.Point)->struct { idx: u32, sep: bool }
    {
        let metrics = .themeMetrics()
        let pos     = .surfaceToLocal(surfacePos)
        let frozen  = .frozenCount()
        let edge    = .frozenExtent()
        // A separator is taken from either side, before the columns it lies between.
        if .flags.has(.Separators)
        {
            for itemIt, idx in .items where idx < frozen or not frozen or pos.x >= edge
            {
                let item = unwrap itemIt
                let rule = .itemViewPositionForColumn(item.column) + item.width + metrics.header_Separator * 0.5
                if item.isResizable and Math.abs(pos.x - rule) <= SeparatorGrab
                {
                    return {idx: cast(u32, idx), sep: true}
                }
            }
        }

        for itemIt, idx in .items where idx < frozen or not frozen or pos.x >= edge
        {
            let item = unwrap itemIt
            let x    = .itemViewPositionForColumn(item.column)
            if pos.x >= x and pos.x < x + item.width
            {
                return {idx: cast(u32, idx), sep: false}
            }
        }

        return {idx: Swag.U32.Max, sep: false}
    }

    // Returns the gap between columns nearest to the local position `x`.
    mtd slotAt(x: f32)->u32
    {
        let frozen = .frozenCount()
        let first  = frozen and x >= .frozenExtent() ? frozen : 0_u32
        for idx in first until cast(u32, .items.count)
        {
            let item = .itemAt(idx)
            if x < .itemViewPositionForColumn(item.column) + item.width * 0.5
            {
                return idx
            }
        }

        return cast(u32, .items.count)
    }

    // Returns the local position of the gap before display index `slot`.
    mtd slotPosition(slot: u32)->f32
    {
        if slot < .items.count
        {
            return .itemViewPositionForColumn(.items[slot]!.column)
        }

        let last = unwrap .items.back()
        return .itemViewPositionForColumn(last.column) + last.width
    }

    // Returns how many of the frozen columns fit in their share of the header.
    mtd frozenCount()->u32
    {
        if not .frozenColumns
        {
            return 0
        }

        let room  = .clientRect().width * FrozenShare
        var count = 0_u32
        var width = .padding.x
        for item in .items where item
        {
            width += item.width + .themeMetrics().header_Separator
            if count == .frozenColumns or width > room
            {
                break
            }

            count += 1
        }

        return count
    }
}

impl Header
{
    // Reports whether the reader is dragging a separator. An owner leaves the columns alone until
    // then: replacing them would end the drag.
    mtd const isResizing()->bool => .moving

    // Returns the height reserved under titles when any column has a detail, or zero otherwise.
    mtd const detailBand()->f32
    {
        for item in .items where item and not item.detail.isEmpty()
        {
            return DetailBand
        }

        return 0
    }

    // Gives the header the height of its titles, and of their details when a column has one.
    mtd fitHeight()
    {
        let height = .themeMetrics().header_Height + .detailBand()
        if .position.height == height
        {
            return
        }

        .position.height = height
        .parent?.applyLayout()
    }

    // Shows `direction` on the existing logical column `column`.
    //
    // The column is zero-based and `direction` must be `Ascending` or `Descending`. Panics when
    // the column does not exist or the direction is `None`; use [[Gui.Header.clearSortIndicator]]
    // to remove the current marker.
    mtd setSortIndicator(column: u32, direction: HeaderSortDirection)
    {
        Swag.assert(column < .items.count)
        Swag.assert(direction != .None)
        .sortColumn    = column
        .sortDirection = direction
        .invalidate()
    }

    // Removes the current sort marker.
    mtd clearSortIndicator()
    {
        if .sortDirection == .None
        {
            return
        }

        .sortColumn    = Swag.U32.Max
        .sortDirection = .None
        .invalidate()
    }

    // Creates an empty header using the current theme height by default.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*Header
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)

        let metrics = parent.themeMetrics()
        var pos     = position
        if pos.height == 0
        {
            pos.height = metrics.header_Height
        }

        let result = Wnd.create!{Header}(parent, null, pos, id)
        result.padding = metrics.header_Padding
        return result
    }

    // Appends a column whose logical identifier is its creation index, and returns it.
    //
    // A negative `width` is clamped to zero.
    #[Swag.Discardable]
    mtd addColumn(name: string, width = 100_f32, icon: Icon = {}, align = StringHorzAlignment.Left)->*HeaderItem
        where result keeps .items
        where result keeps icon
        where .items keeps icon.imageList
        where ends .items
    {
        let item = .items.allocate()
        item.name      = name
        item.icon      = icon
        item.horzAlign = align
        item.width     = Math.max(width, 0)
        item.column    = cast(u32, .items.count)
        .items.add(item)
        .invalidate()
        .invalidateLayout()
        return item
    }

    // Removes every column, the sort marker and the hover state, so the header can be filled again
    // with another set of columns.
    //
    // Logical column identifiers restart at zero with the next [[Gui.Header.addColumn]].
    mtd clearColumns()
        where ends .items
        where drops HeaderItem
    {
        if .moving or .clicked
        {
            .moving = false
            .releaseMouse()
        }

        .items.clear()
        .hotIdx        = Swag.U32.Max
        .hotSeparator  = false
        .clicked       = false
        .dropSlot      = Swag.U32.Max
        .sortColumn    = Swag.U32.Max
        .sortDirection = .None
        .sigLayoutChanged.call(me)
        .invalidate()
        .invalidateLayout()
    }

    // Returns the column at one display-order index.
    mtd const itemAt(index: u32)->*HeaderItem
    {
        Swag.assert(index < .items.count)
        return unwrap .items[index]
    }

    // Returns the item for one logical column identifier.
    mtd const itemForColumn(column: u32)->*HeaderItem
    {
        Swag.assert(column < .items.count)

        for item in .items
        {
            if item!.column == column
            {
                return item
            }
        }

        unreachable
    }

    // Returns the effective width at one display-order index.
    mtd const itemWidthAt(index: u32)->f32
    {
        Swag.assert(index < .items.count)
        return .itemWidthForColumn(.items[index]!.column)
    }

    // Returns the effective width for one logical column identifier.
    mtd const itemWidthForColumn(column: u32)->f32
    {
        Swag.assert(column < .items.count)

        for itemIt in .items
        {
            let item = unwrap itemIt
            if item.column == column
            {
                return item.width
            }
        }

        return 0
    }

    // Returns the leading position at one display-order index.
    mtd itemPositionAt(index: u32)->f32
    {
        Swag.assert(index < cast(u32, .items.count))
        return .itemPositionForColumn(.items[index]!.column)
    }

    // Returns the leading position for one logical column identifier.
    mtd itemPositionForColumn(column: u32)->f32
    {
        Swag.assert(column < .items.count)

        var x = .padding.x
        let m = .themeMetrics().header_Separator
        for itemIt in .items
        {
            let item = unwrap itemIt
            if item.column == column
            {
                return x
            }

            x += item.width + m
        }

        return 0
    }

    // Keeps the first `count` display columns in place while the others scroll under their edge.
    //
    // Only the leading columns that fit in most of the header stay in place, so a narrow header
    // always leaves room to scroll. Zero lets every column scroll.
    mtd setFrozenColumns(count: u32)
    {
        if .frozenColumns == count
        {
            return
        }

        .frozenColumns = count
        .sigLayoutChanged.call(me)
        .invalidate()
    }

    // Returns the width the columns held in place cover, or zero when every column scrolls.
    mtd frozenExtent()->f32
    {
        let count = .frozenCount()
        return count ? .itemPositionAt(count - 1) + .itemWidthAt(count - 1) + .themeMetrics().header_Separator : 0
    }

    // Returns whether a logical column is held in place while the others scroll.
    mtd isColumnFrozen(column: u32)->bool
    {
        for idx in .frozenCount() where .items[idx]!.column == column
        {
            return true
        }

        return false
    }

    // Returns the logical column under a surface position, or `Swag.U32.Max` when none is.
    //
    // Only the horizontal position counts, so a list finds the column of one of its cells here.
    mtd columnAt(surfacePos: Math.Point)->u32
    {
        // The grab of a separator reaches into both its neighbors, and a cell is still in one of them.
        let pos    = .surfaceToLocal(surfacePos)
        let frozen = .frozenCount()
        let edge   = .frozenExtent()
        for itemIt, idx in .items where idx < frozen or not frozen or pos.x >= edge
        {
            let item = unwrap itemIt
            let x    = .itemViewPositionForColumn(item.column)
            if pos.x >= x and pos.x < x + item.width
            {
                return item.column
            }
        }

        return Swag.U32.Max
    }

    // Returns where a logical column stands in the header, once the scroll has moved it.
    mtd itemViewPositionForColumn(column: u32)->f32
    {
        let position = .itemPositionForColumn(column)
        return .isColumnFrozen(column) ? position : position - .scrollPos.x
    }

    // Returns the complete width occupied by columns, separators, and leading padding.
    mtd contentWidth()->f32
    {
        if .items.isEmpty()
        {
            return .padding.x
        }

        var w = .itemPositionAt(cast(u32, .items.count) - 1)
        w += .items.back()!.width
        w += .themeMetrics().header_Separator
        return w
    }

    // Sets an item width by display-order index and applies its configured limits.
    mtd setItemWidth(index: u32, width: f32)
    {
        Swag.assert(index < .items.count)
        .setItemWidthForColumn(.items[index]!.column, width)
    }

    // Sets an item width by logical column identifier and applies its configured limits.
    mtd setItemWidthForColumn(column: u32, width: f32)
    {
        Swag.assert(column < .items.count)

        let item = .itemForColumn(column)
        var move = Math.max(width, item.minimumWidth)
        if item.maximumWidth > 0
        {
            move = Math.min(move, item.maximumWidth)
        }

        if item.width == move
        {
            return
        }

        item.width = move
        .sigLayoutChanged.call(me)
        .invalidate()
        .invalidateLayout()
    }

    // Configures inclusive width limits by display-order index and clamps the current width.
    //
    // A maximum of zero leaves the column unbounded.
    mtd setItemWidthLimits(index: u32, minimum: f32 = 0, maximum: f32 = 0)
    {
        Swag.assert(index < .items.count)
        Swag.assert(minimum >= 0)
        Swag.assert(maximum == 0 or maximum >= minimum)
        let item = unwrap .items[index]
        item.minimumWidth = minimum
        item.maximumWidth = maximum
        .setItemWidth(index, item.width)
    }

    // Adds and removes interaction or separator options and clears transient state they disable.
    mtd updateFlags(add: HeaderFlags = .None, remove = HeaderFlags.None)
    {
        .flags.add(add)
        .flags.remove(remove)
        if not .flags.has(.Separators)
        {
            if .moving
            {
                .moving = false
                .releaseMouse()
            }

            .hotSeparator = false
            .cursor.clear()
        }

        if not .flags.has(.Clickable) and not .hotSeparator
        {
            .hotIdx = Swag.U32.Max
        }

        .invalidate()
    }
}
