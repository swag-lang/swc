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
    compactFit, compactFind: bool

    late
    {
        titleFont, suffixFont, formatFont: *Font
        zoomOut, zoomIn:       *IconButton
        fit, find:            *PushButton
    }
}

impl Navigation
{
    func create(parent: *Wnd, path: string)->*Navigation
    {
        let size   = parent.themeMetrics()
        let height = 2 * size.wnd_CaptionButtonHeight + size.action_Gap
        with let result = Wnd.create!{Navigation}(parent, "scope.trace.navigation", {0, 0, 0, height})
        {
            .dockStyle = .Top
            let name   = Path.fileName(path) orelse path
            let lower  = String.toLower(name)
            .native    = isPerfettoPath(path)
            .gzip      = Utf8.endsWith(lower, ".gz")
            let stem   = Path.fileNameWithoutExtension(name) orelse name
            let title  = Utf8.endsWith(lower, ".json.gz") ? (Path.fileNameWithoutExtension(stem) orelse stem) : stem
            .fileTitle = title.count ? title : name
            .fileSuffix = name[.fileTitle.count to]
            .refreshFonts()
        }

        result.zoomOut = Viewer.createActionButton(result, .ZoomOut)
        result.zoomIn  = Viewer.createActionButton(result, .ZoomIn)
        result.fit     = PushButton.create(result, texts().ui_Fit, form: .Flat)
        result.find    = PushButton.create(result, texts().ui_Find, form: .Normal)
        result.zoomOut.sigPressed += func|view = result|(_) { view.sendCommandEvent(TraceCommands.ZoomOut) }
        result.zoomIn.sigPressed  += func|view = result|(_) { view.sendCommandEvent(TraceCommands.ZoomIn) }
        result.fit.sigPressed     += func|view = result|(_) { view.sendCommandEvent(TraceCommands.Fit) }
        result.find.sigPressed    += func|view = result|(_) { view.sendCommandEvent(ViewerCommands.Find) }
        result.ready = true
        result.translate()
        result.arrange()
        result.refresh(null)
        return result
    }

    mtd refresh(timeline: maybe *Timeline)
    {
        let zoomIn = timeline and timeline.document.count != 0 and timeline.span > timeline.minimumSpan()
        let zoomOut = timeline and timeline.document.count != 0 and timeline.span < timeline.document.duration
        .zoomIn.enable(zoomIn)
        .zoomOut.enable(zoomOut)
        .fit.enable(zoomOut)
        .find.enable(timeline and timeline.document.count != 0)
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
        .format          = .native ? strings.ui_NativeFormat : .gzip ? strings.ui_GzipFormat : strings.ui_JsonFormat
        .zoomOut.toolTip = strings.cmd_ZoomOut
        .zoomIn.toolTip  = strings.cmd_ZoomIn
        .fit.toolTip     = strings.cmd_Fit
        .find.toolTip    = strings.ui_Find
        .fit.setText(.compactFit ? "" : strings.ui_Fit)
        .find.setText(.compactFind ? "" : strings.ui_Find)
        if .compactFit
        {
            .fit.setIcon(.theme().icon(.FitView, themeRowIconSize(.themeMetrics())))
        }
        .find.setIcon(.theme().icon(.Search, themeRowIconSize(.themeMetrics())))
    }

    private mtd arrange()
    {
        if not .ready
        {
            return
        }

        let box    = .clientRect()
        let size   = .themeMetrics()
        let height = size.control_InspectorHeight + size.action_Gap
        let inset  = size.action_Gap
        let fitLabel  = Painter.measureString(texts().ui_Fit, .formatFont).width + 2 * size.inspector_Padding
        let findLabel = Painter.measureString(texts().ui_Find, .formatFont).width + size.inspector_LabelWidth
        let reserve   = 2 * height + 4 * inset + size.inspector_LabelWidth * 2
        let compactFind = box.width < fitLabel + findLabel + reserve
        let compactFit  = box.width < fitLabel + height + reserve
        if .compactFit != compactFit or .compactFind != compactFind
        {
            .compactFit  = compactFit
            .compactFind = compactFind
            .fit.clearIcon()
            .translate()
        }

        let fit    = compactFit ? height : fitLabel
        let find   = compactFind ? height : findLabel
        let y      = box.bottom() - height - size.inspector_RowGap
        var right  = box.right()
        .find.setPosition(right - find, y, find, height)
        right -= find + 2 * inset
        .fit.setPosition(right - fit, y, fit, height)
        right -= fit
        .zoomIn.setPosition(right - height, y, height, height)
        right -= height
        .zoomOut.setPosition(right - height, y, height, height)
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
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let box     = .clientRect()
        let size    = .themeMetrics()
        let gap     = size.action_Gap
        let width   = Math.max(0, .zoomOut.position.x - box.x - size.inspector_Padding)
        let bottom  = box.bottom() - size.inspector_RowGap
        let y       = bottom - .titleFont.height
        let title   = Painter.elideString(.fileTitle, .titleFont, width)
        let titleWidth = Painter.measureString(title, .titleFont).width
        let suffix  = Painter.elideString(.fileSuffix, .suffixFont, Math.max(0, width - titleWidth))
        let radius  = size.corner_Control
        let tools   = Math.Rectangle{.zoomOut.position.x, .zoomOut.position.y,
                                     .fit.position.right() - .zoomOut.position.x, .zoomOut.position.height}
        painter.fillRoundRect(tools, radius, radius, colors.surface)
        painter.drawRoundRect(tools, radius, radius, colors.line)
        let dot     = radius
        let labelX  = box.x + dot + 2 * gap
        let labelY  = y - .formatFont.height - gap
        let label   = Painter.elideString(.format, .formatFont, Math.max(0, width - dot - 2 * gap))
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
