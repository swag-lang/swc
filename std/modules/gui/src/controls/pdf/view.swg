#global public

using Core, Pixel

// Selects how [[Gui.PdfView.findTextMatches]] compares document text.
struct PdfTextSearchOptions
{
    public
    {
        comparison = Utf8.ComparisonType.Latin1NoCase     // Text comparison, case-insensitive by default.
        wholeWord:         bool     // Whether word characters may touch either side of a match.
        regularExpression: bool     // Whether the query uses regular-expression syntax.
    }
}

// Identifies one text match in a PDF document.
struct PdfTextMatch
{
    public
    {
        pageIndex:  u64     // Zero-based page containing the match.
        byteOffset: u64     // UTF-8 byte offset in that page's indexed text.
        byteLength: u64     // UTF-8 byte length of the match.
    }
}

// Selects how the pages of a document are laid out in the viewport.
enum PdfPageLayout
{
    Continuous           // Every page in one column, scrolled as a single document.
    Single               // One page at a time, the way a slide is shown.
    Facing               // Two pages side by side at a time, the way an open book is shown.
    ContinuousFacing     // Pairs of pages side by side, scrolled as a single document.
}

// Selects what a page is scaled to when the viewport changes.
enum PdfZoomMode
{
    FitPage      // The whole page fits inside the viewport.
    FitWidth     // The page's width fits the viewport's width.
    Free         // The scale [[Gui.PdfView.setZoom]] set is kept, whatever the viewport does.
}

// A place in a PDF document, with the scale it was read at.
//
// Capture with [[Gui.PdfView.readingPosition]] and restore with
// [[Gui.PdfView.restoreReadingPosition]]. It holds no view or document pointers and may outlive
// the view. It names a place in the same unchanged document only; it is not a persistent
// serialization format. A default value has no location.
struct PdfReadingPosition
{
    public
    {
        pageIndex: u64         = Swag.U64.Max     // Zero-based page, or `Swag.U64.Max` when there is no place.
        point:     Math.Point                     // Point of that page at the viewport's top-left corner, in page points as [[Gui.Pdf.OutlineEntry.position]].
        zoomMode:  PdfZoomMode = .FitPage         // What the page was scaled to.
        zoom:      f32         = 1                // Scale in force when `zoomMode` is [[Gui.PdfZoomMode.Free]].
        gapOffset: f32                            // Distance past the page's bottom in the gap before the next page, in logical units.
    }
}

impl PdfReadingPosition
{
    // Reports whether this value contains a captured place.
    mtd const isValid()->bool => .pageIndex != Swag.U64.Max
}

// One position in a document's text: a page, and a byte offset in that page's text.
internal struct PdfTextPosition
{
    pageIndex = Swag.U64.Max     // Zero-based page, or `Swag.U64.Max` when there is no position.
    offset: u64     // UTF-8 byte offset in that page's indexed text.
}

impl PdfTextPosition
{
    // Reports whether this position names a place in a document.
    mtd const isValid()->bool => .pageIndex != Swag.U64.Max

    // Reports whether this position comes before `other` in reading order.
    mtd const isBefore(other: PdfTextPosition)->bool
    {
        if .pageIndex != other.pageIndex
        {
            return .pageIndex < other.pageIndex
        }

        return .offset < other.offset
    }

    // Reports whether both positions name the same byte of the same page.
    mtd const opEquals(other: PdfTextPosition)->bool => .pageIndex == other.pageIndex and .offset == other.offset
}

// Pages laid out side by side: one page, or the two of a spread.
internal struct PdfPageRow
{
    first:  u64     // Zero-based first page.
    count:  u64     // How many pages the row holds.
    start:  f32     // Height of the rows before it, in PDF points.
    height: f32     // Height of its tallest page, in PDF points.
    width:  f32     // Width of its widest page, in PDF points.
}

impl PdfPageRow
{
    // Returns the last page of the row.
    mtd const last()->u64 => .first + .count - 1
}

// A click tracks the annotation's source identity while decoded pages can be evicted.
internal struct PdfLinkPress
{
    pageIndex: u64 = Swag.U64.Max
    linkIndex: u64
    point:     Math.Point
}

// The surface a [[Gui.PdfView]] draws its pages on.
internal struct PdfCanvas
{
    using wnd: Wnd

    late owner: *PdfView

    omissionTipPage:  u64 = Swag.U64.Max
    omissionTipIndex: u64
}

// Displays a PDF document the way a reader scrolls one: every page in one column, decoded as it comes into view.
//
// The document's page sizes are read from its page tree when it opens, so the whole column is
// laid out and scrollable before a single page is decoded. A page is then decoded on a worker as
// the viewport reaches it, and a small number of pages around the viewport stay decoded, so
// scrolling, turning a page, or revealing a search hit never decodes on the thread that draws.
// A page that has not arrived yet shows as the paper it will be, at the exact place and size it
// will occupy, so nothing moves under the reader when it lands.
//
// The application renderer draws at the current zoom and monitor scale. A magnified page
// that extends beyond the viewport retains visible tiles for scrolling. Each decoded page
// also retains its uploaded images, typefaces, and path tessellations.
//
// The wheel scrolls the document, `Ctrl` alone and the wheel zoom around the pointer, dragging pans,
// a double click toggles between fitted and actual size, and the arrow, page, `Home` and `End` keys
// move through the document. [[Gui.PdfView.setPageLayout]] switches to one page at a time, and
// [[Gui.PdfView.zoomToFit]], [[Gui.PdfView.zoomToFitWidth]] and [[Gui.PdfView.actualSize]] select
// what a page is scaled to. Local link clicks are offered to the host through
// [[Gui.PdfView.sigLocalLinkActivated]]. Embedded actions, scripts, and forms are never executed.
//
// The document's text can be worked with: a drag over words selects them across page boundaries,
// a double click takes the word, `Ctrl+C` and the right-click menu copy the selection, and
// [[Gui.PdfView.findText]] searches the whole document and reveals what it finds. A search reads
// the document's text, which is extracted once per document on a worker, text alone and none of
// the images a page carries, so it never waits for the whole document to decode.
//
// ```swag
// let view = PdfView.create(parent)
// try view.open("document.pdf")
// view.zoomToFitWidth()
// ```
#[Swag.ReflectPublic]
struct PdfView
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigPageChanged: SigArray!{func||(*Wnd)}             // Emitted after the page the viewport shows changes.
        sigZoomChanged: SigArray!{func||(*Wnd)}             // Emitted after the effective zoom changes.
        sigRenderError: SigArray!{func||(*Wnd, string)}     // Emitted when a page cannot be decoded or painted.
        sigScrolled:    SigArray!{func||(*Wnd)}             // Emitted after the document moved under the view.

        // Emitted with the page index when a decoded page leaves out content it could not
        // represent, or could not be read at all. [[Gui.PdfView.pageOmissions]] describes it.
        sigPageOmitted:   SigArray!{func||(*Wnd, u64)}
        sigTextExtracted: SigArray!{func||(*Wnd)}     // Emitted once the document's text has been extracted, when [[Gui.PdfView.textCoverage]] can answer.

        // Emitted on a click on a visible local link, with the destination page index and point
        // in page coordinates as in [[Gui.PdfView.showPosition]]. The host chooses how
        // to navigate. URI and unsupported annotations never emit this signal.
        sigLocalLinkActivated: SigArray!{func||(*Wnd, u64, Math.Point)}

        readonly
        {
            zoom:      f32 = 1                            // Requested logical units per PDF point in free zoom mode.
            zoomMode       = PdfZoomMode.FitPage          // What a page is scaled to when the viewport changes.
            pageLayout     = PdfPageLayout.Continuous     // How the document's pages are laid out.
            coverPage: bool                               // Whether the first page of a facing layout stands alone, as a cover does.
            rotation:  u32                                // Clockwise quarter turns added to every page, from 0 to 3.
            pageIndex: u64                                // Zero-based page the viewport shows.
        }
    }

    late
    {
        scroll: *ScrollWnd
        canvas: *PdfCanvas
    }

    // The document, and the geometry of every one of its pages read from the page tree. A page's
    // place in the column is one multiplication away from the cumulative heights, whatever the
    // scale, so laying the document out costs no decode.
    reader:      Pdf.Reader
    hasDocument: bool
    pageSizes:   Array!{Math.Point}
    pageRows:    Array!{PdfPageRow}     // The pages as the layout groups them, in page order.
    rowOfPage:   Array!{u32}            // Index in `pageRows` of each page's row.
    widestPage:  f32
    tallestPage: f32

    // The decoded pages, and the worker that decodes them.
    cache: PdfPageCache

    // One failing page reports through `sigRenderError` once, not once per frame.
    reportedPaintError: bool

    // The scale `sigZoomChanged` last carried. A fitted document changes scale whenever the
    // viewport does, and a host showing the zoom has no other way to learn about it.
    reportedZoom: f32 = 1

    isPanning:   bool
    lastPointer: Math.Point
    linkPress:   PdfLinkPress
    zoomTimer:   maybe *Timer

    // The reader's selection, as positions in the document's text. The anchor is where the press
    // landed and the caret follows the pointer, so either end may come first.
    selAnchor:  PdfTextPosition
    selCaret:   PdfTextPosition
    selecting:  bool
    regionCopy: PdfRegionCopy

    // Where the running search resumes: the page and the offset just past the last hit.
    searchQuery:  String
    searchPage:   u64
    searchOffset: u64

    // A match to bring into view once the page carrying it has been decoded.
    pendingReveal: bool

    // The text of every page, extracted on a worker the first time a search asks for it and kept
    // until the document closes.
    documentText: Pdf.DocumentText

    // How finely one resident page's geometry is being raised, and the lock that keeps the worker
    // and a frame off that page at the same time.
    //
    // Drawing at a finer scale than a page holds flattens and triangulates the whole page inside
    // that frame, which on a page of a few thousand marks is what a reader enlarging a window
    // sees as the window stopping. The view keeps drawing at the scale the page already holds and
    // has a worker raise it one item at a time, so a frame waits at most for the item the worker
    // is on.
    prepareTask:    Swag.Task
    pageLock:       Swag.Mutex
    preparingPage:  maybe *PdfResidentPage
    preparingScale: f32
    prepareReady:   u32     // Set by the worker when the page holds `preparingScale`; read atomically.
    prepareCancel:  u32     // Asks the worker to stop after the shape it is on; read atomically.
    preparing:      bool
    raster:         PdfRasterJob

    // Publishes what the workers finish. It runs only while one of them owes the view a page.
    pollTimer: maybe *Timer
}

internal impl PdfView
{
    // The size a page whose own boxes cannot be read is laid out at, in PDF points, when no page
    // before it gave a usable one: US Letter, which is what a reader expects of a page it is
    // shown nothing about.
    const DefaultPageWidth  = 612.0_f32
    const DefaultPageHeight = 792.0_f32

    // Returns the viewport the document is scrolled inside, in logical units.
    mtd const viewportSize()->Math.Point
    {
        let rect = .scroll.view.clientRect()
        return Math.Point{Math.max(rect.width, 1), Math.max(rect.height, 1)}
    }

