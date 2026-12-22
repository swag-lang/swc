#global internal
#global namespace Viewers.Picture

using Core, Pixel, Gui

// Curve of the counts of a picture, from its smallest value at the left to its largest at the right.
//
// It draws the channels the picture shows: the three colors over luminance, or one alone. Heights
// follow the square root of the counts, and the two end values, which clipping can fill, do not
// set the scale.
struct HistogramView
{
    using wnd: Wnd

    late panel: *Panel

    hovered:    f32 = -1     // Place of the pointer across the curve, or negative.
    sigHovered: SigArray!{func||(*Wnd)}
}

private impl HistogramView
{
    // Returns the channels drawn for the rendition in force, the one behind first.
    mtd shownChannels()->Array!{ImageChannel}
    {
        var result: #returntype
        let histogram = ref .panel.analysis.reading.histogram
        switch #complete .panel.analysis.rendition
        {
        case .Composite, .Opaque: result.add([ImageChannel.Luminance, .Red, .Green, .Blue])
        case .Red:       result.add(ImageChannel.Red)
        case .Green:     result.add(ImageChannel.Green)
        case .Blue:      result.add(ImageChannel.Blue)
        case .Alpha:     result.add(ImageChannel.Alpha)
        case .Luminance: result.add(ImageChannel.Luminance)
        }

        for i in reversed(result.count) where not histogram.hasChannel(result[i])
        {
            result.removeAtOrdered(i)
        }

        // The channels of a gray picture are all its luminance.
        if result.isEmpty()
        {
            result.add(ImageChannel.Luminance)
        }

        return result
    }

    mtd channelInk(channel: ImageChannel)->Color
    {
        let colors = .themeColors()
        switch #complete channel
        {
        case .Red:       return colors.critical
        case .Green:     return colors.added
        case .Blue:      return colors.arc
        case .Alpha:     return colors.softText
        case .Luminance: return colors.softText
        }
    }
}

impl IWnd for HistogramView
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let client  = .clientRect()
        let corner  = .themeRects().btnIcon_RoundSquareBk.radius
        painter.fillRoundRect(client, corner, corner, colors.ground)
        if not .panel.analysis.hasReading
        {
            return
        }

        let columns  = cast(u64, Math.max(client.width - 2 * Inset, 1))
        let height   = client.height - 2 * Inset
        let shown    = .shownChannels()
        let alone    = shown.count == 1
        let baseline = client.bottom() - Inset
        for channel in shown
        {
            let bins = groupedBins(.panel.analysis.reading.histogram.channel(channel), columns)
            var peak = 0_u64
            for count, index in bins where index != 0 and index + 1 != bins.count
            {
                peak = Math.max(peak, count)
            }

            if not peak
            {
                peak = Math.max(bins[0], bins.back(), 1)
            }

            var ink = .channelInk(channel)
            ink.a = alone ? 220 : (channel == .Luminance ? 70 : 120)
            for column in columns
            {
                let count = bins[column * bins.count / columns]
                if count
                {
                    let bar = Math.max(1, height * Math.sqrt(Math.min(cast(f32, count) / cast(f32, peak), 1)))
                    painter.fillRect(client.x + Inset + cast(f32, column), baseline - bar, 1, bar, ink)
                }
            }
        }

        if .hovered >= 0
        {
            painter.fillRect(client.x + Inset + Math.floor(.hovered * cast(f32, columns - 1)), client.y + Inset, 1, height, colors.text)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        var next = -1.0_f32
        if evt.kind == .Move or evt.kind == .Enter
        {
            let local = .surfaceToLocal(evt.surfacePos)
            let width = Math.max(.clientRect().width - 2 * Inset - 1, 1)
            next = Math.clamp((local.x - Inset) / width, 0, 1)
        }
        else if evt.kind != .Leave
        {
            evt.accepted = false
            return
        }

        if next != .hovered
        {
            .hovered = next
            .sigHovered.call(me)
            .invalidate()
        }
    }
}

impl HistogramView
{
    const Height = 104.0     // Height of the curve and its air.
    const Inset  = 6.0       // Air between the ground of the curve and its bars.

