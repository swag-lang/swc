// The scrolling sheet the inspector reports a whole theme structure in.
//
// Every row is built from reflection over `ThemeColors` or `ThemeMetrics`, so a value
// added to either struct appears here without this file being touched. That is the
// point: a sheet listing a hand-written set of names would be wrong the first time
// somebody adds a color, which is exactly when a reader most needs it.

using Core, Gui, Pixel

// What one sheet reports.
enum SheetKind
{
    Colors       // Every color of the active palette, over the grounds it is drawn on.
    Palettes     // Every color of Encre, Papier and the sheet-written example, side by side.
    Metrics      // Every measurement of the active theme.
}

const RowHeight    = 22.0
const GroupHeight  = 36.0
const SheetPadding = 10.0
const NameWidth    = 300.0
const SwatchWidth  = 128.0
const SwatchGap    = 10.0
const HexWidth     = 108.0
const SwatchInset  = 3.0

// One line of a sheet: either the head of a family, or one value of it.
struct SheetRow
{
    group: bool     // Whether the row opens a family instead of carrying a value.

    name: String     // Reflected field name, or the family name on a group row.
    text: String     // The value as text: the hexadecimal color, or the measurement.

    colors: [ThemeVariantCount] Color     // One color per variant; only the first is filled outside the palette sheet.
}

// The content of the sheet, painted directly rather than built out of widgets.
//
// Three hundred and thirty colors is three hundred and thirty windows, each with a style,
// a layout entry and an event path, to show what a few rectangles and a string say.
struct SheetView
{
    using wnd: Wnd

    late host: *SheetWnd

    kind:   SheetKind
    filter: String
    rows:   Array!{SheetRow}

    // Ground each palette column is drawn over, so a swatch is judged against the surface
    // its own theme would put it on. Cached with the rows: building a palette is cheap,
    // building one per swatch per frame is not.
    grounds: [ThemeVariantCount] Color

    fontName: maybe *Font     // Face the names are listed in.
    fontMono: maybe *Font     // Face the values are listed in, so digits line up.
    fontHead: maybe *Font     // Face a family head is set in.
}

impl SheetView
{
    // Rebuilds the rows and repaints. Cheap enough to run on every keystroke of the filter.
    mtd rebuild()
    {
        .rows.clear()

        switch #complete .kind
        {
        case .Colors:   .buildColors()
        case .Palettes: .buildPalettes()
        case .Metrics:  .buildMetrics()
        }

        var height = 2 * SheetPadding
        for ref row in .rows
        {
            height += row.group ? GroupHeight : RowHeight
        }

        .host.setScrollSize(0, height)
        .invalidate()
    }

    mtd setKind(kind: SheetKind)
    {
        .kind = kind
        .host.setScrollPos(0, 0)
        .rebuild()
    }

    mtd setFilter(filter: string)
    {
        .filter = String.toLower(filter)
        .host.setScrollPos(0, 0)
        .rebuild()
    }

    // Whether `name` survives the filter, which matches anywhere in the name and ignores case.
    mtd const keeps(name: string)->bool
    {
        if .filter.isEmpty()
        {
            return true
        }

        return String.toLower(name).contains(.filter.toString())
    }

    // The family a reflected name belongs to: everything before the underscore, or the
    // shared roots that carry no prefix at all.
    func familyOf(name: string)->string
    {
        var length = 0_u64
        while length < name.count and name[length] != '_'
        {
            length += 1
        }

        if length == name.count
        {
            return "shared"
        }

        return Swag.makeString(name.buffer, length)
    }

    // Adds the head of a family when the previous row belonged to another one.
    mtd openFamily(family: string)
    {
        if .rows.count and .rows.back().group and .rows.back().name == family
        {
            return
        }

        if .rows.count and not .rows.back().group and familyOf(.rows.back().name.toString()) == family
        {
            return
        }

        with var row: SheetRow
        {
            .group = true
            .name  = family
        }

        .rows.add(row)
    }