    // Returns the size of the laid-out document, in logical units.
    mtd const contentSize()->Math.Point
    {
        if not .hasDocument
        {
            return {}
        }

        let scale = .effectiveZoom()
        let row   = .pageRows[.rowOfPage[.pageIndex]]
        let last  = .pageRows.back()
        let gaps  = .isPaged() ? 0.0_f32 : cast(f32, .pageRows.count - 1) * PageGap

        var result: #returntype
        result.x = (.isPaged() ? row.width : .widestPage) * scale + 2 * PageMargin
        result.y = (.isPaged() ? row.height : last.start + last.height) * scale + gaps + 2 * PageMargin
        if .isFacing()
        {
            result.x += (.isPaged() ? row.width : .widestPage) * scale + SpreadGap
        }

        return result
    }

    // Reports whether the layout shows one row of pages at a time rather than scrolling them all.
    mtd const isPaged()->bool => .pageLayout == .Single or .pageLayout == .Facing

    // Reports whether pages stand side by side. A document of one page has none to pair it with.
    mtd const isFacing()->bool => (.pageLayout == .Facing or .pageLayout == .ContinuousFacing) and .pageSizes.count > 1

    // Reports whether the layout can show a page without turning to another row.
    mtd const isPageShown(index: u64)->bool => not .isPaged() or .rowOfPage[index] == .rowOfPage[.pageIndex]

    // Returns where the top of one row of pages sits in the laid-out document, in logical units.
    mtd const rowTop(index: u64)->f32
    {
        if .isPaged()
        {
            return PageMargin
        }

        return PageMargin + .pageRows[index].start * .effectiveZoom() + cast(f32, index) * PageGap
    }

    // Returns the rectangle one page occupies in the laid-out document, in logical units.
    mtd const pageRect(index: u64)->Math.Rectangle
    {
        let scale = .effectiveZoom()
        let size  = .pageSizes[index]

        var result: #returntype
        result.width  = size.x * scale
        result.height = size.y * scale
        result.x      = (.contentSize().x - result.width) * 0.5
        result.y      = .rowTop(.rowOfPage[index])
        if .isFacing()
        {
            // The pages of a spread meet at a spine that runs through the whole document.
            let onRight = (index % 2 == 0) == .coverPage
            let shift   = (result.width + SpreadGap) * 0.5
            result.x += onRight ? shift : -shift
        }

        return result
    }

    // Returns where the laid-out document starts inside the viewport, in canvas coordinates.
    //
    // A document narrower or shorter than the viewport is centred in it; anything larger starts
    // at the scroll position.
    mtd const documentOrigin()->Math.Point
    {
        let viewport = .viewportSize()
        let content  = .contentSize()
        let scroll   = .scroll.scrollPosition()
        return Math.Point{Math.max((viewport.x - content.x) * 0.5, 0) - scroll.x, Math.max((viewport.y - content.y) * 0.5, 0) - scroll.y}
    }

    // Returns the band of the document the viewport shows, in document coordinates.
    mtd const visibleBand()->{ top: f32, bottom: f32 }
    {
        let origin = .documentOrigin()

        var result: #returntype
        result.top    = -origin.y
        result.bottom = result.top + .viewportSize().y
        return result
    }

    // Returns the row of pages the document holds at vertical offset `y`, clamped to the document.
    mtd const rowAt(y: f32)->u64
    {
        if .isPaged()
        {
            return .rowOfPage[.pageIndex]
        }

        let count = .pageRows.count
        if count <= 1
        {
            return 0
        }

        // The tops are increasing, so the row shown at an offset is the last one starting at or
        // before it. A document of a few thousand pages is scrolled every frame, and walking it
        // is the kind of cost that only shows up on the documents that need it most.
        var low  = 0_u64
        var high = count - 1
        while low < high
        {
            let mid = (low + high + 1) / 2
            if .rowTop(mid) <= y
            {
                low = mid
            }
            else
            {
                high = mid - 1
            }
        }

        return low
    }

    // Returns the page the document holds at a point of the laid-out document, clamped to it.
    mtd const pageAt(point: Math.Point)->u64
    {
        let row = .pageRows[.rowAt(point.y)]
        if row.count == 1
        {
            return row.first
        }

        return point.x < .contentSize().x * 0.5 ? row.first : row.last()
    }

    // Returns the pages the viewport currently reaches, both ends included.
    mtd const visibleRange()->{ first: u64, last: u64 }
    {
        var result: #returntype
        if not .hasDocument
        {
            return result
        }

        let band = .visibleBand()
        result.first = .pageRows[.rowAt(band.top)].first
        result.last  = .pageRows[.rowAt(band.bottom)].last()
        return result
    }

    // Returns the visible pages and those of the rows around them, which stay decoded so a scroll
    // step finds them ready.
    mtd const keptRange()->{ first: u64, last: u64 }
    {
        let visible = .visibleRange()
        let first   = .rowOfPage[visible.first]
        let last    = cast(u64, .rowOfPage[visible.last])

        var result: #returntype
        result.first = .pageRows[first ? first - 1 : 0].first
        result.last  = .pageRows[Math.min(last + 1, .pageRows.count - 1)].last()
        return result
    }

    // Returns the page under a canvas point, and where in that page the point lands, in points.
    mtd const documentPointAt(local: Math.Point)->{ pageIndex: u64, point: Math.Point }
    {
        let origin = .documentOrigin()
        let scale  = .effectiveZoom()

        var result: #returntype
        result.pageIndex = .pageAt(local - origin)
        let rect = .pageRect(result.pageIndex)
        result.point = Math.Point{(local.x - origin.x - rect.x) / scale, (local.y - origin.y - rect.y) / scale}
        return result
    }

    // Scrolls so that `content`, a point of the laid-out document, lands under `local`, a point
    // of the viewport.
    mtd scrollDocumentPointTo(content, local: Math.Point)
    {
        let viewport = .viewportSize()
        let size     = .contentSize()
        let offsetX  = Math.max((viewport.x - size.x) * 0.5, 0)
        let offsetY  = Math.max((viewport.y - size.y) * 0.5, 0)
        .scroll.setScrollPos(offsetX + content.x - local.x, offsetY + content.y - local.y)
    }

    // Returns the flattening the pages shown at the current scale are built for.
    mtd const flattenScale()->f32 => Painter.quantizeFlattenScale(.effectiveZoom() * .deviceScale())

    mtd applyZoom(value: f32, anchor: maybe *const Math.Point = null, interactive = false)
    {
        if not interactive
        {
            .stopZoomPreview()
        }
        else if .zoomTimer
        {
            .zoomTimer.restart()
        }
        else
        {
            .zoomTimer = .addTimer(ZoomSettleInterval)
        }

        // Keep a page point because the gaps and margins do not scale with the laid-out pages.
        // A preset uses the reading corner; an interactive gesture can supply its own point.
        let local       = anchor ? deref anchor : Math.Point{PageMargin, PageMargin}
        var anchorPage  = 0_u64
        var anchorPoint = Math.Point{}
        if .hasDocument
        {
            let hit = .documentPointAt(local)
            anchorPage  = hit.pageIndex
            anchorPoint = hit.point
        }

        .zoomMode = .Free
        .zoom     = Math.clamp(value, MinZoom, MaxZoom)
        .placeDocument()

        if .hasDocument
        {
            let rect  = .pageRect(anchorPage)
            let scale = .effectiveZoom()
            .scrollDocumentPointTo(Math.Point{rect.x + anchorPoint.x * scale, rect.y + anchorPoint.y * scale}, local)
        }

        .updateCurrentPage()
        .publishZoom()
        .invalidate()
    }

    // Zooms to `target`, one step from the scale shown, unless the step heads past a limit the
    // pages already stand at. Any explicit zoom is clamped inside the limits, so a page fitted
    // beyond one would otherwise move the other way: a zoom in that shrinks it.
    mtd stepZoom(target: f32, anchor: maybe *const Math.Point = null)
    {
        if target > .effectiveZoom() ? .canZoomIn() : .canZoomOut()
        {
            .applyZoom(target, anchor, interactive: true)
        }
    }

    // Recomputes the page the viewport shows, and reports it when it changed.
    mtd updateCurrentPage()
    {
        if not .hasDocument or .isPaged()
        {
            return
        }

        // The page a reader is on is the one under the middle of the viewport: the page at the
        // top would change on the first pixel of the next one, before the reader is reading it.
        let band = .visibleBand()
        let row  = .rowAt((band.top + band.bottom) * 0.5)
        if row == .rowOfPage[.pageIndex]
        {
            return
        }

        .pageIndex = .pageRows[row].first
        .sigPageChanged.call(me)
    }

    // Reads the geometry of every page from the document.
    //
    // This is what makes the whole document scrollable before anything is decoded: the page tree
    // carries each page's boxes and rotation, and that is all a column of pages needs.
    mtd buildLayout()
    {
        .pageSizes.clear()
        .widestPage  = 0
        .tallestPage = 0

        var last = Math.Point{DefaultPageWidth, DefaultPageHeight}
        for index in .reader.pageCount()
        {
            // A page whose own boxes cannot be read still holds its place in the column: the
            // reader is given the size of the page before it rather than a collapsed row that
            // cannot be scrolled onto.
            var sizeErrorOutcome: Swag.Error
            var size: #decltype(expect .reader.pageSize(index))
            catch { size = try .reader.pageSize(index) } into sizeErrorOutcome
            let sizeError = sizeErrorOutcome.value()
            if sizeError != null or
               size.x <= 0 or
               size.y <= 0 or
               not Math.isFinite(size.x) or
               not Math.isFinite(size.y)
            {
                size = last
            }

            last = size
            .pageSizes.add(size)
            .widestPage  = Math.max(.widestPage, size.x)
            .tallestPage = Math.max(.tallestPage, size.y)
        }

        .buildRows()
    }

    // Groups the pages into the rows the layout shows, and stacks the rows.
    mtd buildRows()
        where ends .pageRows
        where ends .rowOfPage
    {
        .pageRows.clear()
        .rowOfPage.clear()

        var total = 0.0_f32
        var index = 0_u64
        while index < .pageSizes.count
        {
            let alone = not .isFacing() or (.coverPage and index == 0) or index + 1 == .pageSizes.count
            var row   = PdfPageRow{first: index, count: alone ? 1 : 2, start: total}
            for page in row.first to row.last()
            {
                row.height = Math.max(row.height, .pageSizes[page].y)
                row.width  = Math.max(row.width, .pageSizes[page].x)
                .rowOfPage.add(cast(u32, .pageRows.count))
            }

            total += row.height
            index += row.count
            .pageRows.add(row)
        }
    }

    // Publishes the document the view is about to show and starts it at its first page.
    mtd adoptDocument(reader: *Pdf.Reader)
    {
        .close()
        swap(ref .reader, reader)
        .hasDocument = true
        .rotation    = .reader.rotation()
        .buildLayout()
        .cache.open(ref .reader, .app())
        .pageIndex = 0
        .reportedPaintError = false
        .placeDocument()
        .scroll.setScrollPos(0, 0)
        .sigPageChanged.call(me)
        .publishZoom()
        .invalidate()
    }

    // Drops the selection and the search cursor a new document invalidates.
    mtd clearTextState()
    {
        .selAnchor     = {}
        .selCaret      = {}
        .selecting     = false
        .pendingReveal = false
    }

    // Reports whether a match is bounded by non-word characters on both sides.
    func isWholeWord(source: string, offset, length: u64)->bool
    {
        if offset
        {
            let {c, eat: _} = Utf8.decodeLastRune(source[0 until offset])
            if Unicode.isWord(c)
            {
                return false
            }
        }

        let end = offset + length
        if end < source.count
        {
            let {c, eat: _} = Utf8.decodeRune(source[end to])
            if Unicode.isWord(c)
            {
                return false
            }
        }

        return true
    }

