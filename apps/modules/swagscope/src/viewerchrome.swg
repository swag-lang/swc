using Core, Pixel, Gui

// The name of the file a view shows, followed by the cross that closes it.
//
// A single view sets it in the strip, centred, as a quiet chip holding the name and its cross; a
// grid cell sets it at the start of its foot, the reading line or the Explorer's, in the shape of
// the same chip without its ground. Either way the cross follows the name it closes.
//
// In a grid the chip of the active cell has an outline. Its faint name and transparent ground
// keep the keyboard focus mark distinct from the selected tab in the strip.
struct ViewerFileCaption
{
    using wnd:  Wnd
    framed:     bool
    cell:       bool
    active:     bool
    icon:       Icon
    late title: *Label
    late close: *IconButton
}

impl IWnd for ViewerFileCaption
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let area    = .clientRect()
        if .framed
        {
            let corner = .themeMetrics().corner_Chip
            painter.setAntialiased(true)
            painter.fillRoundRect(area, corner, corner, .themeColors().raised)
        }
        else if .cell and .active
        {
            paintActiveCellOutline(painter, me, area)
        }

        if .icon.isValid()
        {
            let colors = .themeColors()
            let ink    = .framed ? colors.softText : colors.faintText
            .icon.paint(painter, .frameLeading(), Math.round(area.vertCenter() - .icon.sizeY * 0.5), ink)
        }
    }
}

impl ViewerFileCaption
{
    const CloseSize    = 20.0     // Side of the cross after the name.
    const CloseGap     = 4.0      // Air between the name and its cross.
    const FrameLeading = 10.0     // Air before the name inside the chip.

