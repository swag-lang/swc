#global internal
#global namespace Viewers.Picture

using Core, Core.Errors, Pixel, Gui

// Pixels the histogram counts.
enum HistogramArea
{
    Image       // The whole picture, or the whole frame of a set.
    Visible     // The part of the picture inside the viewport.
}

// How the reader inspects pictures. It holds from one picture to the next, so walking a folder
// keeps the panel, the counted area and its thresholds. What a picture shows of itself, an isolated
// channel or its clipping, belongs to its own view instead.
struct InspectionSettings
{
    histogramOpen: bool
    area:          HistogramArea
    thresholds:    ClippingThresholds
    smooth:        bool     // Whether an enlarged picture blends its pixels.
    pixelGrid:     bool
    gridZoom:      f32 = 8     // Smallest scale showing the pixel grid.
}

var g_Inspection: InspectionSettings

// A published histogram and what it was read from.
struct HistogramReading
{
    histogram: ImageHistogram
    area:      HistogramArea
    region:    Math.Rectangle     // Pixels counted, from the top-left corner of the picture.
}

// The histogram of the picture in view and the job that counts it.
//
// One job runs at a time, on a worker. A change of view, frame or thresholds during a count is
// taken up once by the next count, so a playing animation or a long pan never queues work.
struct PictureAnalysis
{
    rendition:    ImageRendition
    markClipping: bool
    task:         Swag.Task!{HistogramReading}
    frame:        Image     // Movie frame the job counts, or empty when it reads the still picture of the view.
    reading:      HistogramReading
    hasReading:   bool
    stale:        bool     // Whether the picture or the request changed since the last count began.
    requested:    bool     // Whether a caller asked for a reading while the panel is closed.
    failure:      String
}

private struct ZoomRequest
{
    #[CommandLine.ArgParams(help: "Zoom, from 2 to 6400 percent. Without it, a prompt opens.")]
    percent: f32
}

struct ChannelRequest
{
    #[CommandLine.ArgParams(help: "Channel to show alone, or the whole picture.")]
    channel: ImageRendition
}

struct InspectionRequest
{
    #[CommandLine.ArgParams(help: "Part of the picture that is measured.")]
    area: HistogramArea

    #[CommandLine.ArgParams(help: "Level under which shadows are marked, in percent.")]
    shadow: f32

    #[CommandLine.ArgParams(help: "Level above which highlights are marked, in percent.")]
    highlight: f32

    #[CommandLine.ArgParams(help: "Smallest zoom that shows the pixel grid, in percent.")]
    gridZoom: f32
}

private struct ReadHistogramRequest
{
    #[CommandLine.ArgParams(help: "Groups in the distribution of each channel, up to 1024.")]
    bins: u32
}

// One channel of a [[HistogramReport]]. Samples are on the scale from zero to one.
struct HistogramChannelReport
{
    channel:    ImageChannel
    count:      u64
    minimum:    f32
    maximum:    f32
    mean:       f32
    shadows:    u64
    highlights: u64
    bins:       Array!{u64}     // Counts from the smallest value to the largest, when asked for.
}

// What `scope.image.readHistogram` returns. `ready` is false while the worker counts.
struct HistogramReport
{
    ready:               bool
    failure:             String
    area:                HistogramArea
    x, y, width, height: s32
    pixelFormat:         PixelFormat
    bitDepth:            u32
    convertedToSrgb:     bool     // The counts are of displayed values, which are not the samples of the file.
    pixels:              u64
    shadowPixels:        u64
    highlightPixels:     u64
    nonFinitePixels:     u64
    shadowThreshold:     f32
    highlightThreshold:  f32
    minimum:             f32     // Value of the first bin.
    maximum:             f32     // Value of the last bin.
    shownChannel:        ImageRendition
    marksClipping:       bool
    channels:            Array!{HistogramChannelReport}
}

func renditionName(rendition: ImageRendition)->string
{
    let labels = texts()
    switch #complete rendition
    {
    case .Composite: return labels.ui_ChannelColor
    case .Opaque:    return labels.ui_ChannelOpaque
    case .Red:       return labels.ui_ChannelRed
    case .Green:     return labels.ui_ChannelGreen
    case .Blue:      return labels.ui_ChannelBlue
    case .Alpha:     return labels.ui_ChannelAlpha
    case .Luminance: return labels.ui_ChannelLuminance
    }
}

