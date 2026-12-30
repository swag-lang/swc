#global public

using Core

// Configures sizing policies applied by a grid layout.
#[Swag.EnumFlags]
enum GridLayoutFlags
{
    None = 0              // Uses the configured track definitions and keeps the control size.
    FitToContent          // Resizes the control to the laid-out content bounds.
    EqualColumnWidths     // Divides the available width equally between all columns.
    EqualRowHeights       // Divides the available height equally between all rows.
}

// Selects how a grid row or column obtains its size.
enum GridTrackKind
{
    Fixed        // Uses the configured pixel value.
    Content      // Uses the largest preferred size of non-spanning content.
    Fraction     // Receives a weighted fraction of remaining space.
}

// Defines one row or column of a [[Gui.GridLayoutCtrl]].
struct GridTrack
{
    public
    {
        kind         = GridTrackKind.Fixed     // Sizing policy.
        value:   f32 = 100     // Pixel size for `Fixed`, or weight for `Fraction`.
        minimum: f32           // Minimum track size in logical pixels.
        maximum: f32           // Maximum track size, or zero for no upper bound.
    }
}

// Arranges child windows in configurable rows, columns, and spanning cells.
struct GridLayoutCtrl
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        flags = GridLayoutFlags.None     // Active grid sizing options.
        numColumns:        s32           // Number of columns.
        numRows:           s32           // Number of rows.
        horizontalSpacing: f32 = 5       // Gap between adjacent columns.
        verticalSpacing:   f32 = 5       // Gap between adjacent rows.
    }

    layout:       Array!{maybe *Wnd}     // Window assigned to each cell.
    columnTracks: Array!{GridTrack}      // Column definitions.
    rowTracks:    Array!{GridTrack}      // Row definitions.
}

impl IWnd for GridLayoutCtrl
{
    mtd impl onLayout()
    {
        .computeLayout()
    }

    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        .computeLayout()
        .wnd.IWnd.onResizeEvent(evt)
    }
}

private impl GridLayoutCtrl
{
    mtd ensureStorage()
    {
        Swag.assert(.numColumns > 0 and .numRows > 0)

        let cols  = cast(u64, .numColumns)
        let rows  = cast(u64, .numRows)
        let cells = cols * rows

        if .layout.count != cells
        {
            .layout.resize(cells)
        }

        while .columnTracks.count < cols
        {
            .columnTracks.add({kind: GridTrackKind.Fixed, value: 100})
        }

        while .rowTracks.count < rows
        {
            .rowTracks.add({kind: GridTrackKind.Fixed, value: 30})
        }

        if .columnTracks.count > cols
        {
            .columnTracks.resize(cols)
        }

        if .rowTracks.count > rows
        {
            .rowTracks.resize(rows)
        }
    }

    // Empties the cells of the windows that left the grid, which can be destroyed.
    mtd forgetRemovedChildren()
    {
        for idx in .layout.count
        {
            if let child = .layout[idx] where not .children.contains(child)
            {
                .layout[idx] = null
            }
        }
    }

    mtd trackMax(track: GridTrack)->f32 => track.maximum > 0 ? track.maximum : Swag.F32.Max

    mtd computeTrackSize(track: GridTrack, content: f32)->f32
    {
        var result: #returntype
        switch track.kind
        {
        case .Fixed:    result = track.value
        case .Content:  result = content
        case .Fraction: result = track.minimum
        }

        result = Math.max(result, track.minimum)
        result = Math.min(result, .trackMax(track))
        return result
    }

    mtd spanH(col, row: s32, child: *Wnd)->s32
    {
        var result: #returntype = 0
        var idx = col + (row * .numColumns)
        var c   = col
        while c < .numColumns
        {
            if .layout[idx] != child
            {
                break
            }

            result += 1
            c      += 1
            idx    += 1
        }

        return result
    }

    mtd spanV(col, row: s32, child: *Wnd)->s32
    {
        var result: #returntype = 0
        var idx = col + (row * .numColumns)
        var r   = row
        while r < .numRows
        {
            if .layout[idx] != child
            {
                break
            }

            result += 1
            r      += 1
            idx    += .numColumns
        }

        return result
    }