    func create(parent: *Wnd)->*ViewerFileCaption
    {
        let metrics = parent.themeMetrics()
        let result  = Wnd.create!{ViewerFileCaption}(parent, "scope.file.caption")
        result.backgroundStyle = .Transparent
        result.wndFlags.add(.TopMost)
        result.hide()
        with result.title = Label.create(result, "", flags: .SecondaryText | .Ellipsis)
        {
            .style.setFont(parent.theme().createDefaultFont(metrics.wnd_TitleFontSize), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        result.close = createViewCloseButton(result)
        return result
    }

    mtd setFile(path, name: string, icon: Icon = {})
        where .icon.imageList keeps icon
    {
        if .icon != icon
        {
            .icon = icon
            .invalidate()
        }

        if .title.text() != name
        {
            .title.setText(name)
        }

        .title.toolTip = path
    }

    // Sets the chip of a grid cell: the shape of the strip's chip, without its ground.
    mtd setCell(cell: bool)
    {
        if .cell != cell
        {
            .cell = cell
            .invalidate()
        }
    }

    // Outlines the chip of the active cell of a grid, or takes the outline away.
    mtd markActive(active: bool)
    {
        if .active != active
        {
            .active = active
            .invalidate()
        }
    }

    // Sets the name on its chip in label ink, or bare in the faint ink of the line around it.
    mtd setFramed(framed: bool)
    {
        if .framed == framed
        {
            return
        }

        .framed = framed

        // On the raised chip the cross's hover steps one shade further, or it would not show.
        if framed
        {
            .title.updateFlags(remove: .SecondaryText)
            .close.style.setStyleSheetColors("btnIcon_HotBk $pressed")
        }
        else
        {
            .title.updateFlags(add: .SecondaryText)
            .close.style.clearStyleSheetColors()
        }

        .invalidate()
    }

    // Returns the width the name, its cross and the chip around them want, at most `room`.
    mtd widthFor(room: f32)->f32
    {
        let text  = .title.text()
        let font  = .title.font().regular orelse .theme().createDefaultFont(.themeMetrics().wnd_TitleFontSize)
        let width = Painter.measureStringSnapped(text, font, deviceScale: .deviceScale())
        return Math.min(Math.max(room, 0), Math.ceil(width) + .leadingRoom() + .trailingRoom())
    }

    // Places the caption with the cross right after the name; a short room ends the name in an
    // ellipsis and keeps the cross.
    mtd place(x, centerY, width: f32)
    {
        let size = ViewerWorkspace.ViewTitleHeight
        .setPosition({Math.round(x), Math.round(centerY - size * 0.5), width, size}, computeLayout: false)

        let leading = .leadingRoom()
        if .close.isLocallyVisible()
        {
            let crossX = Math.max(width - .frameTrailing() - CloseSize, leading)
            .close.setPosition({crossX, Math.round((size - CloseSize) * 0.5), CloseSize, CloseSize}, computeLayout: false)
        }

        .title.setPosition({leading, 0, Math.max(width - .trailingRoom() - leading, 0), size}, computeLayout: false)
    }

    // The chip keeps as much air after the cross as above and under it.
    private mtd frameTrailing()->f32 => .framed or .cell ? (ViewerWorkspace.ViewTitleHeight - CloseSize) * 0.5 : 0
    private mtd frameLeading()->f32  => .framed or .cell ? FrameLeading : 0
    private mtd leadingRoom()->f32   => .frameLeading() + (.icon.isValid() ? .icon.sizeX + .themeMetrics().action_Gap : 0)
    private mtd trailingRoom()->f32  => .frameTrailing() + (.close.isLocallyVisible() ? CloseGap + CloseSize : 0)
}

// The ink that outlines the name of the active cell of a grid.
func activeCellOutline(wnd: *Wnd)->Color
{
    let colors = wnd.themeColors()
    return Color.lerp(colors.raised, colors.arc, 0.72)
}

// Outlines `area` of `wnd` as the mark of the active cell: a rounded line drawn wholly inside the
// area, so that no edge of it is cut by the bounds of the window.
func paintActiveCellOutline(painter: *Painter, wnd: *Wnd, area: Math.Rectangle)
{
    let metrics = wnd.themeMetrics()
    let corner  = metrics.corner_Chip
    var pen     = Pen.createSolid(activeCellOutline(wnd), painter.hairline(metrics.wnd_BorderSize))
    pen.borderPos = .Inside

    // Use the rounded surface bounds of the caption's clip before snapping to device pixels.
    let transform = painter.transform()
    var rect      = area
    rect.offset(transform.tx, transform.ty)
    rect.round()
    rect.offset(-transform.tx, -transform.ty)

    painter.setAntialiased(true)
    painter.drawRoundRect(rect, corner, corner, pen)
}

func createViewCloseButton(parent: *Wnd)->*IconButton
    where ends parent.children
{
    let icon        = parent.theme().icon(.WndClose, parent.themeMetrics().chevron_Size)
    with let button = IconButton.create(parent, icon, id: "scope.view.close", flags: .Overlay | .CenterContent | .IconOnly)
    {
        .focusPolicy = .None
        .setForm(.RoundedRectangle)
        .hide()
    }

    return button
}

func placeViewCloseButton(button: *IconButton, lane: Math.Rectangle)
{
    let size  = ViewerWorkspace.ViewTitleHeight
    let width = Math.min(lane.width, size)
    button.setPosition({lane.right() - width, Math.round(lane.vertCenter() - size * 0.5), width, size}, computeLayout: false)
}

func setViewCloseHint(button: *Wnd, name, action, shortcut: string)
    where ends button.toolTipHints
{
    button.setToolTip(Format.toString("% · %", name, action), shortcut)
}

// The faint line of readings at the foot of the document.
//
// Position, dimensions or counts read from the left. The viewer's controls, such as
// its zoom and page selector, pack against the right edge. When space runs out,
// optional readings yield first, then the summary loses whole trailing fields.
struct ViewerReadingLine
{
    using wnd: Wnd

    summary:        String     // Complete reading, before fitting whole fields to the available space.
    late details:   *Label
    probe:          maybe *Label
    link:           maybe *IconButton     // The link of the pane, which starts the line.
    lock:           maybe *IconButton     // Says the file is read in private; beside the link.
    store:          maybe *IconButton     // Says the file is read from a File Store; beside the link.
    contents:       maybe *IconButton     // Goes into what the document holds, and back.
    outline:        maybe *IconButton     // Opens the outline of the document.
}

impl IWnd for ViewerReadingLine
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        .wnd.IWnd.onPaint(evt)
        let colors = .themeColors()
        let ink    = Color.lerp(colors.softText, colors.faintText, 0.5)
        if .details.textColor != ink
        {
            .details.setTextColor(ink)
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .details != null
        {
            .computeLayout()
        }
    }
}

// Finds the button at an edge even when a contribution hosts the readings of an embedded viewer.
private func hasButtonAtReadingEdge(group: *Wnd, trailing: bool)->bool
{
    if let child = Viewer.outerChild(group, trailing)
    {
        return hasButtonAtReadingEdge(child, trailing)
    }

    return Viewer.isRowButton(group)
}

// Reports whether two neighboring contributions of the line are rows of buttons that meet: then
// they are `action_Gap` apart like the cells inside a row, not a group apart.
func joinsIconRow(left: *Wnd, right: maybe *Wnd)->bool
{
    if let next = right
    {
        return hasButtonAtReadingEdge(left, trailing: true) and hasButtonAtReadingEdge(next, trailing: false)
    }

    return false
}

impl ViewerReadingLine
{
    // Height of the line, and the air between two of its groups.
    // The explorer's foot takes the same height, bottom inset and text size, so the two lines of
    // neighbouring cells read as one row.
    const Height       = 36.0
    const BottomInset  = 4.0
    const FontSize     = 12_u32
    const GroupSpacing = 16.0
    const LeftInset    = 16.0
    const RightInset   = 12.0
    const LinkOverhang = 7.0