// Sums the bins of `channel` into `count` groups of consecutive values.
func groupedBins(channel: *const ImageChannelHistogram, count: u64)->Array!{u64}
{
    var result: #returntype
    let bins = channel.bins.count
    if not bins or not count
    {
        return result
    }

    let groups = Math.min(count, bins)
    result.resize(groups)
    for index in groups
    {
        var total = 0_u64
        for bin in index * bins / groups until (index + 1) * bins / groups
        {
            total += channel.bins[bin]
        }

        result[index] = total
    }

    return result
}

impl Panel
{
    // Reports whether the view holds decoded samples to count and to isolate; a drawing has none.
    mtd canAnalyze()->bool => .imageView.hasPicture()

    // Returns the renditions the picture can show, in the order the reader is offered them.
    mtd renditions()->Array!{ImageRendition}
    {
        var result: #returntype
        if not .canAnalyze()
        {
            return result
        }

        result.add(.Composite)
        if .imageView.pictureHasAlpha()
        {
            result.add(.Opaque)
        }

        result.add([ImageRendition.Luminance, .Red, .Green, .Blue])
        if .imageView.pictureHasAlpha()
        {
            result.add(.Alpha)
        }

        return result
    }

    mtd setRendition(rendition: ImageRendition)
        where ends any Surface
    {
        .analysis.rendition = rendition
        .applyInspection()
    }

    mtd setClippingMarks(marked: bool)
        where ends any Surface
    {
        .analysis.markClipping = marked
        .applyInspection()
    }

    // Restores the inspection of a picture opened again.
    mtd setInspection(rendition: ImageRendition, marked: bool)
        where ends any Surface
    {
        .analysis.rendition    = rendition
        .analysis.markClipping = marked
        .applyInspection()
    }

    // Counts the visible area again once the view moves.
    mtd followViewport()
    {
        if g_Inspection.area == .Visible
        {
            .requestAnalysis()
        }
    }

    // Presents the picture as the reader inspects it; its decoded pixels stay as they are.
    mtd applyInspection()
        where ends any Surface
    {
        let inspection = ImageInspection{rendition: .analysis.rendition,
                                         markClipping: .analysis.markClipping,
                                         thresholds: g_Inspection.thresholds}
        if inspection.isNeutral()
        {
            .imageView.setPixelFilter(null)
        }
        else
        {
            .imageView.setPixelFilter(func|inspection|(image) => image.inspected(inspection))
        }

        .histogramPanel.refresh()
        if not .facts.width.isEmpty()
        {
            .services.showDetails(me, .shownDetails())
        }

        .services.chromeChanged(me)
    }

    mtd applySampling()
    {
        .imageView.setSampling(g_Inspection.smooth ? .Linear : .Pixel)
        .imageView.setPixelGrid(g_Inspection.pixelGrid ? g_Inspection.gridZoom : 0)
        .services.chromeChanged(me)
    }

    mtd showHistogram(open: bool)
    {
        g_Inspection.histogramOpen = open
        .refreshHistogramPanel()
        if open
        {
            .requestAnalysis()
        }

        .services.chromeChanged(me)
    }

    // Shows the panel beside a picture that has samples, when the reader keeps it open.
    mtd refreshHistogramPanel()
    {
        let shown = g_Inspection.histogramOpen and not .embedded and (.canAnalyze() or .waitingForPicture)
        if shown != .histogramPanel.isLocallyVisible()
        {
            .histogramPanel.show(shown)
            .applyLayout()
        }

        .histogramPanel.refresh()
    }

