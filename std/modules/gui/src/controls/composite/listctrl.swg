#global public

using Core, Pixel, Swag

// Selects how rows can be selected in a list control.
enum ListSelectionMode
{
    None       // Disables row selection.
    Single     // Keeps at most one row selected.
    Multi      // Allows multiple selected rows.
}

// Configures list presentation, pointer and keyboard behavior.
#[Swag.EnumFlags]
enum ListFlags
{
    None = 0                // Uses the default list presentation and selection behavior.
    HideSelection           // Hides selection while the list does not have focus.
    AlternateLines          // Alternates row background colors.
    HorizontalLines         // Draws horizontal row separators.
    VerticalLines           // Draws vertical column separators.
    ReserveExpandMargin     // Reserves an expansion margin even when no row can expand.
    PreserveSelectionOnEmptyClick     // Keeps selection when empty space is clicked.
    HotTrack                // Highlights the row under the pointer.
    Ellipsis                // Ends overflowing cell text with an ellipsis.
    StretchFirstColumn      // Gives the first column whatever width the other columns leave, until the user resizes one.

    // Makes Left and Right walk the branches of a hierarchy as well as fold them.
    //
    // Left collapses an open branch and otherwise moves to the parent row. Right expands a closed
    // branch and otherwise moves to its first child row, once there is one. Neither key is read
    // while Control or Alt is held. A virtual list keeps no parent row, so there the keys only fold.
    BranchKeys

    // Makes typed text move to the next visible row whose first cell starts with it.
    //
    // Letters typed in quick succession add up to one prefix, and a pause starts another. The
    // search ignores case, starts after the focused row, wraps around, and skips separators and
    // section headings. Repeating one letter walks through the rows it starts. A space belongs to
    // the prefix only while one is being typed.
    //
    // The list then claims the letter and digit keys, so they no longer reach the shortcuts of the
    // windows around it unless Control or Alt is held. Accepting a key in
    // [[Gui.ListCtrl.sigKeyPressed]] does not stop the text it types. A virtual list ignores this option.
    TypeAhead

    // Keeps the selection where it is while the keyboard moves through the rows.
    //
    // The focused row then shows the focus ring. Collapsing a branch around the focused row moves
    // the focus to that branch and leaves the selection alone too. Shift still extends the
    // selection in a [[Gui.ListSelectionMode.Multi]] list.
    DetachedFocus
}

// How long typed letters keep adding up to one prefix, in milliseconds.
internal const TypeAheadDelay = 1000_u64

// Says where a drop hovering a list would land.
//
// A drop between two rows and a drop onto one row are different answers, and a list showing the
// gesture has to be able to draw both: an insertion is a rule in the gap, and a drop the row
// itself takes is the row outlined. See [[Gui.ListCtrl.dropMarkAt]].
enum ListDropMark
{
    None       // Nothing is being dragged over the list.
    Before     // The gap above the row, where an insertion would go.
    After      // The gap below the row.
    On         // The row itself, for a payload the row takes.
}

// Says whether a section of a [[Gui.ListCtrl]] shows its rows.
//
// The section of a heading is the root rows after it, up to the next heading.
enum ListSectionFold
{
    Fixed      // The section always shows its rows, and its heading does nothing.
    Open       // The section shows its rows, and its heading offers to fold them.
    Folded     // The section hides its rows, and its heading offers to show them.
}

// Weight of the rule and of the outline a drop mark is drawn with, in logical units.
private const DropMarkThickness = 2.0_f32

// How far the cap at each end of an insertion rule reaches above and below it.
private const DropMarkCapReach = 3.0_f32

// Stores one cell in a [[Gui.ListLine]].
struct ListItem
{
    public
    {
        using item: Item       // Embedded label, icon, identifier, and user data.
        sortKey:    String     // Optional key used instead of the displayed label when sorting.
        colorBk:    Color      // Cell background override, or transparent for the list color.
        colorFg:    Color      // Cell foreground override, or transparent for the list color.
        column:     u32        // Zero-based column index.
        horzAlign = StringHorzAlignment.Left     // Cell content alignment.
        mono:       bool       // Whether the cell is a measure — a date, a size — set in the fixed-width face.
        markCell:   bool       // Whether `colorBk` also covers the ground of a selected row, as a cell cursor does.

        keys: bool     // Whether the cell is a keyboard shortcut, drawn as key caps.

        matchStart: u32     // Byte offset of the first highlighted label byte.
        matchCount: u32     // Number of label bytes to highlight; zero means none.
    }
}

// Stores one row and its optional child rows in a [[Gui.ListCtrl]].
struct ListLine
{
    public
    {
        colorBk:         Color           // Row background override, or transparent for the list color.
        colorFg:         Color           // Row foreground override, or transparent for the list color.
        userData0:       maybe *void     // First application-defined pointer payload.
        userData1:       maybe *void     // Second application-defined pointer payload.
        userData2:       maybe *void     // Third application-defined pointer payload.
        userData3:       maybe *void     // Fourth application-defined pointer payload.
        leftTextMargin:  f32             // Additional leading margin for this row.
        forceExpandMark: bool            // Whether to show an expansion mark without child rows.
        canCheck:        bool            // Whether the row exposes a check box.
        separator:       bool            // Whether the row is a non-selectable separator.
        iconMargin:      bool            // Whether to reserve icon space when the first cell has no icon.

        lines:    ArrayPtr!{ListLine}     // Direct child rows.
        items:    ArrayPtr!{ListItem}     // Cells indexed by their `column` field.
        #[Swag.View]
        parent:   maybe *ListLine         // Parent row, or null for a root row.
        index:    u32                     // Stable row identity assigned by the owning list.
        level:    u32                     // Zero-based hierarchy depth.
        expanded: bool                    // Whether direct child rows are visible.

        // Whether the section below this heading shows its rows. The rows follow a change at the
        // next [[Gui.ListCtrl.updateRootLines]]; a row that is not a heading ignores it.
        sectionFold = ListSectionFold.Fixed
    }

    private sectionHeading: bool
}

// Names the run of virtual rows that starts at one row. See [[Gui.ListCtrl.setVirtualSections]].
struct ListSection
{
    public
    {
        firstRow: u32        // First row of the run, which goes on until the next section.
        title:    String     // Words of the label standing above it.
    }
}

// Displays selectable flat, multi-column, hierarchical, or virtual rows.
struct ListCtrl
{
    public
    {
        using frameWnd: FrameWnd     // Embedded frame behavior and presentation.

        readonly
        {
            horizontalExtent: f32            // Explicit content width, or zero to derive it from the view or header.
            fixedLineHeight:  f32            // Fixed row height, or zero to derive it from the font.
            indentWidth:      f32 = 22       // Width added for each hierarchy level.
            iconSize:         f32 = 16       // Square row-icon size; zero opts into each descriptor's own size.
            iconMarginFirstCol    = true     // Whether the first column reserves icon space.
            listFlags             = ListFlags.None     // Active presentation and pointer options.
            selectionMode         = ListSelectionMode.Single     // Active row-selection policy.
            leftTextMargin:   f32            // Leading text margin shared by all rows.
            virtualCount:     u32            // Number of rows supplied by `onFillVirtualLine`.
            isVirtual:        bool           // Whether row data is supplied on demand.

            late
            {
                #[Swag.View]
                scrollWnd: *ScrollWnd     // Scrolling container.
                #[Swag.View]
                listView:  *ListView      // Row-rendering and input view.
                #[Swag.View]
                header:    *Header        // Column header, available for multi-column lists.
            }
        }

        sigSelectionChanged:  SigArray!{func||(*Wnd)}                 // Emitted after the selected row set changes.
        sigCheckedChanged:    SigArray!{func||(*Wnd)}                 // Emitted after the checked row set changes.
        sigRightClicked:      SigArray!{func||(*Wnd, Math.Point)}     // Emitted for a right click, with the local position.
        sigLeftDoubleClicked: SigArray!{func||(*Wnd, Math.Point)}     // Emitted for a left double click, with the local position.
        // Emitted after a row expands or collapses. A virtual list owns no child row: it passes the
        // transient row, whose `index` is the row clicked, and its source answers with other rows.
        sigExpanded:  SigArray!{func||(*Wnd, *ListLine)}
        sigCollapsed: SigArray!{func||(*Wnd, *ListLine)}

        // Emitted when the reader presses a section heading whose [[Gui.ListLine.sectionFold]] is not
        // `Fixed`. The list folds nothing itself: the receiver changes the state and lays out the roots.
        sigSectionPressed: SigArray!{func||(*Wnd, *ListLine)}
        sigKeyPressed:     SigArray!{func||(*Wnd, *KeyEvent)}     // Emitted for a key press before the list reads it; accept the event to claim the key.
        onFillVirtualLine: maybe func(*ListCtrl, maybe *ListLine, u32)     // Fills a transient row before a virtual row is painted.
        compareLines:      maybe func(maybe *ListLine, maybe *ListLine, u32, bool)->s32     // Compares two rows for custom sorting.
    }

    toFreeLines:      ArrayPtr!{ListLine}         // Owns every allocated root row.
    lines:            Array!{maybe *ListLine}     // Visible rows in display order.
    idxLineToIdxList: HashTable!{u32, u32}        // Maps stable row identities to visible indexes.
    selModel:         SelModel                    // Selected stable row identities.
    checkModel:       SelModel                    // Checked stable row identities.
    nextLineIndex:    u32                         // Identity assigned to the next created row.
    #[Swag.View]
    turningLine:      maybe *ListLine             // Row whose disclosure mark is turning, if any.
    turn:             f32                         // Quarter turn of that mark, from right (0) to down (1).
    emptyText:        String                      // Sentence shown, faint, in a list with no row.
    sections:         Array!{ListSection}         // Labels of the virtual rows, in ascending row order.
    columnsChosen:    bool                        // Whether the user resized a column, which ends the stretching of the first.

    // The ground of the row under the pointer comes in, and the one of the row it left goes out,
    // over a quick beat, so a pointer crossing the list leaves no flicker behind it.
    hotPresence:  f32
    leftIndex = Swag.U32.Max
    leftPresence: f32

    public readonly
    {
        // Where the keyboard and the mouse currently are in the list. The list moves them as it
        // handles events; move the focus with [[Gui.ListCtrl.setFocusedIndex]].
        focusIndex = Swag.U32.Max     // Row the keyboard focus is on.
        hotIndex   = Swag.U32.Max     // Row under the mouse.

        // Where a drop hovering the list would land. The list never sets these itself: a window
        // showing a drag decides what it accepts, and says so with [[Gui.ListCtrl.setDropMark]].
        dropMarkIndex = Swag.U32.Max          // Row the mark is drawn against.
        dropMark      = ListDropMark.None     // What the mark says about that row.
    }
}

// Hosts the scrollable, painted row viewport of a [[Gui.ListCtrl]].
struct ListView
{
    public
    {
        using wnd: Wnd           // Embedded window behavior and presentation.
        #[Swag.View]
        late list: *ListCtrl     // List control whose rows this view paints.
    }

    // Set when a press was consumed by something else, so the matching release is ignored.
    discardMouseRelease: bool
    keyRangeAnchor = Swag.U32.Max

    typed:   String     // Prefix typed so far under [[Gui.ListFlags.TypeAhead]].
    typedAt: u64        // Monotonic milliseconds of its last character.

    // How long the prefix waits for its next letter. A test widens it, so that a stalled
    // machine does not split the word it types.
    typeAheadDelay: u64 = TypeAheadDelay
}

impl ListLine
{
    // Returns whether this row is an ancestor of `other`.
    mtd isParentOf(other: *ListLine)->bool
    {
        var l = other.parent
        while l and l != me
        {
            l = l.parent
        }

        return l != null
    }

    // Returns whether the row shows an expansion mark: it has child rows or forces the mark.
    #[Swag.Inline]
    mtd canExpand()->bool => not .sectionHeading and (.forceExpandMark or not .lines.isEmpty())

    private mtd const acceptsSelection()->bool => not .separator and not .sectionHeading

