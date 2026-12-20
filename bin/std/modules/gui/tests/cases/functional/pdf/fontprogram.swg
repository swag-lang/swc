using Core, Pixel, Pdf

private struct ProgramReport
{
    fonts:    u64     // Font resources the page refers to.
    embedded: u64     // Resources carrying a font program.
    loaded:   u64     // Programs the rasterizer accepted.
    resolved: u64     // Text items whose every code reached a glyph of its own program.
    drawn:    u64     // Text items backed by a program at all.
}

// Reports how far each font of a page gets, from an embedded program to an addressed glyph.
private func reportPage(name: string, pageIndex: u64)->ProgramReport
{
    var result: #returntype
    var reader = expect Reader.open(guiTestFixturePath(name))
    var page   = expect reader.loadPage(pageIndex)

    var faces: Array!{maybe *TypeFace}
    result.fonts = page.fonts.count
    for font in page.fonts
    {
        var face: maybe *TypeFace
        if font.programBytes().count
        {
            result.embedded += 1
            let key = Format.toString("probe-%{X08}", Hash.Crc32.compute(font.programBytes()))
            catch
            {
                face = try TypeFace.create(key.toString(), font.programBytes())
                result.loaded += 1
            }
        }

        faces.add(face)
    }

    var cache: FontCache
    for item in page.items where item.kind == .Text and item.fontIndex < page.fonts.count
    {
        let face = faces[item.fontIndex]
        if not face
        {
            continue
        }

        result.drawn += 1
        let font  = cache.createFont(face, 16)
        var whole = not item.textCodes.isEmpty()
        for code in item.textCodes where not page.fonts[item.fontIndex].glyphFor(font, code).found
        {
            whole = false
        }

        if whole
        {
            result.resolved += 1
        }
    }

    return result
}

// Every page of the corpus that embeds a font program must draw with that program.
//
// A page whose program is refused still renders, through a substitute face with metrics of
// its own — which is exactly the silent degradation this checks against: the failure shows
// up as a page that is subtly not the document, never as an error.
#test
{
    const pages: [6] { name: string, page: u64 } = [
        {name: "llvm-polly-impact-2011-paper.pdf",          page: 0},
        {name: "llvm-polly-impact-2011-paper.pdf",          page: 3},
        {name: "llvm-openmp-reference.pdf",                 page: 12},
        {name: "llvm-polly-raghesh-masters-thesis.pdf",     page: 20},
        {name: "llvm-polly-kernelgen-ncar-2012-slides.pdf", page: 4},
        {name: "llvm-polly-impact-2011-slides.pdf",         page: 5}]

    for entry in pages
    {
        let report = reportPage(entry.name, entry.page)
        Swag.require(report.embedded != 0)
        Swag.require(report.loaded == report.embedded)
        Swag.require(report.drawn != 0)
        Swag.require(report.resolved == report.drawn)
    }
}

// An embedded outline keeps its holes and PDF advances through a rotated text matrix.
#test
{
    const FontBytes = #include("../../../../src/theme/inter-regular.ttf")
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /TrueType /BaseFont /Inter /Encoding /WinAnsiEncoding /FirstChar 79 /LastChar 79 /Widths [1000] /FontDescriptor 6 0 R >>")
    addObject(ref objects, 6, "<< /Type /FontDescriptor /FontName /Inter /FontFile2 7 0 R >>")
    addStreamObject(ref objects, 7, "", FontBytes)

    let text     = "BT /F0 24 Tf 0 -1 1 0 40 80 Tm (OO) Tj ET"
    var document = #move expect Document.decode(singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, text), objects.toSlice()).toSlice())
    var page     = document.pages[0]
    for scale in [1_s32, 8]
    {
        let image = expect page.render({scale: cast(f32, scale)})
        for glyph in 2
        {
            let top = 20 + 24 * cast(s32, glyph)
            var ink: u32
            for y in top * scale until (top + 24) * scale
            {
                for x in 40 * scale until 64 * scale where image.pixelColor(x, y).r < 128
                {
                    ink += 1
                }
            }

            Swag.require(ink > cast(u32, 30 * scale * scale))
            Swag.require(image.pixelColor(49 * scale, (top + 9) * scale).r == 255)
        }
    }
}

