#global internal
#global namespace Viewers.Picture

using Core, Core.Errors, Pixel, Gui

#init
{
    Video.Heif.registerImageDecoder()
    Video.Avif.registerImageDecoder()
}

private func pluginProbe(content: Viewer.ProbeContent)->bool => Image.tryDetectFormat(content.head)

// Describes the picture viewer to the host.
//
// It offers itself for SVG and SVGZ, and uses the imaging module's registry to pick up
// raster decoders as they are added.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "image"
        .staticName   = "Image"
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Image)
        .create       = ref createViewer
        .probe        = ref pluginProbe
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "svg/sample.svg"
    }

    for format in Image.decodableFormats()
    {
        result.addSelectors(format.extensions)
    }

    result.addSelectors(".svg;.svgz")
    return result
}

// Image zoom is a compact reading beside the full picture transform in the action bar. Its
// narrower side insets leave more of the information band to the file details at small widths.
private const InfoWidth              = Viewer.ZoomButtonWidth + 2 * 6.0
private const SvgRasterLimit         = 2048.0
private const SvgDisplayRenderer     = "svg-overview-v4"
private const ImageItemSelectorWidth = 272.0
private const ImageItemSelectorLimit = 128
private const ImageThumbnailWidth    = 32
private const ImageThumbnailHeight   = 24

// Caps the expanded SVG source before parsing.
private const SvgzSourceLimit = 64 * 1024 * 1024

private func isVectorExtension(extension: string)->bool => extension == ".svg" or extension == ".svgz" or extension == ".wmf" or extension == ".emf"

private func isRegionalExtension(extension: string)->bool =>
    extension == ".bmp" or
    extension == ".dib" or
    extension == ".tif" or
    extension == ".tiff" or
    extension == ".btf" or
    extension == ".tf8"

private func commandWidth(metrics: *const ThemeMetrics)->f32 => 2 * themeActionButtonSize(metrics) + 2 * themeActionButtonSize(metrics) + 16
private func imageSetCommandWidth(metrics: *const ThemeMetrics, animated: bool)->f32 =>
    Viewer.pageControlWidth(metrics) + 2 * themeActionButtonSize(metrics) + 16 +
    (animated ? 128 + 12 : ImageItemSelectorWidth + 12) +
    (animated ? themeActionButtonSize(metrics) + 10 : 0)

private func channelText(info: *const ImageFrameInfo)->string => info.channelState.isInk ? texts().ui_ItemInk : texts().ui_ItemSelection

private func imageItemDescription(info: *const ImageFrameInfo, index, count: s32)->String
{
    var result = Viewer.pageText(cast(u64, index), cast(u64, count))
    result += Format.toString(" · % × %", info.width, info.height)
    switch info.kind
    {
    case .Page:
        result += Format.toString(" · %", texts().ui_ItemPage)

    case .Variant:
        result += Format.toString(" · %", texts().ui_ItemVariant)

    case .Layer:
        result += Format.toString(" · %", Format.toString(texts().ui_ItemLayer, info.layer))

    case .Mask:
        result += Format.toString(" · %", Format.toString(texts().ui_ItemMask, info.layer))

    case .Channel:
        result += Format.toString(" · %", channelText(info))

    case .Texture:
        result += Format.toString(" · %", Format.toString(texts().ui_ItemLevel, info.level))
        if info.layer
        {
            result += Format.toString(" · %", Format.toString(texts().ui_ItemLayer, info.layer))
        }

        if info.face
        {
            result += Format.toString(" · %", Format.toString(texts().ui_ItemFace, info.face))
        }

    default:
        break
    }

    // Decoder-owned names can be as large as the source file. Only copy short names into the
    // bounded selector; dimensions and item position remain available for every entry.
    if not info.name.isEmpty() and info.name.count <= 64
    {
        result += Format.toString(" · %", info.name)
    }

    result += layerStateText(info)
    return result
}

// What the worker decodes for the picture viewer, handed to the view in one move.
struct ViewerContent
{
    image:       Image
    overview:    Image
    regional:    ImageReader
    movie:       Movie
    drawing:     Svg.Drawing     // Vector document, for a format that has no pixels of its own.
    facts:       ViewerFacts
    information: MediaInfoData
}

// A decoded preview that the GUI can show while the final image is still loading.
struct EarlyPictureReadyEvent
{
    using base: Event
    image:      Image
}

impl IEvent for EarlyPictureReadyEvent {}

// What a reading of a color adds when a profile or code points of the file led to it.
private const ConvertedColorsMark = " sRGB"

// The limits of one picture. A decoded picture costs what its pixels take, so a share of the memory
// that is free now bounds it, and a panorama opens wherever it fits.
private func pictureOptions(speculative = false)->DecodeOptions
{
    if speculative
    {
        return {maxFrames: 1, maxInputBytes: 4 * 1024 * 1024, maxPixels: 4 * 1024 * 1024,
                maxDecodedBytes: 16 * 1024 * 1024, maxRetainedBytes: 20 * 1024 * 1024,
                useDisplayColors: true, useExrDisplayWindow: true, useDisplayRange: true}
    }

    let memory = Swag.availablePhysicalMemory()
    let budget = memory.valid ? Math.clamp(memory.bytes / 2, 512 * 1024 * 1024_u64, 4 * 1024 * 1024 * 1024_u64) : 512 * 1024 * 1024_u64
    return {maxPixels: budget, maxDecodedBytes: budget, maxInputBytes: budget, maxRetainedBytes: 2 * budget,
            useDisplayColors: true, useExrDisplayWindow: true, useDisplayRange: true}
}

// The limits of a picture read by regions. Only the mapping follows the size of the file: every
// region that is decoded has the size of a part of the screen.
private func regionalOptions()->DecodeOptions =>
{maxPixels: 0, maxDecodedBytes: 0, maxInputBytes: 0, maxRetainedBytes: 0, useDisplayColors: true}

private func readRegionalThumbnail(fileName: string, index: u32, width, height: f32)->Image fail
{
    let reader = try ImageReader.map(fileName, regionalOptions())
    if not reader.canReadRegion(index)
    {
        return {}
    }

    let frame = ref reader.info.frames[index]
    let fit   = Math.min(width / frame.width, height / frame.height)
    if fit > 0.25 or Swag.isCancelled()
    {
        return {}
    }

    // Keep at least two samples per final pixel for the thumbnail filter.
    let step = cast(s32, Math.min(0.5 / fit, 1 << 20))
    return try reader.readRegion(index, 0, 0, frame.width, frame.height, step)
}

// Decodes only one indexed image on a worker and bounds the largest temporary pixel buffer.
private func loadItemThumbnail(fileName: string, index: u32)->Image fail
{
    if Swag.isCancelled()
    {
        return Image{}
    }

    var result: Image
    if isRegionalExtension(Path.lowercaseExtension(fileName))
    {
        result = catch readRegionalThumbnail(fileName, index, ImageThumbnailWidth, ImageThumbnailHeight) orelse Image{}
    }

    if not result.isValid()
    {
        var reader = try ImageReader.load(fileName, {maxPixels: 4 * 1024 * 1024,
                                                     maxDecodedBytes: 16 * 1024 * 1024,
                                                     maxInputBytes: 128 * 1024 * 1024,
                                                     useDisplayColors: true,
                                                     useExrDisplayWindow: true,
                                                     useDisplayRange: true})
        if Swag.isCancelled()
        {
            return Image{}
        }

        result = try reader.read(index)
        result.orient(Exif.orientationOf(result.metadata.toSlice()))
    }

    if result.width > ImageThumbnailWidth or result.height > ImageThumbnailHeight
    {
        result.fitInside(ImageThumbnailWidth, ImageThumbnailHeight, .Bilinear)
    }

    return result
}

// Decodes a picture standing upright, as the EXIF orientation a camera recorded asks, or
// rasterizes a vector document at the size it declares, bounded so a poster-sized view box cannot
// ask for an unbounded bitmap.
//
// The viewer itself shows the drawing as vectors, so this is for the callers that genuinely
// need pixels — a thumbnail, an export, a comparison against a decoded picture.
func loadViewerImage(fileName: string)->Image fail
{
    if Raw.matchesFileName(fileName)
    {
        var preview = try Raw.loadPreview(fileName, {useDisplayColors: true})
        preview.image.orient(preview.orientation, keepWorkingBuffer: false)
        return #move preview.image
    }

    if not isVectorExtension(Path.lowercaseExtension(fileName))
    {
        var file   = try File.MappedFile.open(fileName)
        let region = try file.mapAll()
        var image  = try Image.decode(fileName, region.bytes(), {useDisplayColors: true, useExrDisplayWindow: true, useDisplayRange: true})
        image.orient(Exif.orientationOf(image.metadata.toSlice()))
        return image
    }

    let drawing = try loadViewerDrawing(fileName, {preferScanFills: true})
    let size    = drawing.naturalSize()
    let largest = Math.max(size.x, size.y)
    let scale   = largest > SvgRasterLimit ? SvgRasterLimit / largest : 1
    let width   = cast(s32, Math.max(Math.round(size.x * scale), 1))
    let height  = cast(s32, Math.max(Math.round(size.y * scale), 1))
    return drawing.rasterize(width, height, 1)
}

private func loadHeifPreview(fileName: string, preferredSide: u32, options = DecodeOptions{useDisplayColors: true})->Image fail
{
    var preview: Image
    catch { preview = try Video.Heif.loadThumbnail(fileName, options, preferredSide) }
    {
        preview = try Video.Heif.loadReducedPreview(fileName, preferredSide, options)
    }

    return #move preview
}