    // Returns the cell assigned to `column`.
    mtd itemAt(column: u32)->*ListItem
    {
        Swag.assert(column < .items.count)
        for itemIt in .items
        {
            let item = unwrap itemIt
            if item.column == column
            {
                return item
            }
        }

        unreachable
    }

    // Sets the label and icon of the cell in `column`, creating the cell when absent, and returns it.
    #[Swag.Discardable]
    mtd setItem(column: u32, name: string, icon: Icon = {})->*ListItem
        where .items keeps icon
        where ends .items
        where result from .items
        where result keeps .items
        where result keeps icon
    {
        for itemIt in .items
        {
            let item = unwrap itemIt
            if item.column == column
            {
                item.name = name
                item.icon = icon
                return item
            }
        }

        let item = .items.allocate()
        item.column = column
        item.name   = name
        item.icon   = icon
        .items.add(item)
        return item
    }
}

impl IWnd for ListView
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .list != null
        {
            .list.computeLayout()
        }
    }

    // Reads the keys that move through the lines, and declines every other one.
    //
    // What the list does not use belongs to the surface: Escape backs out of the box the list sits
    // in and Tab leaves the list. Marking every key handled — which an empty list did too — made a
    // file box unanswerable from the keyboard, since that is the control it opens the keyboard on.
    //
    // [[Gui.ListCtrl.sigKeyPressed]] is offered the key first and claims it by accepting the
    // event, so a browsing gesture answering Enter is not also read here as a row folding.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind == .Character
        {
            evt.accepted = .typeCharacter(evt)
            return
        }

        if evt.kind != .Pressed
        {
            return
        }

        if endsTyping(evt.key)
        {
            .typed.clear()
        }

        .list.sigKeyPressed.call(.list, evt)
        if evt.accepted
        {
            return
        }

        let lineCount = .list.lineCount()
        if not lineCount
        {
            return
        }

        if .claimsTypedKey(evt)
        {
            evt.accepted = true
            return
        }

        var focusLine: maybe *ListLine
        if .list.focusIndex < .list.lines.count
        {
            focusLine = .list.lines[.list.focusIndex]
        }

        var transient: ListLine
        if .list.fillExpandable(.list.focusIndex, ref transient)
        {
            focusLine = ref transient
        }

        let shift = evt.modifiers.has(.Shift)
        let ctrl  = evt.modifiers.has(.Control)

        if .list.focusIndex == Swag.U32.Max and evt.key != .Down
        {
            return
        }

        let branchKeys = .list.listFlags.has(.BranchKeys)
        var selChanged = false
        var endSelIdx: u32

        switch evt.key
        {
        case .Space where focusLine:
            evt.accepted = true
            if focusLine!.canCheck
            {
                var changed = false
                for l in .list.selModel
                {
                    let res = .list.idxLineToIdxList.tryFind(l)
                    if not res
                    {
                        continue
                    }

                    let idx = res.value
                    if not .list.lines[idx]!.canCheck
                    {
                        continue
                    }

                    let checked = not .list.checkModel.isSelected(l)
                    .list.checkModel.setSelected(l, checked)
                    changed = true
                }

                if changed
                {
                    .list.sigCheckedChanged.call(.list)
                    .invalidate()
                }
            }
            else
            {
                .list.toggleExpand(focusLine)
            }

        case .Enter where focusLine:
            evt.accepted = true
            if focusLine!.canCheck
            {
                var changed = false
                for l in .list.selModel
                {
                    let res = .list.idxLineToIdxList.tryFind(l)
                    if not res
                    {
                        continue
                    }

                    let idx = res.value
                    if not .list.lines[idx]!.canCheck
                    {
                        continue
                    }

                    if not .list.checkModel.isSelected(l)
                    {
                        .list.checkModel.select(l)
                        changed = true
                    }
                }

                if changed
                {
                    .list.sigCheckedChanged.call(.list)
                    .invalidate()
                }
            }
            else
            {
                .list.toggleExpand(focusLine)
            }

        case .A where ctrl and .list.selectionMode != .Single:
            .keyRangeAnchor  = Swag.U32.Max
            .list.focusIndex = .list.skipSectionHeadings(0, forward: true)
            .list.selModel.clear()
            .list.selectLines(0, lineCount - 1)
            if .list.focusIndex != Swag.U32.Max
            {
                .list.ensureVisibleLine(.list.focusIndex)
            }

            evt.accepted = true
            return

        case .Home:
            endSelIdx  = 0
            selChanged = true

        case .End:
            endSelIdx  = lineCount - 1
            selChanged = true

        case .Up:
            endSelIdx  = .list.focusIndex == 0 ? 0 : .list.focusIndex - 1
            selChanged = true

        case .Down:
            endSelIdx  = .list.focusIndex == Swag.U32.Max ? 0 : Math.min(.list.focusIndex + 1, lineCount - 1)
            selChanged = true

        case .Left, .Right where branchKeys and (ctrl or evt.modifiers.has(.Alt)):
            return

        case .Left where focusLine:
            evt.accepted = true
            let line   = unwrap focusLine
            let isOpen = line.canExpand() and line.expanded
            if let parent = line.parent where branchKeys and not isOpen
            {
                .moveToLine(parent)
            }
            else
            {
                .list.collapse(line)
            }

        case .Right where focusLine:
            evt.accepted = true
            let line = unwrap focusLine
            if branchKeys and line.expanded
            {
                for child in line.lines where child!.acceptsSelection()
                {
                    .moveToLine(child)
                    break
                }
            }
            else
            {
                .list.expand(line)
            }

        case .PageDown:
            let first = .list.firstVisibleLineIndex()
            let last  = .list.lastVisibleLineIndex()
            endSelIdx  = Math.min(.list.focusIndex + (last - first), lineCount - 1)
            selChanged = true

        case .PageUp:
            let first  = .list.firstVisibleLineIndex()
            let last   = .list.lastVisibleLineIndex()
            let offset = last - first
            endSelIdx  = offset > .list.focusIndex ? 0 : .list.focusIndex - offset
            selChanged = true

        default:
            break
        }

        if selChanged
        {
            evt.accepted = true
            let forward = evt.key != .Up and evt.key != .End and evt.key != .PageUp
            var target  = .list.skipSectionHeadings(endSelIdx, forward)
            if target == Swag.U32.Max and (evt.key == .PageUp or evt.key == .PageDown)
            {
                target = .list.skipSectionHeadings(endSelIdx, not forward)
            }

            if target == Swag.U32.Max
            {
                return
            }

            if not shift or .list.selectionMode != .Multi
            {
                .moveToRow(target)
                return
            }

            if .keyRangeAnchor >= lineCount
            {
                .keyRangeAnchor = .list.focusIndex < lineCount ? .list.focusIndex : target
            }

            .list.selModel.clear()
            .list.focusIndex = target
            .list.selectLines(.keyRangeAnchor, target)
            .list.ensureVisibleLine(target)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Leave
        {
            .list.moveHot(Swag.U32.Max)
            evt.accepted = false
            return
        }

        let row     = .hitTest(evt.surfacePos, includeSectionHeadings: true)
        let heading = .list.isVirtual ? .isOverSection(evt.surfacePos) :
                      (row != Swag.U32.Max and .list.lines[row]!.sectionHeading)
        let idx = heading ? Swag.U32.Max : row
        if idx != .list.hotIndex and .list.listFlags.has(.HotTrack)
        {
            .list.moveHot(idx)
        }

        if heading and
           not .list.isVirtual and
           evt.button == .Left and
           (evt.kind == .Pressed or evt.kind == .DoubleClick) and
           .list.lines[row]!.sectionFold != .Fixed
        {
            .list.sigSectionPressed.call(.list, unwrap .list.lines[row])
            return
        }

        if heading or (evt.kind != .Pressed and evt.kind != .Released and evt.kind != .DoubleClick)
        {
            evt.accepted = false
            return
        }

        let metrics = .themeMetrics()

        let ctrl  = evt.modifiers.has(.Control)
        let shift = evt.modifiers.has(.Shift)

        // A click with Shift extends the range from the row where it started.
        if evt.kind == .Pressed
        {
            if not shift
            {
                .keyRangeAnchor = Swag.U32.Max
            }

            .typed.clear()
        }

        // Right mouse button

        if evt.button == .Right
        {
            if idx != Swag.U32.Max and not shift and not ctrl
            {
                if evt.kind == .Pressed
                {
                    let idxLine = .list.isVirtual ? idx : .list.lines[idx]!.index
                    if not .list.selModel.isSelected(idxLine)
                    {
                        .list.selModel.clear()
                        .list.selModel.select(idxLine)
                        .list.focusIndex = idx
                        .invalidate()
                    }
                }
                else if evt.kind == .Released
                {
                    let pt = .surfaceToLocal(evt.surfacePos)
                    .list.sigRightClicked.call(.list, pt)
                }
            }

            return
        }

        if evt.button != .Left
        {
            return
        }

        if idx != Swag.U32.Max and not .list.isVirtual
        {
            let hitLine  = unwrap .list.lines[idx]
            let idxLine  = hitLine.index
            var localPos = .surfaceToLocal(evt.surfacePos)
            localPos.x += .scrollPos.x
            var widthLeft = hitLine.level * .list.indentWidth
            if localPos.x >= widthLeft
            {
                // Expand

                widthLeft += Math.min(metrics.btnCheck_Size, .list.lineHeight())
                if hitLine.canExpand()
                {
                    var eatCheck = false
                    if localPos.x < widthLeft
                    {
                        eatCheck = true
                    }

                    widthLeft += Math.min(metrics.btnCheck_Size, .list.lineHeight())

                    if eatCheck
                    {
                        if evt.kind == .Released
                        {
                            return
                        }

                        .list.toggleExpand(unwrap .list.lines[idx])
                        return
                    }
                }

                // Check boxes
                if hitLine.canCheck
                {
                    var eatCheck = false
                    if evt.kind == .DoubleClick
                    {
                        eatCheck = true
                    }
                    else if localPos.x < widthLeft
                    {
                        eatCheck = true
                    }

                    if eatCheck
                    {
                        if evt.kind == .Released
                        {
                            return
                        }

                        let checked = not .list.checkModel.isSelected(idxLine)
                        if .list.selModel.isSelected(idxLine)
                        {
                            for l in .list.selModel
                            {
                                let selected = .list.idxLineToIdxList.tryFind(l)
                                if selected and .list.lines[selected.value]!.canCheck
                                {
                                    .list.checkModel.setSelected(l, checked)
                                }
                            }
                        }
                        else
                        {
                            .list.checkModel.setSelected(idxLine, checked)
                        }

                        .list.sigCheckedChanged.call(.list)
                        .invalidate()
                        return
                    }
                }
            }
        }

        // A virtual row answers on its disclosure mark alone; its source keeps the hierarchy.
        var transient: ListLine
        if .list.fillExpandable(idx, ref transient)
        {
            var bounds = Math.Rectangle{0, 0, .displayWidth(), .list.lineHeight()}
            for itemIt, itemIndex in transient.items where itemIndex == 0
            {
                let mark = .cellLayout(ref transient, unwrap itemIt, itemIndex, bounds, false).expand
                let x    = .surfaceToLocal(evt.surfacePos).x
                if x >= mark.x and x < mark.right()
                {
                    if evt.kind != .Released
                    {
                        .list.toggleExpand(ref transient)
                    }

                    .discardMouseRelease = true
                    return
                }
            }
        }

        // User double click

        if evt.kind == .DoubleClick
        {
            if idx != Swag.U32.Max and not .list.isVirtual
            {
                .list.toggleExpand(unwrap .list.lines[idx])
            }

            let pt = .surfaceToLocal(evt.surfacePos)
            .list.sigLeftDoubleClicked.call(.list, pt)
            return
        }

        // Selection by left button

        if .list.selectionMode == .None
        {
            return
        }

        // We select by mouse release when the hittest line is selected
        if evt.kind == .Pressed and idx != Swag.U32.Max and .list.isLineSelected(idx)
        {
            .discardMouseRelease = false
            return
        }

        if evt.kind == .Released and .discardMouseRelease
        {
            return
        }

        .discardMouseRelease = evt.kind == .Pressed

        let canUnsel = idx != Swag.U32.Max or not .list.listFlags.has(.PreserveSelectionOnEmptyClick)
        let extends  = shift and idx == Swag.U32.Max
        if canUnsel and (.list.selectionMode == .Single or (not ctrl and not extends))
        {
            .list.selModel.clear()
        }

        if idx != Swag.U32.Max
        {
            // Range selection
            if shift and .list.selectionMode == .Multi
            {
                if .keyRangeAnchor >= .list.lineCount()
                {
                    .keyRangeAnchor = .list.focusIndex == Swag.U32.Max ? 0 : .list.focusIndex
                }

                let idx0 = Math.min(.keyRangeAnchor, idx)
                let idx1 = Math.max(.keyRangeAnchor, idx)
                for i in idx0 to idx1 where .list.isVirtual or .list.lines[i]!.acceptsSelection()
                {
                    let idxLine = .list.isVirtual ? i : .list.lines[i]!.index
                    .list.selModel.select(idxLine)
                }
            }
            // Invert selection
            else
            {
                let idxLine = .list.isVirtual ? idx : .list.lines[idx]!.index
                let toSel   = not .list.selModel.isSelected(idxLine)
                .list.selModel.setSelected(idxLine, toSel)
            }
        }

        if canUnsel
        {
            .list.focusIndex = idx
        }

        .invalidate()
        if canUnsel or idx != Swag.U32.Max
        {
            .list.sigSelectionChanged.call(.list)
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        if .list.lineCount() != 0
        {
            .paintRows(evt.paintContext)
        }
        else if not .list.emptyText.isEmpty()
        {
            .paintEmptyText(evt.paintContext)
        }

        .paintDropMark(evt.paintContext)
    }

    // Writes the sentence of an empty list, faint, in the middle of the first rows: what a reader
    // looking for the rows reads, where the rows would be.
    private mtd paintEmptyText(bc: PaintContext)
    {
        let rect = .paddedClientRect()
        let font = nnFont(.list.font().regular)
        let text = .list.emptyText.toString()
        let x    = rect.horzCenter() - Painter.measureString(text, font).width * 0.5
        let y    = rect.y + .list.lineHeight() * 2.5
        bc.painter.drawString(Math.round(x), font.opticalLineTop(y), text, font, .themeColors().faintText)
    }

    private mtd paintRows(bc: PaintContext)
    {
        let painter = bc.painter
        let colors  = .themeColors()
        let metrics = .themeMetrics()

        var rect: Math.Rectangle
        rect.width  = .displayWidth()
        rect.height = .list.lineHeight()

        // Clipping, take care of padding
        var clipRect = .surfaceRect()
        clipRect.applyPadding(.padding)

        let firstIdx = .list.firstVisibleLineIndex()
        let lastIdx  = .list.lastVisibleLineIndex()
        let reserveCheckMargin = not .list.isVirtual and .list.hasVisibleCheckBoxes()

        // Do not display with bigs coordinates to avoid precision issues
        // So we: the scroll by hand, and draw will small coordinates
        var y = cast(f64, firstIdx) * .list.lineHeight()
        y      -= .scrollPos.y
        rect.y = cast(f32, y)

        if .list.isVirtual
        {
            // The rows pass under the pinned label, which owns no ground of its own.
            let sectioned = not .list.sections.isEmpty()
            if sectioned
            {
                .paintSections(painter, rect)
                let top = .list.pinnedSection().bottom
                painter.pushClippingRect({0, top, rect.width, Math.max(.clientRect().height - top, 0)})
            }

            defer if sectioned
            {
                painter.popClippingRect()
            }

            let fillVirtualLine = unwrap .list.onFillVirtualLine
            for i in firstIdx to lastIdx
            {
                if sectioned
                {
                    rect.y = cast(f32, cast(f64, .list.rowSlot(i)) * rect.height - .scrollPos.y)
                }

                var line: ListLine
                fillVirtualLine(.list, ref line, i)
                .paintLine(bc, i, ref line, rect, line.canCheck)
                rect.y = rect.bottom()

                if .list.listFlags.has(.HorizontalLines)
                {
                    painter.fillRect(Math.Rectangle{rect.x, rect.y - metrics.separator_HairlineSize, rect.width, metrics.separator_HairlineSize}, colors.listItem_Line)
                }
            }
        }
        else
        {
            for i in firstIdx to lastIdx
            {
                let line = .list.lines[i]
                .paintLine(bc, i, unwrap line, rect, reserveCheckMargin)
                rect.y = rect.bottom()

                if .list.listFlags.has(.HorizontalLines)
                {
                    painter.fillRect(Math.Rectangle{rect.x, rect.y - metrics.separator_HairlineSize, rect.width, metrics.separator_HairlineSize}, colors.listItem_Line)
                }
            }
        }

        if .list.header != null and .list.listFlags.has(.VerticalLines)
        {
            rect = .paddedClientRect()
            for idx in 1 until .list.header.items.count
            {
                var x = .columnPosition(.list.header.items[idx]!.column)
                x -= metrics.header_Separator * 0.5
                painter.drawLine(x, rect.y, x, rect.bottom(), colors.listItem_Line, 1)
            }

            let last = unwrap .list.header.items.back()
            var x    = .columnPosition(last.column)
            x += last.width
            x += metrics.header_Separator * 0.5
            painter.drawLine(x, rect.y, x, rect.bottom(), colors.listItem_Line, 1)
        }
    }
}

