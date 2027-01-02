#global internal
#global namespace Viewers.Hex

using Core, Pixel, Gui

// Air along the left and right edges of the grid, between the offsets and the bytes, and between
// the bytes and their text.
const ViewInset = 12.0
const OffsetGap = 36.0
const TextGap   = 36.0

// Air between two values, and the extra air between two groups of eight bytes. A byte is read as a
// cell rather than as two characters of a line, so the cells keep air of their own.
const CellGap  = 9.5
const GroupGap = 14.0

// Air a row keeps around its line of text, and above the first row.
const RowAir = 8.0
const TopAir = 20.0

// Corner of the ground a selection, a match or the caret puts under a run of cells.
const CellCorner = 4.0

// Bytes one group of the hexadecimal column holds. The extra gap between groups is what lets an
// eye count columns without reading the header.
const DefaultGroupSize = 8_u64

// Rows a wheel notch moves, and the range a row is allowed to hold. Automatic fitting aligns the
// chosen count to the active scalar, so a row can use the last available columns without ending in
// the middle of a value.
const WheelRows      = 3_u64
const MinBytesPerRow = 8_u64
const MaxBytesPerRow = 64_u64

// Zoom range of the grid font, and the pace of the autoscroll a drag outside the rows keeps up.
const MinFontSize = 8_u32
const MaxFontSize = 24_u32
const DragScrollRate: Time.Duration = 50_ms

// Largest pixel span the vertical scrollbar is given.
//
// A scroll position is an f32, which counts whole numbers exactly only up to 2^24. Mapping the
// bar through a fixed span and converting back through the row count keeps every row reachable
// whatever the file size, instead of losing rows to the precision of a pixel offset.
const ScrollSpan = 4_194_304.0

// A clipboard operation is the one place bytes are materialized, so it is the one place a bound is
// needed: the grid itself never holds more than one window.
const CopyLimit = 1024 * 1024_u64

// What a copy of the current selection produces.
enum CopyForm
{
    Bytes     // Hexadecimal byte values separated by spaces.
    Text      // Printable bytes as characters, every other byte as a dot.
    Dump      // Offset, hexadecimal byte, and text columns at the row width the grid shows.
}

// Selects the scalar each visual byte group represents.
enum Grouping
{
    Bytes          // Individual hexadecimal bytes, with a larger visual break every eight.
    Unsigned8      // Unsigned 8-bit integers.
    Signed8        // Signed 8-bit integers.
    Hex16          // 16-bit integers written in hexadecimal.
    Unsigned16     // Unsigned 16-bit integers.
    Signed16       // Signed 16-bit integers.
    Hex32          // 32-bit integers written in hexadecimal.
    Unsigned32     // Unsigned 32-bit integers.
    Signed32       // Signed 32-bit integers.
    Float32        // IEEE 754 32-bit floating-point values.
    Hex64          // 64-bit integers written in hexadecimal.
    Unsigned64     // Unsigned 64-bit integers.
    Signed64       // Signed 64-bit integers.
    Float64        // IEEE 754 64-bit floating-point values.
}

// Returns the byte width of the scalar `grouping` reads.
func groupingSize(grouping: Grouping)->u64
{
    switch grouping
    {
    case .Hex16, .Unsigned16, .Signed16: return 2
    case .Hex32, .Unsigned32, .Signed32, .Float32: return 4
    case .Hex64, .Unsigned64, .Signed64, .Float64: return 8
    default: return 1
    }
}

// Returns the width reserved for one rendered scalar, in fixed-width characters.
func groupingChars(grouping: Grouping)->u64
{
    switch grouping
    {
    case .Unsigned8:  return 3
    case .Signed8:    return 4
    case .Hex16:      return 6
    case .Unsigned16: return 5
    case .Hex32:      return 10
    case .Unsigned32: return 10
    case .Hex64:      return 18
    case .Unsigned64: return 20
    case .Signed16:   return 6
    case .Signed32:   return 11
    case .Signed64:   return 20
    case .Float32:    return 15
    case .Float64:    return 24
    default:          return 2
    }
}

// Reinterprets an unsigned scalar as its signed type of the same byte width.
func signedScalar(raw: u64, size: u64)->s64
{
    let bits = size * 8
    if bits >= 64
    {
        return cast #bit (s64, raw)
    }

    let sign = 1_u64 << (bits - 1)
    if raw & sign
    {
        return cast #bit (s64, (raw | ~((1_u64 << bits) - 1)))
    }

    return cast(s64, raw)
}

