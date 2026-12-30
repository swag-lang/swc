#global internal

using Core, Pixel

// Source size from which a progressive view completes its document on a worker. Below it, the whole
// parse, style and layout pass fits within a frame or two.
const HtmlPreparedSourceSize = 256 * 1024_u64

// Source shown at once, before the worker completes the document. It covers several screens.
private const HtmlOpeningSize = 64 * 1024_u64

// Source parsed between two looks at a cancellation request.
private const HtmlPreparedChunkSize = 256 * 1024_u64

// How much of a document a worker works out again, from the least to the most.
enum HtmlPreparationKind
{
    None
    Place      // The boxes in a new width.
    Style      // The rules, the styles and the boxes of the document as it stands.
    Load       // Everything, from the source.
    Window     // Everything, for the next window of a document too large to be resident.
}

// One pass over a large document, worked out away from the interface thread.
//
// The worker owns everything it writes. It reads the document, the value pool and the boxes of the
// view for the passes that start from them, which is why the view only paints them until the pass
// ends, and releases the preparation before changing any of them. Fonts are measured through a cache
// of its own, because a cache belongs to one thread; only the measured widths outlive it.
#[Swag.NoCopy]
struct HtmlPreparation
{
    #[Swag.View]
    late view: *HtmlView
    kind:      HtmlPreparationKind
    task:      Swag.Task
    disposing: bool     // Whether the task is releasing the storage the published pass replaced.

    // A view is usually placed right after its text was given, while the worker still parses it.
    // The size can change until the styles need it, which `sized` records.
    lock:     Swag.Mutex
    viewport: Math.Point
    sized:    bool

    // What the pass depends on, read from the view when it starts.
    source:        String
    sourceSize:    u64
    window:        HtmlVirtualWindow     // What the source of a window covers.
    defaults:      HtmlStyleDefaults
    documentStyle: HtmlStyle
    readerMode:    bool
    darkScheme:    bool
    documentElement = HtmlNoNode
    targetNode      = HtmlNoNode
    knownImages:   u64     // Images whose size the view already knew.

    fonts: FontCache
    theme: Theme

    // What the pass produces. After publication they hold what it replaced.
    document: HtmlDocument
    parser:   HtmlParser
    styles:   HtmlStyleSet
    pool:     HtmlValuePool
    resolver: HtmlStyleResolver
    layout:   HtmlLayout
    images:   HtmlImageCache
}

impl HtmlPreparation
{
    // Stops the worker before any of the storage it writes is released.
    mtd opDrop()
    {
        .task.cancel()
        .task.wait()
    }

    // Changes the size the document is laid out in. Returns false once the pass depends on it.
    mtd resize(viewport: Math.Point)->bool
    {
        Sync.scopedLock(ref .lock)
        if .sized
        {
            return .viewport == viewport
        }

        .viewport = viewport
        return true
    }

    private mtd settleSize()
    {
        Sync.scopedLock(ref .lock)
        .sized = true
    }

    // Runs the pass. A cancelled one stops early and leaves an unusable layout nobody reads.
    mtd run()
    {
        if .kind == .Place
        {
            .layout.copyBoxes(ref .view.layout)
            .layout.theme  = ref .theme
            .layout.images = ref .images
        }
        else
        {
            var document = ref .view.document
            if .kind == .Load or .kind == .Window
            {
                .document = HtmlDocument.create()
                .document.expectPage(.view.fileName.toString())
                .document.reserveForSource(.source.length)
                .parser.start(ref .document)
                var start = 0_u64
                while start < .source.length
                {
                    if Swag.isCancelled()
                    {
                        return
                    }

                    let end = Math.min(start + HtmlPreparedChunkSize, .source.length)
                    .parser.feed(.source.toString()[start until end])
                    start = end
                }

                .parser.finish()
                .source          = {}
                .documentElement = .parser.htmlElement
                document         = ref .document
            }

            let files = HtmlStyleSource{files: ref .styles.styleFiles,
                                        directory: .images.basePath.toString(),
                                        root: .images.resourceRoot.toString(),
                                        remote: .images.remote}
            .styles.collect(document, .documentStyle, .readerMode, files)
            .settleSize()
            .resolver.cancellable = true
            .resolver.resolve(document, ref .styles.sheet, ref .pool, .defaults, .viewport, .darkScheme, .documentElement, .targetNode)
            if .resolver.stopped
            {
                return
            }

            .layout.cancellable = true
            .layout.build(document, ref .resolver, ref .theme, ref .images)
        }

        .layout.cancellable = true
        .layout.layout(.viewport.x, .viewport.y, anchorFixed: true)
    }