// Large horizontal glyphs keep their holes and the authored advance at high zoom.
#test
{
    const FontBytes = #include("../../../../src/theme/inter-regular.ttf")
    const Scale     = 12
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /TrueType /BaseFont /Inter /Encoding /WinAnsiEncoding /FirstChar 79 /LastChar 79 /Widths [1000] /FontDescriptor 6 0 R >>")
    addObject(ref objects, 6, "<< /Type /FontDescriptor /FontName /Inter /FontFile2 7 0 R >>")
    addStreamObject(ref objects, 7, "", FontBytes)

    let text     = "BT /F0 24 Tf 1 0 0 1 20 36 Tm (OO) Tj ET"
    let source   = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, text), objects.toSlice(), "[0 0 100 80]")
    let document = expect Document.decode(source.toSlice())
    var page     = document.pages[0]
    let image    = expect page.render({scale: Scale})
    for glyph in 2
    {
        let left = 20 + 24 * cast(s32, glyph)
        var ink: u32
        for y in 22 * Scale until 44 * Scale
        {
            for x in left * Scale until (left + 24) * Scale where image.pixelColor(x, y).r < 128
            {
                ink += 1
            }
        }

        Swag.require(ink > 30 * Scale * Scale)
        Swag.require(image.pixelColor((left + 9) * Scale, 35 * Scale).r == 255)
    }

    Swag.require(image.pixelColor(42 * Scale, 35 * Scale).r == 255)
}

