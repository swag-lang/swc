#global public

using Core, Pixel

internal const HtmlReaderStyleSheet = """

    body { max-width: 720px !important; margin-left: auto !important; margin-right: auto !important; font-size: 18px !important; line-height: 1.6 !important; }
    nav, aside, footer, form { display: none !important; }
    main, article, section { display: block !important; position: static !important; float: none !important; width: auto !important; max-width: 720px !important; margin-left: auto !important; margin-right: auto !important; }
    p, li, blockquote, pre { line-height: 1.6 !important; }
    img, video, table { max-width: 100% !important; }

    """

// Bytes read from disk per streaming step. One step consumes exactly one bounded chunk, so even a
// fast machine presents a multi-megabyte document over several application frames.
private const HtmlStreamChunkSize = 48 * 1024_u64

// Source bytes read before the first partial rendering. The threshold then grows fourfold at each
// one, so a document shows its beginning quickly and the intermediate passes stay a bounded share
// of the whole load instead of repeating once per chunk.
private const HtmlFirstRefreshSize = 192 * 1024_u64

// The largest document the engine keeps in memory. Past it the reader is told the file was cut
// rather than shown a rendering that silently drops content.
private const HtmlMaxDocumentSize = 48 * 1024 * 1024_u64

// File-backed source pages above this size are rendered through a bounded source window. Generated
// documentation routinely wraps an entire source file in one `<pre><code>` element; retaining the
// corresponding DOM, cascade and inline layout multiplies a few megabytes into hundreds of
// megabytes. The window keeps the real HTML engine and author CSS, but only for nearby source.
private const HtmlVirtualSourceThreshold = 2 * 1024 * 1024_u64
private const HtmlVirtualProbeSize       = 256 * 1024_u64
internal const HtmlVirtualWindowSize     = 96 * 1024_u64
internal const HtmlVirtualLookBehind     = HtmlVirtualWindowSize / 2
internal const HtmlStreamLookAhead       = 6.0

// The air a revealed node keeps above it. The text being read is the first one below that
// line, so the heading a reveal brought into view is the one read, not the lines left above it.
internal const HtmlRevealClearance = 24.0_f32

// Source bytes inspected before the first parse to decide how the file spells its characters.
private const HtmlCharsetProbeSize = 4 * 1024_u64

// Returns the encoding a `charset=` declaration within the probe names, when it names one this
// engine reads.
//
// This is the prescan every browser runs on the head of a file: the head of a legacy page is
// pure ASCII, so the content heuristic cannot see past it, and the declaration is the only
// truth available. The label set maps the way the HTML standard maps it — the Latin-1 family
// is code page 1252, and a UTF-16 label on bytes readable as ASCII means UTF-8.
private func htmlDeclaredEncoding(probe: string)->struct { encoding: Text.Encoding, matched: bool }
{
    var result: #returntype
    var scan = 0_u64
    for
    {
        let found = Utf8.indexOf(probe, "charset", scan, .Latin1NoCase)
        if found == Swag.U64.Max
        {
            return result
        }

        var index = found + ("charset").count
        while index < probe.count and Latin1.isSpace(probe[index])
        {
            index += 1
        }

        if index >= probe.count or probe[index] != '='
        {
            scan = index
            continue
        }

        index += 1
        while index < probe.count and Latin1.isSpace(probe[index])
        {
            index += 1
        }

        if index < probe.count and (probe[index] == '"' or probe[index] == '\'')
        {
            index += 1
        }

        let labelStart = index
        while index < probe.count and (Latin1.isLetterOrDigit(probe[index]) or probe[index] == '-')
        {
            index += 1
        }

        // A label this engine does not read leaves the decision to what follows it. A UTF-16 label
        // on bytes readable as ASCII means UTF-8.
        let named = htmlEncodingOfLabel(probe[labelStart until index])
        if named.matched
        {
            result.encoding = named.encoding == .Windows1252 ? .Windows1252 : .Utf8
            result.matched  = true
            return result
        }

        scan = index
    }
}

// Controls the typography an [[Gui.HtmlView]] starts from.
//
// These are the values a document inherits before its own CSS has a say — what a browser calls
// its default font settings. A document that specifies nothing is drawn with them, and one that
// specifies everything is unaffected by them.
struct HtmlStyle
{
    public
    {
        bodyFontSize:    u32  = 16        // Default body-text size, in logical pixels.
        codeFontSize:    u32  = 14        // Default size for monospaced text, in logical pixels.
        maxContentWidth: f32  = 0         // Reading measure imposed on a document that sets none; `0` follows the document.
        pageOwnsWidth:   bool = false     // Whether a document with its own stylesheet is left unconstrained by `maxContentWidth`.
        fitPackagedSvg:  bool = false     // Fit a publication's inline SVG cover to the reading area and admit its bounded local raster.
        followTheme = true                // Whether default colors and the color scheme come from the GUI theme.
    }
}

impl HtmlStyle
{
    // Returns the document defaults that follow the active GUI theme.
    func theme()->HtmlStyle => {}
}

// The surface an [[Gui.HtmlView]] draws its document on.
internal struct HtmlCanvas
{
    using wnd: Wnd

    #[Swag.View]
    late owner: *HtmlView
    titleElement      = HtmlNoNode
    pressedDisclosure = HtmlNoNode
}

// One independently scrolled element retained while an incremental parse rebuilds the box tree.
internal struct HtmlRegionScrollState
{
    node: u32
    top:  f32
}

// Names what decided the encoding an HTML document is read with.
enum HtmlEncodingSource
{
    Content           // The bytes themselves, read by [[Core.Text.detectEncoding]].
    ByteOrderMark     // A byte-order mark opening the file.
    Declaration       // A `charset` label of the document head, or of what delivered it.
}

// Handles a link activation in an HTML view; true consumes it, false permits default navigation.
alias HtmlLinkHandler = func||(*HtmlView, string)->bool

// What a page says of itself in its head, as written. See [[Gui.HtmlView.documentFacts]].
struct HtmlDocumentFacts
{
    public
    {
        title:       String     // Text of the first `title` element, trimmed.
        language:    String     // The `lang` attribute of the `html` element.
        description: String     // The content of the first `meta` element named `description`.
    }
}

// Displays HTML as a laid-out document.
//
// [[Gui.HtmlView.createText]] renders in-memory source, and [[Gui.HtmlView.createFile]] streams a
// file and follows local document links and stylesheets relative to its folder. Rendering stays
// offline: no script runs and remote references are reported through [[Gui.HtmlView.sigLinkActivated]].
//
// The document is parsed into a tree, styled through a real CSS cascade, and laid out into boxes,
// so a page keeps its columns, its tables, its inline styling, and the regions it scrolls on its
// own.
//
// ```swag
// let document = HtmlView.createFile(parent, "manual.html")
// document.sigLinkActivated += func(view, url)
// {
//     discard view
//     Console.println(url)
// }
// ```
// Reports whether horizontal page navigation can be used with the current layout.
enum HtmlPaginationStatus
{
    Ready           // The current layout uses horizontal pages, or the requested mode was already active.
    Unsupported     // The document contains layout that cannot be split safely; Flow remains active.
}

#[Swag.ReflectPublic]
struct HtmlView
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigLinkActivated:   SigArray!{func||(*Wnd, string)}     // Emitted when an activated link cannot be followed as a local document or fragment.
        sigLoadFailed:      SigArray!{func||(*Wnd, string)}     // Emitted with the exact reason when progressive file loading stops.
        sigDocumentChanged: SigArray!{func||(*Wnd)}             // Emitted after document content or layout is rebuilt; heading snapshots may be refreshed here.
        sigScrolled:        SigArray!{func||(*Wnd)}             // Emitted after the document moved under the view.

        // Emitted once for each resource that a document shown by [[Gui.HtmlView.setRemoteText]] wants.
        //
        // Answer with [[Gui.HtmlView.provideResource]] or [[Gui.HtmlView.refuseResource]], at once or later,
        // on the interface thread.
        sigResourceRequested: SigArray!{func||(*Wnd, string, HtmlResourceKind)}

        // Handles a clicked link before built-in fragment or local-file navigation.
        //
        // Return true to consume the activation, including a deliberately blocked destination;
        // false retains normal navigation and the [[Gui.HtmlView.sigLinkActivated]] fallback.
        // The URL is borrowed for the call. Null keeps the default offline navigation policy.
        linkHandler: maybe HtmlLinkHandler

        readonly
        {
            documentStyle:  HtmlStyle              // Typography a document inherits before its own CSS applies.
            failureReason:  String                 // File-loading explanation, or empty while loading remains valid.
            encoding:       Text.Encoding          // Encoding the bytes of a file are read with; in-memory source is UTF-8.
            encodingSource: HtmlEncodingSource     // What decided `encoding` for the file being shown.
        }
    }

    internal
    {
        readerMode:           bool
        horizontalPagination: bool
        paginationStatus:     HtmlPaginationStatus
        pageIndex:            u64
        fixedViewport:        Math.Point
        hasFixedViewport:     bool
        fixedViewportZoom:    u32 = 100
        fixedResizeAnchor:    Math.Point
        fixedResizePending:   bool
        localResourceRoot:    String
        resources:            HtmlResourceStore     // Active for a document that came from a URL.
        #[Swag.View]
        resourceTimer: maybe *Timer

        late
        {
            #[Swag.View]
            scroll: *ScrollWnd
            #[Swag.View]
            canvas: *HtmlCanvas
        }

        document: HtmlDocument
        parser:   HtmlParser
        styles:   HtmlStyleSet
        pool:     HtmlValuePool
        resolver: HtmlStyleResolver
        layout:   HtmlLayout
        images:   HtmlImageCache

        // A large in-memory document is styled and laid out on a worker. The preparation belongs
        // to this view until its outcome is published and its storage released; the one asked for
        // meanwhile starts from the state the view has by then.
        progressive:     bool
        passages:        HtmlDocumentText     // The text of the current tree once a passage was revealed, or empty.
        layoutPending:   bool     // Whether a file read to its end still waits for its first complete layout.
        preparation:     maybe *HtmlPreparation
        nextPreparation: HtmlPreparationKind

        stream:     File.FileStream
        fileName:   String
        fileSize:   u64
        bytesRead:  u64
        sourceDone: bool
        #[Swag.View]
        loadTimer:   maybe *Timer
        nextRefresh: u64
        embedded:    bool

        // A generated source page is one enormous preformatted block. Only this deterministic
        // byte window is materialized; the outer scroll range represents the complete file.
        virtualSource:        bool
        virtualPreformatted:  bool
        virtualPrefix:        String
        virtualSuffix:        String
        virtualContentStart:  u64
        virtualWindowStart:   u64
        virtualWindowEnd:     u64
        virtualOrigin:        f32
        virtualHeight:        f32
        virtualPendingSeek:   bool
        virtualRepositioning: bool
        virtualPendingOffset: u64
        virtualPendingY:      f32

        pendingSearch:        String
        pendingFragment:      String
        revealOffset:         u64
        pendingPosition:      HtmlReadingPosition
        pendingPassage:       u64
        pendingPassageLength: u64
        hasReveal:            bool
        hasPendingFragment:   bool
        fragmentTarget = HtmlNoNode
        searchNode     = HtmlNoNode     // The text node the marked passage begins in.
        searchEndNode  = HtmlNoNode     // The text node it ends in, the same one for a passage without markup.
        searchStart:          u64
        searchEnd:            u64
        hovered        = HtmlNoNode
        focusedLink    = HtmlNoNode

        // The reader's selection, as the two ends of the drag that made it. The anchor is where
        // the press landed and the caret follows the pointer; both are a text node plus a byte
        // offset into its source text, and normalization into document order happens on read.
        selAnchorNode = HtmlNoNode
        selCaretNode  = HtmlNoNode
        selAnchorOffset: u64
        selCaretOffset:  u64
        selecting:       bool

        scrollDragBox = HtmlNoNode
        scrollDragTrackTop: f32
        scrollDragTravel:   f32
        scrollDragGrab:     f32
        scrollDragLimit:    f32

        // Only the targeted CSS region paints its overlay while its bar fades in or out.
        barRegion = HtmlNoNode
        barExpansion:  f32
        isBarExpanded: bool
    }
}

internal func scrollDocumentWithKey(scroll: *ScrollWnd, evt: *KeyEvent)->bool
{
    if evt.kind != .Pressed
    {
        return false
    }

    let position = scroll.scrollTarget()
    let viewport = scroll.view.paddedClientRect()
    let page     = Math.max(viewport.height - scroll.verticalScrollStep, scroll.verticalScrollStep)
    var target   = position.y
    switch evt.key
    {
    case .Left, .Right where evt.modifiers == .None:
        if scroll.flags.has(.DisableHorizontal) or scroll.scrollableClientRect().width <= viewport.width
        {
            return false
        }

        let delta = evt.key == .Left ? -scroll.horizontalScrollStep : scroll.horizontalScrollStep
        scroll.smoothScrollTo({position.x + delta, position.y})
        return true

    case .Up where evt.modifiers == .None:
        target -= scroll.verticalScrollStep

    case .Down where evt.modifiers == .None:
        target += scroll.verticalScrollStep

    case .PageUp where evt.modifiers == .None:
        target -= page

    case .PageDown where evt.modifiers == .None:
        target += page

    case .Home where evt.modifiers == .None or evt.modifiers == .Control:
        target = 0

    case .End where evt.modifiers == .None or evt.modifiers == .Control:
        target = scroll.scrollableClientRect().height

    case .Space where evt.modifiers == .None:
        target += page

    case .Space where evt.modifiers == .Shift:
        target -= page

    default:
        return false
    }

    if evt.key == .Home or evt.key == .End
    {
        scroll.setScrollPos(position.x, target)
    }
    else
    {
        scroll.smoothScrollTo({position.x, target})
    }

    return true
}