    func create(parent: *Wnd)->*ViewerReadingLine
    {
        with let result = Wnd.create!{ViewerReadingLine}(parent, {0, 0, 0, Height}, "scope.reading")
        {
            .backgroundStyle = .Transparent
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
        }

        with result.details = Label.create(result, "", {0, 0, 0, Height}, null, .SecondaryText | .Ellipsis)
        {
            .style.setFont(result.theme().createDefaultFontFs(FontSize), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        return result
    }

    // Returns the viewer contributions the line shows, in creation order.
    mtd contributions()->Array!{*Wnd}
    {
        var result: #returntype
        for child in .children where child != cast(*Wnd, .details) and
                                     child != cast(maybe *Wnd, .probe) and
                                     child != cast(maybe *Wnd, .link) and
                                     child != cast(maybe *Wnd, .lock) and
                                     child != cast(maybe *Wnd, .store) and
                                     child != cast(maybe *Wnd, .contents) and
                                     child != cast(maybe *Wnd, .outline) and
                                     child.isLocallyVisible()
        {
            result.add(child)
        }

        return result
    }

    // Reports whether the line has anything to show.
    mtd hasContent()->bool => not .summary.isEmpty() or not .contributions().isEmpty() or .hasDocumentTools()

    // Reports whether the line offers one of the tools of the document itself.
    mtd hasDocumentTools()->bool => (.contents != null and .contents.isLocallyVisible()) or
                                    (.outline != null and .outline.isLocallyVisible())

    // Reports whether the line marks the file as private, or as read from a File Store.
    mtd hasProvenanceMark()->bool => (.lock != null and .lock.isLocallyVisible()) or
                                     (.store != null and .store.isLocallyVisible())

    // Packs the viewer contributions against the right edge and gives the details the rest.
    //
    // The line is laid out with every reading that yields standing first. When the details then
    // lose part of their words, it is laid out again with those readings left out. What stands
    // depends on the width of the line and the details alone, never on what a reading says.
    mtd computeLayout()
    {
        let viewers  = .contributions()
        var yielding = false
        for one in viewers
        {
            if one is ViewerInfoGroup as group
            {
                group.setYielded(false)
                yielding = yielding or group.yieldingWidth() > 0
            }
        }

        .placeContributions()
        if not yielding or .details.position.width >= Math.ceil(Painter.measureString(.summary, unwrap .details.font().regular).width)
        {
            return
        }

        for one in viewers
        {
            if one is ViewerInfoGroup as group
            {
                group.setYielded(true)
            }
        }

        .placeContributions()
    }

    // Lays the contributions out from the right edge, each at the width it measures, and the
    // name and the details in what remains.
    mtd placeContributions()
    {
        let client  = .clientRect()
        let viewers = .contributions()

        for one in viewers where one is ViewerIconGroup or one is ViewerInfoGroup
        {
            Viewer.spaceIconRow(one, tight: true)
        }

        let spacing = GroupSpacing
        var right   = client.right()

        // The link glyph is centred in its cell: the cell overhangs the inset, so that the glyph
        // stands where the words of the line would start.
        var left = client.x
        if let link = .link where link.isLocallyVisible()
        {
            let cell = link.position.width
            link.setPosition(Math.Rectangle{left - LinkOverhang, client.y + Math.round((client.height - cell) * 0.5), cell, cell}, computeLayout: false)
            left += cell - LinkOverhang + .themeMetrics().action_Gap
        }

        for mark in [.lock, .store] where mark and mark.isLocallyVisible()
        {
            let cell = mark.position.width
            mark.setPosition(Math.Rectangle{left, client.y + Math.round((client.height - cell) * 0.5), cell, cell}, computeLayout: false)
            left += cell + .themeMetrics().action_Gap
        }

        // A viewer may yield a reading, but it must never paint over a document
        // command, a link or the privacy marks.
        let actionGap = .themeMetrics().action_Gap
        var reserved = left
        for button in [.outline, .contents] where button and button.isLocallyVisible()
        {
            reserved += button.position.width + actionGap
        }

        var neighbor: maybe *Wnd
        for i in reversed(viewers.count)
        {
            // The room a viewer reserved is its preferred size, never the width the last pass gave
            // it: reading the current width back would let the group only ever shrink.
            let one   = viewers[i]
            var limit = one.preferredSize.x > 0 ? one.preferredSize.x : one.position.width
            if one is ViewerInfoGroup as group
            {
                limit = group.widthLimit()
            }

            let gap    = neighbor ? (joinsIconRow(one, neighbor) ? actionGap : spacing) : 0.0
            let leading = reserved > left and not hasButtonAtReadingEdge(one, trailing: false) ? spacing - actionGap : 0.0
            let room   = right - reserved - gap - leading
            // A strip with its own overflow menu can adapt to the actual space left.
            let available = Math.clamp(room, 0.0, limit)
            let wanted = Math.min(Math.ceil(one.itf.measureContent(Math.Point{available, client.height}).x), limit)
            let width  = wanted <= room ? wanted : 0.0
            if width > 0
            {
                right    -= gap
                neighbor = one
            }

            right -= width
            one.setPosition(Math.Rectangle{right, client.y + Math.round((client.height - one.position.height) * 0.5), width, one.position.height}, computeLayout: false)
            one.applyLayout()
        }

        // The tools of the document stand before those of its viewer, one cell after another.
        for button in [.outline, .contents] where button and button.isLocallyVisible()
        {
            let cell = button.position.width
            right -= neighbor ? (joinsIconRow(button, neighbor) ? actionGap : spacing) : 0.0
            right -= cell
            button.setPosition(Math.Rectangle{right, client.y + Math.round((client.height - cell) * 0.5), cell, cell}, computeLayout: false)
            neighbor = button
        }

        if neighbor
        {
            right = Math.max(client.x, right - spacing)
        }

        // Refit from the original on every resize, so a field returns as soon as it fits.
        let available = Math.max(right - left, 0)
        var reading   = .summary.toString()
        while reading.count and Painter.measureString(reading, unwrap .details.font().regular).width > available
        {
            let at = Utf8.lastIndexOf(reading, " · ")
            if at == Swag.U64.Max
            {
                break
            }

            reading = reading[until at]
        }

        if .details.text() != reading
        {
            .details.setText(reading)
        }

        if .probe
        {
            let probe     = .probe
            let width     = probe.preferredSize.x
            let textWidth = Math.ceil(.details.itf.measureContent({}).x)
            let gap       = textWidth > 0 ? spacing : 0.0
            let shown     = width > 0 and textWidth + gap + width <= right - left
            probe.show(shown)
            if shown
            {
                probe.setPosition(Math.Rectangle{left + textWidth + gap, client.y, width, client.height}, computeLayout: false)
            }
        }

        .details.setPosition(Math.Rectangle{left, client.y, Math.max(right - left, 0), client.height}, computeLayout: false)
    }
}

enum ScopeErrorSource { Viewer, Folder, Rendering }

// Application-owned presentation for a viewer or folder failure.
//
// A failure reads as the charter's failures do: a critical dot before what happened, then the
// exact reason in faint mono. Viewer failures also offer other viewers and the file's application;
// folder failures keep the explorer's navigation controls.
struct ViewerErrorView
{
    using wnd: Wnd

    source: ScopeErrorSource
    alternativeChoices: Array!{u32}

    late
    {
        summaryLabel: *Label
        reasonLabel:  *Label
        actions:      *Wnd
        scroll:       *ScrollWnd
    }
}

struct ViewerErrorContent
{
    using wnd: Wnd
    owner:     maybe *ViewerErrorView
}

// Application-owned wait surface shared by every progressive viewer.
//
// A viewer reports its wait and may report progress. The host chooses how to show it.
// The transparent host leaves the document exactly as it was and adds only the activity mark,
// so loading HTML or a picture cannot appear to change the document background. When the mark
// is decided on is the window's business, see [[ViewerWindow.updateLoadingIndicator]]; this
// surface only makes its arrival a fade rather than a pop.
struct ViewerLoadingOverlay
{
    using wnd: Wnd

    late
    {
        card:    *FloatingPanel
        spinner: *Spinner
        label:   *Label
        detail:  *Label
    }

    file:     String
    fadeAni:  AnimationHandle
    progress: Viewer.LoadingProgress
    sizeAni:  AnimationHandle
    settled:  LoadingCardLayout     // The composition the card has, or moves to.
    size:     Math.Point            // The size the card shows now, between two compositions.
    from:     Math.Point            // The size it leaves.
    text:     LoadingTextWidth
}

// The width of the text column of the loading card, which follows its message without following
// each of its changes.
//
// A counter in the message changes its width several times a second. The column widens at once,
// with room to spare, when a message does not fit, and narrows only after every message has left
// much of it unused for a while.
struct LoadingTextWidth
{
    width:  f32     // Zero until the first message.
    needed: f32     // Widest of the short messages since `since`.
    since:  u64     // Milliseconds at which the messages last needed the column.
}

impl LoadingTextWidth
{
    // Room added beyond a message that did not fit, the unused width the column accepts, and the
    // milliseconds it keeps more than that.
    const Spare       = 32.0
    const Unused      = 96.0
    const NarrowAfter = 2000_u64

    // Returns the width for a message of `wanted` at `now` milliseconds, at most `room`.
    mtd follow(wanted, room: f32, now: u64)->f32
    {
        if .width <= 0
        {
            .width  = wanted
            .needed = 0
            .since  = now
        }
        else if wanted > .width
        {
            .width  = wanted + Spare
            .needed = 0
            .since  = now
        }
        else if wanted + Unused >= .width
        {
            .needed = 0
            .since  = now
        }
        else
        {
            .needed = Math.max(.needed, wanted)
            if now >= .since + NarrowAfter
            {
                .width  = Math.min(.width, .needed + Spare)
                .needed = 0
                .since  = now
            }
        }

        return Math.min(.width, room)
    }
}

// Where the parts of the loading card are once it has its size.
private struct LoadingCardLayout
{
    padding:      f32
    spinnerSize:  f32
    labelX:       f32
    textWidth:    f32
    titleHeight:  f32
    detailHeight: f32     // Zero without a detail.
    detailGap:    f32
    size:         Math.Point
}

// One application-owned marker for every current occurrence. Viewers report the band they painted
// over what they revealed and nothing else; this layer supplies the air around it, the corner, the
// themed wash and its own edge, so PDF text and a byte in the hexadecimal
// view speak exactly the same visual language.
//
// The band takes the corner a selected row already takes, and its edge is drawn inside its
// outline rather than across it: a rule sitting half outside a translucent wash reads as a frame
// with something faint behind it instead of as one marked word.
struct ViewerSearchOverlay
{
    using wnd: Wnd
}

impl IWnd for ViewerSearchOverlay
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()

        let mark = .clientRect()
        if mark.isEmpty()
        {
            return
        }

        painter.fillRoundRect(mark, MarkRadius, MarkRadius, colors.searchMatch_Bk)

        var pen = Pen.createSolid(colors.searchMatch_Border, MarkEdge)
        pen.borderPos = .Inside
        painter.drawRoundRect(mark, MarkRadius, MarkRadius, pen)
    }
}

impl ViewerSearchOverlay
{
    // The current occurrence stays still while its geometry follows the document.
    const MarkPadX       = 5.0
    const MarkTopInset   = 2.0
    const MarkMinHeight  = 18.0
    const MarkHeightPart = 0.64
    const MarkRadius     = 4.0
    const MarkEdge       = 1.0
    const InsetX         = MarkPadX

