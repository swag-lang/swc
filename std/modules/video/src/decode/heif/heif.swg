//! Format: HEIF/HEIC still pictures containing HEVC, AV1, JPEG, JPEG 2000, or uncompressed samples.
//! Supported: HEVC 4:2:0, 4:2:2, and 4:4:4 stills through 12 bits, grids, overlays, identity-derived items, thumbnails, and clean apertures.
//! Item rotations and mirrors follow the order declared in the file.
//! Supported: Monochrome and GBR HEVC and AV1 stills and their alpha auxiliary images.
//! Supported: PQ and HLG pictures, as linear light.
//! Supported: The first displayable HEVC image when the container holds a picture track without a primary item.
//! Role: Decodes an HEIF primary image through the native HEVC and AV1 decoders and the Pixel registry.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

const DecoderFormat = ImageFormat{"HEIF - High Efficiency Image File Format", ".heic;.heif;.hif;.hej2k;.heics;.heifs"}

// Reports whether `fileName` has a registered HEIF still-image extension, ignoring case.
public func matchesFileName(fileName: string)->bool => DecoderFormat.matches(fileName)

// Registers the native decoder of HEIF still pictures with [[Pixel.Image]].
//
// Reads supported HEVC and AV1 4:2:0, monochrome, 4:2:2 and 4:4:4 stills and grids as upright RGB8 pixels.
// Monochrome AV1 items return Gray8, or Gray16 above eight bits.
// JPEG and JPEG 2000 items use the native Pixel decoders. An alpha auxiliary image produces RGBA8
// and preserves the container's alpha mode.
// Pictures with a PQ or HLG transfer function become linear sRGB light in `RGBF16`, `RGBAF16` or `GrayF16`,
// where one is a diffuse white of [[Pixel.HdrDiffuseWhite]]. They are not tone mapped. Overlays of them are refused.
// Identity-derived images apply their source transformations first. The decoder applies
// clean apertures, rotations, and mirrors in item property order. A fractional aperture selects whole
// pixels: its size and top edge round to the nearest pixel, and its left edge rounds down.
// Grid tiles apply their own transformations before they are placed. Chroma is interpolated across
// tiles, except when a tile is turned, uses another codec than HEVC and AV1, or cuts a chroma sample.
// A picture without ICC profile whose code points name other colors than sRGB has them in a `cICP` metadata
// record: one byte for its primaries, transfer and matrix, and one for its full range.
// Call during startup, before using the shared image registry from worker threads. Registration
// is idempotent. File extensions include `.heic`, `.heif`, `.hif`, `.hej2k`, `.heics`, and `.heifs`.
public func registerImageDecoder()
{
    Image.registerDecoder!{Decoder}()
}

// Loads an upright thumbnail stored in an HEIF still picture.
//
// A zero `preferredSide` selects the largest supported thumbnail. Otherwise, selects the
// smallest one whose longer side reaches `preferredSide` pixels and falls back to the largest.
// Selection uses pixel area. Thumbnails are decoded under the input and output
// limits in `options`. An unusable candidate is skipped when a different thumbnail can decode.
// Fails with `UnsupportedFormatError` when the container has no supported thumbnail and
// propagates file access or decoding errors when none of the available thumbnails can be read.
public func loadThumbnail(fileName: string, options: DecodeOptions = {}, preferredSide: u32 = 0)->Image fail
{
    return try loadMappedPreview(fileName, options, preferredSide, reduced: false)
}

// Reads a reduced native JPEG 2000 level of the HEIF primary picture.
//
// Chooses the first level whose longer side fits `preferredSide`, or the smallest level
// if none fits. Preserves declared mirrors and rotations. Clean apertures and separate
// alpha items require the full image decoder. Fails if no smaller level can be decoded.
public func loadReducedPreview(fileName: string, preferredSide: u32, options: DecodeOptions = {})->Image fail
{
    if not preferredSide
    {
        fail BadParameterError{"HEIF preview side must be positive"}
    }

    return try loadMappedPreview(fileName, options, preferredSide, reduced: true)
}

private func loadMappedPreview(fileName: string, options: DecodeOptions, preferredSide: u32, reduced: bool)->Image fail
{
    if not matchesFileName(fileName)
    {
        fail UnsupportedFormatError{"no matching HEIF thumbnail decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    if options.maxInputBytes and size > options.maxInputBytes
    {
        fail UnsupportedFormatError{"HEIF exceeds the encoded byte limit"}
    }

    let region    = try file.map(0, size)
    let container = try openContainer(region.bytes())
    var inner     = options
    inner.decodeMetadata   = options.decodeMetadata or options.useDisplayColors
    inner.useDisplayColors = false
    var preview = reduced ? (try container.decodeReducedPreview(preferredSide, inner)) :
                  (try container.decodeThumbnail(preferredSide, inner))
    if options.useDisplayColors and options.decodePixels
    {
        preview.convertToDisplayColors()
    }

    if not options.decodeMetadata
    {
        preview.metadata.clear()
    }

    return #move preview
}

private struct Decoder {}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        let container = try openContainer(bytes, allowSequence: true)
        if container.primary
        {
            return try container.decodeItem(container.primary, options)
        }

        return try decodeFirstSequenceImage(bytes, options)
    }
}

internal impl IImageSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => hasHeifBrand(bytes)
}

private func decodeFirstSequenceImage(bytes: [..] const u8, options: DecodeOptions)->Image fail
{
    try checkDecodeCancellation()
    var source  = ByteSource.openMemory(bytes)
    let decoder = Memory.new!{Mp4.Decoder}()
    defer Memory.delete(decoder)
    let reader: IDecoder = decoder
    let info = try reader.open(ref source)
    if decoder.video.kind != PictureKind.Hevc
    {
        fail UnsupportedFormatError{"HEIF image sequence requires an HEVC picture track"}
    }

    try checkGeometry(info.width, info.height, options, .RGB8)
    if not options.decodePixels
    {
        return Image.describe(info.width, info.height, .RGB8)
    }

    try reader.seekFrame(ref source, 0)
    decoder.video.hevc.limitDecodeToNextPicture()
    var picture: Image
    try reader.decodeFrame(ref source, ref picture)
    try checkGeometry(picture.width, picture.height, options, .RGB8)
    return #move picture
}

private struct ThumbnailCandidate
{
    item: u32
    area: u64
    reachesTarget: bool
}

impl Container
{
    mtd const decodeThumbnail(preferredSide: u32, options: DecodeOptions)->Image fail
    {
        var candidates: Array!{ThumbnailCandidate}
        for reference in .thumbnails where reference.target == .primary and reference.from != .primary
        {
            let resolved = catch .resolveImage(reference.from) { continue }
            let item     = resolved.source
            let isHevc   = item.kind == Hvc1Id or item.kind == Hev1Id
            if not isHevc and
               item.kind != Av1Id and
               item.kind != GridId and
               item.kind != OverlayId and
               item.kind != JpegId and
               item.kind != Jpeg2000Id and
               item.kind != UncompressedId
            {
                continue
            }

            let layout = resolved.outputLayout()
            if isHevc and not hasSupportedHevcConfiguration(resolved.sourceLayout.configuration)
            {
                continue
            }

            let size = layout.displaySize()
            catch checkGeometry(size.width, size.height, options) { continue }
            let area    = cast(u64, size.width) * cast(u64, size.height)
            let reaches = preferredSide != 0 and preferredSide <= Math.max(size.width, size.height)
            candidates.add(ThumbnailCandidate{reference.from, area, reaches})
        }

        candidates.sort(func||(a, b: ThumbnailCandidate)->s32
        {
            if a.reachesTarget != b.reachesTarget
            {
                return a.reachesTarget ? -1 : 1
            }

            return a.reachesTarget ? a.area <=> b.area : b.area <=> a.area
        })

        for candidate, index in candidates
        {
            if index + 1 == candidates.count
            {
                return try .decodeItem(candidate.item, options)
            }

            // A wrong geometry or unsupported bitstream in one candidate need not hide a
            // separately coded thumbnail. Keep the error if none of the candidates work.
            let image = catch .decodeItem(candidate.item, options) { continue }
            return #move image
        }

        fail UnsupportedFormatError{"HEIF contains no supported thumbnail"}
    }