    private mtd buildColors()
    {
        let colors = ref app.theme.colors
        let type   = assume cast(*const Swag.TypeInfoStruct, #typeof(ThemeColors))

        for field in type.fields
        {
            let name = unwrap field.name()
            if not .keeps(name)
            {
                continue
            }

            .openFamily(familyOf(name))

            let value = deref cast(*const Color, (cast([*] u8, colors) + field.offset))

            with var row: SheetRow
            {
                .name      = name
                .text      = Format.toString("%{X8}", value.argb)
                .colors[0] = value
            }

            .rows.add(row)
        }
    }

    private mtd buildPalettes()
    {
        var palettes: [ThemeVariantCount] ThemeColors
        for i in ThemeVariantCount
        {
            palettes[i] = variantColors(ThemeVariantValues[i])
            .grounds[i] = palettes[i].ground
        }

        let type = assume cast(*const Swag.TypeInfoStruct, #typeof(ThemeColors))
        for field in type.fields
        {
            let name = unwrap field.name()
            if not .keeps(name)
            {
                continue
            }

            var row: SheetRow
            row.name = name
            for i in ThemeVariantCount
            {
                row.colors[i] = deref cast(*const Color, (cast([*] u8, ref palettes[i]) + field.offset))
            }

            .openFamily(familyOf(name))
            .rows.add(row)
        }
    }

    private mtd buildMetrics()
    {
        let metrics = ref app.theme.metrics
        let type    = assume cast(*const Swag.TypeInfoStruct, #typeof(ThemeMetrics))

        for field in type.fields
        {
            let name = unwrap field.name()
            if not .keeps(name)
            {
                continue
            }

            .openFamily(familyOf(name))

            let raw = cast([*] u8, metrics) + field.offset

            with var row: SheetRow
            {
                .name = name
                if field.pointedType() == #typeof(f32)
                {
                    .text = Format.toString("%{g6}", deref cast(*const f32, raw))
                }
                else if field.pointedType() == #typeof(u32)
                {
                    .text = Format.toString("%", deref cast(*const u32, raw))
                }
                else
                {
                    let vec = deref cast(*const Math.Vector4, raw)
                    .text = Format.toString("%{g6} %{g6} %{g6} %{g6}", vec.x, vec.y, vec.z, vec.w)
                }
            }

            .rows.add(row)
        }
    }

    // Resolves the three faces the sheet is set in, once per theme.
    private mtd ensureFonts()
    {
        .fontName = app.theme.createDefaultFont(13)
        .fontMono = app.theme.createDefaultFontFs(13)
        .fontHead = app.theme.createDefaultFont(15, .Bold)
    }

    // Draws `text` left-aligned inside `rect`, on the vertical center of the row.
    func drawCell(painter: *Painter, rect: Math.Rectangle, text: string, font: *Font, color: Color)
    {
        let ms = Painter.measureString(text, font)
        painter.drawString(rect.x, rect.vertCenter() - (ms.height * 0.5) - (font.ascent - ms.ascent), text, font, color)
    }

    // Draws one color over `ground`, and over a checkerboard when it is not opaque.
    //
    // A translucent color painted on one ground only reports the blend, not the value:
    // the checkerboard is what tells a reader that `0x5FFFFFFF` is a veil and not a gray.
    mtd drawSwatch(painter: *Painter, rect: Math.Rectangle, color: Color, ground: Color)
    {
        painter.fillRect(rect, ground)
        if not color.isOpaque()
        {
            var checker = rect
            checker.width *= 0.5
            painter.fillRect(checker, Argb.LightGray)
            painter.fillRect(checker, Brush.createHatch(.CheckBoard, Argb.DarkGray))
        }

        painter.fillRect(rect, color)
        painter.drawRect(rect, app.theme.colors.line, 1)
    }
}

impl IWnd for SheetView
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        .ensureFonts()

        let painter = evt.paintContext.painter
        let colors  = ref app.theme.colors
        let client  = .paddedClientRect()
        let width   = Math.max(client.width - 2 * SheetPadding, 1.0)
        let top     = .scrollPos.y + client.y
        let bottom  = .scrollPos.y + client.bottom()

        var y = client.y + SheetPadding
        for ref row in .rows
        {
            if y >= bottom
            {
                break
            }

            let height = row.group ? GroupHeight : RowHeight
            let rect   = Math.Rectangle{client.x + SheetPadding, y, width, height}
            y += height
            if y <= top
            {
                continue
            }

            if row.group
            {
                let head = Math.Rectangle{rect.x, rect.y + 12, rect.width, rect.height - 12}
                drawCell(painter, head, row.name.toString(), unwrap .fontHead, colors.label_Text)

                // The palette sheet repeats its column captions on every family head: with
                // three hundred rows scrolling under a single caption row, a reader four
                // screens down has no way to tell which column is which.
                if .kind == .Palettes
                {
                    var captionX = rect.x + NameWidth
                    for i in ThemeVariantCount
                    {
                        drawCell(painter,
                                 Math.Rectangle{captionX + 2, head.y, SwatchWidth, head.height},
                                 variantName(ThemeVariantValues[i]),
                                 unwrap .fontName,
                                 colors.label_TextFaint)
                        captionX += SwatchWidth + SwatchGap
                    }
                }

                painter.drawLine(rect.x, rect.bottom() - 3, rect.right(), rect.bottom() - 3, colors.listItem_Line)
                continue
            }

            drawCell(painter, Math.Rectangle{rect.x, rect.y, NameWidth, height}, row.name.toString(), unwrap .fontName, colors.label_Text)

            var x = rect.x + NameWidth
            switch #complete .kind
            {
            case .Colors:
                let swatch = Math.Rectangle{x, rect.y + SwatchInset, SwatchWidth, height - 2 * SwatchInset}
                .drawSwatch(painter, swatch, row.colors[0], colors.ground)
                .drawSwatch(painter, Math.Rectangle{swatch.x + SwatchWidth + SwatchGap, swatch.y, SwatchWidth, swatch.height}, row.colors[0], colors.view_Bk)
                x += 2 * SwatchWidth + 2 * SwatchGap
                drawCell(painter, Math.Rectangle{x, rect.y, HexWidth, height}, row.text.toString(), unwrap .fontMono, colors.label_TextLight)

            case .Palettes:
                for i in ThemeVariantCount
                {
                    let swatch = Math.Rectangle{x, rect.y + SwatchInset, SwatchWidth, height - 2 * SwatchInset}
                    .drawSwatch(painter, swatch, row.colors[i], .grounds[i])
                    x += SwatchWidth + SwatchGap
                }

            case .Metrics:
                drawCell(painter, Math.Rectangle{x, rect.y, HexWidth, height}, row.text.toString(), unwrap .fontMono, colors.label_TextLight)
            }
        }
    }
}

// Scrolling host of the sheet, and the only window the page layout has to place.
struct SheetWnd
{
    using scrollWnd: ScrollWnd

    late view: *SheetView
}

impl SheetWnd
{
    func create(parent: *Wnd)->*SheetWnd
    {
        with let result = Wnd.create!{SheetWnd}(parent, {})
        {
            .setFrameForm(.Square)
            .setFrameFlags(.Borders)
            .view      = .createView!{SheetView}()
            .view.host = result
            .view.rebuild()
        }

        return result
    }
}

impl IWnd for SheetWnd
{
    // A palette switch changes every swatch and every hexadecimal string on the sheet.
    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged and (.view != null)
        {
            .view.rebuild()
        }
    }
}