// Reads a picture above the usual pixel limit at a fraction of its size.
private func loadHugeThumbnail(fileName: string, side: u32)->Image fail
{
    const Limit = 1024 * 1024 * 1024_u64
    var reader = try ImageReader.map(fileName, {maxFrames: 1, maxPixels: Limit, maxDecodedBytes: Limit, maxRetainedBytes: Limit,
                                                useDisplayColors: true})
    var preview = try reader.readPreview(0, cast(s32, Math.min(side, 4096)) * 2)
    preview.image.orient(Exif.orientationOf(preview.image.metadata.toSlice()))
    return #move preview.image
}

// Produces a thumbnail whose longest side is at most `maxSide`.
//
// A drawing is rasterized straight at that size: filling its pixels is the whole cost, and
// filling them at the drawing's own size only to shrink the result costs ten times as much for a
// softer picture than sampling twice per axis at the size that is kept.
func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    let extension = Path.lowercaseExtension(fileName)
    if not isVectorExtension(extension)
    {
        let side = Math.max(maxSide, 1_u32)
        var image: Image
        if Raw.matchesFileName(fileName)
        {
            // A camera's 160-pixel thumbnail can fill an Explorer tile of up to 320 pixels.
            let preferredSide = side / 2 + side % 2
            var preview       = try Raw.loadPreview(fileName, {useDisplayColors: true}, preferredSide: preferredSide, rasterSide: side)
            image = #move preview.image
            image.orient(preview.orientation, keepWorkingBuffer: false)
        }
        else if Video.Heif.matchesFileName(fileName)
        {
            catch { image = try loadHeifPreview(fileName, side) }
            {
                image = try loadViewerImage(fileName)
            }
        }
        else if Jp2.matchesFileName(fileName)
        {
            catch { image = try Jp2.loadPreview(fileName, Math.min(side, Swag.U32.Max / 2) * 2, {useDisplayColors: true}) }
            {
                image = try loadViewerImage(fileName)
            }
        }
        else
        {
            if isRegionalExtension(extension)
            {
                image = catch readRegionalThumbnail(fileName, 0, cast(f32, side), cast(f32, side)) orelse Image{}
            }

            if not image.isValid()
            {
                var failure: Swag.Error
                catch { image = try loadViewerImage(fileName) } into failure
                if not failure.isEmpty()
                {
                    image = try loadHugeThumbnail(fileName, side)
                }
            }
        }

        let largest = Math.max(image.width, image.height)
        if largest > side
        {
            let scale = cast(f32, side) / cast(f32, largest)
            image.resize(Math.max(1, cast(s32, Math.round(cast(f32, image.width) * scale))),
                         Math.max(1, cast(s32, Math.round(cast(f32, image.height) * scale))),
                         .CatmullRom)
        }

        return image
    }

    let drawing = try loadViewerDrawing(fileName, {preferScanFills: true})
    let size    = drawing.naturalSize()
    let largest = Math.max(size.x, size.y, 1)
    let scale   = Math.min(cast(f32, maxSide) / largest, 1)
    let width   = cast(s32, Math.max(Math.round(size.x * scale), 1))
    let height  = cast(s32, Math.max(Math.round(size.y * scale), 1))
    return drawing.rasterize(width, height, 2)
}

// Parses the vector document of an SVG file, or converts a Windows metafile to one.
func loadViewerDrawing(fileName: string, options: Svg.ParseOptions = {})->Svg.Drawing fail
{
    var file   = try File.MappedFile.open(fileName)
    let region = try file.mapAll()
    let bytes  = region.bytes()
    if Latin1.compare(Path.extension(fileName) orelse "", ".svgz", ignoreCase: true) == 0
    {
        var gzip: Compress.Gzip
        let text = try gzip.decompress(bytes, maxOutputSize: SvgzSourceLimit)
        return try Svg.Drawing.parse(cast(string, text.toSlice()), options)
    }

    if Metafile.isMetafile(bytes)
    {
        let picture = Package.convertMetafile(bytes)
        if picture.empty
        {
            fail Errors.InvalidFormatError{"metafile draws nothing"}
        }

        return try Svg.Drawing.parse(picture.svg.toString(), options)
    }

    return try Svg.Drawing.parse(cast(string, bytes), options)
}

// Finds a separate, inexpensive first picture before a large RAW preview is ready.
func loadEarlyRawPreview(fileName: string)->Image fail
{
    let full = try Raw.loadPreview(fileName, {decodePixels: false, decodeMetadata: false})
    let area = cast(u64, full.image.width) * cast(u64, full.image.height)
    if full.format == .Developed or area < 4_000_000 or Swag.isCancelled()
    {
        return {}
    }

    let options = DecodeOptions{decodeMetadata: false, useDisplayColors: true, maxPixels: Math.min(3_000_000_u64, area / 4)}
    var preview: Raw.Preview
    catch { preview = try Raw.loadPreview(fileName, options, preferredSide: 640) }
    {
        catch { preview = try Raw.loadPreview(fileName, options, preferredSide: 1) }
        {
            preview = try Raw.loadPreview(fileName, options, rasterSide: 640)
        }
    }

    preview.image.orient(preview.orientation, keepWorkingBuffer: false)
    return #move preview.image
}

private func loadRegionalPicture(fileName: string, size: Math.Point, content: *ViewerContent) fail
{
    if size.x <= 0 or size.y <= 0
    {
        return
    }

    var options = regionalOptions()
    options.maxFrames = 1
    var reader = try ImageReader.map(fileName, options)
    if not reader.canReadRegion(0)
    {
        return
    }

    let frame = ref reader.info.frames[0]
    let fit   = Math.min(size.x / frame.width, size.y / frame.height)
    if fit > 0.5 or Swag.isCancelled()
    {
        return
    }

    let step = Math.max(2, cast(s32, Math.min(1 / fit, 1 << 20)))
    content.overview = try reader.readRegion(0, 0, 0, frame.width, frame.height, step)
    content.regional = #move reader
}

// Associates an unrecognized name with the canonical extension of the detected raster format.
private func pictureExtension(fileName: string)->String
{
    let extension = Path.lowercaseExtension(fileName)
    if isVectorExtension(extension) or Image.canLoad(fileName)
    {
        return extension
    }

    var stream = catch File.openReadLive(fileName) { return extension }
    var head: [Viewer.ProbeHeadSize] u8
    let size   = catch stream.read(head) { return extension }
    var format = ImageFormat{"", ""}
    if Image.tryDetectFormat(head[until size], ref format)
    {
        let end = Math.min(Utf8.indexOf(format.extensions, ";"), format.extensions.count)
        return String.from(format.extensions[until end])
    }

    return extension
}

func decodeNeighbor(fileName: string)->ViewerContent fail
{
    return try loadViewerContentWithProgress(fileName, {}, speculative: true)
}

