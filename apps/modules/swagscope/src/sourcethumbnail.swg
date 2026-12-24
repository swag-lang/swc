#global internal

using Core, Gui, Pixel

// Renders the resident opening with the same text face and lexer as the readers.
func renderSourceThumbnail(path: string, side: u32, colors: *const ThemeColors, highlight: bool)->Image fail
{
    let source = try Viewer.readTextPrefix(path, ThumbnailSourceSize)
    if not side or not Latin1.trim(source).count or Swag.isCancelled()
    {
        return {}
    }

    const Width  = 480
    const Height = 360
    const Inset  = 16.0
    var canvas = try ImageCanvas.create(Width, Height)
    canvas.clear(colors.richEdit_Bk)
    let painter = ref canvas.painter
    let face    = try embeddedTypeFace(highlight, .Regular)
    let font    = painter.renderer().fontCache().createFont(face, Viewer.ProseFontSize, .Bitmap)
    if not highlight
    {
        var rich:   RichString = String.from(source)
        var format: RichStringFormat
        format.font.regular  = font
        format.palette       = [colors.richEdit_Text, colors.richEdit_Text, colors.richEdit_Text, colors.richEdit_Text]
        format.lineGap       = cast(s32, Math.round(cast(f32, Viewer.ProseFontSize) * (Viewer.ProsePitch - 1)))
        format.minLineHeight = cast(f32, Viewer.ProseFontSize) * Viewer.ProsePitch
        format.flags         = .WordWrap | .Clip
        painter.drawRichString({Inset, Inset, Width - 2 * Inset, Height - 2 * Inset}, ref rich, format)
        return try finishReaderThumbnail(ref canvas, side)
    }

    let extension = Path.lowercaseExtension(path)
    let saved     = Viewers.Code.readLanguageOverride(path)
    let swag      = saved == "Swag" or (saved.isEmpty() and (extension == ".swg" or extension == ".swgs"))
    var language  = Viewers.Code.detectLanguage(path)
    for candidate in Viewers.Code.SourceLanguage where not saved.isEmpty() and Viewers.Code.displayName(candidate) == saved
    {
        language = candidate
        break
    }

    if saved == "PlainText"
    {
        language = .PlainText
    }

    var generic:   Viewers.Code.GenericLexer
    var swagLexer: RichEditLexerSwag
    var lexer:     IRichEditLexer
    let genericColors = Viewers.Code.sourceSyntaxColors(colors)
    let swagColors    = RichEditLexerSwag.syntaxColors(colors.richEdit_Bk, colors.richEdit_Text)
    let ink           = swag ? swagColors[0 until swagColors.count] : genericColors[0 until genericColors.count]
    if swag
    {
        swagLexer.initialize()
        lexer = ref swagLexer
    }
    else
    {
        generic.configure(language)
        lexer = ref generic
    }

    let lines  = Tokenize.splitLines(source)
    let pitch  = cast(f32, Viewer.ProseFontSize) * Viewer.CodePitch
    let pitchX = Painter.measureStringSnapped("0", font)
    let gutter = Inset + 4 * pitchX
    var previous: RichEditLine
    painter.setClippingRect(0, Inset, Width - Inset, Height - 2 * Inset)
    for line, row in lines where Inset + pitch * cast(f32, row + 1) <= Height
    {
        var current = RichEditLine.fromText(line)
        lexer.compute(ref previous, ref current, null)
        var x      = gutter
        let y      = Inset + cast(f32, row) * pitch
        let number = Format.toString("%", row + 1)
        let left   = gutter - 2 * pitchX - Painter.measureStringSnapped(number, font)
        painter.drawString(left, y, number, font, colors.richEdit_TextSpecial)
        var token:  String
        var active: RichEditStyleRef
        var column: u64
        for index in current.length()
        {
            let item  = current.runeAt(index)
            let style = current.styleAt(index)
            if style != active or item == '\t'_rune
            {
                painter.drawString(x, y, token, font, ink[active])
                x += Painter.measureStringSnapped(token, font)
                token.clear()
                active = style
            }

            if item == '\t'_rune
            {
                let blanks = 4 - column % 4
                x      += pitchX * cast(f32, blanks)
                column += blanks
            }
            else
            {
                token  += item
                column += 1
            }
        }

        painter.drawString(x, y, token, font, ink[active])
        previous = #move current
    }

    return try finishReaderThumbnail(ref canvas, side)
}

func finishReaderThumbnail(canvas: *ImageCanvas, side: u32)->Image fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    var image = try canvas.toImage()
    let scale = cast(f32, side) / cast(f32, Math.max(image.width, image.height))
    if scale < 1
    {
        image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                     Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                     .Bilinear)
    }

    return image
}
