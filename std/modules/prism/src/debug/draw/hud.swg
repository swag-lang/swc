#global public
#global namespace DebugDraw

using Core, Core.Math, Swag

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

Panels share the same type size, inset, padding, and background. The bottom-right log and the
top-right readings panel have the same fixed width, within the space available at their anchor.
Badges at the top left each take a panel of their own. The warnings stand in the top-right panel,
each in a band on a ground of its severity.

Use [[Prism.DebugDraw.HudStyle.scaled]] to go from logical pixels to pixels of a dense display.
*/
struct HudStyle
{
    public
    {
        size:          f32     = 11                           // Em size of panel text.
        ink:           Vector4 = {0.96, 0.96, 0.97, 1}        // Ink of the most recently changed line.
        softInk:       Vector4 = {0.78, 0.8, 0.83, 1}         // Ink of secondary text.
        faintInk:      Vector4 = {0.45, 0.47, 0.51, 1}        // Ink of captions, such as the time a group has run.
        accent:        Vector4 = {0.22, 0.74, 0.97, 1}        // Ink of work in progress and of the link that resets the badges.
        track:         Vector4 = {0.17, 0.17, 0.2, 1}         // Ground of a progress bar, and of a close mark under the pointer.
        veil:          Vector4 = {0.08, 0.09, 0.11, 0.75}     // Translucent panel background.
        padding:       Vector2 = {8, 5.5}                     // Horizontal and vertical padding inside a panel.
        margin:        f32     = 12                           // Inset from the edge of the view.
        gap:           f32     = 4                            // Space between panel rows and between adjacent panels.
        radius:        f32     = 5                            // Radius of a panel corner.
        logWidth:      f32     = 340                          // Width of the bottom-right log and of the top-right readings panel.
        warningInk:    Vector4 = {1, 1, 1, 1}                 // Ink of a warning.
        warningGround: Vector4 = {0.86, 0.36, 0.06, 0.95}     // Ground of a [[Prism.DebugDraw.HudSeverity.Warning]].
        errorGround:   Vector4 = {0.82, 0.09, 0.11, 0.95}     // Ground of a [[Prism.DebugDraw.HudSeverity.Error]].
        captureGround: Vector4 = {0.45, 0.2, 0.86, 0.95}      // Ground of the log line of a capture in progress, apart from those of the warnings.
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
        category:    string  = ""           // Text in the category column. The log shows `Log` when it is empty.
        runs:        [..] const HudRun      // Message text, in display order, aligned to the right of the log.
        icon:        HudIcon = .Message     // Symbol beside the line in the log.
        dismissible: bool                   // Whether the log draws a close mark, which [[Prism.DebugDraw.Hud.hit]] reports.
        ground:      HudGround              // What the log paints behind the line.
    }
}

// What the bottom-right log of a [[Prism.DebugDraw.Hud]] paints behind a line.
enum HudGround: u8
{
    None        // The ground of the panel.
    Warning     // [[Prism.DebugDraw.HudStyle.warningGround]].
    Error       // [[Prism.DebugDraw.HudStyle.errorGround]].
    Capture     // [[Prism.DebugDraw.HudStyle.captureGround]], for what must be seen at a glance while it runs.
}

// How far one kind of work of a log group has gone, in units such as files.
struct HudProgress
{
    public
    {
        done:    u32     // Units finished.
        active:  u32     // Units in progress.
        failed:  u32     // Units that ended in an error.
        total:   u32     // Units known so far, finished or not. The log reads at least the sum of the others.
        waiting: u32     // Units that cannot start yet, as they wait for memory for example.
    }
}

// What a badge of a [[Prism.DebugDraw.Hud]] tells, by the color of its dot.
enum HudBadgeTone: u8
{
    Inspection     // Something drawn to inspect the scene in place of, or over, its true picture.
    Setting        // A setting of the picture changed from its default.
}