    mtd const decodeItem(id: u32, options: DecodeOptions, traversal: maybe *OverlayTraversal = null, gridLayout: maybe *const Layout = null)->Image fail
    {
        try checkDecodeCancellation()
        var resolved = try .resolveImage(id)
        if gridLayout and gridLayout.hasColor
        {
            // The color of a grid replaces the color of its tiles.
            let output = resolved.transforms.count ? ref resolved.transforms[resolved.transforms.count - 1] : ref resolved.sourceLayout
            output.copyColor(gridLayout)
        }

        let item           = resolved.source
        let isJpeg         = item.kind == JpegId
        let isJpeg2000     = item.kind == Jpeg2000Id
        let isOverlay      = item.kind == OverlayId
        let isUncompressed = item.kind == UncompressedId
        if item.kind != GridId and
           item.kind != Hvc1Id and
           item.kind != Hev1Id and
           item.kind != Av1Id and
           not isJpeg and
           not isJpeg2000 and
           not isOverlay and
           not isUncompressed
        {
            fail UnsupportedFormatError{"HEIF image item uses an unsupported image codec"}
        }

        let source = ref resolved.sourceLayout
        var overlay: Overlay
        if isOverlay
        {
            overlay = #move try .readOverlay(item, source.width, source.height)
            if overlay.transparent and resolved.alpha.item
            {
                fail UnsupportedFormatError{"HEIF transparent overlay has a separate alpha auxiliary image"}
            }
        }

        let layout    = resolved.outputLayout()
        let size      = layout.displaySize()
        let signal    = try .colorSignal(ref resolved)
        let highRange = signal.isHighRange()
        source.inheritColor(layout, signal)
        if highRange and isOverlay
        {
            fail UnsupportedFormatError{"HEIF overlay uses an HDR transfer function"}
        }

        let hasIntrinsicAlpha = overlay.transparent or
                                source.uncompressed.channels == 4 or
                                source.uncompressed.channels == 2
        var alpha       = ResolvedImage{source: item}
        var alphaFormat = PixelFormat.Gray8
        var av1: Av1.Configuration
        if item.kind == Av1Id
        {
            av1 = try Av1.readConfigurationRecord(source.configuration)
        }

        if resolved.alpha.item
        {
            if hasIntrinsicAlpha
            {
                fail UnsupportedFormatError{"HEIF image already stores intrinsic alpha"}
            }

            alpha = try .resolveAlpha(resolved.alpha.item, resolved.alphaSize)
            if alpha.source.kind == UncompressedId
            {
                alphaFormat = alpha.sourceLayout.uncompressed.pixelFormat()
            }
        }

        var jpeg2000: Image
        if isJpeg2000
        {
            jpeg2000 = #move try .decodeJpeg2000(item, source, options, layout.icc.count != 0)
        }

        var sourceFormat = isUncompressed ? source.uncompressed.pixelFormat() :
                           isJpeg2000 ? jpeg2000.pixelFormat :
                           av1.monochrome ? (av1.bitDepth > 8 ? PixelFormat.Gray16 : PixelFormat.Gray8) :
                           hasIntrinsicAlpha ? PixelFormat.RGBA8 : PixelFormat.RGB8
        if highRange
        {
            if sourceFormat.hasAlpha() or sourceFormat.isFloat()
            {
                fail UnsupportedFormatError{"HEIF HDR image needs integer samples and a separate alpha image"}
            }

            sourceFormat = sourceFormat == .Gray8 or sourceFormat == .Gray16 ? .GrayF16 : .RGBF16
        }

        var pixelFormat = sourceFormat
        if resolved.alpha.item
        {
            switch sourceFormat
            {
            case .RGBF16, .GrayF16: pixelFormat = .RGBAF16
            case .RGB16, .Gray16:   pixelFormat = .RGBA16
            case .RGB8, .Gray8:     pixelFormat = alphaFormat == .Gray16 ? .RGBA16 : .RGBA8
            default: fail UnsupportedFormatError{"HEIF alpha auxiliary requires monochrome or RGB color samples"}
            }
        }

        if not options.decodePixels
        {
            try checkGeometry(size.width, size.height, options, pixelFormat)
            var result = Image.describe(size.width, size.height, pixelFormat, alphaMode: resolved.alpha.mode)
            result.setColorEncoding(highRange ? .Linear : .Unspecified)
            if options.decodeMetadata
            {
                if isJpeg2000
                {
                    result.metadata = #move jpeg2000.metadata
                }

                .writeMetadata(id, layout, signal, ref result)
            }

            return #move result
        }

        var format = sourceFormat
        try source.checkTransformGeometry(options, format)
        try source.checkAlphaGeometry(options, pixelFormat)
        if source.alpha.item
        {
            format = pixelFormat
        }

        for ref step in resolved.transforms
        {
            try step.checkTransformGeometry(options, format)
            try step.checkAlphaGeometry(options, pixelFormat)
            if step.alpha.item
            {
                format = pixelFormat
            }
        }

        var conversion: HdrColor
        if highRange
        {
            conversion = try signal.conversion()
        }

        var result: Image
        if isUncompressed
        {
            try checkGeometry(source.width, source.height, options, sourceFormat)
            result = #move try .decodeUncompressed(item, source, options.maxDecodedBytes)
        }
        else if isOverlay
        {
            result = #move try .decodeOverlay(ref overlay, resolved.sourceId, item, source.width, source.height, options, traversal)
        }
        else if isJpeg2000
        {
            result = #move jpeg2000
        }
        else if isJpeg
        {
            var storage: Array!{u8}
            let bytes = try .itemBytes(item, ref storage, source.jpegHeader)
            result = #move try Image.decode("embedded.jpg", bytes, options)
            if result.width != source.width or result.height != source.height
            {
                fail InvalidFormatError{"HEIF JPEG item does not match its spatial extents"}
            }

            result.convertTo(.RGB8)
            Exif.resetOrientation(ref result.metadata)
        }
        else if item.kind == GridId
        {
            let grid = try .resolveGrid(item, resolved.sourceId, source, options, opacity: false)
            var planes:     PlanarFrame
            var deep:       DeepPlanes
            var components: GridColor
            if not grid.composed
            {
                components = try .decodeGrid(ref grid, source, options, highRange ? null : ref planes, null, highRange ? ref deep : null)
            }

            if grid.composed
            {
                result = #move try .composeGrid(ref grid, item, source, options, sourceFormat)
            }
            else if highRange
            {
                deep.convert(ref result, sourceFormat, ref conversion, components.matrix, components.identityMatrix, components.studioRange)
            }
            else if components.monochrome
            {
                convertMonochromeToRgb!{u8}(ref result, planes.width, planes.height, planes.luma.storage(),
                                            planes.strideLuma, 0, planes.studioRange)
            }
            else
            {
                try convertColorToRgb(ref planes, ref result, components.identityMatrix)
            }
        }
        else
        {
            var decoder: ItemDecoder
            let frame = try decoder.decode(me, item, source, options)
            let color = decoder.color(layout, frame)
            result = #move try codedImage(frame, ref color, sourceFormat, highRange ? ref conversion : null)
        }

        if highRange and (isUncompressed or isJpeg or isJpeg2000)
        {
            conversion.convert(ref result)
        }

        source.transform(ref result)
        if source.alpha.item
        {
            try .attachAlpha(ref result, ref alpha, source.alpha.mode, alphaFormat, pixelFormat, options)
        }

        for ref step in resolved.transforms
        {
            step.transform(ref result)
            if step.alpha.item
            {
                try .attachAlpha(ref result, ref alpha, step.alpha.mode, alphaFormat, pixelFormat, options)
            }
        }

        if options.decodeMetadata
        {
            .writeMetadata(id, layout, signal, ref result)
        }

        return #move result
    }

    mtd const resolveAlpha(id: u32, size: struct {width, height: s32})->ResolvedImage fail
    {
        let mask = try .resolveImage(id)
        if mask.alpha.item
        {
            fail InvalidFormatError{"HEIF alpha auxiliary image has another alpha image"}
        }

        switch mask.source.kind
        {
        case Hvc1Id, Hev1Id, Av1Id, GridId:
            break

        case UncompressedId:
            if mask.sourceLayout.uncompressed.channels != 1
            {
                fail UnsupportedFormatError{"HEIF uncompressed alpha auxiliary requires one opacity plane"}
            }

        default:
            fail UnsupportedFormatError{"HEIF alpha auxiliary image requires HEVC, AV1 or uncompressed samples"}
        }

        let dimensions = mask.outputLayout().displaySize()
        if dimensions.width != size.width or dimensions.height != size.height
        {
            fail UnsupportedFormatError{"HEIF alpha and color require matching display dimensions"}
        }

        return #move mask
    }

    // Decodes the opacity samples of a resolved image and applies its transformations.
    mtd const decodeOpacity(alpha: *const ResolvedImage, alphaFormat: PixelFormat, options: DecodeOptions)->Image fail
    {
        let layout = ref alpha.sourceLayout
        try layout.checkTransformGeometry(options, alphaFormat)
        for ref step in alpha.transforms
        {
            try step.checkTransformGeometry(options, alphaFormat)
        }

        try checkDecodeCancellation()
        var mask: Image
        if alpha.source.kind == UncompressedId
        {
            try checkGeometry(layout.width, layout.height, options, alphaFormat)
            mask = #move try .decodeUncompressed(alpha.source, layout, options.maxDecodedBytes)
        }
        else
        {
            mask = Image.create(layout.width, layout.height, .Gray8)
            if alpha.source.kind == GridId
            {
                let grid = try .resolveGrid(alpha.source, alpha.sourceId, layout, options, opacity: true)
                if grid.composed
                {
                    mask = #move try .composeGrid(ref grid, alpha.source, layout, options, .Gray8, opacity: true)
                }
                else
                {
                    discard try .decodeGrid(ref grid, layout, options, null, ref mask, null)
                }
            }
            else
            {
                var decoder: ItemDecoder
                let frame = try decoder.decode(me, alpha.source, layout, options, opacity: true)
                frame.writeAlphaRegion(ref mask, 0, 0, 0, 0, mask.width, mask.height)
            }
        }

        layout.transform(ref mask)
        for ref step in alpha.transforms
        {
            step.transform(ref mask)
        }

        return #move mask
    }

