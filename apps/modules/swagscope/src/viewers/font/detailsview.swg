#global internal
#global namespace Viewers.Typeface

using Core, Pixel, Gui

// How a line of the detail panel reads.
enum DetailKind
{
    Reading     // A label and its value; a row naming a command opens it.
    Heading     // The name of the rows that follow.
    Note        // A sentence across the panel.
}

// One line of the detail panel.
struct DetailRow
{
    label, value: String
    kind:         DetailKind
    command:      string = ""     // Command the row runs, or empty for a plain reading.
    argument:     String          // The one argument that command takes.
}

// The content of the detail panel: a named subject and what is known of it.
struct DetailPage
{
    title, caption: String
    glyph:          GlyphDetails     // The subject, when it is a glyph; its outline is drawn over the rows.
    hasGlyph:       bool
    rows:           Array!{DetailRow}
}

impl DetailPage
{
    mtd addHeading(label: string)
        where ends .rows
    {
        .rows.add({label: label, kind: DetailKind.Heading})
    }

    mtd addNote(label: string)
        where ends .rows
    {
        .rows.add({label: label, kind: DetailKind.Note})
    }

    mtd addReading(label, value: string)
        where ends .rows
    {
        .rows.add({label: label, value: value})
    }

    mtd addLink(label, value: string, command: string, argument: string)
        where ends .rows
    {
        .rows.add({label: label, value: value, command: command, argument: argument})
    }

    // Writes the page as text to paste elsewhere, one tab between a label and its value.
    mtd const report()->String
    {
        var result = Format.toString("%\n%\n", .title, .caption)
        for row in .rows
        {
            switch #complete row.kind
            {
            case .Reading: result += Format.toString("%\t%\n", row.label, row.value)
            case .Heading: result += Format.toString("\n%\n", row.label)
            case .Note:    result += Format.toString("%\n", row.label)
            }
        }

        return result
    }
}

private const NoRow = Swag.U64.Max

// The rows of the panel, which scroll under its title. Only the rows in view are drawn, so a page
// of a large ideographic face costs what a short one does.
struct DetailRows
{
    using wnd: Wnd

    late
    {
        scroll: *ScrollWnd
        owner:  *DetailsView
    }

    drawing: GlyphDrawing     // Outline of the page's glyph, fitted to the width of the rows.
    hover:   u64 = NoRow
    chosen:  u64 = NoRow
}

// The panel that explains a glyph, the coverage of the face, or the characters missing from a text.
struct DetailsView
{
    using wnd: Wnd

    late
    {
        rows:  *DetailRows
        copy:  *IconButton
        close: *IconButton
    }

    page:  DetailPage
    ready: bool
}

// Height the outline of a glyph takes over the rows.
const DrawingHeight = 256.0_f32

private const DetailPitch = 26.0

impl DetailsView
{
    func create(parent: *Wnd)->*DetailsView
        where ends parent.children
    {
        with let result = Wnd.create!{DetailsView}(parent, "scope.font.details", {})
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
        }

        with result.close = Viewer.createReadingButton(result, .WndClose)
        {
            .dockStyle  = .None
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.font.details.close") }
        }

        with result.copy = Viewer.createReadingButton(result, .Copy)
        {
            .dockStyle  = .None
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.font.details.copy") }
        }

        with let scroll = Wnd.create!{ScrollWnd}(result, "scope.font.details.scroll", {})
        {
            .updateFlags(.TransparentBars | .DisableHorizontal)
        }

        with result.rows = scroll.createView!{DetailRows}()
        {
            .scroll          = scroll
            .owner           = result
            .backgroundStyle = .Transparent
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing
        }

