#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

#[Swag.ReflectPublic]
struct Navigation
{
    using wnd: Wnd

    fileTitle, fileSuffix: String
    format: string = ""
    native, gzip, ready:   bool

    late
    {
        titleFont, suffixFont, formatFont: *Font
        occurrences: *IconButton
    }
}

impl Navigation
{
    func create(parent: *Wnd, path: string)->*Navigation
    {
        let size        = parent.themeMetrics()
        let height      = themeActionButtonSize(size) + TraceSpacing + size.inspector_RowGap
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

        result.occurrences            = Viewer.createReadingButton(result, .Rows, .Checkable)
        result.occurrences.dockStyle  = .None
        result.occurrences.sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.ToggleOccurrences) }
        result.ready                  = true
        result.translate()
        result.arrange()
        result.refresh(null)
        return result
    }

    mtd refresh(timeline: maybe *Timeline)
    {
        .occurrences.enable(timeline and timeline.document.count != 0)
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
        // The shared inspector can leave a narrow column. Shorten the trace title
        // before taking space from the inline search field.
        let titleLimit = Math.min(available * 0.45, Math.max(0, available - 104))
        let textRoom = Math.min(Math.max(title, format) + 3 * TraceSpacing, titleLimit)
        let width    = Math.min(2 * ViewerWindow.SearchFieldWidth + 2 * height, available - textRoom)
        return {right - width, .actionsTop(height), width, height}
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
        .format = .native ? strings.ui_NativeFormat : .gzip ? strings.ui_GzipFormat : strings.ui_JsonFormat
        .occurrences.toolTip = strings.cmd_ToggleOccurrences
    }

    private mtd actionsTop(height: f32)->f32
    {
        return Math.round((.clientRect().height - .themeMetrics().inspector_RowGap - height) * 0.5)
    }

    private mtd arrange()
    {
        if not .ready
        {
            return
        }

        let box           = .clientRect()
        let size          = .themeMetrics()
        let height        = themeActionButtonSize(size)
        let y             = .actionsTop(height)
        let readingHeight = Math.min(height, .occurrences.maxSize.y)
        .occurrences.setPosition(box.right() - height, Math.round(y + (height - readingHeight) * 0.5), height, readingHeight)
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
        let gap        = TraceSpacing
        let search     = .searchSlot()
        let width      = Math.max(0, search.x - box.x - 2 * gap)
        let labelGap   = gap * 0.5
        let textHeight = .titleFont.height + labelGap + .formatFont.height
        let y          = Math.round(search.vertCenter() - textHeight * 0.5)
        let title      = Painter.elideString(.fileTitle, .titleFont, width)
        let titleWidth = Painter.measureString(title, .titleFont).width
        let suffix     = Painter.elideString(.fileSuffix, .suffixFont, Math.max(0, width - titleWidth))
        let format     = Painter.elideString(.format, .formatFont, width)
        painter.drawString(box.x, y + .titleFont.height + labelGap, format, .formatFont, colors.softText)
        painter.drawString(box.x, y, title, .titleFont, colors.text)
        if title.count == .fileTitle.count
        {
            painter.drawString(box.x + titleWidth, y, suffix, .suffixFont, colors.softText)
        }
    }
}