    // Returns the bin under the pointer in a histogram of `count` bins.
    mtd hoveredBin(count: u64)->u64 => cast(u64, Math.round(Math.max(.hovered, 0) * cast(f32, count - 1)))

    // Returns the value under the pointer and how many samples of the front channel hold it.
    mtd reading()->String
    {
        if .hovered < 0 or not .panel.analysis.hasReading
        {
            return {}
        }

        let histogram = ref .panel.analysis.reading.histogram
        let shown     = .shownChannels()
        let channel   = shown.count == 1 ? shown[0] : ImageChannel.Luminance
        let bins      = histogram.channel(channel).bins.toSlice()
        let bin       = .hoveredBin(bins.count)
        let value     = histogram.minimum + (histogram.maximum - histogram.minimum) * cast(f32, bin) / cast(f32, bins.count - 1)
        return Format.toString(texts().ui_HistogramLevel, sampleText(histogram, value), Viewer.groupThousands(bins[bin]))
    }
}

// Writes a sample as the picture stores it: the level of an integer channel, or a decimal value.
func sampleText(histogram: *const ImageHistogram, value: f32)->String
{
    if histogram.pixelFormat.isFloat()
    {
        return Format.toString("%{f3}", value)
    }

    let last = histogram.pixelFormat.bitDepth() == 8 ? 255.0_f32 : 65535
    return Format.toString("%", cast(u32, Math.round(value * last)))
}

// The inspector docked beside the picture: what was counted, the curve, one row for each channel
// that can be shown alone, and the clipped share.
struct HistogramPanel
{
    using panel: FloatingPanel

    late
    {
        view:          *Panel
        titleLabel:    *Label
        optionsButton: *IconButton
        closeButton:   *IconButton
        scopeLabel:    *Label
        histogram:     *HistogramView
        readingLabel:  *Label
        channels:      *ListCtrl
        clippingCheck: *CheckButton
    }

    rows:       Array!{ImageRendition}     // Rendition of each line of `channels`.
    lines:      Array!{*ListLine}          // Those lines, owned by the list.
    refreshing: bool     // Whether the list is following the view rather than the reader.
}