    // Appends every non-overlapping match in one page's text, in text order.
    func appendPageMatches(result: *Array!{PdfTextMatch}, source: string, pageIndex: u64, text: string, options: PdfTextSearchOptions, expression: maybe *Parser.RegExp)
        where expression keeps source
        where ends expression
        where ends result
    {
        if expression
        {
            let sourceData = source.buffer
            for value in expression.grepAll(source)
            {
                // A zero-width occurrence is meaningful to a parser, but there is no span on the
                // page to select or outline.
                if not value.count
                {
                    continue
                }

                let found = cast(u64, cast(s64, (value.buffer - sourceData)))
                if not options.wholeWord or isWholeWord(source, found, value.count)
                {
                    result.add(PdfTextMatch{pageIndex, found, value.count})
                }
            }

            return
        }

        var from = 0_u64
        while from < source.count
        {
            let found = Utf8.indexOf(source, text, from, options.comparison)
            if found == Swag.U64.Max
            {
                break
            }

            if not options.wholeWord or isWholeWord(source, found, text.count)
            {
                result.add(PdfTextMatch{pageIndex, found, text.count})
            }

            from = found + Math.max(text.count, 1)
        }
    }

    // Makes a found range the selection and brings it into view, then remembers where to resume.
    mtd revealMatch(pageIdx, offset, length: u64)
    {
        .selAnchor     = PdfTextPosition{pageIdx, offset}
        .selCaret      = PdfTextPosition{pageIdx, offset + length}
        .selecting     = false
        .searchPage    = pageIdx
        .searchOffset  = offset + length
        .pendingReveal = true
        .showPage(pageIdx)

        // The page carrying the match is asked for at once rather than by the next frame, so a
        // host that reads the match's rectangle right after revealing it gets one as soon as the
        // worker publishes the page.
        .updateResidency()
        .scrollSelectionIntoView()
        .invalidate()
    }
}

internal impl PdfView
{
    // How often the view asks whether a worker has finished the page it owes it.
    const PollInterval: Time.Duration = 16_ms

    // Quiet time after the last interactive step before replaying the page at its new scale.
    const ZoomSettleInterval: Time.Duration = 100_ms

    // Logical units between two pages of the column, and between the column and the viewport.
    const PageGap    = 12.0_f32
    const PageMargin = 12.0_f32

    // Logical units between the two pages of a spread, narrow enough to read as one opened book.
    const SpreadGap = 4.0_f32

    // How many decoded pages are kept, and how much memory they may hold between them. A page of
    // text costs a hundredth of a page of scans, so neither bound alone describes a document:
    // the count keeps a light document from being walked page by page, and the budget keeps a
    // heavy one from filling memory. The pages the viewport reaches are exempt from both, because
    // the frame about to run needs them.
    const ResidentPageLimit  = 8_u64
    const ResidentPageBudget = 32 * 1024 * 1024_u64

    // Lays the document out for the current viewport and scale, and publishes what can be
    // scrolled.
    //
    // The canvas is one viewport tall whatever the document measures, and the paint applies the
    // scroll offset itself: a window as tall as a thousand-page document is not a shape the
    // surface geometry is built for.
    mtd placeDocument()
    {
        // The view is resized before the canvas it holds exists, and there is nothing to lay out
        // until it does.
        if .canvas == null
        {
            return
        }

        let viewport = .viewportSize()
        .canvas.setPosition(Math.Rectangle{0, 0, viewport.x, viewport.y})

        let content = .contentSize()
        .scroll.setScrollSize(content.x, content.y)
        .scroll.verticalScrollStep   = WheelScrollStep
        .scroll.horizontalScrollStep = WheelScrollStep
        .canvas.invalidate()
        .publishZoom()
    }

    // Reports the effective scale when it moved, whatever moved it.
    //
    // A fitted document rescales with its viewport, so the signal cannot belong to the zoom
    // operations alone: a window the reader resizes changes the scale without any of them.
    mtd publishZoom()
    {
        let scale = .effectiveZoom()
        if scale == .reportedZoom
        {
            return
        }

        .reportedZoom = scale
        .sigZoomChanged.call(me)
    }

    // Decodes and evicts around the viewport.
    //
    // One page is decoded at a time, closest to the viewport first, and the neighbours a scroll
    // step away are decoded once the visible ones are in. A process with no worker thread
    // finishes a decode inside the request, so the loop publishes it and asks for the next page
    // rather than leaving the frame without the page it was asked to show.
    mtd updateResidency()
    {
        if not .hasDocument
        {
            return
        }

        let range    = .visibleRange()
        let kept     = .keptRange()
        let keepFrom = kept.first
        let keepTo   = kept.last
        if .raster.page and (.raster.page.index < range.first or .raster.page.index > range.last)
        {
            if .raster.isDone()
            {
                .raster.clear()
            }
            else
            {
                .raster.cancel()
            }
        }

        for page in .cache.pages where page!.index < range.first or page.index > range.last
        {
            page.tiles         = {}
            page.previousTiles = {}
            page.fitted        = {}
        }

        // The page about to be evicted must not be the one the flattening worker is on.
        if .preparing and
           .preparingPage and
           (.preparingPage.index < keepFrom or .preparingPage.index > keepTo)
        {
            .stopPrepare()
        }

        while true
        {
            .adoptPage()
            .cache.trim(.app().renderer, keepFrom, keepTo, ResidentPageLimit, ResidentPageBudget, .raster.page)
            if .cache.isLoading()
            {
                break
            }

            let wanted = .wantedPage(range.first, range.last, keepFrom, keepTo)
            if wanted == Swag.U64.Max
            {
                break
            }

            if not .cache.request(wanted, .flattenScale())
            {
                break
            }
        }

        if .cache.isLoading()
        {
            .ensurePollTimer()
        }
    }

    // Returns the next page worth decoding, or `Swag.U64.Max` when the viewport has what it needs.
    mtd const wantedPage(first, last, keepFrom, keepTo: u64)->u64
    {
        for index in first to last where not .cache.isResident(index)
        {
            return index
        }

        for index in keepFrom to keepTo where not .cache.isResident(index)
        {
            return index
        }

        return Swag.U64.Max
    }

    // Moves the document by `notches` wheel steps, gliding rather than jumping.
    //
    // A wheel notch that lands the view somewhere new instantly is what makes a document reader
    // feel like a list of pages: the reader loses where the text they were on went. Each notch is
    // composed on top of where the movement in flight was heading, so a fast run of them is one
    // continuous glide.
    mtd scrollByWheel(notches: f32, modifiers: Input.KeyModifiers)
        where ends any Application.animator.animations
    {
        let target = .scroll.scrollTarget()
        let step   = notches * WheelScrollStep
        if modifiers.has(.Shift) or .contentSize().y <= .viewportSize().y
        {
            .scroll.smoothScrollTo(Math.Point{target.x - step, target.y})
        }
        else
        {
            .scroll.smoothScrollTo(Math.Point{target.x, target.y - step})
        }
    }

    // Publishes a page a worker finished decoding.
    mtd adoptPage()
    {
        if not .cache.isLoading()
        {
            return
        }

        let kept = .keptRange()
        .cache.cancelOutside(kept.first, kept.last)
        let entry = .cache.adopt()
        if not entry
        {
            return
        }

        if not entry.failure.isEmpty() and not .reportedPaintError
        {
            .reportedPaintError = true
            .sigRenderError.call(me, entry.failure.toString())
        }

        if not entry.failure.isEmpty() or not entry.page.omissions.isEmpty()
        {
            .sigPageOmitted.call(me, entry.index)
        }

        // A search that revealed a hit on this page could not place it until the page arrived.
        if .pendingReveal
        {
            .scrollSelectionIntoView()
        }

        .invalidate()
    }

    // Has a worker raise one page's flattening to `wanted` when the page does not hold it.
    mtd requestPrepare(entry: *PdfResidentPage, wanted: f32)
        where .preparingPage keeps entry
        where ends any Application.timers
        where ends any Application.timersToAdd
    {
        if .preparing or wanted <= entry.preparedScale
        {
            return
        }

        .preparingPage  = entry
        .preparingScale = wanted
        .prepareReady   = 0
        .prepareCancel  = 0
        .preparing      = true

        // Without a worker the task runs here and is already finished; the timer publishes it
        // either way rather than leaving this frame to decide.
        let view = me
        .prepareTask.submit(func|view|() { view.runPrepare() })
        .ensurePollTimer()
    }

    // Runs on the worker: prepares one page a shape at a time, handing it back between them.
    //
    // The lock is taken per shape rather than for the page, so a frame that starts while this
    // runs waits for one shape and not for the rest of the document. The page it is preparing may
    // be about to be evicted, so it stops between shapes when asked.
    mtd runPrepare()
    {
        let entry = .preparingPage
        if not entry
        {
            return
        }

        var preparer: Pixel.FillPreparer
        let scale = .preparingScale

        for index in entry.page.clipPaths.count
        {
            if Atomic.get(ref .prepareCancel) != 0
            {
                return
            }

            Sync.scopedLock(ref .pageLock)
            entry.page.prepareClipPath(index, scale, ref preparer)
        }

        for index in entry.page.items.count
        {
            if Atomic.get(ref .prepareCancel) != 0
            {
                return
            }

            Sync.scopedLock(ref .pageLock)
            entry.page.prepareItem(index, scale, ref preparer)
        }

        Atomic.exchange(ref .prepareReady, 1)
    }

    // Adopts a finished preparation, and reports whether a page moved to a finer flattening.
    mtd adoptPrepare()->bool
    {
        if not .preparing or Atomic.get(ref .prepareReady) == 0
        {
            return false
        }

        .prepareTask.wait()
        if .preparingPage
        {
            // A finer flattening is geometry the page did not hold, so what the cache evicts on
            // is taken again here.
            .preparingPage.preparedScale = .preparingScale
            .preparingPage.measure()
        }

        .preparing     = false
        .preparingPage = null
        return true
    }

    // Stops the worker and forgets what it was raising, before the page it is on is replaced.
    mtd stopPrepare()
    {
        if .preparing
        {
            Atomic.exchange(ref .prepareCancel, 1)
            .prepareTask.wait()
            .preparing = false
        }

        .preparingPage  = null
        .prepareReady   = 0
        .prepareCancel  = 0
        .preparingScale = 0
    }

    mtd ensurePollTimer()
        where ends any Application.timers
        where ends any Application.timersToAdd
    {
        if not .pollTimer
        {
            .pollTimer = .addTimer(PollInterval)
        }
    }

    mtd stopPollTimer()
        where ends any Application.timersToDelete
        where ends any Timer
    {
        if .pollTimer
        {
            .removeTimer(.pollTimer)
            .pollTimer = null
        }
    }

    mtd stopZoomPreview()
        where ends any Application.timersToDelete
        where ends any Timer
    {
        if .zoomTimer
        {
            .removeTimer(.zoomTimer)
            .zoomTimer = null
        }
    }