internal impl HtmlView
{
    mtd styleDefaults()->HtmlStyleDefaults => htmlStyleDefaults(.theme(), .themeColors(), .documentStyle)

    // Reports whether the host palette reads as a dark one, which is the answer a document's
    // `prefers-color-scheme` query gets.
    mtd darkScheme()->bool
    {
        let ground = .themeColors().view_Bk
        let luma   = (cast(u32, ground.r) * 299 + cast(u32, ground.g) * 587 + cast(u32, ground.b) * 114) / 1000
        return luma < 128
    }

    // Reports whether the document is still being read or completed.
    public mtd const isLoading()->bool => not .sourceDone or .layoutPending

    // Reports whether the file is a generated source too large to lay out whole.
    //
    // Such a view holds the text and the layout of one window around the scroll position, so
    // [[Gui.HtmlView.documentText]] does not describe the whole file.
    public mtd const isWindowed()->bool => .virtualSource

    mtd viewportSize()->Math.Point
    {
        let rect = .scroll.view.paddedClientRect()
        return Math.Point{Math.max(rect.width, 1), Math.max(rect.height, 1)}
    }

    mtd layoutViewportSize()->Math.Point
    {
        if not .hasFixedViewport
        {
            return .viewportSize()
        }

        let display = .viewportSize()
        return Math.Point{.fixedViewport.x > 0 ? .fixedViewport.x : display.x,
                          .fixedViewport.y > 0 ? .fixedViewport.y : display.y}
    }

    mtd fixedViewportTransform()->Math.Transform2
    {
        if not .hasFixedViewport
        {
            return Math.Transform2.Identity
        }

        let display        = .viewportSize()
        let source         = .layoutViewportSize()
        let scale          = Math.min(display.x / source.x, display.y / source.y) * cast(f32, .fixedViewportZoom) / 100
        let scaled         = Math.Point{source.x * scale, source.y * scale}
        let scrollPosition = .scroll.scrollPosition()
        let x              = Math.max((display.x - scaled.x) * 0.5, 0) - scrollPosition.x
        let y              = Math.max((display.y - scaled.y) * 0.5, 0) - scrollPosition.y
        var result         = Math.Transform2.createScale(scale, scale, 0, 0)
        result.multiply(Math.Transform2.createTranslation(x, y))
        return result
    }

    mtd documentPoint(point: Math.Point)->Math.Point
    {
        return .hasFixedViewport ? cast(Math.Point, .fixedViewportTransform().inverse().transformPoint(cast(Math.Vector2, point))) : point
    }

    // Enables one-page horizontal navigation for ordinary text flow.
    mtd setHorizontalPaginationInternal(enabled: bool)->HtmlPaginationStatus
        where ends .layout.pages
    {
        if enabled and .hasFixedViewport
        {
            .paginationStatus = .Unsupported
            return .paginationStatus
        }

        if .horizontalPagination == enabled
        {
            return enabled ? .paginationStatus : .Ready
        }

        if enabled
        {
            let viewport  = .viewportSize()
            let previous  = .readingPosition()
            let sourceTop = .scroll.scrollPosition().y
            if .virtualSource or not .layout.paginate(viewport.x, viewport.y)
            {
                .paginationStatus = .Unsupported
                return .paginationStatus
            }

            .horizontalPagination = true
            .paginationStatus     = .Ready
            .scroll.updateFlags(.HideBars, remove: .DisableHorizontal)
            .sizePageStrip()
            .pageIndex = previous.isValid() ? .pageAtPosition(previous) : .layout.pageAt(sourceTop)
            discard .showPage(.pageIndex)
            return .Ready
        }

        let sourceTop = .layout.pages.isEmpty() ? 0 : .layout.pages[.pageIndex].top
        let previous  = .readingPosition()
        .horizontalPagination = false
        .paginationStatus     = .Ready
        .placeFlowDocument()
        .scroll.setScrollPos(0, sourceTop)
        if previous.isValid()
        {
            discard .restoreReadingPosition(previous)
        }

        .canvas.invalidate()
        return .Ready
    }

    // Hiding the flow scrollbar can widen the viewport. Using its old width
    // shortens the strip by one scrollbar per page and clips the final pages.
    mtd sizePageStrip()
    {
        let viewport = .viewportSize()
        .scroll.horizontalScrollStep = viewport.x
        .scroll.setScrollSize(viewport.x * cast(f32, .layout.pages.count), viewport.y)
    }

    // Reports the page count when horizontal pagination is active.
    mtd const pageCountInternal()->u64 => .horizontalPagination ? .layout.pages.count : 0

    // Reports the zero-based current page.
    mtd const currentPageInternal()->u64 => .pageIndex

    // Moves to a page that exists in the current layout.
    mtd showPageInternal(index: u64)->bool
    {
        if not .horizontalPagination or index >= .layout.pages.count
        {
            return false
        }

        .pageIndex = index
        .scroll.setScrollPos(cast(f32, index) * .viewportSize().x, 0)
        .canvas.invalidate()
        return true
    }
}

public impl HtmlView
{
    // Returns the logical CSS viewport used for media queries, lengths and document layout.
    //
    // In normal flow this follows the display size. A fixed viewport uses the dimensions supplied
    // to [[Gui.HtmlView.setFixedViewport]], with zero dimensions following the display.
    mtd layoutViewport()->Math.Point => .layoutViewportSize()

    // Enables horizontal pages for supported ordinary text flow and reports when the layout cannot be paginated.
    //
    // Flow is the default. Unsupported content leaves Flow active. Disabling pagination restores vertical
    // scrolling at the current page's source position. Page turns use [[Gui.HtmlView.showPage]].
    mtd setHorizontalPagination(enabled: bool)->HtmlPaginationStatus
        where ends .layout.pages => .setHorizontalPaginationInternal(enabled)

    // Returns the current horizontal page count, or zero while Flow layout is active.
    mtd const pageCount()->u64 => .pageCountInternal()

    // Returns the zero-based current page. In Flow mode, this is the last selected page index.
    mtd const currentPage()->u64 => .currentPageInternal()

    // Shows a zero-based horizontal page and returns false when pagination is inactive or the index is outside the page count.
    mtd showPage(index: u64)->bool => .showPageInternal(index)
}

internal impl HtmlView
{
    // Selects the first base href in the document's head. In-memory fragments have a host
    // resource path and keep that path; unsupported URL forms retain the local document path.
    mtd updateResourceBase()->bool
    {
        if .resources.isActive()
        {
            return .updateRemoteBase()
        }

        if .fileName.isEmpty() or .parser.headElement == HtmlNoNode
        {
            return false
        }

        for child in .document.children(.parser.headElement) where .document.constNode(child).tag == .Base and
                                                                   .document.hasAttribute(child, "href")
        {
            let directory = Path.directoryName(.fileName.toString()) orelse ""
            let base      = htmlLocalBaseDirectory(directory, .document.attribute(child, "href"), .localResourceRoot.toString())
            if base.isEmpty() or base == .images.basePath
            {
                return false
            }

            .images.clear()
            .images.basePath = base
            return true
        }

        return false
    }

    // Selects the URL the references of a remote page start from: its first base href, or its own.
    private mtd updateRemoteBase()->bool
    {
        var base = .fileName
        if .parser.headElement != HtmlNoNode
        {
            for child in .document.children(.parser.headElement) where .document.constNode(child).tag == .Base and
                                                                       .document.hasAttribute(child, "href")
            {
                let resolved = .resources.resolve(.fileName.toString(), Latin1.trim(.document.attribute(child, "href")))
                if Utf8.contains(resolved, "://")
                {
                    base = resolved
                }

                break
            }
        }

        if base == .images.basePath
        {
            return false
        }

        .images.clear()
        .images.basePath = base
        return true
    }

    // Returns the store the sheets and pictures of a remote page are read from.
    mtd remoteResources()->maybe *HtmlResourceStore => .resources.isActive() ? ref .resources : null

    // Arranges to announce new requests and to lay out what has arrived, outside the current pass.
    mtd scheduleResources()
        where ends any Application.timers
    {
        if not .resourceTimer and .resources.isActive() and .resources.hasWork()
        {
            .resourceTimer = .addTimer(4_ms)
        }
    }

    // Tells the host what the page wants, then lays out what it has supplied.
    mtd pumpResources()
    {
        if .resourceTimer
        {
            .removeTimer(.resourceTimer)
            .resourceTimer = null
        }

        if not .resources.isActive()
        {
            return
        }

        // What has arrived is laid out first: that is what finds the next references.
        if .resources.arrived
        {
            .applyResources()
        }

        // The addresses are copied: a host can answer at once, and even replace the page.
        var wanted: Array!{struct { url: String, kind: HtmlResourceKind }}
        for entry in .resources.takeRequests()
        {
            wanted.add({entry.url, entry.kind})
        }

        let page = .fileName
        for ref request in wanted
        {
            .sigResourceRequested.call(me, request.url.toString(), request.kind)
            if .fileName != page
            {
                return
            }
        }

        .scheduleResources()
    }

    private mtd applyResources()
    {
        let styles = .resources.stylesStale
        .resources.arrived     = false
        .resources.stylesStale = false
        if .preparation
        {
            .requestPreparation(.Style)
            return
        }

        let top     = .scroll.scrollPosition().y
        let passage = top > 0 ? .readingPosition() : HtmlReadingPosition{}
        if styles
        {
            .styles.clear()
        }

        .rebuild()
        if passage.isValid()
        {
            discard .restoreReadingPosition(passage)
        }

        .invalidate()
    }

    // Brings the sheets up to date with the document, reporting their files against its resource base.
    mtd collectStyleSheets(baseChanged = false)
        where ends .pool.gridTemplates
        where ends .pool.strings
    {
        .pool.clear()
        .styles.collect(ref .document, .documentStyle, .readerMode, .styleSource(), baseChanged)
    }

    private mtd styleSource()->HtmlStyleSource
    {
        return {files: ref .styles.styleFiles,
                directory: .images.basePath.toString(),
                root: .localResourceRoot.toString(),
                remote: .remoteResources()}
    }

    // A publication's cover is measured differently when it fits the reading area.
    mtd updatePackagedSvg()
    {
        let fitPackagedSvg = .documentStyle.fitPackagedSvg and not .localResourceRoot.isEmpty()
        if .images.fitPackagedSvg != fitPackagedSvg
        {
            .images.clear()
            .images.fitPackagedSvg = fitPackagedSvg
        }
    }

    // Recomputes styles and boxes, then places them.
    mtd rebuild()
    {
        if .deferPreparation(.Style)
        {
            return
        }

        .passages = {}
        .canvas.clearTitleTip()
        .canvas.pressedDisclosure = HtmlNoNode
        let viewport      = .layoutViewportSize()
        let regionScrolls = .captureRegionScrolls()

        // Text is measured against the grid it will be drawn on, so the display scale has to be
        // known before the first word is measured.
        let surface = .surface
        if surface
        {
            .layout.deviceScale = surface.dpiScale
        }

        let baseChanged = .updateResourceBase()
        .collectStyleSheets(baseChanged)
        if .hasPendingFragment
        {
            .fragmentTarget = .elementById(.pendingFragment.toString())
        }

        .resolver.resolve(ref .document, ref .styles.sheet, ref .pool, .styleDefaults(), viewport, .darkScheme(), .parser.htmlElement, .fragmentTarget)
        .resolver.match.hoverNode = .hoverElement(.hovered)
        .updatePackagedSvg()
        .layout.build(ref .document, ref .resolver, .theme(), ref .images)
        if .keyboardLinkOrder(.focusedLink) == Swag.U64.Max
        {
            .focusedLink = HtmlNoNode
        }

        .applyLayout()
        .placeDocument()
        .restoreRegionScrolls(regionScrolls.toSlice())
        .scheduleResources()
        .sigDocumentChanged.call(me)
    }

    // Returns the document's authored canvas color, or transparent when the host provides the ground.
    //
    // Uses the current layout's HTML or body background, following the same rule as painting.
    public mtd authoredCanvasBackground()->Color => .painter().canvasBackground().color

    // Returns the title, language, and description declared by the page.
    //
    // The values come from the first `title`, the `lang` of the `html` element, and the first `meta`
    // named `description`; each is empty when the page does not provide it.
    public mtd documentFacts()->HtmlDocumentFacts
    {
        var result: #returntype
        for index in .document.nodes.count
        {
            let element = cast(u32, index)
            let node    = .document.constNode(element)
            if node.kind != .Element
            {
                continue
            }

            switch node.tag
            {
            case .Title where result.title.isEmpty():
                result.title = .document.textContent(element)
                result.title.trim()

            case .Html where result.language.isEmpty():
                result.language = Latin1.trim(.document.attribute(element, "lang"))

            case .Meta where result.description.isEmpty() and Latin1.compare(.document.attribute(element, "name"), "description", ignoreCase: true) == 0:
                result.description = Latin1.trim(.document.attribute(element, "content"))

            default:
                break
            }
        }

        return result
    }

