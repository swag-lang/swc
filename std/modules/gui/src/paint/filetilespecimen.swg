#global public
#global namespace FileTile

using Core, Pixel

// The shape a kind of file takes in a tile that has no picture of it.
//
// A specimen is drawn in the inks of the theme, with one touch of the hue of its kind, and is
// filled with what is known of the file without rendering it: proportions, length, pages, first
// lines. It stands where the picture will stand, so the picture replaces it without an empty cell
// in between.
enum SpecimenKind
{
    None         // No specimen: the tile shows the glyph of the kind.
    Picture      // A frame at the picture's proportions, a landscape drawn in line inside.
    Film         // A strip of film at the stream's proportions, with a play mark.
    Sound        // The title, artist and album of a recording over a rule marked once a minute.
    Score        // A piano roll of the first notes.
    Model        // A cube in line over its ground.
    Typeface     // "Aa" over a line of sample.
    Pages        // A stack of pages at the page's proportions, under the document's title.
    Document     // One page of text under its first heading.
    Book         // A cover with its spine, its title and its author.
    Comic        // A stack of pages cut into panels.
    Sheet        // A grid of cells over the tabs of its sheets.
    Table        // The first rows of a table in aligned columns.
    Slides       // A stack of wide slides, titled, with bullets.
    Drawing      // Shapes joined by connectors on a landscape sheet.
    Code         // The first lines in a fixed-width face, numbered.
    Markdown     // A heading over its lines and bullets.
    Web          // A window titled by the page, over the silhouette of its layout.
    Notebook     // Numbered cells over an output.
    Captions     // A screen with its first caption centred under a time code.
    Archive      // The first names it holds, folders first.
    Bytes        // The first bytes in rows of hexadecimal, the signature in full ink.
}

// One note a score specimen draws.
struct SpecimenNote
{
    public
    {
        start:  f32     // Onset, as a fraction of the drawn span, from 0 to 1.
        length: f32     // Duration, as a fraction of the drawn span.
        pitch:  u8      // MIDI key number.
    }
}

// What a tile draws of a file it has no picture of.
//
// Every string and slice is borrowed for the paint call. A part whose field is empty is left out,
// so a host fills what it has read and nothing else.
struct Specimen
{
    public
    {
        kind:   SpecimenKind
        title:  string = ""     // The name the file gives itself: a heading, a track, a slide title.
        byline: string = ""     // Who made it, or the line under the title.
        aside:  string = ""     // A third line, such as the album of a track.

        // Lines in the file's own words, separated by line feeds: code, the rows of a table (cells
        // separated by tabs), the names an archive holds (a folder ends with a slash), the tabs of
        // a workbook, the rows of a byte dump, or a caption.
        text: string = ""

        datum:   string = ""     // One measure the file declares, written at the foot: a size, a length, a count.
        remark:  string = ""     // Why the picture is missing, written over the upper trailing corner.
        aspect:  f32             // Width over height of the picture, film or page; zero keeps the kind's own.
        count:   u64             // Pages, slides or panels; more than one stacks sheets behind the first.
        seconds: f32             // Length of a recording, which marks its rule once a minute.
        marked:  u64             // Leading bytes of the first line written in full ink, such as a signature.
        faded:   bool            // Drawn weaker, because the file could not be read.

        keywords: [..] const string       = []     // Words a line of code starts with that take the kind's hue.
        notes:    [..] const SpecimenNote = []     // Notes of a score, in the order they start.
    }
}

// The specimens are drawn on a plane of this size, scaled to the image area and centred in it.
private const SketchWidth  = 180.0
private const SketchHeight = 135.0

// What every part of a specimen is drawn with: the area, the plane mapped onto it, the inks and the faces.
private struct Sketch
{
    #[Swag.View]
    host:    *Wnd
    #[Swag.View]
    painter: *Painter
    #[Swag.View]
    colors:  *const ThemeColors
    area:    Math.Rectangle
    left:    f32
    top:     f32
    scale:   f32
    #[Swag.View]
    title:   *Font
    #[Swag.View]
    body:    *Font
    #[Swag.View]
    mono:    *Font
    alpha:   f32
}

private impl Sketch
{
    // Maps a rectangle of the plane to the area, on whole pixels.
    mtd const box(x, y, width, height: f32)->Math.Rectangle
    {
        let x0 = Math.round(.left + x * .scale)
        let y0 = Math.round(.top + y * .scale)
        return Math.Rectangle{x0, y0, Math.max(Math.round(.left + (x + width) * .scale) - x0, 1), Math.max(Math.round(.top + (y + height) * .scale) - y0, 1)}
    }

    mtd const x(value: f32)->f32 => .left + value * .scale
    mtd const y(value: f32)->f32 => .top + value * .scale