private func loadViewerContentWithProgress(fileName: string, progress: Raw.SensorPreviewProgress, overviewSize: Math.Point = {}, speculative = false)->ViewerContent fail
{
    var result: #returntype
    let extension = pictureExtension(fileName)
    result.information.add(.Image, group: true)
    result.information.add(.Format, String.toUpper(extension.toString()[Math.min(extension.count, 1) to]))
    if isVectorExtension(extension)
    {
        var options: Svg.ParseOptions
        options.preferScanFills = true
        result.drawing = try loadViewerDrawing(fileName, options)
        if overviewSize.x > 0 and overviewSize.y > 0 and not Swag.isCancelled()
        {
            // Persist only the fit overview. ImageView owns the zoom-dependent tiles.
            let fit       = Math.min(overviewSize.x / result.drawing.width, overviewSize.y / result.drawing.height, 1)
            let width     = Math.max(cast(s32, Math.round(result.drawing.width * fit)), 1)
            let height    = Math.max(cast(s32, Math.round(result.drawing.height * fit)), 1)
            let cachePath = catch ViewerDisplayCache.key(fileName, "image", extension.toString(), Format.toString("fit-%×%", width, height), SvgDisplayRenderer) orelse ""
            result.overview = ViewerDisplayCache.read(cachePath)
            if not result.overview.isValid()
            {
                let scale = Math.min(cast(f32, width) / result.drawing.width, cast(f32, height) / result.drawing.height)
                result.overview = result.drawing.rasterizeRegion(0, 0, width, height, scale)
                if cachePath.count and not Swag.isCancelled()
                {
                    catch ViewerDisplayCache.write(cachePath, ref result.overview, fileName)
                }
            }
        }

        result.facts.width  = formatViewBoxExtent(result.drawing.width)
        result.facts.height = formatViewBoxExtent(result.drawing.height)
        result.facts.vector = true
        result.information.add(.Dimensions, Format.toString("% × %", formatViewBoxExtent(result.drawing.width), formatViewBoxExtent(result.drawing.height)))
    }
    else
    {
        let formatName = Format.toString("image%", extension)
        let raw        = Raw.matchesFileName(formatName)
        let heif       = Video.Heif.matchesFileName(formatName)
        let still      = heif or Jpg.matchesFileName(formatName) or Jp2.matchesFileName(formatName)
        var originalMetadata: Array!{ImageMetadata}

        if isRegionalExtension(extension)
        {
            catch loadRegionalPicture(fileName, overviewSize, ref result)
        }

        if result.regional.isOpen()
        {
            let frame = ref result.regional.info.frames[0]
            let depth = frame.pixelFormat.bitsPerPixel()
            result.facts.width  = Format.toString("%", frame.width)
            result.facts.height = Format.toString("%", frame.height)
            result.facts.bits   = depth
            result.facts.frames = 1
            result.information.add(.Dimensions, Format.toString("% × % px", frame.width, frame.height))
            result.information.add(.PixelFormat, Reflection.enumName(PixelFormat, ref frame.pixelFormat, fullyQualified: false))
            result.information.add(.Depth, Format.toString("%", depth))
            result.information.addImageMetadata(result.overview.metadata.toSlice(), false)
            result.facts.converted = result.overview.hasDisplayColors()
            return result
        }

        // RAW previews and still images decode straight into the picture the view will own.
        if raw
        {
            var preview = try Raw.loadPreviewWithProgress(fileName, progress, {useDisplayColors: true})
            result.image = #move preview.image
            result.image.orient(preview.orientation, keepWorkingBuffer: false)
            if preview.format == .Developed
            {
                result.information.add(.SensorPreview, mediaInfoStrings().halfResolution)
            }
            else
            {
                var encoding = "JPEG"
                if preview.format == .TiffRgb
                {
                    encoding = "TIFF RGB"
                }
                else if preview.format == .Kodak
                {
                    encoding = "Kodak DCR"
                }

                result.information.add(.EmbeddedPreview, Format.toString("% · %", encoding, Format.byteSize(preview.encodedBytes)))
            }

            result.information.add(.SourceOrientation, Format.toString("%", preview.orientation))
        }
        else if still
        {
            var decodeError: Swag.Error
            catch
            {
                var file   = try File.MappedFile.open(fileName)
                let region = try file.mapAll()
                result.image = try Image.decode(fileName, region.bytes(), pictureOptions(speculative))
            } into decodeError
            if not decodeError.isEmpty()
            {
                if not heif or not (decodeError.value() is UnsupportedFormatError)
                {
                    try decodeError.raise()
                }

                catch { result.image = try Video.Heif.loadThumbnail(fileName, {useDisplayColors: true}) }
                {
                    try decodeError.raise()
                }

                result.information.add(.EmbeddedPreview, "HEIF")
            }

            let orientation = Exif.orientationOf(result.image.metadata.toSlice())
            if orientation != 1
            {
                // The information sheet shows the encoded orientation, even after the pixels
                // are upright and their own orientation tag has been reset.
                originalMetadata = result.image.metadata
                result.image.orient(orientation)
            }
        }
        else
        {
            try result.movie.load(fileName, pictureOptions(speculative))
            try result.movie.prepareCache()
            if result.movie.frameCount == 1
            {
                originalMetadata = result.movie.frame.metadata
                result.image     = #move result.movie.frame
                result.image.orient(Exif.orientationOf(result.image.metadata.toSlice()))
            }
        }

        let frameCount = Math.max(1, result.movie.frameCount)
        let animated   = frameCount > 1
        let shown      = animated ? ref result.movie.frame : ref result.image
        result.facts.width  = Format.toString("%", shown.width)
        result.facts.height = Format.toString("%", shown.height)
        result.facts.bits   = shown.bitsPerPixel
        result.facts.frames = frameCount

        result.facts.converted = shown.hasDisplayColors()

        // Adding information can move what 'result' holds: read the frame first.
        let dimensions  = Format.toString("% × % px", shown.width, shown.height)
        let pixelFormat = Reflection.enumName(PixelFormat, ref shown.pixelFormat, fullyQualified: false)
        let depth       = Format.toString("%", shown.bitsPerPixel)
        var transparency: String
        if not animated and shown.pixelFormat.hasAlpha()
        {
            transparency = transparencyText(shown)
        }

        result.information.add(.Dimensions, dimensions)
        result.information.add(.PixelFormat, pixelFormat)
        result.information.add(.Depth, depth)
        if animated
        {
            result.information.add(.Frames, Format.toString("%", frameCount))
        }

        if transparency.count
        {
            result.information.add(.Transparency, transparency)
        }

        var metadata = result.movie.frame.metadata.toSlice()
        if raw or still or not animated
        {
            metadata = originalMetadata.isEmpty() ? result.image.metadata.toSlice() : originalMetadata.toSlice()
        }

        var black, white: f32
        if frameCount == 1 and readDisplayRange(metadata, ref black, ref white)
        {
            result.information.addText(mediaInfoStrings().displayRange, Format.toString("% – %", black, white))
        }

        result.information.addImageMetadata(metadata, extension == ".png" or extension == ".apng")
        if result.movie.frameCount == 1
        {
            result.movie.clear()
        }

        if result.image.isValid() and not Swag.isCancelled()
        {
            let width  = result.image.width
            let height = result.image.height
            let fit    = Math.min(overviewSize.x / width, overviewSize.y / height)
            let area   = cast(f64, width) * height

            // A whole upload is cheaper when the source already fits in the viewport's memory budget.
            if fit > 0 and fit < 1 and area > 2 * cast(f64, overviewSize.x) * overviewSize.y
            {
                result.overview = result.image.resized(Math.max(1, cast(s32, Math.round(width * fit))),
                                                       Math.max(1, cast(s32, Math.round(height * fit))),
                                                       .Bilinear)
            }
        }
    }

    return result
}

// Says how much of a picture its alpha channel hides: none of it, or the share of pixels it makes
// wholly transparent and the share it lets show through. Read from 8-bit alpha only; empty for
// other formats.
func transparencyText(image: *const Image)->String
{
    var step = 4_u64
    switch image.pixelFormat
    {
    case .RGBA8, .BGRA8: step = 4
    case .GrayAlpha8:    step = 2
    default: return {}
    }

    let offset = step - 1

    var transparent, partial: u64
    let bytes = image.pixels.toSlice()
    var at    = offset
    while at < bytes.count
    {
        let alpha = bytes[at]
        if alpha == 0
        {
            transparent += 1
        }
        else if alpha != 255
        {
            partial += 1
        }

        at += step
    }

    if not transparent and not partial
    {
        return String.from(texts().ui_Opaque)
    }

    let total = Math.max(cast(u64, image.width) * cast(u64, image.height), 1)
    var result: String
    if transparent
    {
        result = Format.toString(texts().ui_Transparent, shareText(transparent, total))
    }

    if partial
    {
        if not result.isEmpty()
        {
            result += " · "
        }

        result += Format.toString(texts().ui_Translucent, shareText(partial, total))
    }

    return result
}

// Writes `count` out of `total` as a whole percentage, or `<1%` for a share too small to round.
func shareText(count, total: u64)->String
{
    let percent = count * 100 / total
    if not percent
    {
        return String.from("<1%")
    }

    var result = Format.toString("%", percent)
    result += "%"
    return result
}

// Writes one view-box extent the way the document authored it: a whole number stays whole.
private func formatViewBoxExtent(value: f32)->String
{
    if value == Math.round(value)
    {
        return Format.toString("%", cast(s64, value))
    }

    return Format.toString("%", value)
}

// Keeps decoded facts independent of the language active while the worker was running.
struct ViewerFacts
{
    width, height: String
    bits:          u32
    frames:        s32
    vector:        bool
    converted:     bool     // The view shows sRGB values that differ from the samples of the file.
}

private impl ViewerFacts
{
    mtd const text()->String
    {
        if .vector
        {
            return Format.toString(texts().ui_DetailsVector, .width, .height)
        }

        if .frames > 1
        {
            return Format.toString(texts().ui_DetailsMovie, .width, .height, frameCountText(.frames))
        }

        return Format.toString(texts().ui_DetailsStill, .width, .height, .bits)
    }
}

// The picture viewer: a still or animated image, its frame and zoom controls, the transform menu,
// and the media information panel.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd
    details:   String
    facts:     ViewerFacts

    frameSteps: Viewer.PageSteps

    late
    {
        actions:         *Wnd
        info:            *Wnd
        previousButton:  *IconButton
        nextButton:      *IconButton
        histogramPanel:  *HistogramPanel
        imageView:       *ImageView
        zoomLabel:       *IconButton
        probeLabel:      *Label
        optionsButton:   *IconButton
        transformButton: *IconButton
        playModeButton:  *Viewer.PlaybackButton
        playButton:      *IconButton
        timeline:        *Slider
        itemSelector:    *ComboBox
        frameLabel:      *IconButton
    }

    analysis:                    PictureAnalysis
    embedded:                    bool     // Whether another document hosts the picture, which leaves no room for its panel.
    retired:                     bool     // Whether the view is closing and starts no more work.
    services:                    Viewer.HostServices
    information:                 MediaInfoData
    regionalTransparencyPending: bool
    lastCompletedLoops:          u32      // Playback cycles observed by the latest frame refresh.
    handedOff:                   bool     // The host was told the animation has run its cycle, and answered that it moves on.
    load:                        Viewer.BackgroundLoad!{ViewerContent}
    prepared:                    ViewerContent
    loadPhase:                   u32      // Updated atomically by the opening worker.
    waitingForPicture:           bool     // A new picture has not replaced the one retained while loading.
    failure:                     Viewer.FailureDiagnostic
    shownItem:                   String                   // What the summary last said of the item in view.
    selectorStart:               s32                      // First movie index represented by the bounded item selector.
    thumbnailPixels:             Image                    // Fixed 128-cell RGBA8 atlas (384 KiB CPU and GPU).
    thumbnailList:               ImageList                // GPU atlas borrowed by selector and popup icons.
    thumbnailReady:              Array!{bool}             // Decoded cells in the current selector window.
    thumbnailFailed:             Array!{bool}             // Failed cells are not retried until the window changes.
    thumbnailRequested:          Array!{bool}             // Requested cells in this window, for bounded scheduling and verification.
    thumbnailPopup:              maybe *PopupListCtrl     // Borrowed popup while its selector is open.
    thumbnailGeneration:         u32                      // Invalidates work from an old selector window or file.
    thumbnailRequestLocalIndex:  u32                      // Selector position receiving the in-flight result.
    thumbnailRequestGeneration:  u32                      // Window generation captured when work was submitted.
    thumbnailTask:               Swag.Task!{Image}        // At most one visible-first decode at a time.
    probed:                      Math.Point               // Pixel of the stored picture the pointer last read.
    hasProbe:                    bool                     // Whether the pointer has read a pixel of the picture shown.
    probeShown:                  bool                     // Whether the probe slot shows a reading, or fades towards one.
    probeWidth:                  s32                      // Widest content the pointer reads, in its own pixels; zero before any.
    probeHeight:                 s32                      // Tallest content the pointer reads, in its own pixels.
}

