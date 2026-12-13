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

The text is small and set on a translucent band, one band a line, as a subtitle is: a band keeps
the text readable over any part of the scene and covers no more of it than the line needs. The
default colors are fixed: the HUD belongs to the rendered image, not to the window around it,
so it takes dark ink on bands of paper whatever the scene and whatever the interface.

Use [[Prism.DebugDraw.HudStyle.scaled]] to go from logical pixels to pixels of a dense display.
*/
struct HudStyle
{
    public
    {
        size:      f32     = 11                                                  // Em of a log line.
        labelSize: f32     = 10                                                  // Em of a label.
        ink:       Vector4 = {0x1A / 255.0, 0x1B / 255.0, 0x1E / 255.0, 1}       // The line that changed last in its group, and a label that is on.
        softInk:   Vector4 = {0x55 / 255.0, 0x58 / 255.0, 0x5F / 255.0, 1}       // The other lines, and a label that names a mode.
        mark:      Vector4 = {0x0A / 255.0, 0x7F / 255.0, 0xB5 / 255.0, 1}       // The square before a label that is on.
        veil:      Vector4 = {0xF5 / 255.0, 0xF4 / 255.0, 0xF0 / 255.0, 0.92}    // The band under a line or a label.
        padding:   Vector2 = {4, 1.5}                                            // Air between a text and the edges of its band, across then along.
        margin:    f32     = 12                                                  // Air between the edge of the view and the nearest band.
        gap:       f32     = 4                                                   // Air between two labels of a row, and between two rows.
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

/*
Text over the scene: a row of labels for the states that last, and short logs of what just
happened at six anchors of the view, drawn by Prism on every frame.

Add it to a [[Prism.DebugDraw.Overlay]] with [[Prism.DebugDraw.Overlay.addEmitter]]; any thread
may then change what it shows, the render thread draws it.

The labels are set as a whole with [[Prism.DebugDraw.Hud.setLabels]], and draw in a row from the
top left, in capitals. The logs keep at most [[Prism.DebugDraw.Hud.MaxLines]] lines an anchor,
the newest nearest the edge of the view, each line expiring on its own. A line keeps its place
while it lives:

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
```
*/
#[Swag.NoCopy]
struct Hud
{
    mutex:  Swag.Mutex
    style:  HudStyle
    labels: Array!{HudLabel}
    logs:   [HudAnchorCount] HudLog
}

impl Hud
{
    // Lines an anchor keeps; a new line past them drops the oldest.
    const MaxLines = 5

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
        .logs[cast(u32, anchor)].post(text, Time.monotonicMilliseconds(), lifetime)
    }

    // Shows `text` on the line of `key` at `anchor`, in place when that line still lives, for
    // `lifetime` milliseconds from now. A zero lifetime changes nothing.
    mtd set(anchor: HudAnchor, key, text: string, lifetime = Lifetime)
    {
        Sync.scopedLock(ref .mutex)
        .logs[cast(u32, anchor)].set(key, text, Time.monotonicMilliseconds(), lifetime)
    }

    // Keeps the line of `text` at `anchor` alive for another [[Prism.DebugDraw.Hud.Lifetime]],
    // posting it when it is not there.
    mtd refresh(anchor: HudAnchor, text: string)
    {
        Sync.scopedLock(ref .mutex)
        .logs[cast(u32, anchor)].refresh(text, Time.monotonicMilliseconds())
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
}

impl IEmitter for Hud
{
    mtd impl emit(context: *const OverlayContext, writer: *Writer)
    {
        var labels: Array!{HudLabel}
        var lines:  [HudAnchorCount] Array!{HudLine}
        var style:  HudStyle
        scope
        {
            Sync.scopedLock(ref .mutex)
            style = .style
            for label in .labels
            {
                labels.add({String.from(label.text), label.on})
            }

            let now = Time.monotonicMilliseconds()
            for ref log, index in .logs
            {
                log.collect(ref lines[index], now)
            }
        }

        let width  = cast(f32, context.outputWidth)
        let height = cast(f32, context.outputHeight)
        drawHud(writer, labels.toSlice(), lines, width, height, style)
    }
}

// A line of a HUD log.
#[Swag.NoDoc]
struct HudLogLine
{
    key:     String         // Posts with this key update the line in place; empty for a posted line.
    text:    String
    repeats: u32 = 1        // Posts of the same text the line stands for.
    serial:  u64            // Order of the last post that changed the line.
    expires: u64
}

// A line ready to draw, and whether it changed last in its group.
#[Swag.NoDoc]
struct HudLine
{
    text:  String
    fresh: bool
}

// The lines of one anchor of a HUD, in the order they first appeared.
#[Swag.NoDoc]
struct HudLog
{
    lines:  Array!{HudLogLine}
    serial: u64     // Serial of the newest post that changed a line.
}

impl HudLog
{
    mtd post(text: string, now: u64, lifetime: u64 = Hud.Lifetime)
    {
        if not lifetime
        {
            return
        }

        .expire(now)
        for line in Tokenize.splitLines(text) where line.count
        {
            .serial += 1
            if let existing = .postedLine(line)
            {
                existing.repeats += 1
                existing.serial  = .serial
                existing.expires = expiry(now, lifetime)
                continue
            }

            .add("", line, expiry(now, lifetime))
        }
    }

    mtd set(key, text: string, now: u64, lifetime: u64 = Hud.Lifetime)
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
            line.expires = expiry(now, lifetime)
            return
        }

        .add(key, text, expiry(now, lifetime))
    }

    // Keeping work alive is not news: the line neither counts a repeat nor takes the full ink.
    mtd refresh(text: string, now: u64)
    {
        .expire(now)
        if let existing = .postedLine(text)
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

    private mtd postedLine(text: string)->maybe *HudLogLine
    {
        for ref line in .lines where line.key.isEmpty() and line.text == text
        {
            return line
        }

        return null
    }

    private mtd add(key, text: string, expires: u64)
    {
        if .lines.count == Hud.MaxLines
        {
            .lines.removeAtOrdered(0)
        }

        .lines.add({key: String.from(key), text: String.from(text), serial: .serial, expires: expires})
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
private func drawHud(writer: *Writer, labels: [..] const HudLabel, lines: [..] const Array!{HudLine}, width, height: f32, style: HudStyle)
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
        let hasRight  = not lines[first + 2].isEmpty()
        let sharesRow = (hasLeft and hasRight) or (hasCenter and (hasLeft or hasRight))
        let columns   = sharesRow ? (hasCenter ? 3.0_f32 : 2.0_f32) : 1.0_f32
        let room      = (freeWidth - (columns - 1) * style.gap) / columns
        if room <= 0
        {
            continue
        }

        let labelsBottom = hasLabels ? drawHudLabels(writer, labels, room, height * 0.5, style) : 0
        for index in first until first + 3 where not lines[index].isEmpty()
        {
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
                let box = measureText(line.text, {size: size, padding: 0})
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
        let box  = measureText(line.text, {size: size, padding: 0})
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
        writer.screenText(x + padding.x, bandTop + padding.y, line.text, {size: size, color: line.fresh ? style.ink : style.softInk, padding: 0})
        y = bottom ? bandTop : bandTop + band.y
    }
}