    func create(parent: *Wnd)->*ViewerSearchOverlay
        where ends parent.children
    {
        with let result = Wnd.create!{ViewerSearchOverlay}(parent, "scope.search.highlight")
        {
            .wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
            .backgroundStyle = .Transparent
            .hide()
        }

        return result
    }

    // Follows a surface-coordinate match without entering the viewer's own layout or hit testing.
    //
    // `bounds` is the line or cell band the view painted. Its lower leading often extends well
    // beyond the letters, so use a shorter mark near the top of the band while retaining the
    // reported horizontal extent. This keeps the air around the wording even on a tall line.
    mtd showMatch(bounds: Math.Rectangle)
    {
        let parent     = unwrap .parent
        let topLeft    = parent.surfaceToLocal(Math.Point{bounds.x, bounds.y})
        let markHeight = Math.max(MarkMinHeight, cast(f32, bounds.height * MarkHeightPart))
        .setPosition(Math.Rectangle{topLeft.x - InsetX, topLeft.y + MarkTopInset, bounds.width + InsetX * 2, markHeight}, computeLayout: false)
        .show()
        .bringToFront()
    }
}

impl ViewerLoadingOverlay
{
    // How long the overlay takes to fade in once the wait has lasted long enough to show it.
    const FadeIn: Time.Duration = 120_ms