    // Returns `color` at the specimen's strength.
    mtd const ink(color: Color)->Color => .alpha < 1 ? color.withAlphaF32(color.a / 255.0 * .alpha) : color

    // A sheet nearer the reader than the area: the surface, edged with the line.
    mtd sheet(rect: Math.Rectangle, radius = 2.0)
    {
        .painter.fillRoundRect(rect, radius, radius, .ink(.colors.surface))
        var edge = rect
        edge.inflate(-0.5)
        .painter.drawRoundRect(edge, radius, radius, .ink(.colors.line), 1)
    }

    // Sheets stacked behind `front`, offset by `dx`, `dy` each, then the front sheet. A count
    // that is not known yet, zero, draws the front sheet alone.
    mtd stack(front: Math.Rectangle, count: u64, dx, dy: f32)
    {
        let behind = Math.clamp(count, 1, 3) - 1
        for i in behind
        {
            let step = cast(f32, behind - i)
            var rect = front
            rect.x += Math.round(dx * step * .scale)
            rect.y += Math.round(dy * step * .scale)
            .sheet(rect)
        }

        .sheet(front)
    }

    // Rules standing for lines of text, one under the other.
    mtd rules(x, y: f32, widths: [..] const f32, step: f32)
    {
        for width, i in widths
        {
            .painter.fillRect(.box(x, y + cast(f32, i) * step, width, 2), .ink(.colors.fileTile_SpecimenRule))
        }
    }

    // Writes one line whose middle is at `y`, cut to `width` on the plane.
    mtd write(x, y: f32, text: string, font: *Font, color: Color, width: f32)
    {
        if text.count == 0 or width <= 0
        {
            return
        }

        let room = width * .scale
        let line = Painter.elideString(text, font, room, .host.deviceScale())
        .painter.drawString(Math.round(.x(x)), font.opticalLineTop(.y(y)), line, font, .ink(color))
    }

    // Writes one line whose end is at `right` and whose middle is at `y`.
    mtd writeEnd(right, y: f32, text: string, font: *Font, color: Color)
    {
        if text.count == 0
        {
            return
        }

        let width = Painter.measureStringSnapped(text, font, deviceScale: .host.deviceScale())
        .painter.drawString(Math.round(.x(right) - width), font.opticalLineTop(.y(y)), text, font, .ink(color))
    }

    // Writes one line centred on the plane, whose middle is at `y`.
    mtd writeCentered(y: f32, text: string, font: *Font, color: Color)
    {
        if text.count == 0
        {
            return
        }

        let line  = Painter.elideString(text, font, (SketchWidth - 20) * .scale, .host.deviceScale())
        let width = Painter.measureStringSnapped(line, font, deviceScale: .host.deviceScale())
        .painter.drawString(Math.round(.x(SketchWidth * 0.5) - width * 0.5), font.opticalLineTop(.y(y)), line, font, .ink(color))
    }

    // Writes the measure the file declares at the foot of the area.
    mtd datum(text: string, end = false)
    {
        if end
        {
            .writeEnd(SketchWidth - 10, 120, text, .mono, .colors.faintText)
        }
        else
        {
            .write(10, 120, text, .mono, .colors.faintText, SketchWidth - 20)
        }
    }

    // Returns the largest rectangle of `aspect` that fits `width` by `height`, centred on `cx`, `cy`.
    mtd const fit(aspect: f32, cx, cy, width, height: f32)->Math.Rectangle
    {
        var w = width
        var h = width / aspect
        if h > height
        {
            h = height
            w = height * aspect
        }

        return .box(cx - w * 0.5, cy - h * 0.5, w, h)
    }

    // Reports whether `line` starts with one of `keywords`, and how long that word is.
    func keywordLength(line: string, keywords: [..] const string)->u64
    {
        var end = 0_u64
        while end < line.count and Latin1.isLetter(line[end])
        {
            end += 1
        }

        for word in keywords where end and word == line[until end]
        {
            return end
        }

        return 0
    }
}