// A badge at the top left: one way the picture differs from its default, closed with its mark.
struct HudBadge
{
    public
    {
        key:         String     // Identity that [[Prism.DebugDraw.Hud.hit]] reports for its close mark.
        label:       String     // What differs.
        value:       String     // Optional reading after the label, such as `+1 EV`.
        command:     String     // Optional external command associated with this badge; Prism does not run it.
        shortcut:    String     // Host-supplied display text for the assigned shortcut; Prism only draws it.
        tone:        HudBadgeTone = .Inspection
        dismissible: bool         = true     // Whether the badge draws a close mark.
    }
}

// How serious a warning of a [[Prism.DebugDraw.Hud]] is, by the ground of its panel.
enum HudSeverity: u8
{
    Warning     // A budget is reached: the picture loses detail to stay within it.
    Error       // A budget is exceeded: the device slows down or fails.
}

// A warning at the top right of a [[Prism.DebugDraw.Hud]], from
// [[Prism.DebugDraw.Hud.setWarning]] until [[Prism.DebugDraw.Hud.removeWarning]].
struct HudWarning
{
    public
    {
        key:      String     // Identity of the warning.
        text:     String     // What is exceeded, on one line.
        severity: HudSeverity = .Error
        icon:     HudIcon     // What the warning is about, such as the memory; the symbol of its severity when it is none.
        shownAt:  u64         // Monotonic milliseconds at which a text too long for its line starts to scroll.
    }
}

// The part of a [[Prism.DebugDraw.Hud]] under a point, as [[Prism.DebugDraw.Hud.hit]] finds it.
enum HudTargetKind: u8
{
    None            // Nothing that reacts to the pointer.
    Badge           // The close mark of the badge `key`.
    ResetBadges     // The link after the title of the badges.
    Message         // The close mark of the log message `id`.
    Warning         // The close mark of the warning `key`.
}

// A part of a [[Prism.DebugDraw.Hud]] that reacts to the pointer.
#[Swag.Operators(opEquals)]
struct HudTarget
{
    public
    {
        kind: HudTargetKind
        key:  String     // Key of the badge or keyed log message, empty for an unkeyed message.
        id:   u64        // Identity of the log message, for [[Prism.DebugDraw.Hud.dismiss]].
    }
}

