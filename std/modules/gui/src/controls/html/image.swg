#global internal

using Core, Pixel

// Keep 4K figures sharp while bounding each cached RGBA bitmap to 32 MiB.
private const HtmlSvgRasterLimit  = 4096.0
private const HtmlSvgRasterPixels = 8 * 1024 * 1024_u64

// A photo embedded in one SVG must not hold every lighter gallery image behind its decoder.
// Bound concurrent parsing because each drawing may own full-resolution decoded photographs.
private const HtmlImageParseLimit = 4_u64

// Resolves a package resource lexically, without allowing it above the extracted package root.
private func htmlResourcePathInsideRoot(basePath, source, resourceRoot: string, allowRoot: bool)->String
{
    if resourceRoot.count == 0
    {
        return {}
    }

    var packageRooted = false
    var relative      = String.from(source)
    if Path.isRooted(source)
    {
        if source.count >= 2 and
           Path.isDirectorySeparator(source[0]) and
           Path.isDirectorySeparator(source[1])
        {
            return {}
        }

        if source[0] != '/' and not (WINDOWS and source[0] == '\\')
        {
            return {}
        }

        packageRooted = true
        relative      = String.from(source[1 to])
    }

    var base = String.from(basePath)
    var root = String.from(resourceRoot)
    Path.normalize(ref base)
    Path.normalize(ref root)
    if base.count < root.count or
       not Path.equals(root.toString(), base[until root.count]) or
       (base.count > root.count and not Path.isDirectorySeparator(base[root.count]))
    {
        return {}
    }

    var parts: Array!{String}
    if not packageRooted and base.count > root.count
    {
        for part in Tokenize.split(base[root.count + 1 to], '/'_rune) where part.count
        {
            parts.add(part)
        }
    }

    Path.normalize(ref relative)
    for part in Tokenize.split(relative.toString(), '/'_rune)
    {
        if not part.count or part == "."
        {
            continue
        }

        if part == ".."
        {
            if parts.isEmpty()
            {
                return {}
            }

            discard parts.popBack()
            continue
        }

        parts.add(part)
    }

    if parts.isEmpty() and not allowRoot
    {
        return {}
    }

    var result = String.from(root)
    for part in parts
    {
        result = Path.combine(result.toString(), deref part)
    }

    return result
}

internal func htmlLocalResourcePath(basePath, source: string, resourceRoot: string = "", allowRoot = false)->String
{
    // A document that came from a URL never reaches the file system.
    if Utf8.contains(basePath, "://") or
       not Path.isValidPathName(source) or
       Utf8.contains(source, "://") or
       Utf8.startsWith(source, "data:")
    {
        return {}
    }

    let colon = Utf8.indexOf(source, ':'_rune)
    if colon != Swag.U64.Max and not (WINDOWS and colon == 1 and Latin1.isLetter(source[0]))
    {
        return {}
    }

    if basePath.count and not Path.isValidPathName(basePath)
    {
        return {}
    }

    if resourceRoot.count
    {
        return htmlResourcePathInsideRoot(basePath, source, resourceRoot, allowRoot)
    }

    let fileName = Path.isRooted(source) ? String.from(source) : Path.combine(basePath, source)
    if fileName.count >= 2 and
       Path.isDirectorySeparator(fileName[0]) and
       Path.isDirectorySeparator(fileName[1])
    {
        return {}
    }

    return fileName
}

// Returns the file a local reference names, or an empty path when it is not a local one.
//
// A reference is a URL: its query and fragment name no file, and `%20` spells a space. A name that
// exists exactly as authored still wins, because pages written by hand often skip the escaping.
internal func htmlLocalResourceFile(basePath, source: string, resourceRoot: string = "")->String
{
    let literal = htmlLocalResourcePath(basePath, source, resourceRoot)
    let special = Utf8.indexOfAny(source, cast([..] const u8, "%?#"))
    if special == Swag.U64.Max or (not literal.isEmpty() and File.exists(literal.toString()))
    {
        return literal
    }

    let query    = Utf8.indexOf(source, '?'_rune)
    let fragment = Utf8.indexOf(source, '#'_rune)
    let end      = Math.min(source.count, Math.min(query, fragment))
    if not end
    {
        return {}
    }

    // The escapes are read before the path is resolved, so an encoded `..` or separator is held
    // inside the resource root like any other.
    let path = htmlDecodePercent(source[until end])
    return Utf8.isValid(path.toSlice()) ? htmlLocalResourcePath(basePath, path.toString(), resourceRoot) : {}
}