impl Panel
{
    mtd describeInformation(sheet: *InfoSheet)
    {
        if .regionalTransparencyPending
        {
            .regionalTransparencyPending = false
            let image = catch .imageView.readPicture() orelse Image{}
            if image.isValid()
            {
                .information.add(.Transparency, transparencyText(ref image))
            }
        }

        .information.describe(sheet)
    }

    // Returns the scale the picture is painted at, in percent, as the zoom readout shows it.
    mtd zoomPercent()->u32 => cast(u32, Math.round(.imageView.effectiveZoom() * 100))

    mtd picturePanTarget(direction: Math.Point)->Math.Point
    {
        let offset   = .imageView.panOffset
        let viewport = .imageView.paddedClientRect()
        let content  = .imageView.contentRect()
        if content.isEmpty()
        {
            return offset
        }

        let rangeX = Math.abs(viewport.width - content.width) * 0.5
        let rangeY = Math.abs(viewport.height - content.height) * 0.5
        return {Math.clamp(offset.x + viewport.width * 0.125 * direction.x, -rangeX, rangeX),
                Math.clamp(offset.y + viewport.height * 0.125 * direction.y, -rangeY, rangeY)}
    }

    mtd panPicture(direction: Math.Point) => .imageView.setPanOffset(.picturePanTarget(direction))

    // Keeps the zoom readout numeric and reports orientation at the transform menu.
    mtd refreshZoom()
    {
        .zoomLabel.setText(Viewer.zoomText(.zoomPercent()))
        .transformButton.setIconColor(.imageView.rotationQuarterTurns != 0 or .imageView.isMirrored ? .themeColors().arc : .themeColors().softText)
        .transformButton.toolTip = texts().ui_TipTransform
        if .imageView.rotationQuarterTurns or .imageView.isMirrored
        {
            let angle = .imageView.rotationQuarterTurns * 90
            .transformButton.toolTip = Format.toString("% · %°", texts().ui_TipTransform, angle)
            if .imageView.isMirrored
            {
                .transformButton.toolTip = Format.toString("% · %", .transformButton.toolTip, texts().word_Mirrored)
            }
        }

        .services.chromeChanged(me)
    }

    // Returns what the image set says of the item in view when the items stand apart — an icon
    // size, a page, a layer or a texture level — rather than following one another in time: its
    // size, then its place in a texture and its name. Empty for a single image or an animation.
    mtd itemText()->String
    {
        var result: String
        let movie = ref .imageView.movie
        if movie.frameCount <= 1
        {
            return result
        }

        let info = movie.frameInfo()
        if not info
        {
            return result
        }

        // A paused animation says how long its frame stays on screen; a playing one says nothing,
        // the frames passing too quickly to be read.
        if info.kind == .Animation
        {
            if movie.isPaused
            {
                result = Format.toString(texts().ui_FrameDelay, cast(u32, Math.round(movie.currentFrameDuration() * 1000)))
            }

            return result
        }

        result = Format.toString("% × % px", info.width, info.height)
        if info.kind == .Texture
        {
            if info.level
            {
                result += Format.toString(" · %", Format.toString(texts().ui_ItemLevel, info.level))
            }

            if info.layer
            {
                result += Format.toString(" · %", Format.toString(texts().ui_ItemLayer, info.layer))
            }

            if info.face
            {
                result += Format.toString(" · %", Format.toString(texts().ui_ItemFace, info.face))
            }
        }

        if info.kind == .Mask
        {
            result += Format.toString(" · %", Format.toString(texts().ui_ItemMask, info.layer))
        }
        else if info.kind == .Channel
        {
            result += Format.toString(" · %", channelText(info))
        }

        if not info.name.isEmpty()
        {
            result += Format.toString(" · %", info.name)
        }

        result += layerStateText(info)
        return result
    }

    // Independent pages report the dimensions of the displayed image. An animated frame can add its delay.
    mtd shownDetails()->String
    {
        let item   = .itemText()
        var result = String.from(.details)
        if not item.isEmpty()
        {
            result = .imageView.movie.isAnimated() ? Format.toString("% · %", .details, item) : item
        }

        // An isolated channel looks like a gray picture, so the summary names it.
        if .analysis.rendition != .Composite
        {
            result += Format.toString(" · %", renditionName(.analysis.rendition))
        }

        return result
    }

    // Updates the frame controls of an animation, and ends the cycle the first time the movie
    // completes a loop. Over a set of independent images, the summary follows the item in view.
    mtd refreshFrame()
    {
        let movie = ref .imageView.movie
        if movie.frameCount <= 1
        {
            return
        }

        let item = .itemText()
        if item != .shownItem
        {
            .shownItem = item
            .services.showDetails(me, .shownDetails())
        }

        if movie.isAnimated()
        {
            .timeline.setValueWithoutGesture(cast(f32, movie.frameIndex))
        }

        .frameSteps.unit = movie.isAnimated() ? .Frame : .Page
        .frameSteps.setPageRange(cast(u64, movie.frameIndex), cast(u64, movie.frameCount))
        .refreshItemSelector()
        .frameSteps.previousButton.enable(movie.frameIndex > 0)
        .frameSteps.nextButton.enable(movie.frameIndex + 1 < movie.frameCount)
        .playButton.setIcon(.theme().icon(movie.isPaused ? .Play : .Pause, themeActionIconSize(.themeMetrics())))

        // The movie records elapsed cycles independently of frame seeks and encoded loop limits.
        let completed = movie.completedLoopCount()
        let finished  = completed != 0 and .lastCompletedLoops == 0
        .lastCompletedLoops = completed
        if finished
        {
            .finishCycle()
        }
    }

    // Fills a bounded window of metadata-only choices around the current independent image.
    mtd populateItemSelector(start: s32)
    {
        let movie = ref .imageView.movie
        if movie.isAnimated() or movie.frameCount <= 1
        {
            return
        }

        let lastStart = Math.max(movie.frameCount - ImageItemSelectorLimit, 0)
        .selectorStart = Math.clamp(start, 0, lastStart)
        if .thumbnailPopup
        {
            .itemSelector.closePopup()
        }

        .resetThumbnailWindow()
        let end = Math.min(.selectorStart + ImageItemSelectorLimit, movie.frameCount)
        .itemSelector.clear()
        for index in range(.selectorStart, end)
        {
            let info  = movie.frameInfo(index)
            let label = info ? imageItemDescription(info, index, movie.frameCount) : Viewer.pageText(cast(u64, index), cast(u64, movie.frameCount))
            .itemSelector.addItem(label)
        }

        .refreshItemSelector()
    }

    // Synchronizes the selected description with the shown image, recentering only when it leaves
    // the fixed-size window used for very large image sets.
    mtd refreshItemSelector()
    {
        let movie = ref .imageView.movie
        if movie.isAnimated() or movie.frameCount <= 1
        {
            return
        }

        let end = .selectorStart + cast(s32, .itemSelector.items.count)
        if movie.frameIndex < .selectorStart or movie.frameIndex >= end
        {
            .populateItemSelector(.itemSelectorStart(movie.frameIndex, movie.frameCount))
            return
        }

        .itemSelector.setSelectedIndex(cast(u32, movie.frameIndex - .selectorStart), notify: false)
    }

    mtd itemSelectorStart(frameIndex, frameCount: s32)->s32
    {
        let lastStart = Math.max(frameCount - ImageItemSelectorLimit, 0)
        return Math.clamp(frameIndex - ImageItemSelectorLimit / 2, 0, lastStart)
    }

    mtd resetThumbnailWindow()
        where ends .thumbnailFailed
        where ends .thumbnailReady
        where ends .thumbnailRequested
    {
        .thumbnailGeneration += 1
        if .thumbnailTask.isPending()
        {
            .thumbnailTask.cancel()
        }

        .thumbnailReady.resize(ImageItemSelectorLimit)
        .thumbnailFailed.resize(ImageItemSelectorLimit)
        .thumbnailRequested.resize(ImageItemSelectorLimit)
        for index in ImageItemSelectorLimit
        {
            .thumbnailReady[index]     = false
            .thumbnailFailed[index]    = false
            .thumbnailRequested[index] = false
        }

        if .thumbnailPixels.isValid()
        {
            .thumbnailPixels.fill(Color{r: 0, g: 0, b: 0, a: 0})
            discard .app().renderer.updateTexture(.thumbnailList.texture, .thumbnailPixels.pixels.toSlice())
        }
    }

    mtd ensureThumbnailAtlas()
    {
        if .thumbnailList.isValid()
        {
            return
        }

        .thumbnailPixels = Image.create(ImageThumbnailWidth * 8, ImageThumbnailHeight * 16, .RGBA8)
        .thumbnailPixels.fill(Color{r: 0, g: 0, b: 0, a: 0})
        let texture = .app().renderer.addImage(ref .thumbnailPixels)
        .thumbnailList = ImageList.create(texture, ImageThumbnailWidth, ImageThumbnailHeight, ImageItemSelectorLimit)
    }

    mtd updateVisibleThumbnails(popup: *PopupListCtrl)
    {
        if .imageView.movie.isAnimated() or .imageView.movie.frameCount <= 1
        {
            return
        }

        .ensureThumbnailAtlas()
        let visible = popup.visibleItemRange()
        if visible.end > .itemSelector.items.count
        {
            return
        }

        for localIndex in visible.first until visible.end
        {
            if .thumbnailReady[localIndex]
            {
                let icon = Icon.from(ref .thumbnailList, cast(s32, localIndex), ImageThumbnailWidth, ImageThumbnailHeight)
                popup.setItemIcon(localIndex, icon)
            }
        }

        .scheduleVisibleThumbnail(visible.first, visible.end)
    }