    mtd const attachAlpha(image: *Image, alpha: *const ResolvedImage, mode: AlphaMode, alphaFormat, pixelFormat: PixelFormat, options: DecodeOptions) fail
    {
        var mask = #move try .decodeOpacity(alpha, alphaFormat, options)
        joinAlpha(image, ref mask, mode, pixelFormat)
    }

    // An identity has no coded data. Resolve its inputs before looking at any pixels, so the
    // geometry probe and the decoder share the same validation and transform order.
    mtd const resolveImage(id: u32, ancestor = 0_u32)->ResolvedImage fail
    {
        var links:   Array!{u32}
        var visited: HashTable!{u32, bool}
        var sourceId = id
        var item     = try .requireItem(sourceId)
        while item.kind == IdentityId
        {
            if visited.tryFind(sourceId)
            {
                fail InvalidFormatError{"HEIF identity image references form a cycle"}
            }

            if item.sources.count != 1 or item.extents.count
            {
                fail InvalidFormatError{"HEIF identity image must refer to exactly one source without coded data"}
            }

            discard visited.add(sourceId, true)
            links.add(sourceId)
            sourceId = item.sources[0]
            item     = try .requireItem(sourceId)
        }

        if sourceId == ancestor
        {
            fail InvalidFormatError{"HEIF derived image references form a cycle"}
        }

        var result = ResolvedImage{source: item, sourceId: sourceId, sourceLayout: try .imageLayout(item)}
        result.sourceLayout.alpha = try .findAlphaImage(sourceId)
        result.alpha     = result.sourceLayout.alpha
        result.alphaSize = result.sourceLayout.displaySize()
        for index in links.count
        {
            let parent = result.outputLayout()
            let size   = parent.displaySize()
            let stepId = links[links.count - 1 - index]
            var step   = try .imageLayout(try .requireItem(stepId), size.width, size.height)
            step.alpha = try .findAlphaImage(stepId)
            if step.alpha.item
            {
                if result.alpha.item
                {
                    fail UnsupportedFormatError{"HEIF identity chain has multiple alpha images"}
                }

                result.alpha     = step.alpha
                result.alphaSize = step.displaySize()
            }

            if not step.icc.count
            {
                step.icc = parent.icc
            }

            if not step.hasColor
            {
                step.copyColor(parent)
            }

            result.transforms.add(step)
        }

        return #move result
    }
}

// Converts a decoded picture to `format`. Monochrome pictures take a gray format or gray samples in RGB.
// `conversion` leads PQ and HLG samples to linear light.
func codedImage(frame: *Hevc.Frame, color: *const TileColor, format: PixelFormat, conversion: maybe *const HdrColor)->Image fail
{
    let width  = cast(s32, frame.visibleWidth)
    let height = cast(s32, frame.visibleHeight)
    if color.identityMatrix and frame.chromaWidth and (frame.subWidthC != 1 or frame.subHeightC != 1)
    {
        fail InvalidFormatError{"HEIF identity color matrix requires full-resolution color planes"}
    }

    var result: Image
    if conversion
    {
        var planes: DeepPlanes
        let chroma = not frame.chromaWidth ? 0_u8 : frame.subWidthC == 1 ? 3_u8 : frame.subHeightC == 1 ? 2_u8 : 1_u8
        planes.resize(width, height, chroma, frame.bitDepth)
        try planes.copyRegion(frame, 0, 0, 0, 0, width, height)
        planes.convert(ref result, format, conversion, color.matrix, color.identityMatrix, color.studioRange)
        return #move result
    }

    if format == .Gray8 or format == .Gray16
    {
        return #move grayscaleImage(frame, format, color.studioRange)
    }

    let left  = cast(s32, frame.cropLeft)
    let top   = cast(s32, frame.cropTop)
    let shift = frame.bitDepth - 8
    if not frame.chromaWidth
    {
        convertMonochromeToRgb!{u16}(ref result, width, height, unwrap frame.lumaAt(left, top), frame.strideLuma, shift, color.studioRange)
        return #move result
    }

    if color.identityMatrix
    {
        if frame.chromaDepth != frame.bitDepth
        {
            fail UnsupportedFormatError{"HEIF image stores luma and chroma at different depths"}
        }

        let red   = frame.chromaAtMutable(1, left, top)
        let green = unwrap frame.lumaAt(left, top)
        let blue  = frame.chromaAtMutable(0, left, top)
        convertIdentityToRgb!{u16}(ref result, width, height, red, green, blue, frame.strideLuma, shift, color.studioRange)
        return #move result
    }

    var planes: PlanarFrame
    frame.writePlanar(ref planes)
    planes.studioRange = color.studioRange
    planes.matrix      = color.matrix
    planes.view().convertToRgb(ref result)
    return #move result
}

// Joins the opacity samples of `mask` to the colors of `image` in `pixelFormat`.
func joinAlpha(image, mask: *Image, mode: AlphaMode, pixelFormat: PixelFormat)
{
    if pixelFormat == .RGBA16 or pixelFormat == .RGBAF16
    {
        let float = pixelFormat == .RGBAF16
        image.convertTo(float ? .RGBF16 : .RGB16)
        mask.convertTo(float ? .GrayF16 : .Gray16)
        var packed  = Image.create(image.width, image.height, pixelFormat, alphaMode: mode)
        let pixels  = cast([*] const u16, image.pixels.storage())
        let samples = cast([*] const u16, mask.pixels.storage())
        let output  = cast([*] u16, packed.pixels.storage())
        for i in mask.pixels.count / 2
        {
            output[4 * i]     = pixels[3 * i]
            output[4 * i + 1] = pixels[3 * i + 1]
            output[4 * i + 2] = pixels[3 * i + 2]
            output[4 * i + 3] = samples[i]
        }

        packed.metadata = #move image.metadata
        packed.setColorEncoding(image.colorEncoding)
        deref image = #move packed
        return
    }

    image.convertTo(.RGB8)
    var packed  = Image.create(image.width, image.height, .RGBA8, alphaMode: mode)
    let pixels  = image.pixels.storage()
    let samples = mask.pixels.storage()
    let output  = packed.pixels.storage()
    let count   = mask.pixels.count

    // Four 12-byte RGB groups and sixteen alpha bytes form one 64-byte output block.
    const RgbOrder = cast(Math.Simd.U8x16, [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128])
    const Alpha0   = cast(Math.Simd.U8x16, [128_u8, 128, 128, 0, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3])
    const Alpha1   = cast(Math.Simd.U8x16, [128_u8, 128, 128, 4, 128, 128, 128, 5, 128, 128, 128, 6, 128, 128, 128, 7])
    const Alpha2   = cast(Math.Simd.U8x16, [128_u8, 128, 128, 8, 128, 128, 128, 9, 128, 128, 128, 10, 128, 128, 128, 11])
    const Alpha3   = cast(Math.Simd.U8x16, [128_u8, 128, 128, 12, 128, 128, 128, 13, 128, 128, 128, 14, 128, 128, 128, 15])
    var index = 0_u64
    while index + 16 <= count
    {
        let source      = pixels + 3 * index
        let destination = output + 4 * index
        let opacity     = Math.Simd.load(samples + index)
        let first       = Math.Simd.load(source)
        let middle      = Math.Simd.load(source + 16)
        let last        = Math.Simd.load(source + 32)
        let rgb0        = Math.Simd.shuffle(first, RgbOrder)
        let rgb1        = Math.Simd.shuffle(Math.Simd.align(first, middle, 12), RgbOrder)
        let rgb2        = Math.Simd.shuffle(Math.Simd.align(middle, last, 8), RgbOrder)
        let rgb3        = Math.Simd.shuffle(Math.Simd.align(last, last, 4), RgbOrder)
        Math.Simd.store(destination, rgb0 | Math.Simd.shuffle(opacity, Alpha0))
        Math.Simd.store(destination + 16, rgb1 | Math.Simd.shuffle(opacity, Alpha1))
        Math.Simd.store(destination + 32, rgb2 | Math.Simd.shuffle(opacity, Alpha2))
        Math.Simd.store(destination + 48, rgb3 | Math.Simd.shuffle(opacity, Alpha3))
        index += 16
    }

    while index < count
    {
        let source      = pixels + 3 * index
        let destination = output + 4 * index
        destination[0] = source[0]
        destination[1] = source[1]
        destination[2] = source[2]
        destination[3] = samples[index]
        index += 1
    }

    packed.metadata = #move image.metadata
    deref image     = #move packed
}

struct Aperture
{
    left, top, width, height: s32
    orientation: u32 = 1
}