/*
Panels of text drawn by Prism over the scene, positioned at the six values of
[[Prism.DebugDraw.HudAnchor]]. A panel appears when it has text to show.

Add it to a [[Prism.DebugDraw.Overlay]] with [[Prism.DebugDraw.Overlay.addEmitter]]; any thread
may then change what it shows, the render thread draws it.

Each panel shares the metrics and colors in [[Prism.DebugDraw.HudStyle]]. Panels fit inside the
view. A message of the bottom-right log written in one face wraps between words when it exceeds its
width, and a warning scrolls on its only line; other text is cut with an ellipsis. Each entry expires on its own. The bottom-right
log favors recently updated entries, up to [[Prism.DebugDraw.Hud.MaxLines]]. Visible entries
keep their order of arrival, with newer entries nearer the bottom. The footer counts retained
entries outside the panel. Rows move as the visible set changes, and outgoing rows fade. A message
may stand on a [[Prism.DebugDraw.HudGround]] of its own.

- [[Prism.DebugDraw.Hud.post]] adds a line; posting the same text again counts on that line
  (`Compiling shaders x3`) instead of adding one.
- [[Prism.DebugDraw.Hud.set]] rewrites the line of a key in place, for progress or a reading
  (`Textures 12/40`, a frame rate); with [[Prism.DebugDraw.Hud.Forever]] the line stays until
  [[Prism.DebugDraw.Hud.remove]].
- [[Prism.DebugDraw.Hud.refresh]] keeps ongoing work on one line without making it news.

The line that changed last in a group takes the full ink, the others the soft one. A log line
shows its category on the left and its text aligned to the right.

The log also holds groups: work that lasts, under a title, one row of [[Prism.DebugDraw.HudProgress]]
per kind of work. A row reads how many units failed, wait and run (`x3`), then how many are missing from the total known so far (`-14 / 134`). Groups stay at the bottom of the log until they close, and a closing group
leaves a summary message in its place.

- [[Prism.DebugDraw.Hud.openGroup]] opens a group, [[Prism.DebugDraw.Hud.setProgress]] updates
  one of its rows, [[Prism.DebugDraw.Hud.closeGroup]] replaces it with its summary.

The top-right panel lists readings, such as the memory or the resolution, in the style of the log:
under its heading ([[Prism.DebugDraw.Hud.setHeading]]), each line shows its icon and category on the
left and its value aligned to the right. Set a reading with [[Prism.DebugDraw.Hud.set]] at
[[Prism.DebugDraw.HudAnchor.TopRight]] and [[Prism.DebugDraw.Hud.Forever]].

Warnings, set with [[Prism.DebugDraw.Hud.setWarning]], stand at the top of that panel, bold
in a large band on a ground of its severity each, until [[Prism.DebugDraw.Hud.removeWarning]]: they tell that an
important budget is exceeded. They fade in and out, and those that stay slide to their new place.

Badges, set with [[Prism.DebugDraw.Hud.setBadges]], list at the top left how the picture
differs from its default, each with a close mark. The HUD reacts to a pointer: give its position
with [[Prism.DebugDraw.Hud.setPointer]], and [[Prism.DebugDraw.Hud.hit]] tells which close mark
or link of the last drawn frame lies under a point. The owner acts on a badge; a log message
closes with [[Prism.DebugDraw.Hud.dismiss]].

```swag
// `hud` points to a `Prism.DebugDraw.Hud` that outlives the overlay drawing it.
overlay.addEmitter(hud)
hud.set(.TopLeft, "lighting", "Neutral lighting", Prism.DebugDraw.Hud.Forever)
hud.post(.BottomRight, "Model ready")
hud.set(.BottomLeft, "fps", "60.0 FPS", Prism.DebugDraw.Hud.Forever)
let runs: [1] Prism.DebugDraw.HudRun = [{Core.String.from("Using the neutral pipeline")}]
hud.post(.BottomRight, Prism.DebugDraw.HudMessage{category: "Material", runs: runs, icon: .Warning})
hud.openGroup("prepare", "Preparation")
hud.setProgress("prepare", "textures", "Textures", {done: 12, active: 4, total: 40})
hud.setHeading("Statistics")
hud.setWarning("device-memory", "VRAM over budget: 7.40 GB of 7.20 GB", .Error, .VideoMemory)
```
*/
#[Swag.NoCopy]
struct Hud
{
    mutex:      Swag.Mutex
    style:      HudStyle
    logs:       [HudAnchorCount] HudLog
    groups:     Array!{HudGroup}
    badges:     HudBadges
    warnings:   Array!{HudWarning}
    closedWarnings: Array!{String}
    heading:    String
    pointer:    Vector2
    pointing:   bool
    panelMutex: Swag.Mutex
    panel:      HudLogPanel
    warningPanel: HudWarningPanel
    animating:  bool     // Whether a warning of the last drawn frame still has to fade or move.
    areas:      Array!{HudArea}     // What reacts to the pointer in the last frame drawn.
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

    // Opens the group `key` at the bottom of the log under `title`, or retitles it when it is open.
    //
    // Opening a group removes the summary its last closing left. A group without a title shows its
    // rows alone.
    mtd openGroup(key, title: string)
        where ends .groups
    {
        Sync.scopedLock(ref .mutex)
        .log(.BottomRight).remove(key)
        if let group = .group(key)
        {
            group.title      = title
            group.finishedAt = 0
            return
        }

        .groups.add({key: String.from(key), title: String.from(title), openedAt: Time.monotonicMilliseconds()})
    }

    // Shows `progress` under `label` on the row `row` of the open group `group`.
    //
    // Rows keep the order of their first progress. A closed group ignores the call.
    mtd setProgress(group, row, label: string, progress: HudProgress)
    {
        Sync.scopedLock(ref .mutex)
        let open = .group(group)
        if open and not open.finishedAt
        {
            open.setRow(row, label, progress)
        }
    }