    // Widest card. A longer title or message ends with an ellipsis on its one line.
    const MaxWidth = 512.0

    // How long the card takes to reach the size of another message.
    const Resize: Time.Duration = 240_ms

    // The activity mark is the toolkit's spinner, a size up from a row's, since it waits for a whole document.
    const SpinnerSize = 32.0

    func create(parent: *Wnd)->*ViewerLoadingOverlay
    {
        with let result = Wnd.create!{ViewerLoadingOverlay}(parent, "scope.loading")
        {
            .wndFlags                |= WndFlags.TopMost | WndFlags.Disabled
            .backgroundStyle         = .Transparent
            .card                    = FloatingPanel.create(result)
            .spinner                 = Spinner.create(result.card, {0, 0, SpinnerSize, SpinnerSize})
            .spinner.backgroundStyle = .Transparent
            .label                   = Label.create(result.card, appStrings().ui_Loading, flags: .Ellipsis)
            .label.setTextAlignment(.Left, .OpticalCenter)
            .label.style.addStyleSheetColors("label_DisabledText $text")
            .detail = Label.create(result.card, "", flags: .SecondaryText | .Ellipsis)
            .detail.style.setFont(parent.theme().createDefaultFont(parent.themeMetrics().hintLine_FontSize), .Regular)
            .detail.setTextAlignment(.Left, .Center)
            .detail.style.addStyleSheetColors("label_DisabledText $softText")
            .detail.hide()
            .hide()
        }

        return result
    }