private impl ListView
{
    // Paints the labels of the visible sections: the pinned one, then those whose rows follow.
    mtd paintSections(painter: *Painter, line: Math.Rectangle)
    {
        let pinned = .list.pinnedSection()
        let height = .clientRect().height
        var rect   = line
        rect.moveLeft(.themeMetrics().list_Padding)
        if pinned.index != Swag.U32.Max
        {
            rect.y = pinned.bottom - rect.height
            SectionLabel.paint(me, painter, rect, .list.sections[pinned.index].title)
        }

        for index in (pinned.index == Swag.U32.Max ? 0 : pinned.index + 1) until cast(u32, .list.sections.count)
        {
            rect.y = cast(f32, cast(f64, .list.sections[index].firstRow + index) * rect.height - .scrollPos.y)
            if rect.y >= height
            {
                break
            }

            SectionLabel.paint(me, painter, rect, .list.sections[index].title)
        }
    }

    // Reports whether `surfacePos` stands on the label of a virtual section, pinned or not.
    mtd isOverSection(surfacePos: Math.Point)->bool
    {
        let local = .surfaceToLocal(surfacePos)
        if .list.sections.isEmpty() or local.x < 0 or local.y < 0
        {
            return false
        }

        if local.y < .list.pinnedSection().bottom
        {
            return true
        }

        let slot = cast(u32, (local.y + .scrollPos.y) / .list.lineHeight())
        return slot < .list.slotCount() and .list.rowAtSlot(slot).label
    }
}

// Where the parts of one cell land, in the coordinates of the list's view.
//
// A row is drawn by taking shares off one rectangle's leading edge: the column gives its extent,
// then the row's margins, its hierarchy indent, its disclosure mark, its check box and its icon
// each take theirs.
private struct ListCellLayout
{
    cell:    Math.Rectangle     // What the cell's own background and clipping cover.
    expand:  Math.Rectangle     // Slot reserved for the disclosure mark; empty when the row reserves none.
    check:   Math.Rectangle     // Slot reserved for the check box; empty when the row reserves none.
    content: Math.Rectangle     // What is left for the icon and the label together.
    text:    Math.Rectangle     // What is left for the label alone, once the icon has taken its lead.
    icon:    Icon     // The row's icon at the size it is drawn.
}

private impl ListView
{
    // Moves the keyboard to `row`, taking the selection along unless the list detaches the two.
    mtd moveToRow(row: u32)
    {
        if .list.listFlags.has(.DetachedFocus)
        {
            .list.setFocusedIndex(row, ensureVisible: false)
            .app().setFocusVisible(true)
        }
        else
        {
            .keyRangeAnchor = Swag.U32.Max
            .list.selModel.clear()
            .list.focusIndex = row
            .list.selectLines(row, row)
        }

        .list.ensureVisibleLine(row)
    }

    mtd moveToLine(line: *ListLine)
    {
        let row = .list.visibleRowForIdentity(line.index)
        if row != Swag.U32.Max
        {
            .moveToRow(row)
        }
    }

    // Reports whether a character typed now continues the current prefix.
    mtd const isTyping()->bool
    {
        return not .typed.isEmpty() and Time.monotonicMilliseconds() - .typedAt < .typeAheadDelay
    }

    // Returns whether `key` leaves the row the typed prefix found, which ends that prefix.
    func endsTyping(key: Input.Key)->bool
    {
        switch key
        {
        case .Up, .Down, .Left, .Right, .Home, .End, .PageUp, .PageDown, .Enter, .Escape, .Tab: return true
        default: return false
        }
    }

    // Reports whether a pressed key belongs to the text being typed rather than to a shortcut.
    //
    // The character arrives as its own event, before or after the key depending on the platform.
    // Punctuation is typed as well but keeps its shortcuts.
    mtd const claimsTypedKey(evt: *KeyEvent)->bool
    {
        if not .list.listFlags.has(.TypeAhead) or
           .list.isVirtual or
           evt.modifiers.has(.Control) or
           evt.modifiers.has(.Alt)
        {
            return false
        }

        switch evt.key
        {
        case .Space: return .isTyping()

        case .A, .B, .C, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .V,
             .W, .X, .Y, .Z, .D0, .D1, .D2, .D3, .D4, .D5, .D6, .D7, .D8, .D9, .NumPad0, .NumPad1,
             .NumPad2, .NumPad3, .NumPad4, .NumPad5, .NumPad6, .NumPad7, .NumPad8, .NumPad9:
            return true

        default: return false
        }
    }

    // Adds one typed character to the prefix, moves to the row it finds, and reports whether the
    // list used the character.
    mtd typeCharacter(evt: *KeyEvent)->bool
    {
        // AltGr reads as Control and Alt together, and it types text; either one alone is a shortcut.
        if not .list.listFlags.has(.TypeAhead) or
           .list.isVirtual or
           .list.lines.isEmpty() or
           evt.modifiers.has(.Control) != evt.modifiers.has(.Alt) or
           evt.character < ' '_rune or
           evt.character == 0x7F_rune
        {
            return false
        }

        if not .isTyping()
        {
            .typed.clear()
            if evt.character == ' '_rune
            {
                return false
            }
        }

        .typed   += evt.character
        .typedAt = Time.monotonicMilliseconds()

        let runes    = Unicode.fromUtf8(.typed.toSlice())
        let first    = Unicode.toLower(runes[0])
        var repeated = true
        for r in runes where Unicode.toLower(r) != first
        {
            repeated = false
            break
        }

        // One letter, typed once or again, goes on to the next row it starts. A longer prefix may
        // still name the row the previous letters found.
        var prefix = .typed
        var start  = .list.focusIndex < .list.lines.count ? .list.focusIndex : 0
        if repeated
        {
            prefix.clear()
            prefix += first
            start  = .list.focusIndex < .list.lines.count ? .list.focusIndex + 1 : 0
        }

        let row = .list.rowStartingWith(prefix, start)
        if row != Swag.U32.Max
        {
            .moveToRow(row)
        }

        return true
    }

