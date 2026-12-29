#global public

using Core, Pixel

// Marks a file drop target with a rounded [[Gui.Voltage]] outline and an optional invitation.
//
// The layer ignores input. Its parent continues to receive the drag and decides whether to accept
// the file. Show it only for a supported file, and hide it on leave or drop.
struct FileDropHighlight
{
    public using wnd: Wnd     // Embedded window behavior and presentation.

    #[Swag.View]
    public late prompt: *Label     // Invitation shown when the underlying content has no drop hint.

    targetBounds: Math.Rectangle
}

impl IWnd for FileDropHighlight
{
    mtd impl onLayout()
    {
        .setPosition(.targetBounds.isEmpty() ? .parent!.clientRect() : .targetBounds, computeLayout: false)
        if not .prompt.isLocallyVisible()
        {
            return
        }

        let bounds = .clientRect()
        let inset  = .themeMetrics().floating_Inset
        let size   = .prompt.itf.measureContent({})
        let width  = Math.min(Math.ceil(size.x), Math.max(0, bounds.width - 2 * inset))
        let height = Math.min(Math.ceil(size.y), bounds.height)
        .prompt.setPosition(bounds.horzCenter() - width * 0.5, bounds.vertCenter() - height * 0.5, width, height, computeLayout: false)
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let inset   = painter.hairline(metrics.wnd_BorderSize)
        var rect    = .clientRect()
        rect.inflate(-inset)
        if rect.width <= 0 or rect.height <= 0
        {
            return
        }

        let corner = Math.max(0, metrics.corner_Control - inset)
        var pen    = Pen.createSolid(Voltage, metrics.focusRing_Size)
        pen.borderPos = .Inside
        painter.drawRoundRect(rect, corner, corner, pen)

        // The prompt needs its own ground over pictures and other variable content.
        if .prompt.isLocallyVisible() and not .prompt.position.isEmpty()
        {
            painter.fillRoundRect(.prompt.position, metrics.corner_Control, metrics.corner_Control, colors.surface)
        }
    }
}

impl FileDropHighlight
{
    // Creates a hidden overlay that fills `parent` and displays `prompt` while a file is dragged.
    func create(parent: *Wnd, prompt: string, id: maybe WndId = null)->*FileDropHighlight
    {
        with let result = Wnd.create!{FileDropHighlight}(parent, null, {}, id)
        {
            .dockStyle       = .Float
            .backgroundStyle = .Transparent
            .wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
        }

        with result.prompt = Label.create(result, prompt, flags: .Ellipsis)
        {
            .padding = result.themeMetrics().toolTip_Padding
            .style.setFont(result.theme().createDefaultFont(result.themeMetrics().defaultFontSize, .Bold), .Regular)
            .setTextAlignment(.Center, .Center)
        }

        result.refreshTheme()
        result.hide()
        return result
    }

    // Reveals the target, with its prompt only when the underlying content needs an invitation.
    mtd showTarget(showPrompt: bool) => .reveal({}, showPrompt)

    // Marks `bounds` in the parent's local coordinates, for a target such as one grid cell.
    // An empty rectangle marks the whole parent.
    mtd showTargetIn(bounds: Math.Rectangle, showPrompt = false) => .reveal(bounds, showPrompt)

    private mtd reveal(bounds: Math.Rectangle, showPrompt: bool)
    {
        let needsLayout = not .isLocallyVisible() or
                          .prompt.isLocallyVisible() != showPrompt or
                          .targetBounds != bounds
        .targetBounds = bounds
        .prompt.show(showPrompt)

        // Hidden children are skipped by layout. Size the layer before the first drag-enter paint.
        if needsLayout
        {
            .itf.onLayout()
        }

        if not .isLocallyVisible()
        {
            discard .app().animator.fadeIn(me, Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds))
        }

        .bringToFront()
    }

    // Replaces the invitation after a language switch.
    mtd setPrompt(text: string)
        where ends .prompt.name
    {
        .prompt.setText(text)
        if .isLocallyVisible()
        {
            .itf.onLayout()
        }
    }

    // Applies the current theme's primary text color to the invitation.
    mtd refreshTheme()
    {
        .prompt.setTextColor(.themeColors().text)
    }
}
