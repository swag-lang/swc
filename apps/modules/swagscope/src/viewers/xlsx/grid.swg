#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const HeaderWidth = 64.0_f32     // The row header width at 100 percent; `headerWidth` scales it with the sheet.
const HeaderHeight        = 28.0_f32     // The column header height at 100 percent.
private const ScrollSpan  = 4_194_304.0_f32

// Rows whose wrapped text is laid out while the sheet opens. The heights of the following ones are
// estimates until they reach the screen, so a long sheet of wrapped text never holds the window.
private const OpeningWrappedRows = 256_u64

// Paints only the visible portion of an authored worksheet, independently of its row address span.
// The origin of one scrolled axis pair, kept while a pane borrows the grid's origin.
struct PaneOrigin
{
    x: f32
    y: f64
}

// What the pointer is over in the pane that holds it.
struct PointerAreas
{
    validation: bool
    filter:     bool
    note:       bool
    shape:      u64 = Swag.U64.Max
}

struct Grid
{
    using wnd: Wnd

    late scroll:          *ScrollWnd
    late styles:          *CellStyles
    late formats:         *const CellFormats
    sheet:                maybe *Sheet
    zoom:                 f32                     = 1     // View scale: widths, heights and fonts are multiplied by it.
    rowOffsets:           Array!{f64}
    estimatedRows:        Array!{bool}     // The entries of `sheet.rows` whose height is still an estimate.
    columnOffsets:        Array!{f32}
    originY:              f64
    originX:              f32
    leftOriginX:          f32     // Origin of the panes left of a free split bar; `originX` serves the right panes.
    topOriginY:           f64     // Origin of the panes above a free split bar; `originY` serves the bottom panes.
    activeRight:          bool                    = true
    activeBottom:         bool                    = true
    cursorShown:          bool                    = true     // False while a pane that does not hold the cursor paints.
    thumbnail:            bool
    selected:             Address
    selectionAnchor:      Address
    selection:            MergedCells
    selecting:            bool
    hasSelection:         bool
    showHidden:           bool
    keepSelectionVisible: bool
    syncing:              bool
    hovering:             bool
    filterHot:            bool
    validationHot:        bool
    validationPressed:    bool
    pressedShapeLink:     u64                     = Swag.U64.Max
    pressedCellLink:      Address                 = UnsetWorksheetAddress
    pressedNote:          Address                 = UnsetWorksheetAddress
    validationSheets:     [..] const Sheet        = []
    validationPopup:      maybe *PopupListCtrl
    hovered:              Address     // Cell under the pointer while `hovering`, which the tooltip shows.
    scratch:              RichString
    richText:             [..] const CellRichText = []
    pictures:             WorksheetPictureLayer
    sigSelected:          SigArray!{func||(*Wnd)}
    sigDocumentLink:      SigArray!{func||(*Wnd, string, bool)}
    sigFilterChanged:     SigArray!{func||(*Wnd)}
}

impl Grid
{
    func create(parent: *Wnd, sheet: *Sheet, styles: *CellStyles, formats: *const CellFormats, showHidden: bool, thumbnail = false)->*Grid
        where result from nothing
        where ends parent.children
    {
        let scroll = Wnd.create!{ScrollWnd}(parent, "", {})
        scroll.dockStyle = .Center
        if thumbnail
        {
            scroll.updateFlags(.HideBars)
        }

        with let result = scroll.createView!{Grid}()
        {
            .scroll          = scroll
            .sheet           = sheet
            .zoom            = sheet.chartSheet ? 1 : cast(f32, sheet.zoom) / 100
            .styles          = styles
            .formats         = formats
            .showHidden      = showHidden
            .thumbnail       = thumbnail
            .focusPolicy     = .Tab
            .wndFlags        |= .NoScroll | .NoFocusRing | .ClipChildren
            .backgroundStyle = .View
        }

        scroll.sigScrollPositionChanged += func|grid = result|(_, _, position) { grid.adoptScroll(position) }
        result.buildGeometry()
        return result
    }

    mtd buildGeometry()
    {
        let sheet = .sheet
        if not sheet
        {
            return
        }

        .columnOffsets.clear()
        .columnOffsets.add(0)
        for column in sheet.columns
        {
            .columnOffsets.add(.columnOffsets.back() + ((.showHidden or not column.hidden) ? (.showHidden and column.width == 0 ? 64 : column.width) * .zoom : 0))
        }

        .estimatedRows.clear()
        var fits: Array!{f32}
        var wrappedRows = 0_u64
        for _ in sheet.rowFits.count
        {
            fits.add(-1)
        }

        .rowOffsets.resize(cast(u64, sheet.rowCount) + 1)
        .rowOffsets[0] = 0
        var actualRow = 0_u64
        for index in 0 until sheet.rowCount
        {
            var height = sheet.defaultRowHeight * .zoom
            var hidden = false
            var row: maybe *const Row
            if actualRow < sheet.rows.count and sheet.rows[actualRow].index == index
            {
                row       = ref sheet.rows[actualRow]
                height    = row.height * .zoom
                hidden    = row.hidden
                actualRow += 1
            }

            if row and row.autoHeight and not hidden
            {
                let shared = row.fit < fits.count
                if shared and fits[row.fit] < 0
                {
                    fits[row.fit] = .fitRowHeight(row, wrapping: false)
                }

                if shared and not row.wrappedLines
                {
                    height = Math.max(height, fits[row.fit])
                }
                else if shared and wrappedRows >= OpeningWrappedRows
                {
                    height = Math.max(height, fits[row.fit] * cast(f32, row.wrappedLines))
                    .estimatedRows.resize(sheet.rows.count)
                    .estimatedRows[actualRow - 1] = true
                }
                else
                {
                    height      = Math.max(height, .fitRowHeight(row))
                    wrappedRows += 1
                }
            }

            if .showHidden and height == 0
            {
                height = Math.max(sheet.defaultRowHeight, 20) * .zoom
            }

            let visible = (.showHidden or not hidden) and sheet.acceptsFilteredRow(index, row)
            .rowOffsets[index + 1] = .rowOffsets[index] + (visible ? cast(f64, height) : 0)
        }

        .pictures.measure(me)
        .originY = .frozenOffset()
        .originX = .frozenWidth()
        if sheet.freeSplit.x > 0 or sheet.freeSplit.y > 0
        {
            let split = ref sheet.freeSplit
            if split.leftColumn < .columnOffsets.count and split.topRow < .rowOffsets.count
            {
                .leftOriginX  = .columnOffsets[split.leftColumn]
                .topOriginY   = .rowOffsets[split.topRow]
                .activeRight  = split.activeRight
                .activeBottom = split.activeBottom
            }
        }

        .selectAddress({}, reveal: false)
        .syncScroll()
    }

    // Lays out the rows on screen whose height is an estimate, keeping the top row in place.
    mtd refineVisibleRows()
    {
        let sheet = .sheet
        if not sheet or .estimatedRows.isEmpty() or .rowOffsets.count < 2
        {
            return
        }

        let top    = .rowAt(.originY)
        let inside = .originY - .rowOffsets[top]
        let atEnd  = .originY > .frozenOffset() and .originY >= .maxOrigin() - 0.5
        let bottom = .originY + .bodyHeight()

        // Offsets below the last laid out row move once, by the sum of the corrections.
        // At the end of the sheet, the rows above the estimated top row can come into view.
        var position = sheet.findRow(atEnd ? top - Math.min(top, 64_u32) : top)
        var changed  = false
        var shift    = 0.0_f64
        var shifted  = position < sheet.rows.count ? cast(u64, sheet.rows[position].index) + 1 : .rowOffsets.count
        while position < sheet.rows.count and (atEnd or .rowOffsets[sheet.rows[position].index] + shift < bottom)
        {
            let row = ref sheet.rows[position]
            let old = .rowOffsets[row.index + 1] - .rowOffsets[row.index]
            while shifted <= row.index
            {
                .rowOffsets[shifted] += shift
                shifted += 1
            }

            if .estimatedRows[position]
            {
                .estimatedRows[position] = false
                if old > 0
                {
                    let height = cast(f64, Math.max(row.height * .zoom, .fitRowHeight(row)))
                    changed = true
                    shift   += height - old
                }
            }

            position += 1
        }

        if not changed
        {
            return
        }

        for index in shifted until .rowOffsets.count
        {
            .rowOffsets[index] += shift
        }

        .pictures.measure(me)
        .originY = atEnd ? .maxOrigin() : .rowOffsets[top] + inside
    }

    // Excel and Calc size a row without a stored height to its tallest wrapped or enlarged text,
    // one line being the font's height plus two pixels of padding. Without `wrapping`, every text
    // takes one line.
    mtd fitRowHeight(row: *const Row, wrapping = true)->f32
    {
        let sheet = unwrap .sheet
        var fit   = 0.0_f32
        for cell in row.cells where not cell.covered and cell.text.count
        {
            let address = Address{row.index, cell.column}
            let look    = sheet.namedLook(address, cell.style, .styles)
            if cell.column >= sheet.columns.count or look.alignment.rotation
            {
                continue
            }

            var width = sheet.columns[cell.column].width * .zoom
            if cell.merge != Swag.U32.Max
            {
                let range = sheet.merges[cell.merge]
                if range.last.row != range.first.row
                {
                    continue
                }

                width = 0
                for column in range.first.column until range.last.column + 1 where column < sheet.columns.count
                {
                    width += sheet.columns[column].width * .zoom
                }
            }

            let font       = createCellFont(look.font, .theme(), .zoom)
            let lineHeight = Math.round(cast(f32, font.height)) + 2 * .zoom
            var lines      = 1.0_f32
            if wrapping and look.alignment.wrap
            {
                let richIndex = sheet.richCellIndex(address)
                let rich      = richIndex < .richText.count ? ref .richText[richIndex] : null
                .setCellText(cell.text, rich, ref look.font)
                var format: RichStringFormat
                format.font.regular = font
                format.flags        = .WordWrap
                .scratch.compute()
                Painter.computeLayout({0, 0, Math.max(width - (6 + cast(f32, look.alignment.indent) * 6) * .zoom, 1), 100000}, ref .scratch, format, .deviceScale())
                lines = Math.max(Math.round(.scratch.boundRect.height / cast(f32, font.height)), 1)
            }

            fit = Math.max(fit, Math.round(lines * lineHeight))
        }

        return fit
    }