    mtd computeContentSizes(columns: bool)->Array!{f32}
    {
        var result: #returntype
        let count = columns ? .numColumns : .numRows
        for _ in count
        {
            result.add(0)
        }

        var done: Array!{maybe *Wnd}
        let client = .paddedClientRect()
        for row in .numRows
        {
            for col in .numColumns
            {
                let idx   = col + (row * .numColumns)
                let child = .layout[idx]
                if not child
                {
                    continue
                }

                if done.contains(child)
                {
                    continue
                }

                if not child.isLocallyVisible()
                {
                    continue
                }

                done.add(child)

                let sh     = .spanH(col, row, child)
                let sv     = .spanV(col, row, child)
                let hint   = child.measure(Math.Point{client.width, client.height})
                let margin = child.layoutMargin()
                if columns
                {
                    if sh == 1
                    {
                        result[col] = Math.max(result[col], hint.preferred.x + margin.x + margin.z)
                    }
                }
                else
                {
                    if sv == 1
                    {
                        result[row] = Math.max(result[row], hint.preferred.y + margin.y + margin.w)
                    }
                }
            }
        }

        return result
    }

    mtd computeTrackSizes(tracks: [..] const GridTrack, content: [..] const f32, available: f32, spacing: f32, forceEqual: bool)->Array!{f32}
    {
        var result: #returntype
        let count = tracks.count
        if not count
        {
            return result
        }

        let spacingTotal = cast(f32, (count - 1)) * spacing
        if forceEqual
        {
            let size = Math.max(available - spacingTotal, 0) / cast(f32, count)
            for _ in count
            {
                result.add(size)
            }

            return result
        }

        var total  = spacingTotal
        var weight = 0_f32
        for i in count
        {
            let size = .computeTrackSize(tracks[i], content[i])
            result.add(size)
            total += size
            if tracks[i].kind == GridTrackKind.Fraction
            {
                var trackWeight = 1_f32
                if tracks[i].value > 0
                {
                    trackWeight = tracks[i].value
                }

                weight += trackWeight
            }
        }

        let extra = available - total
        if extra > 0 and weight > 0
        {
            var remaining = extra
            while remaining > 0.001
            {
                var activeWeight = 0_f32
                for i in count
                {
                    if tracks[i].kind == GridTrackKind.Fraction and result[i] < .trackMax(tracks[i])
                    {
                        activeWeight += tracks[i].value > 0 ? tracks[i].value : 1
                    }
                }

                if activeWeight <= 0
                {
                    break
                }

                var distributed = 0_f32
                for i in count
                {
                    if tracks[i].kind != GridTrackKind.Fraction or result[i] >= .trackMax(tracks[i])
                    {
                        continue
                    }

                    let w      = tracks[i].value > 0 ? tracks[i].value : 1
                    let share  = remaining * w / activeWeight
                    let actual = Math.min(share, .trackMax(tracks[i]) - result[i])
                    result[i]   += actual
                    distributed += actual
                }

                if distributed <= 0.001
                {
                    break
                }

                remaining -= distributed
            }
        }
        else if extra < 0
        {
            var shrinkPool = 0_f32
            for i in count
            {
                shrinkPool += Math.max(result[i] - tracks[i].minimum, 0)
            }

            if shrinkPool > 0
            {
                let shortage = -extra
                for i in count
                {
                    let shrink = Math.max(result[i] - tracks[i].minimum, 0)
                    result[i] -= shortage * shrink / shrinkPool
                    result[i] = Math.max(result[i], tracks[i].minimum)
                }
            }
        }

        return result
    }

    mtd trackOffset(sizes: [..] const f32, idx: s32, spacing: f32)->f32
    {
        var result: #returntype
        for i in idx
        {
            result += sizes[i]
            result += spacing
        }

        return result
    }

    mtd trackSpanSize(sizes: [..] const f32, idx, span: s32, spacing: f32)->f32
    {
        var result: #returntype
        for i in span
        {
            if i
            {
                result += spacing
            }

            result += sizes[idx + i]
        }

        return result
    }
}

impl GridLayoutCtrl
{
    // Creates an empty grid with `numColumns` columns and `numRows` rows.
    func create(parent: *Wnd, numColumns, numRows: s32, position: Math.Rectangle = {})->*GridLayoutCtrl
        where ends parent.children
    {
        Swag.assert(numColumns > 0 and numRows > 0)

        let res = Wnd.create!{GridLayoutCtrl}(parent, position)
        res.numColumns = numColumns
        res.numRows    = numRows
        res.ensureStorage()

        return res
    }

