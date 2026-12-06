#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func cMapTestFontObjects(hasUnicode: bool)->Array!{u8}
{
    const FontBytes = #include("../../../theme/inter-regular.ttf")
    const Encoding  = """
        /WMode 0 def
        2 begincodespacerange
        <20> <7E>
        <8000> <80FF>
        endcodespacerange
        2 begincidchar
        <41> 2
        <20> 4
        endcidchar
        1 begincidrange
        <8001> <8003> 1
        endcidrange
        """
    const Unicode   = "3 beginbfchar\n<41> <004F>\n<8003> <03A9>\n<20> <0020>\nendbfchar\n"
    var objects: Array!{u8}
    const Font = "<< /Type /Font /Subtype /Type0 /BaseFont /Inter /Encoding 11 0 R /DescendantFonts [6 0 R]"
    let declaration = Format.toString("% % >>", Font, hasUnicode ? "/ToUnicode 9 0 R" : "")
    addObject(ref objects, 5, declaration.toString())
    addObject(ref objects, 6, "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Inter /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 7 0 R /DW 750 /W [2 [250 500 375]] /CIDToGIDMap 10 0 R >>")
    addObject(ref objects, 7, "<< /Type /FontDescriptor /FontName /Inter /Flags 32 /FontBBox [-700 -350 2600 1200] /Ascent 968 /Descent -241 /CapHeight 728 /StemV 80 /FontFile2 8 0 R >>")
    var zlib: Compress.ZLib
    let packed = expect zlib.compress(FontBytes, .BestSpeed)
    addStreamObject(ref objects, 8, "/Filter /FlateDecode", packed.toSlice())
    addStreamObject(ref objects, 9, "", cast([..] const u8, Unicode))
    addStreamObject(ref objects, 10, "", [0_u8, 0, 0, 0, 0x01, 0x41, 0x04, 0x12, 0, 3])
    addStreamObject(ref objects, 11, "/Type /CMap /CMapName /SwagTestMixed /WMode 0", cast([..] const u8, Encoding))
    return objects
}

// The encoding supplies glyph addresses and widths. ToUnicode supplies searchable text.
#test
{
    const Content = "BT /F0 16 Tf 0.125 Tc 1 Tw 10 70 Td <41800320> Tj ET"
    var expectedCrc: u32
    for hasUnicode in [true, false]
    {
        let objects = cMapTestFontObjects(hasUnicode)
        let source  = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
        let path    = Testing.tempFilePath("pdf-cmap-encoding-", ".pdf")
        defer discard catch File.delete(path)
        expect File.writeAllBytes(path, source.toSlice())

        var reader = expect Reader.open(path.toString())
        let text   = expect reader.loadPageText(0)
        var page   = expect reader.loadPage(0)
        let item   = onlyItem(page, .Text)
        let font   = ref page.fonts[item.fontIndex]
        Swag.require(item.text.toString() == (hasUnicode ? "OΩ " : ""))
        let indexed = TextIndex.build(ref page)
        Swag.require(text == indexed.text)
        Swag.require(hasUnicode ? text.contains(cast(string, "OΩ")) : text.isEmpty())
        Swag.require(font.cidMap.isActive() and font.cidMap.cid(0x41) == 2 and font.cidMap.cid(0x8003) == 3)
        Swag.require(Slice.equals(item.textCodes.toSlice(), [0x41_u32, 0x8003, 0x20]))
        Swag.require(Slice.equals(item.textAdvances.toSlice(), [4.125_f32, 8.125, 7.125]))
        Swag.require(font.glyphIndex(font.cidMap.cid(0x8003)).index == 1042)
        let pixels = expect page.render({scale: 2})
        let crc    = Hash.Crc32.compute(pixels.pixels.toSlice())
        if hasUnicode
        {
            expectedCrc = crc
        }
        else
        {
            Swag.require(crc == expectedCrc)
        }
    }
}

// The writer reuses mixed source codes for untouched runs, including glyphs without Unicode.
#test
{
    const Content = "BT /F0 16 Tf 10 70 Td <418003> Tj 0 -35 Td <20418003> Tj ET"
    for hasUnicode in [true, false]
    {
        let objects    = cMapTestFontObjects(hasUnicode)
        let bytes      = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, Content), objects.toSlice())
        var source     = expect Document.decode(bytes.toSlice())
        let sourceFont = unwrap source.pages[0].fonts[0].cidMap.source()
        let saved      = expect source.encode()
        var reopened   = expect Document.decode(saved.toSlice())
        let page       = reopened.editPage(0)
        let sourcePage = source.editPage(0)
        Swag.require(page.items.count == 2 and page.items[0].fontIndex == page.items[1].fontIndex)
        let preserved = unwrap page.fonts[page.items[0].fontIndex].cidMap.source()
        Swag.require(preserved.name.toString() == "SwagTestMixed")
        Swag.require(preserved.unicodePresent == hasUnicode)
        Swag.require(Slice.equals(preserved.encoding.toSlice(), sourceFont.encoding.toSlice()))
        Swag.require(Slice.equals(preserved.unicode.toSlice(), sourceFont.unicode.toSlice()))
        for item, i in page.items
        {
            let original = source.pages[0].items[i]
            Swag.require(item.text == original.text)
            Swag.require(Slice.equals(item.textCodes.toSlice(), original.textCodes.toSlice()))
            Swag.require(Slice.equals(item.textAdvances.toSlice(), original.textAdvances.toSlice()))
        }

        let originalPixels = expect sourcePage.render({scale: 2})
        let savedPixels    = expect page.render({scale: 2})
        Swag.require(Slice.equals(originalPixels.pixels.toSlice(), savedPixels.pixels.toSlice()))

        sourcePage.setText(0, "Edited")
        sourcePage.setTextFont(0, .Courier)
        let edited  = expect source.encode()
        let changed = expect Document.decode(edited.toSlice())
        let items   = changed.pages[0].items
        Swag.require(items.count == 2 and
                     items[0].text.toString() == "Edited" and
                     items[0].standardFont == .Courier)
        let changedFont = ref changed.pages[0].fonts[items[0].fontIndex]
        let keptFont    = ref changed.pages[0].fonts[items[1].fontIndex]
        Swag.require(not changedFont.cidMap.isActive() and keptFont.cidMap.isActive())
        Swag.require(Slice.equals(items[1].textCodes.toSlice(), [0x20_u32, 0x41, 0x8003]))

        sourcePage.removeItem(1)
        let replaced = expect source.encode()
        let standard = expect Document.decode(replaced.toSlice())
        Swag.require(standard.pages[0].items.count == 1)
        for font in standard.pages[0].fonts
        {
            Swag.require(not font.cidMap.isActive())
        }
    }
}