// The two clipping glyphs join one shape at ET. Their counters stay open and Q restores
// the preceding clip so the blue mark beside the image is still painted.
#test
{
    const FontBytes = #include("../../../../src/theme/inter-regular.ttf")
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /TrueType /BaseFont /Inter /Encoding /WinAnsiEncoding /FirstChar 79 /LastChar 79 /Widths [1000] /FontDescriptor 6 0 R >>")
    addObject(ref objects, 6, "<< /Type /FontDescriptor /FontName /Inter /FontFile2 7 0 R >>")
    addStreamObject(ref objects, 7, "", FontBytes)
    addStreamObject(ref objects, 8, "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8", [255_u8, 0, 0])
    addObject(ref objects, 9, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

    const Resources = "/Font << /F0 5 0 R /F1 9 0 R >> /XObject << /Im 8 0 R >>"
    const Text      = "q BT /F0 28 Tf 7 Tr 1 0 0 1 14 48 Tm [(O) 0 (O)] TJ"
    const Paint     = "ET q 0 0 96 100 re W n 80 0 0 80 8 10 cm /Im Do Q Q 0 0 1 rg 2 2 4 4 re f"
    let content  = Format.toString("% %", Text, Paint)
    let source   = singlePagePdf(Resources, cast([..] const u8, content.toString()), objects.toSlice(), "[0 0 104 100]")
    let document = expect Document.decode(source.toSlice())
    var page     = document.pages[0]
    let image    = expect page.render({scale: 2})
    Swag.require(pageText(ref page) == "OO")
    Swag.require(onlyItem(ref page, .Image).clipPath != InvalidClipPath)

    for left in [14_s32, 42]
    {
        var ink: u32
        for y in 62 to 106
        {
            for x in left * 2 until (left + 23) * 2
            {
                let pixel = image.pixelColor(x, cast(s32, y))
                if pixel.r > 200 and pixel.g < 100
                {
                    ink += 1
                }
            }
        }

        Swag.require(ink > 70)
        Swag.require(image.pixelColor((left + 11) * 2, 84).g == 255)
    }

    Swag.require(image.pixelColor(150, 84).g == 255)
    Swag.require(image.pixelColor(8, 192) == Color.fromRgb(0, 0, 255))

    // A missing outline must not clip the image to the supported glyphs of the same object. A code
    // no face can spell leaves the clip unresolved, while the substitute for a standard font is
    // enough to clip to its letters.
    addObject(ref objects, 10, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /Differences [1 /swgnosuchglyph] >> >>")
    const Missing = "/Font << /F0 5 0 R /F1 9 0 R /F2 10 0 R >> /XObject << /Im 8 0 R >>"
    let partialText = Format.toString("% /F2 28 Tf (\\001) Tj %", Text, Paint)
    let partial     = singlePagePdf(Missing, cast([..] const u8, partialText.toString()), objects.toSlice(), "[0 0 104 100]")
    let fallback    = expect Document.decode(partial.toSlice())
    Swag.require(onlyItem(fallback.pages[0], .Image).clipPath == InvalidClipPath)
    let standardText = Format.toString("% /F1 28 Tf (A) Tj %", Text, Paint)
    let standard     = singlePagePdf(Resources, cast([..] const u8, standardText.toString()), objects.toSlice(), "[0 0 104 100]")
    let substituted  = expect Document.decode(standard.toSlice())
    Swag.require(onlyItem(substituted.pages[0], .Image).clipPath != InvalidClipPath)
}

// Saving decoded CID text retains its character mapping, outlines and advances.
#test
{
    const FontBytes = #include("../../../../src/theme/inter-regular.ttf")
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /Type0 /BaseFont /Inter /Encoding /Identity-H /DescendantFonts [6 0 R] /ToUnicode 9 0 R >>")
    addObject(ref objects, 6, "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Inter /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 7 0 R /DW 750 /W [2 [1000 720]] /CIDToGIDMap 10 0 R >>")
    addObject(ref objects, 7, "<< /Type /FontDescriptor /FontName /Inter /Flags 32 /FontBBox [-700 -350 2600 1200] /Ascent 968 /Descent -241 /CapHeight 728 /ItalicAngle 0 /StemV 80 /FontFile2 8 0 R >>")
    var zlib: Compress.ZLib
    let packed = expect zlib.compress(FontBytes, .BestSpeed)
    addStreamObject(ref objects, 8, "/Filter /FlateDecode", packed.toSlice())
    let unicode = "2 beginbfchar\n<0002> <004F>\n<0003> <03A9>\nendbfchar\n"
    addStreamObject(ref objects, 9, "", cast([..] const u8, unicode))

    // The codes point to Inter's O and Omega glyphs by index.
    addStreamObject(ref objects, 10, "", [0_u8, 0, 0, 0, 0x01, 0x41, 0x04, 0x12])

    let content = "BT /F0 24 Tf 1 0 0 1 18 42 Tm <00020003> Tj ET"
    let source  = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, content), objects.toSlice())
    let path    = Testing.tempFilePath("pdf-font-text-first-", ".pdf")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, source.toSlice())

    func loadAfterText(path: string)->Page
    {
        var reader = expect Reader.open(path)
        Swag.require((expect reader.loadPageText(0)) == "OΩ")
        var page = #move expect reader.loadPage(0)
        Swag.require((expect reader.loadPageText(0)) == "OΩ")
        return #move page
    }

    // Reusing the reader for display completes the CID font and gives the page its own program.
    var afterText  = #move loadAfterText(path.toString())
    let loadedRun  = onlyItem(afterText, .Text)
    let loadedFont = ref afterText.fonts[loadedRun.fontIndex]
    Swag.require(Slice.equals(loadedFont.programBytes(), FontBytes))
    Swag.require(loadedFont.hasCidDescriptor and loadedFont.glyphIndices[3] == 1042)

    var document = #move expect Document.decode(source.toSlice())
    let encoded  = expect document.encode()
    Swag.require(Slice.findSubslice(encoded.toSlice(), packed.toSlice()) != Swag.U64.Max)
    let file = Testing.tempFilePath("pdf-save-cid-font-", ".pdf")
    defer discard catch File.delete(file)
    expect document.save(file)
    let saved = expect File.readAllBytes(file)
    Swag.require(Slice.equals(encoded.toSlice(), saved.toSlice()))

    var rewritten = #move expect Document.decode(encoded.toSlice())
    let item      = onlyItem(rewritten.pages[0], .Text)
    let font      = ref rewritten.pages[0].fonts[item.fontIndex]
    Swag.require(item.text == "OΩ")
    Swag.require(Slice.equals(item.textCodes.toSlice(), [2_u32, 3]))
    Swag.require(item.textAdvances.count == 2 and
                 item.textAdvances[0] == 24 and
                 Math.abs(item.textAdvances[1] - 17.28) < 0.001)
    Swag.require(Slice.equals(font.programBytes(), FontBytes))
    Swag.require(font.glyphIndices[2] == 321 and font.glyphIndices[3] == 1042)
    var originalPage  = document.pages[0]
    var roundTripPage = rewritten.pages[0]
    let originalRun   = onlyItem(originalPage, .Text)
    Swag.require(loadedRun.itemTransform() == originalRun.itemTransform())
    Swag.require(Slice.equals(loadedRun.textAdvances.toSlice(), originalRun.textAdvances.toSlice()))
    let before = expect originalPage.render()
    let after  = expect roundTripPage.render()
    let loaded = expect afterText.render()
    Swag.require(Slice.equals(before.pixels.toSlice(), after.pixels.toSlice()))
    Swag.require(Slice.equals(before.pixels.toSlice(), loaded.pixels.toSlice()))
}