// Paints `specimen` in `rect`, the image area of a tile, in host-local coordinates.
//
// The tile's ground is already painted. The specimen is drawn on a fixed plane scaled to the area
// and clipped to it; its type is the theme's, set in [[Gui.ThemeMetrics.fileTile_SpecimenTitleSize]]
// and [[Gui.ThemeMetrics.fileTile_SpecimenTextSize]].
func paintSpecimen(host: *Wnd, painter: *Painter, rect: Math.Rectangle, specimen: *const Specimen)
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
    where ends painter
{
    if specimen.kind == .None or rect.width <= 0 or rect.height <= 0
    {
        return
    }

    let metrics = host.themeMetrics()
    let theme   = host.theme()
    let scale   = Math.min(rect.width / SketchWidth, rect.height / SketchHeight)
    var sketch  = Sketch{
        host: host,
        painter: painter,
        colors: host.themeColors(),
        area: rect,
        left: rect.x + (rect.width - SketchWidth * scale) * 0.5,
        top: rect.y + (rect.height - SketchHeight * scale) * 0.5,
        scale: scale,
        title: theme.createDefaultFont(metrics.fileTile_SpecimenTitleSize, .Bold),
        body: theme.createDefaultFont(metrics.fileTile_SpecimenTextSize),
        mono: theme.createDefaultFontFs(metrics.fileTile_SpecimenTextSize),
        alpha: specimen.faded ? 0.5 : 1.0}

    painter.pushClippingRect(rect)
    defer painter.popClippingRect()
    painter.setAntialiased(true)

    switch #complete specimen.kind
    {
    case .None:     break
    case .Picture:  paintPicture(ref sketch, specimen)
    case .Film:     paintFilm(ref sketch, specimen)
    case .Sound:    paintSound(ref sketch, specimen)
    case .Score:    paintScore(ref sketch, specimen)
    case .Model:    paintModel(ref sketch, specimen)
    case .Typeface: paintTypeface(ref sketch, specimen)
    case .Pages:    paintPages(ref sketch, specimen)
    case .Document: paintDocument(ref sketch, specimen)
    case .Book:     paintBook(ref sketch, specimen)
    case .Comic:    paintComic(ref sketch, specimen)
    case .Sheet:    paintSheet(ref sketch, specimen)
    case .Table:    paintTable(ref sketch, specimen)
    case .Slides:   paintSlides(ref sketch, specimen)
    case .Drawing:  paintDrawing(ref sketch, specimen)
    case .Code:     paintCode(ref sketch, specimen)
    case .Markdown: paintMarkdown(ref sketch, specimen)
    case .Web:      paintWeb(ref sketch, specimen)
    case .Notebook: paintNotebook(ref sketch, specimen)
    case .Captions: paintCaptions(ref sketch, specimen)
    case .Archive:  paintArchive(ref sketch, specimen)
    case .Bytes:    paintBytes(ref sketch, specimen)
    }

    if specimen.remark.count != 0
    {
        paintRemark(ref sketch, specimen.remark)
    }
}

// Why the picture is missing, on a chip of the ground over the upper trailing corner.
private func paintRemark(sketch: *Sketch, remark: string)
{
    let metrics = sketch.host.themeMetrics()
    let font    = sketch.mono
    let pad     = metrics.fileTile_BadgePadding * 0.5
    let gap     = metrics.fileTile_FolderInset
    let width   = Painter.measureStringSnapped(remark, font, deviceScale: sketch.host.deviceScale())
    let size    = Math.Point{Math.ceil(width) + 2 * pad, Math.ceil(font.height) + pad}
    if size.x + 2 * gap > sketch.area.width
    {
        return
    }

    let chip = Math.Rectangle{sketch.area.right() - size.x - gap, sketch.area.y + gap, size.x, size.y}
    let r    = metrics.corner_Chip
    sketch.painter.fillRoundRect(chip, r, r, sketch.colors.ground)
    sketch.painter.drawString(chip.x + pad, font.opticalLineTop(chip.vertCenter()), remark, font, sketch.colors.softText)
}

private func paintPicture(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let frame  = sketch.fit(specimen.aspect > 0 ? specimen.aspect : 4.0 / 3, 90, 52, 104, 78)
    var edge   = frame
    edge.inflate(-0.5)
    sketch.painter.drawRoundRect(edge, 2, 2, sketch.ink(colors.fileTile_SpecimenRule), 1)

    // A hill and a sun, drawn in line, scaled to the frame.
    let s  = Math.min(frame.width / 104, frame.height / 78)
    let ox = frame.horzCenter()
    let oy = frame.vertCenter()
    var hill: LinePath
    hill.start(ox - 44 * s, oy + 30 * s)
    hill.lineTo(ox - 18 * s, oy - 2 * s)
    hill.lineTo(ox - 2 * s, oy + 16 * s)
    hill.lineTo(ox + 10 * s, oy + 4 * s)
    hill.lineTo(ox + 44 * s, oy + 30 * s)
    sketch.painter.drawPath(ref hill, sketch.ink(colors.softText), 1.3)
    sketch.painter.drawCircle(ox + 28 * s, oy - 20 * s, 7 * s, sketch.ink(colors.fileKind_Image), 1.5)
    sketch.datum(specimen.datum)
}