        result.ready = true
        result.retranslate()
        return result
    }

    // Replaces what the panel shows and starts it from its first row.
    mtd present(page: #move DetailPage)
    {
        .page        = #move page
        .rows.hover  = NoRow
        .rows.chosen = NoRow
        .rows.toolTip.clear()
        .arrange()
        .rows.fitDrawing()
        .rows.scroll.setScrollPos(0, 0)
        .invalidate()
    }

    mtd retranslate()
    {
        .copy.toolTip  = texts().ui_CopyReadings
        .close.toolTip = texts().ui_CloseDetails
    }

    private mtd titleFont()->*Font   => .theme().createDefaultFont(.themeMetrics().infoSheet_TitleFontSize, .Bold)
    private mtd captionFont()->*Font => .theme().createDefaultFontFs(.themeMetrics().defaultFontSize - 2)

    private mtd arrange()
    {
        if not .ready
        {
            return
        }

        let box  = .clientRect()
        let pad  = .themeMetrics().inspector_Padding
        let side = Viewer.ReadingCellSize
        .close.setPosition({box.width - pad - side, pad - 4, side, side})
        .copy.setPosition({box.width - pad - 2 * side, pad - 4, side, side})

        let top = pad + .titleFont().height + .captionFont().height + pad * 0.5
        .rows.scroll.setPosition({0, top, box.width, Math.max(0, box.height - top - pad * 0.5)})
        .rows.scroll.setScrollSize(0, .rows.rowTop(.page.rows.count))
    }
}

impl IWnd for DetailsView
{
    mtd impl onResizeEvent(_: *ResizeEvent) => .arrange()

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if .ready and evt.kind == .ThemeChanged
        {
            .arrange()
        }

        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let pad     = .themeMetrics().inspector_Padding
        let room    = Math.max(0, .copy.position.x - pad - 4)
        let title   = .titleFont()
        let caption = .captionFont()
        painter.drawString(pad, pad, Painter.elideString(.page.title, title, room), title, colors.text)
        let width = Math.max(0, .clientRect().width - 2 * pad)
        painter.drawString(pad, pad + title.height, Painter.elideString(.page.caption, caption, width), caption, colors.faintText)
    }
}

impl DetailRows
{
    // Returns where row `index` starts in the scrolled content; the count of rows gives its end.
    mtd const rowTop(index: u64)->f32
    {
        let drawing = .owner.page.hasGlyph ? DrawingHeight + 8 : 0.0
        return drawing + cast(f32, index) * DetailPitch
    }

    mtd const rowAt(y: f32)->u64
    {
        let top = .rowTop(0)
        if y < top
        {
            return NoRow
        }

        let index = cast(u64, (y - top) / DetailPitch)
        return index < .owner.page.rows.count ? index : NoRow
    }

    // Fits the outline again, once the scroll bar has taken its share of the width.
    mtd fitDrawing()
    {
        if .owner.page.hasGlyph
        {
            let width = Math.max(1, .clientRect().width - 2 * .themeMetrics().inspector_Padding)
            .drawing = GlyphDrawing.fit(ref .owner.page.glyph, width, DrawingHeight)
        }
    }

    // Names the face's vertical metrics at the ends of their guides, over the outline.
    mtd paintMetricNames(painter: *Painter, x: f32)
    {
        let font   = .theme().createDefaultFontFs(11)
        let colors = .themeColors()
        let glyph  = ref .owner.page.glyph

        for entry in 2
        {
            let text  = entry ? Format.toString(texts().ui_Descender, glyph.descender) : Format.toString(texts().ui_Ascender, glyph.ascender)
            let line  = entry ? .drawing.descender : .drawing.ascender
            let width = Painter.measureString(text, font).width
            painter.drawString(x + .drawing.width - width - 6, font.opticalLineTop(line - 8), text, font, colors.faintText)
        }
    }

    // Runs the command of row `index`, if it has one.
    mtd invoke(index: u64)->bool
    {
        if index >= .owner.page.rows.count or not .owner.page.rows[index].command.count
        {
            return false
        }

        // The command replaces the page the row belongs to.
        let command  = .owner.page.rows[index].command
        let argument = String.from(.owner.page.rows[index].argument)
        .sendCommandEvent(command, [argument.toString()])
        return true
    }

