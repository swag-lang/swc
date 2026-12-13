#global public
#global namespace DebugDraw

using Core, Core.Math

// Where a group of lines of a [[Prism.DebugDraw.Hud]] sits on the view.
enum HudAnchor: u8
{
    TopLeft
    TopCenter
    TopRight
    BottomLeft
    BottomCenter
    BottomRight
}

// Number of anchors of a [[Prism.DebugDraw.Hud]].
const HudAnchorCount = 6

/*
How a [[Prism.DebugDraw.Hud]] draws over the scene, in pixels of the view.

The HUD uses light text over a translucent dark surface to stay readable over the scene.
The bottom-right log keeps its width as messages come and go.

Use [[Prism.DebugDraw.HudStyle.scaled]] to go from logical pixels to pixels of a dense display.
*/
struct HudStyle
{
    public
    {
        size:      f32     = 11                                                  // Em of a log line.
        labelSize: f32     = 10                                                  // Em of a label.
        ink:       Vector4 = {0.96, 0.96, 0.97, 1}                              // The newest line and labels that are on.
        softInk:   Vector4 = {0.78, 0.8, 0.83, 1}                               // Older lines and mode labels.
        mark:      Vector4 = {0.42, 0.68, 0.96, 1}                              // The square before a label that is on.
        veil:      Vector4 = {0.08, 0.09, 0.11, 0.75}                            // The translucent background.
        padding:   Vector2 = {4, 1.5}                                            // Air between a text and the edges of its band, across then along.
        margin:    f32     = 12                                                  // Air between the edge of the view and the nearest band.
        gap:       f32     = 4                                                   // Air between two labels of a row, and between two rows.
        logWidth:  f32     = 320                                                 // Width of the bottom-right log before it is fitted to the view.
    }
}

impl HudStyle
{
    // Returns the style with every size multiplied by `density`.
    mtd const scaled(density: f32)->HudStyle
    {
        var result = deref me
        result.size      *= density
        result.labelSize *= density
        result.padding   *= density
        result.margin    *= density
        result.gap       *= density
        result.logWidth  *= density
        return result
    }
}

// A state that lasts, shown in the row of labels of a [[Prism.DebugDraw.Hud]] until it ends.
struct HudLabel
{
    public
    {
        text: String
        on:   bool     // A state switched on, marked by a square; otherwise a mode the view is in.
    }
}

// A run of HUD text in one face.
struct HudRun
{
    public
    {
        text: String
        face: TextFace
    }
}

// An entry with a category and styled message. The HUD copies its runs when posted.
struct HudMessage
{
    public
    {
        category: string = ""            // Label in the category column. The log shows `Log` when it is empty.
        runs:     [..] const HudRun      // Message text, in display order.
        icon:     HudIcon = .Message
    }
}

/*
Text over the scene: a row of labels for the states that last, and short logs of what just
happened at six anchors of the view, drawn by Prism on every frame.

Add it to a [[Prism.DebugDraw.Overlay]] with [[Prism.DebugDraw.Overlay.addEmitter]]; any thread
may then change what it shows, the render thread draws it.

The labels are set as a whole with [[Prism.DebugDraw.Hud.setLabels]], and draw in a row from the
top left, in capitals. Each entry expires on its own. The bottom-right log shows the most
recent entries up to [[Prism.DebugDraw.Hud.MaxLines]], with the newest nearest the bottom.
The footer counts retained entries outside the panel. Existing rows move as the visible
set changes, and outgoing rows fade.

- [[Prism.DebugDraw.Hud.post]] adds a line; posting the same text again counts on that line
  (`Compiling shaders x3`) instead of adding one.
- [[Prism.DebugDraw.Hud.set]] rewrites the line of a key in place, for progress or a reading
  (`Textures 12/40`, a frame rate); with [[Prism.DebugDraw.Hud.Forever]] the line stays until
  [[Prism.DebugDraw.Hud.remove]].
- [[Prism.DebugDraw.Hud.refresh]] keeps ongoing work on one line without making it news.

The line that changed last in a group takes the full ink, the others the soft one.

```swag
var hud: Prism.DebugDraw.Hud
overlay.addEmitter(ref hud)
hud.post(.BottomRight, "Model ready")
hud.set(.BottomLeft, "fps", "60.0 FPS", Prism.DebugDraw.Hud.Forever)
let runs: [1] Prism.DebugDraw.HudRun = [{Core.String.from("Using the neutral pipeline")}]
hud.post(.BottomRight, Prism.DebugDraw.HudMessage{category: "Material", runs: runs, icon: .Warning})
```
*/
#[Swag.NoCopy]
struct Hud
{
    mutex:  Swag.Mutex
    style:  HudStyle
    labels: Array!{HudLabel}
    logs:   [HudAnchorCount] HudLog
    panelMutex: Swag.Mutex
    panel: HudPanel
}