    // Covers `rect`, expressed in the shared parent coordinates, with a centered activity card.
    //
    // While the card is shown, it moves to the size of a new message, and keeps its width for a
    // message that differs little ([[LoadingTextWidth]]). `at` replaces the time of the call, in milliseconds, when not zero.
    mtd cover(rect: Math.Rectangle, at = 0_u64)
        where ends any Application.animator
    {
        let metrics     = .themeMetrics()
        let scale       = .deviceScale()
        let maxWidth    = Math.max(1, Math.min(MaxWidth, Math.floor((rect.width - 2 * metrics.action_Gap) * scale) / scale))
        let padding     = Math.min(metrics.toast_Padding, Math.floor(Math.min(maxWidth, rect.height) * 0.1 * scale) / scale)
        let spinnerRoom = Math.max(0, maxWidth - 2 * padding - 1)
        let spinnerSize = Math.min(SpinnerSize, spinnerRoom)
        let labelX      = padding + spinnerSize + Math.min(metrics.toast_Gap, spinnerRoom - spinnerSize)
        let textRoom    = Math.max(1, maxWidth - labelX - padding)
        let titleSize   = .label.itf.measureContent({})
        let hasDetail   = .detail.isLocallyVisible()
        let detailFit   = hasDetail ? .detail.itf.measureContent({}) : Math.Point{}
        let wanted      = Math.min(textRoom, Math.ceil(Math.max(titleSize.x, detailFit.x) * scale + 1) / scale)
        let textWidth   = Math.min(textRoom, Math.ceil(.text.follow(wanted, textRoom, at ? at : Time.monotonicMilliseconds()) * scale) / scale)

        // Round the heights out to a physical pixel before placing the two lines.
        let detailGap    = hasDetail ? metrics.infoSheet_LineGap : 0
        let titleHeight  = Math.ceil(titleSize.y * scale) / scale
        let detailHeight = Math.ceil(detailFit.y * scale) / scale
        let bodyHeight   = Math.max(spinnerSize, titleHeight + detailGap + detailHeight)
        let size         = Math.Point{labelX + textWidth + padding, bodyHeight + 2 * padding}

        let previous = .settled.size
        .settled = {padding, spinnerSize, labelX, textWidth, titleHeight, detailHeight, detailGap, size}
        .setPosition(rect, computeLayout: false)

        let animator = ref .app().animator
        let resizing = animator.isActive(.sizeAni)
        if size != previous
        {
            if resizing
            {
                animator.cancel(.sizeAni)
            }

            if previous.x <= 0 or not .isLocallyVisible() or .app().isReducedMotion()
            {
                .size = size
            }
            else
            {
                .from = .size
                var move: AnimationOptions
                move.duration = Resize
                move.easing   = .EaseOut
                .sizeAni      = animator.animateF32(me, AnimationChannel.from("scope.Loading.Size"), 0, 1, func(wnd, value)
                {
                    wnd.size = wnd.from + (wnd.settled.size - wnd.from) * value
                    wnd.placeCard()
                }, move)
            }
        }
        else if not resizing
        {
            .size = size
        }

        .placeCard()
    }

    // Centers the card at the size it shows now. Its parts keep the place that its final size
    // gives them, so that an ellipsis does not move on the way; only their height follows.
    private mtd placeCard()
    {
        let layout     = ref .settled
        let scale      = .deviceScale()
        let width      = Math.round(.size.x * scale) / scale
        let height     = Math.round(.size.y * scale) / scale
        let textHeight = layout.titleHeight + layout.detailGap + layout.detailHeight
        let titleY     = (height - textHeight) * 0.5
        let area       = .position
        .card.setPosition({(area.width - width) * 0.5, (area.height - height) * 0.5, width, height}, computeLayout: false)
        .spinner.setPosition({layout.padding, (height - layout.spinnerSize) * 0.5, layout.spinnerSize, layout.spinnerSize}, computeLayout: false)
        .label.setPosition({layout.labelX, titleY, layout.textWidth, layout.titleHeight}, computeLayout: false)
        if layout.detailHeight > 0
        {
            .detail.setPosition({layout.labelX, titleY + layout.titleHeight + layout.detailGap, layout.textWidth, layout.detailHeight}, computeLayout: false)
        }
    }

    mtd setProgress(progress: Viewer.LoadingProgress)
    {
        if .progress.phase == progress.phase and
           .progress.percent == progress.percent and
           .progress.detail == progress.detail
        {
            return
        }

        .progress = progress
        .updateDetail()
    }

    private mtd updateDetail()
    {
        let strings = appStrings()
        var message: string
        switch #complete .progress.phase
        {
        case .Opening:              message = ""
        case .CopyingDocument:      message = strings.ui_CopyingDocument
        case .IndexingDocument:     message = strings.ui_IndexingDocument
        case .ExtractingResources:  message = strings.ui_ExtractingResources
        case .ReadingFirstPage:     message = strings.ui_ReadingFirstPage
        case .ReadingImagePreview:  message = strings.ui_ReadingImagePreview
        case .DecodingImage:        message = strings.ui_DecodingImage
        case .ReadingModel:         message = strings.ui_ReadingModel
        case .PreparingGraphics:    message = strings.ui_PreparingGraphics
        case .PreparingShaders:     message = strings.ui_PreparingShaders
        case .PreparingEnvironment: message = strings.ui_PreparingEnvironment
        case .PreparingMeshes:      message = strings.ui_PreparingMeshes
        case .PreparingTextures:    message = strings.ui_PreparingTextures
        case .PreparingFirstFrame:  message = strings.ui_PreparingFirstFrame
        }

        if not .progress.detail.isEmpty()
        {
            message = .progress.detail
        }

        // The title already signals an ongoing wait. Keep punctuation inside the detail intact.
        if Utf8.endsWith(message, "…")
        {
            message = message[0 until message.count - "…".count]
        }
        else if Utf8.endsWith(message, "...")
        {
            message = message[0 until message.count - "...".count]
        }

        if .progress.percent >= 0
        {
            let percent = Viewer.zoomText(cast(u32, Math.min(.progress.percent, 100)))
            let line    = message.count ? Format.toString("% %", message, percent) : percent
            .detail.setText(line)
            .detail.show()
        }
        else
        {
            .detail.setText(message)
            if not message.count
            {
                .detail.hide()
            }
            else
            {
                .detail.show()
            }
        }
    }