private func paintFilm(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let frame  = sketch.fit(specimen.aspect > 0 ? specimen.aspect : 16.0 / 9, 90, 52, 144, 84)
    sketch.painter.fillRoundRect(frame, 3, 3, sketch.ink(colors.surface))

    // Perforations along both edges of the strip.
    let hole  = Math.Point{Math.max(Math.round(6 * sketch.scale), 2), Math.max(Math.round(4 * sketch.scale), 2)}
    let pitch = 12 * sketch.scale
    var x     = frame.x + 6 * sketch.scale
    while x + hole.x < frame.right() - 4 * sketch.scale
    {
        sketch.painter.fillRect(Math.Rectangle{Math.round(x), frame.y + Math.round(4 * sketch.scale), hole.x, hole.y}, sketch.ink(colors.line))
        sketch.painter.fillRect(Math.Rectangle{Math.round(x), frame.bottom() - Math.round(4 * sketch.scale) - hole.y, hole.x, hole.y}, sketch.ink(colors.line))
        x += pitch
    }

    let cx = frame.horzCenter()
    let cy = frame.vertCenter()
    let r  = 10 * sketch.scale
    var play: LinePath
    play.start(cx - r * 0.7, cy - r)
    play.lineTo(cx + r, cy)
    play.lineTo(cx - r * 0.7, cy + r)
    play.close()
    sketch.painter.drawPath(ref play, sketch.ink(colors.fileKind_Video), 1.5)
    sketch.datum(specimen.datum)
}

private func paintSound(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    sketch.write(14, 24, specimen.title, sketch.title, colors.text, 152)
    sketch.write(14, 44, specimen.byline, sketch.body, colors.softText, 152)
    sketch.write(14, 60, specimen.aside, sketch.body, colors.faintText, 152)

    // The rule carries one mark a minute, so its marks say how long the recording lasts.
    let rule = sketch.box(14, 99, 152, 1)
    sketch.painter.fillRect(Math.Rectangle{rule.x, rule.y, rule.width, 1}, sketch.ink(colors.fileTile_SpecimenRule))
    let minutes = Math.min(cast(u64, specimen.seconds / 60), 30)
    if minutes
    {
        let step = 152.0 / cast(f32, minutes)
        for i in minutes + 1
        {
            let mark = sketch.box(14 + cast(f32, i) * step - 0.5, 96, 1, 7)
            sketch.painter.fillRect(Math.Rectangle{mark.x, mark.y, 1, mark.height}, sketch.ink(colors.fileKind_Audio))
        }
    }

    sketch.datum(specimen.datum, end: true)
}

private func paintScore(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors

    // A keyboard of one octave stands at the left of the roll.
    let keys = sketch.box(12, 14, 9, 84)
    var edge = keys
    edge.inflate(-0.5)
    sketch.painter.drawRect(edge, sketch.ink(colors.line), 1)
    for key in [1, 3, 6, 8, 10]
    {
        sketch.painter.fillRect(sketch.box(12, 14 + cast(f32, key) * 7, 9, 7), sketch.ink(colors.line))
    }

    if specimen.notes.count
    {
        var low  = 127_u8
        var high = 0_u8
        for note in specimen.notes
        {
            low  = Math.min(low, note.pitch)
            high = Math.max(high, note.pitch)
        }

        let span = Math.max(cast(f32, high - low), 11)
        for note in specimen.notes
        {
            let row = cast(f32, note.pitch - low) / span
            let y   = 14 + (1 - row) * 78
            sketch.painter.fillRect(sketch.box(28 + note.start * 140, y, Math.max(note.length * 140, 3), 5), sketch.ink(colors.fileKind_Audio))
        }
    }

    sketch.datum(specimen.datum)
}

private func paintModel(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    sketch.painter.drawEllipse(sketch.x(90), sketch.y(98), 56 * sketch.scale, 11 * sketch.scale, sketch.ink(colors.line), 1)

    // The hidden edges first, in the faint ink, then the cube as it is seen.
    let p      = func|sketch|(x, y: f32)->Math.Vector2 => Math.Vector2{sketch.x(x), sketch.y(y)}
    let hidden = sketch.ink(colors.faintText)
    sketch.painter.drawLine(p(90, 66), p(56, 80), Pen.createDash(.Dash, hidden))
    sketch.painter.drawLine(p(90, 66), p(124, 80), Pen.createDash(.Dash, hidden))
    sketch.painter.drawLine(p(90, 66), p(90, 28), Pen.createDash(.Dash, hidden))

    var cube: LinePath
    cube.start(sketch.x(90), sketch.y(14))
    cube.lineTo(sketch.x(124), sketch.y(28))
    cube.lineTo(sketch.x(90), sketch.y(42))
    cube.lineTo(sketch.x(56), sketch.y(28))
    cube.close()
    let seen = sketch.ink(colors.softText)
    sketch.painter.drawPath(ref cube, seen, 1.3)
    var sides: LinePath
    sides.start(sketch.x(56), sketch.y(28))
    sides.lineTo(sketch.x(56), sketch.y(80))
    sides.lineTo(sketch.x(90), sketch.y(94))
    sides.lineTo(sketch.x(124), sketch.y(80))
    sides.lineTo(sketch.x(124), sketch.y(28))
    sketch.painter.drawPath(ref sides, seen, 1.3)
    sketch.painter.drawLine(sketch.x(90), sketch.y(42), sketch.x(90), sketch.y(94), seen, 1.3)
    sketch.datum(specimen.datum)
}