impl Hud
{
    // Maximum number of entries visible at one anchor.
    const MaxLines = 5

    // Number of entries the bottom-right log retains for its hidden-line count.
    const LogCapacity = 64

    // Milliseconds a line lives by default.
    const Lifetime = 6000_u64

    // Lifetime of a line that stays until it is removed.
    const Forever = Swag.U64.Max

    // Draws with `style` from the next frame on.
    mtd setStyle(style: HudStyle)
    {
        Sync.scopedLock(ref .mutex)
        .style = style
    }

    // Replaces the labels; an empty slice shows none.
    mtd setLabels(labels: [..] const HudLabel)
    {
        Sync.scopedLock(ref .mutex)
        if sameLabels(.labels.toSlice(), labels)
        {
            return
        }

        .labels.clear()
        for label in labels
        {
            .labels.add({String.from(label.text), label.on})
        }
    }

    // Adds each line of `text` at `anchor` for `lifetime` milliseconds. A line equal to a live
    // line posted the same way counts as a repeat of it. A zero lifetime adds nothing.
    mtd post(anchor: HudAnchor, text: string, lifetime = Lifetime)
    {
        Sync.scopedLock(ref .mutex)
        .log(anchor).post(text, Time.monotonicMilliseconds(), lifetime)
    }

    // Posts a categorized, styled message at `anchor` for `lifetime` milliseconds.
    mtd post(anchor: HudAnchor, message: HudMessage, lifetime = Lifetime)
    {
        Sync.scopedLock(ref .mutex)
        .log(anchor).post(message, Time.monotonicMilliseconds(), lifetime)
    }

    // Shows `text` on the line of `key` at `anchor`, in place when that line still lives, for
    // `lifetime` milliseconds from now. A zero lifetime changes nothing.
    mtd set(anchor: HudAnchor, key, text: string, lifetime = Lifetime)
    {
        Sync.scopedLock(ref .mutex)
        let runs: [1] HudRun = [{String.from(text)}]
        .log(anchor).set(key, HudMessage{runs: runs, icon: .None}, Time.monotonicMilliseconds(), lifetime)
    }

    // Shows a categorized, styled message on the line for `key`.
    mtd set(anchor: HudAnchor, key: string, message: HudMessage, lifetime = Lifetime)
    {
        Sync.scopedLock(ref .mutex)
        .log(anchor).set(key, message, Time.monotonicMilliseconds(), lifetime)
    }

    // Keeps the line of `text` at `anchor` alive for another [[Prism.DebugDraw.Hud.Lifetime]],
    // posting it when it is not there.
    mtd refresh(anchor: HudAnchor, text: string)
    {
        Sync.scopedLock(ref .mutex)
        .log(anchor).refresh(text, Time.monotonicMilliseconds())
    }

    // Removes the line of `key` at `anchor`, if any.
    mtd remove(anchor: HudAnchor, key: string)
    {
        Sync.scopedLock(ref .mutex)
        .logs[cast(u32, anchor)].remove(key)
    }

    // Removes every line at `anchor`.
    mtd clear(anchor: HudAnchor)
    {
        Sync.scopedLock(ref .mutex)
        .logs[cast(u32, anchor)].lines.clear()
    }

    // Returns the number of lines that still live at `anchor`.
    mtd lineCount(anchor: HudAnchor)->u64
    {
        Sync.scopedLock(ref .mutex)
        let log = ref .logs[cast(u32, anchor)]
        log.expire(Time.monotonicMilliseconds())
        return log.lines.count
    }

