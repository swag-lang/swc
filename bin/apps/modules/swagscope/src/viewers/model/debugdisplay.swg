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

/*
How the debug display sits on the scene, in pixels of the display.

The display belongs to the rendered image, not to the window around it, so its colors do not
follow the interface theme: it always takes the Papier inks, on translucent paper bands. The
text is small and set on one band a line, as a subtitle is: a band keeps the text readable over
any part of the scene and covers no more of it than the line needs. A line that just changed
takes the full ink; the others settle into the soft one, so the eye goes to the news without a
color or a motion added for it.
*/
struct DebugDisplayStyle
{
    size:      f32     = 11                                                   // Em of a log line.
    labelSize: f32     = 10                                                   // Em of a label.
    ink:       Vector4 = {0x1A / 255.0, 0x1B / 255.0, 0x1E / 255.0, 1}        // The line that changed last, and a label that is on.
    softInk:   Vector4 = {0x55 / 255.0, 0x58 / 255.0, 0x5F / 255.0, 1}        // The other lines, and the label of the mode.
    mark:      Vector4 = {0x0A / 255.0, 0x7F / 255.0, 0xB5 / 255.0, 1}        // The Arc square before a label that is on.
    veil:      Vector4 = {0xF5 / 255.0, 0xF4 / 255.0, 0xF0 / 255.0, 0.82}     // The paper band under a line or a label.
    padding:   Vector2 = {4, 1.5}                                             // Air between a text and the edges of its band, across then along.
    margin:    f32     = 12                                                   // Air between the edge of the view and the nearest band.
    gap:       f32     = 4                                                    // Air between two labels of a row, and between the rows.
}

impl DebugDisplayStyle
{
    // Returns the style scaled by `density`, from logical pixels to pixels of the display.
    mtd const scaled(density: f32)->DebugDisplayStyle
    {
        var result = deref me
        result.size      *= density
        result.labelSize *= density
        result.padding   *= density
        result.margin    *= density
        result.gap       *= density
        return result
    }
}

// A persistent state of the view, shown in the row of labels until it ends.
struct DebugLabel
{
    text: String
    on:   bool     // A state switched on, marked by a square; otherwise the mode the view is in.
}

// A line of the debug log.
struct DebugLogLine
{
    key:     String         // Posts with this key update the line in place; empty for a plain line.
    text:    String
    repeats: u32 = 1        // Posts of the same plain text the line stands for.
    serial:  u64            // Order of the last post that changed the line.
    expires: u64
}

// A line ready to draw, and whether it changed last.
struct DebugDisplayLine
{
    text:  String
    fresh: bool
}

// Keeps the newest lines for one anchor. Each line expires independently.
//
// A line keeps its place while it lives: a repeated post counts on it, and a keyed post rewrites
// it, so that progress reads on one line instead of scrolling the others away.
struct DebugLog
{
    lines:  Array!{DebugLogLine}
    serial: u64     // Serial of the newest post that changed a line.
}

impl DebugLog
{
    const MaxLines = 5
    const LifetimeMs = 6000_u64

    // Adds each line of `text`. A line equal to a live plain line counts as a repeat of it.
    mtd post(text: string, now: u64, lifetime: u64 = LifetimeMs)
    {
        if not lifetime
        {
            return
        }

        .expire(now)
        for line in Tokenize.splitLines(text) where line.count
        {
            .serial += 1
            if let existing = .plainLine(line)
            {
                existing.repeats += 1
                existing.serial  = .serial
                existing.expires = now + lifetime
                continue
            }

            .add("", line, now + lifetime)
        }
    }

    // Shows `text` on the line of `key`, in place when that line still lives.
    mtd set(key, text: string, now: u64, lifetime: u64 = LifetimeMs)
    {
        if not lifetime
        {
            return
        }

        .expire(now)
        .serial += 1
        for ref line in .lines where line.key == key
        {
            if line.text != text
            {
                line.text = text
            }

            line.serial  = .serial
            line.expires = now + lifetime
            return
        }

        .add(key, text, now + lifetime)
    }

    // Keeps a burst of repeated work on one line until the last notification expires. Keeping a
    // line alive is not news: the line does not count a repeat and does not take the full ink.
    mtd refresh(text: string, now: u64)
    {
        .expire(now)
        if let existing = .plainLine(text)
        {
            existing.expires = now + LifetimeMs
            return
        }

        .post(text, now)
    }

