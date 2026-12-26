#global public

using Core, Pixel

// Opens a group of settings with a section label: its words in small spaced capitals, in the
// faint ink, with no rule and no band behind them.
//
// This is the label the inspector, the sheet and the lens put above a group. A surface that lays
// out its own settings, such as rows built beside a generated property grid, uses this control
// so its groups read like the ones the components draw. The label stands at the leading edge of
// the window, centred on its height; [[Gui.ThemeMetrics.inspector_SectionHeight]] is the height
// a group label takes in a column of settings.
//
// ```swag
// SectionLabel.create(column, "Color", {0, 0, 0, metrics.inspector_SectionHeight})
// ```
struct SectionLabel
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly text: String     // Words of the label, as written; it paints them in capitals.
    }
}

impl IWnd for SectionLabel
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        SectionLabel.paint(me, evt.paintContext.painter, .clientRect(), .text)
    }
}

impl SectionLabel
{
    // Draws `label` as a section label in `rect`, in the local coordinates of `wnd`: small spaced
    // semibold capitals in the faint ink, from the left of `rect` and centred on its height.
    //
    // A surface that paints its own groups — a table whose families open with a label, a panel
    // with a title — calls this rather than shaping the capitals itself, so its labels read like
    // the ones the components draw. Returns the width of the capitals, for what follows them,
    // such as a count.
    #[Swag.Discardable]
    func paint(wnd: *Wnd, painter: *Painter, rect: Math.Rectangle, label: string)->f32
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends painter
    {
        let metrics = wnd.themeMetrics()
        let font    = wnd.theme().createDefaultFont(metrics.sectionLabel_FontSize, .SemiBold)
        let text    = String.toUpper(label, .Unicode)

        // One shaped run keeps tracking continuous across spaces between words.
        var shaped = Painter.shapeRun(text, font, letterSpacing: metrics.sectionLabel_LetterSpacing)
        painter.pushClippingRect(rect)
        painter.drawShapedRun(rect.x, font.opticalLineTop(rect.vertCenter()), ref shaped, font, Brush.createSolid(wnd.themeColors().faintText))
        painter.popClippingRect()
        return shaped.metrics.width
    }

    // Creates a section label naming `text` in `parent`.
    #[Swag.Discardable]
    func create(parent: *Wnd, text: string, position: Math.Rectangle = {}, id: maybe WndId = null)->*SectionLabel
        where result keeps parent
        where ends parent.children
    {
        with let result = Wnd.create!{SectionLabel}(parent, null, position, id)
        {
            .text = text
            .backgroundStyle = .Transparent
        }

        return result
    }

    // Replaces the words of the label.
    mtd setText(text: string)
        where ends .text
    {
        .text = text
        .invalidate()
    }
}