    // Draws the pages the viewport reaches, and the paper of those still being decoded.
    mtd paintDocument(painter: *Painter)
    {
        let colors = .themeColors()
        let range  = .visibleRange()
        let origin = .documentOrigin()
        let scale  = .effectiveZoom()
        if scale <= 0
        {
            return
        }

        let devicePerPoint = scale * .deviceScale()
        let wantedFlatten  = Painter.quantizeFlattenScale(devicePerPoint)
        let base           = painter.transform()
        let viewport       = .viewportSize()
        let visibleBox     = Math.Rectangle{0, 0, viewport.x, viewport.y}
        let background     = .canvas.themeColors().wnd_Bk

        // A fading or scaled ancestor composites through a transparent layer. Its pixels
        // belong to that temporary layer rather than to the opaque fitted-page snapshot.
        var captureSurface       = .surface
        var ancestor: maybe *Wnd = .canvas
        while ancestor
        {
            if ancestor.presentationOpacity < 1 or ancestor.presentationScale != Math.Point{1, 1}
            {
                captureSurface = null
                break
            }

            ancestor = ancestor.parent
        }

        for index in range.first to range.last
        {
            let rect = .pageRect(index)
            let box  = Math.Rectangle{origin.x + rect.x, origin.y + rect.y, rect.width, rect.height}
            if box.width <= 0 or box.height <= 0
            {
                continue
            }

            // The paper is drawn whether or not the page arrived, so a document scrolled faster
            // than it decodes shows where its pages are instead of a hole that fills in behind
            // the reader. A page is paper standing on the ground the viewer shows it against: it
            // casts the soft shadow of everything that floats over the work.
            //
            // The shadows of a spread are cast together, so neither page darkens the other.
            let row = .pageRows[.rowOfPage[index]]
            if index == row.first
            {
                for page in row.first to row.last()
                {
                    var paper = .pageRect(page)
                    paper.offset(origin)
                    .theme().drawFloatingShadow(painter, paper, 0)
                }
            }

            painter.fillRect(box, Color.fromArgb(Argb.White))
            painter.drawRect(box, colors.line, 1)

            let entry = .cache.resident(index)
            if not entry or not entry.isDrawable()
            {
                continue
            }

            let overflows = box.width > viewport.x or box.height > viewport.y
            var tiled     = devicePerPoint > 1 and overflows

            #static if #os == Swag.TargetOs.Windows
            {
                // A large map can overflow the viewport even below one pixel per PDF point.
                if overflows and
                   captureSurface and
                   painter.renderer().needsNativeWindow() and
                   entry.page.items.count >= PdfRasterItemThreshold
                {
                    tiled = true
                }

                if .paintOnWorker(painter,
                                  captureSurface,
                                  entry,
                                  box,
                                  visibleBox,
                                  scale,
                                  wantedFlatten,
                                  colors.line,
                                  background,
                                  tiled,
                                  range.first == range.last)
                {
                    .paintPageOverlays(painter, index, entry, box, scale)
                    continue
                }
            }

            // The page's curves are flattened for the scale it is shown at. Raising that is the
            // whole page's work, so the frame asks for what the page holds and lets a worker
            // catch up; the timer publishes the result.
            var flatten = wantedFlatten
            if entry.preparedScale <= 0
            {
                if visibleBox.contains(box) and entry.page.parallelPrepareWorkers() > 1
                {
                    entry.page.prepare(wantedFlatten)
                    entry.measure()
                }

                entry.preparedScale = wantedFlatten
            }
            else if entry.preparedScale < wantedFlatten
            {
                .requestPrepare(entry, wantedFlatten)
                flatten = entry.preparedScale
            }

            // The page can contain marks outside its crop box, independently of the viewport.
            painter.pushClippingRect(box)
            defer painter.popClippingRect()
            if .zoomTimer and entry.paintZoomPreview(painter, captureSurface, box, scale, colors.line, background)
            {
                .paintPageOverlays(painter, index, entry, box, scale)
                continue
            }

            entry.prepareTextures()

            // The widget's base transform only translates, so composing the page scale under it
            // keeps item clips axis-aligned.
            let pageToSurface = Math.Transform2{scale, 0, 0, scale, base.tx + box.x, base.ty + box.y}
            let renderer      = painter.renderer()
            let textures      = func|entry, renderer|(item: *const Pdf.Item, slot: u64, size: Pdf.PageImageSize)->Texture => entry!.textureFor(renderer, item, slot, size)

            .pageLock.lock()
            var pageErrorOutcome: Swag.Error
            catch
            {
                if tiled
                {
                    try entry.paintTiles(painter, box, visibleBox, scale, flatten, textures)
                }
                else
                {
                    try entry.paintFitted(painter,
                                          captureSurface,
                                          box,
                                          pageToSurface,
                                          devicePerPoint,
                                          flatten,
                                          colors.line,
                                          background,
                                          textures)
                }
            } into pageErrorOutcome
            let pageError = pageErrorOutcome.value()
            .pageLock.unlock()
            painter.setTransform(base)
            if pageError != null and not .reportedPaintError
            {
                .reportedPaintError = true
                .sigRenderError.call(me, Errors.message(pageError))
            }

            .paintPageOverlays(painter, index, entry, box, scale)
        }
    }

    // Paints viewer-only omission markers and the selection over the retained page pixels.
    mtd paintPageOverlays(painter: *Painter, index: u64, entry: *PdfResidentPage, box: Math.Rectangle, scale: f32)
        where ends painter
    {
        if not entry.page.omissions.isEmpty()
        {
            var mark = .themeColors().caution
            mark.ensureContrast(Color.fromArgb(Argb.White))
            let line = .themeMetrics().separator_HairlineSize
            for omission in entry.page.omissions where omission.bounds.width > 0 and omission.bounds.height > 0
            {
                let rect = omission.bounds
                painter.drawRect({box.x + rect.x * scale, box.y + rect.y * scale, rect.width * scale, rect.height * scale}, mark, line)
            }
        }

        let range = .selectionOnPage(index, entry)
        if range.end <= range.start
        {
            return
        }

        var rects: Array!{Math.Rectangle}
        entry.textIndex.rangeRects(range.start, range.end, ref rects)
        var wash = .themeColors().edit_SelectedBk
        wash.a = cast(u8, (cast(u32, wash.a) * 140 / 255))
        for rect in rects
        {
            painter.fillRect(Math.Rectangle{box.x + rect.x * scale, box.y + rect.y * scale, rect.width * scale, rect.height * scale}, wash)
        }
    }

    // Returns the byte range of one page the selection covers, which is empty when it covers none.
    mtd selectionOnPage(index: u64, entry: *PdfResidentPage)->{ start: u64, end: u64 }
    {
        var result: #returntype
        if not .hasSelection()
        {
            return result
        }

        let first = .selectionStart()
        let last  = .selectionEnd()
        if index < first.pageIndex or index > last.pageIndex
        {
            return result
        }

        entry.ensureTextIndex()
        let length = entry.textIndex.text.length
        result.start = index == first.pageIndex ? Math.min(first.offset, length) : 0
        result.end   = index == last.pageIndex ? Math.min(last.offset, length) : length
        return result
    }

    // Returns the text of one page, from the page itself when it is decoded and from the text
    // the document extracted for search otherwise.
    mtd pageText(index: u64)->string
    {
        let entry = .cache.resident(index)
        if entry
        {
            entry.ensureTextIndex()
            return entry.text()
        }

        if .documentText.isStarted() and index < .documentText.readyCount()
        {
            return .documentText.pageText(index)
        }

        return ""
    }

    // Uses the same displayed page geometry as text hit-testing, without indexing the text.
    mtd linkAt(local: Math.Point, kind = Pdf.LinkTargetKind.Page)->{link: maybe *const Pdf.PageLink, pageIndex: u64, linkIndex: u64}
    {
        var result: #returntype
        if (kind == .Page and .sigLocalLinkActivated.isEmpty()) or not .canvas.clientRect().contains(local)
        {
            return result
        }

        let hit   = .documentPointAt(local)
        let entry = .cache.resident(hit.pageIndex)
        if not entry or not entry.isDrawable()
        {
            return result
        }

        let paper = Math.Rectangle{0, 0, entry.page.width, entry.page.height}
        if not paper.contains(hit.point)
        {
            return result
        }

        // The Invisible, Hidden, and NoView flags also suppress the annotation's appearance.
        const HiddenFlags = 0x23_u32
        for ref link, index in entry.page.links where link.kind == kind and
                                                      (kind != .Page or link.pageIndex < .pageSizes.count) and
                                                      not (link.flags & HiddenFlags) and
                                                      link.bounds.contains(hit.point)
        {
            return {link, hit.pageIndex, index}
        }

        return result
    }

    // Returns the position of the page text under a canvas point, if any.
    mtd textPositionAt(local: Math.Point)->{ position: PdfTextPosition, distance: f32 }
    {
        var result: #returntype
        if not .hasDocument
        {
            return result
        }

        let hit   = .documentPointAt(local)
        let entry = .cache.resident(hit.pageIndex)
        if not entry or not entry.isDrawable()
        {
            return result
        }

        entry.ensureTextIndex()
        let found = entry.textIndex.positionAt(hit.point)
        if found.offset == Swag.U64.Max
        {
            return result
        }

        result.position = PdfTextPosition{hit.pageIndex, found.offset}
        result.distance = found.distance
        return result
    }

    // Brings the selection into view, which is what reveals a search hit.
    //
    // A hit on a page that is still being decoded cannot be placed on the page yet: the view
    // scrolls to the page and finishes the reveal when the page arrives.
    mtd scrollSelectionIntoView()
    {
        if not .hasSelection()
        {
            return
        }

        let start = .selectionStart()
        let entry = .cache.resident(start.pageIndex)
        if not entry or not entry.isDrawable()
        {
            return
        }

        let range = .selectionOnPage(start.pageIndex, entry)
        var rects: Array!{Math.Rectangle}
        entry.textIndex.rangeRects(range.start, range.end, ref rects)
        if rects.isEmpty()
        {
            return
        }

        var bounds = rects[0]
        for index in 1 until rects.count
        {
            bounds.combine(rects[index])
        }

        .pendingReveal = false

        let page   = .pageRect(start.pageIndex)
        let scale  = .effectiveZoom()
        let target = Math.Rectangle{page.x + bounds.x * scale, page.y + bounds.y * scale, bounds.width * scale, bounds.height * scale}
        .scrollRectIntoView(target)
    }

    // Scrolls the smallest distance that brings a rectangle of the document inside the viewport.
    mtd scrollRectIntoView(target: Math.Rectangle)
    {
        let viewport = .viewportSize()
        let origin   = .documentOrigin()
        let left     = -origin.x
        let top      = -origin.y

        var dx = 0.0_f32
        var dy = 0.0_f32
        if target.right() + PageMargin > left + viewport.x
        {
            dx = target.right() + PageMargin - left - viewport.x
        }

        if target.x - PageMargin < left + dx
        {
            dx = target.x - PageMargin - left
        }

        if target.bottom() + PageMargin > top + viewport.y
        {
            dy = target.bottom() + PageMargin - top - viewport.y
        }

        if target.y - PageMargin < top + dy
        {
            dy = target.y - PageMargin - top
        }

        if dx == 0 and dy == 0
        {
            return
        }

        let position = .scroll.scrollPosition()
        .scroll.setScrollPos(position.x + dx, position.y + dy)
    }
}

