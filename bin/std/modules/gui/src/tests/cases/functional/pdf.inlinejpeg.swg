#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func addInlineJpeg(content: *Array!{u8}, position: s32, jpeg: [..] const u8, decode = "")
{
    let prefix = Format.toString("q 12 0 0 12 % 0 cm BI /W 2 /H 1 /CS /DeviceRGB /BPC 8 /F /DCT /L % % ID ", position, jpeg.count, decode)
    content.add(cast([..] const u8, prefix.toString()))
    content.add(jpeg)
    content.add(cast([..] const u8, " EI Q\n"))
}

// Inline JPEGs with equal dictionaries and bytes share pixels while each keeps its placement.
#test
{
    let image = Image.create(2, 1, .RGB8, [30_u8, 62, 90, 130, 170, 210])
    let jpeg  = (expect image.encode(".jpg")).toArray()
    var content: Array!{u8}
    addInlineJpeg(ref content, 0, jpeg.toSlice())
    content.add(cast([..] const u8, "q 12 0 0 12 12 0 cm BI /W 1 /H 1 /CS /G /BPC 8 ID X EI Q\n"))
    addInlineJpeg(ref content, 24, jpeg.toSlice())
    addInlineJpeg(ref content, 36, jpeg.toSlice(), "/D [1 0 1 0 1 0]")
    addInlineJpeg(ref content, 48, jpeg.toSlice(), "/D [1 0 1 0 1 0]")

    let source   = singlePagePdf("", content.toSlice(), [])
    let document = expect Document.decode(source.toSlice())
    let items    = document.pages[0].items.toSlice()
    Swag.require(items.count == 5)
    let plain    = unwrap items[0].imageValue()
    let reversed = unwrap items[3].imageValue()
    Swag.require(items[2].imageValue() == plain)
    Swag.require(items[4].imageValue() == reversed)
    Swag.require(items[2].itemTransform().tx == 24)
    Swag.require(items[4].itemTransform().tx == 48)
    for x in 2
    {
        let sample = plain.pixelColor(x, 0)
        Swag.require(reversed.pixelColor(x, 0) == Color.fromRgb(255 - sample.r, 255 - sample.g, 255 - sample.b))
    }
}