    // Walks one cell's rectangle inward and reports where each of its parts lands.
    //
    // Painting and every caller that has to point at a cell — a search marker above all — read
    // that walk from here instead of repeating it.
    mtd cellLayout(line: *ListLine, item: *ListItem, itemIndex: u64, row: Math.Rectangle, reserveCheckMargin: bool)->ListCellLayout
    {
        let metrics = .themeMetrics()

        var result: #returntype
        var pos = row

        if .list.header != null
        {
            pos.x     = .columnPosition(item.column)
            pos.width = .list.header.itemWidthForColumn(item.column)
        }
        else
        {
            pos.x -= .scrollPos.x
        }

        pos.x += .list.leftTextMargin + line.leftTextMargin

        // A row keeps its content clear of its own leading edge. A list with a header takes that
        // air from the header's own column inset instead; adding it here as well would slide
        // every cell out from under its title. Without a header, a cell after the first spans the
        // row, so a figure set to the right keeps the same air from the trailing edge.
        if .list.header == null
        {
            pos.moveLeft(metrics.list_Padding)
            if itemIndex != 0 and item.horzAlign != .Left
            {
                pos.width = Math.max(pos.width - metrics.list_Padding, 0)
            }
        }

        if itemIndex == 0
        {
            pos.moveLeft(line.level * .list.indentWidth)
            if line.canExpand() or .list.listFlags.has(.ReserveExpandMargin)
            {
                result.expand = Math.Rectangle{pos.x, pos.y, metrics.list_ExpandSize, pos.height}
                pos.moveLeft(metrics.list_ExpandSize)
            }
        }

        result.cell = pos

        // Without a header every cell spans the row: the first one ends before the figures set at
        // its end, so that a long label never runs under them.
        if itemIndex == 0 and .list.header == null
        {
            for it, index in line.items where index != 0 and it!.horzAlign == .Right
            {
                let other = unwrap it
                var font = .list.font()
                if other.mono
                {
                    font.regular = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
                }

                let figure = Painter.measureString(other.name.text, unwrap font.regular).width
                pos.width = Math.max(pos.width - figure - 2 * metrics.list_Padding, 0)
            }
        }

        if itemIndex == 0 and reserveCheckMargin
        {
            let widthCheck = Math.min(metrics.btnCheck_Size, .list.lineHeight())
            result.check = Math.Rectangle{pos.x, pos.y, widthCheck, pos.height}
            pos.moveLeft(widthCheck + 4)
        }

        // Take care of header item margin. Content aligned away from the leading edge keeps the
        // same inset from the trailing one, so a right-aligned figure does not touch the column
        // that follows it.
        if .list.header != null
        {
            pos.moveLeft(.list.header.itemPadding)
            if item.horzAlign != .Left
            {
                pos.width = Math.max(pos.width - .list.header.itemPadding, 0)
            }
        }

        // Left margin, or icon
        result.icon = item.icon
        if .list.iconSize > 0
        {
            if result.icon.isValid()
            {
                result.icon.sizeX, result.icon.sizeY = .list.iconSize
            }
            else
            {
                var iconMargin = .list.iconMarginFirstCol
                if not itemIndex and line.parent
                {
                    iconMargin = line.parent.iconMargin
                }
                else if itemIndex
                {
                    iconMargin = .list.header != null and .list.header.itemAt(cast(u32, itemIndex)).reservesIconSpace
                }

                if iconMargin
                {
                    pos.moveLeft(.list.iconSize + metrics.iconText_Margin)
                }
            }
        }

        result.content = pos
        result.text    = pos
        if result.icon.isValid()
        {
            result.text.moveLeft(result.icon.sizeX + metrics.iconText_Margin)
        }

        return result
    }

    // Draws where a drop hovering the list would land.
    //
    // An insertion is a rule in the gap with a cap at each end, the way a file manager draws one,
    // and a drop the row itself takes is that row outlined. Both are the accent, because the mark
    // has to read over a selected row and over an alternating ground alike.
    mtd paintDropMark(bc: PaintContext)
    {
        if .list.dropMark == .None
        {
            return
        }

        let painter = bc.painter
        let color   = .themeColors().arc
        let height  = .list.lineHeight()
        let width   = .displayWidth()

        var y = cast(f64, .list.dropMarkIndex == Swag.U32.Max ? 0 : .list.rowSlot(.list.dropMarkIndex)) * height
        y -= .scrollPos.y
        if .list.dropMark == .After
        {
            y += height
        }

        // An empty list has no row to sit against, so the mark goes to the top of the viewport.
        if .list.lineCount() == 0
        {
            y = 0
        }

        // A drop the row takes rings the row on the corner of its selection.
        if .list.dropMark == .On
        {
            let radius = .themeRects().selectionBox_Bk.radius
            painter.setParams(.Antialiased)
            painter.drawRoundRect(DropMarkThickness * 0.5, cast(f32, y) + DropMarkThickness * 0.5, width - DropMarkThickness, height - DropMarkThickness, radius, radius, color, DropMarkThickness)
            return
        }

        // The rule is centred on the gap rather than drawn below it, so the same edge reads the
        // same whether it was reached from the row above or the row below.
        let line = cast(f32, y) - DropMarkThickness * 0.5
        painter.drawLine(0, line, width, line, color, DropMarkThickness)
        painter.fillRect(0, line - DropMarkCapReach, DropMarkThickness, DropMarkCapReach * 2 + DropMarkThickness, color)
        painter.fillRect(width - DropMarkThickness, line - DropMarkCapReach, DropMarkThickness, DropMarkCapReach * 2 + DropMarkThickness, color)
    }

    // Returns where a column stands in this view: a frozen one stays, the others follow the scroll.
    mtd columnPosition(column: u32)->f32
    {
        var x = .list.header.itemPositionForColumn(column)
        if not .list.header.isColumnFrozen(column)
        {
            x -= .scrollPos.x
        }

        x += .list.header.surfaceRect().x
        x -= .surfaceRect().x
        return x
    }

    mtd paintLine(bc: PaintContext, idx: u32, line: *ListLine, rect: Math.Rectangle, reserveCheckMargin: bool)
    {
        let painter = bc.painter
        let theme   = .theme()
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let rects   = .themeRects()

        if line.sectionHeading
        {
            var label = rect
            label.moveLeft(metrics.list_Padding)
            let width = SectionLabel.paint(me, painter, label, line.itemAt(0).name.text)
            if line.sectionFold != .Fixed
            {
                let mark = theme.icon(line.sectionFold == .Folded ? .ChevronRight : .ChevronDown, metrics.chevron_Size)
                mark.paint(painter, label.x + width + metrics.iconText_Margin, label.vertCenter() - mark.sizeY * 0.5, colors.faintText)
            }

            return
        }

        // Selection box
        let isSelected  = .list.isLineSelected(idx)
        let canHotTrack = .list.isVirtual or not line.separator
        let hideSel     = .list.listFlags.has(.HideSelection)
        if isSelected and (not hideSel or .hasFocus()) and not bc.isDisabled
        {
            let colorSel = .hasFocus() ? colors.listItem_FocusSelectedBk : colors.listItem_SelectedBk
            theme.drawSubRect(painter, rect, ref rects.selectionBox_Bk, colorSel)
        }
        // User background
        else if line.colorBk.a
        {
            painter.fillRect(rect, line.colorBk)
        }
        // Alternate lines
        else if .list.listFlags.has(.AlternateLines) and idx % 2 == 1
        {
            painter.fillRect(rect, colors.listItem_AlternateBk)
        }

        // Hot box, over the row's own ground, at the share the pointer has brought in; the row the
        // pointer left fades out the same way.
        let selectionShown = isSelected and (not hideSel or .hasFocus()) and not bc.isDisabled
        if .list.listFlags.has(.HotTrack) and canHotTrack and not selectionShown
        {
            if idx == .list.hotIndex
            {
                theme.drawSubRect(painter, rect, ref rects.selectionBox_Bk, fadeColor(colors.listItem_HotBk, .list.hotPresence))
            }
            else if idx == .list.leftIndex and .list.leftPresence > 0
            {
                theme.drawSubRect(painter, rect, ref rects.selectionBox_Bk, fadeColor(colors.listItem_HotBk, .list.leftPresence))
            }
        }

        var colorText, colorExpand: Color
        switch
        {
        case bc.isDisabled:
            colorText, colorExpand = colors.listItem_DisabledText

        case isSelected:
            colorText, colorExpand = .hasFocus() ? colors.listItem_FocusSelectedText : colors.listItem_SelectedText

        case line.colorFg.a:
            colorText   = line.colorFg
            colorExpand = colors.listItem_Expand

        default:
            colorText   = line.separator ? colors.listItem_Separator : colors.listItem_Text
            colorExpand = colors.listItem_Expand
        }

        if line.separator
        {
            let inset = metrics.list_Padding
            let y     = Math.round(rect.vertCenter())
            painter.fillRect(Math.Rectangle{rect.x + inset, y, Math.max(rect.width - 2 * inset, 0), metrics.separator_HairlineSize}, colors.line)
        }

        // The columns that scroll pass under the edge of the frozen ones.
        let frozenEdge = .frozenEdge()

        var format: RichStringFormat
        for itemIt, idxItem in line.items
        {
            let item    = unwrap itemIt
            let covered = frozenEdge > 0 and not .list.header.isColumnFrozen(item.column)
            if covered
            {
                painter.pushClippingRect(Math.Rectangle{frozenEdge, rect.y, Math.max(.position.width - frozenEdge, 0), rect.height})
            }

            defer
            {
                if covered
                {
                    painter.popClippingRect()
                }
            }

            var colorFg: Color
            if item.colorFg.a and not isSelected
            {
                colorFg = item.colorFg
            }
            else
            {
                colorFg = colorText
            }

            theme.setTextColors(ref format, colorFg)
            format.horzAlignment = item.horzAlign
            format.vertAlignment = .Center
            format.flags         = .Clip
            if .list.listFlags.has(.Ellipsis)
            {
                format.flags.add(.Ellipsis)
            }

            format.font = .list.font()

            // A measure reads in the fixed-width face, one step smaller, so its figures align.
            if item.mono
            {
                format.font.regular = theme.createDefaultFontFs(metrics.defaultFontSize - 1)
            }

            let layout = .cellLayout(line, item, idxItem, rect, reserveCheckMargin)

            // Expand/collapse mark, centered in the slot the row reserves for it so the marker
            // keeps the same air on both sides whatever size the theme gives the chevron.
            if not layout.expand.isEmpty() and line.canExpand()
            {
                let turning = line == .list.turningLine
                let expand  = theme.icon(turning or not line.expanded ? .ChevronRight : .ChevronDown, metrics.chevron_Size)
                let expandX = layout.expand.x + Math.max(layout.expand.width - expand.sizeX, 0.0) * 0.5

                // A triangular disclosure mark carries more visual weight toward its flat edge
                // than its point. One logical pixel below the typographic center keeps the shape
                // level with the wording beside it.
                let expandY = opticalTop(.font(), layout.expand.vertCenter(), expand.sizeY) + 1

                // A mark that is turning is the closed one, a quarter turn on the way down.
                if turning
                {
                    let center = painter.transform().transformPoint(Math.Vector2{expandX + expand.sizeX * 0.5, expandY + expand.sizeY * 0.5})
                    painter.pushTransform()
                    painter.rotateTransform(Math.ConstF32.Pi * 0.5 * .list.turn, center.x, center.y)
                    expand.paint(painter, expandX, expandY, colorExpand)
                    painter.popTransform()
                }
                else
                {
                    expand.paint(painter, expandX, expandY, colorExpand)
                }
            }

            // Cell background override.
            if item.colorBk.a and (item.markCell or not isSelected)
            {
                var rectPos = layout.cell
                rectPos.width += metrics.header_Separator * 0.5
                painter.fillRect(rectPos, item.colorBk)
            }

            painter.pushClippingRect(layout.cell)
            defer painter.popClippingRect()

            // Checkbox
            if not layout.check.isEmpty() and line.canCheck
            {
                // The same box as a check button: a ring when off, an Arc box carrying a check when on.
                let idxLine = .list.isVirtual ? idx : line.index
                let checked = .list.checkModel.isSelected(idxLine)

                var posBox = layout.check
                posBox.height = layout.check.width
                posBox.y      = opticalTop(.font(), layout.check.vertCenter(), posBox.height)
                posBox.width  = posBox.height
                if checked
                {
                    let colorBox = bc.isDisabled ? colors.btnCheck_CheckedDisabledBk : colors.btnCheck_CheckedBk
                    theme.drawSubRect(painter, posBox, ref rects.btnCheck_Checked, colorBox)
                    theme.drawSubRect(painter, posBox, ref rects.btnCheck_CheckedMark, colors.btnCheck_CheckedMark)
                }
                else
                {
                    theme.drawSubRect(painter, posBox, ref rects.btnCheck_NormalBorder, bc.isDisabled ? colors.btnCheck_DisabledBorder : colors.btnCheck_Border)
                }
            }

            // What a search found in the label stands on the highlight ground, under the words.
            if item.matchCount and item.horzAlign == .Left
            {
                let raw  = item.name.text
                let font = unwrap format.font.regular
                if item.matchStart + item.matchCount <= raw.length
                {
                    var left = layout.content.x
                    if layout.icon.isValid()
                    {
                        left += layout.icon.sizeX + metrics.iconText_Margin
                    }

                    let before = Painter.measureString(Swag.makeString(raw.buffer, item.matchStart), font).width
                    let after  = Painter.measureString(Swag.makeString(raw.buffer, item.matchStart + item.matchCount), font).width
                    let top    = layout.content.vertCenter() - font.height * 0.5
                    painter.fillRect(Math.Rectangle{Math.round(left + before), Math.round(top), Math.round(after - before), font.height}, colors.highlight)
                }
            }

            if item.keys
            {
                paintKeyCaps(me, painter, layout.content.x, layout.content.vertCenter(), item.name.text, colorFg)
                continue
            }

            Theme.drawIconText(painter, layout.content, layout.icon, ref item.name, format, metrics.iconText_Margin)
        }

        // The ring stands outside the rectangle it is given, so the row gives up that much.
        if idx == .list.focusIndex and
           .list.listFlags.has(.DetachedFocus) and
           .hasVisibleFocus() and
           not bc.isDisabled
        {
            var ring = rect
            ring.inflate(-(metrics.focusRing_Offset + metrics.focusRing_Size))
            theme.drawFocusRing(painter, ring)
        }
    }