// Formats one complete scalar in the spelling selected by the value combo.
func formatScalar(grouping: Grouping, raw: u64)->String
{
    switch grouping
    {
    case .Signed8, .Signed16, .Signed32, .Signed64: return Format.toString("%", signedScalar(raw, groupingSize(grouping)))
    case .Bytes:   return Format.toString("%{X02}", raw)
    case .Hex16:   return Format.toString("0x%{X04}", raw)
    case .Hex32:   return Format.toString("0x%{X08}", raw)
    case .Hex64:   return Format.toString("0x%{X016}", raw)
    case .Float32: return Format.toString("%{g9}", cast #bit (f32, cast(u32, raw)))
    case .Float64: return Format.toString("%{g15}", cast #bit (f64, raw))
    default:       return Format.toString("%", raw)
    }
}

// Appends `value` as `digits` uppercase hexadecimal characters.
func appendDigits(buffer: *Array!{u8}, value: u64, digits: u64)
{
    for index in digits
    {
        let shift  = (digits - 1 - index) * 4
        let nibble = cast(u8, ((value >> shift) & 0xF))
        buffer.add(nibble < 10 ? '0'_u8 + nibble : 'A'_u8 + nibble - 10)
    }
}

// Returns `value` as `digits` uppercase hexadecimal characters.
func formatDigits(value: u64, digits: u64)->String
{
    var bytes: Array!{u8}
    appendDigits(ref bytes, value, digits)
    return cast(string, bytes.toSlice())
}

// Returns whether `value` is a byte the text column can show as itself.
func isPrintable(value: u8)->bool => value >= 32 and value < 127

// Formats `bytes` as offset, hexadecimal byte, and text columns, `bytesPerRow` bytes per line.
//
// This is what a dump copy produces: at the row width and group size the view is using, what
// leaves the viewer through the clipboard is laid out as the reader was looking at it.
func formatDump(bytes: [..] const u8, baseOffset: u64, bytesPerRow: u64, offsetDigits: u64, groupSize = DefaultGroupSize)->String
{
    var result: #returntype
    if not bytesPerRow
    {
        return result
    }

    result.reserve(bytes.count * 5)

    var line: Array!{u8}
    var row = 0_u64
    while row < bytes.count
    {
        line.clear()
        appendDigits(ref line, baseOffset + row, offsetDigits)
        line.add(' '_u8)
        line.add(' '_u8)

        for column in bytesPerRow
        {
            let index = row + column
            if index < bytes.count
            {
                appendDigits(ref line, bytes[index], 2)
            }
            else
            {
                line.add(' '_u8)
                line.add(' '_u8)
            }

            line.add(' '_u8)
            if column % groupSize == groupSize - 1 and column != bytesPerRow - 1
            {
                line.add(' '_u8)
            }
        }

        line.add(' '_u8)
        for column in bytesPerRow
        {
            let index = row + column
            if index >= bytes.count
            {
                break
            }

            let value = bytes[index]
            line.add(isPrintable(value) ? value : '.'_u8)
        }

        result += cast(string, line.toSlice())
        result += "\n"
        row    += bytesPerRow
    }

    return result
}

// Hexadecimal grid the file is read in.
//
// The view holds one screen of bytes and two offsets — where the caret is, and where a selection
// started. Every row position is computed from the caret and the file size rather than stored, so
// reaching the end of a ten-gigabyte file costs what reaching the end of a small one costs.
struct GridView
{
    using wnd: Wnd

    late scroll: *ScrollWnd

    doc:            Document
    windowLoad:     Viewer.BackgroundLoad!{WindowContent}     // Reads the next window of `doc`, which it borrows until it ends.
    baseAddress:    u64
    bookmarkOffset: u64 = Swag.U64.Max

    sigCaretChanged: SigArray!{func||(*Wnd)}          // Emitted after the caret or the selection moves.
    sigGoToOffset:   SigArray!{func||(*Wnd, u64)}     // Emitted when Go To accepts an explicit destination.
    sigBytesArrived: SigArray!{func||(*Wnd)}          // Emitted when the viewport stops waiting for bytes.

    topRow: u64     // First row the viewport shows.
    caret:  u64     // Byte the caret stands on.
    anchor: u64     // Byte the current selection started from.
    selectionActive: bool     // Distinguishes a selected byte from a caret with no selection.

    // Range the host's search last revealed. It outlives the selection so the hit stays visible
    // once the reader has moved the caret away from it.
    matchStart:  u64
    matchLength: u64

    // Accepted results in file order. Painting binary-searches this list for each visible row, so
    // marking a large result set never makes a scroll proportional to matches outside the screen.
    searchHits: maybe *Array!{Viewer.SearchMatch}

    bytesPerRow         = 16_u64
    offsetDigits        = 8_u64
    autoFitRow          = true
    grouping:  Grouping = .Bytes
    bigEndian: bool

    selecting: bool     // Whether a drag is currently extending the selection.
    layouting: bool     // Guards the resize a scrollbar appearing re-enters.
    syncing:   bool     // Guards the position signal our own scrollbar update raises.

    selectionPoint: Math.Point       // Last local pointer position of an active drag.
    selectionTimer: maybe *Timer     // Repeats autoscroll while the pointer stays outside the viewport.

    charWidth:      f32
    rowHeight:      f32
    fontSize:       u32
    sigZoomChanged: SigArray!{func||(*Wnd)}     // Emitted after the font size changes.

    // Row text is rebuilt in place every frame. Bytes that carry a value and bytes that do not are
    // drawn in two passes over the same columns, so one row costs a handful of draws instead of
    // one per byte, and the fixed-width font keeps both passes in their columns.
    rowOffsetText: Array!{u8}
    rowTextStrong: Array!{u8}
    rowTextFaint:  Array!{u8}
    cellText:      Array!{u8}
}

impl GridView
{
    mtd lastOffset()->u64 => .doc.fileSize ? .doc.fileSize - 1 : 0

    mtd rowCount()->u64
    {
        if not .doc.fileSize or not .bytesPerRow
        {
            return 1
        }

        return (.doc.fileSize + .bytesPerRow - 1) / .bytesPerRow
    }

    // Height above the first row: the grid has no column header, only air.
    mtd headerHeight()->f32 => TopAir

    mtd visibleRows()->u64
    {
        let height = .clientRect().height - .headerHeight()
        if height <= 0 or .rowHeight <= 0
        {
            return 1
        }

        return Math.max(cast(u64, Math.floor(height / .rowHeight)), 1)
    }

    // Bytes the viewport shows.
    mtd visibleRange()->struct {first, count: u64}
    {
        let first = Math.min(.topRow * .bytesPerRow, .lastOffset())
        return {first, Math.min(.visibleRows() * .bytesPerRow, .doc.fileSize - first)}
    }

    // Returns whether the caret stands on a visible byte that is still being read.
    mtd awaitsCaret()->bool
    {
        let {first, count} = .visibleRange()
        return .windowLoad.isPending() and
               .caret >= first and
               .caret < first + count and
               not .doc.isResident(.caret)
    }

    // Reads the window around the visible bytes on a worker, before they reach the edge of the
    // resident one.
    //
    // One read runs at a time. A viewport that has moved away meanwhile is served by the next read,
    // once the current one has ended.
    mtd followViewport()
    {
        if .windowLoad.started or
           .doc.readFailed or
           not .doc.windowStream.isOpen() or
           not .doc.fileSize or
           not .doc.verify()
        {
            return
        }

        let {first, count} = .visibleRange()
        let start = .doc.windowStartFor(first, count)
        if .doc.coversWithMargin(first, count) or (start == .doc.windowStart and .doc.window.count)
        {
            return
        }

        .windowLoad.start(func|document = ref .doc, start|()->WindowContent fail => try document.readWindow(start), me)
    }

    mtd maxTopRow()->u64
    {
        let rows    = .rowCount()
        let visible = .visibleRows()
        return rows > visible ? rows - visible : 0
    }

    mtd gutterWidth()->f32           => cast(f32, .offsetDigits) * .charWidth + OffsetGap
    mtd valueSize()->u64             => groupingSize(.grouping)
    mtd displayGroupSize()->u64      => .grouping == .Bytes ? DefaultGroupSize : .valueSize()
    mtd valueCellChars()->u64        => groupingChars(.grouping)
    mtd groupStart(offset: u64)->u64 => offset / .valueSize() * .valueSize()

    // Width of one value cell, and the distance from one value to the next inside a group.
    mtd cellWidth()->f32 => cast(f32, .valueCellChars()) * .charWidth
    mtd cellPitch()->f32 => .cellWidth() + CellGap

    // Returns the left edge of the value that holds byte `column` of a row, in view coordinates.
    mtd hexCellX(column: u64)->f32
    {
        let value = column / .valueSize()
        let group = column / DefaultGroupSize
        return ViewInset + .gutterWidth() + cast(f32, value) * .cellPitch() + cast(f32, group) * GroupGap
    }

    mtd hexColumnWidth(bytesPerRow: u64)->f32
    {
        if not bytesPerRow
        {
            return 0
        }

        let values = (bytesPerRow + .valueSize() - 1) / .valueSize()
        let groups = (bytesPerRow - 1) / DefaultGroupSize
        return cast(f32, values) * .cellPitch() - CellGap + cast(f32, groups) * GroupGap
    }

    mtd textColumnLeft()->f32       => ViewInset + .gutterWidth() + .hexColumnWidth(.bytesPerRow) + TextGap
    mtd textCellX(column: u64)->f32 => .textColumnLeft() + cast(f32, column) * .charWidth
    mtd contentWidthFor(bytesPerRow: u64)->f32 => ViewInset + .gutterWidth() + .hexColumnWidth(bytesPerRow) + TextGap + cast(f32, bytesPerRow) * .charWidth + ViewInset
    mtd contentWidth()->f32         => .contentWidthFor(.bytesPerRow)

    mtd setFontSize(size: u32)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let next = Math.clamp(size, MinFontSize, MaxFontSize)
        if .fontSize == next
        {
            return
        }

        .fontSize = next
        .style.setFont(.theme().createDefaultFontFs(next), .Regular)
        .refreshLayout()
        .sigZoomChanged.call(me)
    }

    mtd adjustFontSize(delta: s32)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let next = Math.clamp(cast(s32, .fontSize) + delta, cast(s32, MinFontSize), cast(s32, MaxFontSize))
        .setFontSize(cast(u32, next))
    }

    mtd resetFontSize()
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        .setFontSize(.themeMetrics().defaultFixedFontSize)
    }

    // Reads one scalar from the resident document window in the selected byte order.
    mtd scalarAt(offset: u64)->u64
    {
        let size = .valueSize()
        var raw  = 0_u64
        for index in size
        {
            let position = .bigEndian ? index : size - 1 - index
            raw = (raw << 8) | cast(u64, .doc.byteAt(offset + position))
        }

        return raw
    }

    // Returns the top of `row` in view coordinates.
    //
    // The difference is taken in signed arithmetic because a row above the viewport is a
    // legitimate question, whose unsigned answer would wrap around 2^64.
    mtd rowTop(row: u64)->f32 => .headerHeight() + cast(f32, (cast(s64, row) - cast(s64, .topRow))) * .rowHeight

    mtd selectionStart()->u64  => Math.min(.caret, .anchor)
    mtd selectionEnd()->u64    => Math.max(.caret, .anchor)
    mtd selectionLength()->u64 => .doc.fileSize ? .selectionEnd() - .selectionStart() + 1 : 0
    mtd hasSelection()->bool   => .selectionActive

    // Writes the surface bounds of the visible text cells of the current match to `result`, and reports whether any are visible.
    //
    // The grid also marks the hexadecimal lane for forensic reading; the shared application halo
    // uses the text lane so one occurrence still has one unmistakable visual anchor.
    mtd matchBounds(result: *Math.Rectangle)->bool
    {
        if not .matchLength or not .doc.fileSize
        {
            return false
        }

        let matchLast    = Math.min(.matchStart + .matchLength - 1, .lastOffset())
        let visibleFirst = .topRow * .bytesPerRow
        let visibleLast  = Math.min((.topRow + .visibleRows()) * .bytesPerRow - 1, .lastOffset())
        if matchLast < visibleFirst or .matchStart > visibleLast
        {
            return false
        }

        let first    = Math.max(.matchStart, visibleFirst)
        let last     = Math.min(matchLast, visibleLast)
        let firstRow = first / .bytesPerRow
        let lastRow  = last / .bytesPerRow
        var local: Math.Rectangle
        if firstRow == lastRow
        {
            let column = first % .bytesPerRow
            local = Math.Rectangle{.textCellX(column) - .scrollPos.x, .rowTop(firstRow), cast(f32, last - first + 1) * .charWidth, .rowHeight}
        }
        else
        {
            local = Math.Rectangle{.textColumnLeft() - .scrollPos.x, .rowTop(firstRow), cast(f32, .bytesPerRow) * .charWidth,
                                   cast(f32, lastRow - firstRow + 1) * .rowHeight}
        }

        deref result = .localToSurface(local)
        return not result.isEmpty()
    }

    // Returns the widest row that still fits, in whole groups.
    //
    // Auto-fitting is what makes the view a window on the file rather than a fixed report: a wide
    // window shows more of every structure, and a narrow one keeps every column readable.
    mtd fitBytesPerRow()->u64
    {
        let available = .clientRect().width
        if available <= 0 or .charWidth <= 0
        {
            return MinBytesPerRow
        }

        // A row ends on a group boundary, so offsets step by round values and every row shows the
        // same column groups as the header.
        let step      = Math.max(.displayGroupSize(), .valueSize())
        var candidate = MaxBytesPerRow / step * step
        while candidate > MinBytesPerRow
        {
            if .contentWidthFor(candidate) <= available
            {
                return candidate
            }

            candidate -= step
        }

        return Math.max(MinBytesPerRow / step * step, step)
    }

    mtd computeMetrics()
    {
        let font = .font().regular
        if not font
        {
            return
        }

        // The advance a glyph is *drawn* with is snapped to the device pixel grid, and every column
        // here is placed by multiplying that advance. Measuring the unsnapped one instead drifts a
        // fraction of a pixel per column, which by the last column of a row is a whole cell: the
        // caret lands beside its byte and the text column starts inside the hexadecimal one.
        .charWidth    = Math.max(Painter.measureStringSnapped("0", font, deviceScale: .deviceScale()), 1)
        .rowHeight    = Math.max(Math.ceil(font.height + RowAir), 1)
        .offsetDigits = .doc.fileSize > 0xFFFF_FFFF ? 16 : 8
    }

    // Recomputes everything the window size decides, and republishes the scrollbar.
    mtd refreshLayout()
    {
        if .layouting
        {
            return
        }

        .layouting = true
        defer .layouting = false

        // Publishing the virtual extent can make a scrollbar appear and resize this view while
        // this method is protected from reentrance. Recompute against that final viewport here.
        for _ in 3
        {
            let oldClient = .clientRect()
            .computeMetrics()
            if .autoFitRow
            {
                .bytesPerRow = .fitBytesPerRow()
            }

            .topRow = Math.min(.topRow, .maxTopRow())
            .syncScrollBar()
            if .clientRect() == oldClient
            {
                break
            }
        }

        .followViewport()
        .invalidate()
    }

    // Publishes the row range as a pixel span the scrollbar can drive, and places the thumb.
    mtd syncScrollBar()
    {
        if .scroll == null
        {
            return
        }

        let span   = Math.min(cast(f32, .rowCount()) * .rowHeight, ScrollSpan)
        let usable = Math.max(span - .clientRect().height, 0)
        let maxTop = .maxTopRow()
        let y      = maxTop ? usable * cast(f32, .topRow) / cast(f32, maxTop) : 0

        .syncing = true
        defer .syncing = false
        .scroll.setScrollSize(.contentWidth(), span)
        .scroll.setScrollPos(.scroll.scrollPosition().x, y)
    }

    // Adopts the row a scrollbar gesture selected.
    //
    // The bar is a proportional control here, never the authority: the row it names is read back
    // through the row count, so a file with more rows than a span has pixels still reaches all of
    // them.
    mtd adoptScrollPosition(position: f32)
    {
        if .syncing or .scroll == null
        {
            return
        }

        let usable = Math.max(.scroll.scrollSize.y - .clientRect().height, 1)
        let maxTop = .maxTopRow()
        var row: u64
        if position <= 0
        {
            row = 0
        }
        else if position >= usable
        {
            row = maxTop
        }
        else
        {
            row = Math.min(cast(u64, Math.round(position / usable * cast(f32, maxTop))), maxTop)
        }

        if row == .topRow
        {
            return
        }

        .topRow = row
        .followViewport()
        .invalidate()
    }

    mtd setTopRow(row: u64)
    {
        let clamped = Math.min(row, .maxTopRow())
        if clamped == .topRow
        {
            return
        }

        .topRow = clamped
        .syncScrollBar()
        .followViewport()
        .invalidate()
    }

    mtd scrollByRows(delta: s64)
    {
        let target = cast(s64, .topRow) + delta
        .setTopRow(target < 0 ? 0 : cast(u64, target))
    }

    // Scrolls the grid by whole rows so the caret row is visible, or centers that row when `center`
    // is set.
    mtd ensureCaretVisible(center: bool)
    {
        if not .bytesPerRow
        {
            return
        }

        let row     = .caret / .bytesPerRow
        let visible = .visibleRows()

        if center
        {
            .setTopRow(row > visible / 2 ? row - visible / 2 : 0)
            return
        }

        if row < .topRow
        {
            .setTopRow(row)
        }
        else if row >= .topRow + visible
        {
            .setTopRow(row - visible + 1)
        }
    }

    // Moves the caret to `target`, extending the selection instead of replacing it when asked.
    mtd moveCaret(target: u64, extend: bool, center = false)
    {
        if not .doc.fileSize
        {
            return
        }

        let clamped = Math.min(target, .lastOffset())
        .caret = clamped
        .selectionActive = extend
        if not extend
        {
            .anchor = clamped
        }

        .ensureCaretVisible(center)
        .sigCaretChanged.call(me)
        .invalidate()
    }

    mtd moveCaretBy(delta: s64, extend: bool)
    {
        if not .doc.fileSize
        {
            return
        }

        let target = cast(s64, .caret) + delta
        if target < 0
        {
            .moveCaret(0, extend)
        }
        else
        {
            .moveCaret(cast(u64, target), extend)
        }
    }

    mtd selectAll()
    {
        if not .doc.fileSize
        {
            return
        }

        .anchor = 0
        .caret  = .lastOffset()
        .selectionActive = true
        .sigCaretChanged.call(me)
        .invalidate()
    }

    // Returns the byte under a point in view coordinates, or `Swag.U64.Max` outside the rows.
    mtd offsetAt(local: Math.Point)->u64
    {
        if .rowHeight <= 0 or .charWidth <= 0 or not .doc.fileSize
        {
            return Swag.U64.Max
        }

        let x = local.x + .scrollPos.x
        let y = local.y - .headerHeight()
        if y < 0
        {
            return Swag.U64.Max
        }

        let row = .topRow + cast(u64, Math.floor(y / .rowHeight))
        if row >= .rowCount()
        {
            return Swag.U64.Max
        }

        var column = 0_u64
        if x >= .textColumnLeft()
        {
            let cell = Math.floor((x - .textColumnLeft()) / .charWidth)
            column = cell <= 0 ? 0 : Math.min(cast(u64, cell), .bytesPerRow - 1)
        }
        else if x >= ViewInset + .gutterWidth()
        {
            // A point in the air after a value still names that value, so the cells tile the row.
            column = .groupStart(.bytesPerRow - 1)
            var candidate = 0_u64
            while candidate < .bytesPerRow
            {
                if x < .hexCellX(candidate) + .cellPitch()
                {
                    column = candidate
                    break
                }

                candidate += .valueSize()
            }
        }

        return Math.min(row * .bytesPerRow + column, .lastOffset())
    }

    // Selects and reveals `length` bytes at `offset`, and reports whether `offset` lies inside the file.
    //
    // The range stays marked once the caret moves on.
    mtd revealRange(offset, length: u64)->bool
    {
        if offset >= .doc.fileSize
        {
            return false
        }

        .matchStart  = offset
        .matchLength = Math.min(length, .doc.fileSize - offset)
        .selectRange(offset, .matchLength)
        return true
    }

    // Selects `length` bytes at `offset`, the caret on the first one, and brings them into view.
    mtd selectRange(offset, length: u64)
    {
        if offset >= .doc.fileSize
        {
            return
        }

        let count = Math.min(length, .doc.fileSize - offset)
        .caret  = offset
        .anchor = count ? offset + count - 1 : offset
        .selectionActive = count > 0
        .ensureCaretVisible(true)
        .sigCaretChanged.call(me)
        .invalidate()
    }

    mtd clearSearchMatch()
    {
        .matchStart      = 0
        .matchLength     = 0
        .searchHits      = null
        .anchor          = .caret
        .selectionActive = false
        .invalidate()
    }

    mtd setSearchMatches(matches: maybe *Array!{Viewer.SearchMatch})
        where .searchHits keeps matches
    {
        .searchHits = matches
        .invalidate()
    }

    // Returns the index of the first search hit whose last byte is at or after `offset`.
    //
    // Search results arrive in file order, so the lookup is a binary search.
    mtd firstSearchHitAt(offset: u64)->u64
    {
        if not .searchHits
        {
            return 0
        }

        let hits  = .searchHits
        var first = 0_u64
        var count = hits.count
        while count
        {
            let step  = count / 2
            let index = first + step
            let match = ref hits[index]
            let last  = match.offset + Math.min(match.length - 1, Swag.U64.Max - match.offset)
            if last < offset
            {
                first = index + 1
                count -= step + 1
            }
            else
            {
                count = step
            }
        }

        return first
    }

    mtd setBytesPerRow(count: u64, auto: bool)
    {
        .autoFitRow = auto
        if not auto
        {
            .bytesPerRow = Math.clamp(count, MinBytesPerRow, MaxBytesPerRow)
        }

        .refreshLayout()
        .ensureCaretVisible(false)
        .sigCaretChanged.call(me)
    }

    // Changes the scalar represented by one visual group without moving the byte-exact caret.
    mtd setGrouping(grouping: Grouping)
    {
        if .grouping == grouping
        {
            return
        }

        .grouping = grouping
        .refreshLayout()
        .sigCaretChanged.call(me)
    }

    mtd stopSelection()
        where ends any Application
    {
        .selecting = false
        .stopTimer(ref .selectionTimer)

        if .mouseCapture() == me
        {
            .releaseMouse()
        }
    }

    // Extends a drag at `local`, scrolling one row immediately and then on a timer while the
    // pointer remains above or below the byte rows.
    mtd updateDragSelection(local: Math.Point)
    {
        .selectionPoint = local
        let client = .clientRect()
        let above  = local.y < .headerHeight()
        let below  = local.y >= client.bottom()

        if above
        {
            .scrollByRows(-1)
        }
        else if below
        {
            .scrollByRows(1)
        }

        var targetPoint = local
        if above
        {
            targetPoint.y = .headerHeight() + 1
        }
        else if below
        {
            targetPoint.y = client.bottom() - 1
        }

        let offset = .offsetAt(targetPoint)
        if offset != Swag.U64.Max
        {
            .moveCaret(offset, true)
        }

        if (above or below) and not .selectionTimer
        {
            .selectionTimer = .addTimer(DragScrollRate)
        }
        else if not above and not below and .selectionTimer
        {
            .stopTimer(ref .selectionTimer)
        }
    }

    mtd setBigEndian(value: bool)
    {
        if .bigEndian == value
        {
            return
        }

        .bigEndian = value
        .invalidate()
        .sigCaretChanged.call(me)
    }

    // Copies at most `CopyLimit` bytes of the selection to the clipboard, spelled as `form` asks.
    //
    // The bound keeps a select-all over a large file a clipboard operation rather than a way to
    // load it.
    mtd copySelection(form: CopyForm)
    {
        if not .doc.fileSize
        {
            return
        }

        let start = .selectionStart()
        let bytes = .doc.read(start, Math.min(.selectionLength(), CopyLimit))
        if bytes.isEmpty()
        {
            return
        }

        switch form
        {
        case .Dump: Clipboard.setString(formatDump(bytes.toSlice(), start, .bytesPerRow, .offsetDigits, .displayGroupSize()))

        case .Bytes: var text: Array!{u8}
            text.reserve(bytes.count * 3)
            for value, index in bytes
            {
                if index
                {
                    text.add(' '_u8)
                }

                appendDigits(ref text, value, 2)
            }

            Clipboard.setString(cast(string, text.toSlice()))

        case .Text: var text: Array!{u8}
            text.reserve(bytes.count)
            for value in bytes
            {
                text.add(isPrintable(value) ? value : '.'_u8)
            }

            Clipboard.setString(cast(string, text.toSlice()))
        }
    }

    // Asks for an offset and moves there, centered so its neighbourhood is readable.
    mtd promptGoToOffset()
        where ends any Surface
    {
        let surface = .surface
        if not surface or not .doc.fileSize
        {
            return
        }

        let current = formatDigits(.caret, .offsetDigits)

        with var options: EditDlgOptions
        {
            .title   = texts().ui_GoTo
            .message = texts().ui_GoToMessage
            .text    = current.toString()
        }

        let dialog = EditDlg.createSingleLine(surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        .sendCommand!{OffsetCommandOptions}(Action.GoTo, {position: dialog.text()})
    }

    // Moves the caret to the offset `text` names, and reports whether `text` names one.
    //
    // The target is centered so its neighbourhood is readable.
    mtd goToTypedOffset(text: string)->bool
    {
        let target = parseFileOffset(text, .caret, .doc.fileSize, .baseAddress, .bookmarkOffset, true)
        if target == Swag.U64.Max
        {
            return false
        }

        .sigGoToOffset.call(me, target)
        .moveCaret(target, false, center: true)
        return true
    }

    mtd showContextMenu(surfacePos: Math.Point)
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        // A copy of the whole of a large file would be the one operation that materializes it, so
        // it is bounded — and the bound is named on the commands it applies to rather than left to
        // be discovered from a clipboard that came back short.
        with let menu = MenuCtrl.createPopup(me, owner: me)
        {
            .addItem(Action.CopyBytes)
            .addItem(Action.CopyText)
            .addItem(Action.CopyDump)
            .addSeparator()
            .addItem(Action.SelectAll)
            .addItem(Action.GoTo)
        }

        discard menu.doModal(surfacePos, .TopLeft, autoDestroy: true)
    }

    // Writes the text of the value that starts at `offset` into `buffer`: two hexadecimal digits for
    // a byte, the scalar the grouping reads otherwise, and `--` for a value the file cuts short.
    //
    // Painting writes every visible value through one reused buffer, so a frame allocates nothing
    // for the bytes it draws.
    mtd writeValueText(buffer: *Array!{u8}, offset: u64)
    {
        buffer.clear()
        if .grouping == .Bytes
        {
            appendDigits(buffer, .doc.byteAt(offset), 2)
            return
        }

        if offset + .valueSize() > .doc.fileSize
        {
            buffer.add('-'_u8)
            buffer.add('-'_u8)
            return
        }

        let text = formatScalar(.grouping, .scalarAt(offset))
        buffer.add(cast([..] const u8, text.toSlice()))
    }

    // Rebuilds the offset and the two text buffers one row is drawn from.
    //
    // A byte the text column cannot show as itself is a faint middle dot, so the readable runs stand
    // out of the column as words.
    mtd buildRow(rowOffset: u64)
    {
        .rowOffsetText.clear()
        .rowTextStrong.clear()
        .rowTextFaint.clear()
        appendDigits(ref .rowOffsetText, rowOffset, .offsetDigits)

        for column in .bytesPerRow
        {
            let offset = rowOffset + column
            if offset >= .doc.fileSize
            {
                break
            }

            let value = .doc.byteAt(offset)
            if isPrintable(value)
            {
                .rowTextStrong.add(value)
                .rowTextFaint.add(' '_u8)
            }
            else
            {
                .rowTextStrong.add(' '_u8)
                .rowTextFaint.add(cast([..] const u8, "·"))
            }
        }
    }

    mtd drawBuffer(painter: *Painter, buffer: *Array!{u8}, x, y: f32, font: *Font, color: Color)
    {
        if buffer.isEmpty()
        {
            return
        }

        painter.drawString(x, y, cast(string, buffer.toSlice()), font, color)
    }

    // Fills the cells of `[first, last]` in both columns, one rounded run per group of eight bytes:
    // the air between two groups stays open, so a selection still shows where the groups part.
    mtd fillRange(painter: *Painter, first, last: u64, originX, y: f32, color: Color)
        where ends painter
    {
        let firstColumn = first % .bytesPerRow
        let lastColumn  = last % .bytesPerRow
        let pad         = CellGap * 0.5
        let top         = y + 1
        let height      = .rowHeight - 2

        var column = .groupStart(firstColumn)
        while column <= lastColumn
        {
            let groupEnd = Math.min((column / DefaultGroupSize + 1) * DefaultGroupSize - 1, lastColumn)
            let left     = originX + .hexCellX(column) - pad
            let right    = originX + .hexCellX(.groupStart(groupEnd)) + .cellWidth() + pad
            painter.fillRoundRect(Math.Rectangle{left, top, right - left, height}, CellCorner, CellCorner, color)
            column = groupEnd + 1
        }

        let textLeft  = originX + .textCellX(firstColumn)
        let textWidth = cast(f32, lastColumn - firstColumn + 1) * .charWidth
        painter.fillRoundRect(Math.Rectangle{textLeft, top, textWidth, height}, CellCorner, CellCorner, color)
    }
}

