#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A search reads a page's text without decoding its images, paths and masks, and what it reads
// is byte for byte what the displayed page indexes, so a match found in one lands on the same
// characters of the other. Slides carry the images and forms, the PDFBox fixtures the form
// XObject and the photograph.
#test
{
    const fixtures: [4] string = ["llvm-polly-impact-2011-slides.pdf", "llvm-polly-kernelgen-ncar-2012-slides.pdf", "pdfbox-form-xobject.pdf", "pdfbox-jpeg-rgb.pdf"]
    var indexed = 0_u64
    for name in fixtures
    {
        let path   = guiTestFixturePath(name)
        var reader = expect Reader.open(path.toString())
        Swag.require(reader.fileName() == path.toString())
        for pageIndex in reader.pageCount()
        {
            var page  = expect reader.loadPage(pageIndex)
            let index = TextIndex.build(ref page)
            let text  = expect reader.loadPageText(pageIndex)
            Swag.require(text == index.text)
            if not text.isEmpty()
            {
                indexed += 1
            }
        }
    }

    Swag.require(indexed > 40)
    var reader = expect Reader.open(guiTestFixturePath("pdfbox-jpeg-rgb.pdf"))
    var rangeErrorOutcome: Swag.Error
    var overflow: #decltype(expect reader.loadPageText(reader.pageCount()))
    catch { overflow = try reader.loadPageText(reader.pageCount()) } into rangeErrorOutcome
    let rangeError = rangeErrorOutcome.value()
    Swag.require(rangeError != null and overflow.isEmpty())
}

// PDF permits rendering-only TrueType subsets to omit standalone `name` and `post` metadata.
// Object 103 is such a DejaVu Sans subset; its Identity-H CIDs must address its glyphs directly.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("llvm-polly-impact-2011-slides.pdf"))
    var page   = expect reader.loadPage(5)
    var found  = false
    for font in page.fonts where font.programBytes().count == 11_148
    {
        let typeface = expect TypeFace.create("FKFJSD+DejaVuSans", font.programBytes())
        Swag.require(typeface.familyName() == "FKFJSD+DejaVuSans")
        Swag.require(font.identityGlyphs)
        found = true
        break
    }

    Swag.require(found)
}

// Page sizing only needs the boxes. Leave an indirect leaf resource unread until a page loads.
#test
{
    var reader = expect Reader.open(guiTestFixturePath("llvm-polly-grosser-diploma-thesis.pdf").toString())
    let source = reader.sources[0]
    let raw    = reader.parser.dictRaw(source.objectId, "Resources")
    Swag.require(raw != InvalidNode and reader.parser.nodes[raw].kind == .Reference)
    let number = reader.parser.nodes[raw].reference
    Swag.require(reader.parser.objects.tryFind(number) == null)
    let size = expect reader.pageSize(0)
    Swag.require(reader.parser.objects.tryFind(number) == null)

    let page = expect reader.loadPage(0)
    Swag.require(not page.items.isEmpty())
    Swag.require(page.width == size.x and page.height == size.y)
    Swag.require(reader.parser.objects.tryFind(number) != null)
}