struct AlphaAssociation
{
    item: u32
    mode: AlphaMode
}

internal struct Layout
{
    width:             s32
    height:            s32
    configuration:     [..] const u8 = ""
    jpegHeader:        [..] const u8 = ""
    jpeg2000Header:    maybe [..] const u8
    uncompressed:      UncompressedLayout
    rotation:          u8     // Clockwise turns, followed by a horizontal mirror when set.
    mirrored:          bool
    aperture:          Aperture
    icc:               [..] const u8 = ""
    hasColor:          bool
    fullRange:         bool
    matrix:            YuvMatrix     = .Bt601
    identityMatrix:    bool
    colorCoefficients: u16
    colorPrimaries:    u16           = 2     // Unspecified.
    colorTransfer:     u16           = 2
    alpha:             AlphaAssociation
}

struct ResolvedImage
{
    source:       *const Item
    sourceId:     u32
    sourceLayout: Layout
    transforms:   Array!{Layout}
    alpha:        AlphaAssociation
    alphaSize:    struct {width, height: s32}
}

impl ResolvedImage
{
    mtd const outputLayout()->*const Layout
    {
        return .transforms.count ? ref .transforms[.transforms.count - 1] : ref .sourceLayout
    }
}

impl Layout
{
    mtd copyColor(other: *const Layout)
    {
        .hasColor          = other.hasColor
        .fullRange         = other.fullRange
        .matrix            = other.matrix
        .identityMatrix    = other.identityMatrix
        .colorCoefficients = other.colorCoefficients
        .colorPrimaries    = other.colorPrimaries
        .colorTransfer     = other.colorTransfer
    }

    // Takes the color that the derived image declares, or records the one its coded picture announced.
    mtd inheritColor(output: *const Layout, signal: ColorSignal)
    {
        if output.hasColor
        {
            .copyColor(output)
        }
        else
        {
            .colorTransfer = cast(u16, signal.transfer)
        }
    }

    // Every coded picture must use the transfer function that its image was opened with.
    mtd const checkCodedTransfer(transfer: u32) fail
    {
        if (isHighRangeTransfer(transfer) or isHighRangeTransfer(.colorTransfer)) and transfer != .colorTransfer
        {
            fail UnsupportedFormatError{"HEIF coded picture uses an undeclared HDR transfer function"}
        }
    }

    // Returns how the samples of `frame` make colors. `coefficients` is the matrix that the coded picture names.
    mtd const codedColor(frame: *const Hevc.Frame, coefficients: u32)->TileColor
    {
        if .hasColor
        {
            return {not .fullRange, .matrix, .identityMatrix}
        }

        // HEIF uses BT.601 when neither the container nor the coded picture names a matrix.
        let matrix = coefficients == 2 ? YuvMatrix.Bt601 : frame.matrix
        return {frame.studioRange, matrix, coefficients == 0}
    }

    mtd const displaySize()->struct {width, height: s32}
    {
        let width  = .aperture.width ? .aperture.width : .width
        let height = .aperture.height ? .aperture.height : .height
        return .orientation() >= 5 ? {width: height, height: width} : {width, height}
    }

    mtd const checkTransformGeometry(options: DecodeOptions, format = PixelFormat.RGB8) fail
    {
        let size = .displaySize()
        try checkGeometry(size.width, size.height, options, format)
        if .aperture.width
        {
            // The coded raster and any orientation before the crop still need storage.
            let turns = .aperture.orientation >= 5
            try checkGeometry(turns ? .height : .width, turns ? .width : .height, options, format)
        }
    }

    mtd const checkAlphaGeometry(options: DecodeOptions, format: PixelFormat) fail
    {
        if .alpha.item
        {
            let size = .displaySize()
            try checkGeometry(size.width, size.height, options, format)
        }
    }

    mtd const transform(image: *Image)
    {
        if .aperture.width
        {
            if .aperture.orientation != 1
            {
                image.orient(.aperture.orientation, keepWorkingBuffer: false)
            }

            deref image = #move image.cropped(.aperture.left, .aperture.top, .aperture.width, .aperture.height)
        }

        let orientation = .orientation()
        if orientation != 1
        {
            image.orient(orientation, keepWorkingBuffer: false)
        }
    }

    mtd readAperture(stream: *ByteStream) fail
    {
        let width  = try readApertureFraction(stream, signed: false)
        let height = try readApertureFraction(stream, signed: false)
        let turned = .aperture.orientation >= 5
        let across = try apertureSpan(width, try readApertureFraction(stream, signed: true), turned ? .height : .width, roundUp: false)
        let down   = try apertureSpan(height, try readApertureFraction(stream, signed: true), turned ? .width : .height, roundUp: true)
        .aperture.left   = across.first
        .aperture.top    = down.first
        .aperture.width  = across.size
        .aperture.height = down.size
    }

    mtd const orientation()->u32
    {
        const Upright:  [4] u32 = [1, 6, 3, 8]
        const Mirrored: [4] u32 = [2, 5, 4, 7]
        return .mirrored ? Mirrored[.rotation] : Upright[.rotation]
    }

    // HEIF stores counterclockwise turns. A rotation after a mirror reverses its direction
    // when it is moved before that mirror, keeping the composed transform in one operation.
    mtd addRotation(counterclockwise: u8)
    {
        let angle = counterclockwise & 3
        .rotation = (.rotation + (.mirrored ? angle : 4 - angle)) & 3
    }

    mtd addMirror(axis: u8)
    {
        // A vertical mirror is a horizontal mirror followed by a half turn.
        .rotation = (.rotation + ((axis & 1) != 0 ? 0 : 2)) & 3
        .mirrored = not .mirrored
    }