    // Moves the keyboard choice to the next row that opens something, in direction `step`.
    private mtd choose(step: s64)->bool
    {
        let count = cast(s64, .owner.page.rows.count)
        var index = .chosen == NoRow ? (step > 0 ? -1_s64 : count) : cast(s64, .chosen)
        for
        {
            index += step
            if index < 0 or index >= count
            {
                return false
            }

            if .owner.page.rows[index].command.count
            {
                break
            }
        }

        .chosen = cast(u64, index)
        let top    = .rowTop(.chosen)
        let scroll = .scroll.scrollPosition().y
        let height = .scroll.clientRect().height
        if top < scroll
        {
            .scroll.setScrollPos(0, top)
        }
        else if top + DetailPitch > scroll + height
        {
            .scroll.setScrollPos(0, top + DetailPitch - height)
        }

        .invalidate()
        return true
    }

    private mtd paintRow(painter: *Painter, index: u64, width: f32)
    {
        let row     = ref .owner.page.rows[index]
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let pad     = metrics.inspector_Padding
        let bounds  = Math.Rectangle{pad, .rowTop(index), width - 2 * pad, DetailPitch}
        let label   = .theme().createDefaultFont(metrics.defaultFontSize)
        let value   = .theme().createDefaultFontFs(metrics.defaultFontSize - 1)
        let center  = bounds.vertCenter()
        switch #complete row.kind
        {
        case .Heading:
            SectionLabel.paint(me, painter, {bounds.x, bounds.y + 4, bounds.width, bounds.height - 4}, row.label)

        case .Note:
            painter.drawString(bounds.x, label.opticalLineTop(center), Painter.elideString(row.label, label, bounds.width), label, colors.faintText)

        case .Reading:
            let linked = row.command.count != 0
            if linked and (index == .hover or (index == .chosen and .hasFocus()))
            {
                painter.fillRoundRect({bounds.x - 8, bounds.y + 1, bounds.width + 16, bounds.height - 2}, metrics.corner_Chip, metrics.corner_Chip, colors.selection)
            }

            // The value is what the reader came for; the label gives way first.
            let reading    = Painter.elideStringMiddle(row.value, value, row.label.isEmpty() ? bounds.width : bounds.width * 0.62)
            let valueWidth = Painter.measureString(reading, value).width
            let name       = Painter.elideString(row.label, label, Math.max(0, bounds.width - valueWidth - 12))
            painter.drawString(bounds.x, label.opticalLineTop(center), name, label, linked ? colors.link : colors.softText)
            painter.drawString(bounds.right() - valueWidth, value.opticalLineTop(center), reading, value, colors.text)
        }
    }

    // Shows the whole text of a row under the pointer, which the panel may have cut.
    private mtd pointAt(index: u64)
    {
        if index == .hover
        {
            return
        }

        .hover = index
        .toolTip.clear()
        if index != NoRow and .owner.page.rows[index].kind != .Heading
        {
            let row = ref .owner.page.rows[index]
            .toolTip = row.value.isEmpty() ? row.label : Format.toString("% · %", row.label, row.value)
        }

        .invalidate()
    }
}