// Returns the normalized path a document link names, whether it exists or not.
//
// The result is empty for a fragment of the document itself, for a web address, for a document
// without a folder, and for a path outside the resource root.
internal func htmlLocalLinkPath(basePath, url: string, resourceRoot: string = "")->String
{
    if not basePath.count or
       Utf8.contains(url, "://") or
       Utf8.startsWith(url, "//") or
       Utf8.startsWith(url, "data:")
    {
        return {}
    }

    let path = url[0 until Math.min(url.count, Utf8.indexOf(url, '#'_rune))]
    if not path.count
    {
        return {}
    }

    var fileName = htmlLocalResourceFile(basePath, path, resourceRoot)
    if not fileName.isEmpty()
    {
        Path.normalize(ref fileName)
    }

    return fileName
}

// Points every relative `url()` of a linked sheet's declaration at the sheet's own folder.
internal func htmlResolveCssUrls(value: string, origin: HtmlStyleSource)->String
{
    var result: #returntype
    var index:  u64
    while index < value.count
    {
        let start = Utf8.indexOf(value, "url(", index, .Latin1NoCase)
        if start == Swag.U64.Max
        {
            break
        }

        var scan = start + 3
        discard htmlReadBalanced(value, ref scan)
        let url = htmlCssUrl(value[start until scan])
        var path: String
        if url.count and url[0] != '#'
        {
            if not origin.remote
            {
                path = htmlLocalResourceFile(origin.directory, url, origin.root)
            }
            else if not Utf8.startsWith(url, "data:", .Latin1NoCase)
            {
                path = origin.remote.resolve(origin.directory, url)
            }
        }

        result += value[index until start]
        if path.isEmpty() or Utf8.contains(path, '"'_rune)
        {
            result += value[start until scan]
        }
        else
        {
            // Inside a publication a rooted reference starts at its root, not at the file system's.
            var root = String.from(origin.root)
            Path.normalize(ref root)
            result += "url(\""
            result += root.isEmpty() ? path.toString() : path.toString()[root.count to]
            result += "\")"
        }

        index = scan
    }

    result += value[index to]
    return result
}

// Resolves an authored local base URL to the directory for relative resources.
internal func htmlLocalBaseDirectory(documentDirectory, href, resourceRoot: string)->String
{
    let url      = Latin1.trim(href)
    let query    = Utf8.indexOf(url, '?'_rune)
    let fragment = Utf8.indexOf(url, '#'_rune)
    let end      = Math.min(url.count, Math.min(query, fragment))
    if not end
    {
        return {}
    }

    let decoded = htmlDecodePercent(url[until end])
    let path    = decoded.toString()
    if not Path.isValidPathName(path)
    {
        return {}
    }

    // A base ending in a slash names a directory; a base ending in a filename names the
    // directory containing that file. Literal dot segments are directory URLs too.
    let leaf      = Path.fileName(path)
    let directory = not leaf or leaf == "." or leaf == ".."
    let resolved  = htmlLocalResourcePath(documentDirectory, path, resourceRoot, allowRoot: directory)
    if resolved.isEmpty() or directory
    {
        return resolved
    }

    return String.from(Path.directoryName(resolved.toString()) orelse documentDirectory)
}

// Returns the markup of an `image/svg+xml` data URI, percent-encoded or base64, or empty when the
// reference is anything else.
internal func htmlSvgDataUriText(uri: string)->String
{
    if not Utf8.startsWith(uri, "data:image/svg+xml", .Latin1NoCase)
    {
        return {}
    }

    let comma = Utf8.indexOf(uri, ','_rune)
    if comma == Swag.U64.Max
    {
        return {}
    }

    let payload = uri[comma + 1 to]
    if Utf8.contains(uri[0 until comma], ";base64")
    {
        let bytes = catch Base64.decode(payload, 4 * 1024 * 1024) { return {} }
        return String.from(cast(string, bytes.toSlice()))
    }

    return htmlDecodePercent(payload)
}