    // Returns owned, visible h1 through h6 headings in document order.
    //
    // Offsets address the current source and survive changes of zoom or width. Refresh the
    // snapshot on [[Gui.HtmlView.sigDocumentChanged]], including local document navigation.
    public mtd headings()->Array!{DocumentHeading}
    {
        var result: #returntype
        for index in .document.nodes.count
        {
            let node = .document.constNode(cast(u32, index))
            if node.kind != .Element or node.tag < .H1 or node.tag > .H6
            {
                continue
            }

            let box = .layout.nodeBox.tryFind(cast(u32, index))
            if not box or
               .layout.constBox(box.value).rect.height <= 0 or
               not .layout.constStyle(.layout.constBox(box.value).style).visible
            {
                continue
            }

            var heading: DocumentHeading
            heading.title = .document.textContent(cast(u32, index))
            heading.title.trim()
            heading.level        = cast(u32, node.tag) - cast(u32, HtmlTag.H1) + 1
            heading.sourceOffset = node.sourceOffset
            if not heading.title.isEmpty()
            {
                result.add(#move heading)
            }
        }

        return result
    }

    // Captures independently scrolled element positions before a streaming rebuild replaces the
    // box tree. Node indices remain stable while the parser appends source.
    mtd captureRegionScrolls()->Array!{HtmlRegionScrollState}
    {
        var result: #returntype
        for box in .layout.boxes where box.node != HtmlNoNode and box.scrollTop > 0
        {
            var state: HtmlRegionScrollState
            state.node = box.node
            state.top  = box.scrollTop
            result.add(state)
        }

        return result
    }

    mtd restoreRegionScrolls(states: [..] const HtmlRegionScrollState)
    {
        for state in states
        {
            let found = .layout.nodeBox.tryFind(state.node)
            if not found
            {
                continue
            }

            let box = .layout.box(found.value)
            if not box.scrollable
            {
                continue
            }

            box.scrollTop = Math.clamp(state.top, 0, Math.max(box.scrollHeight - box.content.height, 0))
        }
    }

    // Runs the layout for the current viewport and updates what can be scrolled.
    mtd placeDocument()
    {
        let viewport       = .viewportSize()
        let layoutViewport = .layoutViewportSize()
        if .layout.root == HtmlNoNode
        {
            return
        }

        if .deferPreparation(.Place)
        {
            return
        }

        let previous  = .horizontalPagination ? .readingPosition() : HtmlReadingPosition{}
        let sourceTop = .readingPageTop()
        .layout.layout(layoutViewport.x, layoutViewport.y, anchorFixed: not .embedded and not .hasFixedViewport)

        if .hasFixedViewport
        {
            .horizontalPagination = false
            .paginationStatus     = .Ready
            if .fixedViewportZoom <= 100
            {
                .fixedResizePending = false
                .scroll.updateFlags(.DisableHorizontal | .HideBars)
                .scroll.setScrollSize(viewport.x, viewport.y)
                .scroll.setScrollPos(0, 0)
            }
            else
            {
                .scroll.updateFlags(remove: .DisableHorizontal | .HideBars)
                for _ in 2
                {
                    let display = .viewportSize()
                    let scale   = Math.min(display.x / layoutViewport.x, display.y / layoutViewport.y) * cast(f32, .fixedViewportZoom) / 100
                    .scroll.setScrollSize(Math.max(display.x, layoutViewport.x * scale),
                                          Math.max(display.y, layoutViewport.y * scale))
                }

                let display = .viewportSize()
                if .fixedResizePending
                {
                    .fixedResizePending = false
                    let center   = Math.Point{display.x * 0.5, display.y * 0.5}
                    let mapped   = .fixedViewportTransform().transformPoint(cast(Math.Vector2, .fixedResizeAnchor))
                    let position = .scroll.scrollPosition()
                    .scroll.setScrollPos(position.x + mapped.x - center.x,
                                         position.y + mapped.y - center.y)
                }
            }

            let display = .viewportSize()
            .canvas.setPosition(Math.Rectangle{0, 0, display.x, display.y})
            .canvas.invalidate()
            return
        }

        .presentLayout(previous, sourceTop)
    }

    // Gives a completed layout to the scroll surface. Horizontal pages open on the one showing the
    // `previous` passage, or the document line `sourceTop` when no passage was captured.
    mtd presentLayout(previous: HtmlReadingPosition, sourceTop: f32)
        where ends .layout.pages
    {
        let viewport = .viewportSize()
        if .horizontalPagination
        {
            if .layout.paginate(viewport.x, viewport.y)
            {
                .canvas.setPosition(Math.Rectangle{0, 0, viewport.x, viewport.y})
                if not .scroll.flags.has(.HideBars) or .scroll.flags.has(.DisableHorizontal)
                {
                    .scroll.updateFlags(.HideBars, remove: .DisableHorizontal)
                }

                .sizePageStrip()
                .pageIndex = previous.isValid() ? .pageAtPosition(previous) : .layout.pageAt(sourceTop)
                discard .showPage(.pageIndex)
                .canvas.invalidate()
                return
            }

            .horizontalPagination = false
            .paginationStatus     = .Unsupported
            .placeFlowDocument()
            .scroll.setScrollPos(0, sourceTop)
            if previous.isValid()
            {
                discard .restoreReadingPosition(previous)
            }

            return
        }

        .placeFlowDocument()
    }

    private mtd placeFlowDocument()
    {
        if .scroll.flags.has(.DisableHorizontal) != .embedded or .scroll.flags.has(.HideBars)
        {
            if .embedded
            {
                .scroll.updateFlags(.DisableHorizontal, remove: .HideBars)
            }
            else
            {
                .scroll.updateFlags(remove: .DisableHorizontal | .HideBars)
            }
        }

        // Keep the canvas viewport-sized. The document's overflow changes the scroll extent,
        // while line breaking and percentage lengths still use the viewport.
        let viewport      = .viewportSize()
        let laidOutHeight = Math.max(.layout.documentHeight, viewport.y)

        // Every extent lays the page out again, with and without its bar. The first window of a file
        // gives the extent of the file at once, and not its own first.
        let virtualHeight = not .virtualSource ? 0 : .virtualHeight > 0 ? .virtualHeight : .estimatedVirtualHeight(viewport.y)
        let height        = .embedded ? viewport.y : virtualHeight > 0 ? virtualHeight : laidOutHeight
        let width         = .embedded ? viewport.x : Math.max(.layout.documentWidth, viewport.x)

        // Updating the extent already clamps the viewport. Reapplying its position would
        // cancel an active glide every time streaming publishes another layout.
        .scroll.setScrollSize(width, height)
        let display = .viewportSize()
        .canvas.setPosition(Math.Rectangle{0, 0, display.x, display.y})
        let step = Math.max(cast(f32, .documentStyle.bodyFontSize) * 3, 24)
        .scroll.horizontalScrollStep = step
        .scroll.verticalScrollStep   = step
        .canvas.invalidate()
    }

    // Recognizes the shape generated documentation uses for source listings and retains the
    // bounded shell needed to style independent windows of its `<pre><code>` content.
    private mtd prepareVirtualSource()->bool
    {
        if .fileSize < HtmlVirtualSourceThreshold or .encoding != .Utf8
        {
            return false
        }

        let contentStart = catch .stream.position() { return false }
        let probe        = catch .stream.readTextChunk(HtmlVirtualProbeSize, .encoding)
        {
            discard catch .stream.seek(.Begin, contentStart)
            return false
        }

        let headClose     = Utf8.indexOf(probe.toString(), "</head>", 0, .Latin1NoCase)
        let bodyStart     = Utf8.indexOf(probe.toString(), "<body", 0, .Latin1NoCase)
        let preStart      = Utf8.indexOf(probe.toString(), "<pre", bodyStart == Swag.U64.Max ? 0 : bodyStart, .Latin1NoCase)
        let codeStart     = Utf8.indexOf(probe.toString(), "<code", preStart == Swag.U64.Max ? 0 : preStart, .Latin1NoCase)
        let bodyEnd       = bodyStart == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(probe.toString(), '>'_rune, bodyStart)
        let preEnd        = preStart == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(probe.toString(), '>'_rune, preStart)
        let codeEnd       = codeStart == Swag.U64.Max ? Swag.U64.Max : Utf8.indexOf(probe.toString(), '>'_rune, codeStart)
        let sourceListing = bodyEnd != Swag.U64.Max and
                            preEnd != Swag.U64.Max and
                            codeEnd != Swag.U64.Max and
                            Utf8.indexOf(probe.toString(), "<a href=#", codeEnd + 1, .Latin1NoCase) != Swag.U64.Max

        // A valid page can omit both head tags. Keep its complete opening markup so every
        // resident window inherits the same styles, metadata and body attributes.
        if bodyEnd != Swag.U64.Max
        {
            .virtualPrefix = String.from(probe.toString()[0 to bodyEnd])
        }
        else
        {
            .virtualPrefix = headClose == Swag.U64.Max ? "<html><head></head>" : String.from(probe.toString()[0 until headClose + ("</head>").count])
            .virtualPrefix += "<body>"
        }

        if sourceListing
        {
            .virtualPrefix       += probe.toString()[preStart to preEnd]
            .virtualPrefix       += probe.toString()[codeStart to codeEnd]
            .virtualSuffix       = "</code></pre></body></html>"
            .virtualContentStart = contentStart + codeEnd + 1
            .virtualPreformatted = true
        }
        else
        {
            .virtualSuffix       = "</body></html>"
            .virtualContentStart = bodyEnd == Swag.U64.Max ? contentStart : contentStart + bodyEnd + 1
        }

        .virtualSource = true
        .stream.close()
        return true
    }

    // Decides how the open stream spells its characters and leaves it at the first content byte.
    //
    // A byte-order mark answers on its own and is not content; a `charset=` declaration within
    // the probe answers next; what remains is decided by the bytes through
    // [[Core.Text.detectEncoding]].
    mtd detectDocumentEncoding()->Text.Encoding
    {
        var probe: Array!{u8}
        probe.resize(HtmlCharsetProbeSize)
        let count = catch .stream.read(probe.toSlice()) orelse 0
        probe.resize(count)

        var result       = Text.detectEncoding(probe.toSlice())
        var contentStart = 0_u64
        .encodingSource = .Content
        if Text.hasBom(probe.toSlice(), result)
        {
            contentStart    = Text.bomLength(result)
            .encodingSource = .ByteOrderMark
        }
        else
        {
            let declared = htmlDeclaredEncoding(cast(string, probe.toSlice()))
            if declared.matched
            {
                result = declared.encoding
                .encodingSource = .Declaration
            }
        }

        // A stream that cannot rewind cannot stream the document; the next read reports that
        // through the existing failure path, and the encoding answer no longer matters.
        catch .stream.seek(.Begin, contentStart) { return .Utf8 }

        return result
    }

    // Distinguishes exact EOF from remaining encoded bytes when the decoded stream reaches its cap.
    private mtd hasUnreadSourceBytes()->bool
    {
        let position = catch .stream.position() { return true }
        let size     = catch .stream.size() { return true }
        return position < size
    }

    // Feeds one bounded batch of source into the parser.
    mtd streamStep()
    {
        if not .sourceDone
        {
            var readOutcome: Swag.Error
            let chunk     = catch .stream.readTextChunk(HtmlStreamChunkSize, .encoding) into readOutcome orelse {}
            let readError = readOutcome.value()
            if readError != null
            {
                .reportLoadFailure(Errors.message(readError))
                .finishSource("<p>Unable to read this HTML document.</p>")
            }
            else if chunk.isEmpty()
            {
                // The depth cap behaves like the size cap: the reader is told what was cut
                // rather than shown a silently flattened rendering.
                .finishSource(.parser.depthCapped ? "<p>This document nests its elements too deeply; the deepest levels were flattened.</p>" : "")
            }
            else
            {
                .parser.feed(chunk.toString())
                .bytesRead += chunk.length
                if .bytesRead >= HtmlMaxDocumentSize
                {
                    // Decoding can expand one bounded input chunk past the limit, even if that
                    // chunk also reaches EOF. Otherwise, an exact decoded-byte match is only a
                    // truncation when encoded source bytes remain unread.
                    if .bytesRead > HtmlMaxDocumentSize or
                       (.bytesRead == HtmlMaxDocumentSize and .hasUnreadSourceBytes())
                    {
                        .finishSource("<p>This document is too large to be displayed in full; the rest of the file was not read.</p>")
                    }
                }
            }
        }

        // A partial rendering is produced at growing intervals, so a long document shows its
        // beginning quickly without paying for a full pass on every chunk. A pending navigation
        // rebuilds as soon as its parsed target is ready instead of waiting behind that schedule.
        let fragmentReady = .hasPendingFragment and .elementById(.pendingFragment.toString()) != HtmlNoNode
        let revealReady   = .hasReveal and .revealOffset < .bytesRead
        if .isPrepared()
        {
            // The first screens are laid out already. The rest is worth one pass, on a worker, once
            // the parser no longer writes the document that pass reads.
            if .sourceDone
            {
                .layoutPending = true
                .rebuild()
            }
        }
        else if .sourceDone or
                (.bytesRead >= .nextRefresh and .fileSize < HtmlPreparedSourceSize) or
                (.layout.root == HtmlNoNode and .bytesRead > 0) or
                fragmentReady or
                revealReady
        {
            if not .sourceDone
            {
                .nextRefresh = .bytesRead * 4
            }

            .rebuild()
            .resolvePending()
        }

        if not .sourceDone
        {
            .scheduleMore()
        }
    }

    mtd reportLoadFailure(reason: string)
    {
        .failureReason = reason
        if .failureReason.isEmpty()
        {
            .failureReason = "HTML source could not be read"
        }

        .sigLoadFailed.call(me, .failureReason.toString())
    }

    private mtd finishSource(notice: string)
    {
        if notice.count
        {
            .parser.feed(notice)
        }

        .parser.finish()
        .sourceDone = true
        .stream.close()
    }

    mtd scheduleMore()
        where ends any Application.timers
    {
        if .loadTimer or .preparation or (.sourceDone and not .virtualPendingSeek)
        {
            return
        }

        .loadTimer = .addTimer(4_ms)
    }

    mtd stopLoading()
        where ends any Application.timersToDelete
    {
        if .loadTimer
        {
            .removeTimer(.loadTimer)
            .loadTimer = null
        }

        .stream.close()
    }

    // Acts on a search or a reveal that was waiting for the bytes it needs.
    mtd resolvePending()
    {
        if .hasPendingFragment
        {
            if .fragmentTarget != HtmlNoNode
            {
                .hasPendingFragment = false
                .pendingFragment.clear()
                discard .scrollToNode(.fragmentTarget, useScrollMargin: true)
            }
            else if not .isLoading()
            {
                .hasPendingFragment = false
                .pendingFragment.clear()
            }
        }

        if .hasReveal and (not .isLoading() or .revealOffset < .bytesRead)
        {
            .hasReveal = false
            if not .pendingSearch.isEmpty() and .highlightSourceMatch(.revealOffset, .pendingSearch.toString())
            {
                .pendingSearch.clear()
            }
            else
            {
                discard .scrollToNode(.nodeAtSourceOffset(.revealOffset))
            }
        }

        if not .pendingSearch.isEmpty() and .findText(.pendingSearch.toString())
        {
            .pendingSearch.clear()
        }

        if .pendingPosition.isValid() and (not .isLoading() or .pendingPosition.sourceByteOffset() < .bytesRead)
        {
            let position = .pendingPosition
            .pendingPosition = {}
            discard .restoreReadingPosition(position)
        }

        if not .isLoading() and .pendingPassageLength
        {
            let length = .pendingPassageLength
            .pendingPassageLength = 0
            discard .revealText(.pendingPassage, length)
        }
    }

    // Returns the node the given byte offset of the source belongs to.
    mtd const nodeAtSourceOffset(offset: u64)->u32
    {
        var best       = HtmlNoNode
        var bestOffset = 0_u64
        for index in .document.nodes.count
        {
            let node = .document.constNode(cast(u32, index))
            if node.kind == .Document or node.sourceOffset > offset
            {
                continue
            }

            if best != HtmlNoNode and node.sourceOffset < bestOffset
            {
                continue
            }

            best       = cast(u32, index)
            bestOffset = node.sourceOffset
        }

        return best
    }

    // Highlights the exact rendered text range named by a source-file match.
    private mtd highlightSourceMatch(offset: u64, text: string)->bool
    {
        if .virtualSource
        {
            return false
        }

        let nodeIndex = .nodeAtSourceOffset(offset)
        if nodeIndex == HtmlNoNode
        {
            return false
        }

        let node = .document.constNode(nodeIndex)
        if node.kind != .Text or offset < node.sourceOffset or not .isSearchableText(nodeIndex)
        {
            return false
        }

        let start = offset - node.sourceOffset
        if start + text.count > node.text.count
        {
            return false
        }

        return .markSearch({nodeIndex, start}, {nodeIndex, start + text.count})
    }

    // Marks a passage and brings its first line into view.
    private mtd markSearch(first, last: HtmlTextPlace)->bool
    {
        .searchNode    = first.node
        .searchStart   = first.offset
        .searchEndNode = last.node
        .searchEnd     = last.offset
        let shown = .scrollToNode(first.node)
        .revealSearchInViewport()
        .canvas.invalidate()
        return shown
    }

    // Returns the element carrying an identifier, or `HtmlNoNode` when the document has none.
    public mtd const elementById(id: string)->u32
    {
        if not id.count
        {
            return HtmlNoNode
        }

        for index in .document.nodes.count where .document.id(cast(u32, index)) == id
        {
            return cast(u32, index)
        }

        return HtmlNoNode
    }

    // Returns the source byte offset of the element carrying `id`, or `U64.Max` when absent.
    //
    // It follows the source-offset convention of [[Gui.HtmlView.readingOffset]], so a reader can
    // tell whether a fragment lies before the text being read.
    public mtd const fragmentOffset(id: string)->u64
    {
        let node = .elementById(id)
        return node == HtmlNoNode ? Swag.U64.Max : .document.constNode(node).sourceOffset
    }

    // Scrolls to the element a document-internal reference names.
    //
    // Returns false when the reference points outside the document, which is what tells the
    // caller to treat the link as a destination of its own.
    public mtd navigateToFragment(url: string)->bool
        where ends any Application.timers
    {
        let hash = Utf8.indexOf(url, '#'_rune)
        if hash != 0
        {
            return false
        }

        // An identifier outside ASCII is written with escapes in a link. An exact match still wins.
        var fragment = String.from(url[1 to])
        var target   = .elementById(fragment.toString())
        if target == HtmlNoNode and Utf8.contains(fragment, '%'_rune)
        {
            fragment = htmlDecodePercent(url[1 to])
            target   = .elementById(fragment.toString())
        }

        let top = fragment.isEmpty()
        .hasPendingFragment = not top and target == HtmlNoNode and .isLoading()
        if .hasPendingFragment
        {
            .pendingFragment = fragment
            .scheduleMore()
        }
        else
        {
            .pendingFragment.clear()
        }

        if target != .fragmentTarget
        {
            .fragmentTarget = target
            if .styles.sheet.hasTargetSelectors
            {
                .rebuild()
            }
        }

        if top
        {
            let position = .scroll.scrollPosition()
            .scroll.setScrollPos(position.x, 0)
        }
        else if target != HtmlNoNode
        {
            discard .scrollToNode(target, useScrollMargin: true)
        }

        // A fragment belongs to this document even when no matching element exists.
        return true
    }

    // Returns the box that draws a node, walking up to the element that contains it.
    mtd const boxOfNode(node: u32)->u32
    {
        var walk = node
        while walk != HtmlNoNode
        {
            let found = .layout.nodeBox.tryFind(walk)
            if found
            {
                return found.value
            }

            walk = .document.constNode(walk).parent
        }

        return HtmlNoNode
    }

    private mtd const isSearchableText(node: u32)->bool => not .document.hidesDisclosureText(node) and .isRenderedNode(node)

    private mtd const isRenderedNode(node: u32)->bool
    {
        let style = .layout.styleOfNode(node)
        if not style.visible or style.display == .None
        {
            return false
        }

        var walk = .document.constNode(node).parent
        while walk != HtmlNoNode
        {
            if .document.constNode(walk).kind == .Element and
               .layout.styleOfNode(walk).display == .None
            {
                return false
            }

            walk = .document.constNode(walk).parent
        }

        return true
    }

    // Positive tabindex values precede the ordinary document-order stops.
    private mtd const keyboardLinkOrder(node: u32)->u64
    {
        if node == HtmlNoNode or
           .document.constNode(node).tag != .A or
           not .document.attribute(node, "href").count or
           not .isRenderedNode(node) or
           .boxOfNode(node) == HtmlNoNode
        {
            return Swag.U64.Max
        }

        let indexText = Latin1.trim(.document.attribute(node, "tabindex"))
        var index: s32
        if indexText.count
        {
            index = catch StrConv.parseS32(indexText).value orelse 0
        }

        if index < 0
        {
            return Swag.U64.Max
        }

        let order = index > 0 ? cast(u32, Math.min(index, 32_767)) : Swag.U32.Max
        return (cast(u64, order) << 32) | cast(u64, node)
    }

    private mtd moveLinkFocus(backward: bool)->bool
    {
        let current = .keyboardLinkOrder(.focusedLink)
        let edge    = backward ? Swag.U64.Max : 0_u64
        let start   = current == Swag.U64.Max ? edge : current
        var best    = backward ? 0_u64 : Swag.U64.Max
        var target  = HtmlNoNode
        for n in .document.nodes.count
        {
            let node  = cast(u32, n)
            let order = .keyboardLinkOrder(node)
            if order != Swag.U64.Max and
               (backward ? order < start and order > best : order > start and order < best)
            {
                best   = order
                target = node
            }
        }

        .focusedLink = target
        if target != HtmlNoNode
        {
            .app().setFocusVisible(true)
            discard .scrollToNode(target, onlyIfHidden: true)
        }

        .canvas.invalidate()
        return target != HtmlNoNode
    }

    // The named ancestor can hold block siblings, in which case inline fragments live in
    // anonymous child boxes rather than in the ancestor's own item list.
    private func inlineNodeRect(box: *const HtmlBox, node: u32)->Math.Rectangle
    {
        for item in box.items where item.node == node and (item.visible or item.kind == .OpenInline)
        {
            return {item.x, item.y, Math.max(item.width, 1), Math.max(item.ascent + item.descent, 1)}
        }

        return {}
    }

    // Brings the box that draws a node into view.
    mtd scrollToNode(node: u32, useScrollMargin = false, onlyIfHidden = false)->bool
    {
        if node == HtmlNoNode
        {
            return false
        }

        let box = .boxOfNode(node)
        if box == HtmlNoNode
        {
            return false
        }

        if .layout.isViewportFixed(box)
        {
            return true
        }

        // Find the line a run or an inline fragment belongs to, rather than using the start of
        // its containing block for navigation.
        let target = .layout.constBox(box)
        var rect   = target.rect
        var item   = HtmlView.inlineNodeRect(target, node)
        if onlyIfHidden and item.isEmpty() and target.node != node
        {
            for child in target.children
            {
                let wrapper = .layout.constBox(child)
                if wrapper.node == HtmlNoNode
                {
                    item = HtmlView.inlineNodeRect(wrapper, node)
                    if not item.isEmpty()
                    {
                        break
                    }
                }
            }
        }

        if not item.isEmpty()
        {
            rect = item
        }

        var clearance = HtmlRevealClearance
        if useScrollMargin
        {
            let style = .layout.constStyle(target.style)
            clearance = .layout.resolveLength(style.scrollMarginTop, target.style, .layout.viewport.x)
        }

        if .hasFixedViewport
        {
            var bounds = onlyIfHidden ? rect : target.rect
            bounds.y = Math.max(rect.y - clearance, 0)
            let display  = .fixedViewportTransform().transformBounds(bounds)
            let client   = .scroll.view.paddedClientRect()
            let position = .scroll.scrollPosition()
            var x        = position.x
            var y        = position.y
            if display.x < 0
            {
                x = Math.max(position.x + display.x, 0)
            }
            else if display.right() > client.width
            {
                x += display.right() - client.width
            }

            if display.y < 0
            {
                y = Math.max(position.y + display.y, 0)
            }
            else if display.bottom() > client.height
            {
                y += display.bottom() - client.height
            }

            .scroll.setScrollPos(x, y)
            .canvas.invalidate()
            return true
        }

        if .horizontalPagination
        {
            return .showPage(.layout.pageAt(rect.y))
        }

        let position = .scroll.scrollPosition()
        let origin   = .virtualSource ? .virtualOrigin : 0
        let viewport = .viewportSize()
        var x        = position.x
        if (useScrollMargin or onlyIfHidden) and (rect.x < x or rect.x >= x + viewport.x)
        {
            x = rect.x
        }

        var y = Math.max(origin + rect.y - clearance, 0)
        if onlyIfHidden and
           origin + rect.y >= position.y and
           origin + rect.y + rect.height <= position.y + viewport.y
        {
            y = position.y
        }

        .scroll.setScrollPos(x, y)
        .canvas.invalidate()
        return true
    }

    // Follows a local document link in this view, preserving the host callback for URLs and
    // destinations this offline renderer does not own.
    private mtd navigateToLocalDocument(url: string)->bool
    {
        if .images.basePath.isEmpty() or not url.count
        {
            return false
        }

        let fileName = .localLinkFile(url)
        if not File.exists(fileName.toString())
        {
            return false
        }

        let hash     = Utf8.indexOf(url, '#'_rune)
        let fragment = hash == Swag.U64.Max ? "" : url[hash + 1 to]
        if Path.equals(fileName.toString(), .fileName.toString())
        {
            return hash == Swag.U64.Max ? true : .navigateToFragment(Format.toString("#%", fragment).toString())
        }

        // Both strings are owned: the reset releases the document the link was read from.
        let target = htmlDecodePercent(fragment)
        let root   = String.from(.localResourceRoot)
        .loadFile(fileName.toString(), target.toString(), root.toString())
        return true
    }

    // Returns the file a link of this document names, whether it exists or not.
    //
    // A link to a folder names its `index.html`. The result is empty for a fragment of the page
    // itself, for a web address, for in-memory content, and for a path outside the resource root.
    public mtd const localLinkFile(url: string)->String
    {
        if .resources.isActive()
        {
            return {}
        }

        let fileName = htmlLocalLinkPath(.images.basePath.toString(), url, .localResourceRoot.toString())
        return not fileName.isEmpty() and Directory.exists(fileName.toString()) ? Path.combine(fileName, "index.html") : fileName
    }

    // Follows a fragment or a link to a local page, as activating it in the page does.
    //
    // [[Gui.HtmlView.linkHandler]] is not consulted, so a handler can call this. Returns false when
    // this view cannot show the destination, and emits no signal for it.
    public mtd followLink(url: string)->bool
        where ends any Application.timers => not .embedded and (.navigateToFragment(url) or .navigateToLocalDocument(url))

    // Replaces the page with another local file and returns to a passage captured in it.
    //
    // The style, the resource root and the signals stay. `position` comes from
    // [[Gui.HtmlView.readingPosition]] while the same file was shown; without one, the page opens at
    // its top. The passage is restored once a page still loading has reached it.
    public mtd openFile(fileName: string, position: HtmlReadingPosition = {})
        where ends .document.nodes
    {
        let path = String.from(fileName)
        let root = String.from(.localResourceRoot)
        .loadFile(path.toString(), resourceRoot: root.toString())
        .pendingPosition = position
        .resolvePending()
    }

    // Follows what the reader activated: here when the view can, otherwise through the host.
    mtd followActivation(url: string)
    {
        if not .resources.isActive() or Utf8.startsWith(url, "#")
        {
            if not .activateLink(url)
            {
                .sigLinkActivated.call(me, url)
            }

            return
        }

        // The host gets the absolute URL, and nothing for a reference it refuses to resolve.
        let target = .resources.resolve(.images.basePath.toString(), url)
        if target.isEmpty()
        {
            return
        }

        let hash = Utf8.indexOf(target.toString(), '#'_rune)
        if hash != Swag.U64.Max
        {
            let page = .fileName.toString()
            let end  = Math.min(page.count, Utf8.indexOf(page, '#'_rune))
            if target.toString()[until hash] == page[until end] and
               .navigateToFragment(Format.toString("#%", target.toString()[hash + 1 to]).toString())
            {
                return
            }
        }

        if not (.linkHandler and .linkHandler(me, target.toString()))
        {
            .sigLinkActivated.call(me, target.toString())
        }
    }

    private mtd activateLink(url: string)->bool
    {
        if .linkHandler and .linkHandler(me, url)
        {
            return true
        }

        if .embedded
        {
            return false
        }

        if .navigateToFragment(url)
        {
            return true
        }

        return .navigateToLocalDocument(url)
    }

    // Returns the text of the displayed page, for finding words in it.
    //
    // Text the page hides is blanked with line feeds, which leaves every other offset where
    // [[Gui.HtmlDocumentText.parse]] puts it for the same source. While
    // [[Gui.HtmlView.isLoading]] remains true, the text ends where reading has reached. A very large
    // generated source shows one window at a time, and only that window has text.
    public mtd documentText()->HtmlDocumentText
    {
        var result = HtmlDocumentText.read(ref .document)
        if .layout.root == HtmlNoNode
        {
            return result
        }

        var node   = HtmlNoNode
        var hidden = false
        for run in result.runs
        {
            if run.node != node
            {
                node   = run.node
                hidden = not .isSearchableText(node)
            }

            if hidden
            {
                result.blank(run)
            }
        }

        return result
    }

    // Marks one passage of [[Gui.HtmlView.documentText]] and scrolls to it.
    //
    // `offset` and `length` count bytes. A page still loading marks the passage once it is complete.
    // Returns false when the passage is outside the text or nothing of it is drawn.
    public mtd revealText(offset, length: u64)->bool
    {
        if .isLoading()
        {
            .pendingPassage       = offset
            .pendingPassageLength = length
            return length != 0
        }

        // Stepping through the matches of a long document reads its text once.
        if .passages.runs.isEmpty()
        {
            .passages = HtmlDocumentText.read(ref .document)
        }

        let places = .passages.locate(offset, length)
        return places.first.node != HtmlNoNode and .markSearch(places.first, places.last)
    }

    // Finds `text` after the current match without regard to letter case, wrapping once at the end.
    //
    // The words are looked for in [[Gui.HtmlView.documentText]], so a phrase may cross inline markup.
    public mtd findText(text: string)->bool
    {
        let content = .documentText()
        let matches = HtmlView.matchesOf(ref content, text)
        if matches.isEmpty()
        {
            return false
        }

        var chosen = 0_u64
        if .searchNode != HtmlNoNode
        {
            // A revealed place marks no text: the search goes on after the node it names.
            let marked = .searchNode != .searchEndNode or .searchEnd > .searchStart
            let from   = content.offsetAfter({.searchEndNode, marked ? .searchEnd : Swag.U64.Max})
            for match, index in matches where match.start >= from
            {
                chosen = index
                break
            }
        }

        return .revealMatch(ref content, matches[chosen])
    }

    private func matchesOf(content: *const HtmlDocumentText, text: string)->Array!{Text.NameSpan}
    {
        var matcher = catch Text.NameMatcher.create(text, {comparisonType: .UnicodeNoCase}) { return {} }
        return matcher.findAll(content.text.toString())
    }

    private mtd revealMatch(content: *const HtmlDocumentText, match: Text.NameSpan)->bool
    {
        let places = content.locate(match.start, match.length)
        return places.first.node != HtmlNoNode and .markSearch(places.first, places.last)
    }

    mtd searchMatchCount(text: string)->u64
    {
        if not text.count
        {
            return 0
        }

        let content = .documentText()
        return HtmlView.matchesOf(ref content, text).count
    }

    mtd findTextOccurrence(text: string, occurrence: u64)->bool
    {
        .clearSearchHighlight()
        let content = .documentText()
        let matches = HtmlView.matchesOf(ref content, text)
        return occurrence < matches.count and .revealMatch(ref content, matches[occurrence])
    }

    // Moves the viewport from the paragraph that was scrolled to onto the marked words, which can
    // stand many lines below its first one, or beside a wide page's left edge.
    private mtd revealSearchInViewport()
    {
        if .embedded or .hasFixedViewport
        {
            return
        }

        if .horizontalPagination
        {
            for ref box in .layout.boxes
            {
                for ref item in box.items where item.visible and item.node == .searchNode and item.sourceEnd > .searchStart
                {
                    discard .showPage(.layout.pageAt(item.y))
                    return
                }
            }

            return
        }

        // A passage inside a scrolling region is placed by the region.
        let box = .boxOfNode(.searchNode)
        if box == HtmlNoNode or not .isRootReadingBox(box)
        {
            return
        }

        var bounds: Math.Rectangle
        if not .painter().searchMatchRect(ref bounds)
        {
            return
        }

        let viewport = .viewportSize()
        let position = .scroll.scrollPosition()
        var x        = position.x
        var y        = position.y
        if .layout.documentWidth > viewport.x
        {
            if bounds.x < 0 or bounds.width >= viewport.x
            {
                x += bounds.x
            }
            else if bounds.right() > viewport.x
            {
                x += bounds.right() - viewport.x
            }
        }

        // A view too short to show a line has nothing to gain from being moved onto it.
        if viewport.y >= HtmlRevealClearance and (bounds.y < 0 or bounds.bottom() > viewport.y)
        {
            y += bounds.y - Math.min(HtmlRevealClearance, viewport.y / 4)
        }

        if x != position.x or y != position.y
        {
            .scroll.setScrollPos(x, Math.max(y, 0))
        }
    }

    // Clears the current match when an embedding document starts another search.
    mtd clearSearchHighlight()
    {
        .searchNode    = HtmlNoNode
        .searchEndNode = HtmlNoNode
        .searchStart   = 0
        .searchEnd     = 0
        .canvas.invalidate()
    }

    // Returns the selection normalized to document order, with `has` false when it is empty.
    mtd const selectionRange()->struct { startNode: u32, startOffset: u64, endNode: u32, endOffset: u64, has: bool }
    {
        var result: #returntype
        if .selAnchorNode == HtmlNoNode or .selCaretNode == HtmlNoNode
        {
            return result
        }

        if .selAnchorNode == .selCaretNode and .selAnchorOffset == .selCaretOffset
        {
            return result
        }

        let anchorFirst = .selAnchorNode < .selCaretNode or (.selAnchorNode == .selCaretNode and .selAnchorOffset < .selCaretOffset)
        result.startNode   = anchorFirst ? .selAnchorNode : .selCaretNode
        result.startOffset = anchorFirst ? .selAnchorOffset : .selCaretOffset
        result.endNode     = anchorFirst ? .selCaretNode : .selAnchorNode
        result.endOffset   = anchorFirst ? .selCaretOffset : .selAnchorOffset
        result.has         = true
        return result
    }

    // Reports whether the reader selected something.
    public mtd const hasSelection()->bool => .selectionRange().has

    // Empties the selection.
    public mtd clearSelection()
    {
        if .selAnchorNode == HtmlNoNode and .selCaretNode == HtmlNoNode
        {
            return
        }

        .selAnchorNode = HtmlNoNode
        .selCaretNode  = HtmlNoNode
        .selAnchorOffset, .selCaretOffset = 0
        .selecting     = false
        .canvas.invalidate()
    }

    // Selects the whole document text.
    public mtd selectAll()
    {
        var first = HtmlNoNode
        var last  = HtmlNoNode
        for index in .document.nodes.count
        {
            let node = .document.constNode(cast(u32, index))
            if node.kind != .Text or not node.text.count
            {
                continue
            }

            if first == HtmlNoNode
            {
                first = cast(u32, index)
            }

            last = cast(u32, index)
        }

        if first == HtmlNoNode
        {
            return
        }

        .selAnchorNode   = first
        .selAnchorOffset = 0
        .selCaretNode    = last
        .selCaretOffset  = .document.constNode(last).text.count
        .canvas.invalidate()
    }

    // Returns the selected text, one space per soft line break and one line per block.
    public mtd selectedText()->String
    {
        var result: #returntype
        var painter = .painter()
        painter.collectSelection(ref result)
        return result
    }

    // Puts the selected text on the clipboard, and reports whether there was one.
    public mtd copySelection()->bool => Clipboard.copyText(.selectedText().toString())

    const CtxCopy      = "Html.CtxCopy"
    const CtxSelectAll = "Html.CtxSelectAll"

    // Offers the reading vocabulary at `surfacePos`: what a read-only document can give the
    // clipboard, with the same shortcuts the keyboard already binds.
    mtd showContextMenu(surfacePos: Math.Point)
        where ends any SurfaceWnd.children
        where ends any Wnd.children
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addItem(strings().edit_Copy, CtxCopy, shortcut: "Ctrl C", disabled: not .hasSelection())
        menu.addSeparator()
        menu.addItem(strings().edit_SelectAll, CtxSelectAll, shortcut: "Ctrl A")

        let picked = menu.doModal(surfacePos, .TopLeft, autoDestroy: true) orelse ""
        switch picked
        {
        case CtxCopy:      discard .copySelection()
        case CtxSelectAll: .selectAll()
        }
    }

