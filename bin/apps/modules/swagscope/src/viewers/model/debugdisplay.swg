#global internal
#global namespace Viewers.Model

using Core, Core.Math

// Positions in the model viewport, independent of its size and pixel density.
enum TextAnchor: u8
{
    TopLeft
    TopCenter
    TopRight
    BottomLeft
    BottomCenter
    BottomRight
}

const TextAnchors: [?] TextAnchor = [.TopLeft, .TopCenter, .TopRight, .BottomLeft, .BottomCenter, .BottomRight]
const TextAnchorCount = TextAnchors.count

// A timestamped line of the debug log.
struct DebugLogLine
{
    text:    String
    expires: u64
}

// Keeps the newest lines for one anchor. Each line expires independently.
struct DebugLog
{
    lines: Array!{DebugLogLine}
}

impl DebugLog
{
    const MaxLines = 5
    const LifetimeMs = 6000_u64

    mtd post(text: string, now: u64, lifetime: u64 = LifetimeMs)
    {
        if not lifetime
        {
            return
        }

        .expire(now)
        for line in Tokenize.splitLines(text) where line.count
        {
            if .lines.count == MaxLines
            {
                .lines.removeAtOrdered(0)
            }

            .lines.add({String.from(line), now + lifetime})
        }
    }

    // Adds the active lines next to the anchor, pushing older lines away from it.
    mtd append(text: *String, anchor: TextAnchor, now: u64)
    {
        .expire(now)
        let bottom = cast(u32, anchor) >= 3
        for index in .lines.count
        {
            let line = bottom ? index : .lines.count - 1 - index
            appendDisplayLine(text, .lines[line].text)
        }
    }

    private mtd expire(now: u64)
    {
        for index in reversed(.lines.count) where .lines[index].expires <= now
        {
            .lines.removeAtOrdered(index)
        }
    }
}

// Positions one text box at `anchor`, aligning multiline text to the same edge.
func textPlacement(anchor: TextAnchor, width, height, margin: f32, style: Prism.DebugDraw.TextStyle)->{point: Vector2, style: Prism.DebugDraw.TextStyle}
{
    let index = cast(u32, anchor)
    let bottom = index >= 3
    var result: #returntype
    result.style = style
    result.style.vertical = bottom ? .Bottom : .Top
    result.point.y = bottom ? height - margin : margin
    switch index % 3
    {
    case 0:
        result.point.x = margin
        result.style.align = .Left
    case 1:
        result.point.x = width * 0.5
        result.style.align = .Center
    default:
        result.point.x = width - margin
        result.style.align = .Right
    }

    return result
}

// Formats the frame cadence and the independently measured CPU and GPU durations on one line.
func frameRateText(stats: Prism.FrameStats)->String
{
    let period = stats.recentFrame.samples ? stats.recentFrame.median : stats.frameMs
    let fps = period > 0 ? Format.toString("%{f1}", 1000 / period) : String.from("--")
    let cpu = stats.cpuMs > 0 ? Format.toString("%{f1}", stats.jobsMs) : String.from("--")
    let gpu = stats.gpuTimed ? Format.toString("%{f1}", stats.gpuMs) : String.from("--")
    return Format.toString(texts().hud_FrameRate, fps, cpu, gpu)
}

// Text of the model viewport. The window updates the readings and settings, then Prism draws
// them into the final display on its render thread.
#[Swag.NoCopy]
struct DebugDisplay
{
    mutex:      Swag.Mutex
    frameRate:  bool
    modes:      bool
    logs:       bool
    style:      Prism.DebugDraw.TextStyle
    margin:     f32
    mode:       String
    timing:     String
    log:        [TextAnchorCount] DebugLog
}

impl DebugDisplay
{
    mtd setVisible(settings: ViewerSettings)
    {
        Sync.scopedLock(ref .mutex)
        .frameRate  = settings.shows(.FrameRate)
        .modes      = settings.shows(.Mode)
        .logs       = settings.shows(.Log)
        if not .frameRate
        {
            .timing.clear()
        }
    }

    mtd setLayout(style: Prism.DebugDraw.TextStyle, margin: f32, mode: string)
    {
        Sync.scopedLock(ref .mutex)
        .style  = style
        .margin = margin
        if .modes and .mode != mode
        {
            .mode = mode
        }
    }

    mtd setTiming(stats: Prism.FrameStats)
    {
        let text = frameRateText(stats)
        Sync.scopedLock(ref .mutex)
        .timing = #move text
    }

    mtd post(anchor: TextAnchor, text: string, lifetime: u64 = DebugLog.LifetimeMs)
    {
        Sync.scopedLock(ref .mutex)
        .log[cast(u32, anchor)].post(text, Time.monotonicMilliseconds(), lifetime)
    }
}

impl Prism.DebugDraw.IEmitter for DebugDisplay
{
    mtd impl emit(context: *const Prism.OverlayContext, writer: *Prism.DebugDraw.Writer)
    {
        var text: [TextAnchorCount] String
        var style: Prism.DebugDraw.TextStyle
        var margin: f32
        scope
        {
            Sync.scopedLock(ref .mutex)
            if not (.modes or .frameRate or .logs)
            {
                return
            }

            style = .style
            margin = .margin
            if .modes
            {
                text[cast(u32, TextAnchor.TopCenter)] = .mode
            }

            if .logs
            {
                let now = Time.monotonicMilliseconds()
                for ref log, index in .log
                {
                    log.append(ref text[index], TextAnchors[index], now)
                }
            }

            if .frameRate and not .timing.isEmpty()
            {
                appendDisplayLine(ref text[cast(u32, TextAnchor.BottomLeft)], .timing)
            }
        }

        drawAnchoredText(writer, text, cast(f32, context.width), cast(f32, context.height), margin, style)
    }
}

private func appendDisplayLine(text: *String, line: string)
{
    if not text.isEmpty()
    {
        deref text += "\n"
    }

    deref text += line
}

// Fits occupied anchors within their row without wrapping a timing or log line.
private func drawAnchoredText(writer: *Prism.DebugDraw.Writer, text: [..] const String, width, height, margin: f32, style: Prism.DebugDraw.TextStyle)
{
    let inset = Math.min(margin, Math.min(width, height) * 0.25)
    let freeWidth = width - inset * 2
    let freeHeight = height * 0.5 - inset
    if freeWidth <= 0 or freeHeight <= 0
    {
        return
    }

    for row in 2
    {
        let first = row * 3
        let hasLeft   = not text[first].isEmpty()
        let hasCenter = not text[first + 1].isEmpty()
        let hasRight  = not text[first + 2].isEmpty()
        let sharesRow = (hasLeft and hasRight) or (hasCenter and (hasLeft or hasRight))
        let room      = sharesRow ? (hasCenter ? freeWidth / 3 : freeWidth * 0.5) - inset : freeWidth
        if room <= 0
        {
            continue
        }

        for index in first until first + 3 where not text[index].isEmpty()
        {
            let line = text[index]
            var placement = textPlacement(TextAnchors[index], width, height, inset, style)
            let box = Prism.DebugDraw.measureText(line, placement.style)
            if box.x > room or box.y > freeHeight
            {
                let scale = Math.min(room / box.x, freeHeight / box.y)
                placement.style.size    *= scale
                placement.style.padding *= scale
            }

            writer.screenText(placement.point.x, placement.point.y, line, placement.style)
        }
    }
}