    // Returns the trailing edge of the frozen columns in this view, or zero when none is held.
    mtd frozenEdge()->f32
    {
        if .list.header == null
        {
            return 0
        }

        let extent = .list.header.frozenExtent()
        return extent > 0 ? extent + .list.header.surfaceRect().x - .surfaceRect().x : 0
    }

    mtd hitTest(surfacePos: Math.Point, includeSectionHeadings = false)->u32
    {
        let lc  = .list.lineCount()
        var res = .surfaceToLocal(surfacePos)
        if res.x < 0 or res.y < 0
        {
            return Swag.U32.Max
        }

        if .isOverSection(surfacePos)
        {
            return Swag.U32.Max
        }

        res.y += .scrollPos.y
        let idx = .list.rowAtSlot(cast(u32, (res.y / .list.lineHeight()))).row
        if idx >= lc
        {
            return Swag.U32.Max
        }

        if not .list.isVirtual
        {
            let line = unwrap .list.lines[idx]
            if line.separator or (line.sectionHeading and not includeSectionHeadings)
            {
                return Swag.U32.Max
            }
        }

        return idx
    }

    mtd displayWidth()->f32
    {
        if .list.horizontalExtent > 0
        {
            return .list.horizontalExtent
        }

        return .position.width
    }
}

impl ListCtrl
{
    // Changes the row-selection policy and normalizes the current selection.
    mtd setSelectionMode(mode: ListSelectionMode)
        where ends .selModel.rangesStorage
    {
        if .selectionMode == mode
        {
            return
        }

        .selectionMode = mode
        if mode == .None
        {
            .unselectAll()
            return
        }

        if mode == .Single and .selModel.selectedCount() > 1
        {
            let first = .selModel.ranges()[0].start
            .selModel.clear()
            .selModel.select(first)
            .invalidate()
            .sigSelectionChanged.call(me)
        }
    }

    // Returns the row under `surfacePos`, in surface coordinates, or `Swag.U32.Max` if there is no row there.
    //
    // Only the visible row viewport is hit. Column headers, section labels, separators, and the space below the last row return no row.
    mtd rowAt(surfacePos: Math.Point)->u32
    {
        if not .listView.surfaceRect().contains(surfacePos)
        {
            return Swag.U32.Max
        }

        return .listView.hitTest(surfacePos)
    }

    // Says where a drop released at `surfacePos` would land.
    //
    // The outer quarter of a row reads as the gap next to it and the middle half reads as the row
    // itself, which is the convention a file manager trains every reader on. A position past the
    // last row answers the gap after it, so a list is appended to by aiming at its empty part, and
    // an empty list answers `Before` on row zero.
    //
    // This is only the geometry. What a drop means is the window's decision, so a list that
    // inserts and a list that drops onto a row both call this and then keep the answer they want.
    mtd dropMarkAt(surfacePos: Math.Point)->struct { index: u32, mark: ListDropMark }
    {
        var result: #returntype

        var local = .listView.surfaceToLocal(surfacePos)
        if local.x < 0 or local.y < 0
        {
            result.index = Swag.U32.Max
            return result
        }

        // An empty list is a place a first row can be dropped into, so it answers the gap before
        // the row that is not there rather than refusing the gesture.
        let count = .lineCount()
        if not count
        {
            result.mark = .Before
            return result
        }

        local.y += .listView.scrollPos.y

        let height = .lineHeight()
        let slot   = .rowAtSlot(cast(u32, (local.y / height)))
        let row    = slot.row
        if row >= count
        {
            result.index = count - 1
            result.mark  = .After
            return result
        }

        result.index = row
        if slot.label
        {
            result.mark = .Before
            return result
        }

        let inside = local.y - cast(f32, .rowSlot(row)) * height
        if inside < height * 0.25
        {
            result.mark = .Before
        }
        else if inside > height * 0.75
        {
            result.mark = .After
        }
        else
        {
            result.mark = .On
        }

        return result
    }

    // Shows where a drop would land, repainting only when the answer changed.
    //
    // A window showing a drag calls this from its `Over` phase with whatever
    // [[Gui.ListCtrl.dropMarkAt]] answered, or with a mark of its own when it only ever inserts.
    mtd setDropMark(index: u32, mark: ListDropMark)
    {
        let shown = mark != .None ? index : Swag.U32.Max
        if .dropMarkIndex == shown and .dropMark == mark
        {
            return
        }

        .dropMarkIndex = shown
        .dropMark      = mark
        .listView.invalidate()
    }

    // Stops showing where a drop would land, which every `Leave` and `Drop` phase has to do.
    mtd clearDropMark()
    {
        .setDropMark(Swag.U32.Max, .None)
    }

    // Adds and removes presentation or pointer options, then repaints the list.
    mtd updateFlags(add: ListFlags = .None, remove = ListFlags.None)
    {
        var flags = .listFlags
        flags.add(add)
        flags.remove(remove)
        if flags == .listFlags
        {
            return
        }

        .listFlags = flags
        .invalidate()
    }

    // Sets an explicit content width; zero derives it from the view or header.
    mtd setHorizontalExtent(width: f32)
    {
        Swag.assert(width >= 0, "horizontal extent cannot be negative")
        if .horizontalExtent == width
        {
            return
        }

        .horizontalExtent = width
        .computeLayout()
    }

    // Sets a fixed row height; zero derives it from the current font.
    mtd setLineHeight(height: f32)
    {
        Swag.assert(height >= 0, "line height cannot be negative")
        if .fixedLineHeight == height
        {
            return
        }

        .fixedLineHeight = height
        .computeLayout()
    }

    // Changes the indentation applied at each hierarchy level.
    mtd setIndentWidth(width: f32)
    {
        Swag.assert(width >= 0, "indent width cannot be negative")
        if .indentWidth == width
        {
            return
        }

        .indentWidth = width
        .invalidate()
    }

    // Changes the square icon draw size; zero preserves icon descriptor sizes.
    mtd setIconSize(size: f32)
    {
        Swag.assert(size >= 0, "icon size cannot be negative")
        if .iconSize == size
        {
            return
        }

        .iconSize = size
        .invalidate()
    }

    // Controls whether the first column reserves icon space for rows without icons.
    mtd setFirstColumnIconMargin(enabled: bool)
    {
        if .iconMarginFirstCol == enabled
        {
            return
        }

        .iconMarginFirstCol = enabled
        .invalidate()
    }

    // Changes the leading text margin shared by all rows.
    mtd setLeftTextMargin(margin: f32)
    {
        Swag.assert(margin >= 0, "left text margin cannot be negative")
        if .leftTextMargin == margin
        {
            return
        }

        .leftTextMargin = margin
        .invalidate()
    }

    // Creates a list without a column header.
    #[Swag.Discardable]
    func createSimple(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*ListCtrl
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        with let list = Wnd.create!{ListCtrl}(parent, "", position, id)
        {
            // The list is one stop of the keyboard traversal, and the view inside it is what
            // reads the keys: the rows, the selection and the scrolling all live there.
            .focusPolicy         = .Tab
            .wndFlags            |= .NoFocusRing
            .scrollWnd           = .createView!{ScrollWnd}()
            .scrollWnd.dockStyle = .Center
            .scrollWnd.updateFlags(.DisableHorizontal)
            .scrollWnd.setAllPaddings(.themeMetrics().list_Padding)

            .listView             = .scrollWnd.createView!{ListView}()
            .listView.list        = list
            .listView.focusPolicy = .Inner
            .listView.wndFlags    |= .NoScroll
            .focusDelegate        = .listView
        }

        return list
    }

    // Creates a list control configured for multiple columns.
    #[Swag.Discardable]
    func createMultiColumns(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*ListCtrl
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let list = Wnd.create!{ListCtrl}(parent, "", position, id)

        let fwnd = list.createView!{Wnd}()
        fwnd.dockStyle = .Center
        fwnd.wndFlags  ^= .ClipChildren

        // Adapt header to the frame container
        list.hookOnEvent = func(wnd, evt)
        {
            if not (evt is ResizeEvent)
            {
                return false
            }

            let list = assume cast (*ListCtrl, wnd)
            if list.header == null
            {
                return false
            }

            let header = list.header
            if header.form == .Transparent
            {
                return false
            }

            switch list.frameForm
            {
            case .Round:
                header.form   = .Round
                header.margin = -wnd.themeMetrics().frameWnd_RoundPadding

            case .Square:
                header.form   = .Flat
                header.margin = -wnd.themeMetrics().frameWnd_SquarePadding

            case .Transparent:
                header.form   = .Flat
                header.margin = -wnd.themeMetrics().frameWnd_FlatPadding
            }

            // Written in place: this runs inside the resize it answers, and `setMargin` would ask
            // for another layout from the middle of this one.
            header.margin.w = 0
            return false
        }

        with list
        {
            // One stop for the whole control, on the view that reads the keys.
            .focusPolicy = .Tab
            .wndFlags    |= .NoFocusRing

            // Header
            // Need to recompute layout when header size has changed
            .header                  = Header.create(fwnd, {})
            .header.dockStyle        = .Top
            .header.form             = .Round
            .header.sigLayoutChanged += func|list|(_)
            {
                // Stretching the first column again would undo the width under the pointer.
                list.columnsChosen = list.columnsChosen or list.header.moving
                list.computeLayout()
            }

            .header.sigColumnClicked += func|list|(header, column)
            {
                let descending = header.sortColumn == column and header.sortDirection == .Ascending
                list.sort(column, descending, persistent: true)
            }

            // Scroll that contains the list view
            .scrollWnd = Wnd.create!{ScrollWnd}(fwnd, {})
            .scrollWnd.dockStyle       = .Center
            .scrollWnd.backgroundStyle = .Transparent
            .scrollWnd.setAllPaddings(.themeMetrics().list_Padding)
            .header.ruleInset = .themeMetrics().list_Padding
            .scrollWnd.sigScrollPositionChanged += func|header = list.header|(_, _, np)
            {
                header.scrollPos.x = np.x
                header.invalidate()
            }

            // ListCtrl view
            .listView             = .scrollWnd.createView!{ListView}()
            .listView.list        = list
            .listView.focusPolicy = .Inner
            .listView.wndFlags    |= .NoScroll
            .focusDelegate        = .listView
        }

        return list
    }

