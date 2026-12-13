#global public
#global namespace DebugDraw

using Core, Core.Math

// Where a panel of a [[Prism.DebugDraw.Hud]] sits on the view.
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

Panels share the same type size, inset, padding, and background. The bottom-right log keeps
its width as messages come and go, within the space available at its anchor.

Use [[Prism.DebugDraw.HudStyle.scaled]] to go from logical pixels to pixels of a dense display.
*/
struct HudStyle
{
    public
    {
        size:     f32     = 11                           // Em size of panel text.
        ink:      Vector4 = {0.96, 0.96, 0.97, 1}        // Ink of the most recently changed line.
        softInk:  Vector4 = {0.78, 0.8, 0.83, 1}         // Ink of secondary text.
        veil:     Vector4 = {0.08, 0.09, 0.11, 0.75}     // Translucent panel background.
        padding:  Vector2 = {8, 5.5}                     // Horizontal and vertical padding inside a panel.
        margin:   f32     = 12                           // Inset from the edge of the view.
        gap:      f32     = 4                            // Space between panel rows and between adjacent panels.
        radius:   f32     = 5                            // Radius of a panel corner.
        logWidth: f32     = 320                          // Preferred width of the bottom-right panel.
    }
}

impl HudStyle
{
    // Returns the style with every size multiplied by `density`.
    mtd const scaled(density: f32)->HudStyle
    {
        var result = deref me
        result.size     *= density
        result.padding  *= density
        result.margin   *= density
        result.gap      *= density
        result.radius   *= density
        result.logWidth *= density
        return result
    }
}

// A run of HUD text in one face.
struct HudRun
{
    public
    {
        text: String       // Text to draw in this run.
        face: TextFace     // Face used for the whole run.
    }
}

// An entry with a category and styled message. The HUD copies its runs when posted.
struct HudMessage
{
    public
    {
        category: string  = ""           // Text in the category column. The log shows `Log` when it is empty.
        runs:     [..] const HudRun      // Message text, in display order.
        icon:     HudIcon = .Message     // Symbol beside the line in the log.
    }
}

/*
Panels of text drawn by Prism over the scene, positioned at the six values of
[[Prism.DebugDraw.HudAnchor]]. A panel appears when it has text to show.

Add it to a [[Prism.DebugDraw.Overlay]] with [[Prism.DebugDraw.Overlay.addEmitter]]; any thread
may then change what it shows, the render thread draws it.

Each panel shares the metrics and colors in [[Prism.DebugDraw.HudStyle]]. Panels fit inside the
view and truncate text that exceeds their width. Each entry expires on its own. The bottom-right
log favors recently updated entries, up to [[Prism.DebugDraw.Hud.MaxLines]]. Visible entries
keep their order of arrival, with newer entries nearer the bottom. The footer counts retained
entries outside the panel. Rows move as the visible set changes, and outgoing rows fade.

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
hud.set(.TopLeft, "lighting", "Neutral lighting", Prism.DebugDraw.Hud.Forever)
hud.post(.BottomRight, "Model ready")
hud.set(.BottomLeft, "fps", "60.0 FPS", Prism.DebugDraw.Hud.Forever)
let runs: [1] Prism.DebugDraw.HudRun = [{Core.String.from("Using the neutral pipeline")}]
hud.post(.BottomRight, Prism.DebugDraw.HudMessage{category: "Material", runs: runs, icon: .Warning})
```
*/
#[Swag.NoCopy]
struct Hud
{
    mutex:      Swag.Mutex
    style:      HudStyle
    logs:       [HudAnchorCount] HudLog
    panelMutex: Swag.Mutex
    panel:      HudLogPanel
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

    // Adds each line of `text` at `anchor` for `lifetime` milliseconds.
    //
    // A repeat of a live line updates its count. A zero lifetime adds nothing.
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

    // Shows `text` on the line of `key` at `anchor` for `lifetime` milliseconds from now.
    //
    // Updates a live line in place. A zero lifetime changes nothing.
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

    // Extends the life of `text` at `anchor` by the default lifetime from now.
    //
    // Posts the text when it has no live line at that anchor.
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
        var lines: [HudAnchorCount] Array!{HudLine}
        var style: HudStyle
        let now = Time.monotonicMilliseconds()
        scope
        {
            Sync.scopedLock(ref .mutex)
            style = .style
            for ref log, index in .logs
            {
                log.collect(ref lines[index], now)
            }
        }

        let width  = cast(f32, context.outputWidth)
        let height = cast(f32, context.outputHeight)
        Sync.scopedLock(ref .panelMutex)
        drawHudPanels(writer, lines, width, height, style, ref .panel, now)
    }
}

// A line of a HUD log.
#[Swag.NoDoc]
struct HudLogLine
{
    key:      String     // Posts with this key update the line in place; empty for a posted line.
    category: String
    runs:     Array!{HudRun}
    icon:     HudIcon
    id:       u64         // Identity across updates of the same line.
    repeats:  u32 = 1     // Posts of the same text the line stands for.
    serial:   u64         // Order of the last post that changed the line.
    expires:  u64
}

// A line ready to draw, and whether it changed last in its group.
#[Swag.NoDoc]
struct HudLine
{
    category: String
    runs:     Array!{HudRun}
    icon:     HudIcon
    id:       u64
    serial:   u64
    fresh:    bool
}

// The lines of one anchor of a HUD, in the order they first appeared.
#[Swag.NoDoc]
struct HudLog
{
    lines:    Array!{HudLogLine}
    serial:   u64     // Serial of the newest post that changed a line.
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
            var runs     = line.runs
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