    // Releases what the published pass replaced, which costs as much as building it did.
    mtd dispose()
    {
        .layout   = {}
        .resolver = {}
        .pool     = {}
        .styles   = {}
        .document = {}
        .fonts.clear()
    }
}

impl HtmlView
{
    // Reports whether the document is large enough for its passes to run on a worker. A fixed
    // viewport and an embedded fragment answer to a caller waiting for their size.
    mtd const isPrepared()->bool => .progressive and
                                    not .embedded and
                                    not .virtualSource and
                                    not .hasFixedViewport and
                                    .bytesRead >= HtmlPreparedSourceSize

    // Shows the beginning of `source` and completes the document on a worker.
    mtd prepareText(source: string)
        where ends .parser.pending
        where ends .parser.stack
        where ends any HtmlDocument.nodes
    {
        .feedOpening(source)

        // The opening took the size the interface has now; the whole document follows the same one.
        .startPreparation(.Load, source)
    }

    // Lays out the first screens of `source`, whose document stays unfinished.
    mtd feedOpening(source: string)
        where ends .parser.pending
        where ends .parser.stack
        where ends any HtmlDocument.nodes
    {
        var opening = Math.min(source.count, HtmlOpeningSize)
        while opening > 0 and opening < source.count and (source[opening] & 0xC0) == 0x80
        {
            opening -= 1
        }

        .parser.feed(source[0 until opening])
        .bytesRead  = opening
        .sourceDone = false
        .rebuild()
    }

    // Leaves a pass over a large document to a worker. Returns false when the view does it itself.
    mtd deferPreparation(kind: HtmlPreparationKind)->bool
        where ends any HtmlPreparation
    {
        // The layout on screen stays until the new one arrives, but the theme it was made with may be
        // gone by then: its text is drawn with the fonts of the current one.
        if .layout.theme != null and .layout.theme != .theme()
        {
            .layout.theme = .theme()
            .layout.forgetFonts()
        }

        // The opening of a document still loading is small enough to follow at once; the pass that
        // completes the document then starts again from what changed.
        if .preparation and .preparation.kind == .Load and not .preparation.disposing
        {
            if kind != .Place or not .preparation.resize(.layoutViewportSize())
            {
                .requestPreparation(kind)
            }

            return false
        }

        if not .isPrepared()
        {
            // A published pass only holds what it replaced, and may be the one placing this document.
            if .preparation and not .preparation.disposing
            {
                .releasePreparation()
            }

            return false
        }

        // A document still being read has its complete pass coming.
        if not .sourceDone
        {
            return true
        }

        if .preparation
        {
            // A pass of the same kind stays useful on the way to the newest one: resizing a window
            // keeps showing layouts. New styles make the running pass worthless.
            .requestPreparation(kind)
            if kind == .Style and not .preparation.disposing
            {
                .preparation.task.cancel()
            }

            return true
        }

        .startPreparation(kind)
        return true
    }

    // Remembers the most a pass asked for meanwhile has to work out again.
    private mtd requestPreparation(kind: HtmlPreparationKind)
    {
        if kind > .nextPreparation
        {
            .nextPreparation = kind
        }
    }

    mtd startPreparation(kind: HtmlPreparationKind, source = "", window = HtmlVirtualWindow{})
    {
        if kind != .Place
        {
            discard .updateResourceBase()
            .updatePackagedSvg()
        }

        let work = Memory.new!{HtmlPreparation}()
        work.view          = me
        work.kind          = kind
        work.source        = source
        work.sourceSize    = source.count
        work.window        = window
        work.viewport      = .layoutViewportSize()
        work.defaults      = .styleDefaults()
        work.documentStyle = .documentStyle
        work.readerMode    = .readerMode
        work.darkScheme    = .darkScheme()

        work.documentElement = .parser.htmlElement
        work.targetNode      = .fragmentTarget

        work.fonts.copyFallback(.theme().fonts)
        work.theme.shareTypeFaces(.theme(), ref work.fonts)
        work.layout.deviceScale    = .surface ? .surface.dpiScale : 1.0
        work.images.basePath       = .images.basePath
        work.images.resourceRoot   = .images.resourceRoot
        work.images.remote         = .images.remote
        work.images.fitPackagedSvg = .images.fitPackagedSvg
        work.images.asynchronous   = .images.asynchronous
        if kind == .Place or kind == .Style
        {
            work.images.copySizes(ref .images)
            work.knownImages = work.images.entries.count
        }

        .preparation     = work
        .nextPreparation = .None
        work.task.submit(func|work|() { work.run() }, .taskNotifier(ref work.task))
    }

