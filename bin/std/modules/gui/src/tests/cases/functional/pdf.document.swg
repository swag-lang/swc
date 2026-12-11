#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

private func loadPdfFixture(name: string, pageCount: u64)->Document
{
    let result = expect Document.load(guiTestFixturePath(name))
    Swag.require(result.pages.count == pageCount)
    for page in result.pages
    {
        Swag.require(page.width > 0 and
                     page.height > 0 and
                     Math.isFinite(page.width) and
                     Math.isFinite(page.height))
    }

    return result
}

private func sampleDocument()->Document
{
    var document = Document.create()
    document.metadata.title    = "PDF round trip"
    document.metadata.author   = "Swag tests"
    document.metadata.producer = "Pdf module"

    var page = Page.create(240, 160)
    page.addText("Hello PDF", 24, 20, 18, Color.fromRgb(20, 30, 40))

    var triangle: LinePathList
    let path = triangle.newPath()
    path.start(24, 64)
    path.lineTo(104, 64)
    path.lineTo(64, 128)
    path.close()
    page.addPath(triangle, fillColor: Color.fromRgb(247, 249, 0), stroke: true, strokeColor: Color.fromRgb(11, 11, 13), strokeWidth: 2)

    let pixels: [12] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]
    let image = Image.create(2, 2, .RGB8, pixels)
    page.addImage(image, 144, 40, 64, 64)
    document.addPage(#move page)
    return document
}

private func checkEncryptedPdfInfo(handler, info, author: string)
{
    // Independently encoded by pypdf with an empty user password and the same file ID.
    const Identifier  = "7065726d69747465642d746573742d31"
    const Keys        = "/P -4 /O <93a012c0c06341140cb2096efc38e32d39bd3de9db37eb9e129ac944c3592135> /U <b3b2c89e893ca55b50afcbd4cc00ccd228bf4e5e4e758a4164004e56fffa0108>"
    const PageContent = [0x07_u8, 0x92, 0x97, 0xDC, 0x62, 0x2F, 0x40, 0x2C, 0x91, 0x17, 0x84, 0x0B]
    const Generations = [0_u16, 0, 0, 0, 0, 2, 0, 0, 3]
    var bytes:   Array!{u8}
    var offsets: [9] u64
    bytes.add(cast([..] const u8, "%PDF-1.5\n"))
    offsets[1] = bytes.count
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    offsets[2] = bytes.count
    addObject(ref bytes, 2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    offsets[3] = bytes.count
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 20 20] /Contents 4 0 R >>")
    offsets[4] = bytes.count
    addStreamObject(ref bytes, 4, "", PageContent)
    offsets[5] = bytes.count
    bytes.add(cast([..] const u8, Format.toString("5 2 obj\n<< % >>\nendobj\n", info).toString()))
    offsets[6] = bytes.count
    addObject(ref bytes, 6, Format.toString("<< /Filter /Standard /Length 128 % % >>", handler, Keys).toString())
    offsets[8] = bytes.count
    bytes.add(cast([..] const u8, Format.toString("8 3 obj\n<%>\nendobj\n", author).toString()))

    let xref = bytes.count
    bytes.add(cast([..] const u8, "xref\n0 9\n"))
    for offset, number in offsets
    {
        if offset
        {
            bytes.add(cast([..] const u8, Format.toString("%{010} %{05} n \n", offset, Generations[number]).toString()))
        }
        else
        {
            bytes.add(cast([..] const u8, "0000000000 65535 f \n"))
        }
    }

    bytes.add(cast([..] const u8, Format.toString("trailer\n<< /Size 9 /Root 1 0 R /Info 5 2 R /Encrypt 6 0 R /ID [<%> <%>] >>\nstartxref\n%\n%%EOF\n", Identifier, Identifier, xref).toString()))

    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.metadata.title == "Book Élan")
    Swag.require(document.metadata.author == "Independent author")
    Swag.require(document.metadata.creationDate == "D:20070512153404Z")
    Swag.require(document.pages.count == 1)
    discard onlyItem(document.pages[0], .Path)
}

// Info strings use the key of their containing object or their own indirect object.
#test
{
    const Info = "/Title <3d1113c78390077e802e25c3739bc4fbc2d792cd> /Author 8 3 R /CreationDate <87d421b5b3c83724b17714d64066f4a398>"
    checkEncryptedPdfInfo("/V 2 /R 3", Info, "70b9f4b37c8fe6e2d41f154282af1f161087")
}