    // Clears the selected row set and emits [[Gui.ListCtrl.sigSelectionChanged]] when needed.
    mtd unselectAll()
    {
        if .selModel.isEmpty()
        {
            return
        }

        .selModel.clear()
        .invalidate()
        .sigSelectionChanged.call(me)
    }

    // Reports whether the row at `idx` is selected.
    mtd const isLineSelected(idx: u32)->bool
    {
        Swag.assert(idx < .lineCount())
        if .selectionMode == .None
        {
            return false
        }

        if .isVirtual
        {
            return .selModel.isSelected(idx)
        }

        let line = unwrap .lines[idx]
        return line.acceptsSelection() and .selModel.isSelected(line.index)
    }

    // Selects or unselects one row and emits [[Gui.ListCtrl.sigSelectionChanged]] when needed.
    mtd selectLine(idx: u32, select: bool = true)
        where ends .selModel.rangesStorage
    {
        let lineCount = .lineCount()
        Swag.assert(idx < lineCount)

        if .selectionMode == .None or lineCount == 0
        {
            return
        }

        if not .isVirtual and not .lines[idx]!.acceptsSelection()
        {
            return
        }

        let idxLine     = .isVirtual ? idx : .lines[idx]!.index
        let wasSelected = .selModel.isSelected(idxLine)
        if .selectionMode == .Single and select
        {
            if wasSelected and .selModel.selectedCount() == 1
            {
                return
            }

            .selModel.clear()
            .selModel.select(idxLine)
        }
        else
        {
            if wasSelected == select
            {
                return
            }

            .selModel.setSelected(idxLine, select)
        }

        .invalidate()
        .sigSelectionChanged.call(me)
    }

    // Selects or unselects an inclusive row range.
    mtd selectLines(start, end: u32, select: bool = true)
        where ends .selModel.rangesStorage
    {
        let lineCount = .lineCount()
        Swag.assert(start < lineCount)
        Swag.assert(end < lineCount)

        if .selectionMode == .None or lineCount == 0
        {
            return
        }

        if .selectionMode == .Single and select
        {
            .selectLine(end)
            return
        }

        let idx0    = Math.min(start, end)
        let idx1    = Math.max(start, end)
        var changed = false
        for i in idx0 to idx1
        {
            if not .isVirtual and not .lines[i]!.acceptsSelection()
            {
                continue
            }

            let idxLine = .isVirtual ? i : .lines[i]!.index
            if .selModel.isSelected(idxLine) == select
            {
                continue
            }

            .selModel.setSelected(idxLine, select)
            changed = true
        }

        if not changed
        {
            return
        }

        .invalidate()
        .sigSelectionChanged.call(me)
    }

    // Reports whether the row at `index` is checked.
    mtd const isLineChecked(index: u32)->bool
    {
        Swag.assert(not .isVirtual, "virtual lists do not support checked rows")
        Swag.assert(index < .lines.count, "list row index is out of range")
        return .checkModel.isSelected(.lines[index]!.index)
    }

    // Changes the checked state of one checkable row.
    mtd setLineChecked(index: u32, checked: bool = true, notify = true)
        where ends .checkModel.rangesStorage
    {
        Swag.assert(not .isVirtual, "virtual lists do not support checked rows")
        Swag.assert(index < .lines.count, "list row index is out of range")
        let line = unwrap .lines[index]
        Swag.assert(line.canCheck, "the list row is not checkable")
        if .checkModel.isSelected(line.index) == checked
        {
            return
        }

        .checkModel.setSelected(line.index, checked)
        .invalidate()
        if notify
        {
            .sigCheckedChanged.call(me)
        }
    }

    // Changes the checked state of a visible checkable row.
    mtd setLineChecked(line: *ListLine, checked: bool = true, notify = true)
        where ends .checkModel.rangesStorage
    {
        let result = .idxLineToIdxList.tryFind(line.index)
        Swag.assert(result != null, "the list row is not visible in this control")
        .setLineChecked(result.value, checked, notify)
    }

    // Clears all checked rows and emits [[Gui.ListCtrl.sigCheckedChanged]] when needed.
    mtd clearCheckedLines(notify = true)
    {
        if .checkModel.isEmpty()
        {
            return
        }

        .checkModel.clear()
        .invalidate()
        if notify
        {
            .sigCheckedChanged.call(me)
        }
    }

    // Recomputes the scroll size from the row count, the row height, and the content width.
    //
    // Call it once after adding rows with [[Gui.ListCtrl.createLine]]; expanding, collapsing, and
    // clearing rows call it themselves.
    mtd computeLayout()
    {
        let clientRect = .listView.paddedClientRect()

        // The first column takes the room the others leave in the actual viewport.
        // Measuring the outer scroll window would create a false horizontal overflow
        // whenever a vertical bar reserves its gutter.
        if .listFlags.has(.StretchFirstColumn) and
           not .columnsChosen and
           .header != null and
           not .header.items.isEmpty()
        {
            let metrics = .themeMetrics()
            let others  = .header.contentWidth() - .header.itemWidthAt(0)
            let width   = clientRect.width - others
            .header.setItemWidth(0, Math.max(Math.floor(width), metrics.list_LineHeight * 4))
        }

        var scrollWidth: f32
        if .horizontalExtent > 0
        {
            scrollWidth = .horizontalExtent
        }
        else if .header != null
        {
            scrollWidth = .header.contentWidth()
        }
        else
        {
            scrollWidth = clientRect.width
        }

        let scrollHeight = .slotCount() * .lineHeight()
        .scrollWnd.setScrollSize(scrollWidth, scrollHeight)
        .invalidate()
    }

    // Returns the effective row height for the current font and configuration.
    mtd lineHeight()->f32 => .fixedLineHeight != 0 ? .fixedLineHeight : Math.max(.themeMetrics().list_LineHeight, .font().regular!.height + 8)

    // Returns where one visible row's cell draws its text, in the coordinates of the list's view.
    //
    // This is the rectangle the label is laid out in, once the column, the scroll, the row's own
    // margins, its hierarchy indent, its disclosure mark, its check box and its icon have taken
    // their share of it: the wording alone, not the row that carries it. A caller that has to
    // point at what a cell says, such as a search marker, asks for it here rather than repeating
    // the layout. The rectangle is empty when no such row or column is laid out.
    mtd cellTextRect(index: u32, column: u32)->Math.Rectangle
    {
        var result: #returntype
        if index >= .lineCount()
        {
            return result
        }

        // A virtual list keeps no row object, so the row is produced the way painting produces
        // it: the caller's own filler, into storage that lives for this measurement alone.
        var scratch: ListLine
        var line:    maybe *ListLine = null
        if .isVirtual
        {
            if not .onFillVirtualLine
            {
                return result
            }

            .onFillVirtualLine(me, ref scratch, index)
            line = ref scratch
        }
        else
        {
            line = .lines[index]
        }

        if not line
        {
            return result
        }

        var row: Math.Rectangle
        row.width  = .listView.displayWidth()
        row.height = .lineHeight()
        row.y      = cast(f32, .rowSlot(index)) * .lineHeight() - .listView.scrollPos.y

        let reserveCheckMargin = .isVirtual ? line.canCheck : .hasVisibleCheckBoxes()
        for itemIt, itemIndex in line.items where itemIt!.column == column
        {
            return .listView.cellLayout(line, itemIt, itemIndex, row, reserveCheckMargin).text
        }

        return result
    }

    // Returns the visible row at `idx`.
    mtd const lineAt(idx: u32)->maybe *ListLine
    {
        Swag.assert(not .isVirtual, "virtual lists do not retain row objects")
        Swag.assert(idx < .lines.count, "list row index is out of range")
        return .lines[idx]
    }

    // Returns the number of visible or virtual rows.
    mtd const lineCount()->u32
    {
        if .isVirtual
        {
            return .virtualCount
        }

        return cast(u32, .lines.count)
    }

    // Returns whether a visible row exposes a check box; a virtual list never does.
    mtd const hasVisibleCheckBoxes()->bool
    {
        if .isVirtual
        {
            return false
        }

        for line in .lines
        {
            if line!.canCheck
            {
                return true
            }
        }

        return false
    }

    // Creates an empty root or child row and returns its retained object.
    //
    // A child created under a row that already shows its children appears once that row expands
    // again, or at the next [[Gui.ListCtrl.updateRootLines]].
    mtd createLine(parentLine: maybe *ListLine)->*ListLine
        where ends .lines
        where ends .toFreeLines
        where ends parentLine.lines
        where result keeps parentLine
        where result keeps .toFreeLines
    {
        Swag.assert(not .isVirtual, "createLine cannot be called on a virtual list")

        if parentLine
        {
            Swag.assert(not parentLine.sectionHeading, "create section items as sibling rows")
            let line = parentLine.lines.allocate()
            line.parent    = parentLine
            line.level     = parentLine.level + 1
            line.index     = .nextLineIndex
            .nextLineIndex += 1
            parentLine.lines.add(line)
            return line
        }

        let line = .toFreeLines.allocate()
        line.index     = .nextLineIndex
        .nextLineIndex += 1
        .idxLineToIdxList.add(line.index, cast(u32, .lines.count))
        .lines.add(line)
        .toFreeLines.add(line)
        return line
    }

    // Creates a row and initializes its first cell.
    #[Swag.Discardable]
    mtd createLine(name: string, icon: Icon = {}, parentLine: maybe *ListLine = null)->*ListLine
        where result keeps icon.imageList
        where result keeps parentLine
        where .toFreeLines keeps icon.imageList
        where parentLine keeps icon.imageList
        where ends .lines
        where ends .toFreeLines
        where ends parentLine.lines
        where ends any ListItem.name
    {
        let line = .createLine(parentLine)
        line.setItem(0, name, icon)
        return line
    }

    // Adds a non-selectable section label spanning the list. Add the section's items as sibling rows after it.
    #[Swag.Discardable]
    mtd createSectionHeading(text: string)->*ListLine
        where ends .lines
        where ends .toFreeLines
        where ends any ListItem.name
    {
        let line = .createLine(text)
        line.sectionHeading = true
        return line
    }

    // Updates the order and membership of the retained root rows.
    //
    // Supply distinct, non-null root rows from this list, including any newly created with
    // [[Gui.ListCtrl.createLine]]. Omitted roots and their descendants are deleted. Retained
    // rows keep their identities, expansion, selection, checks and focus. The viewport stays
    // anchored to its top row or, if that row disappears, the next surviving row or the last
    // surviving row above it. The final scroll position is clamped to the available content.
    //
    // The roots of a section whose heading is [[Gui.ListSectionFold.Folded]] are retained with
    // their branches but not shown. A hidden row keeps its selection and loses the keyboard focus.
    // Supply it again at each call, as any other root.
    mtd updateRootLines(roots: [..] const maybe *ListLine)
        where .lines keeps roots
        where drops ListLine
    {
        Swag.assert(not .isVirtual, "virtual lists do not retain root rows")
        var retained: HashSet!{u32}
        for item in roots
        {
            let line = unwrap item
            Swag.assert(not line.parent and .toFreeLines.contains(line), "root row must belong to this list")
            Swag.assert(not retained.contains(line.index), "root rows must be unique")
            discard retained.add(line.index)
        }

        let position = .scrollWnd.scrollPosition()
        let first    = .firstVisibleLineIndex()
        let anchor   = .retainedRowNear(first, ref retained)
        let offset   = first < .lines.count ? position.y - cast(f32, first) * .lineHeight() : 0
        let focus    = .identityAtRow(.focusIndex)
        let keyStart = .identityAtRow(.listView.keyRangeAnchor)
        let hot      = .identityAtRow(.hotIndex)
        let left     = .identityAtRow(.leftIndex)
        let drop     = .identityAtRow(.dropMarkIndex)
        let selected = .selModel.selectedCount()
        let checked  = .checkModel.selectedCount()

        .lines.clear()
        for index in reversed(.toFreeLines.count)
        {
            let root = unwrap .toFreeLines[index]
            if not retained.contains(root.index)
            {
                .forgetRowState(root)
                .toFreeLines.deleteAtUnordered(index)
            }
        }

        .collectVisibleLines(ref .lines, roots)
        .mapIndexes()
        .restoreKeyboardRows(focus, keyStart)
        .hotIndex      = .visibleRowForIdentity(hot)
        .leftIndex     = .visibleRowForIdentity(left)
        .dropMarkIndex = .visibleRowForIdentity(drop)
        if .dropMarkIndex == Swag.U32.Max
        {
            .dropMark = .None
        }

        .computeLayout()
        let row = .visibleRowForIdentity(anchor)
        .scrollWnd.setScrollPos(position.x, row == Swag.U32.Max ? position.y : cast(f32, row) * .lineHeight() + offset)
        .invalidate()

        if selected != .selModel.selectedCount()
        {
            .sigSelectionChanged.call(me)
        }

        if checked != .checkModel.selectedCount()
        {
            .sigCheckedChanged.call(me)
        }
    }