struct OffsetCommandOptions
{
    #[CommandLine.ArgParams(help: "Position, as the viewer writes it.")]
    position: String

    #[CommandLine.ArgParams(help: "Position of the first byte, from 0.")]
    offset: u64

    #[CommandLine.ArgParams(help: "Number of bytes to highlight.")]
    length: u64

    #[CommandLine.ArgParams(help: "Select the bytes instead of highlighting them.")]
    select: bool
}

impl GridView
{
    mtd runOffsetCommand(arguments: [..] const string)
        where ends any Surface
    {
        if not arguments.count
        {
            .promptGoToOffset()
            return
        }

        if arguments.count == 1 and not Commands.isNamed(#typeof(OffsetCommandOptions), arguments[0])
        {
            discard .goToTypedOffset(arguments[0])
            return
        }

        var options: OffsetCommandOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.position) and
           not parsed.isSet(ref options.offset) and
           not parsed.isSet(ref options.length) and
           not options.select
        {
            discard .goToTypedOffset(options.position)
        }
        else if parsed.isSet(ref options.offset) and
                not parsed.isSet(ref options.position) and
                options.offset < .doc.fileSize
        {
            .sigGoToOffset.call(me, options.offset)
            if options.select
            {
                .selectRange(options.offset, options.length)
            }
            else if options.length
            {
                discard .revealRange(options.offset, options.length)
            }
            else
            {
                .moveCaret(options.offset, false, center: true)
            }

            .setFocus()
        }
    }
}