    // Rescales the sheet to `percent`, keeping the selection and the cell at the origin of the view.
    mtd setZoom(percent: u32)
    {
        let sheet = .sheet
        if not sheet or sheet.chartSheet
        {
            return
        }

        let bounded = Math.clamp(percent, MinSheetZoom, MaxSheetZoom)
        if bounded == sheet.zoom
        {
            return
        }

        let ratio       = cast(f32, bounded) / cast(f32, sheet.zoom)
        let selected    = .selected
        let anchor      = .selectionAnchor
        let range       = .selection
        let hadSelected = .hasSelection
        let originX     = .originX * ratio
        let originY     = .originY * cast(f64, ratio)
        let leftOriginX = .leftOriginX * ratio
        let topOriginY  = .topOriginY * cast(f64, ratio)
        sheet.zoom = bounded
        .zoom      = cast(f32, bounded) / 100
        .buildGeometry()
        .selected        = selected
        .selectionAnchor = anchor
        .selection       = range
        .hasSelection    = hadSelected
        .originX         = originX
        .originY         = originY
        .leftOriginX     = leftOriginX
        .topOriginY      = topOriginY
        .syncScroll()
        .invalidate()
    }

    mtd totalHeight()->f64        => .rowOffsets.isEmpty() ? 0 : Math.max(.rowOffsets.back(), cast(f64, .pictures.extent.y))
    mtd totalWidth()->f32         => .columnOffsets.isEmpty() ? 0 : Math.max(.columnOffsets.back(), .pictures.extent.x)
    mtd const hasHeaders()->bool  => not .thumbnail and (not .sheet or not .sheet.chartSheet)
    mtd const headerWidth()->f32  => .hasHeaders() ? HeaderWidth * .zoom : 0
    mtd const headerHeight()->f32 => .hasHeaders() ? HeaderHeight * .zoom : 0
    mtd bodyHeight()->f64         => Math.max(cast(f64, .clientRect().height - .headerHeight() - .splitY()) - .frozenOffset(), 0)
    mtd maxOrigin()->f64          => Math.max(.totalHeight() - .bodyHeight(), .frozenOffset())

    // A free split puts a bar at a fixed distance from the data area on each split axis; each
    // side of a bar scrolls on its own origin, and the bottom-right pane owns `originX` and `originY`.
    mtd hasFreeSplit()->bool
    {
        if .thumbnail or not .sheet or .sheet.chartSheet
        {
            return false
        }

        return .sheet.freeSplit.x > 0 or .sheet.freeSplit.y > 0
    }

    mtd splitX()->f32 => .hasFreeSplit() ? .sheet!.freeSplit.x : 0
    mtd splitY()->f32 => .hasFreeSplit() ? .sheet!.freeSplit.y : 0

    // The width of the data area of a pane, which a pane before a bar shares with the bar's distance.
    mtd paneWidth(right: bool)->f32
    {
        let split = .splitX()
        let total = Math.max(.clientRect().width - .headerWidth(), 0)
        return split > 0 ? (right ? Math.max(total - split, 0) : Math.min(split, total)) : total
    }

    mtd paneHeight(bottom: bool)->f64
    {
        let split = cast(f64, .splitY())
        let total = Math.max(cast(f64, .clientRect().height - .headerHeight()), 0)
        return split > 0 ? (bottom ? Math.max(total - split, 0) : Math.min(split, total)) : total
    }

    // The part of the client area one pane paints in, headers included on its outer sides.
    mtd paneClip(right, bottom: bool)->Math.Rectangle
    {
        let client = .clientRect()
        let splitX = .splitX()
        let splitY = .splitY()
        let left   = right and splitX > 0 ? .headerWidth() + splitX : 0
        let top    = bottom and splitY > 0 ? .headerHeight() + splitY : 0
        return {left, top, (right ? client.width : .headerWidth() + splitX) - left, (bottom ? client.height : .headerHeight() + splitY) - top}
    }

    mtd hasPane(right, bottom: bool)->bool => (right or .splitX() > 0) and (bottom or .splitY() > 0)

    // Lends the grid's origin to a pane, whose cells then lie where an unsplit sheet would put them.
    // The pane's screen position is the translation of its clip: `splitX` for a right pane,
    // `splitY` for a bottom pane. Call [[leavePane]] with the result when done.
    mtd enterPane(right, bottom: bool)->PaneOrigin
    {
        var saved: #returntype
        saved.x = .originX
        saved.y = .originY
        if not right and .splitX() > 0
        {
            .originX = .leftOriginX
        }

        if not bottom and .splitY() > 0
        {
            .originY = .topOriginY
        }

        return saved
    }

    mtd leavePane(right, bottom: bool, saved: PaneOrigin)
    {
        if not right and .splitX() > 0
        {
            .leftOriginX = .originX
            .originX     = saved.x
        }

        if not bottom and .splitY() > 0
        {
            .topOriginY = .originY
            .originY    = saved.y
        }
    }

    // Calc draws its cursor, and the validation button that hangs on it, in the active pane only.
    mtd paneIsActive(right, bottom: bool)->bool
    {
        return (right == .activeRight or .splitX() <= 0) and (bottom == .activeBottom or .splitY() <= 0)
    }

    // Tests a client point against the buttons, markers and shapes of the pane that holds it. The
    // pane lays its cells out from its own origin, shifted behind the bars before it.
    mtd areasAt(local: Math.Point, found: bool, address: Address)->PointerAreas
    {
        var result: #returntype
        let pane  = .paneAt(local)
        let saved = .enterPane(pane.right, pane.bottom)
        defer .leavePane(pane.right, pane.bottom, saved)

        let inner = Math.Point{local.x - (pane.right ? .splitX() : 0), local.y - (pane.bottom ? .splitY() : 0)}
        result.validation = .paneIsActive(pane.right, pane.bottom) and .validationButtonRect(.dataRect()).contains(inner)
        result.filter     = found and .filterButtonRect(address).contains(inner)
        result.note       = found and .noteMarkerAt(inner, address)
        result.shape      = .pictures.shapeLinkAt(me, inner)
        return result
    }

    // The pane under a client point.
    mtd paneAt(point: Math.Point)->struct {right: bool, bottom: bool}
    {
        var result: #returntype
        result.right  = .splitX() <= 0 or point.x >= .headerWidth() + .splitX()
        result.bottom = .splitY() <= 0 or point.y >= .headerHeight() + .splitY()
        return result
    }

    // Moves the origin of one pane by wheel steps and keeps it inside the sheet.
    // An axis without a bar may keep rows or columns frozen, which the scrolled body starts after.
    mtd scrollPane(right, bottom: bool, dx: f32, dy: f64)
    {
        let saved = .enterPane(right, bottom)
        .originX = Math.clamp(.originX + dx, .frozenWidth(), Math.max(.totalWidth() - .paneWidth(right) + .frozenWidth(), .frozenWidth()))
        .originY = Math.clamp(.originY + dy, .frozenOffset(), Math.max(.totalHeight() - .paneHeight(bottom) + .frozenOffset(), .frozenOffset()))
        .leavePane(right, bottom, saved)
    }

    mtd frozenOffset()->f64
    {
        if not .sheet or .rowOffsets.count <= .sheet.frozenRows
        {
            return 0
        }

        return .rowOffsets[.sheet.frozenRows]
    }

    mtd frozenWidth()->f32
    {
        if not .sheet or .columnOffsets.count <= .sheet.frozenColumns
        {
            return 0
        }

        return .columnOffsets[.sheet.frozenColumns]
    }

    mtd frozenColumn(index: u32)->bool
    {
        if not .sheet
        {
            return false
        }

        return index < .sheet.frozenColumns
    }

    mtd maxOriginX()->f32 => Math.max(.totalWidth() + .headerWidth() + .splitX() - .clientRect().width, .frozenWidth())

    mtd syncScroll()
    {
        if .syncing or .rowOffsets.isEmpty()
        {
            return
        }

        .syncing = true
        defer .syncing = false
        .originY = Math.clamp(.originY, .frozenOffset(), .maxOrigin())
        .refineVisibleRows()
        let span = cast(f32, Math.min(.totalHeight() + .headerHeight() + .frozenOffset(), cast(f64, ScrollSpan)))
        .scroll.setScrollSize(.totalWidth() + .headerWidth() + .splitX(), span)
        .originX = Math.clamp(.originX, .frozenWidth(), .maxOriginX())
        if .hasFreeSplit()
        {
            .leftOriginX = Math.clamp(.leftOriginX, 0, Math.max(.totalWidth() - .paneWidth(false), 0))
            .topOriginY  = Math.clamp(.topOriginY, 0, Math.max(.totalHeight() - .paneHeight(false), 0))
        }

        let usable = Math.max(span - .clientRect().height, 0)
        let travel = Math.max(.maxOrigin() - .frozenOffset(), 0)
        let y      = travel > 0 ? cast(f32, (.originY - .frozenOffset()) / travel) * usable : 0
        .scroll.setScrollPos(.originX - .frozenWidth(), y)
        .invalidate()
    }

    mtd adoptScroll(position: Math.Point)
    {
        if .syncing
        {
            return
        }

        let usable = Math.max(.scroll.scrollSize.y - .clientRect().height, 1)
        .keepSelectionVisible = false
        .originY = .frozenOffset() + Math.max(.maxOrigin() - .frozenOffset(), 0) * cast(f64, position.y / usable)
        .originX = .frozenWidth() + position.x
        .refineVisibleRows()
        .invalidate()
    }