// String filters are independent of the RC4 stream filter, including explicit Identity.
#test
{
    const Filters       = "/V 4 /R 4 /StmF /StdCF /CF << /StdCF << /CFM /V2 /Length 16 >> /Strings << /CFM /AESV2 /Length 16 >> >>"
    const EncryptedInfo = "/Title <ae261ed27fe577d5809831f4bfa800ec80f89760373aefc79674d9bb2b01654293ca1ca865c178d150dd74b3f9063aa5> /Author 8 3 R /CreationDate <a616efeafa9efdbfe96ca80cbde40078350f4c3a149ecffe9553d8942db1e8b8c1181befaa362529b358bcbd6c4d6167>"
    const PlainInfo     = "/Title <feff0042006f006f006b002000c9006c0061006e> /Author 8 3 R /CreationDate <443a32303037303531323135333430345a>"
    const PlainAuthor   = "496e646570656e64656e7420617574686f72"
    let aes      = Format.toString("% /StrF /Strings", Filters)
    let identity = Format.toString("% /StrF /Identity", Filters)
    checkEncryptedPdfInfo(aes.toString(), EncryptedInfo, "fd74cceafd7426f706a8d2cddac5985b41f81e7f667c20d8d002a44e313a0cca6953e66dc3b544d640232f775112dae0")
    checkEncryptedPdfInfo(identity.toString(), PlainInfo, PlainAuthor)
    checkEncryptedPdfInfo(Filters, PlainInfo, PlainAuthor)
}

// Real files from an independent PDF implementation cover classic and compressed object
// representations, page inheritance, raster images, and nested vector forms.
#test
{
    // A classic file laid out with `Tm` and simple fonts, and a compressed one whose text is
    // addressed by a composite font through a `/ToUnicode` CMap.
    let classic = loadPdfFixture("pdfbox-classic-flate.pdf", 1)
    Swag.require(pageText(classic.pages[0]).contains("Cell with colspan 3"))
    Swag.require(pageText(classic.pages[0]).contains("Cell with rowspan 2"))

    // Its eleven two-byte codes map to nine characters, the other two being unmapped glyphs.
    let compressed = loadPdfFixture("pdfbox-object-stream.pdf", 1)
    Swag.require(Utf8.countRunes(pageText(compressed.pages[0]).toString()) == 9)

    let jpeg = loadPdfFixture("pdfbox-jpeg-rgb.pdf", 1)
    var hasImage: bool
    for item in jpeg.pages[0].items where item.kind == .Image
    {
        hasImage = true
    }

    Swag.require(hasImage)

    let rotation = loadPdfFixture("pdfbox-rotation.pdf", 2)
    Swag.require(rotation.pages[0].width == rotation.pages[1].height)
    Swag.require(rotation.pages[0].height == rotation.pages[1].width)

    let form = loadPdfFixture("pdfbox-form-xobject.pdf", 1)
    var pathCount: u64
    for item in form.pages[0].items where item.kind == .Path
    {
        pathCount += 1
    }

    Swag.require(pathCount > 100)
}