private func paintTypeface(sketch: *Sketch, specimen: *const Specimen)
{
    let colors  = sketch.colors
    let metrics = sketch.host.themeMetrics()
    let large   = sketch.host.theme().createDefaultFont(metrics.fileTile_SpecimenTitleSize * 3)
    sketch.writeCentered(50, "Aa", large, colors.text)
    sketch.writeCentered(92, specimen.text.count ? specimen.text : "Rag 0123 &?", sketch.body, colors.softText)
}

private func paintPages(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let page   = sketch.fit(specimen.aspect > 0 ? specimen.aspect : 0.72, 87, 66, 70, 96)
    sketch.stack(page, specimen.count, 4, -4)
    let left = (cast(f32, page.x) - sketch.left) / sketch.scale + 8
    let top  = (cast(f32, page.y) - sketch.top) / sketch.scale
    let wide = cast(f32, page.width) / sketch.scale - 16
    if specimen.title.count
    {
        let below = top + 12 + sketch.writeTitle(left, top + 12, specimen.title, wide, false)
        sketch.painter.fillRect(sketch.box(left, below, 18, 2), sketch.ink(colors.fileKind_Document))
        sketch.rules(left, below + 10, [wide, wide * 0.92, wide, wide * 0.7, wide, wide * 0.85], 7)
    }
    else
    {
        sketch.rules(left, top + 12, [wide * 0.6, wide, wide * 0.92, wide, wide * 0.7, wide, wide * 0.85, wide * 0.5], 7)
    }

    sketch.datum(specimen.datum, end: true)
}

private func paintDocument(sketch: *Sketch, specimen: *const Specimen)
{
    sketch.sheet(sketch.box(50, 14, 80, 100))
    var y = 26.0
    if specimen.title.count
    {
        y += sketch.writeTitle(58, y, specimen.title, 64, false) + 2
    }

    sketch.rules(58, y, [64, 64, 56, 64, 36], 7)
    sketch.rules(58, y + 42, [64, 48], 7)
    sketch.datum(specimen.datum, end: true)
}

private func paintBook(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let cover  = sketch.box(56, 14, 72, 100)
    sketch.sheet(cover)
    sketch.painter.fillRect(sketch.box(56, 14, 6, 100), sketch.ink(colors.line))

    // Title, rule and author stand together in the middle of the cover.
    let height = sketch.titleHeight(specimen.title, 58)
    let top    = 64 - (height + 22) * 0.5
    sketch.writeTitle(95, top + TitleStep * 0.5, specimen.title, 58, true)
    sketch.painter.fillRect(sketch.box(88, top + height + 4, 14, 1.5), sketch.ink(colors.fileKind_Document))
    sketch.writeCenteredIn(95, top + height + 16, specimen.byline, sketch.body, colors.softText)
    sketch.datum(specimen.datum, end: true)
}

private impl Sketch
{
    // Writes one line centred on `cx` of the plane, whose middle is at `y`, cut to the cover.
    mtd writeCenteredIn(cx, y: f32, text: string, font: *Font, color: Color)
    {
        if text.count == 0
        {
            return
        }

        let line  = Painter.elideString(text, font, 58 * .scale, .host.deviceScale())
        let width = Painter.measureStringSnapped(line, font, deviceScale: .host.deviceScale())
        .painter.drawString(Math.round(.x(cx) - width * 0.5), font.opticalLineTop(.y(y)), line, font, .ink(color))
    }

    // Breaks a title into at most `TitleLines` lines that fit `width` on the plane, each word
    // kept whole, and returns the end of each line and the start of the next.
    mtd const titleBreaks(text: string, width: f32, ends, starts: *[TitleLines] u64)->u64
    {
        let room  = width * .scale
        var count = 0_u64
        var start = 0_u64
        while start < text.count and count < TitleLines
        {
            // The last line keeps the rest of the title, cut if it must be.
            var end = text.count
            if count + 1 < TitleLines and Painter.measureStringSnapped(text[start to], .title, deviceScale: .host.deviceScale()) > room
            {
                var fit = start
                for at in start until text.count where text[at] == ' '
                {
                    if Painter.measureStringSnapped(text[start until at], .title, deviceScale: .host.deviceScale()) > room
                    {
                        break
                    }

                    fit = at
                }

                end = fit > start ? fit : text.count
            }

            (deref ends)[count]   = end
            (deref starts)[count] = start
            count                 += 1
            start                 = end + 1
        }

        return count
    }