    // Adds the live lines in the order they first appeared, the newest last.
    mtd collect(lines: *Array!{DebugDisplayLine}, now: u64)
    {
        .expire(now)
        for line in .lines
        {
            var text = line.text
            if line.repeats > 1
            {
                text += Format.toString(" x%", line.repeats)
            }

            lines.add({#move text, line.serial == .serial})
        }
    }

    mtd expire(now: u64)
    {
        for index in reversed(.lines.count) where .lines[index].expires <= now
        {
            .lines.removeAtOrdered(index)
        }
    }

    private mtd plainLine(text: string)->maybe *DebugLogLine
    {
        for ref line in .lines where line.key.isEmpty() and line.text == text
        {
            return line
        }

        return null
    }

    private mtd add(key, text: string, expires: u64)
    {
        if .lines.count == MaxLines
        {
            .lines.removeAtOrdered(0)
        }

        .lines.add({key: String.from(key), text: String.from(text), serial: .serial, expires: expires})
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
//
// The labels name the states that last, the mode first, in a row at the top left. The logs tell
// what just happened, at one of the six anchors.
#[Swag.NoCopy]
struct DebugDisplay
{
    mutex:      Swag.Mutex
    modes:      bool
    logs:       bool
    style:      DebugDisplayStyle
    labels:     Array!{DebugLabel}
    log:        [TextAnchorCount] DebugLog
}

impl DebugDisplay
{
    mtd setVisible(settings: ViewerSettings)
    {
        Sync.scopedLock(ref .mutex)
        .modes      = settings.shows(.Mode)
        .logs       = settings.shows(.Log)
    }

    // Takes the style of the display and the labels of the states the view is in.
    mtd setLayout(style: DebugDisplayStyle, labels: [..] const DebugLabel)
    {
        Sync.scopedLock(ref .mutex)
        .style = style
        if not .modes or .sameLabels(labels)
        {
            return
        }

        .labels.clear()
        for label in labels
        {
            .labels.add({String.from(label.text), label.on})
        }
    }

    mtd post(anchor: TextAnchor, text: string, lifetime: u64 = DebugLog.LifetimeMs)
    {
        Sync.scopedLock(ref .mutex)
        .log[cast(u32, anchor)].post(text, Time.monotonicMilliseconds(), lifetime)
    }

    // Shows `text` on the line of `key` at `anchor`, in place when that line still lives.
    mtd set(anchor: TextAnchor, key, text: string, lifetime: u64 = DebugLog.LifetimeMs)
    {
        Sync.scopedLock(ref .mutex)
        .log[cast(u32, anchor)].set(key, text, Time.monotonicMilliseconds(), lifetime)
    }

    private mtd sameLabels(labels: [..] const DebugLabel)->bool
    {
        if labels.count != .labels.count
        {
            return false
        }

        for label, index in labels where label.on != .labels[index].on or label.text != .labels[index].text
        {
            return false
        }

        return true
    }
}

impl Prism.DebugDraw.IEmitter for DebugDisplay
{
    mtd impl emit(context: *const Prism.OverlayContext, writer: *Prism.DebugDraw.Writer)
    {
        var labels: Array!{DebugLabel}
        var lines: [TextAnchorCount] Array!{DebugDisplayLine}
        var style: DebugDisplayStyle
        scope
        {
            Sync.scopedLock(ref .mutex)
            if not (.modes or .logs)
            {
                return
            }

            style = .style
            if .modes
            {
                for label in .labels
                {
                    labels.add({String.from(label.text), label.on})
                }
            }

            if .logs
            {
                let now = Time.monotonicMilliseconds()
                for ref log, index in .log
                {
                    log.collect(ref lines[index], now)
                }
            }
        }

        let width  = cast(f32, context.width)
        let height = cast(f32, context.height)
        let below  = drawLabels(writer, labels.toSlice(), width, style)
        drawAnchoredLines(writer, lines, width, height, below, style)
    }
}

// Draws the labels in rows from the top left, and returns how far down the rows reach.
private func drawLabels(writer: *Prism.DebugDraw.Writer, labels: [..] const DebugLabel, width: f32, style: DebugDisplayStyle)->f32
{
    if labels.count == 0
    {
        return 0
    }

    let markSize = Math.round(style.labelSize * 0.4)
    let markGap  = Math.round(style.labelSize * 0.5)
    let right    = width - style.margin
    var x        = style.margin
    var y        = style.margin
    var bottom   = y
    for label in labels
    {
        let text   = label.text.toUpper()
        let box    = Prism.DebugDraw.measureText(text, {size: style.labelSize, padding: 0})
        let lead   = label.on ? markSize + markGap : 0
        let band   = Vector2{Math.round(box.x + lead + style.padding.x * 2), Math.round(box.y + style.padding.y * 2)}
        if x > style.margin and x + band.x > right
        {
            x = style.margin
            y = bottom + style.gap
        }

        writer.screenRect(x, y, band.x, band.y, style.veil)
        if label.on
        {
            writer.screenRect(x + style.padding.x, Math.round(y + (band.y - markSize) * 0.5), markSize, markSize, style.mark)
        }

        let ink = label.on ? style.ink : style.softInk
        writer.screenText(x + style.padding.x + lead, y + style.padding.y, text, {size: style.labelSize, color: ink, padding: 0})
        x      += band.x + style.gap
        bottom = Math.max(bottom, y + band.y)
    }

    return bottom
}

// Draws the lines of each anchor on their bands, the newest nearest the edge of the view, and
// fits a corner that would overflow its share of the row by scaling its text down.
private func drawAnchoredLines(writer: *Prism.DebugDraw.Writer, lines: [..] const Array!{DebugDisplayLine}, width, height, labelsBottom: f32, style: DebugDisplayStyle)
{
    let inset = Math.min(style.margin, Math.min(width, height) * 0.25)
    let freeWidth = width - inset * 2
    let freeHeight = height * 0.5 - inset
    if freeWidth <= 0 or freeHeight <= 0
    {
        return
    }

    for row in 2
    {
        let first = row * 3
        let hasLeft   = not lines[first].isEmpty()
        let hasCenter = not lines[first + 1].isEmpty()
        let hasRight  = not lines[first + 2].isEmpty()
        let sharesRow = (hasLeft and hasRight) or (hasCenter and (hasLeft or hasRight))
        let room      = sharesRow ? (hasCenter ? freeWidth / 3 : freeWidth * 0.5) - inset : freeWidth
        if room <= 0
        {
            continue
        }

        for index in first until first + 3 where not lines[index].isEmpty()
        {
            // The top left corner starts below the labels.
            let top       = index == 0 and labelsBottom > 0 ? labelsBottom + style.gap : inset
            let available = freeHeight - (top - inset)
            if available <= 0
            {
                continue
            }

            // The whole corner shrinks by one factor, so that its lines keep one size.
            var size    = style.size
            var padding = style.padding
            var block   = Vector2{}
            for line in lines[index]
            {
                let box = Prism.DebugDraw.measureText(line.text, {size: size, padding: 0})
                block.x = Math.max(block.x, box.x + padding.x * 2)
                block.y += box.y + padding.y * 2
            }

            if block.x > room or block.y > available
            {
                let scale = Math.min(room / block.x, available / block.y)
                size    *= scale
                padding *= scale
            }

            drawCorner(writer, lines[index].toSlice(), TextAnchors[index], width, height, inset, top, size, padding, style)
        }
    }
}

// Draws the lines of one anchor, each on its own band; bands touch, so the corner reads as one
// ragged block aligned on the edge of the view.
private func drawCorner(writer: *Prism.DebugDraw.Writer, lines: [..] const DebugDisplayLine, anchor: TextAnchor, width, height, inset, top, size: f32, padding: Vector2, style: DebugDisplayStyle)
{
    let placement = textPlacement(anchor, width, height, inset, {})
    let bottom    = placement.style.vertical == .Bottom
    var y         = bottom ? placement.point.y : top
    for i in lines.count
    {
        // The newest line is the nearest the edge, the older ones step away from it.
        let line = lines[lines.count - 1 - i]
        let box  = Prism.DebugDraw.measureText(line.text, {size: size, padding: 0})
        let band = Vector2{Math.round(box.x + padding.x * 2), Math.round(box.y + padding.y * 2)}
        var x    = placement.point.x
        switch placement.style.align
        {
        case .Left:   break
        case .Center: x = Math.round(x - band.x * 0.5)
        case .Right:  x -= band.x
        }

        let bandTop = bottom ? y - band.y : y
        writer.screenRect(x, bandTop, band.x, band.y, style.veil)
        writer.screenText(x + padding.x, bandTop + padding.y, line.text, {size: size, color: line.fresh ? style.ink : style.softInk, padding: 0})
        y = bottom ? bandTop : bandTop + band.y
    }
}