    // Keeps a completed row's final counts while it fades away.
    internal mtd finishProgress(group, row: string, progress: HudProgress)
    {
        Sync.scopedLock(ref .mutex)
        if let open = .group(group)
        {
            for ref entry in open.rows where entry.key == row
            {
                let total = Math.max(entry.progress.total, progress.total)
                entry.progress       = progress
                entry.progress.total = total
                entry.finishedAt     = Time.monotonicMilliseconds()
                return
            }
        }
    }

    // Stops the elapsed-time reading while retaining the group's departing rows.
    internal mtd finishGroup(key: string)
    {
        Sync.scopedLock(ref .mutex)
        if let group = .group(key)
        {
            group.finishedAt = Time.monotonicMilliseconds()
        }
    }

    // Closes the group `key` and leaves `summary` on the log line of the same key for `lifetime`
    // milliseconds. A zero lifetime leaves no summary.
    mtd closeGroup(key: string, summary: HudMessage, lifetime = Lifetime)
        where ends .groups
    {
        Sync.scopedLock(ref .mutex)
        .dropGroup(key)
        .log(.BottomRight).set(key, summary, Time.monotonicMilliseconds(), lifetime)
    }

    // Closes the group `key` without a summary.
    mtd removeGroup(key: string)
        where ends .groups
    {
        Sync.scopedLock(ref .mutex)
        .dropGroup(key)
    }

    // Returns whether the group `key` is open.
    mtd hasGroup(key: string)->bool
    {
        Sync.scopedLock(ref .mutex)
        let group = .group(key)
        return group != null and not group.finishedAt
    }

    // Lists `badges` at the top left, under `title`, in place of the lines of that anchor.
    //
    // From two badges on, `resetLabel` follows the title as a link that [[Prism.DebugDraw.Hud.hit]]
    // reports; an empty label draws no link. No badge clears the list.
    mtd setBadges(title, resetLabel: string, badges: [..] const HudBadge)
        where ends .badges.items
    {
        Sync.scopedLock(ref .mutex)
        .badges.title = title
        .badges.reset = resetLabel
        .badges.items.clear()
        .badges.items.add(badges)
    }

    // Titles the readings panel at the top right with `text`, from the next frame on; no heading
    // when it is empty.
    mtd setHeading(text: string)
    {
        Sync.scopedLock(ref .mutex)
        .heading = String.from(text)
    }

    // Shows `text` as the warning `key` at the top right, from the next frame until
    // [[Prism.DebugDraw.Hud.removeWarning]].
    //
    // A key already shown changes in place; a new key goes under the others. `icon` tells what the
    // warning is about; without it, the warning carries the symbol of its severity.
    mtd setWarning(key, text: string, severity = HudSeverity.Error, icon = HudIcon.None)
        where ends .warnings
    {
        let now = Time.monotonicMilliseconds()
        Sync.scopedLock(ref .mutex)
        for ref warning in .warnings where warning.key == key
        {
            // A count that changes while its line scrolls must not send the line back to its start.
            if warning.text != text and now - Math.min(now, warning.shownAt) > WarningScrollMs
            {
                warning.shownAt = now
            }

            warning.text     = text
            warning.severity = severity
            warning.icon     = icon
            return
        }

        .warnings.add({key: String.from(key), text: String.from(text), severity: severity, icon: icon, shownAt: now})
    }

    // Returns whether a warning of the last drawn frame fades, slides or scrolls, which needs further frames.
    mtd isAnimating()->bool
    {
        Sync.scopedLock(ref .panelMutex)
        return .animating
    }

    // Removes the warning `key`, if any.
    mtd removeWarning(key: string)
        where ends .warnings
    {
        Sync.scopedLock(ref .mutex)
        for index in reversed(.warnings.count) where .warnings[index].key == key
        {
            .warnings.removeAtOrdered(index)
        }
    }

    // Returns whether the warning `key` is set, even when it is closed.
    internal mtd hasWarning(key: string)->bool
    {
        Sync.scopedLock(ref .mutex)
        for warning in .warnings where warning.key == key
        {
            return true
        }

        return false
    }