    // Selects the word around one text position, the double-click gesture.
    mtd selectWordAt(node: u32, offset: u64)
    {
        if node == HtmlNoNode or cast(u64, node) >= .document.nodes.count
        {
            return
        }

        let source = .document.textOf(node)
        if not source.count
        {
            return
        }

        // One pass records where each rune starts and whether it belongs to a word; the word is
        // then the run of word runes around the rune holding the offset, or that rune alone.
        var starts: Array!{u64}
        var words:  Array!{bool}
        var scan = 0_u64
        while scan < source.count
        {
            let {c: value, eat} = Utf8.decodeRune(source[scan to])
            starts.add(scan)
            words.add(Unicode.isLetterOrDigit(value) or value == '_'_rune)
            scan += eat
        }

        starts.add(scan)
        let position  = Math.min(offset, source.count - 1)
        var runeIndex = 0_u64
        for i in words.count where starts[i] <= position
        {
            runeIndex = i
        }

        var lo = runeIndex
        var hi = runeIndex
        if words[runeIndex]
        {
            while lo and words[lo - 1]
            {
                lo -= 1
            }

            while hi + 1 < words.count and words[hi + 1]
            {
                hi += 1
            }
        }

        .selAnchorNode   = node
        .selAnchorOffset = starts[lo]
        .selCaretNode    = node
        .selCaretOffset  = starts[hi + 1]
        .selecting       = false
        .canvas.invalidate()
    }

