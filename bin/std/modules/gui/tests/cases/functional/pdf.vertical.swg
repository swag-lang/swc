
using Core, Core.Math, Pdf, Pixel

private func checkGlyphOrigin(page: *const Page, itemIndex, codeIndex: u64, x, y: f32)
{
    let item    = ref page.items[itemIndex]
    let offset  = item.verticalOffsets.hasValues() ? item.verticalOffsets.toSlice()[codeIndex] : Math.Point{}
    let painted = item.transform.transformPoint(Math.Vector2{offset.x, item.fontSize + offset.y})
    Swag.require(Math.abs(painted.x - x) < 0.001)
    Swag.require(Math.abs(page.height - painted.y - y) < 0.001)
}

// The GB1 CIDs select explicit list and range metrics. TJ and Tc move on the writing axis.
// A switch to a simple font continues at the last text position with ordinary horizontal shape.
#test
{
    const Font       = "<< /Type /Font /Subtype /Type0 /BaseFont /Helvetica /Encoding /UniGB-UTF16-V /DescendantFonts [6 0 R] >>"
    const Descendant = "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Helvetica /CIDSystemInfo << /Registry (Adobe) /Ordering (GB1) /Supplement 4 >> /DW 600 /W [1 [278] 34 [700 500 400]] /DW2 [900 -1100] /W2 [34 [-800 350 700] 35 36 -700 250 650] >>"
    const Content    = "BT /F1 10 Tf 70 Tz 2 Tc 99 Tw 2 Ts 1 0 0 1 20 100 Tm [<0041> 200 <0042004300200044>] TJ /F2 10 Tf <45> Tj ET"
    var objects: Array!{u8}
    addObject(ref objects, 5, Font)
    addObject(ref objects, 6, Descendant)
    addObject(ref objects, 7, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    let bytes = singlePagePdf("/Font << /F1 5 0 R /F2 7 0 R >>", cast([..] const u8, Content), objects.toSlice(), "[0 0 200 200]")

    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-vertical-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = #move expect Reader.open(fileName)
    let text   = expect reader.loadPageText(0)
    Swag.require(text == "ABC D\nE")
    var page = #move expect reader.loadPage(0)
    Swag.require(page.items.count == 3)
    Swag.require(page.items[0].verticalOffsets.toSlice().count == 1 and page.items[1].verticalOffsets.toSlice().count == 4)
    Swag.require(not page.items[2].verticalOffsets.hasValues())
    for item in page.items
    {
        Swag.require(item.fontSize == 10)
    }

    // Origins measured through FPDFText_GetCharOrigin in the PDFium reference renderer.
    checkGlyphOrigin(ref page, 0, 0, 17.55, 95)
    checkGlyphOrigin(ref page, 1, 0, 18.25, 87.5)
    checkGlyphOrigin(ref page, 1, 1, 18.25, 82.5)
    checkGlyphOrigin(ref page, 1, 2, 19.027, 75)
    checkGlyphOrigin(ref page, 1, 3, 17.9, 66)
    checkGlyphOrigin(ref page, 2, 0, 20, 66)
    Swag.require(TextIndex.build(ref page).text == text)
    scope
    {
        var edited = page
        edited.setText(0, "X")
        Swag.require(not edited.items[0].verticalOffsets.hasValues())
    }

    checkGlyphOrigin(ref page, 0, 0, 17.55, 95)

    let raster = expect page.render()
    var paintedPixels: u64
    for y in 25_s32
    {
        for x in 20_s32
        {
            if raster.pixelColor(10 + x, 94 + y).argb != Argb.White
            {
                paintedPixels += 1
            }
        }
    }

    Swag.require(paintedPixels > 20)
    for y in 40_s32
    {
        for x in 16_s32
        {
            Swag.require(raster.pixelColor(x, 100 + y).argb == Argb.White)
        }
    }

    // The writer refuses vertical text before it opens the destination.
    let document = #move expect Document.decode(bytes.toSlice())
    var error: Swag.Error
    discard catch document.encode() into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    catch { try document.save(fileName) } into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    let original = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(original.toSlice(), bytes.toSlice()))
}

