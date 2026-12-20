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
        occurrences: *IconButton
    }
}

impl Navigation
{
    func create(parent: *Wnd, path: string)->*Navigation
    {
        let size        = parent.themeMetrics()
        let height      = themeActionButtonSize(size) + size.action_Gap + size.inspector_RowGap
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
        result.occurrences = Viewer.createReadingButton(result, .Rows, .Toggle)
        result.occurrences.dockStyle = .None
        result.occurrences.sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.ToggleOccurrences) }
        result.ready = true
        result.translate()
        result.arrange()
        result.refresh(null)
        return result
    }

    mtd refresh(timeline: maybe *Timeline)
    {
        .occurrences.enable(timeline and timeline.document.count != 0)
        .fit.enable(timeline and timeline.document.count != 0 and timeline.span < timeline.document.duration)
    }

    mtd searchSlot()->Math.Rectangle
    {
        let box       = .clientRect()
        let size      = .themeMetrics()
        let height    = themeActionButtonSize(size)
        let right     = Math.max(box.x, .occurrences.position.x - size.action_Gap)
        let available = right - box.x
        let title     = Painter.measureString(.fileTitle, .titleFont).width +
                        Painter.measureString(.fileSuffix, .suffixFont).width
        let format   = Painter.measureString(.format, .formatFont).width
        let textRoom = Math.min(Math.max(title, format) + 3 * size.action_Gap, available * 0.45)
        let width    = Math.min(2 * ViewerWindow.SearchFieldWidth + 2 * height, available - textRoom)
        return {right - width, .fit.position.y, width, height}
    }

    private mtd refreshFonts()
    {
        let size    = .themeMetrics()
        let heading = size.wnd_TitleFontSize + size.sectionLabel_FontSize
        .titleFont  = .theme().createDefaultFont(heading, .SemiBold)
        .suffixFont = .theme().createDefaultFont(heading)
        .formatFont = .theme().createDefaultFont(size.wnd_TitleFontSize)
    }

    private mtd translate()
    {
        let strings = texts()
        .format      = .native ? strings.ui_NativeFormat : .gzip ? strings.ui_GzipFormat : strings.ui_JsonFormat
        .fit.toolTip = strings.cmd_Fit
        .occurrences.toolTip = strings.cmd_ToggleOccurrences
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

        let box      = .clientRect()
        let size     = .themeMetrics()
        let height   = themeActionButtonSize(size)
        let fitLabel = Painter.measureString(texts().ui_Fit, .formatFont).width + 2 * size.inspector_Padding
        let compact  = box.width * 0.4 < fitLabel + size.inspector_LabelWidth
        if .compactFit != compact
        {
            .compactFit = compact
            .fit.clearIcon()
            .translate()
        }

        let fit = compact ? height : fitLabel
        let y   = Math.round((box.height - size.inspector_RowGap - height) * 0.5)
        .fit.setPosition(box.right() - fit, y, fit, height)
        let readingHeight = Math.min(height, .occurrences.maxSize.y)
        .occurrences.setPosition(.fit.position.x - height - size.action_Gap,
                                 Math.round(y + (height - readingHeight) * 0.5), height, readingHeight)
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
        let search     = .searchSlot()
        let width      = Math.max(0, search.x - box.x - 2 * gap)
        let labelGap   = gap * 0.5
        let textHeight = .titleFont.height + labelGap + .formatFont.height
        let y          = Math.round(search.vertCenter() - textHeight * 0.5)
        let title      = Painter.elideString(.fileTitle, .titleFont, width)
        let titleWidth = Painter.measureString(title, .titleFont).width
        let suffix     = Painter.elideString(.fileSuffix, .suffixFont, Math.max(0, width - titleWidth))
        let radius     = size.corner_Control
        painter.fillRoundRect(.fit.position, radius, radius, colors.surface)
        painter.drawRoundRect(.fit.position, radius, radius, colors.line)
        let format = Painter.elideString(.format, .formatFont, width)
        painter.drawString(box.x, y + .titleFont.height + labelGap, format, .formatFont, colors.softText)
        painter.drawString(box.x, y, title, .titleFont, colors.text)
        if title.count == .fileTitle.count
        {
            painter.drawString(box.x + titleWidth, y, suffix, .suffixFont, colors.softText)
        }
    }
}