    // Removes all retained or virtual rows and clears selection, checks, and focus.
    mtd clear()
        where ends .sections
        where drops ListLine
    {
        .lines.clear()
        .toFreeLines.clear()
        .turningLine   = null
        .leftIndex     = Swag.U32.Max
        .hotIndex      = Swag.U32.Max
        .dropMarkIndex = Swag.U32.Max
        .dropMark      = .None
        .virtualCount  = 0
        .isVirtual     = false
        .sections.clear()
        .idxLineToIdxList.clear()
        .nextLineIndex = 0
        .focusIndex    = Swag.U32.Max
        .selModel.clear()
        .checkModel.clear()
        if .listView != null
        {
            .listView.keyRangeAnchor = Swag.U32.Max
        }

        if .scrollWnd != null
        {
            .computeLayout()
        }
    }

    // Adds a named column to the list header.
    //
    // `align` sets the title where the column's cells stand; a column of figures set to the
    // right carries its title on the right too.
    mtd addColumn(name: string, width: f32 = 100, icon: Icon = {}, align = StringHorzAlignment.Left)
        where .header keeps icon.imageList
        where ends any Header.items
    {
        Swag.assert((.header != null))
        .header.addColumn(name, width, icon, align)
    }

    // Sets the sentence an empty list shows, faint, where its rows would be; empty shows nothing.
    mtd setEmptyText(text: string)
    {
        if .emptyText == text
        {
            return
        }

        .emptyText = text
        .listView.invalidate()
    }

    // Changes one header column width.
    mtd setColumnWidth(idx: u32, width: f32)
    {
        Swag.assert((.header != null))
        .header.setItemWidth(idx, width)
    }

    // Switches to virtual mode with `count` logical rows.
    //
    // Assign [[Gui.ListCtrl.onFillVirtualLine]] before painting a non-empty virtual list.
    mtd setVirtualCount(count: u32)
        where ends .sections
        where drops ListLine
    {
        .clear()
        .isVirtual    = true
        .virtualCount = count
        .computeLayout()
    }

    // Names runs of the virtual rows, each by a label of one line above its first row.
    //
    // The label of the run in view stays at the top of the viewport until the next one reaches it.
    // Labels are not rows: every row keeps its index, and the keyboard and the pointer pass over
    // them. Give the sections in ascending row order, or none to show the rows undivided.
    // [[Gui.ListCtrl.setVirtualCount]] removes them.
    mtd setVirtualSections(sections: [..] const ListSection)
        where ends .sections
    {
        Swag.assert(.isVirtual)
        var same = sections.count == .sections.count
        for ref section, index in sections
        {
            Swag.assert(section.firstRow < .virtualCount, "section row is out of range")
            Swag.assert(index == 0 or sections[index - 1].firstRow < section.firstRow, "sections must be in ascending row order")
            same = same and
                   .sections[index].firstRow == section.firstRow and
                   .sections[index].title == section.title
        }

        if same
        {
            return
        }

        .sections = sections
        .computeLayout()
    }

    // Returns the sections of the virtual rows, borrowed until the rows or the sections change.
    mtd const virtualSections()->[..] const ListSection => .sections.toSlice()

    // Adds virtual rows after the existing rows, keeping their focus, selection and scroll position.
    mtd extendVirtualCount(count: u32)
    {
        Swag.assert(.isVirtual)
        if count > .virtualCount
        {
            .virtualCount = count
            .computeLayout()
        }
    }

    // Updates the virtual row count while preserving state for indices still in range.
    mtd updateVirtualCount(count: u32)
        where ends .sections
    {
        Swag.assert(.isVirtual)
        if count == .virtualCount
        {
            return
        }

        if count < .virtualCount
        {
            .selModel.unselectRange(count, Swag.U32.Max)
            if .focusIndex >= count
            {
                .focusIndex = Swag.U32.Max
            }

            if .hotIndex >= count
            {
                .hotIndex = Swag.U32.Max
            }

            if .leftIndex >= count
            {
                .leftIndex = Swag.U32.Max
            }

            if .dropMarkIndex >= count
            {
                .dropMarkIndex = Swag.U32.Max
                .dropMark      = .None
            }

            if .listView.keyRangeAnchor >= count
            {
                .listView.keyRangeAnchor = Swag.U32.Max
            }

            while not .sections.isEmpty() and .sections.backPtr().firstRow >= count
            {
                .sections.removeBack()
            }
        }

        .virtualCount = count
        .computeLayout()
    }

    // Returns the first visible row index, or `Swag.U32.Max` when empty.
    mtd firstVisibleLineIndex()->u32
    {
        let lc  = .lineCount()
        let idx = .rowAtSlot(cast(u32, (.listView.scrollPos.y / .lineHeight()))).row
        if idx >= lc
        {
            return Swag.U32.Max
        }

        return idx
    }

    // Returns the last visible row index, or `Swag.U32.Max` when empty.
    mtd lastVisibleLineIndex()->u32
    {
        let lc = .lineCount()
        if lc == 0
        {
            return Swag.U32.Max
        }

        let viewRect = .listView.paddedClientRect()
        var y        = .listView.scrollPos.y + viewRect.height
        if y <= 0
        {
            return .rowAtSlot(cast(u32, (.listView.scrollPos.y / .lineHeight()))).row
        }

        y = Math.max(y - Math.ConstF32.Epsilon, 0)
        let slot = .rowAtSlot(cast(u32, (y / .lineHeight())))
        let idx  = slot.label and slot.row > 0 ? slot.row - 1 : slot.row
        if idx >= lc
        {
            return cast(u32, lc) - 1
        }

        return idx
    }

    // Scrolls enough to make the row at `idx` fully visible.
    mtd ensureVisibleLine(idx: u32)
    {
        Swag.assert(idx < .lineCount())

        let lineHeight    = .lineHeight()
        let viewHeight    = .listView.paddedClientRect().height
        let lineTop       = .rowSlot(idx) * lineHeight
        let lineBottom    = lineTop + lineHeight
        let sc            = .scrollWnd.scrollPosition()
        let visibleBottom = sc.y + viewHeight

        // The pinned label covers the first line of the viewport.
        let covered = .sectionsUpTo(idx) ? lineHeight : 0

        if lineTop >= sc.y + covered and lineBottom <= visibleBottom
        {
            return
        }

        var y = lineTop - covered
        if lineBottom > visibleBottom
        {
            y = lineBottom - viewHeight
        }

        .scrollWnd.setScrollPos(sc.x, y)
    }

    // Returns the retained row with keyboard focus, or `null` in virtual mode or without focus.
    mtd const focusedLine()->maybe *ListLine
    {
        if .focusIndex >= .lines.count
        {
            return null
        }

        return .lines[.focusIndex]
    }

    // Moves keyboard focus to one row without changing selection.
    mtd setFocusedIndex(index: u32, ensureVisible = true)
    {
        Swag.assert(index < .lineCount(), "list row index is out of range")
        if not .isVirtual and not .lines[index]!.acceptsSelection()
        {
            return
        }

        if .focusIndex == index
        {
            return
        }

        .listView.keyRangeAnchor = Swag.U32.Max
        .focusIndex = index
        if ensureVisible
        {
            .ensureVisibleLine(index)
        }

        .invalidate()
    }

    // Clears the keyboard-focused row without changing selection.
    mtd clearFocusedLine()
    {
        if .focusIndex == Swag.U32.Max
        {
            return
        }

        .listView.keyRangeAnchor = Swag.U32.Max
        .focusIndex = Swag.U32.Max
        .invalidate()
    }

    // Returns the retained rows currently selected, or an empty array in virtual mode.
    mtd const selectedLines()->Array!{maybe *ListLine}
    {
        var result: #returntype
        if .isVirtual or .selModel.isEmpty()
        {
            return result
        }

        for i in .selModel
        {
            let res = .idxLineToIdxList.tryFind(i)
            if not res
            {
                continue
            }

            result.add(.lines[res.value])
        }

        return result
    }

    // Returns the retained rows currently checked, or an empty array in virtual mode.
    mtd const checkedLines()->Array!{maybe *ListLine}
    {
        var result: #returntype
        if .isVirtual or .checkModel.isEmpty()
        {
            return result
        }

        for i in .checkModel
        {
            let res = .idxLineToIdxList.tryFind(i)
            if not res
            {
                continue
            }

            result.add(.lines[res.value])
        }

        return result
    }

    // Returns how many rows [[Gui.ListCtrl.isLineSelected]] reports as selected.
    //
    // The answer comes from the selection itself, without visiting the unselected rows, so a
    // virtual list of a million rows answers as fast as a short one. A retained row that stays
    // selected under a collapsed parent is hidden, and is not counted.
    mtd const selectedLineCount()->u32
    {
        if .isVirtual
        {
            return cast(u32, .selModel.selectedCount())
        }

        var result: u32
        for index in .selModel where .idxLineToIdxList.contains(index)
        {
            result += 1
        }

        return result
    }

    // Returns the first selected retained row, or null in virtual mode or without a selection.
    //
    // This is the selected row of a single-selection list.
    mtd const selectedLine()->maybe *ListLine
    {
        if .isVirtual or .selModel.isEmpty()
        {
            return null
        }

        let range = .selModel.ranges()[0]
        let res   = .idxLineToIdxList.tryFind(range.start)
        if not res
        {
            return null
        }

        return .lines[res.value]
    }

    private mtd mapIndexes()
    {
        .idxLineToIdxList.clear()
        for l, idx in .lines
        {
            .idxLineToIdxList.add(l!.index, cast(u32, idx))
        }
    }

    private mtd const identityAtRow(index: u32)->u32
    {
        return index < .lines.count ? .lines[index]!.index : Swag.U32.Max
    }

    private mtd const visibleRowForIdentity(identity: u32)->u32
    {
        return .idxLineToIdxList.tryFind(identity)?.value orelse Swag.U32.Max
    }

    // Follows the focused row and the start of the range that Shift extends to where they are now.
    private mtd restoreKeyboardRows(focus, keyStart: u32)
    {
        .focusIndex              = .visibleRowForIdentity(focus)
        .listView.keyRangeAnchor = .visibleRowForIdentity(keyStart)
    }

    private mtd const retainedRowNear(first: u32, retained: *const HashSet!{u32})->u32
    {
        if first >= .lines.count
        {
            return Swag.U32.Max
        }

        // Prefer content after a removed anchor, then look back toward the start of the list.
        var before = Swag.U32.Max
        for item, index in .lines
        {
            let line = unwrap item
            var root = line
            while root.parent
            {
                root = root.parent
            }

            if retained.contains(root.index)
            {
                if index >= first
                {
                    return line.index
                }

                before = line.index
            }
        }

        return before
    }

    private mtd forgetRowState(line: *ListLine)
    {
        .selModel.unselect(line.index)
        .checkModel.unselect(line.index)
        if .turningLine == line
        {
            .turningLine = null
            .app().animator.cancel(.listView, AnimationChannel.from("Gui.List.Turn"))
        }

        for child in line.lines
        {
            .forgetRowState(unwrap child)
        }
    }