    // Returns the anchor a node sits inside, or `HtmlNoNode` when it sits in none.
    mtd const linkElementAt(node: u32)->u32
    {
        var walk = node
        while walk != HtmlNoNode
        {
            if .document.constNode(walk).tag == .A and .document.hasAttribute(walk, "href")
            {
                return walk
            }

            walk = .document.constNode(walk).parent
        }

        return HtmlNoNode
    }

    // Returns the destination a node sits inside, or an empty string when it sits in none.
    mtd const linkAt(node: u32)->string
    {
        let anchor = .linkElementAt(node)
        return anchor == HtmlNoNode ? "" : .document.attribute(anchor, "href")
    }

    mtd const hoverElement(node: u32)->u32
    {
        var element = node
        while element != HtmlNoNode and element < .document.nodes.count
        {
            let current = .document.constNode(element)
            if current.kind == .Element
            {
                return element
            }

            element = current.parent
        }

        return HtmlNoNode
    }

    // Returns the details node for a summary hit, leaving interactive descendants to their
    // own handlers. Embedded fragments use the outer reader's height and interaction model.
    mtd const disclosureAt(node: u32)->u32
    {
        if .embedded
        {
            return HtmlNoNode
        }

        var walk = node
        while walk != HtmlNoNode
        {
            let current = .document.constNode(walk)
            let tag     = current.tag
            if (tag == .A and .document.hasAttribute(walk, "href")) or
               tag == .Button or
               tag == .Input or
               tag == .Select or
               tag == .TextArea
            {
                return HtmlNoNode
            }

            if tag == .Summary
            {
                let details = current.parent
                if details != HtmlNoNode and
                   .document.constNode(details).tag == .Details and
                   .document.disclosureSummary(details) == walk
                {
                    return details
                }

                return HtmlNoNode
            }

            walk = current.parent
        }

        return HtmlNoNode
    }