// Covers the complete in-memory chain: edit, encode, decode, inspect, and render.
#test
{
    let source = sampleDocument()
    let bytes  = expect source.encode()
    Swag.require(Slice.equals(bytes.toSlice()[bytes.count - 6 until bytes.count], cast([..] const u8, "%%EOF\n")))
    Swag.require(bytes.count > 400)
    Swag.require(cast(string, bytes.toSlice()[0 to 7]) == "%PDF-1.7")

    var decoded = expect Document.decode(bytes.toSlice())
    Swag.require(decoded.pages.count == 1)
    Swag.require(decoded.metadata.title == "PDF round trip")
    Swag.require(decoded.metadata.author == "Swag tests")
    Swag.require(decoded.pages[0].width == 240 and decoded.pages[0].height == 160)
    Swag.require(decoded.pages[0].items.count == 3)
    Swag.require(decoded.pages[0].items[0].kind == .Text)
    Swag.require(decoded.pages[0].items[0].textValue() == "Hello PDF")
    Swag.require(decoded.pages[0].items[1].kind == .Path)
    Swag.require(decoded.pages[0].items[2].kind == .Image)
    let imageTransform = decoded.pages[0].items[2].itemTransform()
    Swag.require(imageTransform.m11 == 64 and imageTransform.m12 == 0)
    Swag.require(imageTransform.m21 == 0 and imageTransform.m22 == 64)
    Swag.require(imageTransform.tx == 144 and imageTransform.ty == 40)

    let rendered = expect decoded.editPage(0).render({scale: 2, maxDimension: 1024})
    Swag.require(rendered.width == 480 and rendered.height == 320)
    Swag.require(rendered.isValid())

    // Render-target image rows are stored bottom-up.
    let imageBottomLeft = rendered.pixelColor(304, rendered.height - 193)
    Swag.require(imageBottomLeft.b > imageBottomLeft.r and imageBottomLeft.b > imageBottomLeft.g)

    let editablePage = decoded.editPage(0)
    editablePage.setText(0, "Edited PDF")
    editablePage.setTextSize(0, 20)
    editablePage.setItemTransform(0, {1, 0.2, 0.1, 1, 30, 24})
    editablePage.setPathStrokeColor(1, Color.fromRgb(50, 60, 70))
    editablePage.setPathStrokeWidth(1, 3)
    editablePage.setItemTransform(1, Math.Transform2.createTranslation(5, 7))
    editablePage.setItemTransform(2, {32, 4, 6, 48, 152, 56})

    let editedBytes = expect decoded.encode()
    let edited      = expect Document.decode(editedBytes.toSlice())
    Swag.require(edited.pages[0].items[0].textValue() == "Edited PDF")
    Swag.require(edited.pages[0].items[0].textSize() == 20)
    let editedTextTransform = edited.pages[0].items[0].itemTransform()
    Swag.require(Math.isEqualEpsilon(editedTextTransform.m12, 0.2, 0.001))
    Swag.require(Math.isEqualEpsilon(editedTextTransform.m21, 0.1, 0.001))
    Swag.require(editedTextTransform.tx == 30 and editedTextTransform.ty == 24)
    Swag.require(edited.pages[0].items[1].pathStrokeWidth() == 3)
    let editedStroke = edited.pages[0].items[1].itemStrokeColor()
    Swag.require(editedStroke.r == 50 and editedStroke.g == 60 and editedStroke.b == 70)
    let editedPath = unwrap edited.pages[0].items[1].pathValue()
    Swag.require(editedPath.toSlice()[0].startPoint == Math.Vector2{29, 71})
    let editedImageTransform = edited.pages[0].items[2].itemTransform()
    Swag.require(editedImageTransform.m11 == 32 and editedImageTransform.m12 == 4)
    Swag.require(editedImageTransform.m21 == 6 and editedImageTransform.m22 == 48)
    Swag.require(editedImageTransform.tx == 152 and editedImageTransform.ty == 56)
}

// Stream indexes are opt-in and address every object in both writer entry points.
#test
{
    let source  = sampleDocument()
    let classic = expect source.encode()
    let table   = expect source.encode(.ClassicTable)
    Swag.require(Slice.equals(classic.toSlice(), table.toSlice()))
    Swag.require(Utf8.indexOf(cast(string, classic.toSlice()), "/Type /XRef") == Swag.U64.Max)

    let bytes = expect source.encode(.Stream)
    Swag.require(Utf8.indexOf(cast(string, bytes.toSlice()), "/Type /XRef") != Swag.U64.Max)
    let decoded = expect Document.decode(bytes.toSlice())
    Swag.require(decoded.metadata.title == "PDF round trip")
    Swag.require(decoded.pages.count == 1 and decoded.pages[0].items.count == 3)
    Swag.require(decoded.pages[0].items[0].textValue() == "Hello PDF")

    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-xref-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    expect source.save(fileName, .Stream)
    let saved = expect File.readAllBytes(fileName)
    Swag.require(Slice.equals(saved.toSlice(), bytes.toSlice()))
    let loaded = expect Document.load(fileName)
    Swag.require(loaded.pages.count == 1 and loaded.pages[0].items.count == 3)
}

// The streaming writer must retain every generated page number in its page tree, even when the
// page list grows beyond several allocator capacities.
#[Swag.TestTag("pdf.generated-pages")]
#test
{
    const Count = 5_000_u64
    let fileName = Testing.tempFilePath("pdf-generated-pages-", ".pdf")
    defer discard catch File.delete(fileName)

    var file = expect File.openWrite(fileName)
    expect Pdf.writeGeneratedDocument(ref file, Count, func||(index)->Page fail
    {
        return Page.create(100 + cast(f32, index & 1), 120)
    })
    expect file.flush()
    file.close()

    var reader = expect Reader.open(fileName)
    Swag.require(reader.pageCount() == Count)
    Swag.require((expect reader.loadPage(0)).width == 100)
    Swag.require((expect reader.loadPage(Count - 1)).width == 101)
}

// The file entry points use a mapped input and produce the same editable model.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-module-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    let source = sampleDocument()
    expect source.save(fileName)
    let loaded = expect Document.load(fileName)
    Swag.require(loaded.pages.count == 1)
    Swag.require(loaded.pages[0].items.count == 3)
}