    // Counts the picture again, now or as soon as the count in progress ends.
    mtd requestAnalysis()
    {
        if not .canAnalyze() or .retired
        {
            return
        }

        // A closed panel counts nothing, but its last reading no longer describes the view.
        let analysis = ref .analysis
        analysis.stale = true
        if not .histogramPanel.isLocallyVisible() and not analysis.requested
        {
            return
        }

        if analysis.task.isPending() or analysis.task.isDone()
        {
            return
        }

        analysis.stale = false
        let area   = g_Inspection.area
        let region = area == .Visible ? .imageView.visibleRegion() : Math.Rectangle{}
        if area == .Visible and region.isEmpty()
        {
            return
        }

        // The frame of a movie moves on while the worker counts, so the job takes a copy of it.
        // The pixels of a still picture are borrowed, and drained before anything replaces them.
        analysis.frame = {}
        if .imageView.movie.isValid()
        {
            analysis.frame = .imageView.movie.frame
        }

        let options   = ImageHistogramOptions{region: region, thresholds: g_Inspection.thresholds}
        let imageView = .imageView
        analysis.task.submit(func|imageView, analysis, options, area|()->HistogramReading fail
        {
            var result: HistogramReading
            result.area      = area
            result.region    = options.region
            result.histogram = analysis.frame.isValid() ? analysis.frame.histogram(options) : try imageView.histogram(options)
            return result
        },
                             .taskNotifier(ref analysis.task))
    }

    // Receives the end of a count. Returns false when `evt` belongs to other work.
    mtd claimAnalysis(evt: *TaskEvent)->bool
    {
        let analysis = ref .analysis
        if evt.task != ref analysis.task
        {
            return false
        }

        analysis.task.waitSubmission(evt.submission)
        if evt.submission != analysis.task.currentSubmission() or not analysis.task.isDone()
        {
            return true
        }

        var failure: Swag.Error
        var reading: HistogramReading
        catch { reading = try analysis.task.take() } into failure
        analysis.failure = {}
        if failure.isEmpty()
        {
            analysis.reading    = #move reading
            analysis.hasReading = true
            analysis.requested  = false
        }
        else
        {
            analysis.hasReading = false
            analysis.failure    = Viewer.FailureDiagnostic.fromError(failure.value()).detail
        }

        .histogramPanel.refresh()
        if analysis.stale
        {
            .requestAnalysis()
        }

        return true
    }

    // Stops the count and waits for the worker to release the pixels it reads. Rows and strips
    // both look at the cancellation, so the wait stays short.
    mtd drainAnalysis()
    {
        let analysis = ref .analysis
        if analysis.task.isPending()
        {
            analysis.task.cancel()
            analysis.task.wait()
        }

        if analysis.task.isDone()
        {
            discard catch analysis.task.take()
        }

        analysis.stale      = false
        analysis.hasReading = false
        analysis.failure    = {}
    }

    // Releases the worker without waiting for it. Returns whether it has let go of the picture.
    mtd retireAnalysis()->bool
    {
        .retired = true
        let analysis = ref .analysis
        if analysis.task.isPending()
        {
            analysis.task.cancel()
            if not analysis.task.isDone()
            {
                return false
            }
        }

        if analysis.task.isDone()
        {
            discard catch analysis.task.take()
        }

        return true
    }

    // Takes up the picture that just replaced the one shown.
    mtd pictureReplaced()
    {
        .refreshHistogramPanel()
        .requestAnalysis()
    }

