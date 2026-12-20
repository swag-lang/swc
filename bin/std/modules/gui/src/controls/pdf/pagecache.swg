#global internal

using Core, Pixel

// One decoded page a view keeps in memory, with the resources every frame that shows it reuses.
#[Swag.NoCopy]
struct PdfResidentPage
{
    index: u64          // Zero-based page this entry holds.
    page:  Pdf.Page     // The decoded page, left empty when the document could not give it.

    // Why the page could not be decoded, empty when it decoded. The entry is kept either way, so
    // a page that cannot be read is not decoded again by every frame that reaches it.
    failure: String

    // Textures of the page's visible image items and masks, in item order.
    textures:    Array!{Texture}
    hasTextures: bool

    fonts:                Pdf.RenderFontCache     // Typefaces resolved once per page rather than once per paint.
    fitted:               PdfFittedPage
    tiles, previousTiles: PdfTileLayer
    paintIndex:           Pdf.TilePaintIndex
    rasterOnCpu:          bool
    rasterFailed:         bool
    rasterNeedsFullPaint: bool

    textIndex:    Pdf.TextIndex     // The page's text, indexed when selection or search first asks for it.
    hasTextIndex: bool

    preparedScale: f32     // How finely the page's geometry is currently flattened.
    used:          u64     // Stamp of the last frame that showed the page, which orders eviction.
    bytes:         u64     // What the page holds in memory, which is what bounds the cache.
}

impl PdfResidentPage
{
    mtd prepareTextures()
    {
        if .hasTextures
        {
            return
        }

        for ref item in .page.items where item.kind == .Image or item.hasMask
        {
            .textures.add({})
        }

        .hasTextures = true
    }

    // Uploads images and mask coverage only when a visible mark asks for their pixels.
    mtd textureFor(renderer: IRenderer, item: *const Pdf.Item, index: u64, size: Pdf.PageImageSize)->Texture
        => Pdf.pageTexture(renderer, item, ref .textures[index], size)

    mtd releaseTextures(renderer: Pixel.IRenderer)
    {
        .tiles         = {}
        .previousTiles = {}
        .fitted        = {}
        if .hasTextures
        {
            for ref texture in .textures
            {
                renderer.removeTexture(texture)
            }
        }

        .textures.clear()
        .hasTextures = false
    }

    // Indexes the page's text, once per page and only when selection or search asks for it.
    mtd ensureTextIndex()
    {
        if .hasTextIndex
        {
            return
        }

        .textIndex    = Pdf.TextIndex.build(ref .page)
        .hasTextIndex = true
    }

    // Returns the page's indexed text, which is empty until something asked for the index.
    mtd const text()->string => .textIndex.text.toString()

    // Reports whether the page decoded and can be drawn.
    mtd const isDrawable()->bool => .failure.isEmpty() and .page.width > 0 and .page.height > 0

    // Re-reads what the page holds in memory.
    //
    // A page grows after it is decoded — flattening it finer for a zoom step builds geometry the
    // decode did not — so the size the cache evicts on is taken again whenever that happens
    // rather than once when the page arrived.
    mtd measure()
    {
        .bytes = .page.memoryUsage()
    }
}

// A page worker owns the source and all decode results even after the view closes.
#[Swag.NoCopy]
struct PdfPageLoader
{
    allocator:   maybe Swag.IAllocator
    source:      Pdf.ReaderSource
    task:        Swag.Task
    reader:      Pdf.Reader
    readerReady: bool
    readerError: String
    loading:     bool
    loadIndex:   u64
    loadScale:   f32
    loadPage:    Pdf.Page
    loadFailure: String
}

// The decoded pages a view keeps around, and the worker that decodes them.
//
// One page is decoded at a time from the worker's own reader. The view adopts it between
// frames, so scrolling into a page or revealing a search hit never decodes on the drawing thread.
#[Swag.NoCopy]
struct PdfPageCache
{
    // Resident pages, in no particular order. A page borrowed for a frame stays where it is
    // while another is adopted or evicted.
    pages:  ArrayPtr!{PdfResidentPage}
    loader: maybe *PdfPageLoader
    clock:  u64     // Stamps `PdfResidentPage.used`, so the oldest page outside the band goes first.
}

impl PdfPageCache
{
    // Copies the immutable source before submitting work that can outlive the displayed reader.
    mtd open(reader: *const Pdf.Reader, app: *Application)
    {
        .close(app)
        let allocator = Swag.getContext().allocator
        let loader    = Memory.new!{PdfPageLoader}(allocator)
        loader.allocator = allocator
        loader.source    = reader.source()
        .loader          = loader
    }

    // Releases resident pages and transfers a pending worker to the application's reaper.
    mtd close(app: *Application)
    {
        .cancelLoad()
        if .loader
        {
            let loader: *PdfPageLoader = .loader
            .loader = null
            app.retirePdfWorker(func|loader|(join) => loader.release(join))
        }

        for page in .pages
        {
            page!.releaseTextures(app.renderer)
        }

        .pages.clear()
        .clock = 0
    }

    mtd opDrop()
    {
        .cancelLoad()
        if let loader = .loader
        {
            discard loader.release(true)
        }
    }

    // Returns the resident entry for `index` and marks it as the most recently shown, or nothing
    // when that page is not decoded.
    mtd resident(index: u64)->maybe *PdfResidentPage
    {
        for page in .pages where page!.index == index
        {
            .clock    += 1
            page.used = .clock
            return page
        }

        return null
    }

    // Reports whether `index` is decoded, without marking it as used.
    mtd const isResident(index: u64)->bool
    {
        for page in .pages where page!.index == index
        {
            return true
        }

        return false
    }

    // Reports whether the worker is decoding a page.
    mtd const isLoading()->bool => .loader and .loader.loading

