#global public

using Core, Pixel

// Shares one owned theme between copied window styles.
struct ThemeStyleRef
{
    public
    {
        late theme: *Theme     // Shared theme, released after the last style holding it.
        count:      u32        // Number of styles holding the reference.
    }

    #[Swag.View]
    queue: maybe *ThemeQueue        // Where the reference waits for its release, or `null` without an application.
    #[Swag.View]
    next:  maybe *ThemeStyleRef     // Next reference waiting in the same list.
}

// Holds the themes that no style uses any more, until the application releases them between two events.
//
// Code that runs during an event can still read a theme that a window has just replaced. The queue
// is apart from the application because a style can outlive it.
internal struct ThemeQueue
{
    #[Swag.View]
    retired:  maybe *ThemeStyleRef     // References waiting for their release.
    refCount: u32      // Number of references that lead here.
    isClosed: bool     // Whether the application has ended, so that styles release their themes.
}

impl ThemeQueue
{
    // Releases the themes that no style took again. Call it between two events only.
    internal mtd flush()
        where drops Theme
    {
        let list = .retired
        .retired  = null
        .refCount -= releaseThemes(list)
    }

    // Ends the queue with its application. The last reference that leads here releases it.
    internal mtd close()
        where drops Theme
    {
        .flush()
        .isClosed = true
        if .refCount == 0
        {
            Memory.delete(me)
        }
    }
}

// Releases each theme of a list of references, and returns how many there were.
private func releaseThemes(list: maybe *ThemeStyleRef)->u32
{
    var result: u32
    var scan = list
    while scan
    {
        let next = scan.next
        Memory.delete(scan.theme)
        Memory.delete(scan)
        scan   = next
        result += 1
    }

    return result
}

private func newReference(theme: *Theme, queue: maybe *ThemeQueue)->*ThemeStyleRef
{
    let result = Memory.new!{ThemeStyleRef}()
    result.theme = theme
    result.queue = queue
    if queue
    {
        queue.refCount += 1
    }

    return result
}

// Takes the reference to a theme out of a list, or returns `null` when the theme does not wait there.
private func takeRetired(list: *(maybe *ThemeStyleRef), theme: *Theme)->maybe *ThemeStyleRef
{
    var previous: maybe *ThemeStyleRef
    var scan = deref list
    while scan
    {
        if scan.theme == theme
        {
            if previous
            {
                previous.next = scan.next
            }
            else
            {
                deref list = scan.next
            }

            scan.next = null
            return scan
        }

        previous = scan
        scan     = scan.next
    }

    return null
}

// Applies local font, color, and metric overrides on top of a shared theme.
struct ThemeStyle
{
    public
    {
        styleSheetMetrics: String     // Local metric overrides, one `name value` line per [[Gui.ThemeMetrics]] field.
        styleSheetColors:  String     // Local color overrides, one `name value` line per [[Gui.ThemeColors]] field.
        font: FontFamily     // Local font faces; a `null` face inherits the theme default.
    }

    // The shared theme this style resolves against, and whether it must be resolved again.
    // The style takes and releases the reference itself, so its count stays correct.
    #[Swag.View]
    refr:  maybe *ThemeStyleRef     // Reference-counted theme this style resolves to.
    dirty: bool     // Whether the style sheets must be applied again.

    // Themes that this style left, when no application releases them.
    #[Swag.View]
    retired: maybe *ThemeStyleRef
}

impl ThemeStyle
{
    // Releases resources owned by this value.
    mtd opDrop()
    {
        .release()
    }

    // Drops the reference of this style and releases every theme that only it could still lead to.
    internal mtd release()
    {
        .free()
        var scan = .retired
        .retired = null
        while scan
        {
            let next  = scan.next
            let queue = scan.queue
            scan.next = null
            discard releaseThemes(scan)
            if queue
            {
                queue.refCount -= 1
                if queue.isClosed and queue.refCount == 0
                {
                    Memory.delete(queue)
                }
            }

            scan = next
        }
    }

    // Drops this style's reference on its theme. A theme that no style holds waits for its release:
    // the code that runs during this event can still read it.
    //
    // Clearing 'refr' whatever the resulting count is what makes this idempotent: a style that has
    // released its reference no longer holds a pointer it could decrement a second time.
    private mtd free()
    {
        if not .refr
        {
            return
        }

        let refr = .refr
        .refr      = null
        refr.count -= 1
        if refr.count != 0
        {
            return
        }

        if refr.queue and not refr.queue.isClosed
        {
            refr.next          = refr.queue.retired
            refr.queue.retired = refr
            return
        }

        refr.next = .retired
        .retired  = refr
    }