    // Attaches what the item says of its colors: its profile, or its code points when they do not name sRGB. They replace
    // the profile of an embedded file.
    mtd const writeColors(signal: ColorSignal, image: *Image)
        where ends image
    {
        if not .icc.count and not signal.needsConversion()
        {
            return
        }

        for index in reversed(image.metadata.count)
        {
            let record = ref image.metadata[index]
            if record.isTag("ICC") or record.isTag("ICC_PROFILE")
            {
                image.metadata.removeAtOrdered(index)
            }
        }

        var record: ImageMetadata
        if .icc.count
        {
            record.tag   = "ICC"
            record.value = .icc
        }
        else
        {
            record.tag = "cICP"
            record.value.add(cast(u8, signal.primaries))
            record.value.add(cast(u8, signal.transfer))
            record.value.add(0)     // The samples are RGB, over their full range.
            record.value.add(1)
        }

        image.metadata.add(#move record)
    }

    mtd readDimensions(stream: *ByteStream) fail
    {
        discard try readVersion(stream, 0)
        let width  = try stream.readBigEndian!{u32}()
        let height = try stream.readBigEndian!{u32}()
        if not width or not height or width > S32.Max / 3 or height > S32.Max
        {
            fail InvalidFormatError{"HEIF image item dimensions are out of range"}
        }

        .width  = cast(s32, width)
        .height = cast(s32, height)
    }

    mtd readColor(stream: *ByteStream) fail
        where .icc keeps stream
    {
        let kind = try stream.readBigEndian!{u32}()
        switch kind
        {
        case IccProfileId, IccRestrictedId: .icc = stream.remainingBytes()

        case NclxId: .colorPrimaries = try stream.readBigEndian!{u16}()
            .colorTransfer = try stream.readBigEndian!{u16}()
            let coefficients = try stream.readBigEndian!{u16}()
            let range        = try stream.readNative!{u8}()
            .hasColor          = true
            .fullRange         = (range & 0x80) != 0
            .identityMatrix    = coefficients == 0
            .colorCoefficients = coefficients
            switch coefficients
            {
            case 0, 2, 5, 6: .matrix = .Bt601
            case 1:          .matrix = .Bt709
            case 9:          .matrix = .Bt2020
            default:         fail UnsupportedFormatError{"HEIF image uses an unsupported color matrix"}
            }
        }
    }
}

impl Container
{
    mtd const writeMetadata(id: u32, layout: *const Layout, signal: ColorSignal, image: *Image)
        where ends image
    {
        if not image.pixelFormat.isFloat()
        {
            // Linear light no longer follows the profile of the coded samples.
            layout.writeColors(signal, image)
        }

        var storage: Array!{u8}
        for reference in .descriptions where reference.target == id
        {
            let item = catch .requireItem(reference.from) { continue }
            if item.kind != ExifItemId
            {
                continue
            }

            let bytes  = catch .itemBytes(item, ref storage) { continue }
            var stream = ByteStream.openRead(bytes)
            let offset = cast(u64, catch stream.readBigEndian!{u32}() { continue })
            let data   = stream.remainingBytes()
            if offset > data.count or data.count - offset < 8
            {
                continue
            }

            // The offset is measured after its own four-byte field.
            let payload = data[offset until data.count]
            if not ((payload[0] == 'I' and payload[1] == 'I') or (payload[0] == 'M' and payload[1] == 'M'))
            {
                continue
            }

            var record = ImageMetadata{signature: 1}
            record.tag.add(cast([..] const u8, "Exif"))
            record.value.add(payload)
            image.metadata.add(#move record)
            Exif.resetOrientation(ref image.metadata)
            break
        }
    }

    mtd const imageLayout(item: *const Item, inheritedWidth = 0_s32, inheritedHeight = 0_s32)->Layout fail
    {
        var result:           #returntype   = {}
        var apertureBytes:    [..] const u8 = ""
        var uncompressed:     [..] const u8 = ""
        var components:       [..] const u8 = ""
        var compression:      UncompressedCompression
        var compressionIndex: UncompressedIndex
        for association in item.associations
        {
            let index = cast(u32, association & 0x7FFF)
            if not index
            {
                continue
            }

            if index > .properties.count
            {
                fail InvalidFormatError{"HEIF image item refers to a missing property"}
            }

            let property = .properties[index - 1]
            var stream   = .reader(property)
            switch property.kind
            {
            case ExtentsId:
                if result.width
                {
                    fail InvalidFormatError{"HEIF image item repeats its dimensions"}
                }

                try result.readDimensions(ref stream)

            case ConfigId, Av1ConfigId:
                result.configuration = stream.remainingBytes()

            case JpegConfigId:
                if result.jpegHeader.count or not stream.remainingBytes().count
                {
                    fail InvalidFormatError{"HEIF JPEG item has an empty or repeated prefix"}
                }

                result.jpegHeader = stream.remainingBytes()

            case Jpeg2000ConfigId:
                if result.jpeg2000Header != null
                {
                    fail InvalidFormatError{"HEIF repeats its JPEG 2000 image properties"}
                }

                result.jpeg2000Header = stream.remainingBytes()

            case UncompressedConfigId:
                if uncompressed.count or not stream.remainingBytes().count
                {
                    fail InvalidFormatError{"HEIF repeats or omits its uncompressed configuration fields"}
                }

                uncompressed = stream.remainingBytes()

            case ComponentDefinitionId:
                if components.count or not stream.remainingBytes().count
                {
                    fail InvalidFormatError{"HEIF repeats or omits its uncompressed component fields"}
                }

                components = stream.remainingBytes()

            case ItemCompressionId:
                if item.kind != UncompressedId
                {
                    fail UnsupportedFormatError{"HEIF compression requires an uncompressed image item"}
                }

                if compression.method
                {
                    fail InvalidFormatError{"HEIF image item repeats its compression configuration"}
                }

                compression = try readUncompressedCompression(ref stream)

            case CompressedExtentId, LegacyCompressedRangesId:
                if item.kind != UncompressedId
                {
                    fail UnsupportedFormatError{"HEIF compression requires an uncompressed image item"}
                }

                if compressionIndex.kind != .Absent
                {
                    fail InvalidFormatError{"HEIF image item repeats its compressed extent index"}
                }

                compressionIndex = try readUncompressedIndex(ref stream, property.kind == LegacyCompressedRangesId)

            case ColorId:
                try result.readColor(ref stream)

            case RotationId:
                result.addRotation(try stream.readNative!{u8}())
                try checkPropertyEnd(ref stream)

            case MirrorId:
                result.addMirror(try stream.readNative!{u8}())
                try checkPropertyEnd(ref stream)

            case ApertureId:
                if apertureBytes.count or stream.remainingBytes().count != 32
                {
                    fail InvalidFormatError{"HEIF image has an invalid or repeated clean aperture"}
                }

                apertureBytes   = stream.remainingBytes()
                result.aperture.orientation = result.orientation()
                result.rotation = 0
                result.mirrored = false

            case PixelInfoId:

                // The HEVC parameter sets report the decoded planes and precision.
                continue

            case AuxTypeId:
                discard try readVersion(ref stream, 0)

            case PixelAspectId:
                let horizontal = try stream.readBigEndian!{u32}()
                let vertical   = try stream.readBigEndian!{u32}()
                if not horizontal or horizontal != vertical
                {
                    fail UnsupportedFormatError{"HEIF image has nonsquare pixels"}
                }

            default:
                if (association & 0x8000) != 0
                {
                    fail UnsupportedFormatError{"HEIF image requires an unsupported item property"}
                }
            }
        }

        if item.kind == UncompressedId
        {
            if compressionIndex.kind != .Absent and not compression.method
            {
                fail InvalidFormatError{"HEIF compressed extent has no compression configuration"}
            }

            if compression.legacyIndexRequired and compressionIndex.kind != .Legacy
            {
                fail InvalidFormatError{"HEIF image requires a legacy compressed range index"}
            }

            result.uncompressed = try readUncompressedLayout(uncompressed, components)
            result.uncompressed.compression       = compression
            result.uncompressed.compression.index = compressionIndex
        }

        if inheritedWidth
        {
            if result.width and (result.width != inheritedWidth or result.height != inheritedHeight)
            {
                fail InvalidFormatError{"HEIF identity image extents do not match its source"}
            }

            result.width  = inheritedWidth
            result.height = inheritedHeight
        }

        if not result.width
        {
            fail InvalidFormatError{"HEIF image item has no spatial extents"}
        }

        if apertureBytes.count
        {
            var aperture = ByteStream.openRead(apertureBytes)
            try result.readAperture(ref aperture)
        }

        return #move result
    }

    mtd const findAlphaImage(id: u32)->AlphaAssociation fail
    {
        var result: #returntype
        for reference in .auxiliary where reference.target == id
        {
            let source = .items.tryFind(reference.from)
            if not source
            {
                continue
            }

            for association in source.value.associations
            {
                let index = cast(u32, association & 0x7FFF)
                if not index or index > .properties.count
                {
                    continue
                }

                let property = .properties[index - 1]
                if property.kind != AuxTypeId
                {
                    continue
                }

                var stream = .reader(property)
                discard try readVersion(ref stream, 0)
                let name = stream.remainingString()
                if Utf8.startsWith(name, "urn:mpeg:hevc:2015:auxid:1\0") or
                   Utf8.startsWith(name, "urn:mpeg:avc:2015:auxid:1\0") or
                   Utf8.startsWith(name, "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha\0")
                {
                    if result.item or reference.from == id or not reference.from
                    {
                        fail InvalidFormatError{"HEIF image has repeated or self-referencing alpha"}
                    }

                    result.item = reference.from
                }
            }
        }

        for reference in .premultiplied where reference.from == id
        {
            if not result.item or reference.target != result.item or result.mode == .Premultiplied
            {
                fail InvalidFormatError{"HEIF premultiplied alpha reference is invalid"}
            }

            result.mode = .Premultiplied
        }

        return result
    }

    // Reads the descriptor of a grid and checks that its tiles cover it. `layout` belongs to the grid.
    mtd const resolveGrid(item: *const Item, id: u32, layout: *const Layout, options: DecodeOptions, opacity: bool)->Grid fail
    {
        var storage: Array!{u8}
        let descriptor = try .itemBytes(item, ref storage)
        var reader     = ByteStream.openRead(descriptor)
        if try reader.readNative!{u8}() != 0
        {
            fail UnsupportedFormatError{"HEIF grid uses an unknown version"}
        }

        let flags   = try reader.readNative!{u8}()
        let rows    = cast(u32, try reader.readNative!{u8}()) + 1
        let columns = cast(u32, try reader.readNative!{u8}()) + 1
        let size    = (flags & 1) != 0 ? 4_u32 : 2_u32
        let width   = try readSized(ref reader, size)
        let height  = try readSized(ref reader, size)
        if item.sources.count != cast(u64, rows) * cast(u64, columns) or
           width != cast(u64, layout.width) or
           height != cast(u64, layout.height)
        {
            fail InvalidFormatError{"HEIF grid geometry does not match its tiles or properties"}
        }

        var result = Grid{columns: columns, sharesSource: true}
        result.tiles.reserve(item.sources.count)
        for sourceId in item.sources
        {
            let tile  = try .resolveGridTile(sourceId, id, layout, options, opacity)
            let tiles = ref result.tiles
            if tiles.count and
               (tile.region.width != tiles[0].region.width or
                tile.region.height != tiles[0].region.height or
                (not opacity and tile.chromaFormat != tiles[0].chromaFormat))
            {
                fail InvalidFormatError{"HEIF grid has inconsistent tile geometry or chroma"}
            }

            result.composed     = result.composed or tile.composed
            result.sharesSource = result.sharesSource and (not tiles.count or tile.item == tiles[0].item)
            result.laneBytes    = Math.max(result.laneBytes, cast(u64, tile.layout.width) * cast(u64, tile.layout.height) * 8)
            tiles.add(tile)
        }

        let tile             = ref result.tiles[0]
        let subsampledWidth  = tile.chromaFormat == 1 or tile.chromaFormat == 2
        let subsampledHeight = tile.chromaFormat == 1
        let tileWidth        = tile.region.width
        let tileHeight       = tile.region.height
        let fullWidth        = cast(u64, tileWidth) * cast(u64, columns)
        let fullHeight       = cast(u64, tileHeight) * cast(u64, rows)
        if width > fullWidth or
           height > fullHeight or
           width <= fullWidth - cast(u64, tileWidth) or
           height <= fullHeight - cast(u64, tileHeight)
        {
            fail InvalidFormatError{"HEIF grid has inconsistent tile dimensions"}
        }

        // Tiles that end inside a chroma sample cannot share their planes.
        result.composed = result.composed or
                          (not opacity and
                           ((columns > 1 and subsampledWidth and (tileWidth & 1) != 0) or
                            (rows > 1 and subsampledHeight and (tileHeight & 1) != 0)))
        result.tileWidth  = tileWidth
        result.tileHeight = tileHeight
        return #move result
    }

    // Converts each tile on its own and places it. This reads every tile that decodes as an image.
    mtd const composeGrid(grid: *const Grid, item: *const Item, layout: *const Layout, options: DecodeOptions, format: PixelFormat, opacity = false)->Image fail
    {
        try checkGeometry(layout.width, layout.height, options, format)
        var result = Image.create(layout.width, layout.height, format)
        result.setColorEncoding(format.isFloat() ? .Linear : .Unspecified)
        var tileOptions = options
        tileOptions.decodeMetadata = false
        var tile: Image
        for sourceId, index in item.sources
        {
            try checkDecodeCancellation()
            if not index or sourceId != item.sources[index - 1]
            {
                if opacity
                {
                    let source = try .resolveImage(sourceId)
                    tile = #move try .decodeOpacity(ref source, .Gray8, tileOptions)
                }
                else
                {
                    tile = #move try .decodeItem(sourceId, tileOptions, gridLayout: layout)
                }

                if tile.width != grid.tileWidth or
                   tile.height != grid.tileHeight or
                   tile.pixelFormat.isFloat() != format.isFloat()
                {
                    fail InvalidFormatError{"HEIF grid has inconsistent tiles"}
                }

                tile.convertTo(format)
            }

            let left  = cast(u64, index % grid.columns) * cast(u64, tile.width)
            let top   = cast(s32, index / grid.columns) * tile.height
            let bytes = Math.min(cast(u64, tile.width), cast(u64, result.width) - left) * tile.bytesPerPixel
            for row in Math.min(tile.height, result.height - top)
            {
                let target = result.pixels.storage() + cast(u64, result.height - 1 - top - row) * cast(u64, result.rowStride)
                let source = tile.pixels.storage() + cast(u64, tile.height - 1 - row) * cast(u64, tile.rowStride)
                Memory.copy(target + left * tile.bytesPerPixel, source, bytes)
            }
        }

        return #move result
    }

    // Decodes the tiles into planes that share their chroma samples. Exactly one target is set.
    mtd const decodeGrid(grid: *const Grid, layout: *const Layout, options: DecodeOptions, picture: maybe *PlanarFrame, mask: maybe *Image, deep: maybe *DeepPlanes)->GridColor fail
        where ends deep.chromaB
        where ends deep.chromaR
        where ends deep.luma
    {
        let tile = ref grid.tiles[0]
        if picture
        {
            picture.resize(layout.width, layout.height, chromaShift: tile.chromaFormat == 3 ? 0 : 1, fullHeightChroma: tile.chromaFormat == 2)
            if not tile.chromaFormat
            {
                Memory.set(picture.chromaB.storage(), 128, picture.chromaB.count)
                Memory.set(picture.chromaR.storage(), 128, picture.chromaR.count)
            }
        }

        let budget    = Math.max(1_u64, GridScratchBudget / grid.laneBytes)
        let laneCount = grid.sharesSource ? 1_u64 : Math.min(grid.tiles.count, Math.min(MaxGridLanes, Math.min(budget, cast(u64, Swag.workerCount()) + 1)))
        var context   = GridDecode{me, grid.tiles.toSlice(), layout, picture, mask, deep, options, grid.columns, grid.tileWidth, grid.tileHeight, laneCount}
        if deep
        {
            deep.resize(layout.width, layout.height, tile.chromaFormat, tile.bitDepth)
        }

        try parallel for |ref context| lane in laneCount
        {
            try context.decodeLane(lane)
        }

        if mask
        {
            return {}
        }

        let color = context.colors[0]
        if not layout.hasColor
        {
            for lane in laneCount where context.colors[lane].studioRange != color.studioRange or
                                        context.colors[lane].matrix != color.matrix or
                                        context.colors[lane].identityMatrix != color.identityMatrix
            {
                fail UnsupportedFormatError{"HEIF grid tiles use inconsistent color encoding"}
            }
        }

        var result = GridColor{not tile.chromaFormat, color.identityMatrix, color.studioRange, color.matrix}
        if layout.hasColor
        {
            result.identityMatrix = layout.identityMatrix
            result.studioRange    = not layout.fullRange
            result.matrix         = layout.matrix
        }

        if deep and result.identityMatrix and tile.chromaFormat and tile.chromaFormat != 3
        {
            fail InvalidFormatError{"HEIF identity color matrix requires full-resolution color planes"}
        }

        if picture
        {
            picture.studioRange = result.studioRange
            picture.matrix      = result.matrix
        }

        return result
    }

    mtd const resolveGridTile(id, gridId: u32, gridLayout: *const Layout, options: DecodeOptions, opacity: bool)->GridTile fail
    {
        let resolved = try .resolveImage(id, ancestor: gridId)
        if resolved.alpha.item
        {
            fail UnsupportedFormatError{"HEIF grid tile contains its own alpha auxiliary image"}
        }

        let kind = resolved.source.kind
        if kind == GridId or kind == OverlayId
        {
            fail UnsupportedFormatError{"HEIF grid requires coded tiles"}
        }

        let isAv1  = kind == Av1Id
        let planar = isAv1 or kind == Hvc1Id or kind == Hev1Id
        if not planar and opacity and kind != UncompressedId
        {
            fail UnsupportedFormatError{"HEIF alpha grid requires HEVC, AV1 or uncompressed tiles"}
        }

        var layout = resolved.sourceLayout
        try checkGeometry(layout.width, layout.height, options, opacity ? .Gray8 : .RGB8)
        let configuration = layout.configuration
        var chromaFormat  = not planar ? 3_u8 : configuration.count >= 23 ? configuration[16] & 3 : 1_u8
        var bitDepth      = configuration.count >= 23 ? 8 + cast(u32, configuration[17] & 7) : 8_u32
        if isAv1
        {
            let record = try Av1.readConfigurationRecord(configuration)
            chromaFormat = record.chromaFormat()
            bitDepth     = record.bitDepth
        }

        var region   = TileRegion{width: layout.width, height: layout.height}
        var composed = not planar or not region.applyCrop(ref layout)
        for ref step in resolved.transforms
        {
            composed = composed or not region.applyCrop(step)
        }

        composed = composed or
                   (not opacity and
                    (((chromaFormat == 1 or chromaFormat == 2) and (region.left & 1) != 0) or
                     (chromaFormat == 1 and (region.top & 1) != 0)))
        let output = resolved.outputLayout()
        if composed
        {
            let size = output.displaySize()
            region = {width: size.width, height: size.height}
        }

        // The color of the grid wins. A tile that names none must repeat the transfer the grid announced.
        layout.inheritColor(gridLayout.hasColor ? gridLayout : output, {transfer: gridLayout.colorTransfer})
        return GridTile{resolved.source, layout, region, chromaFormat, bitDepth, composed}
    }
}

private const MaxGridLanes      = 8_u64
private const GridScratchBudget = 256 * 1024 * 1024_u64

struct TileRegion
{
    left, top, width, height: s32
}

impl TileRegion
{
    // Follows the aperture of a tile. Returns false when the tile is turned, which planes cannot store.
    mtd applyCrop(layout: *const Layout)->bool
    {
        if layout.orientation() != 1 or (layout.aperture.width and layout.aperture.orientation != 1)
        {
            return false
        }

        if layout.aperture.width
        {
            .left   += layout.aperture.left
            .top    += layout.aperture.top
            .width  = layout.aperture.width
            .height = layout.aperture.height
        }

        return true
    }
}

struct GridTile
{
    item:         *const Item
    layout:       Layout
    region:       TileRegion
    chromaFormat: u8
    bitDepth:     u32
    composed:     bool     // The tile must be converted and transformed before it is placed.
}

struct Grid
{
    tiles:        Array!{GridTile}
    columns:      u32
    tileWidth, tileHeight: s32
    laneBytes:    u64
    sharesSource: bool
    composed:     bool
}

struct GridColor
{
    monochrome:     bool
    identityMatrix: bool
    studioRange:    bool
    matrix:         YuvMatrix
}

private struct GridDecode
{
    container:  *const Container
    tiles:      [..] const GridTile
    layout:     *const Layout
    picture:    maybe *PlanarFrame
    mask:       maybe *Image
    deep:       maybe *DeepPlanes
    options:    DecodeOptions
    columns:    u32
    tileWidth:  s32
    tileHeight: s32
    lanes:      u64
    colors:     [MaxGridLanes] TileColor
}

impl GridDecode
{
    // Each lane reuses one HEVC decoder and writes only its disjoint output tiles.
    mtd decodeLane(lane: u64) fail
    {
        var decoder: ItemDecoder
        decoder.decoder.allowWavefrontWorkers = .lanes == 1
        let mask  = .mask
        var previous: maybe *const Item
        var decoded:  maybe *Hevc.Frame
        var index = lane
        while index < .tiles.count
        {
            try checkDecodeCancellation()
            let tile = ref .tiles[index]

            // The decoder keeps the frame alive until another coded item replaces it.
            if tile.item != previous
            {
                decoded  = try decoder.decode(.container, tile.item, ref tile.layout, .options, opacity: mask != null)
                previous = tile.item
            }

            let frame  = unwrap decoded
            let left   = cast(s32, index % cast(u64, .columns)) * .tileWidth
            let top    = cast(s32, index / cast(u64, .columns)) * .tileHeight
            let region = ref tile.region
            if mask
            {
                frame.writeAlphaRegion(mask, left, top, region.left, region.top, region.width, region.height)
            }
            else
            {
                let chroma = tile.chromaFormat
                if (frame.chromaWidth == 0) != (chroma == 0) or
                   frame.subWidthC != (chroma == 1 or chroma == 2 ? 2 : 1) or
                   frame.subHeightC != (chroma == 1 ? 2 : 1)
                {
                    fail InvalidFormatError{"HEIF grid tile chroma does not match the grid layout"}
                }

                let color = decoder.color(ref tile.layout, frame)
                if index == lane
                {
                    .colors[lane] = color
                }
                else if not .layout.hasColor and
                        (.colors[lane].studioRange != color.studioRange or
                         .colors[lane].matrix != color.matrix or
                         .colors[lane].identityMatrix != color.identityMatrix)
                {
                    fail UnsupportedFormatError{"HEIF grid tiles use inconsistent color encoding"}
                }

                if let deep = .deep
                {
                    try deep.copyRegion(frame, left, top, region.left, region.top, region.width, region.height)
                }
                else
                {
                    frame.writePlanarRegion(unwrap .picture, left, top, region.left, region.top, region.width, region.height)
                }
            }

            index += .lanes
        }
    }
}

struct DecodeCancelledError
{
    using base: Swag.BaseError
}

internal func checkDecodeCancellation() fail
{
    if Swag.isCancelled()
    {
        fail DecodeCancelledError{"HEIF decoding stopped after a cancellation request"}
    }
}

struct TileColor
{
    studioRange:    bool
    matrix:         YuvMatrix
    identityMatrix: bool
}

// Tests the hvcC precision and subsampling before a thumbnail is chosen. A HIF file
// can expose multiple HEVC sampling formats and JPEG alternatives for the same primary image.
private func hasSupportedHevcConfiguration(configuration: [..] const u8)->bool
{
    if configuration.count < 23 or configuration[0] != 1
    {
        return false
    }

    let sampling = configuration[16] & 3
    let luma     = configuration[17] & 7
    let chroma   = configuration[18] & 7
    return (luma <= 2 or luma == 4) and (sampling == 0 or luma == chroma)
}

private func checkPropertyEnd(stream: *ByteStream) fail
{
    if stream.remainingBytes().count
    {
        fail InvalidFormatError{"HEIF image orientation property has an invalid length"}
    }
}

private struct ApertureFraction
{
    numerator, denominator: s64
}

private func readApertureFraction(stream: *ByteStream, signed: bool)->ApertureFraction fail
{
    let numerator   = signed ? cast(s64, try stream.readBigEndian!{s32}()) : cast(s64, try stream.readBigEndian!{u32}())
    let denominator = cast(s64, try stream.readBigEndian!{u32}())
    if not denominator or (not signed and not numerator)
    {
        fail InvalidFormatError{"HEIF clean aperture has an invalid fraction"}
    }

    // The reduced fraction bounds the products below.
    var divisor = denominator
    var rest    = Math.abs(numerator)
    while rest
    {
        let next = divisor % rest
        divisor = rest
        rest    = next
    }

    let result = ApertureFraction{numerator / divisor, denominator / divisor}
    if result.denominator > 0x7FFF
    {
        fail UnsupportedFormatError{"HEIF clean aperture uses a denominator above 32767"}
    }

    return result
}

// Returns the whole pixels of a clean aperture along an axis of `extent` pixels.
private func apertureSpan(size, offset: ApertureFraction, extent: s32, roundUp: bool)->struct {first, size: s32} fail
{
    // The offset is measured between the centers of the image and of its aperture.
    let divisor = 2 * size.denominator * offset.denominator
    let origin  = (extent * size.denominator - size.numerator) * offset.denominator + 2 * offset.numerator * size.denominator
    if origin < 0 or origin + 2 * size.numerator * offset.denominator > extent * divisor
    {
        fail InvalidFormatError{"HEIF clean aperture exceeds the image extent"}
    }

    // Horizontal origins round down and vertical ones round to the nearest pixel, as in other readers.
    let first   = Math.min((origin + (roundUp ? divisor / 2 : 0)) / divisor, cast(s64, extent) - 1)
    let rounded = (2 * size.numerator + size.denominator) / (2 * size.denominator)
    return {cast(s32, first), cast(s32, Math.clamp(rounded, 1_s64, extent - first))}
}

internal func checkGeometry(width, height: s32, options: DecodeOptions, format = PixelFormat.RGB8) fail
{
    if width > S32.Max / cast(s32, format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"HEIF image row exceeds the packed pixel limit"}
    }