    mtd setHovered(node: u32)->bool
    {
        let previousLink    = .linkElementAt(.hovered)
        let previousElement = .resolver.match.hoverNode
        .hovered = node
        .resolver.match.hoverNode = .hoverElement(node)
        return .linkElementAt(node) != previousLink or
               (.styles.sheet.hasHoverVisibility and .resolver.match.hoverNode != previousElement)
    }

    mtd painter()->HtmlPainter
    {
        // The visible rectangle is in the canvas's own coordinates, which is the space the paint
        // offset puts every box into; the scroll position is kept separately because a sticky box
        // needs to know where the document really is.
        var result: #returntype
        result.layout               = ref .layout
        result.images               = ref .images
        result.renderer             = .app().renderer
        result.documentTransform    = .fixedViewportTransform()
        result.hasDocumentTransform = .hasFixedViewport
        result.scrollY              = .hasFixedViewport ? 0 : (.horizontalPagination and not .layout.pages.isEmpty() ? .layout.pages[.pageIndex].top : .scroll.scrollPosition().y - (.virtualSource ? .virtualOrigin : 0))
        result.offsetX              = .hasFixedViewport ? 0 : -.scroll.scrollPosition().x
        if .horizontalPagination
        {
            result.offsetX += cast(f32, .pageIndex) * .viewportSize().x
        }

        result.visible = .scroll.view.paddedClientRect()
        if .hasFixedViewport
        {
            result.visible = result.documentTransform.inverse().transformBounds(result.visible)
            let source = .layoutViewportSize()
            result.visible.intersect({0, 0, source.x, source.y})
        }

        result.canvasVisible = result.visible
        result.pageBottom    = .horizontalPagination and not .layout.pages.isEmpty() ? .layout.pages[.pageIndex].bottom : 0
        if result.pageBottom > result.scrollY
        {
            result.visible.height = Math.min(result.visible.height, Math.max(result.pageBottom - result.scrollY - result.visible.y, 0))
        }

        result.hotLink       = .themeColors().url_HotText
        result.hoverLink     = .linkElementAt(.hovered)
        result.focusedLink   = .hasVisibleFocus() ? .focusedLink : HtmlNoNode
        result.hoverStyle    = ref .resolver
        result.searchNode    = .searchNode
        result.searchEndNode = .searchEndNode
        result.searchStart   = .searchStart
        result.searchEnd     = .searchEnd
        result.selection     = .styleDefaults().selection
        let range = .selectionRange()
        if range.has
        {
            result.selStartNode   = range.startNode
            result.selStartOffset = range.startOffset
            result.selEndNode     = range.endNode
            result.selEndOffset   = range.endOffset
        }

        result.scrollTrack        = .themeColors().scrollBar_Bk
        result.scrollThumb        = .themeColors().scrollBar_Box
        result.scrollBarSize      = .themeMetrics().scrollBar_Size
        result.scrollBarHitSize   = .themeMetrics().scrollBar_HitSize
        result.scrollBarHoverSize = .themeMetrics().scrollBar_HoverSize
        result.scrollBarExpansion = .barExpansion
        result.scrollThumbMin     = .themeMetrics().scrollBar_BoxMinSize
        result.barRegion          = .barRegion
        result.scrollRest         = .themeMetrics().scrollBar_RestPresence
        result.scrollBoxPadding   = .themeMetrics().scrollBar_BoxPadding
        result.scrollHotThumb     = .themeColors().scrollBar_HotBox
        result.scrollPressedThumb = .themeColors().scrollBar_PressedBox
        result.barHot             = .isBarExpanded
        result.barPressed         = .scrollDragBox != HtmlNoNode and .scrollDragBox == .barRegion
        return result
    }

    // Repositions a streamed document on the node a byte offset belongs to.
    //
    // The document is read up to that offset first when it is not there yet, so a match reported
    // by a search over the raw file marks that exact rendered range when source and text offsets
    // agree. An empty `text` only scrolls.
    public mtd revealFileOffset(offset: u64, text: string)->bool
    {
        if .fileName.isEmpty() and not .sourceDone and not .preparation
        {
            return false
        }

        if .virtualSource
        {
            .stopLoading()
            .virtualPendingSeek = false
            .pendingSearch      = text
            return .loadVirtualWindow(offset)
        }

        .pendingSearch = text
        if not .isLoading() or (offset < .bytesRead and not .isPrepared())
        {
            if text.count and .highlightSourceMatch(offset, text)
            {
                .pendingSearch.clear()
                return true
            }

            let node = .nodeAtSourceOffset(Math.min(offset, .bytesRead))
            .searchNode    = node == 0 ? HtmlNoNode : node - 1
            .searchEndNode = .searchNode
            .searchStart   = 0
            .searchEnd     = 0
            discard .scrollToNode(node)
            .resolvePending()
            return true
        }

        .revealOffset = offset
        .hasReveal    = true
        .scheduleMore()
        return true
    }

    // Reports the current search highlight in surface coordinates.
    //
    // Returns false until a streamed match is laid out. The caller owns the visual treatment and
    // may poll this method while [[Gui.HtmlView.isLoading]] remains true.
    public mtd searchMatchRect(result: *Math.Rectangle)->bool
    {
        var local: Math.Rectangle
        var paint = .painter()
        if not paint.searchMatchRect(ref local)
        {
            return false
        }

        if .hasFixedViewport
        {
            local = .fixedViewportTransform().transformBounds(local)
        }

        deref result = .canvas.localToSurface(local)
        return not result.isEmpty()
    }

    // Removes the programmatic search highlight without changing the document selection.
    public mtd clearSearch()
    {
        if not .pendingSearch.isEmpty()
        {
            .pendingSearch.clear()
            .hasReveal = false
        }

        .pendingPassageLength = 0
        .clearSearchHighlight()
    }

    // Replaces the document defaults and restyles what is already loaded.
    public mtd setDocumentStyle(documentStyle: HtmlStyle)
    {
        .documentStyle = documentStyle
        .rebuild()
        .invalidate()
    }

    // Sets a fixed CSS viewport and fits it into the available view while preserving its aspect ratio.
    //
    // Use this for pre-paginated documents whose CSS is authored for a known viewport. Mouse hit
    // testing, text selection and search geometry use the same fit transform as painting. A zero
    // dimension follows the current display size; nonzero dimensions cannot exceed 100,000 logical
    // pixels. False leaves the current viewport unchanged. Clear the override with
    // [[Gui.HtmlView.clearFixedViewport]].
    public mtd setFixedViewport(width, height: u32)->bool
        where ends .layout.pages
    {
        if width > 100_000 or height > 100_000
        {
            return false
        }

        if .horizontalPagination
        {
            discard .setHorizontalPaginationInternal(false)
        }

        .fixedViewport    = Math.Point{cast(f32, width), cast(f32, height)}
        .hasFixedViewport = true
        .rebuild()
        .invalidate()
        return true
    }

    // Sets the visual zoom for a fixed CSS viewport while keeping its center in view.
    // Percentages are clamped to 50..300; returns false when no fixed viewport is active.
    public mtd setFixedViewportZoom(percent: u32)->bool
    {
        if not .hasFixedViewport
        {
            return false
        }

        let next = Math.clamp(percent, 50, 300)
        if .fixedViewportZoom == next
        {
            return true
        }

        let display = .viewportSize()
        let center  = Math.Point{display.x * 0.5, display.y * 0.5}
        let anchor  = .fixedViewportTransform().inverse().transformPoint(cast(Math.Vector2, center))
        .fixedViewportZoom = next
        .placeDocument()
        let nextDisplay = .viewportSize()
        let nextCenter  = Math.Point{nextDisplay.x * 0.5, nextDisplay.y * 0.5}
        let position    = .scroll.scrollPosition()
        let mapped      = .fixedViewportTransform().transformPoint(anchor)
        .scroll.setScrollPos(position.x + mapped.x - nextCenter.x, position.y + mapped.y - nextCenter.y)
        .canvas.invalidate()
        return true
    }

    // Reports the visual zoom used by a fixed CSS viewport, or 100 when no override is active.
    public mtd const fixedViewportZoomPercent()->u32 => .hasFixedViewport ? .fixedViewportZoom : 100

    // Returns the view to a viewport that follows its current display size.
    public mtd clearFixedViewport()
    {
        if not .hasFixedViewport
        {
            return
        }

        .fixedViewport      = {}
        .hasFixedViewport   = false
        .fixedViewportZoom  = 100
        .fixedResizePending = false
        .scroll.setScrollPos(0, .scroll.scrollPosition().y)
        .rebuild()
        .invalidate()
    }

    // Selects authored layout or semantic reading mode.
    //
    // Reading mode presents a sheet derived from the same DOM.
    // Links and the current document remain owned by this view, so local fragments and links keep
    // their normal navigation behavior. The first readable passage is restored after reflow.
    public mtd setReaderMode(enabled: bool)
    {
        if .readerMode == enabled
        {
            return
        }

        let passage = .readingPosition()
        .readerMode = enabled
        .rebuild()
        discard .restoreReadingPosition(passage)
        .invalidate()
    }

    // Reports whether this view is using the DOM-based reading sheet.
    public mtd const isReaderMode()->bool => .readerMode

    // Measures an embedded document at `width` without exposing a nested scrolling surface.
    mtd embeddedHeight(width: f32)->f32
    {
        Swag.assert(.embedded)
        var height = Math.max(.layout.documentHeight, 1)
        for _ in 2
        {
            .resize(width, height)
            .applyLayout()
            .placeDocument()
            height = Math.max(.layout.documentHeight, 1)
        }

        return height
    }

    func createBase(contentParent: *Wnd, documentStyle: HtmlStyle)->*HtmlView
    {
        with let result = Wnd.create!{HtmlView}(contentParent, "gui.html")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= .NoFocusRing
            .documentStyle   = documentStyle
            .nextRefresh     = HtmlFirstRefreshSize
            .document        = HtmlDocument.create()
            .parser.start(ref .document)
        }

        result.scroll = Wnd.create!{ScrollWnd}(result, "", {})
        result.scroll.dockStyle = .Center
        result.scroll.updateFlags(.DisableHorizontal)

        let view = result.scroll.createView!{Wnd}()
        view.backgroundStyle = .View

        result.canvas          = Wnd.create!{HtmlCanvas}(view, "gui.html.canvas")
        result.canvas.owner    = result
        result.canvas.wndFlags |= .NoScroll

        // Scrollbars own edge gutters. Reflow whenever their actual child viewport changes,
        // including when a bar appears without a resize of the outer frame.
        view.hookOnEvent = func|target = result|(_, evt)->bool
        {
            if evt is ResizeEvent
            {
                if target.hasFixedViewport and
                   (target.fixedViewport.x <= 0 or target.fixedViewport.y <= 0)
                {
                    target.rebuild()
                }
                else
                {
                    target.placeDocument()
                }
            }

            return false
        }

        result.scroll.hookOnEvent = func|target = result|(_, evt)
        {
            // An embedded document contributes its complete height to its parent and therefore
            // has no outer scroll surface of its own. Let an unclaimed wheel continue to that
            // parent; independently scrollable CSS regions already consume it in HtmlCanvas.
            if evt is MouseEvent as mouseEvt where target.embedded and mouseEvt.kind == .Wheel
            {
                mouseEvt.accepted = false
                return true
            }

            return false
        }