    mtd scheduleVisibleThumbnail(first, end: u32)
    {
        if .thumbnailTask.isPending() or first >= end
        {
            return
        }

        let selected = .itemSelector.selectedIndex
        if selected >= first and
           selected < end and
           not .thumbnailReady[selected] and
           not .thumbnailFailed[selected]
        {
            .submitThumbnail(selected)
            return
        }

        for localIndex in first until end
        {
            if not .thumbnailReady[localIndex] and not .thumbnailFailed[localIndex]
            {
                .submitThumbnail(localIndex)
                return
            }
        }
    }

    mtd submitThumbnail(localIndex: u32)
    {
        let movieIndex = cast(u32, .selectorStart) + localIndex
        .thumbnailRequestLocalIndex     = localIndex
        .thumbnailRequestGeneration     = .thumbnailGeneration
        .thumbnailRequested[localIndex] = true
        .thumbnailTask.submit(func|view = me, movieIndex|()->Image fail => try loadItemThumbnail(view.load.fileName.toString(), movieIndex),
                              me.taskNotifier(ref .thumbnailTask),
                              .Background)
    }

    mtd installThumbnail(image: *Image, localIndex: u32)->bool
    {
        if not image.isValid() or localIndex >= ImageItemSelectorLimit
        {
            return false
        }

        let cellX   = cast(s32, localIndex % 8) * ImageThumbnailWidth
        let cellY   = cast(s32, localIndex / 8) * ImageThumbnailHeight
        let offsetX = Math.max((ImageThumbnailWidth - image.width) / 2, 0)
        let offsetY = Math.max((ImageThumbnailHeight - image.height) / 2, 0)
        for y in 0 until image.height
        {
            for x in 0 until image.width
            {
                let color = image.pixelColor(x, y)
                let dstY  = .thumbnailPixels.height - (cellY + offsetY + y) - 1
                let dst   = cast([*] u8, .thumbnailPixels.pixels.storage()) + cast(u64, dstY * .thumbnailPixels.rowStride + (cellX + offsetX + x) * 4)
                dst[0] = color.r
                dst[1] = color.g
                dst[2] = color.b
                dst[3] = color.a
            }
        }

        return .app().renderer.updateTexture(.thumbnailList.texture, .thumbnailPixels.pixels.toSlice())
    }

    // Keeps the completed cycle's last frame until the host explicitly requests another cycle.
    mtd finishCycle()
    {
        if .handedOff or not .services.reportFinished
        {
            return
        }

        switch #complete .services.finished(me)
        {
        case .Stop:
            break

        case .Replay:
            .imageView.setFrameIndex(0)
            .imageView.setPaused(false)
            .refreshFrame()

        case .Next:
            .handedOff = true
        }
    }

    mtd showPlayback()
    {
        let animated = .imageView.movie.isAnimated()
        let width    = imageSetCommandWidth(.themeMetrics(), animated)
        .actions.preferredSize.x = width
        .actions.resize(width, themeActionButtonSize(.themeMetrics()))
        .fitCommandBar()
        if animated
        {
            .timeline.setBounds(0, cast(f32, .imageView.movie.frameCount) - 1, 1)
        }
        else
        {
            .populateItemSelector(0)
        }

        .refreshFrame()
        .services.chromeChanged(me)
    }

    // Spend the available width on the operation that belongs to the picture: file, page or frame.
    mtd fitCommandBar()
    {
        let width     = .actions.position.width
        let movie     = ref .imageView.movie
        let paged     = movie.frameCount > 1
        let animated  = paged and movie.isAnimated()
        let metrics   = .themeMetrics()
        let action    = themeActionButtonSize(metrics)
        let compact   = width < (paged ? imageSetCommandWidth(metrics, animated) : commandWidth(metrics))
        let room      = width - (compact ? .optionsButton.position.width : 0)
        let stepWidth = animated ? Viewer.pageControlWidth(metrics) + 3 * action : 2 * action
        let steps     = room >= stepWidth
        let counter   = paged and steps and room >= Viewer.pageControlWidth(metrics)
        .optionsButton.show(compact)
        .transformButton.show(not compact)
        .playModeButton.show(not compact)
        .previousButton.show(not paged and steps)
        .nextButton.show(not paged and steps)
        .frameSteps.previousButton.show(paged and steps)
        .frameSteps.nextButton.show(paged and steps)
        .frameLabel.show(counter)
        .playButton.show(animated and room >= action)
        Viewer.spaceIconRow(.actions)
        let free = room - (steps ? 2 * action : 0) - (counter ? Viewer.PageReadoutWidth : 0) -
                   (animated ? action + .playButton.margin.x : 0) - 12
        .timeline.resize(compact ? Math.clamp(free, 0, 128) : 128, .timeline.position.height, computeLayout: false)
        .timeline.show(animated and (not compact or free >= action))
        .itemSelector.resize(compact ? Math.clamp(free, 0, ImageItemSelectorWidth) : ImageItemSelectorWidth,
                             .itemSelector.position.height,
                             computeLayout: false)
        let selectItem = paged and not animated and (not compact or free >= 3 * action)
        if .thumbnailPopup and not selectItem
        {
            .itemSelector.closePopup()
        }

        .itemSelector.show(selectItem)
    }

    mtd showCompactOptions()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.optionsButton,
                                            func|view = me|(page)
                                            {
                                                let strings = texts()
                                                let movie   = ref view.imageView.movie
                                                if movie.frameCount > 1
                                                {
                                                    let index = movie.frameIndex
                                                    if movie.isAnimated() and not view.playButton.isLocallyVisible()
                                                    {
                                                        page.addAction(movie.isPaused ? appStrings().cmd_Play : appStrings().cmd_Pause,
                                                                       func|view|() { view.sendCommandEvent("scope.image.playPause") },
                                                                       icon: view.theme().icon(movie.isPaused ? .Play : .Pause, themeRowIconSize(view.themeMetrics())))
                                                    }

                                                    page.addStepper(movie.isAnimated() ? strings.ui_Frame : strings.ui_Image,
                                                                    Viewer.pageText(cast(u64, index), cast(u64, movie.frameCount)),
                                                                    func|view|(step) { view.frameSteps.turn(step) },
                                                                    index > 0,
                                                                    index + 1 < movie.frameCount)
                                                }

                                                if not view.previousButton.isLocallyVisible() and movie.frameCount <= 1
                                                {
                                                    page.addAction(strings.ui_TipPrevious, func|view|() { view.sendCommandEvent("scope.image.tipPrevious") }, disabled: not view.previousButton.isEnabled(), closesSheet: true)
                                                    page.addAction(strings.ui_TipNext, func|view|() { view.sendCommandEvent("scope.image.tipNext") }, disabled: not view.nextButton.isEnabled(), closesSheet: true)
                                                }

                                                page.addAction(strings.ui_TipTransform,
                                                               func|view|() { view.sendCommandEvent("scope.image.transform") },
                                                               closesSheet: true,
                                                               icon: view.theme().icon(.Redo, themeRowIconSize(view.themeMetrics())))
                                                view.services.playback.addOptionRows(page, view, showSlideDuration: true)
                                            },
                                            owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    mtd navigate(delta: s32) => .services.navigate(me, delta)

    mtd toggleAnimation()
    {
        .imageView.setPaused(not .imageView.movie.isPaused)
        .refreshFrame()
    }

    mtd rotateClockwise()
    {
        .imageView.rotateClockwise()
    }

    mtd rotateCounterClockwise()
    {
        .imageView.rotateCounterClockwise()
    }

    mtd mirrorHorizontally()
    {
        .imageView.mirrorHorizontally()
    }

    mtd mirrorVertically()
    {
        .imageView.mirrorVertically()
    }

    mtd resetTransform()
    {
        .imageView.resetTransform()
    }

    mtd createTransformMenu()->*MenuCtrl
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addItems(PictureCommands.Transforms[0 until 2])
        menu.addSeparator()
        menu.addItems(PictureCommands.Transforms[2 until 4])
        menu.addSeparator()
        menu.addItem(PictureCommands.Reset)
        if .imageView.hasPicture()
        {
            menu.addSeparator()
            menu.addItem(PictureCommands.Copy)
        }