    // Recomputes track sizes and arranges every assigned child.
    mtd computeLayout()
        where ends .columnTracks
        where ends .layout
        where ends .rowTracks
    {
        if .children.isEmpty()
        {
            return
        }

        .ensureStorage()
        .forgetRemovedChildren()

        let client     = .paddedClientRect()
        let colContent = .computeContentSizes(true)
        let rowContent = .computeContentSizes(false)
        let colWidths  = .computeTrackSizes(.columnTracks.toSlice(), colContent.toSlice(), client.width, .horizontalSpacing, .flags.has(.EqualColumnWidths))
        let rowHeights = .computeTrackSizes(.rowTracks.toSlice(), rowContent.toSlice(), client.height, .verticalSpacing, .flags.has(.EqualRowHeights))

        var done: Array!{maybe *Wnd}
        var maxW, maxH = 0_f32
        for row in .numRows
        {
            for col in .numColumns
            {
                let idx   = col + (row * .numColumns)
                let child = .layout[idx]
                if not child
                {
                    continue
                }

                if done.contains(child)
                {
                    continue
                }

                if not child.isLocallyVisible()
                {
                    continue
                }

                done.add(child)
                let sh = .spanH(col, row, child)
                let sv = .spanV(col, row, child)

                var rect = Math.Rectangle{
                    client.x + .trackOffset(colWidths.toSlice(), col, .horizontalSpacing),
                    client.y + .trackOffset(rowHeights.toSlice(), row, .verticalSpacing),
                    .trackSpanSize(colWidths.toSlice(), col, sh, .horizontalSpacing),
                    .trackSpanSize(rowHeights.toSlice(), row, sv, .verticalSpacing)}

                rect.applyPadding(child.layoutMargin())
                child.arrange(rect)
                maxW = Math.max(maxW, rect.right() + .padding.z)
                maxH = Math.max(maxH, rect.bottom() + .padding.w)
            }
        }

        if .flags.has(.FitToContent)
        {
            .position.width  = maxW
            .position.height = maxH
            .preferredSize   = Math.Point{maxW, maxH}
        }
    }

    // Sets one column to a fixed pixel size.
    mtd setColumnSize(column: s32, size: f32)
        where ends .columnTracks
        where ends .layout
        where ends .rowTracks
    {
        .ensureStorage()
        Swag.assert(column >= 0 and column < .numColumns)
        .setColumnTrack(column, GridTrackKind.Fixed, size)
    }

    // Sets one row to a fixed pixel size.
    mtd setRowSize(row: s32, size: f32)
        where ends .columnTracks
        where ends .layout
        where ends .rowTracks
    {
        .ensureStorage()
        Swag.assert(row >= 0 and row < .numRows)
        .setRowTrack(row, GridTrackKind.Fixed, size)
    }

    // Configures the sizing policy of `column`.
    //
    // `value` is the size in logical pixels for [[Gui.GridTrackKind.Fixed]] and the weight for
    // [[Gui.GridTrackKind.Fraction]]. A `maximum` of zero leaves the track unbounded.
    mtd setColumnTrack(column: s32, kind: GridTrackKind, value: f32 = 1, minimum: f32 = 0, maximum: f32 = 0)
        where ends .columnTracks
        where ends .layout
        where ends .rowTracks
    {
        .ensureStorage()
        Swag.assert(column >= 0 and column < .numColumns)
        Swag.assert(minimum >= 0 and (maximum == 0 or maximum >= minimum))
        .columnTracks[column] = {kind: kind, value: value, minimum: minimum, maximum: maximum}
        .invalidateLayout()
    }

    // Configures the sizing policy of `row`, with the same parameters as [[Gui.GridLayoutCtrl.setColumnTrack]].
    mtd setRowTrack(row: s32, kind: GridTrackKind, value: f32 = 1, minimum: f32 = 0, maximum: f32 = 0)
        where ends .columnTracks
        where ends .layout
        where ends .rowTracks
    {
        .ensureStorage()
        Swag.assert(row >= 0 and row < .numRows)
        Swag.assert(minimum >= 0 and (maximum == 0 or maximum >= minimum))
        .rowTracks[row] = {kind: kind, value: value, minimum: minimum, maximum: maximum}
        .invalidateLayout()
    }

    // Assigns `child` to a cell and optional column/row span.
    //
    // Reassigning a child moves it from its previous cells. Overlap with another assigned
    // child is rejected.
    mtd setCell(child: *Wnd, column, row: s32, columnSpan: s32 = 1, rowSpan: s32 = 1)
        where .layout keeps child
        where ends .columnTracks
        where ends .layout
        where ends .rowTracks
    {
        .ensureStorage()
        Swag.assert(child.parent == me)
        Swag.assert(column >= 0 and row >= 0)
        Swag.assert(column + columnSpan <= .numColumns and row + rowSpan <= .numRows)
        Swag.assert(columnSpan > 0 and rowSpan > 0)

        for idx in .layout.count
        {
            if .layout[idx] == child
            {
                .layout[idx] = null
            }
        }

        for i in columnSpan
        {
            var x = column + (row * .numColumns)
            x += i
            for j in rowSpan
            {
                let x1 = x + (j * .numColumns)
                Swag.assert(not .layout[x1], "grid cell is already assigned")
                .layout[x1] = child
            }
        }

        .invalidateLayout()
    }
}
