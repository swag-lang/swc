#global public

using Core, Pixel

// Writes keys and what they do on one line of a layout, such as the foot of a panel or the help of
// an editor.
//
// It reads like a [[Gui.HintLine]], which floats over the work; this one takes its place among the
// other controls. A sentence never spells a shortcut: it is a hint, its keys drawn by
// [[Gui.paintKeyCaps]].
//
// ```swag
// with let hint = HintLabel.create(column)
// {
//     .dockStyle = .Bottom
//     .addHint("Space", "hold, then turn the wheel to zoom")
// }
// ```
struct HintLabel
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly hints: Array!{HintLineItem}     // Keys and what they do, in reading order.
    }
}

impl IWnd for HintLabel
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        HintLabel.paint(me, evt.paintContext.painter, .clientRect(), .hints.toSlice())
    }
}

impl HintLabel
{
    // Creates an empty line of hints in `parent`, at the height one line takes.
    #[Swag.Discardable]
    func create(parent: *Wnd, id: maybe WndId = null)->*HintLabel
        where result keeps parent
        where ends parent.children
    {
        let height      = parent.themeMetrics().hintLine_Height
        with let result = Wnd.create!{HintLabel}(parent, null, {0, 0, 0, height}, id)
        {
            .backgroundStyle = .Transparent
        }

        return result
    }

    // Appends a key and what it does; an empty `key` shows words alone.
    mtd addHint(key, text: string)
        where ends .hints
    {
        .hints.add(HintLineItem{key, text})
        .invalidate()
    }

    // Removes every hint.
    mtd clearHints()
        where ends .hints
    {
        .hints.clear()
        .invalidate()
    }

    // Draws `hints` on one line from the left of `rect`, centred on its height, in the local
    // coordinates of `wnd`. A hint that does not fit is left out whole. The words are drawn in the
    // faint ink, or with the keys in `ink` when given.
    func paint(wnd: *Wnd, painter: *Painter, rect: Math.Rectangle, hints: [..] const HintLineItem, ink: Color = {})
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let metrics = wnd.themeMetrics()
        let font    = wnd.theme().createDefaultFont(metrics.hintLine_FontSize)
        let words   = ink.a ? ink : wnd.themeColors().faintText
        var x       = rect.x
        for ref hint in hints
        {
            if x + hintWidth(wnd, hint) > rect.right() + 1
            {
                break
            }

            if not hint.key.isEmpty()
            {
                x += paintKeyCaps(wnd, painter, x, rect.vertCenter(), hint.key, ink) + metrics.hintLine_KeyGap
            }

            x += paintTextLine(painter, x, rect.vertCenter(), hint.text, font, words) + metrics.hintLine_GroupGap
        }
    }
}

// Returns the width of one hint: its keys, the air after them, and its words.
internal func hintWidth(wnd: *Wnd, hint: *const HintLineItem)->f32
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
{
    let metrics = wnd.themeMetrics()
    let keys    = keyCapsWidth(wnd, hint.key)
    let font    = wnd.theme().createDefaultFont(metrics.hintLine_FontSize)
    return (keys > 0 ? keys + metrics.hintLine_KeyGap : 0) + Painter.measureString(hint.text, font).width
}