// Commands shared by the context menu and keyboard.
struct Action {}

impl Action
{
    const CopyBytes = "scope.hex.copyBytes"
    const CopyText  = "scope.hex.copyText"
    const CopyDump  = "scope.hex.copyDump"
    const SelectAll = "scope.hex.selectAll"
    const GoTo      = "scope.hex.goTo"
}

impl IActionUI for Action
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        switch cxt.id
        {
        case Action.CopyBytes, Action.CopyText, Action.CopyDump, Action.SelectAll, Action.GoTo: return true
        }

        return false
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let grid      = assume cast(*GridView, cxt.wnd)
        let bounded   = grid.selectionLength() > CopyLimit
        let selection = grid.hasSelection()
        let limit     = displaySize(CopyLimit)

        switch cxt.id
        {
        case Action.CopyBytes:
            evt.icon          = grid.theme().icon(.Copy)
            evt.updatedFields |= .Icon | .Name | .Shortcut | .Disabled
            evt.name          = bounded ? Format.toString(texts().ui_CopyBytesMax, limit) : texts().ui_CopyBytes
            evt.shortcut      = "Ctrl C"
            evt.disabled      = not selection

        case Action.CopyText:
            evt.icon          = grid.theme().icon(.Copy)
            evt.updatedFields |= .Icon | .Name | .Disabled
            evt.name          = bounded ? Format.toString(texts().ui_CopyTextMax, limit) : texts().ui_CopyText
            evt.disabled      = not selection

        case Action.CopyDump:
            evt.icon          = grid.theme().icon(.Copy)
            evt.updatedFields |= .Icon | .Name | .Disabled
            evt.name          = bounded ? Format.toString(texts().ui_CopyDumpMax, limit) : texts().ui_CopyDump
            evt.disabled      = not selection

        case Action.SelectAll:
            evt.icon          = grid.theme().icon(.SelectAll)
            evt.updatedFields |= .Icon | .Name | .Shortcut | .Disabled
            evt.disabled      = not grid.doc.fileSize
            evt.name          = texts().ui_SelectAll
            evt.shortcut      = "Ctrl A"

        case Action.GoTo:
            evt.icon          = grid.theme().icon(.GoTo)
            evt.updatedFields |= .Icon | .Name | .Shortcut | .Disabled
            evt.disabled      = not grid.doc.fileSize
            evt.name          = texts().ui_GoTo
            evt.shortcut      = "Ctrl G"
            evt.argumentHelp  = "Use position: with the viewer's offset syntax, or offset: with a zero-based byte offset. Add length: to highlight a range and select: to select without a search highlight."
            evt.argumentType  = OffsetCommandOptions
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let grid = assume cast(*GridView, cxt.wnd)
        switch cxt.id
        {
        case Action.CopyBytes: grid.copySelection(.Bytes)
        case Action.CopyText:  grid.copySelection(.Text)
        case Action.CopyDump:  grid.copySelection(.Dump)
        case Action.SelectAll: grid.selectAll()
        case Action.GoTo:      grid.runOffsetCommand(cxt.arguments)
        }

        return true
    }
}

