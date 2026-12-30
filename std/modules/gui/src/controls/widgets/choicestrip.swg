#global internal

using Core, Pixel

// One value of an exclusive choice shown side by side.
struct ChoiceValue
{
    name:       string           // Words of the value, which also name a value shown as a glyph.
    icon:       Icon             // Glyph of the value, where the strip shows glyphs.
    face:       maybe *Font      // Face the words are set in, or null for the face of the window.
    paint:      maybe func||(*Painter, Math.Rectangle, Color)     // Paints the value in place of its words, in the given ink.
    paintWidth: f32              // Width of what `paint` draws; zero measures the name.
    disabled:   bool             // Whether the value cannot be chosen.
}

// An exclusive choice whose values stand side by side.
//
// This is the only drawing of such a choice. [[Gui.ComboBox]] shows it as a control and the option
// sheet as one of its rows: they fill `values`, call `layout`, then paint and ask what is under the
// pointer. No frame surrounds the values. Each is as wide as what it shows, and the one in force
// stands in Arc on its own ground, inside a faint Arc hairline.
struct ChoiceStrip
{
    values:  Array!{ChoiceValue}
    parts:   Array!{Math.Rectangle}     // Room of each value, once laid out.
    content: ComboBoxSegments           // What the values show.
    fits:    bool                       // Whether the room holds every value whole.
}

// State a choice strip is painted in.
struct ChoiceLook
{
    selected: u32 = Swag.U32.Max     // Value in force.
    hot:      u32 = Swag.U32.Max     // Value under the pointer.
    keyboard: bool                   // Whether the keyboard stands on the choice.
    disabled: bool                   // Whether the whole choice is unavailable.
    opacity:  f32 = 1
}

impl ChoiceStrip
{
    // Returns the width the values take with their full padding.
    mtd const naturalWidth(wnd: *Wnd)->f32
    {
        let metrics = wnd.themeMetrics()
        var result  = metrics.choice_Gap * cast(f32, Math.max(.values.count, 1) - 1)
        for index in .values.count
        {
            result += .contentWidth(wnd, index) + 2 * metrics.choice_Padding
        }

        return result
    }

    // Places the values in `rect`.
    //
    // The first words always start at the same distance from the left edge, so they line up with a
    // heading or a field set above. Values that do not fit give up their padding first, then share
    // the width in proportion to what they show.
    mtd layout(wnd: *Wnd, rect: Math.Rectangle)
    {
        .parts.clear()
        .fits = false
        if .values.isEmpty()
        {
            return
        }

        let metrics = wnd.themeMetrics()
        let count   = cast(f32, .values.count)
        var widths: Array!{f32}
        var words = 0_f32
        for index in .values.count
        {
            let width = .contentWidth(wnd, index)
            widths.add(width)
            words += width
        }

        let room    = rect.width - metrics.choice_Gap * (count - 1)
        let padding = Math.clamp((room - words) / (2 * count), metrics.choice_MinPadding, metrics.choice_Padding)
        let wide    = room - 2 * padding * count
        let share   = Math.clamp(wide / Math.max(words, 1), 0, 1)
        let height  = Math.min(metrics.choice_Height, rect.height)
        let y       = Math.round(rect.vertCenter() - height * 0.5)
        let indent  = Math.min(metrics.choice_Padding - padding, Math.max(wide - words, 0))

        // The measures of a control round its width, which must not cost a value its place.
        const Slack = 0.5_f32
        .fits = words <= wide + Slack

        var x = rect.x + indent
        for width in widths
        {
            let span = width * share + 2 * padding
            .parts.add({x, y, span, height})
            x += span + metrics.choice_Gap
        }
    }

    // Returns the value under `pos`, or `U32.Max`. An unavailable value answers only when asked for.
    mtd const partAt(pos: Math.Point, includeDisabled = false)->u32
    {
        for part, index in .parts where part.contains(pos)
        {
            return .values[index].disabled and not includeDisabled ? Swag.U32.Max : cast(u32, index)
        }

        return Swag.U32.Max
    }

    // Paints the values where `layout` placed them.
    mtd const paint(wnd: *Wnd, painter: *Painter, look: ChoiceLook)
    {
        let colors  = wnd.themeColors()
        let metrics = wnd.themeMetrics()
        let radius  = metrics.corner_Chip
        painter.setParams(.Antialiased)
        for i in .parts.count
        {
            let part     = .parts[i]
            let index    = cast(u32, i)
            let value    = ref .values[index]
            let selected = index == look.selected
            let disabled = look.disabled or value.disabled
            if selected
            {
                let strength = disabled ? look.opacity * 0.5 : look.opacity
                painter.fillRoundRect(part, radius, radius, fadeColor(colors.selection, strength))

                // The keyboard ring takes the place of the hairline.
                let size  = look.keyboard ? metrics.focusRing_Size : metrics.choice_BorderSize
                let color = look.keyboard ? colors.focusRing : colors.choice_Border
                painter.drawRoundRect(part, radius, radius, fadeColor(color, strength), size)
            }

            var ink = colors.softText
            switch
            {
            case disabled:          ink = colors.disabled
            case selected:          ink = colors.link
            case index == look.hot: ink = colors.text
            }

            .paintValue(wnd, painter, value, part, fadeColor(ink, look.opacity))
        }
    }

    private mtd const paintValue(wnd: *Wnd, painter: *Painter, value: *const ChoiceValue, part: Math.Rectangle, ink: Color)
    {
        let metrics = wnd.themeMetrics()
        if value.paint
        {
            var room = part
            if value.paintWidth > 0
            {
                room.x     = part.horzCenter() - Math.min(value.paintWidth, part.width) * 0.5
                room.width = Math.min(value.paintWidth, part.width)
            }

            value.paint(painter, room, ink)
            return
        }

        let glyph = .content != .Words and value.icon.isValid()
        if glyph and .content == .Glyphs
        {
            value.icon.paint(painter, part.horzCenter() - value.icon.sizeX * 0.5, part.vertCenter() - value.icon.sizeY * 0.5, ink)
            return
        }

        let font  = value.face orelse unwrap wnd.font().regular
        let lead  = glyph ? value.icon.sizeX + metrics.comboBox_IconTextMargin : 0
        let room  = Math.max(part.width - 2 * metrics.choice_MinPadding - lead, 0)
        let words = Painter.measureString(value.name, font).width
        let text  = words <= room + 1 ? value.name : Painter.elideString(value.name, font, room, wnd.deviceScale())
        let width = Painter.measureString(text, font).width
        var x     = Math.round(part.horzCenter() - (lead + width) * 0.5)
        if glyph
        {
            value.icon.paint(painter, x, part.vertCenter() - value.icon.sizeY * 0.5, ink)
            x += lead
        }

        painter.drawString(x, font.opticalLineTop(part.vertCenter()), text, font, ink)
    }

    private mtd const contentWidth(wnd: *Wnd, index: u64)->f32
    {
        let value = ref .values[index]
        if value.paintWidth > 0
        {
            return value.paintWidth
        }

        let glyph = .content != .Words and value.icon.isValid() and not value.paint
        if glyph and .content == .Glyphs
        {
            return value.icon.sizeX
        }

        let words = Math.ceil(Painter.measureString(value.name, value.face orelse unwrap wnd.font().regular).width)
        return glyph ? words + value.icon.sizeX + wnd.themeMetrics().comboBox_IconTextMargin : words
    }
}