impl IWnd for PdfView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .cache.cancelLoad()
        .stopDocumentText()
        .closeRegionCopy()
        .raster.stop()
        .stopPrepare()
        .stopZoomPreview()
        .cache.close(.app())
    }

    // Publishes PDF worker results on the GUI thread.
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task == ref .regionCopy.task
        {
            .finishRegionCopy(evt)
            return
        }

        evt.accepted = false
    }

    mtd impl onFrameEvent(_: *FrameEvent)
    {
        if .documentText.isComplete()
        {
            .app().unregisterFrameEvent(me)
            .sigTextExtracted.call(me)
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .zoomTimer
        {
            .stopZoomPreview()
            .invalidate()
            return
        }

        if evt.timer != .pollTimer
        {
            evt.accepted = false
            return
        }

        // A page now holds the finer flattening, or a worker finished decoding one; the frame
        // that shows either is free.
        if .adoptPrepare()
        {
            .invalidate()
        }

        .adoptPage()

        if .raster.page and .raster.request.tiled
        {
            .invalidateRasterTiles()
        }

        if .raster.page and .raster.isDone()
        {
            .invalidate()
        }
        else
        {
            .raster.dispatch()
        }

        if not .preparing and
           not .cache.isLoading() and
           (not .raster.page or .raster.isDone())
        {
            .stopPollTimer()
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed or not .hasDocument
        {
            evt.accepted = false
            return
        }

        // A held key is a run of steps, and each one is composed on top of where the glide before
        // it was heading rather than on where the view happens to be mid-movement.
        let viewport = .viewportSize()
        let target   = .scroll.scrollTarget()
        let step     = Math.max(viewport.y - WheelScrollStep, WheelScrollStep)
        switch evt.key
        {
        case .Up where evt.modifiers == .None:
            .scroll.smoothScrollTo(Math.Point{target.x, target.y - WheelScrollStep})

        case .Down where evt.modifiers == .None:
            .scroll.smoothScrollTo(Math.Point{target.x, target.y + WheelScrollStep})

        case .PageUp, .Space where evt.modifiers == .Shift:
            if .isPaged()
            {
                .previousPage()
            }
            else
            {
                .scroll.smoothScrollTo(Math.Point{target.x, target.y - step})
            }

        case .PageDown, .Space where evt.modifiers == .None:
            if .isPaged()
            {
                .nextPage()
            }
            else
            {
                .scroll.smoothScrollTo(Math.Point{target.x, target.y + step})
            }

        case .Left:

            // A page wider than the viewport is scrolled sideways; one that fits has nothing to
            // move, so the same key turns to the page before it.
            if .contentSize().x > viewport.x
            {
                .scroll.smoothScrollTo(Math.Point{target.x - WheelScrollStep, target.y})
            }
            else
            {
                .previousPage()
            }

        case .Right:
            if .contentSize().x > viewport.x
            {
                .scroll.smoothScrollTo(Math.Point{target.x + WheelScrollStep, target.y})
            }
            else
            {
                .nextPage()
            }

        case .Home:
            .showPage(0)

        case .End:
            if .pageSizes.count
            {
                .showPage(.pageSizes.count - 1)
            }

        case .D0 where evt.modifiers == .Control:
            .actualSize()

        case .F where evt.modifiers == .None:
            .zoomToFit()

        case .W where evt.modifiers == .None:
            .zoomToFitWidth()

        case .C where evt.modifiers == .Control:
            if not .copySelection()
            {
                evt.accepted = false
            }

        case .Insert where evt.modifiers == .Control:
            if not .copySelection()
            {
                evt.accepted = false
            }

        case .A where evt.modifiers == .Control:
            .selectAll()

        case .Escape where evt.modifiers == .None:
            if .cancelRegionCopy()
            {
                return
            }

            if .hasSelection()
            {
                .clearSelection()
            }
            else
            {
                evt.accepted = false
            }

        default:
            evt.accepted = false
        }
    }
}

internal impl PdfCanvas
{
    mtd clearOmissionTip()
        where ends any Application.toolTip
    {
        if .omissionTipPage == Swag.U64.Max
        {
            return
        }

        .omissionTipPage = Swag.U64.Max
        .app().toolTip.hideOwnedBy(me)
    }

    mtd updateOmissionTip(local, surfacePos: Math.Point)
        where ends any Application.toolTip
    {
        let hit   = .owner.documentPointAt(local)
        let entry = .owner.cache.resident(hit.pageIndex)
        if entry
        {
            for omission, index in entry.page.omissions where omission.bounds.width > 0 and
                                                              omission.bounds.height > 0 and
                                                              omission.bounds.contains(hit.point)
            {
                if .omissionTipPage == hit.pageIndex and .omissionTipIndex == index
                {
                    return
                }

                .clearOmissionTip()
                .omissionTipPage  = hit.pageIndex
                .omissionTipIndex = index
                let labels = strings()
                let reason = omission.cause == .Unsupported ? labels.pdf_OmissionUnsupported : labels.pdf_OmissionDamaged
                .app().toolTip.show(me, surfacePos, reason)
                return
            }
        }

        .clearOmissionTip()
    }
}

internal impl IWnd for PdfCanvas
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let owner = .owner

        // The pages stand on the panel ground rather than on the ground content is read on: the
        // paper of a page is its own, and a white page on a white ground has no edge.
        let painter = evt.paintContext.painter
        painter.fillRect(.clientRect(), .themeColors().wnd_Bk)
        if not owner.hasDocument
        {
            return
        }

        // What the viewport reaches decides what is decoded, so the residency step runs before
        // the pages are drawn rather than a frame behind them.
        owner.updateResidency()
        discard owner.adoptPrepare()

        // A page is drawn wherever the document puts it, and the painter rejects nothing on its
        // own, so the clip is what keeps a zoomed page inside the view.
        painter.pushClippingRect(.clientRect())
        owner.paintDocument(painter)
        owner.paintRegionCopy(painter)
        painter.popClippingRect()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let owner = .owner
        if not owner.hasDocument
        {
            .clearOmissionTip()
            evt.accepted = false
            return
        }

        let local = .surfaceToLocal(evt.surfacePos)
        if evt.kind == .Pressed or evt.kind == .Wheel or evt.kind == .Leave
        {
            .clearOmissionTip()
        }

        if owner.regionCopyMouse(evt, local)
        {
            return
        }

        if (evt.kind == .Move or evt.kind == .Enter) and not owner.selecting and not owner.isPanning
        {
            .updateOmissionTip(local, evt.surfacePos)
        }

        switch evt.kind
        {
        case .Wheel:
            owner.linkPress = {}

            // `Ctrl` alone and the wheel zoom around the pointer, under the chord the zoom keys
            // take; any other wheel moves the document, sideways under `Shift`.
            if evt.modifiers == .Control
            {
                let factor = evt.delta.y > 0 ? 1.12_f32 : 1.0_f32 / 1.12
                owner.stepZoom(owner.effectiveZoom() * factor, ref local)
                return
            }

            owner.scrollByWheel(evt.delta.y, evt.modifiers)

        case .DoubleClick where evt.button == .Left:
            if evt.modifiers == .None and owner.linkAt(local).link
            {
                return
            }

            // A double click on a word takes the word; elsewhere it keeps toggling the zoom.
            let hit = owner.textPositionAt(local)
            if hit.position.isValid() and hit.distance == 0
            {
                owner.selectWordAt(hit.position)
                return
            }

            if owner.zoomMode == .Free
            {
                owner.zoomToFit()
            }
            else
            {
                owner.actualSize()
            }

        case .Pressed where evt.button == .Left:
            owner.setFocus()
            owner.linkPress = {}
            if evt.modifiers == .None
            {
                let hit = owner.linkAt(local)
                if hit.link
                {
                    owner.linkPress = {hit.pageIndex, hit.linkIndex, evt.surfacePos}
                }
            }

            // A press on a word starts a selection drag; a press on anything else pans, which
            // keeps the document draggable everywhere the text is not.
            let hit = owner.textPositionAt(local)
            if hit.position.isValid() and hit.distance == 0
            {
                owner.selAnchor = hit.position
                owner.selCaret  = hit.position
                owner.selecting = true
                .captureMouse()
                .invalidate()
                return
            }

            if owner.hasSelection()
            {
                owner.clearSelection()
            }

            owner.isPanning   = true
            owner.lastPointer = evt.surfacePos
            .captureMouse()

        case .Move:
            if owner.linkPress.pageIndex != Swag.U64.Max
            {
                if not .exceedsDragThreshold(owner.linkPress.point, evt.surfacePos)
                {
                    .app().setFrameCursor(Cursor.from(.Hand))
                    return
                }

                owner.linkPress = {}
            }

            if owner.selecting
            {
                let hit = owner.textPositionAt(local)
                if hit.position.isValid() and not (hit.position == owner.selCaret)
                {
                    owner.selCaret = hit.position
                    .invalidate()
                }

                .app().setFrameCursor(Cursor.from(.IBeam))
                return
            }

            if not owner.isPanning
            {
                if evt.modifiers == .None and owner.linkAt(local).link
                {
                    .app().setFrameCursor(Cursor.from(.Hand))
                    return
                }

                let hit = owner.textPositionAt(local)
                .app().setFrameCursor(Cursor.from(hit.position.isValid() and hit.distance == 0 ? CursorShape.IBeam : CursorShape.Hand))
                return
            }

            let delta    = evt.surfacePos - owner.lastPointer
            let position = owner.scroll.scrollPosition()
            owner.scroll.setScrollPos(position.x - delta.x, position.y - delta.y)
            owner.lastPointer = evt.surfacePos

        case .Pressed where evt.button == .Right:
            owner.setFocus()
            owner.showContextMenu(evt.surfacePos)

        case .Released where evt.button == .Left:
            let press = owner.linkPress
            owner.linkPress = {}
            if owner.selecting
            {
                owner.selecting = false
                .releaseMouse()
            }
            else if owner.isPanning
            {
                owner.isPanning = false
                .releaseMouse()
            }

            if press.pageIndex != Swag.U64.Max and
               evt.modifiers == .None and
               not .exceedsDragThreshold(press.point, evt.surfacePos)
            {
                let hit = owner.linkAt(local)
                if hit.link and hit.pageIndex == press.pageIndex and hit.linkIndex == press.linkIndex
                {
                    owner.clearSelection()
                    owner.sigLocalLinkActivated.call(owner, hit.link.pageIndex, hit.link.position)
                }
            }

        default:
            evt.accepted = false
        }
    }
}

impl PdfView
{
    const MinZoom         = 0.05_f32     // Smallest supported scale, in logical units per PDF point.
    const MaxZoom         = 64.0_f32     // Largest supported scale, in logical units per PDF point.
    const WheelScrollStep = 60.0_f32     // Logical units scrolled per wheel notch and per arrow key.

    // Scale of [[Gui.PdfView.actualSize]], in logical units per PDF point.
    //
    // A point is 1/72 inch and a logical unit 1/96 inch, so one point covers 96/72 units. A host
    // that reads the zoom out as a percentage divides [[Gui.PdfView.effectiveZoom]] by this
    // scale, so that 100 % is the size the page would have printed.
    const ActualSizeZoom = 96.0_f32 / 72.0

    // Creates an empty PDF viewer.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*PdfView
        where result from nothing
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = Wnd.create!{PdfView}(parent, null, position, id)

        // A document view is a traversal stop: opening a file must leave the keyboard on the
        // document, or the arrows land on whatever container happens to hold the focus. The ring
        // itself belongs to the pages, which show where the reader is by scrolling.
        result.focusPolicy = .Tab
        result.wndFlags    |= .NoFocusRing

        result.scroll = Wnd.create!{ScrollWnd}(result, "", {})
        result.scroll.dockStyle = .Center

        // The document is laid out from the viewport the scroll frame gives its view, so the
        // resize that has to trigger it is the view's own: the frame reserves the room its bars
        // take before it places the view, and hooking the frame instead would lay the document
        // out against the rectangle it had before that.
        let view = result.scroll.createView!{Wnd}(func|target = result|(_, evt)
        {
            if evt is ResizeEvent
            {
                target.placeDocument()
            }

            return false
        })