        result.scroll.sigScrollPositionChanged += func|target = result|(_, oldPosition, newPosition)
        {
            target.canvas.clearTitleTip()
            if target.horizontalPagination
            {
                let pageWidth = target.viewportSize().x
                let nextPage  = cast(u64, Math.clamp(Math.round(newPosition.x / pageWidth), 0, cast(f32, target.layout.pages.count - 1)))
                target.pageIndex = nextPage
                let snappedX = cast(f32, nextPage) * pageWidth
                if newPosition.x != snappedX or newPosition.y != 0
                {
                    target.scroll.setScrollPos(snappedX, 0)
                    return
                }

                target.canvas.invalidate()
            }

            target.sigScrolled.call(target)
            if target.virtualRepositioning
            {
                return
            }

            if newPosition.y != oldPosition.y
            {
                target.followVirtualScroll(oldPosition.y, newPosition.y)
            }

            target.canvas.invalidate()
        }

        result.applyLayout()
        return result
    }

    // Replaces the source state with an empty document that names `fileName` and a fragment to reveal.
    private mtd resetSource(fileName: string, fragment: string, resourceRoot: string)
    {
        // A local link's fragment can point into the current document's attribute storage, which
        // is released below. Own it before clearing the document.
        let fragmentCopy = String.from(fragment)

        .stopLoading()
        .releasePreparation()
        .images.clear()
        .images.remote = null
        .resources.clear()
        if .resourceTimer
        {
            .removeTimer(.resourceTimer)
            .resourceTimer = null
        }

        .document.clear()
        .document.expectPage(fileName)
        .styles.clear()
        .parser.start(ref .document)
        .layout.boxes.clear()
        .layout.root = HtmlNoNode

        .fileName             = fileName
        .images.basePath      = fileName.count ? (Path.directoryName(fileName) orelse "") : ""
        .localResourceRoot    = resourceRoot
        .images.resourceRoot  = resourceRoot
        .fileSize             = 0
        .bytesRead            = 0
        .sourceDone           = false
        .layoutPending        = false
        .nextRefresh          = HtmlFirstRefreshSize
        .revealOffset         = 0
        .pendingPassageLength = 0
        .pendingPosition      = {}
        .hasReveal            = false
        .hasPendingFragment   = not fragmentCopy.isEmpty()
        .pendingFragment      = fragmentCopy
        .fragmentTarget       = HtmlNoNode
        .searchNode           = HtmlNoNode
        .searchEndNode        = HtmlNoNode
        .searchStart          = 0
        .searchEnd            = 0
        .hovered              = HtmlNoNode
        .focusedLink          = HtmlNoNode
        .selAnchorNode        = HtmlNoNode
        .selCaretNode         = HtmlNoNode
        .selAnchorOffset      = 0
        .selCaretOffset       = 0
        .selecting            = false
        .virtualSource        = false
        .virtualPreformatted  = false
        .virtualContentStart  = 0
        .virtualWindowStart   = 0
        .virtualWindowEnd     = 0
        .virtualOrigin        = 0
        .virtualHeight        = 0
        .virtualPendingSeek   = false
        .virtualPendingOffset = 0
        .virtualPrefix.clear()
        .virtualSuffix.clear()
        .pendingSearch.clear()
        .failureReason.clear()
        .scroll.setScrollPos(0, 0)
        .sigDocumentChanged.call(me)
    }

    // Replaces the source state and begins one progressive local-file load.
    private mtd loadFile(fileName: string, fragment: string = "", resourceRoot: string = "")
    {
        .resetSource(fileName, fragment, resourceRoot)
        .stream = catch File.openReadLive(fileName) as e
        {
            .reportLoadFailure(Errors.message(e))
            .finishSource("<p>Unable to read this HTML document.</p>")
            .rebuild()
            return
        }

        var sizeErrorOutcome: Swag.Error
        var size: #decltype(expect .stream.size())
        catch { size = try .stream.size() } into sizeErrorOutcome
        let sizeError = sizeErrorOutcome.value()
        if sizeError == null
        {
            .fileSize = size
            .document.reserveForSource(size)
        }

        .encoding = .detectDocumentEncoding()
        if .prepareVirtualSource()
        {
            discard .loadVirtualWindow(.virtualContentStart)
            return
        }

        .streamStep()
    }

    // Creates a view and renders the complete in-memory HTML source.
    //
    // With `progressive`, a large document shows its beginning at once and is completed on a
    // worker: [[Gui.HtmlView.isLoading]] is true until then, a reveal or a restored position asked
    // for meanwhile is honored on completion, and [[Gui.HtmlView.sigDocumentChanged]] announces it.
    // Later changes of width, style or theme are laid out on the worker too while the previous
    // layout stays on screen, so the interface never waits for the document.
    public func createText(contentParent: *Wnd, source: string, documentStyle: HtmlStyle = {}, progressive = false)->*HtmlView
        where result keeps contentParent
    {
        let result = HtmlView.createBase(contentParent, documentStyle)
        result.progressive = progressive
        result.loadText(source)
        return result
    }

    private mtd loadText(source: string)
    {
        if .progressive and source.count >= HtmlPreparedSourceSize
        {
            .prepareText(source)
            return
        }

        .document.reserveForSource(source.count)
        .parser.feed(source)
        .parser.finish()
        .sourceDone = true
        .bytesRead  = source.count
        .rebuild()
    }

    // Replaces the document with the complete in-memory HTML `source`, as [[Gui.HtmlView.createText]] renders it.
    //
    // The view keeps its style, size, signals and progressive mode. Its scroll position returns to the top, the selection and search
    // are cleared, and [[Gui.HtmlView.sigDocumentChanged]] is emitted for the new document.
    public mtd setText(source: string)
        where ends .document.nodes
        where ends .parser.pending
        where ends .parser.stack
        where ends any HtmlDocument.nodes
    {
        .resetSource("", "", "")
        .loadText(source)
    }

    // Replaces the document with the HTML `source` of the page at `url`, and asks for its resources.
    //
    // Style sheets, pictures and fonts are not read from disk: each one is announced through
    // [[Gui.HtmlView.sigResourceRequested]] and laid out once [[Gui.HtmlView.provideResource]]
    // supplies it, so the view opens no connection of its own. `resolver` gives every reference its
    // absolute URL, and can refuse the schemes the host does not serve. A link that leaves the page
    // reaches [[Gui.HtmlView.linkHandler]] or [[Gui.HtmlView.sigLinkActivated]] as an absolute URL.
    //
    // A page can have 256 resources of 8 MiB each and 64 MiB together; past that they are refused.
    // `url` must be absolute. Without a `://` it could be taken for a path, so the view is left
    // as it is and the method returns false.
    public mtd setRemoteText(source, url: string, resolver: HtmlResourceResolver)->bool
        where ends .document.nodes
        where ends .parser.pending
        where ends .parser.stack
        where ends any HtmlDocument.nodes
    {
        if not Utf8.contains(url, "://")
        {
            return false
        }

        .resetSource("", "", "")
        .resources.resolver = resolver
        .fileName           = url
        .images.basePath    = url
        .images.remote      = ref .resources
        .document.expectPage(url)
        .loadText(source)
        return true
    }

    // Replaces the document with the page received from `url`, as [[Gui.HtmlView.setRemoteText]]
    // does, after converting it to UTF-8.
    //
    // A byte-order mark decides the encoding, then `charset`, the one the `Content-Type` of the
    // page named, then its `<meta charset>`, and otherwise its content. UTF-8, UTF-16 and code page
    // 1252 are read. Returns false, leaving the view as it is, for a `url` without a `://`.
    public mtd setRemotePage(page: [..] const u8, url: string, resolver: HtmlResourceResolver, charset = "")->bool
        where ends .document.nodes
        where ends .parser.pending
        where ends .parser.stack
        where ends any HtmlDocument.nodes
    {
        let head     = cast(string, page[until Math.min(page.count, HtmlCharsetProbeSize)])
        let declared = htmlDeclaredEncoding(head)
        let decided  = htmlResourceEncoding(page,
                                            charset,
                                            declared.matched ? declared.encoding == .Windows1252 ? "windows-1252" : "utf-8" : "")
        let source = htmlDecodeBytes(page, decided.encoding)
        if not .setRemoteText(source.toString(), url, resolver)
        {
            return false
        }

        .encoding       = decided.encoding
        .encodingSource = decided.source
        return true
    }

    // Supplies the bytes of a resource that [[Gui.HtmlView.sigResourceRequested]] asked for.
    //
    // `url` is the one the signal gave. After a redirect, `location` is where the bytes were found,
    // which is where the references of a style sheet then start from. `charset` is the one its
    // `Content-Type` named, which a style sheet is read with. The bytes are copied, and the
    // page is laid out again shortly after, keeping the reader's place. A URL that is not awaited is ignored, so the
    // answer for a page that was replaced does no harm.
    public mtd provideResource(url: string, bytes: [..] const u8, location = "", charset = "")
    {
        .resources.supply(url, bytes, location, charset)
        .scheduleResources()
    }

    // Gives up on a resource: the page is shown without it.
    public mtd refuseResource(url: string)
    {
        .resources.refuse(url)
    }

    // Returns the number of resources asked for and not yet supplied or refused.
    public mtd pendingResourceCount()->u64 => .resources.pendingCount()

    // Shows `source` as the beginning of an in-memory HTML document whose rest is still being produced.
    //
    // The view presents it like a long document it has begun to load: [[Gui.HtmlView.isLoading]] stays true and
    // a destination further on waits until [[Gui.HtmlView.completeText]] supplies the whole document. Only the
    // first 64 KiB of `source` are shown, so the interface never waits for them.
    public mtd setOpeningText(source: string)
        where ends .parser.pending
        where ends .parser.stack
        where ends any HtmlDocument.nodes
    {
        .resetSource("", "", "")
        .feedOpening(source)
    }

    // Supplies the whole in-memory HTML document whose beginning [[Gui.HtmlView.setOpeningText]] shows.
    //
    // `source` starts with the same text, and the reader keeps the place reached in it. The document replaces
    // its beginning in one step: at once when it is short, or once a worker has laid it out in a progressive
    // view, as [[Gui.HtmlView.createText]] describes. Without an opening on screen, the call is
    // [[Gui.HtmlView.setText]].
    public mtd completeText(source: string)
    {
        if .sourceDone or .preparation or not .fileName.isEmpty()
        {
            .setText(source)
            return
        }

        if .progressive and source.count >= HtmlPreparedSourceSize
        {
            .startPreparation(.Load, source)
            return
        }

        let top     = .scroll.scrollPosition().y
        let passage = top > 0 ? .readingPosition() : HtmlReadingPosition{}
        .setText(source)
        if top > 0 and not .restoreReadingPosition(passage)
        {
            .scroll.setScrollPos(0, top)
        }
    }

    // Extracts parsed text content from HTML source without creating a view.
    //
    // The result follows parser text order and resolves character references. Elements the parser
    // excludes, including script and style subtrees, are omitted. The source is parsed in memory;
    // no linked resources are opened, and memory use grows with the supplied source, so callers
    // choose its bound.
    public func extractText(source: string)->String
    {
        var document = HtmlDocument.create()
        var parser: HtmlParser
        parser.start(ref document)
        parser.feed(source)
        parser.finish()
        return document.textContent(0)
    }

    // Creates a complete HTML fragment that contributes its natural height to a parent document.
    // Embedded fragments leave keyboard focus with their host during progressive loading.
    // A supplied image cache is consumed before layout; it must not own uploaded textures.
    func createEmbedded(contentParent: *Wnd, source: string, basePath: string, documentStyle: HtmlStyle = {}, preparedImages: maybe *HtmlImageCache = null)->*HtmlView
        where result keeps contentParent
    {
        let result = HtmlView.createBase(contentParent, documentStyle)
        result.embedded = true
        if preparedImages
        {
            result.images = #move deref preparedImages
        }

        result.images.basePath     = basePath
        result.images.asynchronous = not result.app().deterministicStreaming

        // Embedded content is a fragment: it is placed inside a document that already has a body,
        // and a second one would put a page's margins inside somebody else's box.
        result.parser.start(ref result.document, .Fragment)
        result.document.reserveForSource(source.count)
        result.parser.feed(source)
        result.parser.finish()
        result.sourceDone = true
        result.bytesRead  = source.count
        result.rebuild()
        return result
    }

    // Creates a view and progressively loads an HTML file.
    //
    // A large document shows its beginning while it is read, then is completed on a worker as
    // [[Gui.HtmlView.createText]] describes for its progressive mode.
    //
    // The encoding is decided from the file itself — its byte-order mark, its `<meta charset>`,
    // or its bytes — so a legacy code page 1252 page reads as the accented text it means.
    // File-open and decoding failures remain visible in the document and are also exposed through
    // [[Gui.HtmlView.failureReason]] and [[Gui.HtmlView.sigLoadFailed]].
    // When supplied, `localResourceRoot` confines linked stylesheets and images to that folder;
    // root-relative references resolve from that folder as well.
    public func createFile(contentParent: *Wnd, fileName: string, documentStyle: HtmlStyle = {}, localResourceRoot: string = "")->*HtmlView
        where result keeps contentParent
    {
        let result = HtmlView.createBase(contentParent, documentStyle)
        result.progressive = true
        result.loadFile(fileName, resourceRoot: localResourceRoot)
        return result
    }
}