// Replaces the `%XX` escapes of a URL by the bytes they spell. A malformed escape stays as it is.
internal func htmlDecodePercent(text: string)->String
{
    var bytes: Array!{u8}
    var index = 0_u64
    while index < text.count
    {
        let value = text[index]
        if value == '%' and
           index + 2 < text.count and
           Latin1.isHexDigit(text[index + 1]) and
           Latin1.isHexDigit(text[index + 2])
        {
            let hex = catch StrConv.toU32(Format.toString("0x%", text[index + 1 until index + 3]).toString()) orelse 0_u32
            bytes.add(cast(u8, hex))
            index += 3
            continue
        }

        bytes.add(value)
        index += 1
    }

    return String.from(cast(string, bytes.toSlice()))
}

// One image a document referenced, decoded at most once.
struct HtmlImageEntry
{
    source:       String
    image:        Image
    drawing:      Svg.Drawing
    texture:      Texture
    tiles:        ViewportTileCache!{ViewportImageTile}
    tileSize:     Math.Vector2
    naturalSize:  Math.Vector2     // Layout dimensions; cached raster resolution may differ.
    rasterSize:   Math.Vector2     // Largest physical size requested by layout before any texture is drawn.
    loaded:       bool
    uploaded:     bool
    isVector:     bool
    needsParsing: bool     // SVG dimensions are ready; contents still belong to the next parse job.
}

// Stable storage keeps the worker independent of cache moves and entry-array growth.
struct HtmlImageParse
{
    drawing:  Svg.Drawing
    task:     Swag.Task
    slot:     u32
    fileName: String
}

impl HtmlImageParse
{
    // Stops the worker before the name it reads and the drawing it writes are released.
    mtd opDrop()
    {
        .task.cancel()
        .task.wait()
    }
}

// The images of one document, resolved against the folder the document was read from.
//
// A reference that cannot be resolved is remembered as a failure, so a broken `src` repeated a
// hundred times costs one attempt rather than one attempt per layout. Asynchronous caches reserve
// SVG dimensions first and prepare visible drawings on a bounded set of workers. Rasterization
// and texture uploads belong to paint, when the surface renderer exists.
struct HtmlImageCache
{
    basePath:       String
    resourceRoot:   String
    entries:        Array!{HtmlImageEntry}
    index:          HashTable!{String, u32}
    inlineIndex:    HashTable!{u64, u32}
    renderer:       maybe IRenderer
    asynchronous:   bool
    parsing:        Array!{*HtmlImageParse}
    loadingPhase:   f32
    fitPackagedSvg: bool
    remote:         maybe *HtmlResourceStore     // Set for a document that came from a URL; `basePath` is then that URL.
}