// The writer rounds fixed-point coordinates to four places, with ties rounded to even.
#test
{
    var paths: LinePathList
    let outline = paths.newPath()
    outline.start(0.03125, 5.25)
    outline.lineTo(-0.09375, 6.125)
    outline.lineTo(123.125, 7)
    outline.close()

    var page = Page.create(240.125, 160)
    page.addPath(paths)
    var document = Document.create()
    document.addPage(#move page)
    let bytes   = expect document.encode()
    let decoded = expect Document.decode(bytes.toSlice())
    Swag.require(decoded.pages[0].width == 240.125)
    let path = (unwrap decoded.pages[0].items[0].pathValue()).toSlice()[0]
    Swag.require(Math.isEqualEpsilon(path.startPoint.x, 0.0312, 0.000001))
    Swag.require(path.startPoint.y == 5.25)
    Swag.require(Math.isEqualEpsilon(path.elements[0].position.x, -0.0938, 0.000001))
    Swag.require(Math.isEqualEpsilon(path.elements[0].position.y, 6.125, 0.00005))
    Swag.require(Math.isEqualEpsilon(path.elements[1].position.x, 123.125, 0.00005))
    Swag.require(Math.isEqualEpsilon(path.elements[1].position.y, 7, 0.00005))
}

// Identical images share a resource across pages. The same bytes in a different channel
// order describe a distinct image. An opaque channel needs no soft-mask stream.
#test
{
    const Pixels: [8] u8 = [11, 33, 211, 31, 64, 92, 8, 255]
    const Opaque: [8] u8 = [11, 33, 211, 255, 64, 92, 8, 255]
    let rgba     = Image.create(2, 1, .RGBA8, Pixels)
    let bgra     = Image.create(2, 1, .BGRA8, Pixels)
    let opaque   = Image.create(2, 1, .BGRA8, Opaque)
    var document = Document.create()
    for index in 2
    {
        var page = Page.create(80, 60)
        page.addImage(rgba, 4, 4, 20, 10)
        if not index
        {
            page.addImage(bgra, 4, 20, 20, 10)
            page.addImage(opaque, 4, 36, 20, 10)
        }

        document.addPage(#move page)
    }

    let bytes = expect document.encode()
    let text  = String.from(cast(string, bytes.toSlice()))

    func occurrences(text: *const String, term: string)->u64
    {
        var count, start: u64
        while true
        {
            let next = text.indexOf(term, start)
            if next == Swag.U64.Max
            {
                return count
            }

            count += 1
            start = next + term.count
        }
    }

    Swag.require(occurrences(ref text, "/Subtype /Image") == 5)
    Swag.require(occurrences(ref text, " /SMask ") == 2)
    let decoded = expect Document.decode(bytes.toSlice())
    for page in decoded.pages
    {
        let repeated = unwrap page.items[0].imageValue()
        Swag.require(repeated.pixelColor(0, 0) == rgba.pixelColor(0, 0))
    }

    let distinct = unwrap decoded.pages[0].items[1].imageValue()
    let solid    = unwrap decoded.pages[0].items[2].imageValue()
    Swag.require(distinct.pixelColor(0, 0) == bgra.pixelColor(0, 0))
    Swag.require(solid.pixelColor(0, 0) == opaque.pixelColor(0, 0))
}

// Bilevel samples start a new byte on each row. A separate soft mask retains all alpha levels.
#test
{
    const Width  = 25
    const Height = 3
    var gray      = Image.create(Width, Height, .Gray8)
    var grayAlpha = Image.create(Width, Height, .GrayAlpha8)
    for y in Height
    {
        for x in Width
        {
            let index = y * Width + x
            let white = cast(u8, (x + y * 2) % 3 == 0 ? 255 : 0)
            gray.pixels[index] = white
            grayAlpha.pixels[index * 2 + 0] = white
            grayAlpha.pixels[index * 2 + 1] = cast(u8, (index * 17) & 255)
        }
    }

    var page = Page.create(80, 60)
    page.addImage(gray, 4, 4, 20, 10)
    page.addImage(grayAlpha, 4, 20, 20, 10)
    var document = Document.create()
    document.addPage(#move page)
    let bytes = expect document.encode()
    let text  = String.from(cast(string, bytes.toSlice()))
    Swag.require(text.indexOf("/BitsPerComponent 1 /Filter") != Swag.U64.Max)

    let decoded     = expect Document.decode(bytes.toSlice())
    let image       = unwrap decoded.pages[0].items[0].imageValue()
    let imageMasked = unwrap decoded.pages[0].items[1].imageValue()
    for y in Height
    {
        for x in Width
        {
            Swag.require(image.pixelColor(x, y) == gray.pixelColor(x, y))
            Swag.require(imageMasked.pixelColor(x, y) == grayAlpha.pixelColor(x, y))
        }
    }
}

// The streaming reader indexes every page but does not decode a later page's stream until that
// page is requested.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-streaming-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 30] /Resources << >> /Contents 5 0 R >>")
    addObject(ref bytes, 4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 30] /Resources << >> /Contents 6 0 R >>")
    addStreamObject(ref bytes, 5, "", cast([..] const u8, "2 2 20 12 re f"))
    addStreamObject(ref bytes, 6, "/Filter /UnsupportedForStreamingTest", cast([..] const u8, "deferred"))
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = expect Reader.open(fileName)
    Swag.require(reader.pageCount() == 2)
    var first = expect reader.loadPage(0)
    Swag.require(first.width == 40 and first.height == 30 and first.items.count == 1)
    let image = expect first.render({scale: 1})
    Swag.require(image.isValid())
    Swag.require(image.pixelColor(0, 0).a == 255)

    let transparent = expect first.render({scale: 1, background: Color.fromArgb(Argb.Zero)})
    Swag.require(transparent.pixelColor(0, 0).a == 0)

    var deferredErrorOutcome: Swag.Error
    discard catch reader.loadPage(1) into deferredErrorOutcome
    let deferredError = deferredErrorOutcome.value()
    Swag.require(deferredError != null)
    var rangeErrorOutcome: Swag.Error
    discard catch reader.loadPage(2) into rangeErrorOutcome
    let rangeError = rangeErrorOutcome.value()
    Swag.require(rangeError != null)

    var eagerErrorOutcome: Swag.Error
    discard catch Document.load(fileName) into eagerErrorOutcome
    let eagerError = eagerErrorOutcome.value()
    Swag.require(eagerError != null)
}

#test
{
    var errorOutcome: Swag.Error
    discard catch Document.decode("not a PDF") into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null)

    var empty = Document.create()
    var emptyErrorOutcome: Swag.Error
    discard catch empty.encode() into emptyErrorOutcome
    let emptyError = emptyErrorOutcome.value()
    Swag.require(emptyError != null)
}

#test
{
    let ascii85 = expect decodeAscii85("z!!~>")
    Swag.require(ascii85.count == 5)
    for value in ascii85
    {
        Swag.require(value == 0)
    }

    let encoded: [7] u8 = [2, 'A', 'B', 'C', 254, 'Z', 128]
    let runLength       = expect decodeRunLength(encoded)
    Swag.require(runLength.count == 6)
    Swag.require(cast(string, runLength.toSlice()) == "ABCZZZ")
}

// A forward indirect length must win over delimiter scanning. This stream's final Adler-32 byte
// is itself LF (0x0A), so trimming line endings before resolving object 5 corrupts valid Flate.
#test
{
    const compressed: [9] u8 = [0x78, 0x9C, 0xE3, 0x04, 0x00, 0x00, 0x0A, 0x00, 0x0A]
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 1 /Kids [3 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 30] /Resources << >> /Contents 4 0 R >>")
    bytes.add(cast([..] const u8, "4 0 obj\n<< /Length 5 0 R /Filter /FlateDecode >>\nstream\n"))
    bytes.add(compressed)
    bytes.add(cast([..] const u8, "endstream\nendobj\n"))
    addObject(ref bytes, 5, "9")
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))

    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.pages.count == 1)
    Swag.require(document.pages[0].items.isEmpty())
}

