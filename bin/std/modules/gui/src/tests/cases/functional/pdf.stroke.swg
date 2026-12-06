#global if #command == Swag.CompilerCommand.Test

using Core, Core.Math, Pixel, Pdf

private func strokedPath(y: f32)->LinePathList
{
    var result: #returntype
    let line = result.newPath()
    line.start(20, y)
    line.lineTo(80, y)
    return result
}

// Stroke geometry survives decode, editing, encode, decode, and rasterization.
#test
{
    let content  = "2 J 1 j 7 M [10 5 3] 2 d 8 w 20 35 m 80 35 l S"
    var document = expect Document.decode(singlePagePdf("", cast([..] const u8, content), "", "[0 0 100 50]").toSlice())
    let decoded  = onlyItem(document.pages[0], .Path)
    let style    = decoded.pathStrokeStyle()
    Swag.require(style.cap == .Square and style.join == .Round and style.miterLimit == 7)
    Swag.require(style.dashPattern.count == 6 and style.dashPattern[0] == 10 and style.dashPattern[3] == 10)
    Swag.require(style.dashPhase == 2)

    var editedStyle = PathStrokeStyle{cap: .Butt, join: .Bevel, miterLimit: 4}
    editedStyle.dashPattern.add(10)
    editedStyle.dashPattern.add(10)
    document.editPage(0).setPathStrokeStyle(0, editedStyle)
    let bytes   = expect document.encode()
    let encoded = cast(string, bytes.toSlice())
    Swag.require(Utf8.indexOf(encoded, "0 J\n2 j\n4 M\n[10 10] 0 d") != Swag.U64.Max)
    var roundTrip = expect Document.decode(bytes.toSlice())
    let final     = onlyItem(roundTrip.pages[0], .Path).pathStrokeStyle()
    Swag.require(final.cap == .Butt and final.join == .Bevel and final.miterLimit == 4)
    Swag.require(final.dashPattern.count == 2 and final.dashPattern[0] == 10 and final.dashPattern[1] == 10)

    let image = expect roundTrip.editPage(0).render({background: Color.fromArgb(Argb.White)})
    Swag.require(image.pixelColor(25, 15).r < 32)
    Swag.require(image.pixelColor(35, 15).r > 223)
    Swag.require(image.pixelColor(45, 15).r < 32)
}