    // Discards in-flight work outside the range the viewport can use. The task keeps its
    // storage until it finishes, so painting never waits for the cancellation.
    mtd cancelOutside(first, last: u64)
    {
        if let loader = .loader where loader.loadIndex < first or loader.loadIndex > last
        {
            .cancelLoad()
        }
    }

    mtd cancelLoad()
    {
        if let loader = .loader where loader.loading and not loader.task.isCancelled()
        {
            loader.task.cancel()
        }
    }

    // Has the worker decode `index` and flatten it for a draw at `scale`.
    //
    // One page is decoded at a time: a request that arrives while the worker is busy is ignored,
    // and the caller asks again on the next frame with whatever the viewport needs by then.
    // Reports whether a page is being decoded when it returns.
    mtd request(index: u64, scale: f32)->bool
    {
        let loader = .loader
        if not loader or .isResident(index)
        {
            return false
        }

        if loader.loading
        {
            return true
        }

        loader.loadIndex = index
        loader.loadScale = scale
        loader.loading   = true
        loader.loadFailure.clear()
        let worker: *PdfPageLoader = loader
        loader.task.submit(func|worker|() { worker.runLoad() })
        return true
    }

    // Publishes a finished decode and returns the entry it added, or nothing while none finished.
    // A failed decode is also published so the view does not request it every frame.
    mtd adopt()->maybe *PdfResidentPage
    {
        let loader = .loader
        if not loader or not loader.loading or not loader.task.isDone()
        {
            return null
        }

        loader.loading = false
        if loader.task.isCancelled()
        {
            loader.loadFailure.clear()
            Swag.drop(ref loader.loadPage, 1)
            Swag.init(ref loader.loadPage, 1)
            return null
        }

        let entry = .pages.addNew()
        entry.index = loader.loadIndex
        swap(ref entry.page, ref loader.loadPage)
        swap(ref entry.failure, ref loader.loadFailure)
        entry.fonts.reset(entry.page.fonts.count)
        entry.preparedScale = entry.isDrawable() ? loader.loadScale : 0
        entry.measure()
        .clock     += 1
        entry.used = .clock
        return entry
    }

    // Takes a page decoded outside the cache, exchanging it with the empty page `page` keeps.
    //
    // This is how the first page a host decoded away from the GUI thread reaches the view without
    // being decoded a second time here.
    mtd insert(index: u64, page: *Pdf.Page)->*PdfResidentPage
    {
        let entry = .pages.addNew()
        entry.index = index
        swap(ref entry.page, page)
        entry.fonts.reset(entry.page.fonts.count)
        entry.measure()
        .clock     += 1
        entry.used = .clock
        return entry
    }

    // Returns what every resident page holds in memory, in bytes.
    mtd const memoryUsage()->u64
    {
        var result = 0_u64
        for page in .pages
        {
            result += page!.bytes + page.fonts.textBounds.capacity * #sizeof(Pdf.TextPaintBounds) + page.paintIndex.memoryUsage()
        }

        return result
    }

    // Evicts the pages furthest from the band the view is showing, until at most `limit` pages
    // holding at most `budget` bytes remain.
    //
    // Two bounds are needed because a page is not a unit of memory: a page of text costs a
    // hundredth of a page of scans, so a count alone either keeps too little of a slide deck or
    // too much of a scanned book. A page from `keepFrom` to `keepTo` is never evicted, whatever
    // the bounds: the frame about to run needs it. Among the others the least recently shown goes
    // first, which keeps the page a reader just left in memory for the step back.
    mtd trim(renderer: Pixel.IRenderer, keepFrom, keepTo, limit, budget: u64, pinned: maybe *PdfResidentPage = null)
    {
        while .pages.count > limit or .memoryUsage() > budget
        {
            var victim = Swag.U64.Max
            var oldest = Swag.U64.Max
            for page, index in .pages
            {
                let candidate = unwrap page
                if candidate == pinned or (candidate.index >= keepFrom and candidate.index <= keepTo)
                {
                    continue
                }

                if candidate.used < oldest
                {
                    oldest = candidate.used
                    victim = index
                }
            }

            if victim == Swag.U64.Max
            {
                return
            }

            .pages[victim]!.releaseTextures(renderer)
            .pages.deleteAt(victim)
        }
    }
}

impl PdfPageLoader
{
    // Joins only on terminal shutdown. The normal reaper uses this after the task finishes.
    mtd release(join: bool)->bool
    {
        if not join and .task.isPending()
        {
            return false
        }

        .task.wait()
        Memory.delete(me, #copy .allocator)
        return true
    }

    // Runs on the worker: decodes one page and flattens it for the scale that asked for it.
    //
    // The snapshot is forked on the first page the view asks for and kept for the rest of
    // the document. A setup failure is reported consistently for each requested page.
    mtd runLoad()
    {
        if Swag.isCancelled()
        {
            return
        }

        if not .readerReady
        {
            if not .readerError.isEmpty()
            {
                .loadFailure = .readerError
                return
            }

            var opened = catch .source.open() as e
            {
                if not Swag.isCancelled()
                {
                    .readerError = Errors.message(e)
                    .loadFailure = .readerError
                }

                return
            }

            swap(ref .reader, ref opened)
            .readerReady = true
        }

        var page = catch .reader.loadPage(.loadIndex, includeLinks: true, allowPartial: true) as e
        {
            if not Swag.isCancelled()
            {
                .loadFailure = Errors.message(e)
            }

            return
        }

        // The page is this worker's own until it is adopted, so the flattening the first frame
        // needs is built here instead of inside that frame.
        page.prepare(.loadScale)
        if not Swag.isCancelled()
        {
            swap(ref .loadPage, ref page)
        }
    }
}