        menu.updateState()
        return menu
    }

    // Returns the color of the pixel the pointer last read, as `#RRGGBB`, or `#RRGGBBAA` when it is
    // not opaque; empty when no pixel of the bitmap shown has been read.
    mtd probedColorText()->String
    {
        var result: #returntype
        if not .hasProbe
        {
            return result
        }

        let pixel = .imageView.pictureColor(cast(s32, .probed.x), cast(s32, .probed.y))
        if not pixel.found
        {
            return result
        }

        let color = pixel.color
        result = Format.toString("#%{X02}%{X02}%{X02}", color.r, color.g, color.b)
        if color.a != 255
        {
            result += Format.toString("%{X02}", color.a)
        }

        return result
    }

    // Puts the color of the pixel the pointer last read on the clipboard, as the lens names it.
    mtd copyProbedColor()
    {
        let color = .probedColorText()
        if color.count
        {
            Clipboard.setString(color)
        }
    }

    // Puts the picture on the clipboard as decoded and stood upright, without the view's own
    // rotation or zoom.
    mtd copyPicture()
    {
        let picture = .imageView.picture()
        if picture
        {
            Clipboard.addImage(deref picture)
            return
        }

        if .imageView.hasPicture()
        {
            let image = catch .imageView.readPicture() orelse Image{}
            if image.isValid()
            {
                Clipboard.addImage(image)
            }
        }
    }

    // Gives the lens the neighbouring pictures, the orientation, the zoom, the animation and the
    // play mode of the picture.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries keeps me
        where entries.invoke keeps me
        where entries.resolved.target keeps me
        where ends any Lens.Results.sections
        where ends any Lens.Section.entries
    {
        let texts = texts()
        let lens  = appStrings()
        entries.add(lens.cmd_Options, .Options, func|view = me|() { view.showCompactOptions() }, bindId: "scope.image.options")
        entries.add(texts.ui_TipPrevious, .ChevronLeft, func|view = me|() { view.navigate(-1) }, disabled: not .previousButton.isEnabled(), defaultKey: {modifiers: .None, key: .Left}, bindId: "scope.image.tipPrevious")
        entries.add(texts.ui_TipNext, .ChevronRight, func|view = me|() { view.navigate(1) }, disabled: not .nextButton.isEnabled(), defaultKey: {modifiers: .None, key: .Right}, bindId: "scope.image.tipNext")
        entries.add(texts.ui_TipTransform, .Redo, func|view = me|() { view.showTransformMenu() }, bindId: "scope.image.transform")
        for id in PictureCommands.Transforms
        {
            entries.addCommand(id, me)
        }

        let color = .probedColorText()
        if color.count
        {
            entries.add(Format.toString(texts.ui_CopyColor, color, Format.toString(texts.ui_ProbePixel, cast(s32, .probed.x), cast(s32, .probed.y))), .Copy, func|view = me|() { view.copyProbedColor() }, defaultKey: {modifiers: Input.KeyModifiers.Control | .Shift, key: .C}, bindId: "scope.image.copyColor")
        }

        // The picture zooms by factors, far past the shared bounds, so only actual size, the 100 %
        // of the readout, is the shared row; it reads as chosen while the picture shows at it.
        // The steps read as unavailable at the picture view's own limits.
        entries.addCommand(PictureCommands.Fit, me)
        for id in PictureCommands.ZoomPresets
        {
            entries.addCommand(id, me)
        }

        entries.add(lens.cmd_ZoomIn, .ZoomIn, func|view = me|() { view.imageView.zoomIn() }, disabled: not .imageView.canZoomIn(), defaultKey: {modifiers: .Control, key: .OemPlus}, bindId: "scope.image.zoomIn")
        entries.add(lens.cmd_ZoomOut, .ZoomOut, func|view = me|() { view.imageView.zoomOut() }, disabled: not .imageView.canZoomOut(), defaultKey: {modifiers: .Control, key: .OemMinus}, bindId: "scope.image.zoomOut")
        entries.addZoom(.Reset, .zoomPercent(), func|view = me|() { view.imageView.actualSize() })
        .describePanActions(entries)
        .describeProbe(entries)
        .describeInspection(entries)
        if .imageView.movie.frameCount > 1
        {
            // An animation steps by frames, an image set by pages.
            let info      = .imageView.movie.frameInfo()
            let animation = info and info.kind == .Animation
            .frameSteps.addPageJump(entries)
            .frameSteps.addPageTurn(entries, -1, animation ? lens.cmd_PreviousFrame : lens.ui_PreviousPage, {.Control, .PageUp})
            .frameSteps.addPageTurn(entries, 1, animation ? lens.cmd_NextFrame : lens.ui_NextPage, {.Control, .PageDown})
        }

        entries.add(lens.cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, bindId: "scope.image.zoomMenu")
        if .imageView.movie.isAnimated()
        {
            entries.add(.imageView.movie.isPaused ? lens.cmd_Play : lens.cmd_Pause,
                        .imageView.movie.isPaused ? .Play : .Pause,
                        func|view = me|() { view.toggleAnimation() },
                        defaultKey: {modifiers: .None, key: .Space},
                        bindId: "scope.image.playPause")
        }

        entries.add(lens.cmd_PlayMode,
                    .RepeatAll,
                    func|view = me|()
                    {
                        view.playModeButton.showOptions(view.optionsButton.isLocallyVisible() ? view.optionsButton : null)
                    },
                    bindId: "scope.image.playMode")
    }

    mtd showTransformMenu()
    {
        let menu   = .createTransformMenu()
        let anchor = .optionsButton.isLocallyVisible() ? .optionsButton : .transformButton
        discard menu.doModal(anchor, autoDestroy: true)
    }

    // Offers the zoom presets and the fit, with the level in use and the fit checked, as the lens
    // checks them. A picture can be far larger than the window, so the levels reach down to 25 %
    // rather than staying around 100 % as a document's do.
    mtd showZoomMenu()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addItems(PictureCommands.ZoomPresets)
        menu.addItem(PictureCommands.SetZoom)
        menu.addSeparator()
        menu.addItem(PictureCommands.Fit)
        menu.addItems(PictureCommands.Fits)
        menu.addSeparator()
        menu.addItems(PictureCommands.Scaling)
        discard menu.doModal(.zoomLabel, autoDestroy: true)
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = (Utf8.startsWith(evt.id, "scope.image.") or evt.id == "scope.viewer.zoomReset") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .previousButton.toolTip            = texts().ui_TipPrevious
            .nextButton.toolTip                = texts().ui_TipNext
            .frameSteps.previousButton.toolTip = appStrings().ui_PreviousPage
            .frameSteps.nextButton.toolTip     = appStrings().ui_NextPage
            .transformButton.toolTip           = texts().ui_TipTransform
            .playButton.toolTip                = texts().ui_TipPlay
            .optionsButton.toolTip             = appStrings().ui_Options
            .zoomLabel.toolTip                 = texts().ui_ZoomMenu
            .histogramPanel.retranslate()
            .refreshZoom()
            if not .facts.width.isEmpty()
            {
                .details = .facts.text()
                .fitProbeSlot()
                .services.showDetails(me, .shownDetails())
            }
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task == ref .thumbnailTask
        {
            .thumbnailTask.waitSubmission(evt.submission)
            if evt.submission != .thumbnailTask.currentSubmission() or not .thumbnailTask.isDone()
            {
                return
            }

            var thumbnailErrorOutcome: Swag.Error
            var thumbnail: Image
            catch { thumbnail = try .thumbnailTask.take() } into thumbnailErrorOutcome
            let thumbnailError = thumbnailErrorOutcome.value()
            let localIndex     = .thumbnailRequestLocalIndex
            if .thumbnailRequestGeneration == .thumbnailGeneration and localIndex < .thumbnailReady.count
            {
                if thumbnailError == null and .installThumbnail(ref thumbnail, localIndex)
                {
                    .thumbnailReady[localIndex] = true
                }
                else
                {
                    .thumbnailFailed[localIndex] = true
                }
            }

            if .thumbnailPopup
            {
                .updateVisibleThumbnails(.thumbnailPopup)
            }

            return
        }

        if .claimAnalysis(evt)
        {
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var content: ViewerContent
        .failure = .load.finishDiagnostic(ref content)
        .waitingForPicture = false
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
            return
        }

        // The picture is about to change under the count that reads it.
        .drainAnalysis()
        .measureProbeExtent(ref content)
        .regionalTransparencyPending = content.regional.isOpen() and content.regional.info.frames[0].pixelFormat.hasAlpha()
        if content.movie.isValid()
        {
            if .services.reportFinished
            {
                content.movie.loops = false
            }

            if not .imageView.exchangeMovie(ref content.movie)
            {
                .services.failed(me, "renderer cannot allocate the movie texture")
                return
            }

            if .imageView.movie.frameCount > 1
            {
                .showPlayback()
            }
        }
        else if content.drawing.width > 0 and content.drawing.height > 0
        {
            .imageView.setDrawing(#move content.drawing, #move content.overview)
        }
        else if content.regional.isOpen()
        {
            if not .imageView.takeImageReader(ref content.regional, 0, ref content.overview)
            {
                discard .imageView.takeImageReader(ref content.regional, 0)
            }
        }
        else
        {
            let previous = .imageView.picture()
            if previous
            {
                let oldSide = Math.max(previous.width, previous.height)
                let newSide = Math.max(content.image.width, content.image.height)
                .imageView.takeReplacementImage(ref content.image, cast(f32, newSide) / cast(f32, oldSide), ref content.overview)
            }
            else
            {
                .imageView.takeImage(ref content.image, ref content.overview)
            }
        }

        .facts       = #move content.facts
        .details     = .facts.text()
        .information = #move content.information
        .refreshZoom()
        .applyLayout()
        .fitProbeSlot()
        .services.showDetails(me, .shownDetails())
        .services.loadingChanged(me)
        .pictureReplaced()

        // A still picture has no end of its own; the host's slideshow gives it one.
        let still = not .imageView.movie.isValid() or .imageView.movie.frameCount <= 1
        if still
        {
            .services.shown(me)
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Left where evt.modifiers == .None:
            if .services.navigateFile
            {
                .sendCommandEvent("scope.image.tipPrevious")
            }
            else
            {
                evt.accepted = false
            }

        case .Right where evt.modifiers == .None:
            if .services.navigateFile
            {
                .sendCommandEvent("scope.image.tipNext")
            }
            else
            {
                evt.accepted = false
            }

        case .Left where evt.modifiers == .Control:
            .sendCommandEvent("scope.image.probeLeft")

        case .Right where evt.modifiers == .Control:
            .sendCommandEvent("scope.image.probeRight")

        case .Up where evt.modifiers == .Control:
            .sendCommandEvent("scope.image.probeUp")

        case .Down where evt.modifiers == .Control:
            .sendCommandEvent("scope.image.probeDown")

        case .Left where evt.modifiers == .Shift:
            .sendCommandEvent("scope.image.panLeft")

        case .Right where evt.modifiers == .Shift:
            .sendCommandEvent("scope.image.panRight")

        case .Up where evt.modifiers == .Shift:
            .sendCommandEvent("scope.image.panUp")

        case .Down where evt.modifiers == .Shift:
            .sendCommandEvent("scope.image.panDown")

        case .Add, .OemPlus where evt.modifiers == .Control:
            .sendCommandEvent("scope.image.zoomIn")

        case .Subtract, .OemMinus where evt.modifiers == .Control:
            .sendCommandEvent("scope.image.zoomOut")

        case .D0 where evt.modifiers == .Control:
            .sendCommandEvent("scope.viewer.zoomReset")

        case .F where evt.modifiers == .None:
            .sendCommandEvent(PictureCommands.Fit)

        case .R where evt.modifiers == .None:
            .sendCommandEvent(PictureCommands.RotateRight)

        case .R where evt.modifiers == .Shift:
            .sendCommandEvent(PictureCommands.RotateLeft)

        case .R where evt.modifiers == .Control:
            .sendCommandEvent(PictureCommands.Reset)

        case .C where evt.modifiers == .Control:
            .sendCommandEvent(PictureCommands.Copy)

        case .H where evt.modifiers == .None:
            .sendCommandEvent(PictureCommands.MirrorHorizontal)

        case .H where evt.modifiers == .Shift:
            .sendCommandEvent(PictureCommands.Histogram)

        case .W where evt.modifiers == .None:
            .sendCommandEvent(PictureCommands.FitWidth)

        case .V where evt.modifiers == .None:
            .sendCommandEvent(PictureCommands.MirrorVertical)

        case .C where evt.modifiers == (Input.KeyModifiers.Control | .Shift):
            .sendCommandEvent("scope.image.copyColor")

        case .C where evt.modifiers == (Input.KeyModifiers.Alt | .Shift):
            .sendCommandEvent(PictureCommands.CopyProbe)

        case .Space where .imageView.movie.isAnimated() and .imageView.movie.frameCount > 1:
            .sendCommandEvent("scope.image.playPause")

        default:
            evt.accepted = false
        }
    }
}