    mtd rowAt(y: f64)->u32
    {
        var first = 0_u64
        var last  = .rowOffsets.count - 1
        while first < last
        {
            let middle = first + (last - first) / 2
            if .rowOffsets[middle + 1] <= y
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return cast(u32, Math.min(first, .rowOffsets.count - 2))
    }

    mtd nextRow(row: u32)->u32 => .rowAt(.rowOffsets[row + 1])

    mtd const dataRect()->Math.Rectangle
    {
        let client = .clientRect()
        if not .hasHeaders()
        {
            return client
        }

        return {.headerWidth(), .headerHeight(), Math.max(client.width - .headerWidth(), 0), Math.max(client.height - .headerHeight(), 0)}
    }

    mtd dataPane(address: Address, data: Math.Rectangle)->Math.Rectangle
    {
        let splitX    = data.x + .frozenWidth()
        let splitY    = data.y + cast(f32, .frozenOffset())
        let frozenRow = address.row < .sheet!.frozenRows
        let top       = frozenRow ? data.y : splitY
        let bottom    = frozenRow ? splitY : data.bottom()
        let frozen    = .frozenColumn(address.column)
        let left      = frozen ? data.x : splitX
        let right     = frozen ? splitX : data.right()
        return Math.Rectangle.intersect(data, {left, top, right - left, bottom - top})
    }

    mtd cellRect(first, last: Address)->Math.Rectangle
    {
        let x = .headerWidth() + cast(f32, .frozenColumn(first.column) ? .columnOffsets[first.column] : .columnOffsets[first.column] - .originX + .frozenWidth())
        let y = .headerHeight() + cast(f32, first.row < .sheet!.frozenRows ? .rowOffsets[first.row] : .rowOffsets[first.row] - .originY + .frozenOffset())
        return {x, y, .columnOffsets[last.column + 1] - .columnOffsets[first.column], cast(f32, .rowOffsets[last.row + 1] - .rowOffsets[first.row])}
    }

    mtd mergedRange(address: Address)->MergedCells
    {
        let sheet = unwrap .sheet
        let index = sheet.nextMerge({address, address}, 0)
        if index < sheet.merges.count
        {
            return sheet.merges[index]
        }

        return MergedCells{address, address}
    }

    internal mtd selectAddress(address: Address, reveal = true, extend = false)
    {
        let sheet = .sheet
        if not sheet or sheet.chartSheet or .rowOffsets.isEmpty()
        {
            return
        }

        let preserveAnchor = extend and .hasSelection
        var target         = address
        target.row    = Math.min(target.row, sheet.rowCount - 1)
        target.column = Math.min(target.column, cast(u32, sheet.columns.count - 1))
        while target.row < sheet.rowCount and .rowOffsets[target.row + 1] == .rowOffsets[target.row]
        {
            target.row += 1
        }

        while target.column < sheet.columns.count and .columnOffsets[target.column + 1] == .columnOffsets[target.column]
        {
            target.column += 1
        }

        if target.row >= sheet.rowCount
        {
            target.row = sheet.rowCount - 1
            while target.row > 0 and .rowOffsets[target.row + 1] == .rowOffsets[target.row]
            {
                target.row -= 1
            }
        }

        if target.column >= sheet.columns.count
        {
            target.column = cast(u32, sheet.columns.count - 1)
            while target.column > 0 and .columnOffsets[target.column + 1] == .columnOffsets[target.column]
            {
                target.column -= 1
            }
        }

        .hasSelection = .rowOffsets[target.row + 1] > .rowOffsets[target.row] and
                        .columnOffsets[target.column + 1] > .columnOffsets[target.column] and
                        target.row < sheet.rowCount and
                        target.column < sheet.columns.count
        if not .hasSelection
        {
            .invalidate()
            return
        }

        let range = .mergedRange(target)
        .selected      = range.first
        .validationHot = false
        if not preserveAnchor
        {
            .selectionAnchor = .selected
            .selection       = range
        }
        else
        {
            let anchor = .mergedRange(.selectionAnchor)
            .selection = {{Math.min(anchor.first.row, range.first.row), Math.min(anchor.first.column, range.first.column)},
                          {Math.max(anchor.last.row, range.last.row), Math.max(anchor.last.column, range.last.column)}}
        }

        if preserveAnchor and .hasRectangle()
        {
            .expandSelectionMerges()
        }

        .keepSelectionVisible = reveal
        if reveal and .hasFreeSplit()
        {
            .revealInActivePane(range)
        }
        else if reveal
        {
            let rect   = .cellRect(range.first, range.last)
            let client = .clientRect()
            if rect.width > client.width - .headerWidth()
            {
                .originX = .columnOffsets[range.first.column]
            }
            else if rect.x < .headerWidth()
            {
                .originX -= .headerWidth() - rect.x
            }
            else if rect.right() > client.width
            {
                .originX += rect.right() - client.width
            }

            if rect.height > client.height - .headerHeight()
            {
                .originY = .rowOffsets[range.first.row]
            }
            else if rect.y < .headerHeight()
            {
                .originY -= .headerHeight() - rect.y
            }
            else if rect.bottom() > client.height
            {
                .originY += rect.bottom() - client.height
            }

            .syncScroll()

            // Exact heights of the rows that came into view can push the target down again.
            let bottom = .estimatedRows.isEmpty() ? 0 : .cellRect(range.first, range.last).bottom()
            if bottom > client.height and rect.height <= client.height - .headerHeight()
            {
                .originY += bottom - client.height
                .syncScroll()
            }
        }

        .sigSelected.call(me)
        .invalidate()
    }

    // Scrolls the pane that has the focus, as Calc does, just far enough to show `range`.
    private mtd revealInActivePane(range: MergedCells)
    {
        let right  = .activeRight or .splitX() <= 0
        let bottom = .activeBottom or .splitY() <= 0
        let saved  = .enterPane(right, bottom)
        let rect   = .cellRect(range.first, range.last)
        let width  = .paneWidth(right)
        let height = .paneHeight(bottom)
        if rect.width > width
        {
            .originX = .columnOffsets[range.first.column]
        }
        else if rect.x < .headerWidth()
        {
            .originX -= .headerWidth() - rect.x
        }
        else if rect.right() > .headerWidth() + width
        {
            .originX += rect.right() - .headerWidth() - width
        }

        if rect.height > height
        {
            .originY = .rowOffsets[range.first.row]
        }
        else if rect.y < .headerHeight()
        {
            .originY -= .headerHeight() - rect.y
        }
        else if rect.bottom() > .headerHeight() + height
        {
            .originY += rect.bottom() - .headerHeight() - height
        }

        .leavePane(right, bottom, saved)
        .syncScroll()
    }

    private mtd expandSelectionMerges()
    {
        let sheet = unwrap .sheet

        // A merged cell touched by the rectangle is selected as a whole.
        var changed = true
        while changed
        {
            changed = false
            for merge in sheet.intersectingMerges(.selection)
            {
                if merge.first.row < .selection.first.row or
                   merge.last.row > .selection.last.row or
                   merge.first.column < .selection.first.column or
                   merge.last.column > .selection.last.column
                {
                    .selection.first.row    = Math.min(.selection.first.row, merge.first.row)
                    .selection.first.column = Math.min(.selection.first.column, merge.first.column)
                    .selection.last.row     = Math.max(.selection.last.row, merge.last.row)
                    .selection.last.column  = Math.max(.selection.last.column, merge.last.column)
                    changed = true
                }
            }
        }
    }

    // Returns to a position taken in another grid of the same sheet.
    mtd restorePosition(first: Address, offset: Math.Point, selected, anchor: Address, selection: MergedCells)
    {
        let sheet = .sheet
        if not sheet or
           selection.last.row >= sheet.rowCount or
           selection.last.column >= sheet.columns.count or
           first.row >= sheet.rowCount or
           first.column >= sheet.columns.count
        {
            return
        }

        .selectAddress(selected, reveal: false)
        .selectionAnchor      = anchor
        .selection            = selection
        .keepSelectionVisible = false
        .originX              = .columnOffsets[first.column] + offset.x
        .originY              = .rowOffsets[first.row] + cast(f64, offset.y)
        .syncScroll()
    }

    mtd restoreSavedView(view: SavedWorksheetView)
    {
        let hasTopLeft = view.topLeft != UnsetWorksheetAddress
        let active     = view.selection.active == UnsetWorksheetAddress ? Address{} : view.selection.active
        .selectAddress(active, reveal: not hasTopLeft)
        let range = view.selection.range
        if .hasSelection and
           range.first != UnsetWorksheetAddress and
           range.first != range.last and
           (range.first != .selection.first or range.last != .selection.last)
        {
            .selection.first = {Math.min(range.first.row, .selection.first.row), Math.min(range.first.column, .selection.first.column)}
            .selection.last  = {Math.max(range.last.row, .selection.last.row), Math.max(range.last.column, .selection.last.column)}
            .expandSelectionMerges()
            .selectionAnchor = .selection.first == .selected ? .selection.last : .selection.first
            .invalidate()
        }

        if hasTopLeft
        {
            .originX = .columnOffsets[view.topLeft.column]
            .originY = .rowOffsets[view.topLeft.row]
            .syncScroll()
        }

        if .thumbnail
        {
            .hasSelection = false
        }
    }

    mtd move(dx, dy: s32, extend = false)
    {
        if not .hasSelection
        {
            return
        }

        let range  = .mergedRange(.selected)
        var column = cast(s64, dx > 0 ? range.last.column : range.first.column) + dx
        var row    = cast(s64, dy > 0 ? range.last.row : range.first.row) + dy
        while row >= 0 and
              row < .sheet!.rowCount and
              .rowOffsets[cast(u64, row) + 1] == .rowOffsets[cast(u64, row)]
        {
            row += dy ? dy : 1
        }

        while column >= 0 and
              cast(u64, column) < .sheet!.columns.count and
              .columnOffsets[cast(u64, column) + 1] == .columnOffsets[cast(u64, column)]
        {
            column += dx ? dx : 1
        }

        if row < 0 or
           row >= .sheet!.rowCount or
           column < 0 or
           cast(u64, column) >= .sheet!.columns.count
        {
            return
        }

        .selectAddress({cast(u32, row), cast(u32, column)}, extend: extend)
    }

    private mtd paintRectangle(painter: *Painter, data: Math.Rectangle, ink: Color)
    {
        let sheet   = unwrap .sheet
        let frozenY = data.y + cast(f32, .frozenOffset())
        let frozenX = data.x + .frozenWidth()
        for rowPane in 2
        {
            var first = .selection.first
            var last  = .selection.last
            if rowPane == 0
            {
                if not sheet.frozenRows or first.row >= sheet.frozenRows
                {
                    continue
                }

                last.row = Math.min(last.row, sheet.frozenRows - 1)
            }
            else
            {
                first.row = Math.max(first.row, sheet.frozenRows)
            }

            for colPane in 2
            {
                if colPane == 0 and not sheet.frozenColumns
                {
                    continue
                }

                var left  = first
                var right = last
                left.column  = colPane == 0 ? left.column : Math.max(left.column, sheet.frozenColumns)
                right.column = colPane == 0 ? Math.min(right.column, sheet.frozenColumns - 1) : right.column
                if left.row > right.row or left.column > right.column
                {
                    continue
                }

                let clipX      = colPane == 0 ? data.x : frozenX
                let clipY      = rowPane == 0 ? data.y : frozenY
                let clipRight  = colPane == 0 ? frozenX : data.right()
                let clipBottom = rowPane == 0 ? frozenY : data.bottom()
                if clipX >= clipRight or clipY >= clipBottom
                {
                    continue
                }

                let rect = .cellRect(left, right)
                painter.pushClippingRect({clipX, clipY, clipRight - clipX, clipBottom - clipY})
                painter.fillRect(rect, ink.withAlpha(32))
                painter.drawRect(rect, ink, 2)
                painter.popClippingRect()
            }
        }
    }

    mtd const hasRectangle()->bool
    {
        return .selectionAnchor.row != .selected.row or .selectionAnchor.column != .selected.column
    }

    mtd const selectionLabel()->String
    {
        if .hasRectangle()
        {
            return Format.toString("%:%", .selection.first.label(), .selection.last.label())
        }

        return .selected.label()
    }

    private mtd const rectangleText()->String
    {
        var result: #returntype
        let sheet = unwrap .sheet
        let first = .selection.first
        let last  = .selection.last
        if cast(u64, last.row - first.row + 1) * (last.column - first.column + 1) > 1_000_000
        {
            return result
        }

        var firstRow = true
        for row in first.row until last.row + 1 where .rowOffsets[row] < .rowOffsets[row + 1]
        {
            if not firstRow
            {
                result += '\n'
            }

            firstRow = false
            var firstColumn = true
            for column in first.column until last.column + 1 where .columnOffsets[column] < .columnOffsets[column + 1]
            {
                if not firstColumn
                {
                    result += '\t'
                }

                firstColumn = false
                if let cell = sheet.cellAt({row, column})
                {
                    if cell.covered
                    {
                        continue
                    }

                    let value = cell.text
                    if result.count + value.count * 2 > 32 * 1024 * 1024
                    {
                        return {}
                    }

                    if Utf8.contains(value, '\t'_rune) or
                       Utf8.contains(value, '\n'_rune) or
                       Utf8.contains(value, '\r'_rune) or
                       Utf8.contains(value, '"'_rune)
                    {
                        result += '"'
                        for byte in value
                        {
                            if byte == '"'
                            {
                                result += '"'
                            }

                            result += byte
                        }

                        result += '"'
                    }
                    else
                    {
                        result += value
                    }
                }
            }
        }

        return result
    }

    internal mtd selectedText()->String
    {
        if not .hasSelection
        {
            return {}
        }

        if .hasRectangle()
        {
            return .rectangleText()
        }

        if let cell = .sheet!.cellAt(.selected)
        {
            return String.from(cell.text)
        }

        return {}
    }

    private func formulaPreview(text: string)->String
    {
        var end = Math.min(text.count, 2048_u64)
        while end and end < text.count and (text[end] & 0xC0) == 0x80
        {
            end -= 1
        }

        return end == text.count ? String.from(text) : Format.toString("%…", text[until end])
    }

    mtd selectedFormulaCell()->maybe *const Cell
    {
        if .hasSelection
        {
            let cell = .sheet!.cellAt(.selected)
            if cell and cell.formulaCache != .None
            {
                return cell
            }
        }

        return null
    }

    mtd showSelectedFormula()
    {
        let cell = .selectedFormulaCell()
        if not cell
        {
            return
        }

        var formula: String
        var message = String.from(texts().ui_FormulaSourceUnavailable)
        if cell.formula.count
        {
            formula = "="
            formula += cell.formula
            message = formulaPreview(formula)
        }

        message += "\n\n"
        if cell.formulaCache == .Missing
        {
            message += texts().ui_NoSavedFormulaValue
        }
        else if not cell.text.count
        {
            message += texts().ui_EmptySavedFormulaValue
        }
        else
        {
            message += Format.toString(texts().ui_SavedFormulaValue, formulaPreview(cell.text))
        }

        const CopyFormulaAction = "scope.xlsx.formula.copy"
        let title  = Format.toString("% · %", texts().ui_InspectFormula, .selected.label())
        let dialog = MessageDlg.create(unwrap .surface, message, {title: title})
        if not formula.isEmpty()
        {
            dialog.addButton(texts().ui_CopyFormula, CopyFormulaAction)
        }

        dialog.surface!.cancelButton = dialog.addButton(Gui.strings().dlg_Close, Dialog.BtnOk, true)
        if dialog.doModal() == CopyFormulaAction
        {
            Clipboard.setString(formula)
        }
    }

    internal mtd copy()
    {
        if .hasSelection
        {
            let text = .selectedText()
            if not .hasRectangle() or not text.isEmpty()
            {
                Clipboard.setString(text)
            }
        }
    }

    mtd addressAt(point: Math.Point)->struct {address: Address, found: bool}
    {
        if point.x < .headerWidth() or point.y < .headerHeight() or .rowOffsets.isEmpty()
        {
            return {Address{}, false}
        }

        let pane  = .paneAt(point)
        let saved = .enterPane(pane.right, pane.bottom)
        defer .leavePane(pane.right, pane.bottom, saved)

        // A pane's cells lie as in an unsplit sheet, shifted by the bars before it.
        let localX  = point.x - .headerWidth() - (pane.right ? .splitX() : 0)
        let frozenX = .frozenWidth()
        let x       = localX < frozenX ? localX : localX + .originX - frozenX
        let localY  = cast(f64, point.y - .headerHeight() - (pane.bottom ? .splitY() : 0))
        let frozen  = .frozenOffset()
        let y       = localY < frozen ? localY : localY + .originY - frozen
        if x >= .columnOffsets.back() or y >= .rowOffsets.back()
        {
            return {Address{}, false}
        }

        var column = 0_u32
        while column + 1 < .columnOffsets.count and .columnOffsets[column + 1] <= x
        {
            column += 1
        }

        return {Address{.rowAt(y), column}, true}
    }

    // Shows the text of the cell under the pointer as the tooltip. The pointer moves many times
    // inside one cell, so the tooltip is rebuilt only when it enters another cell or leaves them.
    mtd hover(found: bool, address: Address)
    {
        if found == .hovering and address.row == .hovered.row and address.column == .hovered.column
        {
            return
        }

        .hovering = found
        .hovered  = address
        .toolTip.clear()
        if not found
        {
            return
        }

        let range = .mergedRange(address)
        let note  = .sheet!.noteAt(range.first)
        if note
        {
            let message = note.message()
            var count   = Math.min(message.count, 512)
            while count < message.count and count > 0 and (message[count] & 0xC0) == 0x80
            {
                count -= 1
            }

            .toolTip = message.toString()[until count]
            return
        }

        if let cell = .sheet.cellAt(range.first)
        {
            let text  = cell.text
            var count = Math.min(text.count, 512)
            while count < text.count and count > 0 and (text[count] & 0xC0) == 0x80
            {
                count -= 1
            }

            .toolTip = text[until count]
        }
    }

    // Returns the run of empty, visually compatible cells into which a label may extend.
    // The label keeps its authored alignment inside its own cell, including in a frozen pane.
    mtd textOverflow(cells: [..] const Cell, position: u64, row: u32)->Math.Rectangle
    {
        let cell  = ref cells[position]
        let rect  = .cellRect({row, cell.column}, {row, cell.column})
        let sheet = unwrap .sheet
        let look  = sheet.namedLook({row, cell.column}, cell.style, .styles, includeFont: false)
        if cell.numeric or
           not cell.text.count or
           look.alignment.horizontal != .Center or
           look.alignment.wrap or
           look.alignment.indent or
           look.alignment.rotation or
           look.hasBorder()
        {
            return rect
        }

        let first    = .frozenColumn(cell.column) ? 0 : sheet.frozenColumns
        let end      = .frozenColumn(cell.column) ? sheet.frozenColumns : cast(u32, sheet.columns.count)
        var left     = cell.column
        var right    = cell.column
        var previous = position
        while left > first
        {
            let candidate = left - 1
            let neighbor  = previous and cells[previous - 1].column == candidate ? ref cells[previous - 1] : null
            if not .canOverflowInto(neighbor, look.fill, row, candidate)
            {
                break
            }

            left = candidate
            if neighbor
            {
                previous -= 1
            }
        }

        var next = position + 1
        while right + 1 < end
        {
            let candidate = right + 1
            let neighbor  = next < cells.count and cells[next].column == candidate ? ref cells[next] : null
            if not .canOverflowInto(neighbor, look.fill, row, candidate)
            {
                break
            }

            right = candidate
            if neighbor
            {
                next += 1
            }
        }

        var bounds = .cellRect({row, left}, {row, right})
        if right + 1 == end and end == sheet.columns.count and not look.fill
        {
            bounds.width = Math.max(bounds.width, .clientRect().width - bounds.x)
        }

        return bounds
    }

    private mtd canOverflowInto(neighbor: maybe *const Cell, fill, row, column: u32)->bool
    {
        if neighbor
        {
            let look = .sheet!.namedLook({row, column}, neighbor.style, .styles, includeFont: false)
            return not neighbor.text.count and
                   not neighbor.formula.count and
                   neighbor.merge == Swag.U32.Max and
                   look.fill == fill and
                   not look.hasBorder()
        }

        if fill
        {
            return false
        }

        let range = .mergedRange({row, column})
        return range.first.row == range.last.row and range.first.column == range.last.column
    }

    mtd drawCell(painter: *Painter, cellRect: Math.Rectangle, cell: *const Cell, textWidth = -1.0_f32, row: maybe *const Row = null, position = 0_u64, filterHeader = false, addressRow = Swag.U32.Max)
    {
        var rect = cellRect
        if rect.width <= 0 or rect.height <= 0 or cell.covered
        {
            return
        }

        let sheet = unwrap .sheet
        if cell.numeric and Math.isFinite(cell.number) and not sheet.dataBars.isEmpty()
        {
            let location = Address{row ? row.index : addressRow, cell.column}
            if let bar = sheet.dataBarAt(location)
            {
                let width = Math.max(rect.width - 4, 0) * bar.fraction(cell.number)
                if width > 0 and rect.height > 4
                {
                    let color  = Color.fromArgb(cell.number < 0 and bar.negative ? bar.negative : bar.color)
                    let bounds = Math.Rectangle{rect.x + 2, rect.y + 2, width, rect.height - 4}
                    if bar.gradient
                    {
                        let brush = Brush.createLinearGradient({bounds.x, bounds.y},
                                                               {bounds.x + bounds.width, bounds.y},
                                                               color,
                                                               color.withAlpha(48))
                        painter.fillRect(bounds, brush)
                    }
                    else
                    {
                        painter.fillRect(bounds, color)
                    }
                }

                if not bar.showValue
                {
                    return
                }
            }
        }

        let reserved = not .thumbnail and (filterHeader or (row and .hasFilterControl({row.index, cell.column})))
        if reserved
        {
            if rect.height >= FilterControlWidth * 2
            {
                rect.height -= FilterControlWidth
            }
            else
            {
                rect.width = Math.max(rect.width - FilterControlWidth, 0)
            }
        }

        let address = Address{row ? row.index : addressRow, cell.column}
        var visual: ConditionalVisual
        if not sheet.visualRules.isEmpty()
        {
            visual = sheet.conditionalVisual(address, cell.numeric ? cell.number : Swag.F64.NaN)
            if visual.iconSet != .None and rect.width >= 14 and rect.height >= 8
            {
                let radius = Math.min((rect.height - 2) / 2, 5)
                let x      = rect.x + radius + 3
                let y      = rect.vertCenter()
                visual.paintIcon(painter, x, y, radius)
                rect.x     += radius * 2 + 3
                rect.width -= radius * 2 + 3
            }

            if not visual.showValue
            {
                return
            }
        }

        var look      = sheet.namedLook(address, cell.style, .styles)
        var formatted: FormattedCell
        var hasFormat = false
        if let style = visual.style
        {
            style.applyFont(ref look.font)
            if cell.numeric and Math.isFinite(cell.number) and not style.format.code.isEmpty()
            {
                formatted = style.format.format(generalNumber(cell.number), sheet.autoFilter.date1904)
                hasFormat = not formatted.omitted
            }
        }

        let rotation  = look.alignment.rotation
        let box       = rotation ? rotatedCellBounds(rect, rotation) : rect
        let available = not rotation and not cell.numeric and not visual.fill and not reserved and textWidth >= 0 ? textWidth : box.width
        let font      = createCellFont(look.font, .theme(), .zoom)
        var indent    = 0.0_f32
        if look.alignment.indent
        {
            // Spreadsheet indentation is measured in the Normal style's spaces, not this cell's font.
            let normalFont = createCellFont(.styles.normalFont, .theme(), .zoom)
            indent = cast(f32, look.alignment.indent) * Painter.measureStringSnapped("   ", normalFont, deviceScale: .deviceScale())
        }

        let innerWidth       = available - 6 * .zoom
        let singleLineNumber = cell.numeric and not look.alignment.wrap
        let canReduceIndent  = singleLineNumber or (reserved and indent > 0 and not look.alignment.wrap)
        var width            = Math.max(innerWidth - indent, 0)
        if innerWidth <= 0 or (width <= 0 and not canReduceIndent)
        {
            return
        }

        // The cell's text goes straight into the reused rich string, cut at a character boundary
        // far beyond any visible width, so a paint copies no cell into a string of its own.
        let raw   = hasFormat ? formatted.text.toString() : cell.text
        var count = Math.min(raw.count, 4096)
        while count < raw.count and count > 0 and (raw[count] & 0xC0) == 0x80
        {
            count -= 1
        }

        let text      = raw[until count]
        let richIndex = hasFormat ? Swag.U32.Max : sheet.richCellIndex(address)
        let rich      = richIndex < .richText.count ? ref .richText[richIndex] : null
        if not look.alignment.wrap and
           not cell.numeric and
           (Utf8.contains(text, '\n'_u8) or
            Utf8.contains(text, '\r'_u8) or
            Utf8.contains(text, '\t'_u8))
        {
            // A non-wrapped cell displays authored line breaks and tabs as inline spacing.
            var inlineText: [4096] u8
            for value, index in text
            {
                inlineText[index] = value == '\n' or value == '\r' or value == '\t' ? ' '_u8 : value
            }

            .setCellText(cast(string, inlineText[until count]), rich, ref look.font)
        }
        else
        {
            .setCellText(text, rich, ref look.font)
        }

        if count < raw.count
        {
            .scratch.append("…")
        }

        let deviceScale   = .deviceScale()
        let measuredWidth = canReduceIndent ? Painter.measureStringSnapped(.scratch.text, font, deviceScale: deviceScale) : 0
        if measuredWidth > width and measuredWidth <= innerWidth
        {
            // Keep the complete value or filter label with as much of the authored indent as fits.
            indent = innerWidth - measuredWidth
            width  = measuredWidth
        }

        if width <= 0 and not singleLineNumber
        {
            return
        }

        // General can trade digits for space before showing overflow marks.
        if singleLineNumber and measuredWidth > width
        {
            .scratch.clear()
            if cell.general and not hasFormat
            {
                for offset in 0 until GeneralPrecision - 1
                {
                    let candidate = generalNumber(cell.number, GeneralPrecision - 1 - offset)
                    if Painter.measureStringSnapped(candidate, font, deviceScale: deviceScale) <= width
                    {
                        .scratch.set(candidate)
                        break
                    }
                }

                if not .scratch.text.count
                {
                    let candidate = generalNumber(cell.number, 1, scientific: true)
                    if Painter.measureStringSnapped(candidate, font, deviceScale: deviceScale) <= width
                    {
                        .scratch.set(candidate)
                    }
                }
            }

            if not .scratch.text.count
            {
                let hashWidth = Math.max(Painter.measureStringSnapped("#", font, deviceScale: deviceScale), 1)
                indent = Math.min(indent, Math.max(innerWidth - hashWidth, 0))
                width  = innerWidth - indent
                let hashes = Math.max(cast(u32, Math.floor(width / hashWidth)), 1)
                for _ in hashes
                {
                    .scratch.append("#")
                }
            }
        }

        .scratch.compute()
        let under = look.font.doubleUnderline ? UnderlineStyle.DoubleUnderline :
                    look.font.underline ? UnderlineStyle.Underline : look.font.strike ? UnderlineStyle.Strikeout : UnderlineStyle.None
        var format: RichStringFormat
        if rich
        {
            format.font = cellRunFamily(ref look.font, .theme(), .zoom)
        }
        else
        {
            for ref chunk in .scratch.chunks
            {
                chunk.under = under
            }

            format.font.regular = font
        }

        format.palette[0] = Color.fromArgb(look.font.color)
        format.flags      = .Clip
        if look.alignment.wrap
        {
            format.flags |= .WordWrap
        }

        format.vertAlignment = look.alignment.vertical == .Top ? .Top : look.alignment.vertical == .Bottom ? .Bottom : .Center
        format.horzAlignment = look.alignment.horizontal == .Center ? .Center :
                               look.alignment.horizontal == .Right or (look.alignment.horizontal == .General and cell.numeric) ? .Right : .Left
        if rotation
        {
            // Clip the cell before rotating so the clip stays in worksheet coordinates.
            format.flags = look.alignment.wrap ? .WordWrap : .Default
            let rotateRight = rotation == 90
            if rotateRight or rotation == -90
            {
                let horizontal = format.horzAlignment
                let vertical   = format.vertAlignment
                format.horzAlignment = vertical == .Center ? .Center :
                                       (vertical == .Top) == rotateRight ? .Left : .Right
                format.vertAlignment = horizontal == .Center ? .Center :
                                       (horizontal == .Left) == rotateRight ? .Bottom : .Top
            }

            let content = Math.Rectangle{box.x + 3 * .zoom + (format.horzAlignment == .Right ? 0 : indent), box.y, width, box.height}
            let pivot   = painter.transform().transformPoint(Math.Vector2{rect.horzCenter(), rect.vertCenter()})
            painter.pushClippingRect(rect)
            painter.pushTransform()
            painter.rotateTransform(Math.Angle.fromDegrees(cast(f32, rotation)), pivot.x, pivot.y)
            painter.drawRichString(content, ref .scratch, format, forceCompute: true)
            painter.popTransform()
            painter.popClippingRect()
            return
        }

        if available > rect.width and not .scratch.isEmpty()
        {
            let painted = Painter.measureStringSnapped(.scratch.text, font, deviceScale: deviceScale)
            painter.fillRect(rect.x + 1, rect.y + 1, Math.max(Math.min(painted + 6 * .zoom, available) - 2, 0), Math.max(rect.height - 2, 0), Argb.White)
        }

        var content = Math.Rectangle{rect.x + 3 * .zoom + (format.horzAlignment == .Right ? 0 : indent), rect.y,
                                     width, rect.height}
        let accounting = hasFormat ? ref formatted.accounting : ref cell.accounting
        if singleLineNumber and
           measuredWidth <= width and
           not rich and
           format.horzAlignment == .Right and
           accounting.hasFill() and
           accounting.split < text.count and
           .drawAccounting(painter, content, text, accounting, format, under)
        {
            return
        }

        if row and
           not visual.fill and
           not reserved and
           format.horzAlignment == .Center and
           not cell.numeric and
           not look.alignment.wrap and
           not .scratch.isEmpty()
        {
            let painted = Painter.measureStringSnapped(.scratch.text, font, deviceScale: deviceScale)
            if painted > width
            {
                let overflow = .textOverflow(row.cells.toSlice(), position, row.index)
                if overflow.width > rect.width
                {
                    let extra = painted - width
                    content.x     -= extra / 2
                    content.width += extra

                    // Suppress default grid rules only where the spill actually paints text.
                    painter.pushClippingRect(overflow)
                    let fill = look.fill ? Color.fromArgb(look.fill) : Argb.White
                    painter.fillRect(content.x, rect.y + 1, content.width, Math.max(rect.height - 2, 0), fill)
                    painter.drawRichString(content, ref .scratch, format, forceCompute: true)
                    painter.popClippingRect()
                    return
                }
            }
        }

        painter.drawRichString(content, ref .scratch, format, forceCompute: true)
    }

    private mtd drawAccounting(painter: *Painter, bounds: Math.Rectangle, text: string, spacing: *const AccountingSpacing, format: RichStringFormat, under: UnderlineStyle)->bool
    {
        let prefix = text[until spacing.split]
        let amount = text[spacing.split to]
        let font   = unwrap format.font.regular
        let scale  = .deviceScale()
        let left   = Painter.measureStringSnapped(prefix, font, deviceScale: scale)
        let right  = Painter.measureStringSnapped(amount, font, deviceScale: scale)
        let room   = bounds.width - left - right
        if room < 0
        {
            return false
        }

        let leading  = spacing.leading ? Painter.measureStringSnapped(Swag.makeString(ref spacing.leading, 1), font, deviceScale: scale) : 0
        var trailing = spacing.trailing ? Painter.measureStringSnapped(Swag.makeString(ref spacing.trailing, 1), font, deviceScale: scale) : 0
        if spacing.reserved
        {
            trailing += Painter.measureStringSnapped("0", font, deviceScale: scale) * spacing.reserved
        }

        let gap = Painter.measureStringSnapped(" ", font, deviceScale: scale)

        // Squeeze empty reserves before letting a tight cell lose the separation or its value.
        let reserve = leading + trailing
        let fit     = reserve > 0 ? Math.min(Math.max(room - gap, 0) / reserve, 1) : 0
        let y       = format.vertAlignment == .Top ? bounds.y :
                      format.vertAlignment == .Bottom ? bounds.bottom() - font.height : bounds.vertCenter() - font.height * 0.5
        painter.pushClippingRect(bounds)
        painter.drawString(bounds.x + leading * fit, y, prefix, font, format.palette[0], under)
        painter.drawString(bounds.right() - trailing * fit - right, y, amount, font, format.palette[0], under)
        painter.popClippingRect()
        return true
    }

    private func rotatedCellBounds(rect: Math.Rectangle, degrees: s16)->Math.Rectangle
    {
        let angle  = Math.Angle.fromDegrees(cast(f32, degrees)).radians
        let sine   = Math.abs(Math.sin(angle))
        let cosine = Math.abs(Math.cos(angle))
        let wide   = rect.width * cosine + rect.height * sine
        let high   = rect.width * sine + rect.height * cosine
        return {rect.horzCenter() - wide * 0.5, rect.vertCenter() - high * 0.5, wide, high}
    }

    private mtd setCellText(text: string, rich: maybe *const CellRichText, font: *const CellFont)
    {
        if rich
        {
            rich.setString(ref .scratch, text, font)
        }
        else
        {
            .scratch.set(text)
        }
    }

    // Default rules are centered on cell edges. Cover their stroke before drawing authored borders.
    mtd paintSolidFill(painter: *Painter, rect: Math.Rectangle, fill: u32)
        where ends painter
    {
        if rect.width <= 0 or rect.height <= 0
        {
            return
        }

        let edge = .sheet!.showGridLines ? 1.0_f32 : 0.0_f32
        painter.fillRect(rect.x - edge, rect.y - edge, rect.width + edge * 2, rect.height + edge * 2, Color.fromArgb(fill))
    }

    mtd differentialLook(address: Address, style: u32, number: f64)->CellLook
    {
        let sheet = unwrap .sheet
        var look  = sheet.namedLook(address, style, .styles, includeFont: false)
        if not sheet.visualRules.isEmpty()
        {
            let visual = sheet.conditionalVisual(address, number)
            look.fill = visual.fill ? visual.fill : look.fill
            if let differential = visual.style
            {
                differential.applyEdges(ref look)
            }
        }

        return look
    }

    mtd paintInheritedBlanks(painter: *Painter, firstRow, lastRow, firstColumn, lastColumn: u32, borders: bool)
        where ends painter
    {
        if firstColumn > lastColumn
        {
            return
        }

        let sheet = unwrap .sheet
        var hasColumnStyle = false
        for column in firstColumn until lastColumn + 1 where sheet.columns[column].style != 0
        {
            hasColumnStyle = true
            break
        }

        var row   = firstRow
        var index = sheet.findRow(row)
        while row <= lastRow
        {
            while index < sheet.rows.count and sheet.rows[index].index < row
            {
                index += 1
            }

            var rowStyle = Swag.U32.Max
            var cells: [..] const Cell = []
            if index < sheet.rows.count and sheet.rows[index].index == row
            {
                let stored = ref sheet.rows[index]
                rowStyle = stored.defaultStyle
                cells    = stored.cells.toSlice()
            }

            if sheet.hasDifferentialStyles or
               sheet.hasNamedStyles or
               (rowStyle != 0 and (rowStyle != Swag.U32.Max or hasColumnStyle))
            {
                var cellIndex = 0_u64
                for column in firstColumn until lastColumn + 1
                {
                    let style = rowStyle != Swag.U32.Max ? rowStyle : sheet.columns[column].style
                    if not style and not sheet.hasDifferentialStyles and not sheet.hasNamedStyles
                    {
                        continue
                    }

                    while cellIndex < cells.count and cells[cellIndex].column < column
                    {
                        cellIndex += 1
                    }

                    if cellIndex < cells.count and cells[cellIndex].column == column
                    {
                        continue
                    }

                    let address = Address{row, column}
                    let look    = .differentialLook(address, style, Swag.F64.NaN)
                    if borders ? not look.hasBorder() : not look.fill
                    {
                        continue
                    }

                    let range = .mergedRange(address)
                    if range.first.row != range.last.row or range.first.column != range.last.column
                    {
                        continue
                    }

                    let rect = .cellRect(address, address)
                    if borders and rect.width > 0 and rect.height > 0
                    {
                        look.paintBorders(painter, rect)
                    }
                    else if not borders
                    {
                        .paintSolidFill(painter, rect, look.fill)
                    }
                }
            }

            let next = .nextRow(row)
            if next <= row
            {
                break
            }

            row = next
        }
    }

    mtd paintFills(painter: *Painter, firstRow, lastRow, firstColumn, lastColumn: u32)
        where ends painter
    {
        .paintInheritedBlanks(painter, firstRow, lastRow, firstColumn, lastColumn, borders: false)
        let sheet = unwrap .sheet
        var row   = firstRow
        while row <= lastRow
        {
            let index = sheet.findRow(row)
            if index < sheet.rows.count and sheet.rows[index].index == row
            {
                for cell in sheet.rows[index].cells where cell.column >= firstColumn and
                                                          cell.column <= lastColumn and
                                                          cell.merge == Swag.U32.Max
                {
                    let fill = .differentialLook({row, cell.column}, cell.style, cell.numeric ? cell.number : Swag.F64.NaN).fill
                    if fill
                    {
                        .paintSolidFill(painter, .cellRect({row, cell.column}, {row, cell.column}), fill)
                    }
                }
            }

            let next = .nextRow(row)
            if next <= row
            {
                break
            }

            row = next
        }

        for range in sheet.intersectingMerges({{firstRow, firstColumn}, {lastRow, lastColumn}})
        {
            let rect = .cellRect(range.first, range.last)
            let fill = sheet.namedLook(range.first, sheet.styleAt(range.first), .styles, includeFont: false).fill

            if fill
            {
                .paintSolidFill(painter, rect, fill)
            }
            else
            {
                painter.fillRect(rect, Argb.White)
                if sheet.showGridLines
                {
                    painter.drawRect(rect, Color.fromArgb(0xFFE1E5E8))
                }
            }
        }
    }

    mtd paintBorders(painter: *Painter, firstRow, lastRow, firstColumn, lastColumn: u32)
        where ends painter
    {
        .paintInheritedBlanks(painter, firstRow, lastRow, firstColumn, lastColumn, borders: true)
        let sheet = unwrap .sheet
        for range in sheet.intersectingMerges({{firstRow, firstColumn}, {lastRow, lastColumn}})
        {
            sheet.namedLook(range.first, sheet.styleAt(range.first), .styles, includeFont: false).paintBorders(painter, .cellRect(range.first, range.last))
        }

        var row = firstRow
        while row <= lastRow
        {
            let index = sheet.findRow(row)
            if index < sheet.rows.count and sheet.rows[index].index == row
            {
                for cell in sheet.rows[index].cells where cell.column >= firstColumn and cell.column <= lastColumn
                {
                    var mask = 15_u32
                    if cell.merge != Swag.U32.Max
                    {
                        let range = sheet.merges[cell.merge]
                        if not cell.covered
                        {
                            continue
                        }

                        mask = (cell.column == range.first.column ? 1_u32 : 0) |
                               (cell.column == range.last.column ? 2_u32 : 0) |
                               (row == range.first.row ? 4_u32 : 0) |
                               (row == range.last.row ? 8_u32 : 0)
                    }

                    let address = Address{row, cell.column}
                    let look    = sheet.hasDifferentialStyles or sheet.hasNamedStyles ? .differentialLook(address, cell.style, cell.numeric ? cell.number : Swag.F64.NaN) :
                                  .styles.look(cell.style)
                    look.paintBorders(painter, .cellRect(address, address), mask)
                }
            }

            let next = .nextRow(row)
            if next <= row
            {
                break
            }

            row = next
        }
    }

    private mtd openCellLink(address: Address)->bool
    {
        let sheet = .sheet
        if not sheet
        {
            return false
        }

        if let link = sheet.hyperlinkAt(address)
        {
            .sigDocumentLink.call(me, link.target.toString(), link.external)
            return true
        }

        return false
    }

    mtd openSelectedLink()->bool => .hasSelection and .openCellLink(.selected)

    // Paints every pane of a free split with the cells it would show unsplit, shifted behind the
    // bars and clipped to the pane, then draws the bars.
    private mtd paintFreeSplit(painter: *Painter, client: Math.Rectangle)
    {
        for bottom in [false, true]
        {
            for right in [false, true] where .hasPane(right, bottom)
            {
                let saved = .enterPane(right, bottom)
                .cursorShown = .paneIsActive(right, bottom)
                painter.pushClippingRect(.paneClip(right, bottom))
                painter.pushTransform()
                painter.translateTransform(right ? .splitX() : 0, bottom ? .splitY() : 0)
                .paintSheet(painter, client)
                painter.popTransform()
                painter.popClippingRect()
                .cursorShown = true
                .leavePane(right, bottom, saved)
            }
        }

        let bar = .themeColors().softText
        if .splitX() > 0
        {
            painter.fillRect(.headerWidth() + .splitX() - 1, 0, 2, client.height, bar)
        }

        if .splitY() > 0
        {
            painter.fillRect(0, .headerHeight() + .splitY() - 1, client.width, 2, bar)
        }
    }

    // Paints the sheet as one scrolled view from the grid's current origin.
    private mtd paintSheet(painter: *Painter, client: Math.Rectangle)
    {
        let sheet      = unwrap .sheet
        let colors     = .themeColors()
        let headerFont = .theme().createDefaultFont(cast(u32, Math.max(Math.round(12 * .zoom), 1)))
        let paper      = Color.fromArgb(0xFFFFFFFF)
        let rule       = Color.fromArgb(0xFFE1E5E8)
        let data       = .dataRect()
        painter.pushClippingRect(data)
        let firstRow    = .rowAt(.originY)
        let lastRow     = .rowAt(.originY + Math.max(cast(f64, client.height - .headerHeight()) - .frozenOffset(), 0))
        var firstColumn = 0_u32
        while firstColumn + 1 < .columnOffsets.count and .columnOffsets[firstColumn + 1] <= .originX
        {
            firstColumn += 1
        }

        var lastColumn = firstColumn
        while lastColumn + 1 < .columnOffsets.count and .columnOffsets[lastColumn] < .originX + client.width
        {
            lastColumn += 1
        }

        lastColumn = Math.min(lastColumn, cast(u32, sheet.columns.count - 1))
        var row = firstRow
        if sheet.showGridLines
        {
            row = firstRow
            while row <= lastRow
            {
                let y = .headerHeight() + cast(f32, row < sheet.frozenRows ? .rowOffsets[row] : .rowOffsets[row] - .originY + .frozenOffset())
                painter.drawLine(.headerWidth(), y, Math.min(.headerWidth() + .totalWidth() - .originX, client.width), y, rule)
                let next = .nextRow(row)
                if next <= row
                {
                    break
                }

                row = next
            }

            let bottom = .headerHeight() + cast(f32, lastRow < sheet.frozenRows ? .rowOffsets[lastRow + 1] : .rowOffsets[lastRow + 1] - .originY + .frozenOffset())
            painter.drawLine(.headerWidth(), bottom, Math.min(.headerWidth() + .totalWidth() - .originX, client.width), bottom, rule)
            for column in firstColumn until lastColumn + 2
            {
                let x = .headerWidth() + (.frozenColumn(column) ? .columnOffsets[column] : .columnOffsets[column] - .originX + .frozenWidth())
                painter.drawLine(x, .headerHeight(), x, Math.min(.headerHeight() + cast(f32, .totalHeight() - .originY + .frozenOffset()), client.height), rule)
            }
        }

        .paintFills(painter, firstRow, lastRow, firstColumn, lastColumn)
        .paintBorders(painter, firstRow, lastRow, firstColumn, lastColumn)

        row = firstRow
        while row <= lastRow
        {
            let index = sheet.findRow(row)
            if index < sheet.rows.count and sheet.rows[index].index == row
            {
                let cells = ref sheet.rows[index].cells
                for ref cell, position in deref cells where cell.column >= firstColumn and
                                                            cell.column <= lastColumn and
                                                            cell.merge == Swag.U32.Max
                {
                    let rect      = .cellRect({row, cell.column}, {row, cell.column})
                    var available = rect.width
                    let look      = sheet.namedLook({row, cell.column}, cell.style, .styles, includeFont: false)
                    if canSpillRight(cell, ref look)
                    {
                        let size  = Math.max(.totalWidth(), .originX + client.width - .headerWidth())
                        let stop  = spillStop(sheet, .styles, row, cells.toSlice()[position + 1 to])
                        let right = stop < sheet.columns.count ? .columnOffsets[stop] : size
                        available = Math.max(right - .columnOffsets[cell.column], rect.width)
                    }

                    .drawCell(painter, rect, cell, available, ref sheet.rows[index], position)
                }
            }

            let next = .nextRow(row)
            if next <= row
            {
                break
            }

            row = next
        }

        for range in sheet.intersectingMerges({{firstRow, firstColumn}, {lastRow, lastColumn}})
        {
            let rect = .cellRect(range.first, range.last)
            if let cell = sheet.cellAt(range.first)
            {
                .drawCell(painter, rect, cell, addressRow: range.first.row)
            }
        }

        if .cursorShown and .hasSelection and not .hasRectangle()
        {
            let range = .mergedRange(.selected)
            let rect  = .cellRect(range.first, range.last)
            painter.drawRect(rect, colors.arc, 2)
        }

        // Redraw the authored frozen header rows over the scrolling body.  The range is bounded
        // by the workbook's one-million-row limit, but only the small frozen prefix is visited.
        if sheet.frozenRows
        {
            painter.pushClippingRect(data)
            let visibleFrozenRows = Math.min(Math.min(sheet.frozenRows, sheet.rowCount), .rowAt(cast(f64, Math.max(client.height - .headerHeight(), 0))) + 1)
            let bottom = .headerHeight() + cast(f32, .rowOffsets[visibleFrozenRows])
            painter.fillRect(.headerWidth(), .headerHeight(), data.width, bottom - .headerHeight(), paper)
            if sheet.showGridLines
            {
                for row in 0 until visibleFrozenRows + 1
                {
                    let y = .headerHeight() + cast(f32, .rowOffsets[row])
                    painter.drawLine(.headerWidth(), y, client.width, y, rule)
                }

                for boundary in 1 until sheet.frozenColumns + 1
                {
                    let x = .headerWidth() + .columnOffsets[boundary]
                    painter.drawLine(x, .headerHeight(), x, bottom, rule)
                }

                for boundary in Math.max(firstColumn, sheet.frozenColumns + 1) until lastColumn + 2
                {
                    let x = .headerWidth() + .columnOffsets[boundary] - .originX + .frozenWidth()
                    if x >= .headerWidth() + .frozenWidth()
                    {
                        painter.drawLine(x, .headerHeight(), x, bottom, rule)
                    }
                }
            }

            // The scrolling columns of the frozen rows stay right of the frozen band, and the
            // frozen columns are painted last inside it, so no scrolled cell shows through.
            let bandHeight  = bottom - .headerHeight()
            let firstScroll = Math.max(firstColumn, sheet.frozenColumns)
            painter.pushClippingRect({.headerWidth() + .frozenWidth(), .headerHeight(), Math.max(data.width - .frozenWidth(), 0), bandHeight})
            .paintFills(painter, 0, visibleFrozenRows - 1, firstScroll, lastColumn)
            .paintBorders(painter, 0, visibleFrozenRows - 1, firstScroll, lastColumn)
            for row in 0 until visibleFrozenRows
            {
                let index = sheet.findRow(row)
                if index < sheet.rows.count and sheet.rows[index].index == row
                {
                    let cells = ref sheet.rows[index].cells
                    for ref cell, position in deref cells where cell.merge == Swag.U32.Max and
                                                                cell.column >= firstScroll and
                                                                cell.column <= lastColumn
                    {
                        .drawCell(painter, .cellRect({row, cell.column}, {row, cell.column}), cell, row: ref sheet.rows[index], position: position)
                    }
                }
            }

            painter.popClippingRect()
            if sheet.frozenColumns
            {
                // A border on the split line keeps its half inside the scrolling pane.
                painter.pushClippingRect({.headerWidth(), .headerHeight(), .frozenWidth() + 1, bandHeight})
                .paintFills(painter, 0, visibleFrozenRows - 1, 0, Math.min(sheet.frozenColumns, lastColumn + 1) - 1)
                .paintBorders(painter, 0, visibleFrozenRows - 1, 0, Math.min(sheet.frozenColumns, lastColumn + 1) - 1)
                for row in 0 until visibleFrozenRows
                {
                    let index = sheet.findRow(row)
                    if index < sheet.rows.count and sheet.rows[index].index == row
                    {
                        let cells = ref sheet.rows[index].cells
                        for ref cell, position in deref cells where cell.merge == Swag.U32.Max and cell.column < sheet.frozenColumns
                        {
                            .drawCell(painter, .cellRect({row, cell.column}, {row, cell.column}), cell, row: ref sheet.rows[index], position: position)
                        }
                    }
                }

                painter.popClippingRect()
            }

            if .cursorShown and
               .hasSelection and
               not .hasRectangle() and
               .selected.row < sheet.frozenRows
            {
                let range = .mergedRange(.selected)
                painter.drawRect(.cellRect(range.first, range.last), colors.arc, 2)
            }

            painter.popClippingRect()
        }

        // Fixed columns are painted after the scrolling body, just like frozen header rows.
        if sheet.frozenColumns
        {
            // The frozen rows already painted the intersection of both panes.
            let top        = .headerHeight() + cast(f32, .frozenOffset())
            let frozenBand = Math.Rectangle{.headerWidth(), top, .frozenWidth(), Math.max(client.height - top, 0)}
            painter.pushClippingRect({.headerWidth(), top, data.width, frozenBand.height})
            painter.fillRect(frozenBand, paper)
            if sheet.showGridLines
            {
                for boundary in 1 until sheet.frozenColumns + 1
                {
                    let x = .headerWidth() + .columnOffsets[boundary]
                    painter.drawLine(x, top, x, client.height, rule)
                }

                row = firstRow
                while row <= lastRow
                {
                    let y = .cellRect({row, 0}, {row, 0}).bottom()
                    if y >= top
                    {
                        painter.drawLine(.headerWidth(), y, frozenBand.right(), y, rule)
                    }

                    let next = .nextRow(row)
                    if next <= row
                    {
                        break
                    }

                    row = next
                }
            }

            .paintFills(painter, firstRow, lastRow, 0, sheet.frozenColumns - 1)
            .paintBorders(painter, firstRow, lastRow, 0, sheet.frozenColumns - 1)
            row = firstRow
            while row <= lastRow
            {
                let index = sheet.findRow(row)
                if index < sheet.rows.count and sheet.rows[index].index == row
                {
                    for ref cell in sheet.rows[index].cells where cell.column < sheet.frozenColumns and cell.merge == Swag.U32.Max
                    {
                        let address = Address{row, cell.column}
                        .drawCell(painter, .cellRect(address, address), cell, filterHeader: .hasFilterControl(address), addressRow: address.row)
                    }
                }

                let next = .nextRow(row)
                if next <= row
                {
                    break
                }

                row = next
            }

            if .cursorShown and
               .hasSelection and
               not .hasRectangle() and
               .frozenColumn(.selected.column)
            {
                let range = .mergedRange(.selected)
                painter.drawRect(.cellRect(range.first, range.last), colors.arc, 2)
            }

            painter.popClippingRect()
        }

        if .hasSelection and .hasRectangle()
        {
            .paintRectangle(painter, data, colors.arc)
        }

        if not sheet.sparklines.isEmpty()
        {
            if sheet.frozenRows
            {
                .paintSparklines(painter, data, 0, sheet.frozenRows - 1, firstColumn, lastColumn)
            }

            .paintSparklines(painter, data, Math.max(firstRow, sheet.frozenRows), lastRow, firstColumn, lastColumn)
        }

        .pictures.paint(me, painter, data)
        if .thumbnail
        {
            painter.popClippingRect()
            return
        }

        .paintFilterHeaders(painter, data)
        if .cursorShown
        {
            .paintValidationButton(painter, data)
        }

        if not sheet.notes.isEmpty()
        {
            .paintNotes(painter, data)
        }

        painter.popClippingRect()

        painter.fillRect(0, 0, client.width, .headerHeight(), colors.view_Bk)
        painter.fillRect(0, .headerHeight(), .headerWidth(), client.height - .headerHeight(), colors.view_Bk)
        painter.pushClippingRect({.headerWidth() + .frozenWidth(), 0, Math.max(client.width - .headerWidth() - .frozenWidth(), 0), .headerHeight()})
        for column in firstColumn until lastColumn + 1
        {
            let rect = .cellRect({0, column}, {0, column})
            if rect.width <= 0
            {
                continue
            }

            if .hasSelection and column == .selected.column
            {
                painter.fillRect(rect.x, 0, rect.width, .headerHeight(), colors.selection)
            }

            painter.drawStringCenter(rect.x + rect.width / 2, .headerHeight() / 2, columnName(column), headerFont, colors.softText)
        }

        painter.popClippingRect()
        if sheet.frozenColumns
        {
            painter.pushClippingRect({.headerWidth(), 0, Math.max(client.width - .headerWidth(), 0), .headerHeight()})
            for frozenColumn in 0 until Math.min(sheet.frozenColumns, cast(u32, sheet.columns.count))
            {
                let rect = .cellRect({0, frozenColumn}, {0, frozenColumn})
                if .hasSelection and frozenColumn == .selected.column
                {
                    painter.fillRect(rect.x, 0, rect.width, .headerHeight(), colors.selection)
                }

                painter.drawStringCenter(rect.x + rect.width / 2, .headerHeight() / 2, columnName(frozenColumn), headerFont, colors.softText)
            }

            painter.popClippingRect()
        }

        let frozenTop = cast(f32, .frozenOffset())
        painter.pushClippingRect({0, .headerHeight() + frozenTop, .headerWidth(), Math.max(client.height - .headerHeight() - frozenTop, 0)})
        row = firstRow
        while row <= lastRow
        {
            let rect = .cellRect({row, 0}, {row, 0})
            if rect.height > 0
            {
                if .hasSelection and row == .selected.row
                {
                    painter.fillRect(0, rect.y, .headerWidth(), rect.height, colors.selection)
                }

                let text  = Format.toString("%", row + 1)
                let width = Painter.measureStringSnapped(text, headerFont, deviceScale: .deviceScale())
                painter.drawString(.headerWidth() - width - 8 * .zoom, headerFont.opticalLineTop(rect.y + rect.height / 2), text, headerFont, colors.softText)
            }

            let next = .nextRow(row)
            if next <= row
            {
                break
            }

            row = next
        }

        painter.popClippingRect()
        if sheet.frozenRows
        {
            painter.pushClippingRect({0, .headerHeight(), .headerWidth(), Math.max(client.height - .headerHeight(), 0)})
            let visibleFrozenRows = Math.min(Math.min(sheet.frozenRows, sheet.rowCount), .rowAt(cast(f64, Math.max(client.height - .headerHeight(), 0))) + 1)
            for frozenRow in 0 until visibleFrozenRows
            {
                let rect = .cellRect({frozenRow, 0}, {frozenRow, 0})
                if .hasSelection and frozenRow == .selected.row
                {
                    painter.fillRect(0, rect.y, .headerWidth(), rect.height, colors.selection)
                }

                let text  = Format.toString("%", frozenRow + 1)
                let width = Painter.measureStringSnapped(text, headerFont, deviceScale: .deviceScale())
                painter.drawString(.headerWidth() - width - 8 * .zoom, headerFont.opticalLineTop(rect.y + rect.height / 2), text, headerFont, colors.softText)
            }

            painter.popClippingRect()
        }
    }
}

impl IWnd for Grid
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .syncing
        {
            return
        }