// A CropBox trims the page to the region a reader displays: the page takes the crop's
// dimensions, and content is placed relative to the crop origin.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 1 /Kids [3 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /CropBox [10 20 110 70] /Resources << >> /Contents 4 0 R >>")
    addStreamObject(ref bytes, 4, "", cast([..] const u8, "10 20 5 5 re f"))
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))

    let document = expect Document.decode(bytes.toSlice())
    let page     = document.pages[0]
    Swag.require(page.width == 100 and page.height == 50)

    // The rectangle sits at the crop origin, so it lands at the page's bottom-left corner.
    let item   = onlyItem(page, .Path)
    let bounds = item.pathValue()!.controlBounds()
    Swag.require(Math.isEqualEpsilon(bounds.x, 0, 0.01) and Math.isEqualEpsilon(bounds.bottom(), 50, 0.01))
}

// A CropBox reaching outside the MediaBox is bounded by it, and a malformed one is ignored.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 2 /Kids [3 0 R 5 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /CropBox [-50 -50 100 200] /Resources << >> /Contents 4 0 R >>")
    addStreamObject(ref bytes, 4, "", cast([..] const u8, ""))
    addObject(ref bytes, 5, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /CropBox [300 300 400 400] /Resources << >> /Contents 6 0 R >>")
    addStreamObject(ref bytes, 6, "", cast([..] const u8, ""))
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))

    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.pages[0].width == 100 and document.pages[0].height == 100)
    Swag.require(document.pages[1].width == 200 and document.pages[1].height == 100)
}