    private mtd log(anchor: HudAnchor)->*HudLog
    {
        let result = ref .logs[cast(u32, anchor)]
        result.capacity = anchor == .BottomRight ? LogCapacity : MaxLines
        return result
    }
}

impl IEmitter for Hud
{
    mtd impl emit(context: *const OverlayContext, writer: *Writer)
    {
        var labels: Array!{HudLabel}
        var lines:  [HudAnchorCount] Array!{HudLine}
        var style:  HudStyle
        let now = Time.monotonicMilliseconds()
        scope
        {
            Sync.scopedLock(ref .mutex)
            style = .style
            for label in .labels
            {
                labels.add({String.from(label.text), label.on})
            }

            for ref log, index in .logs
            {
                log.collect(ref lines[index], now)
            }
        }

        let width  = cast(f32, context.outputWidth)
        let height = cast(f32, context.outputHeight)
        Sync.scopedLock(ref .panelMutex)
        drawHud(writer, labels.toSlice(), lines, width, height, style, ref .panel, now)
    }
}

// A line of a HUD log.
#[Swag.NoDoc]
struct HudLogLine
{
    key:     String         // Posts with this key update the line in place; empty for a posted line.
    category: String
    runs:    Array!{HudRun}
    icon:    HudIcon
    id:      u64            // Identity across updates of the same line.
    repeats: u32 = 1        // Posts of the same text the line stands for.
    serial:  u64            // Order of the last post that changed the line.
    expires: u64
}

// A line ready to draw, and whether it changed last in its group.
#[Swag.NoDoc]
struct HudLine
{
    category: String
    runs:  Array!{HudRun}
    icon:  HudIcon
    id:    u64
    serial: u64
    fresh: bool
}

// The lines of one anchor of a HUD, in the order they first appeared.
#[Swag.NoDoc]
struct HudLog
{
    lines:  Array!{HudLogLine}
    serial: u64     // Serial of the newest post that changed a line.
    capacity: u64 = Hud.MaxLines
}

impl HudLog
{
    mtd post(text: string, now: u64, lifetime: u64 = Hud.Lifetime)
    {
        if not lifetime
        {
            return
        }

        for line in Tokenize.splitLines(text) where line.count
        {
            let runs: [1] HudRun = [{String.from(line)}]
            .post(HudMessage{runs: runs, icon: .None}, now, lifetime)
        }
    }

    mtd post(message: HudMessage, now, lifetime: u64)
    {
        if not lifetime or not message.runs.count
        {
            return
        }

        .expire(now)
        .serial += 1
        if let existing = .postedLine(message)
        {
            existing.repeats += 1
            existing.serial  = .serial
            existing.expires = expiry(now, lifetime)
            return
        }

        .add("", message, expiry(now, lifetime))
    }

    mtd set(key: string, message: HudMessage, now: u64, lifetime: u64 = Hud.Lifetime)
    {
        if not lifetime
        {
            return
        }

        .expire(now)
        .serial += 1
        for ref line in .lines where line.key == key
        {
            if not line.matches(message)
            {
                line.assign(message)
            }

            line.serial  = .serial
            line.expires = expiry(now, lifetime)
            return
        }

        .add(key, message, expiry(now, lifetime))
    }

    // Keeping work alive is not news: the line neither counts a repeat nor takes the full ink.
    mtd refresh(text: string, now: u64)
    {
        .expire(now)
        let runs: [1] HudRun = [{String.from(text)}]
        if let existing = .postedLine({runs: runs, icon: .None})
        {
            existing.expires = expiry(now, Hud.Lifetime)
            return
        }

        .post(text, now)
    }

    mtd remove(key: string)
    {
        for index in reversed(.lines.count) where .lines[index].key == key
        {
            .lines.removeAtOrdered(index)
        }
    }

    mtd collect(lines: *Array!{HudLine}, now: u64)
    {
        .expire(now)
        for line in .lines
        {
            var runs = line.runs
            var category = line.category
            if .capacity > Hud.MaxLines
            {
                category.replace('\r', "")
                category.replace('\n', " ")
                for ref run in runs
                {
                    run.text.replace('\r', "")
                    run.text.replace('\n', " ")
                }
            }

            if line.repeats > 1
            {
                runs.add({Format.toString(" x%", line.repeats)})
            }

            lines.add({category: #move category, runs: #move runs, icon: line.icon,
                       id: line.id, serial: line.serial, fresh: line.serial == .serial})
        }
    }