private impl Panel
{
    mtd setLoadPhase(phase: Viewer.LoadingPhase)
    {
        Atomic.set(ref .loadPhase, cast(u32, phase))
    }

    mtd loadingProgress()->Viewer.LoadingProgress
    {
        switch Atomic.get(ref .loadPhase)
        {
        case cast(u32, Viewer.LoadingPhase.ReadingImagePreview): return {phase: .ReadingImagePreview}
        case cast(u32, Viewer.LoadingPhase.DecodingImage):       return {phase: .DecodingImage}
        default: return {}
        }
    }

    mtd startContentLoad(fileName: string)
    {
        .waitingForPicture = true
        .setLoadPhase(.Opening)
        let client  = .imageView.paddedClientRect()
        let density = .surface ? .surface.dpiScale : 1
        var size    = Math.Point{client.width * density, client.height * density}
        if (size.x <= 0 or size.y <= 0) and .surface
        {
            let surface = .surface.position
            size = {surface.width, surface.height}
        }

        let raw = Raw.matchesFileName(fileName)
        let jp2 = Jp2.matchesFileName(fileName)
        .load.fileName = fileName
        if not raw and not jp2 and not Video.Heif.matchesFileName(fileName)
        {
            .load.start(func|view = me, size|()->ViewerContent fail
            {
                view.setLoadPhase(.DecodingImage)
                return try loadViewerContentWithProgress(view.load.fileName, {}, size)
            },
                        me)
            return
        }

        let view = me
        let app  = .app()
        .hookOnEvent = func|view|(_, event)->bool
        {
            if event is EarlyPictureReadyEvent as ready
            {
                if view.load.isPending() and not view.load.retiring
                {
                    view.drainAnalysis()
                    view.probeWidth  = ready.image.width
                    view.probeHeight = ready.image.height
                    view.imageView.takeImage(ref ready.image)
                    view.waitingForPicture = false
                    view.pictureReplaced()
                    view.services.loadingChanged(view)
                }

                return true
            }

            return false
        }

        .load.start(func|view, app, raw, jp2, size|()->ViewerContent fail
        {
            let publish = func|view, app|(image: *Image, orientation: u32)
            {
                if Swag.isCancelled()
                {
                    return
                }

                image.orient(orientation, keepWorkingBuffer: false)
                let event = Event.create!{EarlyPictureReadyEvent}()
                event.target = ref view.wnd
                event.image  = #move deref image
                app.postEvent(event)
            }

            let name = view.load.fileName.toString()
            var image: Image
            view.setLoadPhase(.ReadingImagePreview)
            catch
            {
                if raw
                {
                    image = try loadEarlyRawPreview(name)
                }
                else if jp2
                {
                    image = try Jp2.loadPreview(name, 640, {decodeMetadata: false, useDisplayColors: true})
                }
                else
                {
                    image = try loadHeifPreview(name, 640, {decodeMetadata: false, useDisplayColors: true})
                }
            }
            {
                image = {}
            }

            if Swag.isCancelled()
            {
                return {}
            }

            if image.isValid()
            {
                publish(ref image, 1)
            }

            view.setLoadPhase(.DecodingImage)
            if raw
            {
                return try loadViewerContentWithProgress(name, {minFullPixels: 4_000_000, onReady: publish}, size)
            }

            return try loadViewerContentWithProgress(name, {}, size)
        },
                    me)
    }

    internal mtd retire()->bool
    {
        .itemSelector.closePopup()
        if .thumbnailTask.isPending()
        {
            .thumbnailTask.cancel()
            if not .thumbnailTask.isDone()
            {
                return false
            }
        }

        if .thumbnailTask.isDone()
        {
            discard catch .thumbnailTask.take()
        }

        if .thumbnailList.isValid()
        {
            .thumbnailList.release(.app().renderer)
        }

        // Both workers are asked to stop before either is waited for.
        let counted = .retireAnalysis()
        return .load.retire() and counted
    }

    // Builds the image panel: commands, information group and media details, frame and zoom
    // controls, and the image view. Loads the image in the background.
    func create(host: Viewer.Host)->*Panel
    {
        let services    = host.services()
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.image")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .services        = services
            .embedded        = host.isEmbedded()
        }

        if host.isEmbedded()
        {
            result.actions = Wnd.create!{Wnd}(result)
            result.actions.hide()
        }
        else
        {
            result.actions = host.createCommandGroup(commandWidth(result.themeMetrics()))
        }

        result.registerAction!{PictureCommands}()
        result.registerKeyShortcut(.Shift, .R, PictureCommands.RotateLeft)
        result.registerKeyShortcut(.None, .R, PictureCommands.RotateRight)
        result.registerKeyShortcut(.None, .H, PictureCommands.MirrorHorizontal)
        result.registerKeyShortcut(.None, .V, PictureCommands.MirrorVertical)
        result.registerKeyShortcut(.Control, .R, PictureCommands.Reset)
        result.registerKeyShortcut(.Control, .C, PictureCommands.Copy)
        result.registerKeyShortcut(.None, .F, PictureCommands.Fit)
        result.registerKeyShortcut(.None, .W, PictureCommands.FitWidth)
        result.registerKeyShortcut(.Shift, .H, PictureCommands.Histogram)

        result.info = host.createInfoGroup(InfoWidth)

        result.createCommandBar(services.playback)
        result.createFrameControls()
        result.createZoomControl()
        result.probeLabel = host.createYieldingReading("scope.image.probe")
        result.probeLabel.setPresentationOpacity(0)
        result.histogramPanel = HistogramPanel.create(result)
        result.createImageView()
        result.applySampling()
        result.actions.hookOnEvent = func|view = result|(_, evt)->bool
        {
            if evt is ResizeEvent
            {
                view.fitCommandBar()
            }

            return false
        }

        result.hookOnChildEvent = func|view = result, nested = host.isEmbedded()|(_, evt)->bool
        {
            if evt is KeyEvent as key
            {
                let direction = Viewer.pageKeyDirection(key)
                if direction and not nested and view.imageView.movie.frameCount > 1
                {
                    view.frameSteps.turn(direction)
                    return true
                }
            }

            return false
        }

        result.applyLayout()
        if takeNextPicture(host, ref result.prepared)
        {
            result.load.fileName     = host.fileName()
            result.waitingForPicture = true
            result.load.start(func|view = result|()->ViewerContent fail { return #move view.prepared }, result)
        }
        else
        {
            result.startContentLoad(host.fileName())
        }

        return result
    }

    // Creates the folder navigation, the transform menu, and the play-mode menu in the command group.
    mtd createCommandBar(playback: Viewer.PlaybackApi)
    {
        with .optionsButton = Viewer.createOptionsButton(.actions)
        {
            .dockStyle = .Right
            .hide()
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.image.options") }
        }

        with .previousButton = Viewer.createActionButton(.actions, .ChevronLeft)
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_TipPrevious
            .enable(me.services.navigateFile != null)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.image.tipPrevious") }
        }

        with .nextButton = Viewer.createActionButton(.actions, .ChevronRight)
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_TipNext
            .enable(me.services.navigateFile != null)
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.image.tipNext") }
        }

        with .transformButton = Viewer.createActionMenuButton(.actions, .Redo)
        {
            .dockStyle  = .Left
            .toolTip    = texts().ui_TipTransform
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.image.transform") }
        }