// Geometry keeps authored boxes, including inherited ones, apart from the displayed dimensions.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] /MediaBox [0 0 200 100] /CropBox [10 20 110 70] /ArtBox [20 30 80 90] /Rotate 90 >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R >>")
    addObject(ref bytes, 4, "<< /Type /Page /Parent 2 0 R /MediaBox [-20 -10 100 100] /CropBox [-20 -15 120 80] /BleedBox [-10 -8 95 99] /TrimBox [75 99 -3 0] /ArtBox [17.198 30.125002 405.80204 495.63603] /Rotate 0 >>")
    addObject(ref bytes, 5, "<< /Type /Page /Parent 2 0 R /CropBox [0 0 0 0] /TrimBox [0 0 0 0] /ArtBox [0 null 100 100] /BleedBox [0 0 80 80 80] >>")
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))

    let fileName = Testing.tempFilePath("gui-pdf-page-geometry-", ".pdf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())
    var reader = #move expect Reader.open(fileName)

    let inherited = expect reader.pageGeometry(0)
    Swag.require(inherited.mediaBox == Math.Rectangle{0, 0, 200, 100})
    Swag.require(inherited.hasCropBox and inherited.cropBox == Math.Rectangle{10, 20, 100, 50})
    Swag.require(inherited.displaySize == Math.Point{50, 100})
    Swag.require(inherited.artBox.isEmpty())

    let cropped = expect reader.pageGeometry(1)
    Swag.require(cropped.mediaBox == Math.Rectangle{-20, -10, 120, 110})
    Swag.require(cropped.hasCropBox and cropped.cropBox == Math.Rectangle{-20, -15, 140, 95})
    Swag.require(cropped.displaySize == Math.Point{120, 90})
    Swag.require(cropped.bleedBox.left == -10 and
                 cropped.bleedBox.bottom == -8 and
                 cropped.bleedBox.right == 95 and
                 cropped.bleedBox.top == 99)
    Swag.require(cropped.trimBox.left == -3 and
                 cropped.trimBox.bottom == 0 and
                 cropped.trimBox.right == 75 and
                 cropped.trimBox.top == 99)
    Swag.require(cropped.artBox.left == 17.198 and
                 cropped.artBox.bottom == 30.125002 and
                 cropped.artBox.right == 405.80204 and
                 cropped.artBox.top == 495.63603)

    let malformed = expect reader.pageGeometry(2)
    Swag.require(not malformed.hasCropBox and malformed.displaySize == Math.Point{100, 200})
    Swag.require(malformed.bleedBox.isEmpty() and malformed.trimBox.isEmpty() and malformed.artBox.isEmpty())
    var error: Swag.Error
    discard catch reader.pageGeometry(3) into error
    Swag.require(error.value() is Errors.BadParameterError)
}

// A preamble before the header does not cost the document: every reader accepts a file whose
// `%PDF-` marker sits within the first bytes rather than at byte zero.
#test
{
    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "Content-Type: application/pdf; some mail preamble\n\n"))
    bytes.add(singlePagePdf("", cast([..] const u8, "0 0 5 5 re f"), "").toSlice())
    let document = expect Document.decode(bytes.toSlice())
    Swag.require(document.pages.count == 1)
    discard onlyItem(document.pages[0], .Path)
}

