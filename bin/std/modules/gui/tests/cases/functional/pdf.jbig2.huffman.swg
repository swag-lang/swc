using Core, Core.Errors, Pixel, Pdf

// Poppler's pdfimages decodes this original scanned page to a 37 × 20 binary image. It uses
// one raw shared dictionary, one MMR local dictionary, and both dictionaries in the text region.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("jbig2-huffman-dictionaries.pdf"))
    let page   = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.omissions.isEmpty())
    let image = unwrap onlyItem(ref page, .Image).imageValue()
    Swag.require(image.pixelFormat == .Gray8 and image.width == 37 and image.height == 20)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x0715E831)
    Swag.require(image.pixelColor(3, 5).argb == Argb.White)
    Swag.require(image.pixelColor(4, 5).argb == Argb.Black)
    Swag.require(image.pixelColor(29, 17).argb == Argb.Black)
}

// Three one-bit codes do not fit. A damaged text table leaves the adjacent PDF marks visible.
#test
{
    const Page    = "AAAAATABAQAAABMAAAAlAAAAFAAAAAAAAAAAAAAAAAAAAgABAQAAACgAAQAAAAIAAAAD58dfwOA2y6WCCCtfoEUOEsHtcEEFj/8H4AIAIAiAAAAAAwdHAAIBAAAAMgAAACMAAAAQAAAAAQAAAAIAABUAAAAAAAUBEAAAAAAAAAAAAAAAAAAAAAZAFFa7Qk9S"
    const Globals = "AAAAAAABAAAAABcAAQAAAAEAAAAB58vwAHCIiPiIiIgAQA=="
    var bytes   = expect Base64.decode(Page)
    let globals = expect Base64.decode(Globals)
    bytes[119] = 0x11     // Give run code zero a one-bit prefix, alongside existing codes 1 and 2.

    var outcome: Swag.Error
    discard catch decodeJbig2Bitmap(bytes.toSlice(), 37, 20, globals.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    var objects: Array!{u8}
    addStreamObject(ref objects, 5, "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 37 /Height 20 /BitsPerComponent 1 /Filter /JBIG2Decode /DecodeParms << /JBIG2Globals 6 0 R >>", bytes.toSlice())
    addStreamObject(ref objects, 6, "", globals.toSlice())
    let content = "1 0 0 rg 0 0 8 8 re f q 37 0 0 20 10 5 cm /Scan Do Q 0 0 1 rg 50 0 8 8 re f"
    let pdf     = singlePagePdf("/XObject << /Scan 5 0 R >>", cast([..] const u8, content), objects.toSlice())
    let path    = Testing.tempFilePath("pdf-damaged-jbig2-huffman-", ".pdf")
    discard expect File.writeAllBytes(path, pdf.toSlice())
    defer discard catch File.delete(path)

    var reader = expect Reader.open(path)
    var page   = expect reader.loadPage(0, allowPartial: true)
    Swag.require(page.items.count == 2 and page.items[0].kind == .Path and page.items[1].kind == .Path)
    Swag.require(page.omissions.count == 1 and
                 page.omissions[0].kind == .Image and
                 page.omissions[0].cause == .Damaged)
    Swag.require(page.omissions[0].name == "Scan" and page.omissions[0].bounds == Math.Rectangle{10, 75, 37, 20})
}