        with .playModeButton = Viewer.PlaybackButton.create(.actions, me, playback, showSlideDuration: true)
        {
            .dockStyle = .Left
        }
    }

    // Creates the transport of an animated picture, hidden until the picture turns out to have frames.
    mtd createFrameControls()
    {
        with .playButton = Viewer.createActionButton(.actions, .Pause)
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_TipPlay
            .hide()
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.image.playPause") }
        }

        with .timeline = Slider.create(.actions, {0, 0, 128, 36})
        {
            .dockStyle = .Left
            .margin    = {6, 1, 6, 1}
            .hide()
            .sigChanged += func|view = me|(slider) { view.imageView.setFrameIndex(cast(s32, Math.round(slider.value()))) }
        }

        with .itemSelector = ComboBox.create(.actions, {0, 0, ImageItemSelectorWidth, 36})
        {
            .dockStyle          = .Left
            .margin             = {6, 1, 6, 1}
            .maximumPopupHeight = 360
            .minimumPopupWidth  = ImageItemSelectorWidth
            .popupItemHeight    = 36
            .popupIconSize      = ImageThumbnailWidth
            .toolTip            = texts().ui_ItemSelector
            .hide()
            .sigPopupChanged += func|view = me|(_, popup, opened)
            {
                if opened
                {
                    view.thumbnailPopup = popup
                    popup.scrollWnd.sigScrollPositionChanged += func|view = view, popup = popup|(_, _, _)
                    {
                        if view.thumbnailPopup == popup
                        {
                            view.updateVisibleThumbnails(popup)
                        }
                    }

                    view.updateVisibleThumbnails(popup)
                }
                else
                {
                    view.thumbnailPopup      = null
                    view.thumbnailGeneration += 1
                    if view.thumbnailTask.isPending()
                    {
                        view.thumbnailTask.cancel()
                    }
                }
            }

            .sigChanged += func|view = me|(_, index)
            {
                view.imageView.setFrameIndex(view.selectorStart + cast(s32, index))
                view.refreshFrame()
            }
        }

        .frameSteps.bindCommands(me, "scope.image.previousPage", "scope.image.nextPage", "scope.image.goToPage")
        .frameLabel = .frameSteps.create(.actions, "scope.image.page", .Page, func|view = me|(dir) { view.turnPage(dir) }, func|view = me|(index) { view.imageView.setFrameIndex(cast(s32, index)) })
        discard .frameSteps.showSteps(false)

        .timeline.sendToBack()
        .itemSelector.sendToBack()
        .playButton.sendToBack()
        .frameSteps.nextButton.sendToBack()
        .frameLabel.sendToBack()
        .frameSteps.previousButton.sendToBack()
    }

    // Changes the existing image-set page or animation frame without wrapping at its ends.
    mtd turnPage(direction: s32)
    {
        let movie = ref .imageView.movie
        if movie.frameCount > 1
        {
            .imageView.setFrameIndex(Math.clamp(movie.frameIndex + direction, 0, movie.frameCount - 1))
        }
    }

    // Creates the zoom menu button in the information group.
    mtd createZoomControl()
    {
        .zoomLabel = Viewer.createZoomButton(.info, "scope.image.zoom", texts().ui_ZoomMenu)
        .zoomLabel.sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.image.zoomMenu") }
    }

    // Reports whether the colors read from the view were converted to sRGB. The items of a set can differ.
    mtd const showsConvertedColors()->bool =>
        .imageView.movie.frameCount > 1 ? .imageView.movie.frame.hasDisplayColors() : .facts.converted

    // Returns the reading of the content under `local`, a point of the picture view: the pixel
    // and, for a bitmap, its displayed color and opacity; or an empty string beside the picture.
    // A color that is not the one the file stores names the space it was converted to.
    mtd probeText(local: Math.Point)->String
    {
        var result: String
        let pixel = .imageView.pixelAt(local)
        if not pixel.inside
        {
            return result
        }

        return .pixelReading(pixel.x, pixel.y)
    }

    // Reads the pixel at (`x`, `y`) and makes it the probed one.
    mtd pixelReading(x, y: s32)->String
    {
        var result = Format.toString(texts().ui_ProbePixel, x, y)
        .probed    = {cast(f32, x), cast(f32, y)}
        .hasProbe  = true
        let sample = .imageView.pictureColor(x, y)
        if sample.found
        {
            let color = sample.color
            result += Format.toString(" · #%{X02}%{X02}%{X02}", color.r, color.g, color.b)
            if .showsConvertedColors()
            {
                result += ConvertedColorsMark
            }

            if color.a != 255
            {
                result += Format.toString(" · %", Format.toString(texts().ui_ProbeAlpha, shareText(color.a, 255)))
            }
        }

        return result
    }

    // Returns the widest reading the pointer can give over the content shown: its last pixel and,
    // for a bitmap, a color and, when it has alpha, an opacity. The line is set in a fixed-width
    // face, so the longest reading is also the widest.
    mtd widestProbeText()->String
    {
        var result = Format.toString(texts().ui_ProbePixel, Math.max(.probeWidth - 1, 0), Math.max(.probeHeight - 1, 0))
        if .imageView.hasPicture()
        {
            result += " · #000000"
            if .showsConvertedColors()
            {
                result += ConvertedColorsMark
            }

            if .imageView.pictureHasAlpha()
            {
                result += Format.toString(" · %", Format.toString(texts().ui_ProbeAlpha, "99%"))
            }
        }

        return result
    }

    // Reserves the probe slot for the content shown, as wide as its widest reading: the slot keeps
    // that width whether the pointer is over the picture or not, so the summary and the zoom never
    // move under the reader's eye. A reading of the content shown before is dropped at once: it no
    // longer describes what is under the pointer.
    mtd fitProbeSlot()
    {
        .probeShown = false
        .fadeProbe(0, 0)

        var width: f32
        if .probeWidth > 0 and .probeHeight > 0
        {
            .probeLabel.setText(.widestProbeText())
            width = Math.ceil(.probeLabel.itf.measureContent({}).x)
            .probeLabel.setText("")
        }

        .probeLabel.preferredSize.x = width
        .probeLabel.position.width  = width
        if let parent = .probeLabel.parent
        {
            if parent is ViewerReadingLine as line
            {
                line.computeLayout()
            }
        }
    }

    // Records the extent of what `content` brings, its largest item when it is a set, in the units
    // the pointer reads it in.
    mtd measureProbeExtent(content: *const ViewerContent)
    {
        .probeWidth  = content.image.width
        .probeHeight = content.image.height
        if content.movie.isValid()
        {
            .probeWidth  = Math.max(.probeWidth, content.movie.frame.width)
            .probeHeight = Math.max(.probeHeight, content.movie.frame.height)
            for index in content.movie.frameCount
            {
                let info = content.movie.frameInfo(cast(s32, index))
                if info
                {
                    .probeWidth  = Math.max(.probeWidth, info.width)
                    .probeHeight = Math.max(.probeHeight, info.height)
                }
            }
        }
        else if content.drawing.width > 0 and content.drawing.height > 0
        {
            .probeWidth  = cast(s32, Math.max(Math.round(content.drawing.width), 1))
            .probeHeight = cast(s32, Math.max(Math.round(content.drawing.height), 1))
        }
        else if content.regional.isOpen()
        {
            let frame = ref content.regional.info.frames[0]
            .probeWidth  = frame.width
            .probeHeight = frame.height
        }
    }

    // Shows the reading of the point under the pointer in its slot, or lets the slot fall silent.
    //
    // The pointer sends many moves over one pixel: only the words change while a reading shows,
    // and the slot fades in once as the pointer reaches the picture and out once as it leaves.
    mtd showProbe(local: Math.Point)
    {
        .showProbeReading(.probeText(local))
    }

    // Writes a reading in the probe slot, or lets the slot fall silent when it is empty.
    mtd showProbeReading(probe: string)
    {
        if probe.count == 0
        {
            .hideProbe()
            return
        }

        .probeLabel.setText(probe)
        if .probeShown
        {
            return
        }

        .probeShown = true
        .fadeProbe(1, .themeMetrics().motion_QuickSeconds)
    }

    // Lets the probe slot fall silent; it keeps its width, and its words fade out.
    mtd hideProbe()
    {
        if not .probeShown
        {
            return
        }

        .probeShown = false
        .fadeProbe(0, .themeMetrics().motion_LeaveSeconds)
    }

    // Fades the words of the probe slot towards `opacity`, at once when motion is reduced.
    mtd fadeProbe(opacity: f32, seconds: f32)
    {
        let label = .probeLabel
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(seconds)
        options.easing   = .EaseOut
        discard .app().animator.animateF32(label, AnimationChannel.from("Scope.Image.Probe.Opacity"), label.presentationOpacity, opacity, func(wnd, value)
        {
            wnd.setPresentationOpacity(value)
        }, options, func|label, opacity|(result)
        {
            // A reading that has faded out says nothing more. The slot can outlive this view.
            if result == .Completed and opacity == 0 and not label.isPendingDestroy
            {
                label.setText("")
            }
        })
    }

    // Creates the picture view and keeps the zoom readout and the frame transport in step with it.
    // The pointer over the picture reads the pixel it stands on into the probe slot.
    mtd createImageView()
    {
        with .imageView = ImageView.create(me)
        {
            .hookOnEvent = func|view = me|(imageView, evt)->bool
            {
                if evt is MouseEvent as mouse
                {
                    if mouse.kind == .Move
                    {
                        view.showProbe(imageView.surfaceToLocal(mouse.surfacePos))
                    }
                    else if mouse.kind == .Leave
                    {
                        view.hideProbe()
                    }
                }

                return false
            }

            .dockStyle = .Center
            .sigZoomChanged += func|view = me|(_)
            {
                view.refreshZoom()
                view.followViewport()
            }

            .sigPanChanged += func|view = me|(_)
            {
                view.followViewport()
            }

            .sigFrameChanged += func|view = me|(_)
            {
                view.refreshFrame()
                view.requestAnalysis()
            }

            .sigDecodeFailed += func|view = me|(imageView)
            {
                view.services.failed(view, imageView.movie.failureReason)
            }
        }
    }
}

// Creates the integrated image view.
func createViewer(host: Viewer.Host)
{
    registerMediaInfoStrings(ref host.application().resources)
    let view = Panel.create(host)
    host.attachView(view)
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setCommandSource(func|view|(catalog, label) fail { try view.registerViewCommands(catalog, label) })

    var lifecycle = Viewer.loadLifecycle(view)
    lifecycle.needsLoadingOverlay = func|view|()->bool => view.load.isPending() and view.waitingForPicture
    lifecycle.readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.loadingProgress()
    host.setLifecycle(lifecycle)
}
