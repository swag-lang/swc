#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Both independent Flate streams and mixed content streams form one program. A number at
// the end of one stream is separated from the first number of the next by whitespace.
#test
{
    const Parts: [3] string = ["q 1 0 0 rg 10 20", "30 40 re f Q q 0 0 1 rg 100", "20 30 40 re f Q"]
    for mixed in [false, true]
    {
        var input: Array!{u8}
        input.add(cast([..] const u8, "%PDF-1.7\n"))
        addObject(ref input, 1, "<< /Type /Catalog /Pages 2 0 R >>")
        addObject(ref input, 2, "<< /Type /Pages /Count 1 /Kids [3 0 R] >>")
        addObject(ref input, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents [4 0 R 5 0 R 6 0 R] >>")

        var zlib: Compress.ZLib
        var raw:  Array!{u8}
        for part, index in Parts
        {
            // Pad the stored blocks so the all-Flate case is large enough for parallel decoding.
            raw.resize(mixed ? 0 : 64 * 1024)
            raw.fill(cast(u8, ' '))
            raw.add(cast([..] const u8, part))
            let id = cast(u32, index + 4)
            if mixed and index == 1
            {
                addStreamObject(ref input, id, "", raw.toSlice())
            }
            else
            {
                let bytes = expect zlib.compress(raw.toSlice(), .NoCompression)
                addStreamObject(ref input, id, "/Filter /FlateDecode", bytes.toSlice())
            }
        }

        input.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))
        let document = expect Document.decode(input.toSlice())
        let items    = document.pages[0].items
        Swag.require(items.count == 2)
        Swag.require(items[0].paintBounds() == {10, 40, 30, 40})
        Swag.require(items[0].fillColor.argb == Argb.Red)
        Swag.require(items[1].paintBounds() == {100, 40, 30, 40})
        Swag.require(items[1].fillColor.argb == Argb.Blue)
    }
}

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
    let jpeg  = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
    let input = imageStreamFixture(jpeg.toSlice())
    let name  = Format.toString("pdf-streams-%{X016}.pdf", Guid64.random())
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), name.toString())
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, input.toSlice())

    let cancel = func(_: u64, _: u64)->bool => false
    var cancellation: Swag.Error
    discard catch Reader.open(path, snapshotProgress: cancel) into cancellation
    Swag.require(cancellation.value() is File.SnapshotCopyCancelledError)

    var copied: u64
    let size    = input.count
    let observe = func|ref copied, size|(completed, total: u64)->bool
    {
        Swag.require(total == size)
        copied = completed
        return true
    }

    var reader = expect Reader.open(path, snapshotProgress: observe)
    Swag.require(copied == size)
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
    let jpeg     = expect File.readAllBytes(guiTestFixturePath("pdf-device-gray.jpg"))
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
