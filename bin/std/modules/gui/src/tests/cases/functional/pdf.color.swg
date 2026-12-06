#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Paints one filled rectangle per content fragment and returns the color each one carries.
private func filledColors(resources: string, content: string, extra: [..] const u8)->Array!{Color}
{
    var result: #returntype
    let document = expect Document.decode(singlePagePdf(resources, cast([..] const u8, content), extra).toSlice())
    for item in document.pages[0].items where item.kind == .Path
    {
        result.add(item.itemFillColor())
    }

    return result
}

// The device color operators set the fill and the stroke independently.
#test
{
    let content = "0.5 g 0 0 5 5 re f 1 0 0 rg 0 0 5 5 re f 0 1 1 0 k 0 0 5 5 re f"
    let colors  = filledColors("", content, "")
    Swag.require(colors.count == 3)
    Swag.require(colors[0].r == 128 and colors[0].g == 128 and colors[0].b == 128)
    Swag.require(colors[1].r == 255 and colors[1].g == 0 and colors[1].b == 0)
    Swag.require(colors[2].r == 255 and colors[2].g == 0 and colors[2].b == 0)
}

// `cs` and `scn` name a space from the page resources, then give it its components.
#test
{
    var extra: Array!{u8}
    addObject(ref extra, 5, "<< /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] /C1 [0 1 1 0] /N 1 >>")

    let resources = "/ColorSpace << /CsGray /DeviceGray /CsCmyk /DeviceCMYK /CsSpot [/Separation /Spot /DeviceCMYK 5 0 R] >>"
    let content = #raw """
/CsGray cs 0.25 scn 0 0 5 5 re f
/CsCmyk cs 0 0 0 1 scn 0 0 5 5 re f
/CsSpot cs 0.25 scn 0 0 5 5 re f
"""

    let colors = filledColors(resources, content, extra.toSlice())
    Swag.require(colors.count == 3)
    Swag.require(colors[0].r == 64 and colors[0].g == 64)
    Swag.require(colors[1].r == 0 and colors[1].g == 0 and colors[1].b == 0)

    // Without evaluating the tint transform, a spot color reads as the gray its tint darkens to.
    Swag.require(colors[2].r == 191 and colors[2].g == 191 and colors[2].b == 191)
}

// Selecting a space resets the current color to the black that space defines.
#test
{
    let content = "1 0 0 rg /DeviceCMYK cs 0 0 5 5 re f"
    let colors  = filledColors("", content, "")
    Swag.require(colors.count == 1)
    Swag.require(colors[0].r == 0 and colors[0].g == 0 and colors[0].b == 0)
}

// An indexed space addresses its palette through `scn` as well.
#test
{
    let resources = "/ColorSpace << /CsIndexed [/Indexed /DeviceRGB 2 <FF0000 00FF00 0000FF>] >>"
    let content   = "/CsIndexed cs 2 scn 0 0 5 5 re f 1 scn 0 0 5 5 re f"
    let colors    = filledColors(resources, content, "")
    Swag.require(colors.count == 2)
    Swag.require(colors[0].b == 255 and colors[0].r == 0)
    Swag.require(colors[1].g == 255 and colors[1].r == 0)
}

// A space that cannot be reduced to a color — an unknown name, or a pattern — leaves the
// page decodable, and the marks filled with it paint nothing rather than a color the stream
// never named. A gradient-filled chart region must not become an opaque black rectangle.
#test
{
    Swag.require(filledColors("", "/Missing cs 0 0 5 5 re f", "").isEmpty())
    Swag.require(filledColors("", "/Pattern cs /P0 scn 0 0 5 5 re f", "").isEmpty())
}

// A stroke whose own space is sound survives the loss of the fill beside it.
#test
{
    let document = expect Document.decode(singlePagePdf("", cast([..] const u8, "/Pattern cs 1 0 0 RG 0 0 5 5 re B"), "").toSlice())
    let item     = onlyItem(document.pages[0], .Path)
    Swag.require(not item.hasFill)
    Swag.require(item.pathStrokeWidth() == 1)
    Swag.require(item.itemStrokeColor().r == 255)
}

// Selecting a real space again ends the unsupported state.
#test
{
    let colors = filledColors("", "/Pattern cs 0 0 5 5 re f /DeviceRGB cs 0 1 0 scn 0 0 5 5 re f", "")
    Swag.require(colors.count == 1)
    Swag.require(colors[0].g == 255 and colors[0].r == 0)
}

// `gs` carries the line width an ExtGState sets.
#test
{
    var extra: Array!{u8}
    addObject(ref extra, 5, "<< /Type /ExtGState /LW 7 >>")

    let content  = "/GS0 gs 0 0 5 5 re S"
    let document = expect Document.decode(singlePagePdf("/ExtGState << /GS0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let item     = onlyItem(document.pages[0], .Path)
    Swag.require(item.pathStrokeWidth() == 7)
}