    // Returns the height on the plane that `writeTitle` takes for `text` within `width`.
    mtd const titleHeight(text: string, width: f32)->f32
    {
        var ends, starts: [TitleLines] u64
        return cast(f32, .titleBreaks(text, width, ref ends, ref starts)) * TitleStep
    }

    // Writes a title on at most `TitleLines` lines, the first one's middle at `y`, from `x` or
    // centred on it, and returns the height it took on the plane.
    #[Swag.Discardable]
    mtd writeTitle(x, y: f32, text: string, width: f32, centered: bool)->f32
    {
        var ends, starts: [TitleLines] u64
        let count = .titleBreaks(text, width, ref ends, ref starts)
        for i in count
        {
            let line = Painter.elideString(text[starts[i] until ends[i]], .title, width * .scale, .host.deviceScale())
            let used = Painter.measureStringSnapped(line, .title, deviceScale: .host.deviceScale())
            let left = centered ? .x(x) - used * 0.5 : .x(x)
            .painter.drawString(Math.round(left), .title.opticalLineTop(.y(y + cast(f32, i) * TitleStep)), line, .title, .ink(.colors.text))
        }

        return cast(f32, count) * TitleStep
    }
}

// A title on a page or a cover takes up to three lines, this far apart on the plane.
private const TitleLines = 3_u64
private const TitleStep  = 13.0

private func paintComic(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let page   = sketch.box(54, 22, 70, 96)
    sketch.stack(page, specimen.count, 4, -4)
    let ink = sketch.ink(colors.softText)
    for panel in [Math.Rectangle{60, 28, 30, 26}, Math.Rectangle{93, 28, 25, 26}, Math.Rectangle{60, 57, 58, 24},
                  Math.Rectangle{60, 84, 18, 28}, Math.Rectangle{81, 84, 16, 28}, Math.Rectangle{100, 84, 18, 28}]
    {
        var edge = sketch.box(panel.x, panel.y, panel.width, panel.height)
        edge.inflate(-0.5)
        sketch.painter.drawRect(edge, ink, 1)
    }

    sketch.datum(specimen.datum, end: true)
}

private func paintSheet(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let line   = sketch.ink(colors.line)
    let band   = sketch.ink(colors.surface)

    // Row numbers and column letters stand on the surface, the cells on the area.
    sketch.painter.fillRect(sketch.box(14, 12, 152, 11), band)
    sketch.painter.fillRect(sketch.box(14, 12, 16, 86), band)
    for row in 8
    {
        sketch.painter.fillRect(sketch.box(14, 12 + cast(f32, row) * 11, 152, 1), line)
    }

    for x in [14.0, 30, 64, 98, 132, 165]
    {
        sketch.painter.fillRect(sketch.box(x, 12, 1, 86), line)
    }

    // The cells carry rules for values: the grid is a shape, its numbers are not read.
    let rule = sketch.ink(colors.fileTile_SpecimenRule)
    for row in 6
    {
        for col in 4
        {
            let width = cast(f32, 10 + ((row * 7 + col * 5) % 4) * 5)
            sketch.painter.fillRect(sketch.box(30 + cast(f32, col + 1) * 34 - 4 - width, 28 + cast(f32, row) * 11, width, 2), rule)
        }
    }

    // The tabs name the sheets, the first one marked.
    var x     = 16.0
    var first = true
    for name in Tokenize.splitLines(specimen.text)
    {
        if x > 160
        {
            break
        }

        let font  = first ? sketch.title : sketch.body
        let width = Painter.measureStringSnapped(name, font, deviceScale: sketch.host.deviceScale()) / sketch.scale
        sketch.write(x, 111, name, font, first ? colors.text : colors.faintText, 166 - x)
        if first
        {
            sketch.painter.fillRect(sketch.box(x, 119, Math.min(width, 166 - x), 1.5), sketch.ink(colors.fileKind_Code))
        }

        x     += width + 10
        first = false
    }
}

private func paintTable(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let rows   = Tokenize.splitLines(specimen.text)
    for row, index in rows
    {
        if index >= 6
        {
            break
        }

        let y     = 18 + cast(f32, index) * 14
        let cells = Tokenize.split(row, "\t", removeEmpty: false)
        let color = index == 0 ? colors.text : colors.softText
        let count = Math.min(cells.count, 3)
        for cell, column in cells where column < count
        {
            if column == count - 1 and count > 1
            {
                sketch.writeEnd(166, y, cell, sketch.mono, color)
            }
            else
            {
                let x = column == 0 ? 14.0 : 50.0
                sketch.write(x, y, cell, sketch.mono, color, count > 1 and column == 0 ? 34 : 110)
            }
        }

        if index == 0
        {
            sketch.painter.fillRect(sketch.box(14, y + 6, 152, 1), sketch.ink(colors.fileKind_Code))
        }
    }

    sketch.datum(specimen.datum)
}

