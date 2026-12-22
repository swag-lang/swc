#global public
#global namespace Pdf

using Core, Pixel

internal struct PageSource
{
    objectId:    u32
    resourcesId: u32
    mediaBoxId:  u32
    cropBoxId:   u32
    rotate:      s64     // Clockwise degrees the document turns the page by.
    turn:        s64     // Clockwise degrees the reader adds for display.
}

internal impl PageSource
{
    // Returns the rotation the page is shown through: the document's own, then the reader's.
    mtd const displayRotate()->s64 => .rotate + .turn
}

// Stores a page-local boundary in the PDF's bottom-left user coordinates.
struct PageBox
{
    public
    {
        left:   f64     // Lower horizontal coordinate.
        bottom: f64     // Lower vertical coordinate.
        right:  f64     // Upper horizontal coordinate.
        top:    f64     // Upper vertical coordinate.
    }
}

impl PageBox
{
    // Returns true when the boundary has no area.
    mtd const isEmpty()->bool => not (.left < .right and .bottom < .top)
}

// Stores the PDF page's source boxes and displayed dimensions.
struct PageGeometry
{
    public
    {
        mediaBox:    Math.Rectangle     // Resolved MediaBox in the PDF's bottom-left user coordinates.
        cropBox:     Math.Rectangle     // Explicit or inherited CropBox in the same coordinates when hasCropBox is true.
        hasCropBox:  bool               // Whether the page contains or inherits a valid CropBox.
        displaySize: Math.Point         // Width and height in points after intersecting the boxes and applying the page and reader rotations.
        bleedBox:    PageBox            // Page-local BleedBox, or an empty boundary when absent or invalid.
        trimBox:     PageBox            // Page-local TrimBox, or an empty boundary when absent or invalid.
        artBox:      PageBox            // Page-local ArtBox, or an empty boundary when absent or invalid.
    }
}

// An encrypted document needs a user password, or did not accept the one supplied.
struct PasswordError
{
    public using base: Swag.BaseError     // Embedded base state.
    public rejected:   bool     // True when a supplied password did not authenticate.
}

// A PDF read stopped because its calling task was cancelled ([[Swag.isCancelled]]).
struct DecodeCancelledError
{
    public using base: Swag.BaseError     // Embedded base state.
}

internal func checkDecodeCancellation(enabled = true) fail
{
    if enabled and Swag.isCancelled()
    {
        fail DecodeCancelledError{"PDF decoding was cancelled"}
    }
}

private struct ReaderSnapshotStorage
{
    allocator:  maybe Swag.IAllocator
    references: s64 = 1
    region:     File.MappedRegion
}

internal struct ReaderSnapshot
{
    private storage: maybe *ReaderSnapshotStorage
}

internal impl ReaderSnapshot
{
    func create(region: #move File.MappedRegion)->ReaderSnapshot
    {
        let allocator = Swag.getContext().allocator
        let storage   = Memory.new!{ReaderSnapshotStorage}(allocator)
        storage.allocator = allocator
        storage.region    = #move region
        return {storage}
    }

    mtd opPostCopy()
    {
        if let storage = .storage
        {
            Atomic.add(ref storage.references, 1)
        }
    }

    mtd opDrop()
    {
        if let storage = .storage where Atomic.add(ref storage.references, -1) == 1
        {
            let allocator = storage.allocator
            Memory.delete(storage, allocator)
        }

        .storage = null
    }

    mtd const bytes()->[..] const u8 => .storage!.region.bytes()
}

// Owns the authentication needed to reopen the same snapshot independently.
internal struct ReaderAuthentication
{
    encryptionRevision:  s64
    encryptionKey:       [32] u8
    encryptionKeyLength: u64
    encryptionMethod:    String
    stringEncryption:    String
    encryptMetadata:     bool
}

internal impl ReaderAuthentication
{
    mtd opDrop() { Crypto.secureClear(.encryptionKey) }
}

// A reader's immutable inputs. A worker can keep these after the view releases its reader.
internal struct ReaderSource
{
    snapshot:       ReaderSnapshot
    fileName:       String
    authentication: ReaderAuthentication
    quarterTurns:   u32     // The added turn of [[Gui.Pdf.Reader.setRotation]].
}

internal impl ReaderSource
{
    mtd const open()->Reader fail
    {
        var result: #returntype
        result.sourceFileName = .fileName
        result.snapshot       = .snapshot
        result.parser.bytes   = result.snapshot.bytes()
        try indexDocument(ref result.parser, ref result.documentMetadata, ref result.sources, authenticated: ref .authentication)
        result.setRotation(.quarterTurns)
        return result
    }
}

// Owns a mapped PDF snapshot and decodes its pages on demand.
//
// Opening indexes the object and page trees but does not decompress page content, images, or
// fonts. Each call to [[Gui.Pdf.Reader.loadPage]] returns an independent owned page; releasing that
// page releases its decoded resources without affecting this reader. Pages can share immutable
// image pixels while each page holds its own reference.
#[Swag.Opaque, Swag.NoCopy]
struct Reader
{
    // The parser retains slices into the mapped region, so the mapping is owned for the complete
    // reader lifetime.

