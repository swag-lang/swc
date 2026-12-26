#global public
#global namespace Pdf

using Core

// Stores the standard descriptive fields of a PDF document.
struct Metadata
{
    public
    {
        title:            String     // Document title.
        author:           String     // Person or organization that created the content.
        subject:          String     // Short description of the document.
        keywords:         String     // Search terms associated with the document.
        creator:          String     // Application that created the source content.
        producer:         String     // Application that wrote the PDF representation.
        creationDate:     String     // Original creation date in PDF date syntax, when present.
        modificationDate: String     // Stored modification date in PDF date syntax, when present.
    }
}

// Selects how a saved PDF indexes its indirect objects.
enum CrossReferenceFormat
{
    ClassicTable     // Writes the classic textual cross-reference table.
    Stream           // Writes a compact binary cross-reference stream.
}

internal func readXmpPacket(parser: *PdfParser, maxBytes = Swag.U64.Max)->Array!{u8} fail
    where ends parser
{
    let id = parser.dict(parser.catalogId, "Metadata")
    if id == InvalidNode or
       parser.nodes[id].kind != .Dictionary or
       parser.name(parser.dict(id, "Subtype")) != "XML"
    {
        return {}
    }

    return try parser.decodeStream(id, maxOutputSize: maxBytes)
}

// Owns an editable PDF document.
struct Document
{
    public
    {
        metadata: Metadata     // Descriptive document fields.
        uriBase:  String       // Optional base URI for relative link targets.

        // The catalog's optional XMP packet, including its original encoding and padding.
        // Encoding the document writes these bytes verbatim alongside the Info dictionary.
        xmpPacket:      Array!{u8}
        outline:        Array!{OutlineEntry}     // Bookmarks in depth-first order with levels starting at one.
        readonly pages: Array!{Page}             // Pages in display order.
    }
}

impl Document
{
    // Creates an empty PDF document.
    func create()->Document => {}

    // Decodes one complete PDF byte buffer.
    //
    // The document copies all content it retains. The input may be released after
    // this function returns. Eligible image and font streams and explicit page labels are
    // retained for saving.
    // The document retains URI and local page link targets as data. The optional `password`
    // is borrowed as in [[Gui.Pdf.Reader.open]]. Embedded executable content is ignored.
    func decode(bytes: [..] const u8, password: [..] const u8 = [])->Document fail
    {
        return try decodeDocument(bytes, password)
    }

    // Loads and decodes every page of a PDF file.
    //
    // Eligible image and font streams, explicit page labels, and supported link targets are
    // retained for saving.
    // Use [[Gui.Pdf.Reader.open]] when pages should be decoded on demand.
    // The optional `password` is borrowed as in [[Gui.Pdf.Reader.open]].
    func load(fileName: string, password: [..] const u8 = [])->Document fail
    {
        var reader = #move try Reader.open(fileName, password: password)
        reader.parser.retainEncodedStreams = true
        var result = Document.create()
        result.metadata = reader.metadata()
        result.uriBase  = #move reader.uriBase()
        catch { result.xmpPacket = #move try reader.loadXmpPacket() }
        result.outline = #move readOutline(ref reader.parser, reader.sources.toSlice(), ref reader.destinations, retainUntitled: true)
        let labels = readPageLabelRanges(ref reader.parser)
        var labelCursor: u64
        for index in reader.pageCount()
        {
            var page = #move try reader.loadPage(index, includeLinks: true)
            if not labels.isEmpty()
            {
                page.label = #move readPageLabel(labels.toSlice(), index, ref labelCursor)
            }

            result.addPage(#move page)
        }

        return result
    }

    // Appends a page and transfers its owned content into the document.
    mtd addPage(page: #move Page)
        where ends .pages
        where drops Page
    {
        Swag.assert(page.width > 0 and
                    page.height > 0 and
                    Math.isFinite(page.width) and
                    Math.isFinite(page.height),
                    "invalid page dimensions")
        .pages.add(#move page)
    }

    // Removes the page at `index` and preserves the order of the remaining pages.
    //
    // Links to the removed page are removed. A bookmark to the removed page keeps its title and
    // children. Links and bookmarks to later pages follow their destinations.
    mtd removePage(index: u64)
        where ends .pages
    {
        Swag.assert(index < .pages.count, "page index out of range")
        .pages.removeAtOrdered(index)
        for ref entry in .outline where entry.pageIndex != Swag.U64.Max
        {
            if entry.pageIndex == index
            {
                entry.pageIndex = Swag.U64.Max
                entry.position  = {}
            }
            else if entry.pageIndex > index
            {
                entry.pageIndex -= 1
            }
        }

        for ref page in .pages
        {
            page.removeLinkDestination(index)
        }
    }

    // Returns a mutable borrowed page for editing.
    //
    // The pointer remains valid until a page is added to or removed from the document.
    mtd editPage(index: u64)->*Page
    {
        Swag.assert(index < .pages.count, "page index out of range")
        return ref .pages[index]
    }

    // Encodes the complete document as PDF 1.7 bytes.
    //
    // Bookmark levels describe a depth-first outline starting at one. A destination may be omitted.
    //
    // The writer emits a deterministic classic cross-reference table and Flate
    // compressed content and image streams. It preserves eligible image and font
    // streams in their source format. Text uses the standard PDF faces and Windows-1252. For
    // decoded runs outside that encoding, the writer can preserve an embedded
    // horizontal CID TrueType font and its character map. Other unsupported text fails.
    mtd const encode()->Array!{u8} fail
    {
        return try encodeDocument(me, .ClassicTable)
    }

    // Encodes the complete document as PDF 1.7 bytes with the selected cross-reference format.
    //
    // The stream format reduces the index size for documents with many objects.
    mtd const encode(format: CrossReferenceFormat)->Array!{u8} fail
    {
        return try encodeDocument(me, format)
    }

    // Encodes and writes the complete document to `fileName`.
    mtd const save(fileName: string) fail
    {
        try saveDocument(me, fileName, .ClassicTable)
    }

    // Encodes and writes the complete document to `fileName` with the selected cross-reference format.
    mtd const save(fileName: string, format: CrossReferenceFormat) fail
    {
        try saveDocument(me, fileName, format)
    }
}