private impl HistogramPanel
{
    mtd createTextLine(height: f32)->*Label
    {
        with let label = Label.create(me, "", {0, 0, 0, height}, null, .SecondaryText | .Ellipsis)
        {
            .dockStyle = .Top
            .style.setFont(me.theme().createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        return label
    }

    mtd createHeader()
    {
        let side        = themeCompactButtonSize(.themeMetrics())
        let glyph       = themeRowIconSize(.themeMetrics())
        with let header = Wnd.create!{Wnd}(me, Math.Rectangle{0, 0, 0, side})
        {
            .dockStyle       = .Top
            .backgroundStyle = .Transparent
        }

        with .closeButton = IconButton.create(header, .theme().icon(.WndClose, glyph), Math.Rectangle{0, 0, side, side})
        {
            .updateFlags(.IconOnly)
            .dockStyle  = .Right
            .sigPressed += func|view = me.view|(_) { view.sendCommandEvent(PictureCommands.Histogram) }
        }

        with .optionsButton = IconButton.create(header, .theme().icon(.Options, glyph), Math.Rectangle{0, 0, side, side})
        {
            .updateFlags(.IconOnly)
            .dockStyle  = .Right
            .sigPressed += func|panel = me|(_) { panel.showOptions() }
        }

        with .titleLabel = Label.create(header, "", Math.Rectangle{0, 0, 0, side})
        {
            .dockStyle = .Center
            .style.setFont(me.theme().createDefaultFont(13, .Bold), .Regular)
            .setTextAlignment(.Left, .Center)
        }
    }

    mtd createChannelList()
    {
        with .channels = ListCtrl.createMultiColumns(me, {0, 0, 0, 0})
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .style.setFont(me.theme().createDefaultFontFs(12), .Regular)
            .setSelectionMode(.Single)
            .setLineHeight(24)
            .setFirstColumnIconMargin(false)
            .updateFlags(.HotTrack | .Ellipsis)
            .scrollWnd.updateFlags(.DisableHorizontal)
            .header.form = .Transparent
            .header.updateFlags(remove: .Clickable | .Separators)
            .addColumn("", 134)
            .addColumn("", 58, align: .Right)
            .addColumn("", 58, align: .Right)
            .addColumn("", 58, align: .Right)
            .sigSelectionChanged += func|panel = me|(list)
            {
                if panel.refreshing
                {
                    return
                }

                for rendition, index in panel.rows where list.isLineSelected(cast(u32, index))
                {
                    let option = Viewer.enumOption("channel", rendition)
                    panel.view.sendCommandEvent(PictureCommands.SetChannel, [option.toString()])
                    return
                }
            }
        }
    }

    // Names the pixels counted, their extent and the depth they were counted at.
    mtd scopeText()->String
    {
        let analysis = ref .view.analysis
        if not analysis.failure.isEmpty()
        {
            return analysis.failure
        }

        if not analysis.hasReading
        {
            return String.from(texts().ui_HistogramCounting)
        }

        let area  = .view.readingArea()
        let name  = analysis.reading.area == .Visible ? texts().ui_ScopeVisible : texts().ui_ScopeImage
        let depth = analysis.reading.histogram.pixelFormat.bitDepth()
        return Format.toString(texts().ui_HistogramScope, name, cast(u32, area.width), cast(u32, area.height), depth)
    }

    mtd channelOf(rendition: ImageRendition)->ImageChannel
    {
        let histogram = ref .view.analysis.reading.histogram
        var result    = ImageChannel.Luminance
        switch rendition
        {
        case .Red:   result = .Red
        case .Green: result = .Green
        case .Blue:  result = .Blue
        case .Alpha: result = .Alpha
        default:     break
        }

        return histogram.hasChannel(result) ? result : .Luminance
    }

    mtd refreshChannels()
    {
        .refreshing = true
        defer .refreshing = false

        let histogram = ref .view.analysis.reading.histogram
        let rows      = .view.renditions()
        if rows != .rows
        {
            .rows = rows
            .channels.clear()
            .lines.clear()
            for rendition in .rows
            {
                .lines.add(.channels.createLine(renditionName(rendition)))
            }
        }

        for rendition, index in .rows
        {
            let line = .lines[index]
            line.setItem(0, renditionName(rendition))
            let measured = .view.analysis.hasReading and rendition != .Composite and rendition != .Opaque
            let channel  = measured ? histogram.channel(.channelOf(rendition)) : null
            var levels: [3] String
            if channel and channel.count
            {
                levels = [sampleText(histogram, channel.minimum), sampleText(histogram, channel.mean), sampleText(histogram, channel.maximum)]
            }

            for level, column in levels
            {
                line.setItem(cast(u32, column + 1), level.toString()).horzAlign = .Right
            }

            if rendition == .view.analysis.rendition
            {
                .channels.selectLine(cast(u32, index))
            }
        }

        .channels.invalidate()
    }

    mtd describeOptions(page: *OptionSheet.Page)
    {
        let local = texts()
        let view  = .view
        page.addSegments(local.ui_ScopeTitle, [local.ui_ScopeImage, local.ui_ScopeVisible], g_Inspection.area == .Visible ? 1 : 0, func|view|(index)
        {
            let option = Viewer.enumOption("area", index ? HistogramArea.Visible : .Image)
            view.sendCommandEvent(PictureCommands.ConfigureInspection, [option.toString()])
        })
        page.addSegments(local.ui_ShadowThreshold, ["0 %", "1 %", "2 %", "5 %"], levelIndex(ShadowLevels, g_Inspection.thresholds.shadow), func|view|(index)
        {
            let option = Format.toString("--shadow=%", ShadowLevels[index])
            view.sendCommandEvent(PictureCommands.ConfigureInspection, [option.toString()])
        })
        page.addSegments(local.ui_HighlightThreshold, ["95 %", "98 %", "99 %", "100 %"], levelIndex(HighlightLevels, g_Inspection.thresholds.highlight), func|view|(index)
        {
            let option = Format.toString("--highlight=%", HighlightLevels[index])
            view.sendCommandEvent(PictureCommands.ConfigureInspection, [option.toString()])
        })
        page.addSegments(local.ui_GridThreshold, ["400 %", "800 %", "1600 %"], levelIndex(GridLevels, g_Inspection.gridZoom), func|view|(index)
        {
            let option = Format.toString("--grid-zoom=%", GridLevels[index])
            view.sendCommandEvent(PictureCommands.ConfigureInspection, [option.toString()])
        })
    }
}

private const GridLevels      = [400_u32, 800, 1600]
private const ShadowLevels    = [0_u32, 1, 2, 5]
private const HighlightLevels = [95_u32, 98, 99, 100]

// Returns the segment of the level in force, or none when it was typed between two of them.
private func levelIndex(levels: [..] const u32, threshold: f32)->u32
{
    for level, index in levels where Math.isEqualEpsilon(threshold * 100, cast(f32, level), 0.001)
    {
        return cast(u32, index)
    }

    return Swag.U32.Max
}

impl HistogramPanel
{
    const Width = 376.0     // Room for the longest channel name and three 16-bit levels.