    mtd expire(now: u64)
    {
        for index in reversed(.lines.count) where .lines[index].expires <= now
        {
            .lines.removeAtOrdered(index)
        }
    }

    private mtd postedLine(message: HudMessage)->maybe *HudLogLine
    {
        for ref line in .lines where line.key.isEmpty() and line.matches(message)
        {
            return line
        }

        return null
    }

    private mtd add(key: string, message: HudMessage, expires: u64)
    {
        if .lines.count == .capacity
        {
            var oldest = 0_u64
            if .capacity > Hud.MaxLines
            {
                for line, index in .lines where line.serial < .lines[oldest].serial
                {
                    oldest = index
                }
            }

            .lines.removeAtOrdered(oldest)
        }

        var line = HudLogLine{key: String.from(key), id: .serial, serial: .serial, expires: expires}
        line.assign(message)
        .lines.add(#move line)
    }
}

private impl HudLogLine
{
    mtd assign(message: HudMessage)
    {
        .category = message.category
        .icon     = message.icon
        .runs.clear()
        .runs.add(message.runs)
    }

    mtd const matches(message: HudMessage)->bool
    {
        if .icon != message.icon or .category != message.category or .runs.count != message.runs.count
        {
            return false
        }

        for run, index in .runs where run.face != message.runs[index].face or run.text != message.runs[index].text
        {
            return false
        }

        return true
    }
}

// Returns when a line posted at `now` for `lifetime` expires, never for a line that stays.
private func expiry(now, lifetime: u64)->u64
{
    return lifetime > Hud.Forever - now ? Hud.Forever : now + lifetime
}

private func sameLabels(a, b: [..] const HudLabel)->bool
{
    if a.count != b.count
    {
        return false
    }

    for label, index in a where label.on != b[index].on or label.text != b[index].text
    {
        return false
    }

    return true
}

// Wraps the labels within their column and returns the lower edge of the last row drawn.
private func drawHudLabels(writer: *Writer, labels: [..] const HudLabel, room, limit: f32, style: HudStyle)->f32
{
    let size     = Math.max(style.labelSize, 1)
    let markSize = Math.round(size * 0.4)
    let markGap  = Math.round(size * 0.5)
    let right    = style.margin + room
    var x = style.margin
    var y = style.margin
    var bottom: f32
    for label in labels
    {
        let text = label.text.toUpper()
        let box  = measureText(text, {size: size, padding: 0})
        let lead = label.on ? markSize + markGap : 0
        let measured = box + style.padding * 2 + Vector2{lead, 0}
        let scale    = measured.x > room ? room / measured.x : 1
        let textSize = size * scale
        if textSize < 1
        {
            continue
        }

        let band    = measured * scale
        let padding = style.padding * scale
        if x > style.margin and x + band.x > right
        {
            x = style.margin
            y = bottom + style.gap
        }

        if y + band.y > limit
        {
            break
        }

        writer.screenRect(x, y, band.x, band.y, style.veil)
        if label.on
        {
            let mark = markSize * scale
            writer.screenRect(x + padding.x, y + (band.y - mark) * 0.5, mark, mark, style.mark)
        }

        let ink = label.on ? style.ink : style.softInk
        writer.screenText(x + padding.x + lead * scale, y + padding.y, text, {size: textSize, color: ink, padding: 0})
        x      += band.x + style.gap
        bottom = Math.max(bottom, y + band.y)
    }

    return bottom
}

// Keeps labels and logs in separate columns and inside the inset of the output view.
private func drawHud(writer: *Writer, labels: [..] const HudLabel, lines: [..] const Array!{HudLine},
                     width, height: f32, style: HudStyle, panel: *HudPanel, now: u64)
{
    let inset      = style.margin
    let freeWidth  = width - inset * 2
    let freeHeight = height * 0.5 - inset
    if freeWidth <= 0 or freeHeight <= 0
    {
        return
    }

    for row in 2
    {
        let first     = row * 3
        let hasLabels = row == 0 and labels.count != 0
        let hasLeft   = hasLabels or not lines[first].isEmpty()
        let hasCenter = not lines[first + 1].isEmpty()
        let hasRight  = not lines[first + 2].isEmpty() or (row == 1 and panel.isVisible())
        let sharesRow = (hasLeft and hasRight) or (hasCenter and (hasLeft or hasRight))
        let columns   = sharesRow ? (hasCenter ? 3.0_f32 : 2.0_f32) : 1.0_f32
        let room      = (freeWidth - (columns - 1) * style.gap) / columns
        if room <= 0
        {
            continue
        }

        let labelsBottom = hasLabels ? drawHudLabels(writer, labels, room, height * 0.5, style) : 0
        for index in first until first + 3
        {
            if index == cast(u32, HudAnchor.BottomRight)
            {
                let panelRoom = hasCenter ? room : (freeWidth - style.gap) * 0.5
                panel.draw(writer, lines[index].toSlice(), width - inset, height - inset, panelRoom, freeHeight, style, now)
                continue
            }

            if lines[index].isEmpty()
            {
                continue
            }

            // The top left anchor starts below the labels.
            let top       = index == 0 and labelsBottom > 0 ? labelsBottom + style.gap : inset
            let available = freeHeight - (top - inset)
            if available <= 0
            {
                continue
            }

            // The whole anchor shrinks by one factor, so that its lines keep one size.
            var size    = Math.max(style.size, 1)
            var padding = style.padding
            var block   = Vector2{}
            for line in lines[index]
            {
                let box = measureHudRuns(line.runs.toSlice(), size)
                block.x = Math.max(block.x, box.x + padding.x * 2)
                block.y += box.y + padding.y * 2
            }

            if block.x > room or block.y > available
            {
                let scale = Math.min(room / block.x, available / block.y)
                size    *= scale
                padding *= scale
            }

            if size >= 1
            {
                drawHudAnchor(writer, lines[index].toSlice(), index, width, height, inset, top, size, padding, style)
            }
        }
    }
}

// Draws the lines of the anchor of `index`, each on its own band. Bands touch, so the anchor reads as one
// ragged block aligned on the edge of the view, the newest line nearest that edge.
private func drawHudAnchor(writer: *Writer, lines: [..] const HudLine, index: u32, width, height, inset, top, size: f32, padding: Vector2, style: HudStyle)
{
    let bottom = index >= 3
    var y      = bottom ? height - inset : top
    for i in lines.count
    {
        let line = lines[lines.count - 1 - i]
        let box  = measureHudRuns(line.runs.toSlice(), size)
        let band = box + padding * 2
        var x: f32
        switch index % 3
        {
        case 0:  x = inset
        case 1:  x = (width - band.x) * 0.5
        default: x = width - inset - band.x
        }

        let bandTop = bottom ? y - band.y : y
        writer.screenRect(x, bandTop, band.x, band.y, style.veil)
        let ink = line.fresh ? style.ink : style.softInk
        drawHudRuns(writer, line.runs.toSlice(), {x + padding.x, bandTop + padding.y}, box.x + 0.01, size, ink)
        y = bottom ? bandTop : bandTop + band.y
    }
}

internal func measureHudRuns(runs: [..] const HudRun, size: f32)->Vector2
{
    var result: Vector2
    for run in runs
    {
        let box = measureText(run.text, {size: size, padding: 0, face: run.face})
        result.x += box.x
        result.y = Math.max(result.y, box.y)
    }

    return result
}

internal func drawHudRuns(writer: *Writer, runs: [..] const HudRun, origin: Vector2, width, size: f32, color: Vector4)
{
    let ellipsis = "..."
    let dots = measureText(ellipsis, {size: size, padding: 0}).x
    let clipped = measureHudRuns(runs, size).x > width
    if clipped and width < dots
    {
        return
    }

    var remaining = clipped ? width - dots : width
    var x = origin.x
    for run in runs
    {
        let style = TextStyle{size: size, color: color, padding: 0, face: run.face}
        let text = clipped ? fitTextPrefix(run.text, remaining, style) : run.text.toString()
        writer.screenText(x, origin.y, text, style)
        let advance = measureText(text, style).x
        x += advance
        remaining -= advance
        if text.count < run.text.length
        {
            break
        }
    }

    if clipped
    {
        writer.screenText(x, origin.y, ellipsis, {size: size, color: color, padding: 0})
    }
}