internal impl IWnd for HtmlView
{
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .hasFixedViewport and .fixedViewportZoom > 100 and .scroll != null
        {
            let display = .viewportSize()
            .fixedResizeAnchor  = cast(Math.Point, .fixedViewportTransform().inverse().transformPoint({display.x * 0.5, display.y * 0.5}))
            .fixedResizePending = true
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        // A CSS canvas color covers the whole document surface, including the space
        // reserved beside its child viewport for the scrollbar.
        if .layout.root != HtmlNoNode
        {
            let canvas = .painter().canvasBackground()
            if canvas.box != HtmlNoNode
            {
                evt.paintContext.painter.fillRect(.clientRect(), canvas.color)
            }
        }

        // Publish the latest thumb destination before the canvas uses its virtual origin.
        if .virtualPendingSeek and .leavesVirtualWindow(.scroll.scrollPosition().y)
        {
            .virtualPendingSeek = false
            discard .loadVirtualWindow(.virtualPendingOffset, .virtualPendingY)
        }
    }

    mtd impl onThemeEvent(_: *ThemeEvent)
    {
        if .scroll != null
        {
            .rebuild()
        }
    }

    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        .wnd.IWnd.onFocusEvent(evt)
        if evt.kind == .Gained and .hasVisibleFocus() and not .embedded
        {
            discard .moveLinkFocus(.app().keyboardRef().pressedModifiers().has(.Shift))
        }
        else if evt.kind == .Lost and .focusedLink != HtmlNoNode
        {
            .focusedLink = HtmlNoNode
            .canvas.invalidate()
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed
        {
            if not .embedded and
               evt.key == .Tab and
               (evt.modifiers == .None or evt.modifiers == .Shift) and
               .moveLinkFocus(evt.modifiers == .Shift)
            {
                evt.accepted = true
                return
            }

            if not .embedded and
               (evt.key == .Return or evt.key == .Enter) and
               evt.modifiers == .None and
               .keyboardLinkOrder(.focusedLink) != Swag.U64.Max
            {
                evt.accepted = true

                // Following the link can replace the document that holds its address.
                let url = String.from(.document.attribute(.focusedLink, "href"))
                .followActivation(url.toString())

                return
            }

            if (evt.key == .C and evt.modifiers == .Control) or (evt.key == .Insert and evt.modifiers == .Control)
            {
                if .copySelection()
                {
                    return
                }
            }
            else if evt.key == .A and evt.modifiers == .Control
            {
                .selectAll()
                return
            }
            else if evt.key == .Escape and evt.modifiers == .None and .hasSelection()
            {
                .clearSelection()
                return
            }

            if .horizontalPagination and evt.modifiers == .None
            {
                if evt.key == .PageDown
                {
                    discard .showPage(Math.min(.pageIndex + 1, .layout.pages.count - 1))
                    return
                }

                if evt.key == .PageUp
                {
                    discard .showPage(.pageIndex > 0 ? .pageIndex - 1 : 0)
                    return
                }
            }
        }

        if .embedded or not scrollDocumentWithKey(.scroll, evt)
        {
            evt.accepted = false
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .stopLoading()
        .releasePreparation()
        .images.clear()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        let preparation = .preparation
        if not preparation or evt.task != ref preparation.task
        {
            evt.accepted = false
            return
        }

        .completePreparation()
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .resourceTimer and .resourceTimer
        {
            .pumpResources()
            return
        }

        if evt.timer != .loadTimer
        {
            evt.accepted = false
            return
        }

        .removeTimer(evt.timer)
        .loadTimer = null
        if .virtualPendingSeek
        {
            .advanceVirtualWindow()
            return
        }

        .streamStep()
    }
}

internal impl HtmlCanvas
{
    mtd clearTitleTip()
        where ends any Application.toolTip
    {
        if .titleElement != HtmlNoNode
        {
            .titleElement = HtmlNoNode
            .app().toolTip.hideOwnedBy(me)
        }
    }

    mtd updateTitleTip(node: u32, surfacePos: Math.Point)
        where ends any Application.toolTip
    {
        var element  = .owner.hoverElement(node)
        let document = ref .owner.document
        while element != HtmlNoNode and not document.hasAttribute(element, "title")
        {
            element = document.constNode(element).parent
        }

        if element == .titleElement
        {
            return
        }

        .clearTitleTip()
        .titleElement = element
        if element != HtmlNoNode
        {
            // An empty title is explicit. It cancels the inherited title of any ancestor.
            .app().toolTip.show(me, surfacePos, document.attribute(element, "title"))
        }
    }
}

internal impl IWnd for HtmlCanvas
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let owner = .owner
        if owner.layout.root == HtmlNoNode
        {
            return
        }

        var painter = owner.painter()
        painter.painter           = evt.paintContext.painter
        painter.loadingWnd        = me
        owner.images.loadingPhase = Math.fract(owner.images.loadingPhase + .paintDeltaSeconds() * .themeMetrics().spinner_Speed)
        painter.paint()

        // Painting can be the first to want a background picture.
        owner.scheduleResources()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let owner = .owner
        let point = owner.documentPoint(.surfaceToLocal(evt.surfacePos))
        if evt.kind == .Pressed or evt.kind == .Wheel
        {
            .clearTitleTip()
        }

        switch evt.kind
        {
        case .Move, .Enter:
            if owner.scrollDragBox != HtmlNoNode
            {
                owner.dragRegionScroll(point.y)
                return
            }

            var painter = owner.painter()
            let bar     = painter.scrollBarAt(point)
            owner.hoverRegionBar(bar.box)

            if owner.selecting
            {
                let hit = painter.textPositionAt(point)
                if hit.node != HtmlNoNode and (hit.node != owner.selCaretNode or hit.offset != owner.selCaretOffset)
                {
                    owner.selCaretNode   = hit.node
                    owner.selCaretOffset = hit.offset
                    .invalidate()
                }

                .app().setFrameCursor(Cursor.from(.IBeam))
                return
            }

            let node    = painter.nodeAt(point)
            let changed = node != owner.hovered
            if changed and owner.setHovered(node)
            {
                .invalidate()
            }

            if changed or evt.kind == .Enter or evt.delta.x != 0 or evt.delta.y != 0
            {
                .updateTitleTip(bar.box == HtmlNoNode ? node : HtmlNoNode, evt.surfacePos)
            }

            if (owner.linkAt(node)).count or owner.disclosureAt(node) != HtmlNoNode
            {
                .app().setFrameCursor(Cursor.from(.Hand))
            }
            else if node != HtmlNoNode and owner.document.constNode(node).kind == .Text
            {
                .app().setFrameCursor(Cursor.from(.IBeam))
            }

        case .Leave:
            .clearTitleTip()
            .pressedDisclosure = HtmlNoNode
            if owner.scrollDragBox == HtmlNoNode
            {
                owner.hoverRegionBar(HtmlNoNode)
            }

            if owner.hovered != HtmlNoNode and owner.setHovered(HtmlNoNode)
            {
                .invalidate()
            }

        case .Pressed where evt.button == .Left:
            .pressedDisclosure = HtmlNoNode
            owner.setFocus()
            var painter = owner.painter()
            let bar     = painter.scrollBarAt(point)
            owner.hoverRegionBar(bar.box)
            if bar.box != HtmlNoNode
            {
                // The visible thumb is intentionally narrow, while the expanded track target is
                // easy to grab without changing the document layout.
                if point.y >= bar.thumb.y and point.y <= bar.thumb.bottom()
                {
                    owner.beginRegionScrollDrag(bar, point.y)
                    .captureMouse()
                }
                else
                {
                    let page = owner.layout.constBox(bar.box).content.height
                    discard owner.scrollRegion(bar.box, point.y < bar.thumb.y ? -page : page)
                }

                return
            }

            let node   = painter.nodeAt(point)
            let anchor = owner.linkElementAt(node)
            let url    = owner.linkAt(node)
            owner.focusedLink = owner.keyboardLinkOrder(anchor) != Swag.U64.Max ? anchor : HtmlNoNode
            if url.count
            {
                // A reference into the document itself is followed here; anything else is a
                // destination only the host knows how to open.
                owner.followActivation(url)

                return
            }

            .pressedDisclosure = owner.disclosureAt(node)

            // Plain text under the press starts a selection drag; a press elsewhere drops any
            // previous one, which is how every document viewer reads.
            owner.clearSelection()
            let hit = painter.textPositionAt(point)
            if hit.node != HtmlNoNode and hit.distance == 0
            {
                owner.selAnchorNode   = hit.node
                owner.selAnchorOffset = hit.offset
                owner.selCaretNode    = hit.node
                owner.selCaretOffset  = hit.offset
                owner.selecting       = true
                .captureMouse()
                return
            }

            evt.accepted = .pressedDisclosure != HtmlNoNode

        case .DoubleClick where evt.button == .Left:
            var painter = owner.painter()
            let hit     = painter.textPositionAt(point)
            if hit.node == HtmlNoNode or hit.distance != 0
            {
                evt.accepted = false
                return
            }

            owner.selectWordAt(hit.node, hit.offset)

        case .Pressed where evt.button == .Right:
            owner.setFocus()
            owner.showContextMenu(evt.surfacePos)

        case .Released where evt.button == .Left:
            let pressed   = .pressedDisclosure
            let selecting = owner.selecting
            .pressedDisclosure = HtmlNoNode
            if selecting or pressed != HtmlNoNode
            {
                owner.selecting = false
                if .mouseCapture() == me
                {
                    .releaseMouse()
                }

                if pressed != HtmlNoNode and not owner.hasSelection()
                {
                    var painter = owner.painter()
                    if painter.visible.contains(point) and owner.disclosureAt(painter.nodeAt(point)) == pressed
                    {
                        // A worker reading the document must let go of it before it changes.
                        owner.releasePreparation()
                        owner.document.toggleDisclosure(pressed)
                        owner.rebuild()
                        .invalidate()
                    }
                }

                return
            }

            if owner.scrollDragBox == HtmlNoNode
            {
                evt.accepted = false
                return
            }

            owner.endRegionScrollDrag()
            owner.hoverRegionBar(owner.painter().scrollBarAt(point).box)
            if .mouseCapture() == me
            {
                .releaseMouse()
            }

        case .Wheel:

            // A region that scrolls on its own owns the wheel while the pointer is over it, even
            // at an edge. One frame never moves another frame as a side effect.
            let painter = owner.painter()
            let region  = painter.scrollableAt(point)
            if region == HtmlNoNode
            {
                evt.accepted = false
            }
            else
            {
                let scale = owner.fixedViewportTransform().axisScale().y
                discard owner.scrollRegion(region, -evt.delta.y * 50 / scale)
            }

        default:
            evt.accepted = false
        }
    }
}

internal impl HtmlView
{
    private mtd beginRegionScrollDrag(bar: HtmlRegionScrollBar, pointerY: f32)
    {
        let target = .layout.constBox(bar.box)
        .scrollDragBox      = bar.box
        .scrollDragTrackTop = bar.track.y
        .scrollDragTravel   = Math.max(bar.track.height - bar.thumb.height, 0)
        .scrollDragGrab     = pointerY - bar.thumb.y
        .scrollDragLimit    = Math.max(target.scrollHeight - target.content.height, 0)
    }

    private mtd dragRegionScroll(pointerY: f32)
    {
        if .scrollDragBox == HtmlNoNode or .scrollDragTravel <= 0
        {
            return
        }

        let thumbY = Math.clamp(pointerY - .scrollDragGrab - .scrollDragTrackTop, 0, .scrollDragTravel)
        let target = .layout.box(.scrollDragBox)
        let wanted = thumbY * .scrollDragLimit / .scrollDragTravel
        if wanted == target.scrollTop
        {
            return
        }

        target.scrollTop = wanted
        .canvas.invalidate()
    }

    private mtd endRegionScrollDrag()
    {
        .scrollDragBox = HtmlNoNode
        .scrollDragTrackTop, .scrollDragTravel, .scrollDragGrab, .scrollDragLimit = 0
    }

    // Moves an independently scrolled region, and reports whether it actually moved.
    mtd scrollRegion(box: u32, delta: f32)->bool
    {
        let target = .layout.box(box)
        let limit  = Math.max(target.scrollHeight - target.content.height, 0)
        let wanted = Math.clamp(target.scrollTop + delta, 0, limit)
        if wanted == target.scrollTop
        {
            return false
        }

        target.scrollTop = wanted
        .canvas.invalidate()
        return true
    }

    private mtd hoverRegionBar(box: u32)
    {
        let expanded = box != HtmlNoNode
        if expanded and box != .barRegion
        {
            .barRegion     = box
            .barExpansion  = 0
            .isBarExpanded = false
        }

        if .isBarExpanded == expanded
        {
            return
        }

        .isBarExpanded = expanded

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        discard .app().animator.animateF32(me,
                                           AnimationChannel.from("Gui.Html.RegionBar.Width"),
                                           .barExpansion,
                                           expanded ? 1 : 0,
                                           func(view, value)
                                           {
                                               view.barExpansion = value
                                               view.canvas.invalidate()
                                           },
                                           options)
    }
}