    try options.checkImage(width, height, format)
}

// A monochrome picture has no chroma to interpolate, including at odd widths.
private func convertMonochromeToRgb!{Sample}(image: *Image, width, height: s32, samples: [*] const Sample, stride: u64, shift: u32, studioRange: bool)
{
    deref image = Image.create(width, height, .RGB8)
    let rows = Swag.partsOf(image.pixels.toSlice()[until image.byteCount], cast(u64, image.rowStride))
    parallel for |rows, samples, width, stride, shift, studioRange| row in rows.count()
    {
        let input  = samples + row * stride
        let output = rows.fromEnd(row).buffer
        if studioRange
        {
            packMonochromeRow!{Sample, true}(output, input, width, shift)
        }
        else
        {
            packMonochromeRow!{Sample, false}(output, input, width, shift)
        }
    }
}

private func packMonochromeRow!{Sample, Studio: bool}(output: [*] u8, input: [*] const Sample, width: s32, shift: u32)
{
    const Rgb0 = cast(Math.Simd.U8x16, [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5])
    const Rgb1 = cast(Math.Simd.U8x16, [5_u8, 5, 6, 6, 6, 7, 7, 7, 8, 8, 8, 9, 9, 9, 10, 10])
    const Rgb2 = cast(Math.Simd.U8x16, [10_u8, 11, 11, 11, 12, 12, 12, 13, 13, 13, 14, 14, 14, 15, 15, 15])
    let rounding = shift ? 1_u16 << (shift - 1) : 0_u16
    var column   = 0_s32
    while column + 16 <= width
    {
        var samples = reducedSamples!{Sample}(input + column, shift, rounding)

        #static if Studio
        {
            samples = expandStudioSamples(samples)
        }

        let destination = output + 3 * column
        Math.Simd.store(destination, Math.Simd.shuffle(samples, Rgb0))
        Math.Simd.store(destination + 16, Math.Simd.shuffle(samples, Rgb1))
        Math.Simd.store(destination + 32, Math.Simd.shuffle(samples, Rgb2))
        column += 16
    }

    while column < width
    {
        var value = reducedSample!{Sample}(input[column], shift, rounding)

        #static if Studio
        {
            value = expandStudioSample(value)
        }

        let destination = output + 3 * column
        destination[0] = value
        destination[1] = value
        destination[2] = value
        column         += 1
    }
}

private func convertColorToRgb(planes: *const PlanarFrame, image: *Image, identityMatrix: bool) fail
{
    if not identityMatrix
    {
        planes.view().convertToRgb(image)
        return
    }

    if planes.chromaShift
    {
        fail InvalidFormatError{"HEIF identity color matrix requires full-resolution color planes"}
    }

    // With matrix coefficients zero, the coded planes contain green, blue, and red.
    convertIdentityToRgb!{u8}(image, planes.width, planes.height, planes.chromaR.storage(), planes.luma.storage(),
                              planes.chromaB.storage(), planes.strideLuma, 0, planes.studioRange)
}

private func convertIdentityToRgb!{Sample}(image: *Image, width, height: s32, red, green, blue: [*] const Sample, stride: u64, shift: u32, studioRange: bool)
{
    deref image = Image.create(width, height, .RGB8)
    let rows = Swag.partsOf(image.pixels.toSlice()[until image.byteCount], cast(u64, image.rowStride))
    parallel for |const rows, red, green, blue, width, stride, shift, studioRange| row in rows.count()
    {
        let start  = row * stride
        let output = rows.fromEnd(row).buffer
        if studioRange
        {
            packIdentityRow!{Sample, true}(output, red + start, green + start, blue + start, width, shift)
        }
        else
        {
            packIdentityRow!{Sample, false}(output, red + start, green + start, blue + start, width, shift)
        }
    }
}

func packIdentityRow!{Sample, Studio: bool}(output: [*] u8, red, green, blue: [*] const Sample, width: s32, shift: u32)
{
    const Rg0 = cast(Math.Simd.U8x16, [0_u8, 1, 128, 2, 3, 128, 4, 5, 128, 6, 7, 128, 8, 9, 128, 10])
    const Rg1 = cast(Math.Simd.U8x16, [1_u8, 128, 2, 3, 128, 4, 5, 128, 6, 7, 128, 8, 9, 128, 10, 11])
    const Rg2 = cast(Math.Simd.U8x16, [128_u8, 6, 7, 128, 8, 9, 128, 10, 11, 128, 12, 13, 128, 14, 15, 128])
    const B0  = cast(Math.Simd.U8x16, [128_u8, 128, 0, 128, 128, 1, 128, 128, 2, 128, 128, 3, 128, 128, 4, 128])
    const B1  = cast(Math.Simd.U8x16, [128_u8, 5, 128, 128, 6, 128, 128, 7, 128, 128, 8, 128, 128, 9, 128, 128])
    const B2  = cast(Math.Simd.U8x16, [10_u8, 128, 128, 11, 128, 128, 12, 128, 128, 13, 128, 128, 14, 128, 128, 15])
    let rounding = shift ? 1_u16 << (shift - 1) : 0_u16
    var column   = 0_s32
    while column + 16 <= width
    {
        var r = reducedSamples!{Sample}(red + column, shift, rounding)
        var g = reducedSamples!{Sample}(green + column, shift, rounding)
        var b = reducedSamples!{Sample}(blue + column, shift, rounding)
        #static if Studio
        {
            r = expandStudioSamples(r)
            g = expandStudioSamples(g)
            b = expandStudioSamples(b)
        }

        let redGreenLow  = Math.Simd.interleaveLow(r, g)
        let redGreenHigh = Math.Simd.interleaveHigh(r, g)
        let redGreenMid  = Math.Simd.align(redGreenLow, redGreenHigh, 10)
        let destination  = output + 3 * column
        Math.Simd.store(destination, Math.Simd.shuffle(redGreenLow, Rg0) | Math.Simd.shuffle(b, B0))
        Math.Simd.store(destination + 16, Math.Simd.shuffle(redGreenMid, Rg1) | Math.Simd.shuffle(b, B1))
        Math.Simd.store(destination + 32, Math.Simd.shuffle(redGreenHigh, Rg2) | Math.Simd.shuffle(b, B2))
        column += 16
    }

    while column < width
    {
        let destination = output + 3 * column
        let r = reducedSample!{Sample}(red[column], shift, rounding)
        let g = reducedSample!{Sample}(green[column], shift, rounding)
        let b = reducedSample!{Sample}(blue[column], shift, rounding)
        #static if Studio
        {
            destination[0] = expandStudioSample(r)
            destination[1] = expandStudioSample(g)
            destination[2] = expandStudioSample(b)
        }
        else
        {
            destination[0] = r
            destination[1] = g
            destination[2] = b
        }

        column += 1
    }
}

#[Swag.Inline]
private func reducedSamples!{Sample}(input: [*] const Sample, shift: u32, rounding: u16)->Math.Simd.U8x16
{
    #static if Sample == u16
    {
        let unpackedLow  = (Math.Simd.load(input) + rounding) >> shift
        let unpackedHigh = (Math.Simd.load(input + 8) + rounding) >> shift
        return Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, unpackedLow), cast #bit(Math.Simd.S16x8, unpackedHigh))
    }
    else
    {
        return Math.Simd.load(input)
    }
}