    mtd setNamedZoom(arguments: [..] const string)
    {
        if not arguments.count
        {
            .promptZoom()
            return
        }

        var options: ZoomRequest
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.percent) and isZoomPercent(options.percent)
        {
            .imageView.setZoom(options.percent / 100)
        }
    }

    // Asks for a zoom percentage, starting from the one in force.
    mtd createZoomDialog()->*EditDlg
        where ends any Surface
    {
        let initial = Format.toString("%", .zoomPercent())
        let help    = Format.toString(texts().ui_ZoomRange, Viewer.zoomText(cast(u32, ImageView.MinZoom * 100)), Viewer.zoomText(cast(u32, ImageView.MaxZoom * 100)))
        with var options: EditDlgOptions
        {
            .title   = texts().ui_ZoomTo
            .text    = initial
            .message = help
        }

        let dialog = EditDlg.createSingleLine(unwrap .surface, options)
        dialog.edit!.setValidator(func(field)->EditBoxCheckResult => typedZoom(field.text()) ? .Valid : .InvalidVisible)
        dialog.validateResult = func|view = me, dialog|(_, result)->bool
        {
            if result != Dialog.BtnOk
            {
                return true
            }

            let percent = typedZoom(dialog.text())
            if not percent
            {
                return false
            }

            view.sendCommand!{ZoomRequest}(PictureCommands.SetZoom, {percent: percent})
            return true
        }

        return dialog
    }

    mtd promptZoom()
        where ends any Surface
    {
        if .surface
        {
            discard .createZoomDialog().doModal()
        }
    }

    mtd setNamedChannel(arguments: [..] const string)
        where ends any Surface
    {
        var options: ChannelRequest
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.channel) and .renditions().contains(options.channel)
        {
            .setRendition(options.channel)
        }
    }

    mtd configureInspection(arguments: [..] const string)
    {
        var options: InspectionRequest
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if parsed.isSet(ref options.gridZoom) and
           options.gridZoom >= 100 and
           options.gridZoom <= ImageView.MaxZoom * 100
        {
            g_Inspection.gridZoom = options.gridZoom / 100
            .applySampling()
        }

        var thresholds = g_Inspection.thresholds
        if parsed.isSet(ref options.shadow)
        {
            thresholds.shadow = options.shadow / 100
        }

        if parsed.isSet(ref options.highlight)
        {
            thresholds.highlight = options.highlight / 100
        }

        // Written so an undefined number is refused too.
        if not (thresholds.shadow >= 0 and
                thresholds.shadow < thresholds.highlight and
                thresholds.highlight <= 1)
        {
            return
        }

        g_Inspection.thresholds = thresholds
        if parsed.isSet(ref options.area)
        {
            g_Inspection.area = options.area
        }

        .applyInspection()
        .requestAnalysis()
    }

    mtd histogramReport(bins: u32)->HistogramReport
    {
        let analysis = ref .analysis

        // A playing animation moves on during every count, so the last frame counted is the answer.
        let movie   = ref .imageView.movie
        let playing = movie.isAnimated() and not movie.isPaused
        with var result: #returntype
        {
            .ready              = analysis.hasReading and (playing or (not analysis.stale and not analysis.task.isPending()))
            .failure            = analysis.failure
            .area               = g_Inspection.area
            .shadowThreshold    = g_Inspection.thresholds.shadow
            .highlightThreshold = g_Inspection.thresholds.highlight
            .shownChannel       = analysis.rendition
            .marksClipping      = analysis.markClipping
        }

        if not result.ready
        {
            return result
        }

        let histogram = ref analysis.reading.histogram
        let area      = .readingArea()
        result.x               = cast(s32, area.x)
        result.y               = cast(s32, area.y)
        result.width           = cast(s32, area.width)
        result.height          = cast(s32, area.height)
        result.pixelFormat     = histogram.pixelFormat
        result.bitDepth        = histogram.pixelFormat.bitDepth()
        result.convertedToSrgb = .showsConvertedColors()
        result.pixels          = histogram.pixelCount
        result.shadowPixels    = histogram.shadowPixels
        result.highlightPixels = histogram.highlightPixels
        result.nonFinitePixels = histogram.nonFinitePixels
        result.minimum         = histogram.minimum
        result.maximum         = histogram.maximum
        for channel in [ImageChannel.Luminance, .Red, .Green, .Blue, .Alpha] where histogram.hasChannel(channel)
        {
            let counted = histogram.channel(channel)
            result.channels.add({channel: channel,
                                 count: counted.count,
                                 minimum: counted.minimum,
                                 maximum: counted.maximum,
                                 mean: counted.mean,
                                 shadows: counted.shadows,
                                 highlights: counted.highlights,
                                 bins: groupedBins(counted, bins)})
        }

        return result
    }

    // Returns the pixels the published histogram counted.
    mtd readingArea()->Math.Rectangle
    {
        let region = .analysis.reading.region
        if not region.isEmpty()
        {
            return region
        }

        // The whole picture: a movie states the size of its frame, any other the extent probed.
        let movie = ref .imageView.movie
        return movie.isValid() ? {0, 0, cast(f32, movie.frame.width), cast(f32, movie.frame.height)} :
               {0, 0, cast(f32, .probeWidth), cast(f32, .probeHeight)}
    }

    // Registers the command that returns the histogram to a caller; the others are actions of the view.
    mtd registerViewCommands(catalog: *Commands.Catalog, label: string) fail
        where ends catalog
    {
        let read = Commands.Binding{
            spec: {name: PictureCommands.ReadHistogram, title: texts().cmd_ReadHistogram,
                   description: "Return the channel statistics of the picture. When ready is false the count has just started: ask again.",
                   argumentHelp: "Use bins: with up to 1024 groups to return the distribution of each channel too.",
                   argumentType: ReadHistogramRequest},
            disabled: not .canAnalyze(),
            invoke: func|view = me|(_, arguments, receive) fail
            {
                var input: ReadHistogramRequest
                discard try Commands.parse(ref input, arguments)
                if input.bins > 1024
                {
                    fail BadParameterError{"A histogram is returned in at most 1024 groups"}
                }

                // The report comes first: asking for a count makes the reading in hand old.
                let report = view.histogramReport(input.bins)
                if not view.analysis.hasReading or view.analysis.stale
                {
                    view.analysis.requested = true
                    view.requestAnalysis()
                }

                if receive
                {
                    try receive(report)
                }
            }}
        try catalog.join("scope.image", label, [read])
    }

    // Gives the lens the inspection of the pixels: the histogram, the channels and the scaling.
    mtd describeInspection(entries: *Viewer.LensEntries)
        where entries keeps me
        where entries.invoke keeps me
        where entries.resolved.target keeps me
        where ends any Lens.Results.sections
        where ends any Lens.Section.entries
    {
        let local = texts()
        if .canAnalyze()
        {
            entries.addCommand(PictureCommands.Histogram, me)
            entries.addCommand(PictureCommands.Clipping, me)
        }

        entries.addArgumentCommand(PictureCommands.SetChannel, local.ui_ShowChannel, .Filter, func|view = me|(arguments) { view.setNamedChannel(arguments) }, disabled: not .canAnalyze(), list: false, argumentHelp: "Use channel: with Composite, Opaque, Luminance, Red, Green, Blue or Alpha.", argumentType: ChannelRequest)
        for rendition in .renditions()
        {
            let option = Viewer.enumOption("channel", rendition)
            entries.addInvocation(PictureCommands.SetChannel,
                                  [option.toString()],
                                  Format.toString("% · %", local.ui_ShowChannel, renditionName(rendition)),
                                  .Filter,
                                  checked: .analysis.rendition == rendition)
        }

        entries.addArgumentCommand(PictureCommands.ConfigureInspection,
                                   local.ui_InspectionOptions,
                                   .Options,
                                   func|view = me|(arguments) { view.configureInspection(arguments) },
                                   list: false,
                                   argumentHelp: "Use area: with Image or Visible, shadow and highlight: with a percentage of full scale, or gridZoom: with the smallest zoom percentage that shows the pixel grid.",
                                   argumentType: InspectionRequest)
        for id in PictureCommands.Fits
        {
            entries.addCommand(id, me)
        }

        entries.addArgumentCommand(PictureCommands.SetZoom, local.ui_ZoomTo, .ZoomLevels, func|view = me|(arguments) { view.setNamedZoom(arguments) }, argumentHelp: "Use percent: with a zoom percentage from 2 to 6400. Without it a prompt opens.", argumentType: ZoomRequest)

        // A percentage typed in the lens is a zoom of its own.
        let query = Latin1.trim(entries.query)
        if query.count > 1 and query[query.count - 1] == '%'
        {
            let percent = typedZoom(query)
            if percent
            {
                let option = Format.toString("percent: %", percent)
                entries.addInvocation(PictureCommands.SetZoom,
                                      [option.toString()],
                                      Viewer.jumpRowText(local.ui_ZoomToValue, Viewer.zoomText(cast(u32, Math.round(percent))), ""),
                                      .ZoomLevels,
                                      answered: true)
            }
        }

        for id in PictureCommands.Scaling
        {
            entries.addCommand(id, me)
        }
    }
}

private func isZoomPercent(percent: f32)->bool => percent >= ImageView.MinZoom * 100 - 0.001 and percent <= ImageView.MaxZoom * 100

// Reads a typed percentage, with or without its sign. Returns zero for anything out of range.
func typedZoom(text: string)->f32
{
    var digits = Latin1.trim(text)
    if digits.count and digits[digits.count - 1] == '%'
    {
        digits = Latin1.trim(digits[0 until digits.count - 1])
    }

    if not digits.count
    {
        return 0
    }

    let value = catch StrConv.toF32(digits) { return 0 }
    return isZoomPercent(value) ? value : 0
}
