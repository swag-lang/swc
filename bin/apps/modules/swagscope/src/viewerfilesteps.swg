using Core, Gui, Pixel

#[Swag.ReflectPublic]
struct ViewerFileSteps
{
    using wnd: Wnd
    private sequenceCount: u64

    late
    {
        previous: *IconButton
        ordinal:  *Label
        next:     *IconButton
    }
}

impl IWnd for ViewerFileSteps
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .next == null
        {
            return
        }

        let size = Viewer.ReadingCellSize
        let text = Math.max(0, .position.width - size * 2)
        .previous.setPosition({0, 0, size, size}, computeLayout: false)
        .ordinal.setPosition({size, 0, text, size}, computeLayout: false)
        .next.setPosition({size + text, 0, size, size}, computeLayout: false)
    }
}

impl ViewerFileSteps
{
    const Previous = Accessibility.NodeId{.Button, 0}
    const Next     = Accessibility.NodeId{.Button, 1}
    const Ordinal  = Accessibility.NodeId{.Graphic, 0}

    func create(parent: *Wnd)->*ViewerFileSteps
    {
        let result = Wnd.create!{ViewerFileSteps}(parent, "scope.file.steps")
        result.backgroundStyle    = .Transparent
        result.previous           = Viewer.createReadingButton(result, .ChevronLeft, .IconOnly)
        result.ordinal            = Label.create(result, "", flags: .SecondaryText)
        result.next               = Viewer.createReadingButton(result, .ChevronRight, .IconOnly)
        result.previous.dockStyle = .None
        result.next.dockStyle     = .None
        result.previous.id        = ViewerCommands.PreviousFile
        result.next.id            = ViewerCommands.NextFile
        result.ordinal.setTextAlignment(.Center, .OpticalCenter)
        result.ordinal.style.setFont(parent.theme().createDefaultFontFs(ViewerReadingLine.FontSize), .Regular)
        result.hide()
        return result
    }

    mtd update(sequence: FileSequence, previous, next: string)
    {
        let texts = appStrings()
        .sequenceCount = sequence.files.count
        .previous.enable(sequence.canStep(-1))
        .next.enable(sequence.canStep(1))
        .previous.toolTip = previous.count ? Format.toString("% (%)", texts.cmd_PreviousFile, previous) : String.from(texts.cmd_PreviousFile)
        .next.toolTip     = next.count ? Format.toString("% (%)", texts.cmd_NextFile, next) : String.from(texts.cmd_NextFile)
        if sequence.displayed != Swag.U64.Max
        {
            .ordinal.setText(Format.toString("%/%", sequence.displayed + 1, sequence.files.count))
            .ordinal.toolTip = Format.toString(texts.ui_FileOrdinal, sequence.displayed + 1, sequence.files.count)
        }
        else
        {
            .ordinal.setText("")
            .ordinal.toolTip.clear()
        }
    }

    mtd widthFor(room: f32)->f32
    {
        let buttons = Viewer.ReadingCellSize * 2
        let gap     = .themeMetrics().action_Gap
        if .sequenceCount > 0
        {
            // The figures use a fixed font. Reserve the width of the last position so reaching
            // another digit never moves the previous-file chevron.
            let font  = unwrap .ordinal.font().regular
            let text  = Format.toString("%/%", .sequenceCount, .sequenceCount)
            let width = buttons + Math.ceil(Painter.measureStringSnapped(text, font, deviceScale: .deviceScale()))
            if room >= width
            {
                return width
            }
        }

        return Math.max(buttons, Math.min(room, buttons + gap))
    }

    mtd place(x, centerY, width: f32)
    {
        let size = Viewer.ReadingCellSize
        .setPosition({x, Math.round(centerY - size * 0.5), width, size})
        .ordinal.show(width > 2 * size + .themeMetrics().action_Gap and .ordinal.text().count != 0)
    }
}

impl Accessibility.ISource for ViewerFileSteps
{
    mtd impl snapshot()->Array!{Accessibility.Node}
    {
        var result: #returntype
        result.add({id: Ordinal, parent: Ordinal, name: .ordinal.toolTip, bounds: .surfaceRect()})
        let texts = appStrings()
        for button, index in [.previous, .next]
        {
            let id   = index == 0 ? Previous : Next
            let name = index == 0 ? texts.cmd_PreviousFile : texts.cmd_NextFile
            var node = Accessibility.Node{id: id, parent: Ordinal, name: name, bounds: button.surfaceRect()}
            if button.hasFocus()
            {
                node.state |= .Focused
            }

            if button.isEnabled()
            {
                node.actions = .Focus | .Invoke
            }
            else
            {
                node.state |= .Unavailable
            }

            result.add(#move node)
        }

        return result
    }

    mtd impl perform(id: Accessibility.NodeId, action: Accessibility.Action)->bool
    {
        if id != Previous and id != Next
        {
            return false
        }

        let button = id == Previous ? .previous : .next
        if not button.isEnabled() or not button.isVisible()
        {
            return false
        }

        switch action
        {
        case .Focus:  button.setFocus()
        case .Invoke: button.sendCommandEvent(button.id)
        default:      return false
        }

        return true
    }
}