    mtd setFile(path: string)
    {
        let name = path.count ? (Path.fileName(path) orelse path) : ""
        if .file != name
        {
            .file = name
            .updateTitle()
        }
    }

    private mtd updateTitle()
    {
        let texts = appStrings()
        .label.setText(.file.isEmpty() ? String.from(texts.ui_Loading) : Format.toString(texts.ui_LoadingFile, .file))
    }

    mtd retranslate()
    {
        .updateTitle()
        .updateDetail()
        if .isLocallyVisible()
        {
            .cover(#copy .position)
        }
    }

    // Shows the mark, fading it in unless motion is reduced.
    mtd reveal()
        where ends any Application.animator
    {
        if .isLocallyVisible()
        {
            return
        }

        .show()

        let animator = ref .app().animator
        if animator.isActive(.fadeAni)
        {
            animator.cancel(.fadeAni)
        }

        if .app().isReducedMotion()
        {
            .setPresentationOpacity(1)
            return
        }

        .setPresentationOpacity(0)
        var fade: AnimationOptions
        fade.duration = FadeIn
        fade.easing   = .EaseOut
        .fadeAni      = animator.animateF32(me, AnimationChannel.from("scope.Loading.Opacity"), 0, 1, func(wnd, value) { wnd.setPresentationOpacity(value) }, fade)
    }

    // Hides the mark at once; a wait that ends is not announced.
    mtd conceal()
    {
        let animator = ref .app().animator
        if animator.isActive(.fadeAni)
        {
            animator.cancel(.fadeAni)
        }

        if animator.isActive(.sizeAni)
        {
            animator.cancel(.sizeAni)
        }

        .settled = {}
        .text    = {}
        .hide()
        .setProgress({})
    }
}

impl ViewerErrorView
{
    // Width the failure text wraps at, the diameter of the dot before it and the air between them.
    const TextWidth  = 512.0
    const DotSize    = 8.0
    const DotGap     = 10.0
    const MaxViewers = 2_u64     // Other viewers offered at most, beside the file's own application.

    // Presents a viewer's diagnostic, with a rendering heading for a graphics failure.
    func fromDiagnostic(parent: *Wnd, reason: string, diagnostic: *const Viewer.FailureDiagnostic)->*ViewerErrorView
        where result from nothing
    {
        if diagnostic.kind == .Rendering
        {
            return create(parent, diagnostic.detail, .Rendering)
        }

        return create(parent, reason)
    }

    // Creates a failure surface with the heading for the affected viewer or folder.
    func create(parent: *Wnd, reason: string, source = ScopeErrorSource.Viewer)->*ViewerErrorView
    {
        let result  = Wnd.create!{ViewerErrorView}(parent, "scope.error")
        let metrics = result.themeMetrics()
        result.backgroundStyle = .View
        result.source = source

        result.scroll = Wnd.create!{ScrollWnd}(result)
        result.scroll.dockStyle = .Center
        let content = result.scroll.createView!{ViewerErrorContent}()
        with result.summaryLabel = Label.create(content, result.summaryText(), {}, null, .WordWrap)
        {
            .style.setFont(result.theme().createDefaultFont(metrics.defaultFontSize + 2, .SemiBold), .Regular)
            .setTextAlignment(.Center, .Center)
        }

        with result.reasonLabel = Label.create(content, reason, {}, null, .WordWrap | .SecondaryText)
        {
            .style.setFont(result.theme().createDefaultFontFs(metrics.defaultFontSize - 1), .Regular)
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
            .setTextAlignment(.Center, .Center)
        }

        result.actions = Wnd.create!{Wnd}(content)
        if source == .Folder
        {
            let retry = PushButton.create(result.actions, appStrings().explore_Refresh, {}, ViewerCommands.Refresh)
            retry.fitWidthToLabel()
        }
        else
        {
            result.actions.hide()
        }

        content.owner = result
        result.layoutContent()
        return result
    }

    // Offers working alternatives under the reason and reserves a place for raw byte inspection.
    mtd offer(window: *ViewerWindow, failing: u32)
    {
        while not .actions.children.isEmpty()
        {
            .actions.children.back().destroyNow()
        }

        .alternativeChoices.clear()
        for choice, index in window.choices where index != failing
        {
            if index < window.instances.count and not window.instances[index].failureReason.isEmpty()
            {
                continue
            }

            let target = cast(u32, index)
            if .alternativeChoices.count < MaxViewers
            {
                .alternativeChoices.add(target)
            }
            else if choice.key == "hex"
            {
                .alternativeChoices[MaxViewers - 1] = target
            }
        }

        for target in .alternativeChoices
        {
            let button = PushButton.create(.actions, "", {}, null)
            button.sigPressed += func|window, target|(_) { window.selectViewer(target) }
        }

        discard PushButton.create(.actions, "", {}, ViewerCommands.OpenDefault, .Flat)
        .actions.show()
        .retranslate(window)
    }

