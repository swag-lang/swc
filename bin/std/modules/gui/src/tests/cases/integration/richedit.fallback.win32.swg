#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Windows
#global private

using Core, Pixel

// Measuring or wrapping a line below the viewport leaves its system glyphs unresolved.
// Scrolling into its continuation must resolve them and finish the line's layout.
#[Swag.TestTag("integration.fonts")]
#test
{
    FontFamily.setSystemFontAccess(true)
    defer FontFamily.setSystemFontAccess(false)

    var source = String.from("\n")
    for 32
    {
        source += "\n"
    }

    for 160
    {
        source += "\u2192"
    }

    let primary = expect TypeFace.load(guiTestDataPath("fonts/html-cjk.otf"))
    for wrap in [false, true]
    {
        var host: Testing.HeadlessHost
        host.setup(320, 220)
        let editor = RichEditCtrl.create(ref host.root, {0, 0, 300, 180})
        let cache  = host.app.renderer.fontCache()
        cache.setFallbackTypeFaces([], true)
        let font = cache.createFont(primary, 18, .Bitmap)
        editor.style.setFont(font, .Regular)
        editor.setFlags(wrap ? RichEditFlags.WordWrap : RichEditFlags.None)

        Swag.require(font.glyphIndex('\u2192'_rune) == 0)
        editor.setText(source)
        host.paint(editor)
        let display = Painter.computeTextDrawInfo(font, 1, editor.deviceScale()).drawFont
        Swag.require(display.resolveRune('\u2192'_rune, searchSystemFallback: false) == display)

        if wrap
        {
            Swag.require(editor.lines.back()!.wordWrap and editor.lines.back()!.provisionalWrap)
        }

        editor.setScrollPosition({0, editor.scrollWnd.scrollSize.y})
        host.paint(editor)
        Swag.require(display.resolveRune('\u2192'_rune, searchSystemFallback: false).glyphIndex('\u2192'_rune) != 0)
        Swag.require(not editor.lines.back()!.provisionalWrap)
    }
}
