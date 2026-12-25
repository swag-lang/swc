#global public

using Core, Pixel

// Draws the keyboard shortcut `shortcut` from `x`, each key in its own cap, centred on `centerY`,
// and returns the width it took.
//
// This is the one drawing of a shortcut: a menu, the lens, a tooltip, a hint and any surface that
// paints its own rows all call it, so a key looks the same wherever it is taught. `shortcut` is
// written as [[Core.Input.formatKeyShortcut]] writes it, its keys separated by spaces, such as
// `Ctrl Shift S`; several chords of one command are separated by commas. The names are translated
// and the arrows drawn as arrows here, so callers pass them through as they are.
//
// The caps are drawn in the soft ink of the theme, or in `ink` when given, such as the ink of a
// disabled row or of an inverted ground.
#[Swag.Discardable]
func paintKeyCaps(wnd: *Wnd, painter: *Painter, x, centerY: f32, shortcut: string, ink: Color = {})->f32
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
    where ends painter
{
    let theme   = wnd.theme()
    let rects   = wnd.themeRects()
    let metrics = wnd.themeMetrics()
    let colors  = wnd.themeColors()
    let font    = keyCapFont(wnd)
    let text    = ink.a ? ink : colors.softText
    let ring    = ink.a ? fadeColor(ink, 0.45) : colors.strongLine
    let top     = centerY - metrics.keycap_Height * 0.5
    var left    = x
    painter.setParams(.Antialiased)
    for key in keyCaps(shortcut)
    {
        left += key.gap
        let width = keyCapWidth(wnd, key.name)

        // The theme draws the shape. On whole device pixels its hairline stays sharp on every side.
        let l   = painter.snapToDeviceX(left)
        let t   = painter.snapToDeviceY(top)
        let cap = Math.Rectangle{l, t, painter.snapToDeviceX(left + width) - l, painter.snapToDeviceY(top + metrics.keycap_Height) - t}
        theme.drawSubRect(painter, cap, ref rects.keycap_Border, ring, center: false)

        let nameWidth = Painter.measureString(key.name, font).width
        painter.drawString(Math.round(left + (width - nameWidth) * 0.5), font.opticalLineTop(centerY), key.name, font, text)
        left += width
    }

    return left - x
}

// Returns the width [[Gui.paintKeyCaps]] takes to draw `shortcut`, zero for an empty one.
func keyCapsWidth(wnd: *Wnd, shortcut: string)->f32
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
{
    var width = 0_f32
    for cap in keyCaps(shortcut)
    {
        width += cap.gap + keyCapWidth(wnd, cap.name)
    }

    return width
}

// One key of a shortcut, as its cap shows it.
internal struct KeyCap
{
    name: String     // Name written in the cap.
    gap:  f32        // Air between the previous cap and this one.
}

private const KeyCapGap   = 3.0_f32      // Air between two keys held together.
private const KeyChordGap = 12.0_f32     // Air between two chords of the same command.

// Splits `shortcut` into the keys it names, in the language of the application.
internal func keyCaps(shortcut: string)->Array!{KeyCap}
{
    var result: #returntype
    var pending = ""
    var chord   = false
    for word in Tokenize.split(shortcut, ' '_u8) where word.count
    {
        // The only keys named in two words.
        if word == "Page" or word == "Print"
        {
            pending = word
            continue
        }

        var name = word
        let last = word.count > 1 and word[word.count - 1] == ','
        if last
        {
            name = word[until word.count - 1]
        }

        let gap = result.isEmpty() ? 0 : (chord ? KeyChordGap : KeyCapGap)
        result.add(KeyCap{String.from(keyCapName(pending, name)), gap})
        pending = ""
        chord   = last
    }

    return result
}

private func keyCapName(first, name: string)->string
{
    let texts = strings()
    if first == "Page"
    {
        return name == "Up" ? texts.key_PageUp : texts.key_PageDown
    }

    if first == "Print"
    {
        return texts.key_PrintScreen
    }

    switch name
    {
    case "Left":      return "←"
    case "Right":     return "→"
    case "Up":        return "↑"
    case "Down":      return "↓"
    case "Enter":     return texts.key_Enter
    case "Esc":       return texts.key_Escape
    case "Tab":       return texts.key_Tab
    case "Space":     return texts.key_Space
    case "Shift":     return texts.key_Shift
    case "Del":       return texts.key_Delete
    case "Backspace": return texts.key_Backspace
    case "Home":      return texts.key_Home
    case "End":       return texts.key_End
    case "Insert":    return texts.key_Insert
    default:          return name
    }
}

private func keyCapFont(wnd: *Wnd)->*Font => wnd.theme().createDefaultFont(wnd.themeMetrics().keycap_FontSize)

private func keyCapWidth(wnd: *Wnd, name: string)->f32
{
    let metrics = wnd.themeMetrics()
    let width   = Painter.measureString(name, keyCapFont(wnd)).width + 2 * metrics.keycap_Padding
    return Math.ceil(Math.max(width, metrics.keycap_Height))
}