private func paintSlides(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    sketch.stack(sketch.box(26, 26, 120, 68), specimen.count, 5, -5)
    sketch.write(36, 40, specimen.title, sketch.title, colors.text, 100)
    sketch.painter.fillRect(sketch.box(36, 52, 16, 1.5), sketch.ink(colors.fileKind_Document))
    for i in 3
    {
        sketch.painter.fillRect(sketch.box(37, 61 + cast(f32, i) * 9, 3, 3), sketch.ink(colors.softText))
    }

    sketch.rules(44, 61.5, [70, 56, 80], 9)
    sketch.datum(specimen.datum, end: true)
}

private func paintDrawing(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    sketch.sheet(sketch.box(26, 16, 128, 88))
    let soft = sketch.ink(colors.softText)
    var box  = sketch.box(40, 32, 34, 22)
    sketch.painter.drawRoundRect(box, 2, 2, soft, 1.2)
    sketch.painter.drawCircle(sketch.x(128), sketch.y(44), 12 * sketch.scale, sketch.ink(colors.fileKind_Document), 1.3)
    let pill = sketch.box(74, 72, 34, 20)
    sketch.painter.drawRoundRect(pill, pill.height * 0.5, pill.height * 0.5, soft, 1.2)

    let joint = sketch.ink(colors.faintText)
    sketch.painter.drawLine(sketch.x(74), sketch.y(43), sketch.x(116), sketch.y(43), joint, 1)
    sketch.painter.drawLine(sketch.x(57), sketch.y(54), sketch.x(57), sketch.y(82), joint, 1)
    sketch.painter.drawLine(sketch.x(57), sketch.y(82), sketch.x(74), sketch.y(82), joint, 1)
    sketch.painter.drawLine(sketch.x(128), sketch.y(56), sketch.x(128), sketch.y(82), joint, 1)
    sketch.painter.drawLine(sketch.x(128), sketch.y(82), sketch.x(108), sketch.y(82), joint, 1)
    sketch.datum(specimen.datum, end: true)
}

private func paintCode(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let lines  = Tokenize.splitLines(specimen.text)
    let step   = Math.max(sketch.mono.height / sketch.scale + 3, 12)
    var y      = 16.0
    for line, index in lines
    {
        if y > SketchHeight - 10
        {
            break
        }

        sketch.writeEnd(20, y, Format.toString("%", index + 1), sketch.mono, colors.faintText)

        // The indentation is kept, at a fraction of its width, and a leading keyword takes the hue of code.
        var indent = 0_u64
        while indent < line.count and (line[indent] == ' ' or line[indent] == '\t')
        {
            indent += line[indent] == '\t' ? 4 : 1
        }

        let start = Math.min(indent, line.count)
        let x     = 28 + cast(f32, indent) * 3
        let word  = Sketch.keywordLength(line[start to], specimen.keywords)
        if word
        {
            let head = line[start until start + word]
            sketch.write(x, y, head, sketch.mono, colors.fileKind_Code, SketchWidth - 8 - x)
            let used = Painter.measureStringSnapped(head, sketch.mono, deviceScale: sketch.host.deviceScale()) / sketch.scale
            sketch.write(x + used, y, line[start + word to], sketch.mono, colors.softText, SketchWidth - 8 - x - used)
        }
        else
        {
            sketch.write(x, y, line[start to], sketch.mono, colors.softText, SketchWidth - 8 - x)
        }

        y += step
    }
}

private func paintMarkdown(sketch: *Sketch, specimen: *const Specimen)
{
    let colors   = sketch.colors
    var y        = 20.0
    var headings = 0_u64
    for line in Tokenize.splitLines(specimen.text)
    {
        if y > SketchHeight - 12
        {
            break
        }

        if line.count and line[0] == '#'
        {
            var at = 0_u64
            while at < line.count and (line[at] == '#' or line[at] == ' ')
            {
                at += 1
            }

            let first = headings == 0
            sketch.write(14, y, line[at to], first ? sketch.title : sketch.body, first ? colors.text : colors.softText, 152)
            headings += 1
            y        += first ? 20 : 15
        }
        else if line.count >= 2 and (line[0] == '-' or line[0] == '*') and line[1] == ' '
        {
            sketch.painter.fillRect(sketch.box(16, y - 1.5, 3, 3), sketch.ink(colors.fileKind_Code))
            sketch.rules(24, y - 1, [Math.min(cast(f32, line.count) * 3.0, 136)], 0)
            y += 9
        }
        else if line.count
        {
            sketch.rules(14, y - 1, [Math.min(cast(f32, line.count) * 3.0, 152)], 0)
            y += 8
        }
    }
}