    // Stops the worker and waits until it no longer reads this view.
    mtd releasePreparation()
        where ends any HtmlPreparation
    {
        if .preparation
        {
            // The members the worker writes must outlive its last look at them.
            .preparation.task.cancel()
            .preparation.task.wait()
            Memory.delete(.preparation)
            .preparation     = null
            .nextPreparation = .None
        }
    }

    // Takes over what the worker finished, then starts the pass asked for meanwhile.
    mtd completePreparation()
    {
        let work = unwrap .preparation
        work.task.wait()
        if work.disposing or work.task.isCancelled()
        {
            let next = .nextPreparation
            .releasePreparation()
            if next != .None
            {
                .startPreparation(next)
            }
            else if .virtualPendingSeek
            {
                .scheduleMore()
            }

            return
        }

        // Releasing a large layout is no lighter than building it, so what the pass replaced goes
        // back to the worker.
        work.disposing = true
        if work.kind != .Window
        {
            .publishPreparation(work)
        }
        else if .holdsVirtualWindow(ref work.window)
        {
            let anchor = .virtualAnchor()
            .virtualPendingSeek   = false
            .virtualRepositioning = true
            .publishPreparation(work)
            .placeVirtualWindow(anchor, work.window.requested, .scroll.scrollPosition().y)
            .virtualRepositioning = false
        }

        work.task.submit(func|work|() { work.dispose() }, .taskNotifier(ref work.task))
    }

    private mtd publishPreparation(work: *HtmlPreparation)
    {
        let loaded        = work.kind == .Load or work.kind == .Window
        let loading       = .isLoading()
        let regionScrolls = .captureRegionScrolls()
        let sourceTop     = .readingPageTop()
        var passage       = HtmlReadingPosition{}
        if (sourceTop > 0 or .horizontalPagination) and not .pendingPosition.isValid()
        {
            passage = .readingPosition()
        }

        .canvas.clearTitleTip()
        .canvas.pressedDisclosure = HtmlNoNode
        swap(ref .layout, ref work.layout)
        if work.kind != .Place
        {
            swap(ref .styles, ref work.styles)
            swap(ref .pool, ref work.pool)
            swap(ref .resolver, ref work.resolver)
        }

        if loaded
        {
            swap(ref .document, ref work.document)
            .parser     = #move work.parser
            .sourceDone = true
            .bytesRead  = work.sourceSize
            .passages   = {}
            .images.clear()
            if work.kind == .Window
            {
                .enterVirtualWindow(ref work.window)
            }
        }

        .images.adopt(ref work.images, work.knownImages)

        // The pieces address each other: they now live in this view, and text is drawn with the
        // fonts of its own thread.
        .parser.document          = ref .document
        .resolver.document        = ref .document
        .resolver.match.document  = ref .document
        .resolver.sheet           = ref .styles.sheet
        .resolver.pool            = ref .pool
        .resolver.match.hoverNode = .hoverElement(.hovered)
        .layout.document          = ref .document
        .layout.pool              = ref .pool
        .layout.images            = ref .images
        .layout.theme             = .theme()
        .layout.forgetFonts()

        if .keyboardLinkOrder(.focusedLink) == Swag.U64.Max
        {
            .focusedLink = HtmlNoNode
        }

        // Setting the new extent tries the page with and without its bar, which asks for a pass in each
        // width. Nothing is left to work out when it settles on the one this pass was laid out in.
        let requested = .nextPreparation
        .presentLayout(passage, sourceTop)
        if requested == .None and .nextPreparation == .Place and .layoutViewportSize() == work.viewport
        {
            .nextPreparation = .None
        }

        .restoreRegionScrolls(regionScrolls.toSlice())
        if passage.isValid()
        {
            discard .restoreReadingPosition(passage)
        }

        // A document whose size changed while it was loading is complete in its new one.
        .layoutPending = loading and .nextPreparation != .None
        let completed = loading and not .layoutPending
        if completed or work.kind != .Place
        {
            .sigDocumentChanged.call(me)
        }

        .publishPending(completed)
        .scheduleResources()
        .invalidate()
    }

    // Acts on what was asked for while the document was not laid out.
    private mtd publishPending(completed: bool)
    {
        if .hasPendingFragment
        {
            .fragmentTarget = .elementById(.pendingFragment.toString())
            if .fragmentTarget != HtmlNoNode and .styles.sheet.hasTargetSelectors
            {
                .requestPreparation(.Style)
            }
        }

        if completed or .pendingPosition.isValid()
        {
            .resolvePending()
        }
    }
}