#[Swag.Inline]
private func reducedSample!{Sample}(input: Sample, shift: u32, rounding: u16)->u8
{
    #static if Sample == u16
    {
        return cast(u8, Math.min(255_u16, (input + rounding) >> shift))
    }
    else
    {
        return input
    }
}

#[Swag.Inline]
private func expandStudioSamples(samples: Math.Simd.U8x16)->Math.Simd.U8x16
{
    // Clamp before multiplying so the scaled samples fit in unsigned words.
    let limited = Math.min(Math.max(samples, Math.Simd.splat(16_u8)), Math.Simd.splat(235_u8)) - 16
    let low     = (Math.Simd.widenLow(limited) * 298 + 128) >> 8
    let high    = (Math.Simd.widenHigh(limited) * 298 + 128) >> 8
    return Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, low), cast #bit(Math.Simd.S16x8, high))
}

#[Swag.Inline]
private func expandStudioSample(sample: u8)->u8
{
    let limited = Math.clamp(cast(s32, sample), 16, 235) - 16
    return cast(u8, (298 * limited + 128) >> 8)
}

#[Swag.NoCopy]
private struct ItemDecoder
{
    decoder:       Hevc.Decoder
    configuration: [..] const u8 = ""
    lengthSize:    u32
    storage:       Array!{u8}
    av1:           Av1StillDecoder
}

