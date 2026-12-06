#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func imageStreamFixture(jpeg: [..] const u8)->Array!{u8}
{
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /Width 48 /Height 32 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /DCTDecode", jpeg)
    var content: Array!{u8}
    content.add(cast([..] const u8, "q 48 0 0 32 0 0 cm /Gray Do Q q 2 0 0 1 50 0 cm BI /W 2 /H 1 /CS /RGB /BPC 8 ID "))
    content.add([255_u8, 0, 0, 0, 0, 255])
    content.add(cast([..] const u8, " EI Q"))
    return singlePagePdf("/XObject << /Gray 5 0 R >>", content.toSlice(), objects.toSlice())
}

// A reader's persistent and inline streams still come from the snapshot after replacement.
#test
{
    let jpeg  = expect File.readAllBytes(guiTestDataPath("pdf-device-gray.jpg"))
    let input = imageStreamFixture(jpeg.toSlice())
    let name  = Format.toString("pdf-streams-%{X016}.pdf", Guid64.random())
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), name.toString())
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, input.toSlice())
    var reader = expect Reader.open(path)
    expect File.writeAllBytes(path, cast([..] const u8, "replaced"))

    for 2
    {
        let page = expect reader.loadPage(0)
        Swag.require(page.items.count == 2)
        let photo  = unwrap page.items[0].imageValue()
        let inline = unwrap page.items[1].imageValue()
        Swag.require(photo.width == 48 and photo.height == 32)
        Swag.require(inline.pixelColor(0, 0) == Color.fromRgb(255, 0, 0))
        Swag.require(inline.pixelColor(1, 0) == Color.fromRgb(0, 0, 255))
    }
}

// The editable document owns every retained image stream after the caller reuses its buffer.
#test
{
    let jpeg     = expect File.readAllBytes(guiTestDataPath("pdf-device-gray.jpg"))
    var input    = imageStreamFixture(jpeg.toSlice())
    let document = expect Document.decode(input.toSlice())
    input.fill(0)
    let saved    = expect document.encode()
    let reopened = expect Document.decode(saved.toSlice())
    let items    = reopened.pages[0].items
    Swag.require(items.count == 2)
    Swag.require(Slice.equals(items[0].image.encoded().bytes.toSlice(), jpeg.toSlice()))
    let inline = unwrap items[1].imageValue()
    Swag.require(inline.pixelColor(0, 0) == Color.fromRgb(255, 0, 0))
    Swag.require(inline.pixelColor(1, 0) == Color.fromRgb(0, 0, 255))
}
