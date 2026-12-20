#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

#[Swag.ReflectPublic]
struct Navigation
{
    using wnd: Wnd

    fileTitle, fileSuffix: String
    format:                string = ""
    native, gzip, ready:   bool
    compactFit:            bool

    late
    {
        titleFont, suffixFont, formatFont: *Font
        fit: *PushButton
    }
}

impl Navigation
{
    func create(parent: *Wnd, path: string)->*Navigation
    {
        let size        = parent.themeMetrics()
        let height      = 2 * size.wnd_CaptionButtonHeight + size.action_Gap
        with let result = Wnd.create!{Navigation}(parent, "scope.trace.navigation", {0, 0, 0, height})
        {
            .dockStyle = .Top
            let name  = Path.fileName(path) orelse path
            let lower = String.toLower(name)
            .native = isPerfettoPath(path)
            .gzip   = Utf8.endsWith(lower, ".gz")
            let stem  = Path.fileNameWithoutExtension(name) orelse name
            let title = Utf8.endsWith(lower, ".json.gz") ? (Path.fileNameWithoutExtension(stem) orelse stem) : stem
            .fileTitle  = title.count ? title : name
            .fileSuffix = name[.fileTitle.count to]
            .refreshFonts()
        }

        result.fit   = PushButton.create(result, texts().ui_Fit, form: .Flat)
        result.fit.sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.Fit) }
        result.ready = true
        result.translate()
        result.arrange()
        result.refresh(null)
        return result
    }

    mtd refresh(timeline: maybe *Timeline)
    {
        .fit.enable(timeline and timeline.document.count != 0 and timeline.span < timeline.document.duration)
    }

    mtd searchSlot()->Math.Rectangle
    {
        let box   = .clientRect()
        let size  = .themeMetrics()
        let width = Math.min(480, box.width * 0.58)
        return {box.right() - width, box.y, width, Math.max(0, box.height - size.inspector_RowGap)}
    }

    private mtd refreshFonts()
    {
        let size    = .themeMetrics()
        let heading = size.inspector_TitleFontSize + size.wnd_TitleFontSize
        .titleFont  = .theme().createDefaultFont(heading, .SemiBold)
        .suffixFont = .theme().createDefaultFont(heading)
        .formatFont = .theme().createDefaultFont(size.wnd_TitleFontSize)
    }

    private mtd translate()
    {
        let strings = texts()
        .format      = .native ? strings.ui_NativeFormat : .gzip ? strings.ui_GzipFormat : strings.ui_JsonFormat
        .fit.toolTip = strings.cmd_Fit
        .fit.setText(.compactFit ? "" : strings.ui_Fit)
        if .compactFit
        {
            .fit.setIcon(.theme().icon(.FitView, themeRowIconSize(.themeMetrics())))
        }
    }

    private mtd arrange()
    {
        if not .ready
        {
            return
        }

        let search   = .searchSlot()
        let size     = .themeMetrics()
        let height   = themeActionButtonSize(size)
        let fitLabel = Painter.measureString(texts().ui_Fit, .formatFont).width + 2 * size.inspector_Padding
        let right    = search.x - size.action_Gap
        let compact  = right - fitLabel < size.inspector_LabelWidth
        if .compactFit != compact
        {
            .compactFit = compact
            .fit.clearIcon()
            .translate()
        }

        let fit = compact ? height : fitLabel
        .fit.setPosition(right - fit, search.bottom() - height - ViewerWindow.SearchGroupSpacing, fit, height)
    }
}

private impl IWnd for Navigation
{
    mtd impl onResizeEvent(_: *ResizeEvent) => .arrange()

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if .ready and (evt.kind == .ThemeChanged or evt.kind == .LanguageChanged)
        {
            .refreshFonts()
            .translate()
            .arrange()
            .invalidate()
        }

        evt.accepted = false
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter    = evt.paintContext.painter
        let colors     = .themeColors()
        let box        = .clientRect()
        let size       = .themeMetrics()
        let gap        = size.action_Gap
        let width      = Math.max(0, .fit.position.x - box.x - size.inspector_Padding)
        let bottom     = box.bottom() - size.inspector_RowGap
        let y          = bottom - .titleFont.height
        let title      = Painter.elideString(.fileTitle, .titleFont, width)
        let titleWidth = Painter.measureString(title, .titleFont).width
        let suffix     = Painter.elideString(.fileSuffix, .suffixFont, Math.max(0, width - titleWidth))
        let radius     = size.corner_Control
        painter.fillRoundRect(.fit.position, radius, radius, colors.surface)
        painter.drawRoundRect(.fit.position, radius, radius, colors.line)
        let dot    = radius
        let labelX = box.x + dot + 2 * gap
        let labelY = y - .formatFont.height - gap
        let label  = Painter.elideString(.format, .formatFont, Math.max(0, width - dot - 2 * gap))
        if label.count
        {
            painter.fillRoundRect({box.x, labelY + (.formatFont.height - dot) * 0.5, dot, dot}, size.corner_Chip, size.corner_Chip, colors.arc)
            painter.drawString(labelX, labelY, label, .formatFont, colors.softText)
        }

        painter.drawString(box.x, y, title, .titleFont, colors.text)
        if title.count == .fileTitle.count
        {
            painter.drawString(box.x + titleWidth, y, suffix, .suffixFont, colors.softText)
        }
    }
}