    mtd showOptions()
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|panel = me|(page) { panel.describeOptions(page) }, owner: .view)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    // Shows the published reading and the choices of the view.
    mtd refresh()
    {
        if not .isLocallyVisible()
        {
            return
        }

        let analysis = ref .view.analysis
        .scopeLabel.setText(.scopeText())
        .refreshReading()
        .refreshChannels()
        .clippingCheck.setState(analysis.markClipping ? .Checked : .Unchecked)
        .histogram.invalidate()
    }

    // Reads the value under the pointer, or the clipped shares while the pointer is elsewhere.
    mtd refreshReading()
    {
        let analysis = ref .view.analysis
        if .histogram.hovered >= 0 or not analysis.hasReading
        {
            .readingLabel.setText(.histogram.reading())
            return
        }

        let histogram = ref analysis.reading.histogram
        let total     = Math.max(histogram.pixelCount, 1)
        let shadows   = histogram.shadowPixels ? shareText(histogram.shadowPixels, total) : String.from("0%")
        let lights    = histogram.highlightPixels ? shareText(histogram.highlightPixels, total) : String.from("0%")
        .readingLabel.setText(Format.toString(texts().ui_Clipped, shadows, lights))
    }

    mtd retranslate()
    {
        let local = texts()
        .titleLabel.setText(local.ui_Histogram)
        .optionsButton.toolTip          = local.ui_InspectionOptions
        .closeButton.toolTip            = local.ui_CloseHistogram
        .channels.header.itemAt(0).name = local.ui_ColumnChannel
        .channels.header.itemAt(1).name = local.ui_ColumnMinimum
        .channels.header.itemAt(2).name = local.ui_ColumnMean
        .channels.header.itemAt(3).name = local.ui_ColumnMaximum
        .channels.header.invalidate()
        .clippingCheck.name.set(local.ui_ShowClipping)
        .clippingCheck.invalidateLayout()
        .refresh()
    }

    func create(view: *Panel)->*HistogramPanel
    {
        let air         = view.themeMetrics().floating_Inset
        with let result = Wnd.create!{HistogramPanel}(view, null, {0, 0, Width, 0}, "scope.image.histogramPanel")
        {
            .view            = view
            .backgroundStyle = .Transparent
            .dockStyle       = .Right
            .margin          = {0, air, air, air}
            .padding         = {16, 12, 16, 12}
            .setShadow(false)
            .hide()
        }

        result.createHeader()
        result.scopeLabel = result.createTextLine(24)
        with result.histogram = Wnd.create!{HistogramView}(result, {0, 0, 0, HistogramView.Height})
        {
            .panel           = view
            .dockStyle       = .Top
            .backgroundStyle = .Transparent
            .sigHovered      += func|result|(_) { result.refreshReading() }
        }

        result.readingLabel = result.createTextLine(24)
        with result.clippingCheck = CheckButton.create(result, "")
        {
            .dockStyle  = .Top
            .sigChanged += func|view|(_) { view.sendCommandEvent(PictureCommands.Clipping) }
        }

        result.createChannelList()
        result.retranslate()
        return result
    }
}