// Writer reuse follows changes to stroke color, width and patterns across other item types.
#test
{
    var style = PathStrokeStyle{cap: .Round, join: .Bevel, miterLimit: 7, dashPhase: 1}
    style.dashPattern.add(6)
    style.dashPattern.add(4)
    var changed = style
    changed.dashPattern[1] = 9

    let red  = Color.fromRgb(255, 0, 0)
    let blue = Color.fromRgb(0, 0, 255)
    var page = Page.create(100, 75)
    page.addPath(strokedPath(15), fill: false, stroke: true, strokeColor: red, strokeWidth: 3, strokeStyle: style)
    page.addText("Between", 10, 5, 8)
    page.addImage(Image.create(1, 1, .Gray8, [128_u8]), 22, 24, 5, 5)
    page.addPath(strokedPath(35), fill: false, stroke: true, strokeColor: red, strokeWidth: 3, strokeStyle: style)
    page.addPath(strokedPath(50), fill: false, stroke: true, strokeColor: blue, strokeWidth: 5, strokeStyle: style)
    page.addPath(strokedPath(65), fill: false, stroke: true, strokeColor: blue, strokeWidth: 5, strokeStyle: changed)
    var document = Document.create()
    document.addPage(#move page)

    let encoded = expect document.encode()
    let decoded = expect Document.decode(encoded.toSlice())
    let items   = decoded.pages[0].items.toSlice()
    Swag.require(items.count == 6 and items[1].kind == .Text and items[2].kind == .Image)
    for index in [0_u64, 3, 4, 5]
    {
        let item = ref items[index]
        Swag.require(item.kind == .Path and item.hasStroke)
        Swag.require(item.strokeWidth == (index < 4 ? 3 : 5))
        Swag.require(item.strokeColor == (index < 4 ? red : blue))
        let actual = item.pathStrokeStyle()
        Swag.require(actual.cap == .Round and actual.join == .Bevel and actual.miterLimit == 7)
        Swag.require(actual.dashPhase == 1 and actual.dashPattern.count == 2)
        Swag.require(actual.dashPattern[0] == 6 and actual.dashPattern[1] == (index == 5 ? 9 : 4))
    }
}

// The graphics-state stack restores the complete stroke style, including its owned dash array.
#test
{
    let content  = "2 J [8 4] -3 d q 1 J [2 2] 0 d 4 w 20 35 m 80 35 l S Q 4 w 20 15 m 80 15 l S"
    let document = expect Document.decode(singlePagePdf("", cast([..] const u8, content), "", "[0 0 100 50]").toSlice())
    Swag.require(document.pages[0].items.count == 2)

    let nested   = document.pages[0].items[0].pathStrokeStyle()
    let restored = document.pages[0].items[1].pathStrokeStyle()
    Swag.require(nested.cap == .Round and nested.dashPattern[0] == 2 and nested.dashPhase == 0)
    Swag.require(restored.cap == .Square and restored.dashPattern[0] == 8 and restored.dashPhase == -3)
}

// The default PDF cap is flat; square caps extend by half the stroke width.
#test
{
    var document = Document.create()
    var page     = Page.create(100, 50)
    page.addPath(strokedPath(15), fill: false, stroke: true, strokeWidth: 10)
    page.addPath(strokedPath(35), fill: false, stroke: true, strokeWidth: 10, strokeStyle: {cap: .Square})
    document.addPage(#move page)

    let image = expect document.editPage(0).render({background: Color.fromArgb(Argb.White)})
    Swag.require(image.pixelColor(16, 15).r > 223)
    Swag.require(image.pixelColor(16, 35).r < 32)
}

// A zero-width PDF stroke remains visible as a one-device-pixel hairline.
#test
{
    var document = Document.create()
    var page     = Page.create(100, 50)
    page.addPath(strokedPath(25), fill: false, stroke: true, strokeWidth: 0)
    document.addPage(#move page)

    let image       = expect document.editPage(0).render({scale: 2, background: Color.fromArgb(Argb.White)})
    var hasHairline = false
    for y in 48 to 52
    {
        if image.pixelColor(100, y).r < 250
        {
            hasHairline = true
            break
        }
    }

    Swag.require(hasHairline)
}

// Malformed stroke parameters stop decoding instead of leaking impossible geometry to Pixel.
#test
{
    const Invalid: [4] string = ["0.5 J", "0 M", "[-1 2] 0 d", "-1 w"]
    for content in Invalid
    {
        let bytes = singlePagePdf("", cast([..] const u8, content), "")
        var strokeErrorOutcome: Swag.Error
        discard catch Document.decode(bytes.toSlice()) into strokeErrorOutcome
        let strokeError = strokeErrorOutcome.value()
        Swag.require(strokeError != null)
    }
}

// A partial final repeat leaves the earlier dash lengths and phase in page units.
#test
{
    let content  = "0 J 4 w [10 6] 0 d 10 20 m 83 20 l S"
    var document = expect Document.decode(singlePagePdf("", cast([..] const u8, content), "", "[0 0 100 50]").toSlice())
    let image    = expect document.editPage(0).render({scale: 2, background: Color.fromArgb(Argb.White)})
    Swag.require(image.pixelColor(32, 60).r < 32)
    Swag.require(image.pixelColor(44, 60).r > 223)
    Swag.require(image.pixelColor(54, 60).r < 32)
    Swag.require(image.pixelColor(78, 60).r > 223)
    Swag.require(image.pixelColor(86, 60).r < 32)
}

// A saved path keeps even-odd fill, including the closing edge of a stroked `b*` path.
#test
{
    let content  = """
        1 0 0 rg 0 0 0 RG 2 w
        10 20 40 40 re 20 30 20 20 re f*
        70 20 40 40 re 80 30 20 20 re B*
        130 20 40 40 re 140 30 m 160 30 l 160 50 l 140 50 l b*
        """
    let source   = singlePagePdf("", cast([..] const u8, content), "")
    let document = expect Document.decode(source.toSlice())
    var page     = document.pages[0]
    let image    = expect page.render()

    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    var decoded  = reopened.pages[0]
    Swag.require(decoded.items.count == 3)
    for item in decoded.items
    {
        Swag.require(item.pathUsesEvenOddFill())
    }

    let paths = (unwrap decoded.items[2].pathValue()).toSlice()
    Swag.require(paths.count == 2 and paths[1].isClosed)
    let raster = expect decoded.render()
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == Hash.Crc32.compute(raster.pixels.toSlice()))
    for x in [30_s32, 90, 150]
    {
        Swag.require(raster.pixelColor(x, 60).argb == Argb.White)
    }

    Swag.require(raster.pixelColor(140, 60).argb == Argb.Black)
}

// A fixed open dash pattern caps painted runs at partial endpoints and leaves gaps blank.
#test
{
    const Scale = 4
    let content  = """
        1 J 6 w [4 8] 5 d 10 115 m 40 115 l S
        2 J 6 w [7 5] -4 d 10 85 m 47 85 l S
        """
    let source   = singlePagePdf("", cast([..] const u8, content), "", "[0 0 180 160]")
    let document = expect Document.decode(source.toSlice())
    var page     = document.pages[0]
    let image    = expect page.render({scale: Scale})
    for x in [10_s32, 40]
    {
        Swag.require(image.pixelColor(x * Scale, 45 * Scale).r == 255)
    }

    for x in [17_s32, 29]
    {
        Swag.require(image.pixelColor(x * Scale, 45 * Scale).r < 32)
    }

    Swag.require(image.pixelColor(10 * Scale, 75 * Scale).r == 255)
    Swag.require(image.pixelColor(47 * Scale, 75 * Scale).r < 32)
    Swag.require(image.pixelColor(50 * Scale, 75 * Scale).r == 255)
}