    // Closes the warning `key`: it stays out of sight, whatever sets it again, until
    // [[Prism.DebugDraw.Hud.reopenWarnings]]. An error stays shown.
    mtd closeWarning(key: string)
        where ends .closedWarnings
    {
        Sync.scopedLock(ref .mutex)
        if not .closedWarnings.contains(String.from(key))
        {
            .closedWarnings.add(String.from(key))
        }
    }

    internal mtd const showsWarning(warning: *const HudWarning)->bool
        => warning.severity == .Error or not .closedWarnings.contains(warning.key)

    // Lets the closed warnings show again.
    mtd reopenWarnings()
        where ends .closedWarnings
    {
        Sync.scopedLock(ref .mutex)
        .closedWarnings.clear()
    }

    // Returns the number of warnings shown.
    mtd warningCount()->u64
    {
        Sync.scopedLock(ref .mutex)
        return .warnings.count
    }

    // Places the pointer at `x`, `y`, in pixels of the frame: the part under it is highlighted.
    mtd setPointer(x, y: f32)
    {
        Sync.scopedLock(ref .mutex)
        .pointer  = {x, y}
        .pointing = true
    }

    // Takes the pointer away from the frame.
    mtd clearPointer()
    {
        Sync.scopedLock(ref .mutex)
        .pointing = false
    }

    // Returns the close mark or link under `x`, `y`, in pixels of the last frame drawn.
    mtd hit(x, y: f32)->HudTarget
    {
        Sync.scopedLock(ref .panelMutex)
        for area in .areas where area.bounds.contains(x, y)
        {
            return area.target
        }

        return {}
    }

    // Removes the log message `id`, as [[Prism.DebugDraw.Hud.hit]] reports it.
    mtd dismiss(id: u64)
    {
        Sync.scopedLock(ref .mutex)
        let log = ref .logs[cast(u32, HudAnchor.BottomRight)]
        for index in reversed(log.lines.count) where log.lines[index].id == id
        {
            log.lines.removeAtOrdered(index)
        }
    }

    private mtd log(anchor: HudAnchor)->*HudLog
    {
        let result = ref .logs[cast(u32, anchor)]
        result.capacity = anchor == .BottomRight ? LogCapacity : MaxLines
        return result
    }

    private mtd dropGroup(key: string)
    {
        for index in reversed(.groups.count) where .groups[index].key == key
        {
            .groups.removeAtOrdered(index)
        }
    }

    private mtd group(key: string)->maybe *HudGroup
    {
        for ref group in .groups where group.key == key
        {
            return group
        }

        return null
    }
}

impl IEmitter for Hud
{
    mtd impl emit(context: *const OverlayContext, writer: *Writer)->void => .emitAt(context, writer, Time.monotonicMilliseconds())
}

internal impl Hud
{
    mtd emitAt(context: *const OverlayContext, writer: *Writer, now: u64)
    {
        var content: HudContent
        var style:   HudStyle
        var pointer: Vector2
        var pointing = false
        scope
        {
            Sync.scopedLock(ref .mutex)
            style    = .style
            pointer  = .pointer
            pointing = .pointing
            for ref log, index in .logs
            {
                log.collect(ref content.lines[index], now)
            }

            for index in reversed(.groups.count)
            {
                let group = ref .groups[index]
                group.advance(now)
                if group.finishedAt and group.rows.isEmpty()
                {
                    .groups.removeAtOrdered(index)
                }
            }

            content.groups   = .groups
            content.badges   = .badges
            content.warnings.clear()
            for ref warning in .warnings where .showsWarning(warning)
            {
                content.warnings.add(warning)
            }
            content.heading  = .heading
        }

        let width  = cast(f32, context.outputWidth)
        let height = cast(f32, context.outputHeight)
        Sync.scopedLock(ref .panelMutex)
        .areas.clear()
        var draw = HudDraw{writer: writer, style: style, now: now, pointer: pointer, pointing: pointing, areas: ref .areas}
        drawHudPanels(ref draw, content, width, height, ref .panel, ref .warningPanel)
        .animating = draw.animating
    }
}