// Quarter-turn and upside-down substitutes keep their baselines, spacing and open counters.
#test
{
    const FontBytes = #include("../../../../src/theme/inter-regular.ttf")
    let fontPath = Testing.tempFilePath("pdf-outline-substitute-", ".ttf")
    defer catch { try File.delete(fontPath) }
    expect File.writeAllBytes(fontPath, FontBytes)

    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /WinAnsiEncoding /FirstChar 79 /LastChar 79 /Widths [1000] >>")
    for upsideDown in [false, true]
    {
        let content = upsideDown ? "BT /F0 24 Tf -1 0 0 -1 80 80 Tm (OO) Tj ET" :
                      "BT /F0 24 Tf 0 -1 1 0 40 80 Tm (OO) Tj ET"
        let source   = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, content), objects.toSlice())
        let document = expect Document.decode(source.toSlice())
        var page     = document.pages[0]
        let image    = expect page.render({scale: 2, fallbackFontFile: fontPath.toString()})

        for glyph in 2
        {
            let distance   = 48 * cast(s32, glyph)
            var ink: u32
            var hasCounter = false
            for row in 48
            {
                var state: u32
                for column in 48
                {
                    let x     = upsideDown ? 112 - distance + row : 80 + column
                    let y     = upsideDown ? 40 + column : 40 + distance + row
                    let value = image.pixelColor(cast(s32, x), cast(s32, y)).r
                    if value < 96
                    {
                        ink += 1
                        if state == 2
                        {
                            hasCounter = true
                        }

                        state = 1
                    }
                    else if state == 1 and value == 255
                    {
                        state = 2
                    }
                }
            }

            Swag.require(ink > 120 and hasCounter)
        }
    }
}

// Distinct font dictionaries and pages can refer to one program. Each page retains its bytes.
#test
{
    const FontBytes = #include("../../../../src/theme/inter-regular.ttf")
    let file = Testing.tempFilePath("pdf-shared-font-", ".pdf")
    defer discard catch File.delete(file)

    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /TrueType /BaseFont /Inter /FontDescriptor 7 0 R >>")
    addObject(ref objects, 6, "<< /Type /Font /Subtype /TrueType /BaseFont /InterAlternate /FontDescriptor 7 0 R >>")
    addObject(ref objects, 7, "<< /Type /FontDescriptor /FontName /Inter /FontFile2 8 0 R >>")
    addStreamObject(ref objects, 8, "", FontBytes)
    let content = "BT /F0 20 Tf 10 20 Td (A) Tj /F1 20 Tf (B) Tj ET"
    let source  = singlePagePdf("/Font << /F0 5 0 R /F1 6 0 R >>", cast([..] const u8, content), objects.toSlice())
    expect File.writeAllBytes(file, source.toSlice())

    func laterPage(path: string)->Page
    {
        var reader = expect Reader.open(path)
        let first  = expect reader.loadPage(0)
        var second = #move expect reader.loadPage(0)
        Swag.require(first.fonts.count == 2 and second.fonts.count == 2)
        let bytes = first.fonts[0].programBytes()
        Swag.require(bytes.count != 0)
        Swag.require(bytes.buffer == first.fonts[1].programBytes().buffer)
        Swag.require(bytes.buffer == second.fonts[0].programBytes().buffer)
        Swag.require(second.fonts[0].baseName != second.fonts[1].baseName)
        return #move second
    }

    let page = laterPage(file)
    for font in page.fonts
    {
        Swag.require(Slice.equals(font.programBytes(), FontBytes))
    }
}