        .syncScroll()
        if .keepSelectionVisible and .hasSelection
        {
            .selectAddress(.selected, extend: true)
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .invalidate()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if not .hasHeaders() and evt.kind != .Wheel
        {
            evt.accepted = false
            return
        }

        let local = .surfaceToLocal(evt.surfacePos)
        let hit   = .hasHeaders() ? .addressAt(local) : {address: Address{}, found: false}
        var areas: PointerAreas
        if .hasHeaders()
        {
            areas = .areasAt(local, hit.found, hit.address)
        }

        if evt.kind == .Pressed and evt.button == .Left and .hasFreeSplit() and hit.found
        {
            // The pane that was pressed takes the keyboard, so the keys scroll it.
            let pane = .paneAt(local)
            .activeRight  = pane.right
            .activeBottom = pane.bottom
        }

        switch evt.kind
        {
        case .Pressed where evt.button == .Left:
            if .validationButtonRect(.dataRect()).contains(local)
            {
                .validationPressed = true
                .setFocus()
                .captureMouse()
                return
            }

            if areas.filter
            {
                .editHeaderFilter(hit.address)
                return
            }

            .pressedShapeLink = areas.shape
            if .pressedShapeLink != Swag.U64.Max
            {
                .setFocus()
                .captureMouse()
                return
            }

            // The marker opens the note on release, as the hyperlink does for a control-click.
            if areas.note
            {
                .selectAddress(hit.address, reveal: false)
                .pressedNote = hit.address
                .setFocus()
                .captureMouse()
                return
            }

            if hit.found and evt.modifiers.has(.Control) and .sheet!.hyperlinkAt(hit.address)
            {
                .pressedCellLink = hit.address
                .setFocus()
                .captureMouse()
                return
            }

            if hit.found
            {
                .selectAddress(hit.address, reveal: false, extend: evt.modifiers.has(.Shift))
                .selecting = true
                .captureMouse()
            }

            .setFocus()

        case .Released where evt.button == .Left and .validationPressed:
            .validationPressed = false
            if .mouseCapture() == me
            {
                .releaseMouse()
            }

            if .validationButtonRect(.dataRect()).contains(local)
            {
                .showValidationChoices()
            }

        case .Released where evt.button == .Left and .pressedShapeLink != Swag.U64.Max:
            let pressed = .pressedShapeLink
            .pressedShapeLink = Swag.U64.Max
            if .mouseCapture() == me
            {
                .releaseMouse()
            }

            if pressed == areas.shape
            {
                let target = .sheet!.pictures[pressed].shape.link.toString()
                .sigDocumentLink.call(me, target, false)
            }

        case .Released where evt.button == .Left and .pressedNote != UnsetWorksheetAddress:
            let pressed = .pressedNote
            .pressedNote = UnsetWorksheetAddress
            if .mouseCapture() == me
            {
                .releaseMouse()
            }

            if hit.address == pressed and areas.note
            {
                .showSelectedNote()
            }

        case .Released where evt.button == .Left and .pressedCellLink != UnsetWorksheetAddress:
            let pressed = .pressedCellLink
            .pressedCellLink = UnsetWorksheetAddress
            if .mouseCapture() == me
            {
                .releaseMouse()
            }

            if hit.found and hit.address == pressed
            {
                discard .openCellLink(pressed)
            }

        case .Released where evt.button == .Left and .selecting:
            .selecting = false
            if .mouseCapture() == me
            {
                .releaseMouse()
            }

        case .Move:
            if .selecting and .mouseCapture() == me
            {
                if hit.found and (hit.address.row != .selected.row or hit.address.column != .selected.column)
                {
                    .selectAddress(hit.address, reveal: false, extend: true)
                }

                return
            }

            let filterHot = areas.filter
            if filterHot != .filterHot or (filterHot and (hit.address.column != .hovered.column or hit.address.row != .hovered.row))
            {
                .filterHot = filterHot
                .invalidate()
            }

            let validationHot = .validationButtonRect(.dataRect()).contains(local)
            if validationHot != .validationHot
            {
                .validationHot = validationHot
                .invalidate()
            }

            .hover(hit.found, hit.address)

        case .Leave:
            if .filterHot or .validationHot
            {
                .filterHot     = false
                .validationHot = false
                .invalidate()
            }

            evt.accepted = false

        case .Wheel:
            if Viewer.isZoomWheel(evt)
            {
                .setZoom(Viewer.zoomAfterWheel(evt, .sheet!.zoom))
                return
            }

            .keepSelectionVisible = false
            if .hasFreeSplit() and local.x >= .headerWidth() and local.y >= .headerHeight()
            {
                // The pane under the pointer scrolls, as in Calc.
                let pane = .paneAt(local)
                let step = evt.delta.y > 0 ? -1.0 : 1.0
                if evt.modifiers.has(.Shift)
                {
                    .scrollPane(pane.right, pane.bottom, cast(f32, step * 64), 0)
                }
                else
                {
                    .scrollPane(pane.right, pane.bottom, 0, step * 60)
                }

                .syncScroll()
                return
            }

            if evt.modifiers.has(.Shift)
            {
                .originX = Math.max(.originX + (evt.delta.y > 0 ? -64 : 64), 0)
            }
            else
            {
                .originY = Math.max(.originY + (evt.delta.y > 0 ? -60 : 60), 0)
            }

            .syncScroll()

        default:
            evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if not .hasHeaders() or evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        if evt.modifiers == .Control and evt.key == .Return and .openSelectedLink()
        {
            return
        }

        if Viewer.isZoomKey(evt)
        {
            .setZoom(Viewer.zoomAfterKey(evt, .sheet!.zoom))
            return
        }

        if evt.modifiers == .Alt and evt.key == .Down and .hasSelection
        {
            if .hasFilterControl(.selected)
            {
                .editHeaderFilter(.selected)
                return
            }

            if .selectedValidation()
            {
                .showValidationChoices()
                return
            }
        }

        if evt.modifiers == .Control and evt.key == .C
        {
            .copy()
            return
        }

        let extend = evt.modifiers == .Shift
        if not extend and evt.modifiers != .None and evt.modifiers != .Control
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Left:
            .move(-1, 0, extend)

        case .Right:
            .move(1, 0, extend)

        case .Up:
            .move(0, -1, extend)

        case .Down:
            .move(0, 1, extend)

        case .Home where not extend:
            .selectAddress({evt.modifiers == .Control ? 0 : .selected.row, 0})

        case .End where not extend:
            .selectAddress({evt.modifiers == .Control ? .sheet!.rowCount - 1 : .selected.row, cast(u32, .sheet!.columns.count - 1)})

        case .PageUp, .PageDown where evt.modifiers == .None:
            let direction = evt.key == .PageUp ? -1.0 : 1.0
            if .hasFreeSplit()
            {
                let bottom = .activeBottom or .splitY() <= 0
                let saved  = .enterPane(.activeRight or .splitX() <= 0, bottom)
                .originY = Math.clamp(.originY + direction * Math.max(.paneHeight(bottom) - .frozenOffset(), 1), .frozenOffset(), Math.max(.totalHeight() - .paneHeight(bottom) + .frozenOffset(), .frozenOffset()))
                .selectAddress({.rowAt(.originY), .selected.column}, reveal: false)
                .leavePane(.activeRight or .splitX() <= 0, bottom, saved)
                .syncScroll()
                return
            }

            .originY = Math.clamp(.originY + direction * Math.max(.bodyHeight(), 1), 0, .maxOrigin())
            .selectAddress({Math.max(.rowAt(.originY), .sheet!.frozenRows), .selected.column}, reveal: false)
            .syncScroll()

        default:
            evt.accepted = false
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if let popup = .validationPopup
        {
            popup.sigClosed  = null
            .validationPopup = null
            popup.destroy()
        }

        .pictures.clear(.app().renderer)
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let sheet = .sheet
        if not sheet or .rowOffsets.isEmpty()
        {
            return
        }

        let painter = evt.paintContext.painter
        let client  = .clientRect()
        painter.fillRect(client, Color.fromArgb(0xFFFFFFFF))
        if sheet.chartSheet
        {
            .pictures.paint(me, painter, client)
            return
        }

        if .hasFreeSplit()
        {
            .paintFreeSplit(painter, client)
        }
        else
        {
            .paintSheet(painter, client)
        }
    }
}