    private mtd collectVisibleLines(result: *Array!{maybe *ListLine}, lines: [..] const maybe *ListLine)
    {
        var folded = false
        for lIt in lines
        {
            let l = unwrap lIt
            if l.sectionHeading
            {
                folded = l.sectionFold == .Folded
            }
            else if folded
            {
                continue
            }

            result.add(l)
            if l.expanded
            {
                .collectVisibleLines(result, l.lines.toSlice())
            }
        }
    }

    private mtd sort(column: u32, descending: bool, toSort: *Array!{maybe *ListLine})
    {
        func sortFunc(column: u32, descending: bool, a, b: maybe *ListLine)->s32
        {
            if not a or not b
            {
                return 0
            }

            let it0   = a.itemAt(column)
            let it1   = b.itemAt(column)
            let sort0 = it0.sortKey.isEmpty() ? ref it0.name.text : ref it0.sortKey
            let sort1 = it1.sortKey.isEmpty() ? ref it1.name.text : ref it1.sortKey
            var res   = Text.compareNames(deref sort0, deref sort1)
            if descending
            {
                res *= -1
            }

            return res
        }

        let cb = func|list = me, column, descending|(a, b: maybe *ListLine)->s32
        {
            if not a or not b
            {
                return 0
            }

            let compareLines = list.compareLines
            if compareLines
            {
                return compareLines(a, b, column, descending)
            }

            if a.parent != b.parent
            {
                if a.isParentOf(b)
                {
                    return -1
                }

                if b.isParentOf(a)
                {
                    return 1
                }

                var a1: *ListLine = a
                var b1: *ListLine = b
                while a1.level > b1.level
                {
                    a1 = unwrap a1.parent
                }

                while b1.level > a1.level
                {
                    b1 = unwrap b1.parent
                }

                while a1.parent != b1.parent
                {
                    a1 = unwrap a1.parent
                    b1 = unwrap b1.parent
                }

                return sortFunc(column, descending, a1, b1)
            }

            return sortFunc(column, descending, a, b)
        }

        toSort.sort(cb)
    }

    // Sorts the visible rows by the cells of `column`.
    //
    // Without [[Gui.ListCtrl.compareLines]], each row keeps its place under its parent and is
    // ordered among its siblings by sort key, or by label, in natural order; a custom comparison
    // orders the visible rows directly. When `persistent` is true, the header shows the sort
    // marker. A virtual list is left unchanged.
    mtd sort(column: u32, descending = false, persistent = false)
    {
        if .isVirtual
        {
            return
        }

        // The focus is a position: remember its row and find it again once the rows moved.
        let focus    = .identityAtRow(.focusIndex)
        let keyStart = .identityAtRow(.listView.keyRangeAnchor)
        .sort(column, descending, ref .lines)
        .mapIndexes()
        .restoreKeyboardRows(focus, keyStart)

        if .header != null and persistent
        {
            .header.setSortIndicator(column, descending ? .Descending : .Ascending)
        }

        .invalidate()
    }

    // Sorts the rows again by the column and direction the header shows, or by the first column.
    mtd sort()
    {
        if .header != null and .header.sortDirection != .None
        {
            .sort(.header.sortColumn, .header.sortDirection == .Descending)
        }
        else
        {
            .sort(0, false)
        }
    }

    // Expands `line`, showing its child rows, and emits [[Gui.ListCtrl.sigExpanded]].
    mtd expand(line: *ListLine)
        where .lines keeps line.lines
        where .lines keeps line.parent
        where .turningLine keeps line
    {
        if not line.canExpand() or line.expanded
        {
            return
        }

        if .isVirtual
        {
            .sigExpanded.call(me, line)
            return
        }

        line.expanded = true
        .sigExpanded.call(me, line)
        .turnMark(line)

        if .header != null and .header.sortDirection != .None
        {
            .sort(.header.sortColumn, .header.sortDirection == .Descending, ref line.lines)
        }

        let res = .idxLineToIdxList.tryFind(line.index)
        if not res
        {
            return
        }

        let lineRow = res.value

        var toInsert: Array!{maybe *ListLine}
        .collectVisibleLines(ref toInsert, line.lines.toSlice())
        if toInsert.count
        {
            let focus    = .identityAtRow(.focusIndex)
            let keyStart = .identityAtRow(.listView.keyRangeAnchor)
            .lines.insertAt(cast(u64, (lineRow + 1)), toInsert.toSlice())
            .mapIndexes()
            .restoreKeyboardRows(focus, keyStart)
        }

        .computeLayout()
    }

    // Collapses `line`, hiding its descendant rows, and emits [[Gui.ListCtrl.sigCollapsed]].
    //
    // A keyboard focus inside the hidden rows moves to `line`, which becomes the only selected row
    // unless the list has [[Gui.ListFlags.DetachedFocus]].
    mtd collapse(line: *ListLine)
        where .turningLine keeps line
    {
        if not line.canExpand() or not line.expanded
        {
            return
        }

        if .isVirtual
        {
            .sigCollapsed.call(me, line)
            return
        }

        line.expanded = false
        .sigCollapsed.call(me, line)
        .turnMark(line)

        let res = .idxLineToIdxList.tryFind(line.index)
        if not res
        {
            return
        }

        // The rows below 'line' that show its descendants. A child created since it expanded has none.
        let lineRow = res.value
        var endRow  = lineRow + 1
        while endRow < .lines.count and line.isParentOf(unwrap .lines[endRow])
        {
            endRow += 1
        }

        let hidesFocus = .focusIndex > lineRow and .focusIndex < endRow
        if endRow > lineRow + 1
        {
            let focus    = .identityAtRow(.focusIndex)
            let keyStart = .identityAtRow(.listView.keyRangeAnchor)
            .lines.removeAtOrdered(cast(u64, lineRow + 1), cast(u64, endRow - lineRow - 1))
            .mapIndexes()
            .restoreKeyboardRows(focus, keyStart)
        }

        if hidesFocus
        {
            .focusIndex = lineRow
            if not .listFlags.has(.DetachedFocus)
            {
                .unselectAll()
                .selectLine(lineRow)
            }
        }

        .computeLayout()
    }

    // Collapses every row of the hierarchy, those of a folded section included.
    mtd collapseAll()
    {
        func collapseRec(sl: [..] maybe *ListLine)
        {
            for lIt in sl
            {
                let l = unwrap lIt
                l.expanded = false
                collapseRec(l.lines.toSlice())
            }
        }

        var index = 0_u64
        while index < .lines.count
        {
            let line = unwrap .lines[index]
            if line.expanded
            {
                .collapse(line)
            }

            index += 1
        }

        collapseRec(.toFreeLines.toSlice())
        .computeLayout()
    }

    // Expands `line` when it is collapsed, and collapses it otherwise.
    mtd toggleExpand(line: *ListLine)
        where .lines keeps line.lines
        where .lines keeps line.parent
        where .turningLine keeps line
        where .lines keeps line
    {
        if line.expanded
        {
            .collapse(line)
        }
        else
        {
            .expand(line)
        }
    }
}

internal impl ListCtrl
{
    // Rows and section labels share one column of equal lines. The slot of a row is its place
    // among them; the label of section `n` stands `n` slots after the index of its first row.
    mtd const slotCount()->u32       => .lineCount() + cast(u32, .sections.count)
    mtd const rowSlot(row: u32)->u32 => row + .sectionsUpTo(row)

    // Counts the sections that start at `row` or before it.
    mtd const sectionsUpTo(row: u32)->u32
    {
        var low  = 0_u32
        var high = cast(u32, .sections.count)
        while low < high
        {
            let middle = (low + high) / 2
            if .sections[middle].firstRow <= row
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Counts the sections whose label stands at `slot` or before it.
    mtd const sectionsUpToSlot(slot: u32)->u32
    {
        var low  = 0_u32
        var high = cast(u32, .sections.count)
        while low < high
        {
            let middle = (low + high) / 2
            if .sections[middle].firstRow + middle <= slot
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns the row at `slot`, or for a label the first row it names.
    mtd const rowAtSlot(slot: u32)->struct {row: u32, label: bool}
    {
        let passed = .sectionsUpToSlot(slot)
        if passed and .sections[passed - 1].firstRow + passed - 1 == slot
        {
            return {row: slot + 1 - passed, label: true}
        }

        return {row: slot - passed, label: false}
    }

    // Returns the section pinned at the top of the viewport and where its label ends there: the
    // label that follows pushes it out. The index is `Swag.U32.Max` when none is pinned.
    mtd pinnedSection()->struct {index: u32, bottom: f32}
    {
        let height = .lineHeight()
        let scroll = Math.max(.listView.scrollPos.y, 0)
        let passed = .sectionsUpToSlot(cast(u32, scroll / height))
        if not passed
        {
            return {index: Swag.U32.Max, bottom: 0}
        }

        var bottom = height
        if passed < .sections.count
        {
            let next = cast(f32, .sections[passed].firstRow + passed) * height - scroll
            bottom = Math.min(bottom, next)
        }

        return {index: passed - 1, bottom: bottom}
    }
}

private impl ListCtrl
{
    // Fills `line` with the virtual row at `index`, and reports whether it shows a disclosure mark.
    mtd fillExpandable(index: u32, line: *ListLine)->bool
    {
        if not .isVirtual or index >= .virtualCount or not .onFillVirtualLine
        {
            return false
        }

        .onFillVirtualLine(me, line, index)
        line.index = index
        return line.canExpand() and not line.canCheck
    }

    mtd const skipSectionHeadings(index: u32, forward: bool)->u32
    {
        if .isVirtual
        {
            return index
        }

        // A detached focus is drawn on its row, so it stops only where a row can be chosen.
        let detached = .listFlags.has(.DetachedFocus)
        var row      = cast(s64, index)
        while row >= 0 and row < cast(s64, .lines.count)
        {
            let line = unwrap .lines[row]
            if not line.sectionHeading and not (detached and line.separator)
            {
                return cast(u32, row)
            }

            row += forward ? 1 : -1
        }

        return Swag.U32.Max
    }

    // Returns the first row from `start`, wrapping around, whose first cell starts with `prefix`, or
    // `Swag.U32.Max` when no selectable row does. Case does not matter.
    mtd const rowStartingWith(prefix: string, start: u32)->u32
    {
        for step in .lines.count
        {
            let row  = (start + step) % .lines.count
            let line = unwrap .lines[row]
            if not line.acceptsSelection()
            {
                continue
            }

            for item in line.items where item!.column == 0 and Utf8.startsWith(item.name.text.toSlice(), prefix, .UnicodeNoCase)
            {
                return cast(u32, row)
            }
        }

        return Swag.U32.Max
    }

    // Moves the hot row to `idx`: its ground comes in while the one of the row it leaves goes out.
    mtd moveHot(idx: u32)
    {
        if idx == .hotIndex
        {
            return
        }

        .leftIndex    = .hotIndex
        .leftPresence = .hotPresence
        .hotIndex     = idx
        .hotPresence  = 0
        .listView.invalidate()

        if not .surface or .app().isReducedMotion()
        {
            .hotPresence  = 1
            .leftPresence = 0
            return
        }

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        let animator = ref .app().animator
        discard animator.animateF32(.listView, AnimationChannel.from("Gui.List.Hot"), 0, 1, func(view, value) { view.list.hotPresence = value }, options)
        options.easing = .Linear
        discard animator.animateF32(.listView, AnimationChannel.from("Gui.List.Left"), .leftPresence, 0, func(view, value) { view.list.leftPresence = value }, options)
    }

    // Turns the disclosure mark of `line` toward its new state, a quarter turn over a quick beat.
    mtd turnMark(line: *ListLine)
    {
        if not .surface or .app().isReducedMotion()
        {
            .turningLine = null
            return
        }

        let destination = line.expanded ? 1_f32 : 0
        .turningLine = line
        .turn        = 1 - destination

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut

        let list = me
        discard .app().animator.animateF32(.listView,
                                           AnimationChannel.from("Gui.List.Turn"),
                                           .turn,
                                           destination,
                                           func(view, value)
                                           {
                                               view.list.turn = value
                                           },
                                           options,
                                           func|list, line|(result)
                                           {
                                               if result == .Completed and list.turningLine == line
                                               {
                                                   list.turningLine = null
                                               }
                                           })
    }
}