private func paintWeb(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    var frame  = sketch.box(14, 10, 152, 94)
    frame.inflate(-0.5)
    sketch.painter.drawRoundRect(frame, 3, 3, sketch.ink(colors.line), 1)
    sketch.painter.fillRoundRect(sketch.box(14, 10, 152, 15), 3, 3, 0, 0, sketch.ink(colors.surface))
    sketch.write(22, 17.5, specimen.title, sketch.body, colors.softText, 136)
    if specimen.byline.count
    {
        sketch.write(24, 36, specimen.byline, sketch.title, colors.text, 132)
    }
    else
    {
        sketch.painter.fillRect(sketch.box(24, 33, 60, 5), sketch.ink(colors.fileTile_SpecimenRule))
    }

    sketch.rules(24, 50, [76, 70, 76, 50], 7)
    sketch.painter.fillRoundRect(sketch.box(108, 50, 48, 32), 2, 2, sketch.ink(colors.surface))
    sketch.rules(24, 88, [132, 110], 7)
}

private func paintNotebook(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    for cell in 2
    {
        let top    = cell == 0 ? 12.0 : 40.0
        let height = cell == 0 ? 22.0 : 15.0
        sketch.write(10, top + 6, Format.toString("[%]", cell + 1), sketch.mono, colors.faintText, 20)
        sketch.painter.fillRoundRect(sketch.box(30, top, 136, height), 2, 2, sketch.ink(colors.surface))
        let rows = cell == 0 ? 2 : 1
        for row in rows
        {
            sketch.painter.fillRect(sketch.box(36, top + 5 + cast(f32, row) * 7, row == 0 ? 60.0 : 90.0, 2), sketch.ink(colors.fileKind_Code))
        }
    }

    // An output in the shape of a chart.
    for bar, i in [18.0, 30, 24, 40, 34, 46, 28]
    {
        sketch.painter.fillRect(sketch.box(36 + cast(f32, i) * 12, 106 - bar, 8, bar), sketch.ink(colors.fileKind_Code.withAlphaF32(0.7)))
    }

    sketch.painter.fillRect(sketch.box(30, 106, 136, 1), sketch.ink(colors.fileTile_SpecimenRule))
    sketch.datum(specimen.datum, end: true)
}

private func paintCaptions(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    let screen = sketch.fit(16.0 / 9, 90, 57, 152, 86)
    var edge   = screen
    edge.inflate(-0.5)
    sketch.painter.fillRoundRect(screen, 3, 3, sketch.ink(colors.surface))
    sketch.painter.drawRoundRect(edge, 3, 3, sketch.ink(colors.line), 1)
    sketch.write(22, 22, specimen.byline, sketch.mono, colors.faintText, 120)

    // The caption keeps its own lines, centred at the foot of the screen like the film shows it.
    let lines = Tokenize.splitLines(specimen.text)
    let shown = Math.min(lines.count, 2)
    for line, index in lines where index < shown
    {
        sketch.writeCentered(86 - cast(f32, shown - 1 - index) * 14, line, sketch.body, colors.text)
    }

    sketch.datum(specimen.datum, end: true)
}

private func paintArchive(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    var y      = 18.0
    for name in Tokenize.splitLines(specimen.text)
    {
        if y > 96
        {
            break
        }

        let folder = name.count and name[name.count - 1] == '/'
        if folder
        {
            sketch.painter.fillRoundRect(sketch.box(16, y - 4, 11, 8), 1, 1, sketch.ink(colors.fileKind_Archive))
        }
        else
        {
            var mark = sketch.box(18, y - 4.5, 7, 9)
            mark.inflate(-0.5)
            sketch.painter.drawRect(mark, sketch.ink(colors.faintText), 1)
        }

        sketch.write(34, y, name, sketch.mono, folder ? colors.text : colors.softText, 132)
        y += 16
    }

    sketch.write(34, y, specimen.datum, sketch.mono, colors.faintText, 132)
}

private func paintBytes(sketch: *Sketch, specimen: *const Specimen)
{
    let colors = sketch.colors
    var y      = 16.0
    for line, index in Tokenize.splitLines(specimen.text)
    {
        if y > 90
        {
            break
        }

        let marked = index == 0 ? Math.min(specimen.marked, line.count) : 0
        if marked
        {
            sketch.write(10, y, line[until marked], sketch.mono, colors.text, 160)
            let used = Painter.measureStringSnapped(line[until marked], sketch.mono, deviceScale: sketch.host.deviceScale()) / sketch.scale
            sketch.write(10 + used, y, line[marked to], sketch.mono, colors.softText, 160 - used)
        }
        else
        {
            sketch.write(10, y, line, sketch.mono, colors.softText, 160)
        }

        y += 13
    }

    sketch.datum(specimen.datum)
}