    mtd retranslate(window: maybe *ViewerWindow = null)
    {
        .summaryLabel.setText(.summaryText())
        if .source == .Folder
        {
            let retry = assume cast(*PushButton, .actions.children.back())
            retry.setText(appStrings().explore_Refresh)
            retry.fitWidthToLabel()
            .layoutContent()
            return
        }

        if not window or not .actions.isLocallyVisible()
        {
            .layoutContent()
            return
        }

        for choice, index in .alternativeChoices
        {
            let button = assume cast(*PushButton, .actions.children[index])
            let name   = window.index.plugins[window.choices[choice].pluginIndex].displayName()
            button.setText(Format.toString(appStrings().ui_ViewAsChoice, name))
            button.fitWidthToLabel()
        }

        let external = assume cast(*PushButton, .actions.children.back())
        external.setText(appStrings().ui_MenuOpenDefault)
        external.fitWidthToLabel()

        .layoutContent()
    }

    mtd setReason(reason: string)
    {
        .reasonLabel.setText(reason)
        .layoutContent()
    }

    mtd layoutContent()
    {
        let bounds        = .scroll.view.clientRect()
        let inset         = Math.min(24.0, bounds.width * 0.1)
        let width         = Math.max(1.0, Math.floor(bounds.width - inset * 2))
        let textWidth     = Math.min(TextWidth, width)
        let summaryWidth  = Math.min(TextWidth, Math.max(1.0, Math.floor(bounds.width - 2 * (DotSize + DotGap))))
        let summaryHeight = Math.ceil(.summaryLabel.itf.measureContent({summaryWidth, 0}).y)
        let reasonHeight  = Math.ceil(.reasonLabel.itf.measureContent({textWidth, 0}).y)
        let rowHeight     = .themeMetrics().btnPush_Height
        const Gap = 8.0
        var actionsWidth  = 0.0
        var actionsHeight = 0.0
        var separateRows  = false
        if .actions.isLocallyVisible()
        {
            for child, index in .actions.children
            {
                actionsWidth += child.preferredSize.x + (index ? Gap : 0)
            }

            separateRows  = actionsWidth > width
            actionsWidth  = Math.min(actionsWidth, width)
            actionsHeight = rowHeight
            if separateRows
            {
                actionsHeight += cast(f32, .actions.children.count - 1) * (rowHeight + Gap)
            }
        }

        let actionsGap = actionsHeight > 0 ? 24.0 : 0.0
        let height     = summaryHeight + Gap + reasonHeight + actionsGap + actionsHeight
        let top        = Math.max(12.0, (bounds.height - height) * 0.5)
        .summaryLabel.setPosition((bounds.width - summaryWidth) * 0.5, top, summaryWidth, summaryHeight, false)
        .reasonLabel.setPosition((bounds.width - textWidth) * 0.5, top + summaryHeight + Gap, textWidth, reasonHeight, false)
        .actions.setPosition((bounds.width - actionsWidth) * 0.5, top + summaryHeight + Gap + reasonHeight + actionsGap, actionsWidth, actionsHeight, false)
        var x = 0.0
        for child, index in .actions.children
        {
            let buttonWidth = Math.min(child.preferredSize.x, actionsWidth)
            if separateRows
            {
                child.setPosition((actionsWidth - buttonWidth) * 0.5, cast(f32, index) * (rowHeight + Gap), buttonWidth, rowHeight, false)
            }
            else
            {
                child.setPosition(x, 0, buttonWidth, rowHeight, false)
                x += buttonWidth + Gap
            }
        }

        // A short viewport scrolls the complete diagnosis and its actions together.
        .scroll.setScrollSize(0, height + 24)
        .invalidate()
    }

    private mtd summaryText()->string
    {
        switch #complete .source
        {
        case .Viewer:    return appStrings().ui_ViewerError
        case .Folder:    return appStrings().explore_ReadFailed
        case .Rendering: return appStrings().ui_ViewerRenderError
        }
    }

    mtd refreshTheme()
    {
        .layoutContent()
    }
}

impl IWnd for ViewerErrorContent
{
    mtd impl onResizeEvent(_: *ResizeEvent) => .owner?.layoutContent()

    // The critical dot stands before the first word of what happened.
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let owner   = unwrap .owner
        let label   = owner.summaryLabel
        let font    = .theme().createDefaultFont(.themeMetrics().defaultFontSize + 2, .SemiBold)
        let width   = Math.min(Painter.measureString(label.text(), font).width, label.position.width)
        let rect    = label.surfaceRect()
        let origin  = .surfaceToLocal(Math.Point{rect.horzCenter() - width * 0.5, rect.y})
        let lineY   = origin.y + Math.min(font.height, rect.height) * 0.5
        painter.setAntialiased(true)
        painter.fillCircle(origin.x - ViewerErrorView.DotGap - ViewerErrorView.DotSize * 0.5, lineY, ViewerErrorView.DotSize * 0.5, .themeColors().critical)
    }
}