// What the HUD draws in one frame, copied out of its lock.
#[Swag.NoDoc]
struct HudContent
{
    lines:    [HudAnchorCount] Array!{HudLine}
    groups:   Array!{HudGroup}
    badges:   HudBadges
    warnings: Array!{HudWarning}
    heading:  String
}

// A row of a log group.
#[Swag.NoDoc]
struct HudGroupRow
{
    key:        String
    label:      String
    progress:   HudProgress
    shownAt:    u64
    finishedAt: u64
    opacity:    f32
}

// Log rows remain readable for this long after their first frame; transitions add their own time.
internal const HudLogHoldMs = 900_u64
internal const HudLogFadeMs = 180_u64

// Lasting work in the log, under a title.
#[Swag.NoDoc]
struct HudGroup
{
    key:        String
    title:      String
    openedAt:   u64     // Monotonic milliseconds when the group opened.
    finishedAt: u64
    updatedAt:  u64
    rows:       Array!{HudGroupRow}
}

impl HudGroup
{
    mtd setRow(key, label: string, progress: HudProgress)
        where ends .rows
    {
        for ref row in .rows where row.key == key
        {
            if row.label != label
            {
                row.label = label
            }

            row.progress   = progress
            row.finishedAt = 0
            return
        }

        .rows.add({key: String.from(key), label: String.from(label), progress: progress})
    }

    internal mtd advance(now: u64)
        where ends .rows
    {
        let elapsed = now - Math.min(now, .updatedAt)
        .updatedAt = now
        for index in reversed(.rows.count)
        {
            let row = ref .rows[index]
            if not row.shownAt
            {
                row.shownAt = now
                row.opacity = 0.35
                continue
            }

            let fadeAt = Math.max(row.shownAt + HudLogFadeMs + HudLogHoldMs, row.finishedAt + HudLogFadeMs)
            if row.finishedAt and now > fadeAt
            {
                let fade = Math.min(now - fadeAt, elapsed)
                row.opacity = Math.max(0, row.opacity - cast(f32, fade) / cast(f32, HudLogFadeMs))
                if row.opacity == 0
                {
                    .rows.removeAtOrdered(index)
                }
            }
            else if row.opacity < 1
            {
                row.opacity = Math.min(1, row.opacity + cast(f32, elapsed) / cast(f32, HudLogFadeMs))
            }
        }
    }
}

// The badges at the top left, under their title.
#[Swag.NoDoc]
struct HudBadges
{
    title: String
    reset: String     // Link after the title from two badges on; none when empty.
    items: Array!{HudBadge}
}

// A part of the last frame that reacts to the pointer.
#[Swag.NoDoc]
struct HudArea
{
    bounds: Rectangle
    target: HudTarget
}

// A line of a HUD log.
#[Swag.NoDoc]
struct HudLogLine
{
    key:      String     // Posts with this key update the line in place; empty for a posted line.
    category: String
    runs:     Array!{HudRun}
    icon:     HudIcon
    closable: bool
    ground:   HudGround
    id:       u64         // Identity across updates of the same line.
    repeats:  u32 = 1     // Posts of the same text the line stands for.
    serial:   u64         // Order of the last post that changed the line.
    expires:  u64
}

// A line ready to draw, and whether it changed last in its group.
#[Swag.NoDoc]
struct HudLine
{
    key:      String
    category: String
    runs:     Array!{HudRun}
    icon:     HudIcon
    closable: bool
    ground:   HudGround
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
        where ends .lines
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
        where ends .lines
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
        where ends .lines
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
        where ends lines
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

            lines.add({key: line.key, category: #move category, runs: #move runs, icon: line.icon, closable: line.closable, ground: line.ground,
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
        .closable = message.dismissible
        .ground   = message.ground
        .runs.clear()
        .runs.add(message.runs)
    }

    mtd const matches(message: HudMessage)->bool
    {
        if .icon != message.icon or
           .closable != message.dismissible or
           .ground != message.ground or
           .category != message.category or
           .runs.count != message.runs.count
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