impl IWnd for DetailRows
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        // The rows are sized while they are created, before they know their panel.
        if .owner != null
        {
            .fitDrawing()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let box     = .clientRect()
        let offset  = .scrollPos.y
        let pad     = .themeMetrics().inspector_Padding
        painter.setParams(.Antialiased)
        if .owner.page.hasGlyph and offset < DrawingHeight
        {
            let radius = .themeMetrics().corner_Control
            painter.fillRoundRect({pad, 0, box.width - 2 * pad, DrawingHeight}, radius, radius, colors.ground)
            if .drawing.shown
            {
                .drawing.paint(painter, pad, 0, colors.text, colors.raised, colors.line, colors.arc)
                .paintMetricNames(painter, pad)
            }
            else
            {
                let font  = .theme().createDefaultFont(.themeMetrics().defaultFontSize)
                let text  = texts().ui_NoOutline
                let width = Painter.measureString(text, font).width
                painter.drawString((box.width - width) * 0.5, font.opticalLineTop(DrawingHeight * 0.5), text, font, colors.faintText)
            }
        }

        let count = .owner.page.rows.count
        let first = cast(u64, Math.max(0, offset - .rowTop(0)) / DetailPitch)
        let last  = Math.min(count, cast(u64, Math.ceil(Math.max(0, offset + box.height - .rowTop(0)) / DetailPitch)))
        for index in Math.min(first, last) until last
        {
            .paintRow(painter, index, box.width)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        evt.accepted = false
        let index = .rowAt(.surfaceToLocal(evt.surfacePos).y + .scrollPos.y)
        switch evt.kind
        {
        case .Move:
            .pointAt(index)

        case .Leave:
            .pointAt(NoRow)

        case .Pressed where evt.button == .Left:
            .setFocus()
            evt.accepted = true

        case .Released where evt.button == .Left:
            evt.accepted = .invoke(index)

        default:
            break
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        if evt.modifiers == .Control and evt.key == .C
        {
            evt.accepted = true
            .sendCommandEvent("scope.font.details.copy")
            return
        }

        if evt.modifiers != .None
        {
            return
        }

        evt.accepted = true
        let page = Math.max(.clientRect().height - DetailPitch, DetailPitch)
        switch evt.key
        {
        case .Up where .choose(-1):  break
        case .Down where .choose(1): break
        case .Up:                    .scroll.setScrollPos(0, .scrollPos.y - DetailPitch)
        case .Down:                  .scroll.setScrollPos(0, .scrollPos.y + DetailPitch)
        case .PageUp:                .scroll.setScrollPos(0, .scrollPos.y - page)
        case .PageDown:              .scroll.setScrollPos(0, .scrollPos.y + page)
        case .Home:                  .scroll.setScrollPos(0, 0)
        case .End:                   .scroll.setScrollPos(0, .rowTop(.owner.page.rows.count))
        case .Return:                evt.accepted = .invoke(.chosen)
        default:                     evt.accepted = false
        }
    }
}

private const DetailPageNode = Accessibility.NodeId{.Grid, 0}

impl Accessibility.ISource for DetailRows
{
    // Describes the panel and the rows in view; a row that opens something is a button.
    mtd impl snapshot()->Array!{Accessibility.Node}
    {
        var result: #returntype
        let page = ref .owner.page
        var root = Accessibility.Node{id: DetailPageNode, parent: DetailPageNode, name: page.title,
                                      bounds: .localToSurface(.clientRect()), value: page.caption}
        root.actions = .Focus | .Copy
        if .hasFocus() and .chosen == NoRow
        {
            root.state = .Focused
        }

        result.add(#move root)
        for ref row, index in page.rows
        {
            let place = Math.Rectangle{0, .rowTop(index) - .scrollPos.y, .clientRect().width, DetailPitch}
            let local = Math.Rectangle.intersect(.clientRect(), place)
            if local.isEmpty()
            {
                continue
            }

            var node = Accessibility.Node{id: {row.command.count ? .Button : .Row, index}, parent: DetailPageNode,
                                          name: row.label, bounds: .localToSurface(local), value: row.value}
            if row.command.count
            {
                node.actions = .Invoke
                if index == .chosen
                {
                    node.state = .hasFocus() ? .Selected | .Focused : .Selected
                }
            }

            result.add(#move node)
        }

        return result
    }

    mtd impl perform(id: Accessibility.NodeId, action: Accessibility.Action)->bool
    {
        if .isPendingDestroy or not .isVisible() or not .isEnabled()
        {
            return false
        }

        if id == DetailPageNode
        {
            if action == .Focus
            {
                .setFocus()
                return true
            }

            if action == .Copy
            {
                .sendCommandEvent("scope.font.details.copy")
                return true
            }

            return false
        }

        return id.role == .Button and action == .Invoke and .invoke(id.address)
    }
}