// A render restricted to a source region rasterizes that region alone: the output image is the
// region's size, and a mark outside it contributes nothing.
#test
{
    var page = Page.create(200, 100)
    var left: LinePathList
    with let leftPath = left.newPath()
    {
        .start(0, 0)
        .lineTo(100, 0)
        .lineTo(100, 100)
        .lineTo(0, 100)
        .close()
    }

    page.addPath(left, fillColor: Color.fromRgb(255, 0, 0))
    var right: LinePathList
    with let rightPath = right.newPath()
    {
        .start(100, 0)
        .lineTo(200, 0)
        .lineTo(200, 100)
        .lineTo(100, 100)
        .close()
    }

    page.addPath(right, fillColor: Color.fromRgb(0, 255, 0))

    let whole = expect page.render({scale: 1})
    Swag.require(whole.width == 200 and whole.height == 100)

    let region = expect page.render({scale: 1, sourceRect: Math.Rectangle{100, 0, 100, 100}})
    Swag.require(region.width == 100 and region.height == 100)
    Swag.require(region.pixelColor(50, 50).g == 255 and region.pixelColor(50, 50).r == 0)

    // The same region at twice the scale is the zoomed view: same content, more pixels.
    let zoomed = expect page.render({scale: 2, sourceRect: Math.Rectangle{100, 0, 100, 100}})
    Swag.require(zoomed.width == 200 and zoomed.height == 200)
    Swag.require(zoomed.pixelColor(100, 100).g == 255)
}

// Writes `bytes` to a temporary file and returns its path.
private func writeTemporaryPdf(tag: string, bytes: [..] const u8)->String fail
{
    let directory = Env.getSpecialDirectory(.Temp)
    var result: #returntype = Path.combine(directory.toString(), Format.toString("gui_pdf_%_%.pdf", tag, Guid64.random()).toString())
    discard try File.writeAllBytes(result.toString(), bytes)
    return result
}