impl IWnd for GridView
{
    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .selectionTimer or not .selecting
        {
            evt.accepted = false
            return
        }

        .updateDragSelection(.selectionPoint)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .windowLoad.claim(evt)
        {
            evt.accepted = false
            return
        }

        var content: WindowContent
        let failure = .windowLoad.finish(ref content)
        if not .doc.verify()
        {
            return
        }

        if not failure.isEmpty()
        {
            .doc.failRead(failure)
            .invalidate()
            return
        }

        // A read the viewport has jumped away from is dropped, and the place it now shows is read.
        let {first, count} = .visibleRange()
        if first < content.start or first + count > content.start + content.bytes.count
        {
            .followViewport()
            if not .windowLoad.started
            {
                .sigBytesArrived.call(me)
            }

            return
        }

        let awaited = not .doc.covers(first, count)
        .doc.adoptWindow(ref content)
        if awaited
        {
            .sigBytesArrived.call(me)
            .invalidate()
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .refreshLayout()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        switch evt.kind
        {
        case .ThemeChanged:    .refreshLayout()
        case .LanguageChanged: .invalidate()
        default: evt.accepted = false
        }
    }

    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        if evt.kind != .Lost or not .selecting
        {
            evt.accepted = false
            return
        }

        .stopSelection()
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopSelection()
        discard .windowLoad.retire()
        .windowLoad.task.wait()
        .doc.close()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let local = .surfaceToLocal(evt.surfacePos)