    internal
    {
        documentMetadata: Metadata
        sourceFileName:   String
        snapshot:         ReaderSnapshot
        parser:           PdfParser
        sources:          Array!{PageSource}
        quarterTurns:     u32
        destinations:     DestinationResolver
    }
}

impl Reader
{
    // Copies a PDF file to temporary storage, maps the copy, and indexes its pages.
    //
    // The source is released before returning, so it can be overwritten or replaced while pages
    // remain readable. Temporary disk storage lasts until the reader is released.
    // Page streams and resources are decoded only by [[Gui.Pdf.Reader.loadPage]]. `password`
    // supplies the user credential as UTF-8 bytes for supported Standard security handlers.
    // [[Gui.Pdf.PasswordError]] distinguishes a needed or rejected password. Unsupported
    // encryption fails with [[Core.Errors.UnsupportedFormatError]]. The reader keeps only the
    // derived document key; embedded executable content is ignored.
    // `snapshotProgress` observes just the copy and may stop it with
    // [[Core.File.SnapshotCopyCancelledError]] before indexing. A cancelled calling task may fail
    // with [[Gui.Pdf.DecodeCancelledError]] during indexing.
    func open(fileName: string, snapshotProgress: maybe File.SnapshotCopyProgress = null, password: [..] const u8 = [])->Reader fail
    {
        var file   = #move try File.MappedFile.openSnapshot(fileName, progress: snapshotProgress)
        var region = #move try file.mapAll()
        var result: #returntype
        result.sourceFileName = fileName
        result.snapshot       = ReaderSnapshot.create(#move region)
        result.parser.bytes   = result.snapshot.bytes()
        try indexDocument(ref result.parser, ref result.documentMetadata, ref result.sources, password: password)
        return result
    }

    // Opens an independent reader on the same immutable document snapshot.
    //
    // The returned reader owns its snapshot reference and mutable parser state. It reuses any
    // authentication already established and never reopens the source path or borrows a password.
    // It shows the pages through the same [[Gui.Pdf.Reader.setRotation]] turn.
    // A cancelled calling task may fail with [[Gui.Pdf.DecodeCancelledError]].
    mtd const fork()->Reader fail
    {
        let source = .source()
        return try source.open()
    }

    internal mtd const source()->ReaderSource
    {
        var authentication: ReaderAuthentication
        authentication.encryptionRevision  = .parser.encryptionRevision
        authentication.encryptionKey       = .parser.encryptionKey
        authentication.encryptionKeyLength = .parser.encryptionKeyLength
        authentication.encryptionMethod    = .parser.encryptionMethod
        authentication.stringEncryption    = .parser.stringEncryption
        authentication.encryptMetadata     = .parser.encryptMetadata
        return {.snapshot, .sourceFileName, #move authentication, .quarterTurns}
    }

    // Returns the path the document was opened from.
    mtd const fileName()->string => .sourceFileName.toString()

    // Returns the document's descriptive fields.
    mtd const metadata()->Metadata => .documentMetadata

    // Returns the catalog's owned XMP packet without decoding page contents.
    //
    // An absent packet returns an empty array. A present stream is decoded to its original XML bytes.
    // When `maxBytes` is supplied, the stored and decoded bytes must fit that limit and the stream
    // may be unfiltered or use a single Flate filter.
    mtd loadXmpPacket(maxBytes = Swag.U64.Max)->Array!{u8} fail
    {
        return try readXmpPacket(ref .parser, maxBytes)
    }

    // Returns the owned base URI for relative link targets, or an empty string if none is set.
    mtd uriBase()->String => readUriBase(ref .parser)

    // Returns the number of pages found in the page tree.
    mtd const pageCount()->u64 => .sources.count

    // Turns every page read from now on by `quarterTurns` clockwise quarter turns, taken modulo
    // four, on top of the rotation the document gives it.
    //
    // The document is not changed. The turn applies to page sizes, page content, renders and link
    // bounds. Bookmark, link and named destinations keep the position they have on the page as the
    // document rotates it, whatever the turn, and so do inventory bounds. Page text does not
    // depend on the turn either.
    mtd setRotation(quarterTurns: u32)
    {
        .quarterTurns = quarterTurns % 4
        for ref source in .sources
        {
            source.turn = cast(s64, .quarterTurns) * 90
        }
    }

    // Returns the clockwise quarter turns [[Gui.Pdf.Reader.setRotation]] adds, from 0 to 3.
    mtd const rotation()->u32 => .quarterTurns

    // Returns owned bookmarks and their local destinations without decoding page content.
    //
    // Direct destinations, named destinations, and local GoTo actions are resolved. Entries
    // without a usable local destination retain their hierarchy and have `pageIndex` set to `Swag.U64.Max`.
    // An absent outline returns an empty array; cycles in damaged outline and name trees are ignored.
    mtd loadOutline()->Array!{OutlineEntry} => readOutline(ref .parser, .sources.toSlice(), ref .destinations)

    // Returns the label assigned to each page by the document.
    //
    // Each range in the `/PageLabels` number tree can have a prefix and its own decimal, Roman or
    // alphabetic numbering. Returns an empty array if the document has no labels. Pages preceding
    // the first range use their one-based position.
    mtd loadPageLabels()->Array!{String}
    {
        var result: #returntype
        let ranges = readPageLabelRanges(ref .parser)
        if ranges.isEmpty()
        {
            return result
        }

        result.reserve(.sources.count)
        var cursor: u64
        for index in .sources.count
        {
            let entry = #move readPageLabel(ranges.toSlice(), index, ref cursor)
            if entry.style == .Automatic
            {
                result.add(Format.toString("%", index + 1))
                continue
            }

            var label = #move entry.prefix
            label += pageNumberText(pageLabelStyleName(entry.style), entry.number)
            result.add(#move label)
        }

        return result
    }

    // Decodes and returns the page at zero-based `index`.
    //
    // The returned page owns its content and remains valid after this reader is released.
    // `includeLinks` reads passive link annotations into the page. Use
    // [[Gui.Pdf.Reader.loadPageLinks]] to read them independently of page content.
    // `allowPartial` keeps the readable part of a page: an image, form, font, annotation
    // appearance or stretch of content stream that cannot be decoded is skipped and described in
    // [[Gui.Pdf.Page.omissions]] instead of failing the page. A page whose geometry cannot be
    // resolved still fails. Without it the first decoding failure is reported. Partial reads
    // also diagnose visual fallbacks such as a substitute font or an unsupported shading.
    // An out-of-range index reports [[Core.Errors.BadParameterError]]. A cancelled calling task
    // fails with [[Gui.Pdf.DecodeCancelledError]], including when partial pages are allowed.
    mtd loadPage(index: u64, includeLinks = false, allowPartial = false)->Page fail
    {
        if index >= .sources.count
        {
            fail Errors.BadParameterError{"PDF page index exceeds the document page count"}
        }

        let previousPartial = .parser.keepPartial
        .parser.keepPartial = allowPartial
        defer .parser.keepPartial = previousPartial
        let source = .sources[index]
        var page: Page
        if includeLinks
        {
            page = #move try decodePage(ref .parser, source, .Complete, .sources.toSlice(), ref .destinations)
        }
        else
        {
            page = #move try decodePage(ref .parser, source, .Complete)
        }

        page.decodedAllocator = Swag.getContext().allocator
        return #move page
    }

    // Returns the page's owned link annotations without decoding its content.
    //
    // Direct and named local destinations become page-space positions. URI references and
    // unsupported targets are exposed as data. An out-of-range index reports
    // [[Core.Errors.BadParameterError]].
    mtd loadPageLinks(index: u64)->Array!{PageLink} fail
    {
        if index >= .sources.count
        {
            fail Errors.BadParameterError{"PDF page index exceeds the document page count"}
        }

        let source = .sources[index]
        let region = try pageBox(ref .parser, source.objectId, source.mediaBoxId, source.cropBoxId, source.displayRotate())
        return decodePageLinks(ref .parser, source.objectId, region, .sources.toSlice(), ref .destinations)
    }

    // Renders the page at zero-based `index` directly to an owned CPU image.
    //
    // Checks the raster limits in `options` before decoding the page content. Enable
    // [[Gui.Pdf.RenderOptions.reduceJpeg2000Images]] to decode suitable JPEG 2000 images at
    // the native resolution level required by the raster. The reader keeps these previews
    // in a separate, bounded cache. When working with editable pages, call [[Gui.Pdf.Reader.loadPage]].
    mtd renderPage(index: u64, options: RenderOptions = {})->Image fail
    {
        let size     = try .pageSize(index)
        let bounds   = try checkRasterBounds(size.x, size.y, options)
        let previous = .parser.jpxPreviewScale
        .parser.jpxPreviewScale = options.reduceJpeg2000Images ? options.scale : 0_f32
        defer .parser.jpxPreviewScale = previous
        var page = #move try .loadPage(index)
        return try renderPageRaster(ref page, options, bounds)
    }

    // Returns the size of the page at zero-based `index`, in PDF points, without decoding it.
    //
    // The size is the displayed region — the MediaBox intersected with the CropBox — turned by
    // the page's rotation. It costs the page's own attributes and nothing else, so a viewer can
    // lay a whole document out before a single page is decoded. An out-of-range index reports
    // [[Core.Errors.BadParameterError]].
    mtd pageSize(index: u64)->Math.Point fail
    {
        let region = try .pageRegion(index)
        return region.displayedSize()
    }

    // Returns the source boxes and displayed dimensions of the page at zero-based `index`.
    //
    // The query reads only the page attributes and keeps the authored box coordinates.
    // The MediaBox and CropBox may be inherited. BleedBox, TrimBox, and ArtBox are page-local
    // and stay empty when the page has no valid entry. An out-of-range index reports
    // [[Core.Errors.BadParameterError]].
    mtd pageGeometry(index: u64)->PageGeometry fail
    {
        let region = try .pageRegion(index)
        let pageId = .sources[index].objectId
        return {mediaBox: region.mediaBox,
                cropBox: region.cropBox,
                hasCropBox: region.hasCropBox,
                displaySize: region.displayedSize(),
                bleedBox: .optionalPageBox(pageId, "BleedBox"),
                trimBox: .optionalPageBox(pageId, "TrimBox"),
                artBox: .optionalPageBox(pageId, "ArtBox")}
    }

    private mtd optionalPageBox(pageId: u32, name: string)->PageBox
    {
        let boxId = .parser.dict(pageId, name)
        if boxId == InvalidNode or
           .parser.nodes[boxId].kind != .Array or
           .parser.nodes[boxId].values.count != 4
        {
            return {}
        }

        var points: [4] f64
        for item, index in .parser.nodes[boxId].values
        {
            let id = .parser.resolve(item)
            if id == InvalidNode or (.parser.nodes[id].kind != .Integer and .parser.nodes[id].kind != .Real)
            {
                return {}
            }

            points[index] = .parser.number(id)
            if not Math.isFinite(points[index])
            {
                return {}
            }
        }

        return {left: Math.min(points[0], points[2]),
                bottom: Math.min(points[1], points[3]),
                right: Math.max(points[0], points[2]),
                top: Math.max(points[1], points[3])}
    }

    private mtd pageRegion(index: u64)->PageRegion fail
    {
        if index >= .sources.count
        {
            fail Errors.BadParameterError{"PDF page index exceeds the document page count"}
        }

        let source = .sources[index]
        return try pageBox(ref .parser, source.objectId, source.mediaBoxId, source.cropBoxId, source.displayRotate())
    }

    // Lists the annotations, attachments, form fields, layers, signatures, script actions and
    // permissions of the document.
    //
    // The listing is read-only and passive: no action runs, no script is read, no attachment or
    // image is decoded, and signatures are reported as stored without being verified. It reads
    // the page tree, annotation lists, the catalog and the form, so it costs a page's attributes
    // rather than its content. Each list holds at most [[Gui.Pdf.Inventory.MaxEntries]] entries.
    mtd loadInventory()->Inventory => readInventory(ref .parser, .sources.toSlice())

    // Lists the image XObjects the page at zero-based `index` can paint, including those of its
    // forms, without decoding any pixel.
    //
    // An out-of-range index reports [[Core.Errors.BadParameterError]].
    mtd loadPageImages(index: u64)->Array!{PageImage} fail
    {
        if index >= .sources.count
        {
            fail Errors.BadParameterError{"PDF page index exceeds the document page count"}
        }

        return readPageImages(ref .parser, .sources[index])
    }

    // Returns the data of an embedded file, exactly as stored once its stream filters are undone.
    //
    // `maxBytes` bounds the stored and decoded size; with a bound the stream may be unfiltered or
    // use a single Flate filter. The file is returned as data and is never opened or run.
    mtd readAttachment(attachment: Attachment, maxBytes = Swag.U64.Max)->Array!{u8} fail
    {
        let node = .parser.objectNode(attachment.streamNumber, 0)
        if node == InvalidNode or .parser.nodes[node].kind != .Dictionary
        {
            fail Errors.InvalidFormatError{"PDF attachment stream is missing"}
        }

        return try .parser.decodeStream(node, maxOutputSize: maxBytes)
    }

    // Returns an image XObject's stream as the file stores it.
    //
    // General-purpose filters such as Flate are undone; a DCT or JPX image codec is kept, so the
    // bytes of a JPEG or JPEG 2000 image are the complete original file. Other encodings return the
    // stored sample data, which is not an image file by itself.
    mtd readImageStream(image: PageImage)->ImageStream fail
    {
        let node = .parser.objectNode(image.objectNumber, 0)
        if image.objectNumber == 0 or node == InvalidNode or .parser.nodes[node].kind != .Dictionary
        {
            fail Errors.InvalidFormatError{"PDF image stream is missing"}
        }

        var result: #returntype
        result.encoding = imageEncoding(ref .parser, node)
        result.bytes    = #move try .parser.decodeStream(node, stopAtImageCodec: true)
        return #move result
    }

    // Returns the text of the page at zero-based `index`, in reading order.
    //
    // Text painted invisibly remains searchable, including stored OCR text behind scans.
    // Lines run from top to bottom and words from left to right, one space per word gap and one
    // line feed per line break, whatever order the file painted them in: the shape a search or a
    // copy expects. Only the text is decoded, with no image, path, or mask, so a page costs a
    // fraction of [[Gui.Pdf.Reader.loadPage]]; and the result is byte for byte the text that
    // page indexes once displayed, so an offset found here locates the same characters there.
    // Optional content follows the document's default screen configuration. With
    // `allowPartial`, readable text can be returned from a page with damaged content; a
    // damaged page with no recoverable text still fails.
    // An out-of-range index reports [[Core.Errors.BadParameterError]]. A cancelled calling task
    // fails with [[Gui.Pdf.DecodeCancelledError]].
    mtd loadPageText(index: u64, allowPartial = false)->String fail
    {
        if index >= .sources.count
        {
            fail Errors.BadParameterError{"PDF page index exceeds the document page count"}
        }

        let previousPartial = .parser.keepPartial
        .parser.keepPartial = allowPartial
        defer .parser.keepPartial = previousPartial

        var page = #move try decodePage(ref .parser, .sources[index], .TextOnly)
        var text = TextIndex.build(ref page, includeRuns: false)
        try checkDecodeCancellation()
        if text.text.isEmpty() and not page.omissions.isEmpty()
        {
            fail Errors.InvalidFormatError{Errors.mkString(page.omissions[0].message.toString())}
        }

        return #move text.text
    }
}

// Formats `number` using a page-label range's numbering style.
//
// `D` is decimal, `R` and `r`
// Roman, `A` and `a` letters repeated past Z (AA, BB...). Any other style, or none, writes nothing:
// the label is its prefix alone.
func pageNumberText(style: string, number: u64)->String
{
    var result: String
    switch style
    {
    case "D":
        result = Format.toString("%", number)

    case "R", "r":
        const Values: [13] u64    = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1]
        const Upper:  [13] string = ["M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"]
        const Lower:  [13] string = ["m", "cm", "d", "cd", "c", "xc", "l", "xl", "x", "ix", "v", "iv", "i"]
        var rest = Math.min(number, 3999)
        for value, index in Values
        {
            while rest >= value
            {
                result += style == "R" ? Upper[index] : Lower[index]
                rest   -= value
            }
        }

    case "A", "a":
        if not number
        {
            return result
        }

        let letter = cast(u8, (number - 1) % 26) + (style == "A" ? 'A'_u8 : 'a'_u8)
        for (number - 1) / 26 + 1
        {
            result += cast(rune, letter)
        }
    }

    return result
}