// Identity-V retains the CID addresses and uses ToUnicode for the substitute and text extraction.
#test
{
    const Font       = "<< /Type /Font /Subtype /Type0 /BaseFont /Helvetica /Encoding /Identity-V /DescendantFonts [6 0 R] /ToUnicode 7 0 R >>"
    const Descendant = "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Helvetica /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /W [20 [600]] >>"
    const ToUnicode  = "1 begincodespacerange <0000> <FFFF> endcodespacerange 2 beginbfchar <0014> <0041> <0015> <0042> endbfchar"
    const Content    = "BT /F1 10 Tf 20 100 Td <00140015> Tj ET"
    var objects: Array!{u8}
    addObject(ref objects, 5, Font)
    addObject(ref objects, 6, Descendant)
    addStreamObject(ref objects, 7, "", cast([..] const u8, ToUnicode))
    let bytes    = singlePagePdf("/Font << /F1 5 0 R >>", cast([..] const u8, Content), objects.toSlice(), "[0 0 200 200]")
    let document = #move expect Document.decode(bytes.toSlice())
    let page     = ref document.pages[0]
    let item     = onlyItem(page, .Text)
    Swag.require(item.text == "AB")
    Swag.require(item.textCodes[0] == 20 and item.textCodes[1] == 21)
    checkGlyphOrigin(page, 0, 0, 17, 91.2)
    checkGlyphOrigin(page, 0, 1, 15, 81.2)
}

// Mode 7 on an embedded vertical run clips to the glyph outlines placed at the run's origins:
// what a shading leaves is what the same run paints as ordinary text.
#test
{
    const FontBytes = #include("../../../src/theme/inter-regular.ttf")
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /Type0 /BaseFont /Inter /Encoding /Identity-V /DescendantFonts [6 0 R] >>")
    addObject(ref objects, 6, "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Inter /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 7 0 R /DW 750 /CIDToGIDMap 10 0 R >>")
    addObject(ref objects, 7, "<< /Type /FontDescriptor /FontName /Inter /Flags 32 /FontBBox [-700 -350 2600 1200] /Ascent 968 /Descent -241 /CapHeight 728 /ItalicAngle 0 /StemV 80 /FontFile2 8 0 R >>")
    var zlib: Compress.ZLib
    let packed = expect zlib.compress(FontBytes, .BestSpeed)
    addStreamObject(ref objects, 8, "/Filter /FlateDecode", packed.toSlice())
    addStreamObject(ref objects, 10, "", [0_u8, 0, 0, 0, 0x01, 0x41, 0x04, 0x12])

    const Painted = "BT /F0 40 Tf 1 0 0 1 80 170 Tm <00020003> Tj ET"
    const Clipped = "q BT /F0 40 Tf 7 Tr 1 0 0 1 80 170 Tm <00020003> Tj ET 1 0 0 rg 0 0 200 200 re f Q"
    var painted, clipped: Image
    for content, index in [Painted, Clipped]
    {
        let bytes    = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, content), objects.toSlice(), "[0 0 200 200]")
        let document = #move expect Document.decode(bytes.toSlice())
        let image    = expect document.editPage(0).render()
        if index
        {
            clipped = image
        }
        else
        {
            painted = image
        }
    }

    var inked, shared, outside: u64
    for y in 200_s32
    {
        for x in 200_s32
        {
            let ink    = painted.pixelColor(x, y).g < 128
            let red    = clipped.pixelColor(x, y).g < 128
            inked      += ink ? 1 : 0
            shared     += ink and red ? 1 : 0
            outside    += red and not ink ? 1 : 0
        }
    }

    Swag.require(inked > 300)
    Swag.require(shared * 100 >= inked * 90)
    Swag.require(outside * 100 <= inked * 10)
}