// Builds a one-page document whose text says `word`, followed by an incremental update that
// rewrites the content stream to say `updated`.
//
// The two revisions are written the way a writer appends one: the update carries its own
// cross-reference section for the object it changed and points back at the section it
// supersedes. Offsets and lengths are computed rather than spelled out, so the file stays
// valid when the text in it changes.
private func buildIncrementalPdf(word, updated: string, looseXrefRow: bool)->Array!{u8}
{
    var result:  #returntype
    var offsets: [6] u64

    func append(bytes: *Array!{u8}, text: string)
    {
        bytes.add(cast([..] const u8, text))
    }

    func appendObject(bytes: *Array!{u8}, offsets: [..] u64, number: u64, body: string)
    {
        offsets[number] = bytes.count
        append(bytes, Format.toString("% 0 obj\n", number).toString())
        append(bytes, body)
        append(bytes, "\nendobj\n")
    }

    func contentObject(text: string)->String
    {
        let stream = Format.toString("BT /F1 12 Tf 20 40 Td (%) Tj ET\n", text)
        var result: #returntype = Format.toString("<< /Length % >>\nstream\n", stream.toString().count).toString()
        result += stream.toString()
        result += "endstream"
        return result
    }

    append(ref result, "%PDF-1.4\n")
    appendObject(ref result, offsets, 1, "<< /Type /Catalog /Pages 2 0 R >>")
    appendObject(ref result, offsets, 2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    appendObject(ref result, offsets, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>")
    appendObject(ref result, offsets, 4, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    appendObject(ref result, offsets, 5, contentObject(word).toString())

    let firstXref = result.count
    append(ref result, "xref\n0 6\n0000000000 65535 f \n")
    for number in 1 to 5
    {
        append(ref result, Format.toString("%{010} 00000 n \n", offsets[number]).toString())
    }

    append(ref result, Format.toString("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n%\n%%EOF\n", firstXref).toString())

    // The update: object five again, then a section naming only it.
    appendObject(ref result, offsets, 5, contentObject(updated).toString())
    let secondXref = result.count
    append(ref result, "xref\n5 1\n")
    let row = looseXrefRow ? "%\t0\tn\r\n" : "%{010} 00000 n \n"
    append(ref result, Format.toString(row, offsets[5]).toString())
    append(ref result, Format.toString("trailer\n<< /Size 6 /Root 1 0 R /Prev % >>\nstartxref\n%\n%%EOF\n", firstXref, secondXref).toString())
    return result
}

// A file whose cross-reference chain cannot be followed still opens.
//
// The index is the primary path and the scan is the repair path, so blunting the one has to
// fall through to the other rather than cost the document.
#test
{
    var bytes = expect File.readAllBytes(guiTestFixturePath("llvm-polly-passes-only.pdf").toString())

    // Blunt the pointer the file ends with, leaving every object where it was.
    var found = false
    for index in bytes.count - 9
    {
        if bytes[index] == 's' and
           bytes[index + 1] == 't' and
           bytes[index + 2] == 'a' and
           bytes[index + 3] == 'r' and
           bytes[index + 4] == 't' and
           bytes[index + 5] == 'x'
        {
            for k in 9
            {
                bytes[index + k] = ' '
            }

            found = true
        }
    }

    Swag.require(found)

    let path = expect writeTemporaryPdf("noxref", bytes.toSlice())
    defer discard catch File.delete(path.toString())

    var reader = expect Reader.open(path.toString())
    Swag.require(reader.pageCount() == 1)
    var page = expect reader.loadPage(0)
    Swag.require(not page.items.isEmpty())
}

// An incremental update wins over the revision it replaces.
//
// Resolving by file order keeps the last definition it meets, which is right here only by
// accident. What decides is the trailer chain, and this is the file where the two answers can
// differ at all.
#test
{
    for looseXrefRow in [false, true]
    {
        let bytes = buildIncrementalPdf("first", "second", looseXrefRow)
        let path  = expect writeTemporaryPdf("update", bytes.toSlice())
        defer discard catch File.delete(path.toString())

        var reader = expect Reader.open(path.toString())
        Swag.require(reader.pageCount() == 1)

        // Both trailers deliberately omit the optional Info entry. The content object stays lazy.
        Swag.require(not reader.parser.hasScanned)
        Swag.require(reader.parser.objects.tryFind(5) == null)
        Swag.require(reader.metadata().producer.isEmpty())
        var page = expect reader.loadPage(0)
        Swag.require(pageText(ref page) == "second")
    }
}

// A clip that cannot cut the mark it bounds is not kept.
//
// A writer that draws every glyph through a form of its own gives each one that form's bounding
// box as a clip, and the box is the glyph. Keeping such a clip costs a clipping pass per mark and
// cuts the antialiased fringe of the very shape it bounds, so it is dropped where it decides
// nothing and kept where it decides something.
#test
{
    let content  = "q 20 20 60 40 re W n 30 30 m 70 30 l 70 50 l 30 50 l h f Q q 20 20 20 20 re W n 10 10 m 90 10 l 90 60 l h f Q"
    let document = expect Document.decode(singlePagePdf("", cast([..] const u8, content), cast([..] const u8, ""), "[0 0 200 100]").toSlice())
    let page     = document.pages[0]

    var paths: Array!{*const Pdf.Item}
    for item in page.items where item.kind == .Path
    {
        paths.add(item)
    }

    Swag.require(paths.count == 2)

    // The first rectangle is inside its clip, so the clip decides nothing.
    Swag.require(not paths[0].itemClip().clipped)

    // The second triangle leaves its clip on every side, so the clip stays.
    Swag.require(paths[1].itemClip().clipped)
}

// Page labels number each range in its own style from its own start, after its prefix; a page
// before the first range keeps its position.
#test
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-labels-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)

    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "%PDF-1.7\n"))
    addObject(ref bytes, 1, "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [1 << /S /r >> 3 << /S /D /P (A-) >> 5 << /S /A /St 27 >> 6 << /P (Cover) >>] >> >>")
    addObject(ref bytes, 2, "<< /Type /Pages /Count 7 /Kids [3 0 R 3 0 R 3 0 R 3 0 R 3 0 R 3 0 R 3 0 R] >>")
    addObject(ref bytes, 3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 30] /Resources << >> >>")
    bytes.add(cast([..] const u8, "trailer\n<< /Root 1 0 R >>\n%%EOF\n"))
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = expect Reader.open(fileName)
    let labels = reader.loadPageLabels()
    Swag.require(labels.count == reader.pageCount() and labels.count == 7)
    Swag.require(labels[0] == "1" and labels[1] == "i" and labels[2] == "ii")
    Swag.require(labels[3] == "A-1" and labels[4] == "A-2" and labels[5] == "AA" and labels[6] == "Cover")
    Swag.require(Pdf.pageNumberText("R", 1994) == "MCMXCIV" and Pdf.pageNumberText("a", 53) == "aaa")
}

// Date strings preserve their offset and original precision through both writer entry points.
#test
{
    const Created  = "D:20261202175831+01'30'"
    const Modified = "D:202612"
    var source = Document.create()
    source.metadata.creationDate     = Created
    source.metadata.modificationDate = Modified
    source.addPage(Page.create(320, 240))

    let bytes   = expect source.encode()
    let decoded = expect Document.decode(bytes.toSlice())
    Swag.require(decoded.metadata.creationDate == Created and decoded.metadata.modificationDate == Modified)

    let fileName = Testing.tempFilePath("pdf-dates-", ".pdf")
    defer discard catch File.delete(fileName)
    expect decoded.save(fileName)
    var reader   = expect Reader.open(fileName)
    let metadata = reader.metadata()
    Swag.require(metadata.creationDate == Created and metadata.modificationDate == Modified)
}