        view.backgroundStyle = .Window

        result.canvas          = Wnd.create!{PdfCanvas}(view, "gui.pdf.canvas")
        result.canvas.owner    = result
        result.canvas.wndFlags |= .NoScroll

        result.scroll.sigScrollPositionChanged += func|target = result|(_, _, _)
        {
            target.canvas.clearOmissionTip()
            target.updateCurrentPage()
            target.canvas.invalidate()
            target.sigScrolled.call(target)
        }

        return result
    }

    // Opens a PDF file and shows its first page.
    //
    // The document's pages are laid out from its page tree, so the whole document is scrollable
    // when this returns; the pages themselves are decoded on a worker as the viewport reaches
    // them. The previous document, if any, is released on success. The optional `password`
    // is borrowed as in [[Gui.Pdf.Reader.open]]. Embedded actions are ignored.
    mtd open(fileName: string, password: [..] const u8 = []) fail
    {
        var reader = #move try Pdf.Reader.open(fileName, password: password)
        if not reader.pageCount()
        {
            fail Errors.InvalidFormatError{"PDF document contains no page"}
        }

        .adoptDocument(ref reader)
    }

    // Displays a prepared reader and its decoded first page by exchanging their ownership.
    //
    // This is the publication counterpart to opening and decoding a PDF outside the GUI thread.
    // `reader` must contain at least one page and `page` must be page zero decoded from that
    // reader, or an empty page when the host could not decode it: the view then decodes it
    // itself and reports the failure. Decode with [[Gui.Pdf.Reader.loadPage]]'s `includeLinks`
    // and `allowPartial` options to make local links on the prepared first page clickable and
    // to keep what a damaged page can still show. On return they own the content that previously
    // belonged to the view, if any.
    mtd exchangeDocument(reader: *Pdf.Reader, page: *Pdf.Page)
        where ends .cache
    {
        Swag.assert(reader.pageCount() != 0)
        .adoptDocument(reader)

        // The page the host decoded is the one the first frame needs, so it is taken as it is
        // rather than decoded a second time on the worker.
        if page.width > 0
        {
            let entry = .cache.insert(0, page)
            if not entry.page.omissions.isEmpty()
            {
                .sigPageOmitted.call(me, 0_u64)
            }
        }

        .invalidate()
    }

    // Opens an independent reader for the document this view is showing.
    //
    // The result shares the view's immutable snapshot and retains no password. A background
    // caller must keep the view and its displayed document alive until this method returns.
    mtd const forkReader()->Pdf.Reader fail
    {
        Swag.assert(.hasDocument)
        return try .reader.fork()
    }

    // Releases the document and everything decoded from it, while keeping the widget alive.
    //
    // The decoded pages, their textures, and the text extracted for search are released. Cached
    // typefaces remain owned by Pixel until module shutdown.
    mtd close()
        where ends any Application.retiredPdfWorkers
    {
        .releasePages()
        .stopDocumentText()
        Swag.drop(ref .reader, 1)
        Swag.init(ref .reader, 1)
        .pageSizes.clear()
        .pageRows.clear()
        .rowOfPage.clear()
        .widestPage  = 0
        .tallestPage = 0
        .rotation    = 0
        .clearTextState()
        .searchQuery.clear()
        .searchPage, .searchOffset = 0
        .hasDocument               = false
        .pageIndex                 = 0
        .zoom                      = 1
        .zoomMode                  = .FitPage
        .reportedPaintError        = false
        .scroll.setScrollSize(0, 0)
        .scroll.setScrollPos(0, 0)
        .invalidate()
    }

    // Ends a press on a link, whose page is about to be released.
    private mtd releasePointer()
    {
        if .linkPress.pageIndex == Swag.U64.Max
        {
            return
        }

        if .canvas.mouseCapture() == .canvas
        {
            .canvas.releaseMouse()
        }

        .linkPress = {}
        .isPanning = false
    }

    // Returns the document's descriptive fields.
    mtd const metadata()->Pdf.Metadata => .reader.metadata()

    // Returns the number of pages of the open document, or zero when none is open.
    mtd const pageCount()->u64 => .hasDocument ? .pageSizes.count : 0

    // Starts extracting the open document's text on a worker.
    //
    // The first search also starts extraction, so that
    // [[Gui.PdfView.textCoverage]] can answer without one; [[Gui.PdfView.sigTextExtracted]] tells
    // when it is done. Extraction runs once per document, so a call after it started does nothing.
    mtd extractText()
        where ends any Application.frameEvents
    {
        .ensureDocumentText()
    }

    // Reports pages without searchable text after document text extraction completes.
    //
    // `pictures` counts pages with no text layer, such as scans without recognized text.
    // `unreadable` counts pages whose text could not be decoded. While
    // [[Gui.PdfView.collectTextMatches]] is running, `complete` is false and both counts are zero.
    mtd textCoverage()->{ complete: bool, pictures: u64, unreadable: u64 }
    {
        var result: #returntype
        if not .hasDocument or not .documentText.isComplete()
        {
            return result
        }

        result.complete = true
        for index in .documentText.pageCount()
        {
            if .documentText.pageFailed(index)
            {
                result.unreadable += 1
            }
            else if not Latin1.trim(.documentText.pageText(index)).count
            {
                result.pictures += 1
            }
        }

        return result
    }

    // Returns the dimensions of the page the viewport shows, as it is displayed, in PDF points.
    mtd const pageSize()->Math.Point => .hasDocument ? .pageSizes[.pageIndex] : {}

    // Lists the annotations, attachments, form fields, layers, signatures, script actions and
    // permissions of the open document, or an empty inventory when none is open.
    //
    // See [[Gui.Pdf.Reader.loadInventory]]: the listing is passive and decodes nothing.
    mtd loadInventory()->Pdf.Inventory
    {
        var result: #returntype
        if .hasDocument
        {
            result = .reader.loadInventory()
        }

        return #move result
    }

    // Lists the image XObjects the page at `index` can paint, as [[Gui.Pdf.Reader.loadPageImages]] does.
    //
    // An out-of-range index, or no open document, reports [[Core.Errors.BadParameterError]].
    mtd loadPageImages(index: u64)->Array!{Pdf.PageImage} fail
        where ends .reader.parser
    {
        if not .hasDocument
        {
            fail Errors.BadParameterError{"PDF view has no open document"}
        }

        return try .reader.loadPageImages(index)
    }

    // Returns the data of an embedded file as [[Gui.Pdf.Reader.readAttachment]] does.
    //
    // With no open document the call reports [[Core.Errors.BadParameterError]].
    mtd readAttachment(attachment: Pdf.Attachment, maxBytes = Swag.U64.Max)->Array!{u8} fail
        where ends .reader.parser
    {
        if not .hasDocument
        {
            fail Errors.BadParameterError{"PDF view has no open document"}
        }

        return try .reader.readAttachment(attachment, maxBytes)
    }

    // Returns an image's stored bytes as [[Gui.Pdf.Reader.readImageStream]] does.
    //
    // With no open document the call reports [[Core.Errors.BadParameterError]].
    mtd readImageStream(image: Pdf.PageImage)->Pdf.ImageStream fail
        where ends .reader.parser
    {
        if not .hasDocument
        {
            fail Errors.BadParameterError{"PDF view has no open document"}
        }

        return try .reader.readImageStream(image)
    }

    // Returns what the decoded page at `index` leaves out, in the order the decoder met it.
    //
    // A page that is not decoded yet, or that decoded completely, has no omissions. A page that
    // could not be read at all is reported by [[Gui.PdfView.isPageUnreadable]] instead.
    mtd pageOmissions(index: u64)->Array!{Pdf.PageOmission}
    {
        var result: #returntype
        let entry = .cache.resident(index)
        if entry
        {
            for omission in entry.page.omissions
            {
                result.add(omission)
            }
        }

        return result
    }

    // Reports whether the frame painted last shows everything it asked for: no page is being
    // decoded or flattened finer, and no raster is being made.
    //
    // Pages are requested while painting and published by a later frame, so a tool that captures
    // the view paints and asks again until this answers true.
    mtd const isSettled()->bool => not .cache.isLoading() and not .preparing and (not .raster.page or .raster.isDone())

    // Reports whether the page at `index` is decoded and held in memory, readable or not.
    mtd const isPageDecoded(index: u64)->bool => .cache.isResident(index)

    // Reports whether the page at `index` was decoded and could not be read at all.
    mtd isPageUnreadable(index: u64)->bool
    {
        let entry = .cache.resident(index)
        return entry != null and not entry.failure.isEmpty()
    }

    // Returns the geometry of the page in view.
    //
    // As with [[Gui.Pdf.Reader.pageGeometry]], this reads page attributes without decoding page
    // contents. With no open document, the query reports [[Core.Errors.BadParameterError]].
    mtd currentPageGeometry()->Pdf.PageGeometry fail
        where ends .reader.parser
    {
        if not .hasDocument
        {
            fail Errors.BadParameterError{"PDF view has no open document"}
        }

        return try .reader.pageGeometry(.pageIndex)
    }

    // Selects how the document's pages are laid out, keeping the page the viewport shows.
    mtd setPageLayout(value: PdfPageLayout)
    {
        if .pageLayout == value
        {
            return
        }

        .pageLayout = value
        .arrangePages()
    }

    // Chooses whether the first page stands alone in a facing layout, keeping the page the
    // viewport shows.
    //
    // A book prints its first page on the right, so its spreads only face as printed when that
    // page stands alone. Page sizes cannot tell, so the host or the reader chooses; the default
    // pairs the first two pages.
    mtd setCoverPage(value: bool)
    {
        if .coverPage == value
        {
            return
        }

        .coverPage = value
        .arrangePages()
    }

    // Groups the pages again and returns to the page being read.
    private mtd arrangePages()
    {
        let current = .pageIndex
        .buildRows()
        .placeDocument()
        .showPage(current)
        .publishZoom()
        .invalidate()
    }

    // Turns every page to `quarterTurns` clockwise quarter turns from the way the document shows
    // it, taken modulo four.
    //
    // Only the view changes: the document keeps its own rotation, and closing it forgets the turn.
    // Text, search matches, the selection and reading positions keep naming the same places, and
    // the point in the middle of the viewport stays there where the turned page allows it. Pages
    // are decoded again as the viewport reaches them.
    mtd setRotation(quarterTurns: u32)
    {
        let turns = quarterTurns % 4
        if not .hasDocument or .rotation == turns
        {
            return
        }

        let viewport = .viewportSize()
        let center   = Math.Point{viewport.x * 0.5, viewport.y * 0.5}
        let hit      = .documentPointAt(center)
        let current  = .pageIndex
        let place    = .documentPoint(hit.pageIndex, hit.point)

        // Everything decoded or drawn so far belongs to the previous turn.
        .releasePages()
        .reader.setRotation(turns)
        .rotation = turns
        .buildLayout()
        .cache.open(ref .reader, .app())
        .placeDocument()
        .showPage(current)
        if hit.pageIndex == current or not .isPaged()
        {
            let rect  = .pageRect(hit.pageIndex)
            let point = .displayedPoint(hit.pageIndex, place)
            let scale = .effectiveZoom()
            .scrollDocumentPointTo(Math.Point{rect.x + point.x * scale, rect.y + point.y * scale}, center)
            .updateCurrentPage()
        }

        .publishZoom()
        .invalidate()
    }

    // Turns every page one quarter turn clockwise, as [[Gui.PdfView.setRotation]] does.
    mtd rotateRight() => .setRotation(.rotation + 1)

    // Turns every page one quarter turn counter-clockwise, as [[Gui.PdfView.setRotation]] does.
    mtd rotateLeft() => .setRotation(.rotation + 3)

    // Stops the work in progress on the decoded pages and releases them.
    internal mtd releasePages()
    {
        if .canvas != null
        {
            .canvas.clearOmissionTip()
        }

        .cache.cancelLoad()
        .closeRegionCopy()
        .raster.stop()
        .stopPrepare()
        .stopPollTimer()
        .stopZoomPreview()
        .cache.close(.app())
        .releasePointer()
    }

    // Returns the point of the page as the document shows it that a displayed point stands on.
    internal mtd const documentPoint(index: u64, displayed: Math.Point)->Math.Point
        => Pdf.turnedPagePoint(displayed, .pageSizes[index], 4 - .rotation)

    // Returns where a point of the page as the document shows it is displayed.
    internal mtd const displayedPoint(index: u64, point: Math.Point)->Math.Point
        => Pdf.turnedPagePoint(point, .documentPageSize(index), .rotation)

    // Returns the size of a page as the document shows it, before the view turns it.
    internal mtd const documentPageSize(index: u64)->Math.Point
    {
        let size = .pageSizes[index]
        return .rotation & 1 ? Math.Point{size.y, size.x} : size
    }

    // Returns the horizontal bounds of the visible page, or of the spread it belongs to, in view
    // coordinates.
    //
    // A host can place content in the margin beside the page. Returns zero width without a
    // document.
    mtd pageColumn()->{ x: f32, width: f32 }
    {
        var result: #returntype
        if not .hasDocument or .pageIndex >= .pageSizes.count
        {
            return result
        }

        let row  = .pageRows[.rowOfPage[.pageIndex]]
        var rect = .pageRect(row.first)
        rect.combine(.pageRect(row.last()))
        let viewport = .scroll.view.surfaceRect()
        result.x     = viewport.x - .surfaceRect().x + .documentOrigin().x + rect.x
        result.width = rect.width
        return result
    }

    // Brings the page at zero-based `index` to the top of the viewport.
    //
    // Nothing is decoded here: the page is scrolled to at once and its content arrives from the
    // worker. An out-of-range index is ignored.
    mtd showPage(index: u64)
    {
        if not .hasDocument or index >= .pageSizes.count
        {
            return
        }

        if .isPaged()
        {
            if index != .pageIndex
            {
                .pageIndex = index
                .placeDocument()
                .sigPageChanged.call(me)
                .publishZoom()
            }

            .scroll.setScrollPos(0, 0)
            .invalidate()
            return
        }

        let rect = .pageRect(index)
        .scroll.setScrollPos(.scroll.scrollPosition().x, rect.y - PageMargin)
        .updateCurrentPage()

        // Both pages of a spread are in view, and the reader asked for this one.
        if .pageIndex != index and .rowOfPage[.pageIndex] == .rowOfPage[index]
        {
            .pageIndex = index
            .sigPageChanged.call(me)
        }

        .invalidate()
    }

    // Brings a position in page points into view, preserving the current zoom.
    //
    // Coordinates start at the page's top-left corner, after the document's own cropping and
    // rotation, as in [[Gui.Pdf.OutlineEntry.position]]. They do not depend on
    // [[Gui.PdfView.setRotation]]. Out-of-range pages and non-finite coordinates are ignored.
    mtd showPosition(index: u64, position: Math.Point)
    {
        if .hasDocument and index < .pageSizes.count
        {
            .scrollToPagePoint(index, .displayedPoint(index, position), 0)
        }
    }

    private mtd scrollToPagePoint(index: u64, position: Math.Point, gapOffset: f32)
    {
        if not .hasDocument or
           index >= .pageSizes.count or
           not Math.isFinite(position.x) or
           not Math.isFinite(position.y)
        {
            return
        }

        .showPage(index)
        let page  = .pageRect(index)
        let scale = .effectiveZoom()
        let point = Math.Point{Math.clamp(position.x, 0, .pageSizes[index].x), Math.clamp(position.y, 0, .pageSizes[index].y)}
        .scroll.setScrollPos(page.x + point.x * scale - PageMargin, page.y + point.y * scale + gapOffset - PageMargin)
        .updateCurrentPage()
        .invalidate()
    }

    // Captures the place at the top-left corner of the viewport, and the scale it is read at.
    //
    // The place is a page and a point of it in page points, so it stays the same place whatever
    // the window, the zoom, the rotation, or the page layout become. The result is invalid while no
    // document is open. A position between two continuous pages keeps the distance from the
    // preceding page's bottom as well as the page point.
    mtd const readingPosition()->PdfReadingPosition
    {
        var result: #returntype
        if not .hasDocument
        {
            return result
        }

        // The corner [[Gui.PdfView.showPosition]] brings a point to, so a restore lands where
        // the capture was taken.
        let corner = .documentPointAt(Math.Point{PageMargin, PageMargin})
        let size   = .pageSizes[corner.pageIndex]
        result.pageIndex = corner.pageIndex
        result.point     = .documentPoint(corner.pageIndex, {Math.clamp(corner.point.x, 0, size.x), Math.clamp(corner.point.y, 0, size.y)})
        result.zoomMode  = .zoomMode
        result.zoom      = .zoom
        if .hasGapAfter(corner.pageIndex)
        {
            result.gapOffset = Math.clamp((corner.point.y - size.y) * .effectiveZoom(), 0, PageGap)
        }

        return result
    }

    // Reports whether the column leaves a gap below one page, before another row.
    private mtd const hasGapAfter(index: u64)->bool => not .isPaged() and .rowOfPage[index] + 1 < .pageRows.count

    // Returns the share of the laid-out document above the top of the view, from 0 at the top
    // to 1 once its end is on screen, as a reading progress shows it.
    //
    // With one page shown at a time the laid-out document is that page.
    mtd const readingProgress()->f32
    {
        if not .hasDocument
        {
            return 0
        }

        let extent = .contentSize().y - .viewportSize().y
        return extent > 0 ? Math.clamp(.scroll.scrollPosition().y / extent, 0, 1) : 1
    }

    // Returns to a captured place at the scale it was read at.
    //
    // Returns false without changing anything when the position is invalid, no document is
    // open, or the document has no such page. The page layout, selection, and search are kept.
    // A successful restore cancels any pending scroll to a search hit. A position in a page
    // gap returns to that gap in continuous layout and to the preceding page in single-page layout.
    //
    // ```swag
    // let place = view.readingPosition()
    // view.showPage(bookmarkPage)
    // discard view.restoreReadingPosition(place)
    // ```
    mtd restoreReadingPosition(position: PdfReadingPosition)->bool
    {
        if not .hasDocument or
           position.pageIndex >= .pageSizes.count or
           not Math.isFinite(position.point.x) or
           not Math.isFinite(position.point.y) or
           not Math.isFinite(position.gapOffset) or
           position.zoomMode == .Free and
           not Math.isFinite(position.zoom)
        {
            return false
        }

        .pendingReveal = false
        if position.zoomMode != .Free
        {
            .setZoomMode(position.zoomMode)
        }
        else if .zoomMode != .Free or .zoom != position.zoom
        {
            .applyZoom(position.zoom)
        }

        let point = .displayedPoint(position.pageIndex, position.point)
        let inGap = .hasGapAfter(position.pageIndex) and point.y >= .pageSizes[position.pageIndex].y
        let gap   = inGap ? Math.clamp(position.gapOffset, 0, PageGap) : 0
        .scrollToPagePoint(position.pageIndex, point, gap)
        return true
    }

    // Shows the next page, or the next spread of a facing layout, when one exists.
    mtd nextPage()
    {
        if .hasDocument and .rowOfPage[.pageIndex] + 1 < .pageRows.count
        {
            .showPage(.pageRows[.rowOfPage[.pageIndex] + 1].first)
        }
    }

    // Shows the previous page, or the previous spread of a facing layout, when one exists.
    mtd previousPage()
    {
        if .hasDocument and .rowOfPage[.pageIndex]
        {
            .showPage(.pageRows[.rowOfPage[.pageIndex] - 1].first)
        }
    }

    // Returns the scale pages are currently shown at, in logical units per PDF point.
    mtd const effectiveZoom()->f32
    {
        if not .hasDocument
        {
            return 1
        }

        if .zoomMode == .Free
        {
            return .zoom
        }

        let viewport = .viewportSize()
        let facing   = .isFacing()
        let width    = viewport.x - 2 * PageMargin - (facing ? SpreadGap : 0)
        let height   = viewport.y - 2 * PageMargin
        if width <= 0 or height <= 0
        {
            return 1
        }

        // A continuous document is fitted to the page it would need the most room for, so the
        // scale is the document's and does not change under the reader on the page that happens
        // to be the largest.
        let row  = .pageRows[.rowOfPage[.pageIndex]]
        var page = .isPaged() ? Math.Point{row.width, row.height} : Math.Point{.widestPage, .tallestPage}
        if facing
        {
            page.x *= 2
        }

        if page.x <= 0 or page.y <= 0
        {
            return 1
        }

        if .zoomMode == .FitWidth
        {
            return width / page.x
        }

        return Math.min(width / page.x, height / page.y)
    }

    // Sets an explicit page scale, leaving fitted mode and keeping the reading corner in place.
    mtd setZoom(value: f32)
    {
        .applyZoom(value)
    }

    // Increases the page scale by one viewer step, up to [[Gui.PdfView.MaxZoom]].
    //
    // Nothing changes while [[Gui.PdfView.canZoomIn]] is false.
    mtd zoomIn()
    {
        .stepZoom(.effectiveZoom() * 1.25)
    }

    // Decreases the page scale by one viewer step, down to [[Gui.PdfView.MinZoom]].
    //
    // Nothing changes while [[Gui.PdfView.canZoomOut]] is false.
    mtd zoomOut()
    {
        .stepZoom(.effectiveZoom() / 1.25)
    }

    // Reports whether [[Gui.PdfView.zoomIn]] would enlarge the pages: they are shown below
    // [[Gui.PdfView.MaxZoom]].
    //
    // A host disables its zoom-in command when this is false. A small page fitted to a large
    // viewport can already show past the limit.
    mtd const canZoomIn()->bool => .effectiveZoom() < MaxZoom

    // Reports whether [[Gui.PdfView.zoomOut]] would shrink the pages: they are shown above
    // [[Gui.PdfView.MinZoom]].
    //
    // A host disables its zoom-out command when this is false. A large page fitted to a small
    // viewport can already show below the limit.
    mtd const canZoomOut()->bool => .effectiveZoom() > MinZoom

    // Fits a whole page inside the viewport and keeps it fitted as the viewport changes.
    mtd zoomToFit()
    {
        .setZoomMode(.FitPage)
    }

    // Fits the page's width to the viewport and keeps it fitted as the viewport changes.
    //
    // This is the reading scale of a continuous document: the text is as wide as the window
    // allows, and scrolling runs through the pages.
    mtd zoomToFitWidth()
    {
        .setZoomMode(.FitWidth)
    }

    // Shows pages at actual size: one PDF point per 1/96 of a logical inch.
    mtd actualSize()
    {
        .applyZoom(ActualSizeZoom)
    }

    // Selects what a page is scaled to, keeping the page the viewport shows.
    mtd setZoomMode(value: PdfZoomMode)
    {
        if .zoomMode == value
        {
            return
        }

        .stopZoomPreview()
        let current = .pageIndex
        .zoomMode = value
        .placeDocument()
        .showPage(current)
        .publishZoom()
        .invalidate()
    }

    // Reports whether the reader selected text.
    mtd const hasSelection()->bool => .selAnchor.isValid() and .selCaret.isValid() and not (.selAnchor == .selCaret)

    // Returns the first end of the selection in reading order.
    mtd const selectionStart()->PdfTextPosition => .selCaret.isBefore(.selAnchor) ? .selCaret : .selAnchor

    // Returns the last end of the selection in reading order.
    mtd const selectionEnd()->PdfTextPosition => .selCaret.isBefore(.selAnchor) ? .selAnchor : .selCaret

    // Empties the selection.
    mtd clearSelection()
    {
        if not .selAnchor.isValid() and not .selCaret.isValid()
        {
            return
        }

        .clearTextState()
        .invalidate()
    }

    // Finds every non-overlapping text occurrence in page order.
    //
    // The document's text is extracted once per document, on a worker, the first time a search
    // asks for it; this call waits for that extraction, so the first search through a document
    // pays it and every later one costs the comparison alone. [[Gui.PdfView.collectTextMatches]]
    // is the same search without the wait. The returned value owns stable page and UTF-8 text
    // coordinates; pass one of its entries to [[Gui.PdfView.revealTextMatch]] while this document
    // remains open. An invalid regular expression returns an empty array.
    mtd findTextMatches(text: string, options: PdfTextSearchOptions = {})->Array!{PdfTextMatch}
        where ends any Application.frameEvents
    {
        var result: #returntype
        if not .hasDocument or not text.count
        {
            return result
        }

        .ensureDocumentText()
        .documentText.wait()
        var page = 0_u64
        discard .collectTextMatches(text, options, ref page, ref result)
        return result
    }

    // Appends the matches of the pages extracted so far, from page `deref page` on, and reports whether the whole document was searched.
    //
    // The document's text is extracted on a worker, a page at a time, the first time a search
    // asks for it. This call never waits for a page: it searches the pages extracted since
    // `deref page`, moves `deref page` past them, and answers false while pages remain, so a host polls
    // it with the same query, options, page and array until it answers true. A new search starts
    // with `deref page` at zero. Matches arrive in page order, then in text order within a page; an
    // invalid regular expression ends the search with nothing appended.
    mtd collectTextMatches(text: string, options: PdfTextSearchOptions, page: *u64, result: *Array!{PdfTextMatch})->bool
        where ends any Application.frameEvents
        where ends result
    {
        if not .hasDocument or not text.count
        {
            return true
        }

        var expression: Parser.RegExp
        if options.regularExpression
        {
            catch expression.compile(text, ignoreCase: options.comparison == .Latin1NoCase) { return true }
        }

        .ensureDocumentText()
        let ready = .documentText.readyCount()
        while deref page < ready
        {
            appendPageMatches(result, .documentText.pageText(deref page), deref page, text, options, options.regularExpression ? ref expression : null)
            deref page += 1
        }

        return .documentText.isComplete()
    }

    // Selects and reveals one match returned by [[Gui.PdfView.findTextMatches]].
    //
    // The page carrying the match is scrolled to at once; the match itself is brought into view
    // as soon as that page is decoded. Returns false when its page no longer belongs to the open
    // document.
    mtd revealTextMatch(match: PdfTextMatch)->bool
    {
        if not .hasDocument or match.pageIndex >= .pageSizes.count
        {
            return false
        }

        .revealMatch(match.pageIndex, match.byteOffset, match.byteLength)
        return true
    }

    // Reports the rendered rectangle of a match in surface coordinates.
    //
    // Returns false until the page carrying the match is decoded, or when the range no longer
    // belongs to the open document. This is the geometry-only counterpart of
    // [[Gui.PdfView.revealTextMatch]]; hosts remain responsible for how a current result is
    // presented.
    mtd textMatchRect(match: PdfTextMatch, result: *Math.Rectangle)->bool
    {
        if not .hasDocument or match.pageIndex >= .pageSizes.count
        {
            return false
        }

        let entry = .cache.resident(match.pageIndex)
        if not entry or not entry.isDrawable()
        {
            return false
        }

        entry.ensureTextIndex()
        if match.byteOffset + match.byteLength > entry.textIndex.text.length
        {
            return false
        }

        var rects: Array!{Math.Rectangle}
        entry.textIndex.rangeRects(match.byteOffset, match.byteOffset + match.byteLength, ref rects)
        if rects.isEmpty()
        {
            return false
        }

        var bounds = rects[0]
        for index in 1 until rects.count
        {
            bounds.combine(rects[index])
        }

        let page   = .pageRect(match.pageIndex)
        let origin = .documentOrigin()
        let scale  = .effectiveZoom()
        let local  = Math.Rectangle{origin.x + page.x + bounds.x * scale, origin.y + page.y + bounds.y * scale, bounds.width * scale, bounds.height * scale}
        deref result = .canvas.localToSurface(local)
        return not result.isEmpty()
    }

    // Selects the whole text of the page the viewport shows.
    mtd selectAll()
    {
        if not .hasDocument
        {
            return
        }

        let entry = .cache.resident(.pageIndex)
        if not entry or not entry.isDrawable()
        {
            return
        }

        entry.ensureTextIndex()
        if entry.textIndex.text.isEmpty()
        {
            return
        }

        .selAnchor = PdfTextPosition{.pageIndex, 0}
        .selCaret  = PdfTextPosition{.pageIndex, entry.textIndex.text.length}
        .selecting = false
        .invalidate()
    }

    // Returns the selected text, in the reading order the pages index to.
    //
    // A selection running through several pages joins them with one line feed per page boundary.
    mtd selectedText()->String
    {
        var result: #returntype
        if not .hasSelection()
        {
            return result
        }

        let first = .selectionStart()
        let last  = .selectionEnd()
        for index in first.pageIndex to last.pageIndex
        {
            if index != first.pageIndex
            {
                result.append("\n")
            }

            let text  = .pageText(index)
            let start = index == first.pageIndex ? Math.min(first.offset, text.count) : 0
            let end   = index == last.pageIndex ? Math.min(last.offset, text.count) : text.count
            if end <= start
            {
                continue
            }

            result.append(text[start until end])
        }

        return result
    }

    // Puts the selected text on the clipboard, and reports whether there was one.
    mtd copySelection()->bool => Clipboard.copyText(.selectedText().toString())

    // Finds and reveals the next occurrence of `text`, wrapping once around the document, and reports whether one exists.
    //
    // The scan resumes just past the last hit. The match becomes the selection, so a copy right
    // after a search takes what the search found.
    //
    // The document's text is extracted once per document, on a worker, and the first search waits
    // for it; the page carrying the match is scrolled to without waiting for it to decode.
    mtd findText(text: string)->bool
    {
        if not .hasDocument or not text.count
        {
            return false
        }

        if .searchQuery != text
        {
            .searchQuery  = text
            .searchPage   = .pageIndex
            .searchOffset = 0
        }

        .ensureDocumentText()
        .documentText.wait()

        // The resume page is visited twice — its tail first, its head after the wrap — so one
        // pass covers the whole document from wherever the previous hit stopped.
        let count = .pageSizes.count
        var visit = 0_u64
        while visit <= count
        {
            let pageIdx = (.searchPage + visit) % count
            let from    = visit == 0 ? .searchOffset : 0
            visit += 1

            let source = .documentText.pageText(pageIdx)
            if from >= source.count
            {
                continue
            }

            let found = Utf8.indexOf(source, text, from, .Latin1NoCase)
            if found == Swag.U64.Max
            {
                continue
            }

            .revealMatch(pageIdx, found, text.count)
            return true
        }

        return false
    }

    internal const CtxCopy        = "Pdf.CtxCopy"
    internal const CtxSelectAll   = "Pdf.CtxSelectAll"
    internal const CtxCopyAddress = "Pdf.CtxCopyAddress"
    internal const CtxCopyRegion  = "Pdf.CtxCopyRegion"

    // Starts extracting the document's text for search, once per document.
    internal mtd ensureDocumentText()
        where ends any Application.frameEvents
    {
        if .documentText.isStarted() or not .hasDocument
        {
            return
        }

        .documentText.start(ref .reader)
        .app().registerFrameEvent(me)
    }

    internal mtd stopDocumentText()
        where ends any Application.retiredPdfWorkers
    {
        if .documentText.isStarted()
        {
            .app().unregisterFrameEvent(me)
            .documentText.stop(.app())
        }
    }

    // Selects the word around one position of the document, the double-click gesture.
    internal mtd selectWordAt(position: PdfTextPosition)
    {
        let entry = .cache.resident(position.pageIndex)
        if not entry or not entry.isDrawable()
        {
            return
        }

        entry.ensureTextIndex()
        let range = entry.textIndex.wordRangeAt(position.offset)
        if range.end <= range.start
        {
            return
        }

        .selAnchor = PdfTextPosition{position.pageIndex, range.start}
        .selCaret  = PdfTextPosition{position.pageIndex, range.end}
        .selecting = false
        .invalidate()
    }

    // Shows reading actions and offers the literal address when opened over a URI annotation.
    internal mtd showContextMenu(surfacePos: Math.Point)
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        var address: String

        if let link = .linkAt(.canvas.surfaceToLocal(surfacePos), .Uri).link
        {
            let uri      = link.uri.toString()
            let copyable = canCopyPdfUri(uri)
            if copyable
            {
                // The modal menu can outlive the cached page from which the link came.
                address = uri
            }

            menu.addNote(pdfUriPreview(uri))
            menu.addItem(strings().pdf_CopyLinkAddress, CtxCopyAddress, disabled: not copyable)
            menu.addSeparator()
        }

        menu.addItem(strings().edit_Copy, CtxCopy, shortcut: "Ctrl C", disabled: not .hasSelection())
        menu.addSeparator()
        menu.addItem(strings().edit_SelectAll, CtxSelectAll, shortcut: "Ctrl A")
        menu.addItem(strings().pdf_CopyRegionImage, CtxCopyRegion, disabled: .regionCopy.task.isPending() or .regionCopy.task.isDone())

        let picked = menu.doModal(surfacePos, .TopLeft, autoDestroy: true) orelse ""
        switch picked
        {
        case CtxCopy:        discard .copySelection()
        case CtxSelectAll:   .selectAll()
        case CtxCopyAddress: Clipboard.setString(address)
        case CtxCopyRegion:  .beginRegionCopy()
        }
    }
}

private func isPdfUriUnsafeByte(byte: u8)->bool => byte < '!' or byte > '~'

private func canCopyPdfUri(uri: string)->bool
{
    if uri.count > 8192
    {
        return false
    }

    for byte in uri where isPdfUriUnsafeByte(byte)
    {
        return false
    }

    return true
}

private func pdfUriPreview(uri: string)->String
{
    const Limit = 88_u64
    var result: #returntype
    for byte in uri
    {
        let escaped = isPdfUriUnsafeByte(byte)
        if result.count + (escaped ? 3 : 1) > Limit
        {
            result += "…"
            return result
        }

        if escaped
        {
            result += '%'_u8
            result += Format.toString("%{X02}", byte)
        }
        else
        {
            result += byte
        }
    }

    return result
}