impl HtmlImageCache
{
    // Takes over what `other` knows of the size of its images, so a layout running on another
    // thread neither decodes them again nor touches the originals.
    mtd copySizes(other: *const HtmlImageCache)
        where .index keeps other
        where .inlineIndex keeps other
        where ends .entries
    {
        .index       = other.index
        .inlineIndex = other.inlineIndex
        .entries.reserve(other.entries.count)
        for ref from in other.entries
        {
            var entry: HtmlImageEntry
            entry.naturalSize = from.naturalSize
            entry.rasterSize  = from.rasterSize
            entry.loaded      = from.loaded
            entry.isVector    = from.isVector
            .entries.add(#move entry)
        }
    }

    // Moves in the images another thread met past the first `known` ones, which are copies of
    // sizes this cache holds; those only report the raster size the new layout wants.
    mtd adopt(other: *HtmlImageCache, known: u64)
        where ends .entries
    {
        for index in Math.min(known, .entries.count)
        {
            let size = other.entries[index].rasterSize
            let into = ref .entries[index].rasterSize
            into.x = Math.max(into.x, size.x)
            into.y = Math.max(into.y, size.y)
        }

        for key, slot in other.index where slot >= known and not .index.tryFind(key)
        {
            .index.add(key, cast(u32, .entries.count))
            .entries.add(#move other.entries[slot])
        }

        for key, slot in other.inlineIndex where slot >= known and not .inlineIndex.tryFind(key)
        {
            .inlineIndex.add(key, cast(u32, .entries.count))
            .entries.add(#move other.entries[slot])
        }
    }

    // Releases every texture this cache uploaded.
    mtd release()
    {
        .finishParsing(wait: true)
        let renderer = .renderer
        if renderer
        {
            for ref entry in .entries
            {
                entry.tiles.clear()
                if entry.uploaded
                {
                    renderer.removeTexture(ref entry.texture)
                    entry.uploaded = false
                }
            }
        }

        .renderer = null
    }

    private mtd prepareVector(entry: *HtmlImageEntry)->bool
    {
        if not entry.needsParsing
        {
            return entry.drawing.width > 0
        }

        let slot = .index.find(entry.source).value
        for parsing in .parsing where parsing.slot == slot
        {
            return false
        }

        if .parsing.count < HtmlImageParseLimit
        {
            let parsing = Memory.new!{HtmlImageParse}()
            parsing.slot     = slot
            parsing.fileName = htmlLocalResourcePath(.basePath.toString(), entry.source.toString(), .resourceRoot.toString())
            .parsing.add(parsing)
            parsing.task.submit(func|parsing|() fail
            {
                let text = try File.readAllText(parsing.fileName)
                parsing.drawing = try Svg.Drawing.parse(text.toString())
            })
        }

        return false
    }

    // Keep the source aspect ratio: CSS may stretch the image independently.
    private func vectorRasterSize(entry: *const HtmlImageEntry, pixelWidth, pixelHeight: f32)->Math.Vector2
    {
        let size           = entry.naturalSize
        let requestedScale = Math.max(Math.max(pixelWidth, entry.rasterSize.x) / size.x, Math.max(pixelHeight, entry.rasterSize.y) / size.y)
        let scale          = Math.min(requestedScale, HtmlSvgRasterLimit / Math.max(size.x, size.y), Math.sqrt(cast(f32, HtmlSvgRasterPixels) / size.x / size.y))
        let capped         = scale < requestedScale
        let width          = Math.max(capped ? Math.floor(size.x * scale) : Math.ceil(size.x * scale), 1)
        let height         = Math.max(capped ? Math.floor(size.y * scale) : Math.ceil(size.y * scale), 1)
        return {width, height}
    }

    // Paints an image, rasterizing only the visible tiles of an oversized SVG.
    mtd paintImage(painter: *Painter, source: string, frame: Math.Rectangle, density: f32, tint: Color)->bool
    {
        .finishParsing()
        let entry = .fetch(source)
        return entry and .paintEntry(painter, entry, frame, density, tint)
    }

    mtd paintEntry(painter: *Painter, entry: *HtmlImageEntry, frame: Math.Rectangle, density: f32, tint: Color)->bool
        where .renderer keeps painter
        where ends .parsing
        where ends painter
    {
        let renderer = painter.renderer()
        let extent   = renderer.targetSize()
        let width    = frame.width * density
        let height   = frame.height * density
        if entry.isVector and
           extent.width > 0 and
           extent.height > 0 and
           width * height > 2.0_f32 * extent.width * extent.height and
           painter.hasClippingRect() and
           painter.transform().isTranslationOnly()
        {
            if not .prepareVector(entry)
            {
                return false
            }

            .renderer = renderer
            .paintVectorTiles(painter, entry, frame, vectorRasterSize(entry, width, height), tint)
            return true
        }

        let texture = .textureEntry(renderer, entry, width, height)
        if not texture
        {
            return false
        }

        let interpolation = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        defer painter.setInterpolationMode(interpolation)
        painter.drawTexture(frame, deref texture, tint)
        return true
    }

    // Fills `frame` with copies of a picture, one of them standing at `tile`. One texture brush
    // repeats it even for a one-pixel strip, and the tile stays fixed when visibility clips the fill.
    mtd paintRepeated(painter: *Painter, entry: *HtmlImageEntry, frame, tile: Math.Rectangle, density: f32, tint: Color)
        where .renderer keeps painter
        where ends .parsing
        where ends painter
    {
        let texture = .textureEntry(painter.renderer(), entry, tile.width * density, tile.height * density)
        if not texture or not texture.isValid()
        {
            return
        }

        var brush = Brush.createTiled(deref texture)
        brush.color = tint
        brush.mapOver(tile)

        let interpolation = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        defer painter.setInterpolationMode(interpolation)
        painter.fillRect(frame, brush)
    }

    private mtd paintVectorTiles(painter: *Painter, entry: *HtmlImageEntry, frame: Math.Rectangle, size: Math.Vector2, tint: Color)
    {
        let base    = painter.transform()
        let visible = Math.Rectangle.intersect(frame, base.inverse().transformBounds(painter.clippingRect()))
        if visible.isEmpty()
        {
            return
        }

        if entry.tileSize != size
        {
            entry.tiles.clear()
            entry.tileSize = size
        }

        let scale = Math.Vector2{size.x / frame.width, size.y / frame.height}
        let area  = Math.Rectangle{(visible.x - frame.x) * scale.x, (visible.y - frame.y) * scale.y,
                                   visible.width * scale.x, visible.height * scale.y}
        let grid = ViewportTileGrid.create({size.x, size.y}, area)
        let interpolation = painter.interpolationMode()
        painter.setInterpolationMode(.Linear)
        defer painter.setInterpolationMode(interpolation)
        for row in grid.firstRow until grid.endRow
        {
            for column in grid.firstColumn until grid.endColumn
            {
                let bounds  = grid.bounds(column, row)
                var samples = bounds

                // Bilinear sampling needs the adjacent texel at each shared edge.
                samples.inflate(1)
                samples.intersect({0, 0, size.x, size.y})
                var tile = entry.tiles.find(bounds)
                if not tile or not tile.texture.isValid()
                {
                    let image = entry.drawing.rasterizeRegion(samples.x, samples.y, cast(s32, samples.width), cast(s32, samples.height), size)
                    if not image.isValid()
                    {
                        continue
                    }

                    let renderer = painter.renderer()
                    var stored   = ViewportImageTile{renderer, renderer.addImage(image)}
                    if tile
                    {
                        deref tile = #move stored
                    }
                    else
                    {
                        tile = entry.tiles.add(bounds, #move stored)
                    }
                }

                if tile.texture.isValid()
                {
                    painter.pushClippingRect({frame.x + bounds.x / scale.x, frame.y + bounds.y / scale.y,
                                              bounds.width / scale.x, bounds.height / scale.y})
                    painter.drawTexture({frame.x + samples.x / scale.x, frame.y + samples.y / scale.y,
                                         samples.width / scale.x, samples.height / scale.y},
                                        tile.texture,
                                        tint)
                    painter.popClippingRect()
                }
            }
        }
    }

    // Paint publishes completed drawings without waiting for another image's decoder.
    // Retirement joins every worker before the cache or its entries can move out of scope.
    mtd finishParsing(wait = false)
    {
        for index in reversed(.parsing.count)
        {
            let parsing = .parsing[index]
            if not wait and parsing.task.isPending()
            {
                continue
            }

            var errorOutcome: Swag.Error
            catch parsing.task.take() into errorOutcome
            let error = errorOutcome.value()
            let entry = ref .entries[parsing.slot]
            entry.loaded       = error == null
            entry.needsParsing = false
            entry.drawing      = #move parsing.drawing
            Memory.delete(parsing)
            .parsing.removeAt(index)
        }
    }

    mtd paintLoading(wnd: *Wnd, painter: *Painter, frame: Math.Rectangle)
        where ends painter.commandBuffer
    {
        painter.pushState()
        defer painter.popState()
        let metrics = wnd.themeMetrics()
        let colors  = wnd.themeColors()
        let size    = Math.min(metrics.spinner_Size, Math.min(frame.width, frame.height))
        Spinner.paintRing(painter,
                          Math.Rectangle{frame.horzCenter() - size * 0.5, frame.vertCenter() - size * 0.5, size, size},
                          .loadingPhase,
                          colors.spinner_Mark)
        wnd.invalidate()
    }

    mtd opDrop()
    {
        .release()
    }

    mtd clear()
    {
        .release()
        .entries.clear()
        .index.clear()
        .inlineIndex.clear()
    }

    // Returns a decoded raster or parsed vector, or null when there is none to draw.
    //
    // A `data:` reference carries its bytes in the document and decodes in place. A document read
    // from a file only follows local references, and one that came from a URL only what its host
    // supplies: the engine never opens a network connection, which keeps untrusted input safe.
    mtd fetch(source: string)->maybe *HtmlImageEntry
        where ends .entries
    {
        if not source.count
        {
            return null
        }

        let found = .index.tryFind(String.from(source))
        if found
        {
            return .entries[found.value].loaded ? ref .entries[found.value] : null
        }

        // A picture that is still on its way is asked for again at the next layout.
        var supplied: maybe *HtmlResource
        if .remote and not Utf8.startsWith(source, "data:")
        {
            supplied = .remote.want(.basePath.toString(), source, .Image)
            if supplied and .remote.stateOf(supplied) == .Requested
            {
                return null
            }
        }

        let slot = cast(u32, .entries.count)
        var entry: HtmlImageEntry
        entry.source = source
        .entries.add(#move entry)
        .index.add(String.from(source), slot)

        let markup = htmlSvgDataUriText(source)
        if not markup.isEmpty()
        {
            var parseErrorOutcome: Swag.Error
            var drawing: #decltype(expect Svg.Drawing.parse(markup.toString()))
            catch { drawing = try Svg.Drawing.parse(markup.toString()) } into parseErrorOutcome
            if parseErrorOutcome.value() != null or drawing.width <= 0 or drawing.height <= 0
            {
                return null
            }

            .entries[slot].naturalSize = drawing.naturalSize()
            .entries[slot].drawing     = #move drawing
            .entries[slot].isVector    = true
            .entries[slot].loaded      = true
            return ref .entries[slot]
        }

        if Utf8.startsWith(source, "data:")
        {
            let embedded = catch Image.fromDataUri(source, {useDisplayColors: true}) { return null }
            .entries[slot].image       = embedded
            .entries[slot].naturalSize = Math.Vector2{cast(f32, embedded.width), cast(f32, embedded.height)}
            .entries[slot].loaded      = true
            return ref .entries[slot]
        }

        if .remote
        {
            return supplied and .remote.stateOf(supplied) == .Ready ? .decodeSupplied(slot, supplied.bytes.toSlice()) : null
        }

        let fileName = htmlLocalResourceFile(.basePath.toString(), source, .resourceRoot.toString())
        if fileName.isEmpty()
        {
            return null
        }

        if Path.lowercaseExtension(fileName.toString()) == ".svg"
        {
            let text = catch File.readAllText(fileName) { return null }
            if .asynchronous
            {
                let size = catch Svg.parseImageSize(text.toString()) { return null }
                .entries[slot].naturalSize  = size
                .entries[slot].isVector     = true
                .entries[slot].loaded       = true
                .entries[slot].needsParsing = true
                return ref .entries[slot]
            }

            var parseErrorOutcome: Swag.Error
            var drawing: #decltype(expect Svg.Drawing.parse(text.toString()))
            catch { drawing = try Svg.Drawing.parse(text.toString()) } into parseErrorOutcome
            let parseError = parseErrorOutcome.value()
            if parseError != null or drawing.width <= 0 or drawing.height <= 0
            {
                return null
            }

            .entries[slot].naturalSize = drawing.naturalSize()
            .entries[slot].drawing     = #move drawing
            .entries[slot].isVector    = true
            .entries[slot].loaded      = true
            return ref .entries[slot]
        }

        let image = catch Image.load(fileName.toString(), {useDisplayColors: true}) { return null }

        .entries[slot].image       = image
        .entries[slot].naturalSize = Math.Vector2{cast(f32, image.width), cast(f32, image.height)}
        .entries[slot].loaded      = true
        return ref .entries[slot]
    }

    // Decodes the bytes a host supplied into the entry at `slot`. Their content tells the format.
    private mtd decodeSupplied(slot: u32, bytes: [..] const u8)->maybe *HtmlImageEntry
        where ends .entries
    {
        if looksLikeSvg(bytes)
        {
            let drawing = catch Svg.Drawing.parseVector(cast(string, bytes)) { return null }
            if drawing.width <= 0 or drawing.height <= 0
            {
                return null
            }

            .entries[slot].naturalSize = drawing.naturalSize()
            .entries[slot].drawing     = #move drawing
            .entries[slot].isVector    = true
            .entries[slot].loaded      = true
            return ref .entries[slot]
        }

        var limits = DecodeOptions{useDisplayColors: true}
        limits.maxPixels       = 32 * 1024 * 1024
        limits.maxDecodedBytes = 128 * 1024 * 1024
        let image = catch Image.decode("supplied", bytes, limits) { return null }

        .entries[slot].image       = image
        .entries[slot].naturalSize = Math.Vector2{cast(f32, image.width), cast(f32, image.height)}
        .entries[slot].loaded      = true
        return ref .entries[slot]
    }

    // Whether the text starts as SVG markup, past a byte-order mark, a prologue or comments.
    private func looksLikeSvg(bytes: [..] const u8)->bool
    {
        let probe = cast(string, bytes[until Math.min(bytes.count, 1024)])
        var at    = Utf8.indexOf(probe, '<'_rune)
        return at != Swag.U64.Max and at <= 4 and Utf8.contains(probe[at to], "<svg")
    }

    private mtd const loadPackagedSvgImage(href: string)->Image fail
    {
        let root = .resourceRoot.toString()
        let path = htmlLocalResourceFile(.basePath.toString(), href, root)
        if root.count == 0 or
           path.isEmpty() or
           Path.isRooted(href) or
           not Env.isInsideDirectory(root, path.toString())
        {
            fail Swag.SystemError{"SVG raster reference must remain inside the publication"}
        }

        switch Path.lowercaseExtension(path.toString()).toString()
        {
        case ".png", ".jpg", ".jpeg", ".gif", ".webp": break
        default: fail Swag.SystemError{"Unsupported publication cover image format"}
        }

        var limits = DecodeOptions{useDisplayColors: true}
        limits.maxInputBytes   = 2 * 1024 * 1024
        limits.maxPixels       = 16 * 1024 * 1024
        limits.maxDecodedBytes = 64 * 1024 * 1024
        return try Image.load(path.toString(), limits)
    }

    // An inline SVG uses the root's computed color, including changes from CSS media rules.
    mtd fetchReplaced(document: *const HtmlDocument, node: u32, color: Color)->maybe *HtmlImageEntry
    {
        if document.constNode(node).tag != .Svg
        {
            return .fetch(document.attribute(node, "src"))
        }

        let markup = document.inlineSvg(node)
        if not markup.count
        {
            return null
        }

        let key   = (cast(u64, node) << 32) | cast(u64, color.argb)
        let found = .inlineIndex.tryFind(key)
        if found
        {
            return .entries[found.value].loaded ? ref .entries[found.value] : null
        }

        let slot = cast(u32, .entries.count)
        .entries.add({})
        .inlineIndex.add(key, slot)

        var drawing: Svg.Drawing
        let options = Svg.ParseOptions{inheritedColor: color}
        if .fitPackagedSvg
        {
            drawing = catch Svg.Drawing.parseWithRasterResolver(markup,
                                                                func|cache = me|(href: string)->Image fail => try cache.loadPackagedSvgImage(href),
                                                                options)
            {
                return null
            }
        }
        else
        {
            drawing = catch Svg.Drawing.parseVector(markup, options) { return null }
        }

        let entry = ref .entries[slot]
        entry.naturalSize = drawing.naturalSize()
        entry.drawing     = #move drawing
        entry.loaded      = true
        entry.isVector    = true
        return entry
    }

    // Rasterizes vectors at their displayed pixel size, retaining the largest requested raster.
    // Layout only parses the source; invisible vectors do not allocate or render a bitmap.
    mtd texture(renderer: IRenderer, source: string, pixelWidth, pixelHeight: f32)->maybe *Texture
    {
        .finishParsing()
        let entry = .fetch(source)
        return entry ? .textureEntry(renderer, entry, pixelWidth, pixelHeight) : null
    }

    private mtd textureEntry(renderer: IRenderer, entry: *HtmlImageEntry, pixelWidth, pixelHeight: f32)->maybe *Texture
    {
        if entry.isVector
        {
            let size   = vectorRasterSize(entry, pixelWidth, pixelHeight)
            let width  = cast(s32, size.x)
            let height = cast(s32, size.y)
            if entry.image.width < width or entry.image.height < height
            {
                if entry.uploaded
                {
                    .renderer!.removeTexture(ref entry.texture)
                    entry.uploaded = false
                }

                if not .prepareVector(entry)
                {
                    return null
                }

                // The surface renderer is ready during paint. Reuse its backend for the
                // offscreen raster instead of blocking the frame with a software render.
                entry.image = entry.drawing.rasterize(renderer, width, height)
            }
        }

        if entry.uploaded
        {
            return ref entry.texture
        }

        .renderer      = renderer
        entry.texture  = renderer.addImage(entry.image)
        entry.uploaded = entry.texture.isValid()
        return ref entry.texture
    }
}