impl ItemDecoder
{
    mtd decode(container: *const Container, item: *const Item, layout: *const Layout, options: DecodeOptions, opacity = false)->*Hevc.Frame fail
    {
        if item.kind == Av1Id
        {
            let picture = try container.itemBytes(item, ref .storage)
            return try .av1.decode(picture, layout, options, opacity)
        }

        if item.kind != Hvc1Id and item.kind != Hev1Id
        {
            fail UnsupportedFormatError{"HEIF image item uses an unsupported image codec"}
        }

        if not layout.configuration.count
        {
            fail InvalidFormatError{"HEIF image item has no HEVC configuration"}
        }

        let bytes = try container.itemBytes(item, ref .storage)
        .decoder.reset()
        .decoder.monochromeStillOnly = true
        .decoder.lumaOnly = opacity
        if .configuration.buffer != layout.configuration.buffer or item.kind == Hev1Id
        {
            for ref sequence in .decoder.sps
            {
                sequence.valid = false
            }

            for ref picture in .decoder.pps
            {
                picture.valid = false
            }

            .configuration = layout.configuration
            .lengthSize    = try Hevc.readConfigurationArrays(ref .decoder, .configuration, parameterSetsOnly: true)
        }

        try .checkSequence(layout, options, opacity)
        var offset  = 0_u64
        var started = false
        while offset < bytes.count
        {
            if .lengthSize > bytes.count - offset
            {
                fail InvalidFormatError{"HEIF item ends with a truncated HEVC NAL length"}
            }

            var length = 0_u64
            for index in .lengthSize
            {
                length = (length << 8) | cast(u64, bytes[offset + cast(u64, index)])
            }

            offset += .lengthSize
            if length < 3 or length > bytes.count - offset
            {
                fail InvalidFormatError{"HEIF item contains a truncated HEVC NAL unit"}
            }

            let nalType = cast(u32, (bytes[offset] >> 1) & 0x3F)
            if nalType < Hevc.NalVps
            {
                // Intra slices of any picture type decode alone. Predicted ones fail in the decoder, which
                // holds no reference picture here.
                if started and (bytes[offset + 2] & 0x80) != 0
                {
                    fail UnsupportedFormatError{"HEIF item must contain one HEVC picture"}
                }
            }
            else if nalType == Hevc.NalSps or nalType == Hevc.NalPps
            {
                if started
                {
                    fail InvalidFormatError{"HEIF item changes HEVC parameter sets after picture data"}
                }

                // Some cameras repeat the sets from hvcC inside an hvc1 item. A following item
                // must still start from its own hvcC, even when both share one property.
                .configuration = ""
            }

            let beginsPicture = try .decoder.readNalUnit(bytes[offset until offset + length])
            started = started or beginsPicture
            if nalType == Hevc.NalSps
            {
                try .checkSequence(layout, options, opacity)
            }

            offset += length
        }

        let frame = try .decoder.finishStillPicture()
        if not frame
        {
            fail InvalidFormatError{"HEIF item has no complete HEVC picture"}
        }

        return frame
    }

    mtd const color(layout: *const Layout, frame: *const Hevc.Frame)->TileColor
    {
        return layout.codedColor(frame, .av1.decoder ? .av1.matrixCoefficients : .decoder.activeSps!.matrixCoefficients)
    }

    private mtd const checkSequence(layout: *const Layout, options: DecodeOptions, opacity: bool) fail
    {
        for ref sequence in .decoder.sps where sequence.valid
        {
            if sequence.visibleWidth() != cast(u32, layout.width) or sequence.visibleHeight() != cast(u32, layout.height)
            {
                fail InvalidFormatError{"HEIF item's HEVC geometry does not match its spatial extents"}
            }

            if not opacity and not layout.hasColor
            {
                try layout.checkCodedTransfer(sequence.transferCharacteristics)
            }

            let format = opacity ? PixelFormat.Gray8 : PixelFormat.RGB8
            try checkGeometry(cast(s32, sequence.width), cast(s32, sequence.height), options, format)
        }
    }
}