        switch evt.kind
        {
        case .Wheel where Viewer.isZoomWheel(evt):
            if evt.delta.y > 0
            {
                .adjustFontSize(1)
            }
            else if evt.delta.y < 0
            {
                .adjustFontSize(-1)
            }

        case .Wheel where evt.modifiers.has(.Shift):
            evt.accepted = false

        case .Wheel:
            if evt.delta.y > 0
            {
                .scrollByRows(-cast(s64, WheelRows))
            }
            else if evt.delta.y < 0
            {
                .scrollByRows(cast(s64, WheelRows))
            }

        case .Pressed where evt.button == .Right:
            let offset = .offsetAt(local)
            if offset != Swag.U64.Max and not (offset >= .selectionStart() and offset <= .selectionEnd())
            {
                .moveCaret(offset, false)
            }

            .setFocus()
            .showContextMenu(evt.surfacePos)

        case .Pressed where evt.button == .Left:
            let offset = .offsetAt(local)
            if offset == Swag.U64.Max
            {
                evt.accepted = false
                return
            }

            .setFocus()
            .moveCaret(offset, evt.modifiers.has(.Shift))
            .selecting = true
            .captureMouse()

        case .Move where .selecting:
            .updateDragSelection(local)

        case .Released where .selecting and evt.button == .Left:
            .stopSelection()

        default:
            evt.accepted = false
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        let extend  = evt.modifiers.has(.Shift)
        let control = evt.modifiers.has(.Control)
        let unit    = 1_s64
        let stride  = cast(s64, .bytesPerRow)
        let page    = cast(s64, (.visibleRows() * .bytesPerRow))

        switch evt.key
        {
        case .Left:
            .moveCaretBy(-unit, extend)

        case .Right:
            .moveCaretBy(unit, extend)

        case .Up:
            .moveCaretBy(-stride, extend)

        case .Down:
            .moveCaretBy(stride, extend)

        case .PageUp:
            .moveCaretBy(-page, extend)

        case .PageDown:
            .moveCaretBy(page, extend)

        case .Home:
            if control
            {
                .moveCaret(0, extend)
            }
            else
            {
                .moveCaret(.caret - .caret % .bytesPerRow, extend)
            }

        case .End:
            if control
            {
                .moveCaret(.lastOffset(), extend)
            }
            else
            {
                .moveCaret(Math.min(.caret - .caret % .bytesPerRow + .bytesPerRow - 1, .lastOffset()), extend)
            }

        case .C where control:
            .sendCommandEvent(Action.CopyBytes)

        case .A where control:
            .sendCommandEvent(Action.SelectAll)

        case .G where control:
            .sendCommandEvent(Action.GoTo)

        // The size answers the zoom chord of every other viewer, Ctrl alone.
        case .Add, .OemPlus where evt.modifiers == .Control:
            .adjustFontSize(1)

        case .Subtract, .OemMinus where evt.modifiers == .Control:
            .adjustFontSize(-1)

        case .D0 where evt.modifiers == .Control:
            .resetFontSize()

        default:
            evt.accepted = false
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let font    = .font().regular
        if not font or .rowHeight <= 0
        {
            return
        }

        let colors  = .themeColors()
        let client  = .clientRect()
        let originX = -.scrollPos.x

        if .doc.readFailed
        {
            return
        }

        if .doc.changed
        {
            painter.drawString(originX + ViewInset, client.y + TopAir, texts().ui_FileChanged, font, colors.label_TextLight)
            return
        }

        if not .doc.fileSize
        {
            painter.drawString(originX + ViewInset, client.y + TopAir, texts().ui_Empty, font, colors.label_TextLight)
            return
        }

        // Ink of a byte that carries a value, and of one that does not. Zero bytes keep their
        // place and lose their weight, which is what makes padding, alignment and unwritten
        // regions readable as shapes instead of as a wall of digits.
        let strongInk   = colors.text
        let faintInk    = Color.lerp(colors.view_Bk, colors.label_Text, 0.34)
        let offsetInk   = colors.faintText
        let letterInk   = colors.softText
        let selectBk    = .hasFocus() ? colors.selection : Color.lerp(colors.view_Bk, colors.selection, 0.6)
        let searchHitBk = Color.lerp(colors.view_Bk, colors.searchMatch_Border, 0.12)
        let matchBk     = colors.searchMatch_Bk
        let caretBk     = colors.signature
        let caretInk    = colors.onSignature

        painter.setParams(.Antialiased)

        let visible = .visibleRows()

        let selectFirst = .selectionStart()
        let selectLast  = .selectionEnd()
        let matchLast   = .matchLength ? .matchStart + .matchLength - 1 : 0

        // A match the selection covers is shown by the selection alone: the Voltage wash under the
        // Arc ground would mix into a third colour.
        let showMatch = .matchLength and not (.hasSelection() and selectFirst <= .matchStart and selectLast >= matchLast)

        for row in visible
        {
            let rowOffset = (.topRow + row) * .bytesPerRow
            if rowOffset >= .doc.fileSize
            {
                break
            }

            let rowLast = Math.min(rowOffset + .bytesPerRow - 1, .lastOffset())
            let y       = .rowTop(.topRow + row)
            let textTop = font.opticalLineTop(y + .rowHeight * 0.5)

            let hits     = .searchHits
            var hitIndex = .firstSearchHitAt(rowOffset)
            while hits and hitIndex < hits.count and hits[hitIndex].offset <= rowLast
            {
                let hit     = ref hits[hitIndex]
                let hitLast = hit.offset + Math.min(hit.length - 1, Swag.U64.Max - hit.offset)
                .fillRange(painter, Math.max(hit.offset, rowOffset), Math.min(hitLast, rowLast), originX, y, searchHitBk)
                hitIndex += 1
            }

            if showMatch and .matchStart <= rowLast and matchLast >= rowOffset
            {
                .fillRange(painter, Math.max(.matchStart, rowOffset), Math.min(matchLast, rowLast), originX, y, matchBk)
            }

            if .hasSelection() and selectFirst <= rowLast and selectLast >= rowOffset
            {
                .fillRange(painter, Math.max(selectFirst, rowOffset), Math.min(selectLast, rowLast), originX, y, selectBk)
            }

            .buildRow(rowOffset)
            .drawBuffer(painter, ref .rowOffsetText, originX + ViewInset, textTop, font, offsetInk)

            // A row still being read keeps its address and leaves its bytes blank: a zero would read
            // as the content of the file.
            if not .doc.covers(rowOffset, rowLast - rowOffset + 1)
            {
                continue
            }

            // One cell per value, each at its own place in the row.
            let size   = .valueSize()
            var column = 0_u64
            while column <= rowLast - rowOffset
            {
                let offset   = rowOffset + column
                let complete = offset + size <= .doc.fileSize
                let zero     = .grouping == .Bytes ? .doc.byteAt(offset) == 0 : (complete and .scalarAt(offset) == 0)
                .writeValueText(ref .cellText, offset)
                .drawBuffer(painter, ref .cellText, originX + .hexCellX(column), textTop, font, zero ? faintInk : strongInk)
                column += size
            }

            .drawBuffer(painter, ref .rowTextStrong, originX + .textColumnLeft(), textTop, font, letterInk)
            .drawBuffer(painter, ref .rowTextFaint, originX + .textColumnLeft(), textTop, font, offsetInk)

            // The caret is the one Voltage mark of the grid: its value in the bytes, its character
            // in the text, so one glance says both which byte and which letter it stands on.
            if .caret >= rowOffset and .caret <= rowLast
            {
                let valueOffset = .groupStart(.caret)
                let valueX      = originX + .hexCellX(valueOffset % .bytesPerRow)
                painter.fillRoundRect(Math.Rectangle{valueX - 3, y + 1, .cellWidth() + 6, .rowHeight - 2}, CellCorner, CellCorner, caretBk)
                .writeValueText(ref .cellText, valueOffset)
                .drawBuffer(painter, ref .cellText, valueX, textTop, font, caretInk)

                let value = .doc.byteAt(.caret)
                let textX = originX + .textCellX(.caret % .bytesPerRow)
                painter.fillRoundRect(Math.Rectangle{textX, y + 1, .charWidth, .rowHeight - 2}, 2, 2, caretBk)
                .cellText.clear()
                if isPrintable(value)
                {
                    .cellText.add(value)
                }
                else
                {
                    .cellText.add(cast([..] const u8, "·"))
                }

                .drawBuffer(painter, ref .cellText, textX, textTop, font, caretInk)
            }
        }
    }
}

impl GridView
{
    // Creates an empty grid inside a scroll frame.
    func create(parent: *Wnd)->*GridView
        where ends parent
    {
        let scroll = Wnd.create!{ScrollWnd}(parent, "", {})
        scroll.dockStyle = .Center

        with let result = scroll.createView!{GridView}()
        {
            .scroll = scroll
            .backgroundStyle = .View
            .registerAction!{Action}()
            .registerKeyShortcut(.Control, .C, Action.CopyBytes)
            .registerKeyShortcut(.Control, .A, Action.SelectAll)
            .registerKeyShortcut(.Control, .G, Action.GoTo)
            .focusPolicy = .Tab
            .wndFlags    |= .NoScroll | .NoFocusRing | .ClipChildren
            .cursor      = Cursor.from(.IBeam)
            .fontSize    = .themeMetrics().defaultFixedFontSize
            .style.setFont(.theme().createDefaultFontFs(.fontSize), .Regular)
        }

        scroll.sigScrollPositionChanged += func|view = result|(_, _, newPosition) { view.adoptScrollPosition(newPosition.y) }

        result.refreshLayout()
        return result
    }

    // Publishes a document opened outside the GUI thread.
    mtd exchangeDocument(document: *Document)
        where .doc.stream keeps document
        where document.stream keeps me
    {
        swap(ref .doc, document)
        .caret  = 0
        .anchor = 0
        .selectionActive = false
        .refreshLayout()
        .invalidate()
    }
}