    // Takes ownership of a theme, as the sole holder for now.
    //
    // The theme that this style held before is released by `app` between two events, or with this
    // style when no application is given. A theme that still waits for its release can be taken again.
    mtd own(theme: *Theme, app: maybe *Application = null)
    {
        .free()
        let queue = app ? app.themeQueue() : null
        var refr  = takeRetired(ref .retired, theme)
        if not refr and queue
        {
            refr = takeRetired(ref queue.retired, theme)
        }

        if not refr
        {
            refr = newReference(theme, queue)
        }

        refr.count = 1
        .refr      = refr
    }

    // Takes a reference on the theme another style already holds.
    //
    // Use this rather than copying `refr` by hand: the reference count then follows the number of
    // holders instead of having to be set to match it.
    mtd share(other: *ThemeStyle)
        where .refr keeps other
    {
        let refr = unwrap other.refr
        if .refr == refr
        {
            return
        }

        .free()
        .refr      = refr
        refr.count += 1
    }

    // Creates a private theme copy from a parent style.
    mtd create(parent: *ThemeStyle)
    {
        let source = unwrap parent.refr
        let theme  = Memory.new!{Theme}()
        deref theme = deref source.theme
        .free()
        .refr       = newReference(theme, source.queue)
        .refr.count = 1
    }

    internal mtd compute(owner: *Wnd, parent: *ThemeStyle)
        where .refr keeps parent
    {
        // First time, initialize to parent
        if not .refr
        {
            .share(parent)
            .dirty = true
        }

        // Nothing to resolve unless this style or its parent changed.
        if not .dirty and not parent.dirty
        {
            return
        }

        .dirty = true

        // By default, same as the parent
        .share(parent)

        // Let the owner customize the style.
        var evt = ThemeEvent{}
        evt.accepted = false
        evt.style    = me
        evt.parent   = parent
        owner.sendEvent(ref evt)

        // Nothing to override
        if .styleSheetColors.isEmpty() and
           .styleSheetMetrics.isEmpty() and
           not .font.regular and
           not .font.bold and
           not .font.italic and
           not .font.boldItalic and
           not evt.accepted
        {
            return
        }

        // Make a new tweak as a copy of the parent
        if .refr == parent.refr
        {
            .create(parent)
        }

        // Then tweak it with the stylesheet
        let own = unwrap .refr
        if not .styleSheetColors.isEmpty()
        {
            var tf: File.TweakFile
            tf.registerFolder!{ThemeColors}(ref own.theme.colors)
            catch tf.parse(.styleSheetColors)
        }

        if not .styleSheetMetrics.isEmpty()
        {
            var tf: File.TweakFile
            tf.registerFolder!{ThemeMetrics}(ref own.theme.metrics)
            catch tf.parse(.styleSheetMetrics)
        }
    }

    // Removes every local color override.
    mtd clearStyleSheetColors()
    {
        .styleSheetColors.clear()
        .dirty = true
    }

    // Replaces the local color overrides with the `name value` lines of `str`.
    mtd setStyleSheetColors(str: string)
        where ends .styleSheetColors
    {
        .styleSheetColors = str
        .dirty = true
    }

    // Appends the `name value` lines of `str` to the local color overrides.
    mtd addStyleSheetColors(str: string)
        where ends .styleSheetColors
    {
        .styleSheetColors.append("\n")
        .styleSheetColors.append(str)
        .dirty = true
    }

    // Replaces the local metric overrides with the `name value` lines of `str`.
    mtd setStyleSheetMetrics(str: string)
        where ends .styleSheetMetrics
    {
        .styleSheetMetrics = str
        .dirty = true
    }

    // Appends the `name value` lines of `str` to the local metric overrides.
    mtd addStyleSheetMetrics(str: string)
        where ends .styleSheetMetrics
    {
        .styleSheetMetrics.append("\n")
        .styleSheetMetrics.append(str)
        .dirty = true
    }

    // Returns the local font slots with missing faces inherited from the theme default.
    mtd const resolvedFont()->FontFamily
    {
        var result: #returntype
        let df = ref .refr!.theme.res.fontDefault
        result.regular    = .font.regular orelse df.regular
        result.bold       = .font.bold orelse df.bold
        result.italic     = .font.italic orelse df.italic
        result.boldItalic = .font.boldItalic orelse df.boldItalic
        return result
    }

    // Replaces every local font face with those of `fnt`.
    mtd setFont(fnt: FontFamily)
        where .font.regular keeps fnt
    {
        .font  = fnt
        .dirty = true
    }

    // Replaces the local `style` face with `fnt`.
    mtd setFont(fnt: *Font, style: FontFamilyStyle)
        where .font.bold keeps fnt
        where .font.boldItalic keeps fnt
        where .font.italic keeps fnt
        where .font.light keeps fnt
        where .font.regular keeps fnt
        where .font.semiBold keeps fnt
    {
        .font.setFont(fnt, style)
        .dirty = true
    }

    // Removes every local font-face override.
    mtd clearFont()
    {
        Swag.init(ref .font, 1)
        .dirty = true
    }
}
