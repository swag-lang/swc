//! Format: HEIF/HEIC still pictures containing HEVC, AV1, JPEG, JPEG 2000, or uncompressed samples.
//! Supported: HEVC 4:2:0, 4:2:2, and 4:4:4 stills through 12 bits, grids, overlays, identity-derived items, thumbnails, and whole-pixel apertures.
//! Item rotations and mirrors follow the order declared in the file.
//! Supported: Monochrome and GBR HEVC and AV1 stills and their alpha auxiliary images.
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
// Identity-derived images apply their source transformations first. The decoder applies
// whole-pixel clean apertures, rotations, and mirrors in item property order. Grid tile apertures must align
// with their chroma sampling grid.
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
    return reduced ? (try container.decodeReducedPreview(preferredSide, options)) :
           (try container.decodeThumbnail(preferredSide, options))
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
    if decoder.video.kind != PictureHevc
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

    mtd const decodeItem(id: u32, options: DecodeOptions, traversal: maybe *OverlayTraversal = null)->Image fail
    {
        try checkDecodeCancellation()
        let resolved       = try .resolveImage(id)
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

        let layout = resolved.outputLayout()
        let size   = layout.displaySize()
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

        let sourceFormat = isUncompressed ? source.uncompressed.pixelFormat() :
                           isJpeg2000 ? jpeg2000.pixelFormat :
                           av1.monochrome ? (av1.bitDepth > 8 ? PixelFormat.Gray16 : PixelFormat.Gray8) :
                           hasIntrinsicAlpha ? PixelFormat.RGBA8 : PixelFormat.RGB8
        var pixelFormat = sourceFormat
        if resolved.alpha.item
        {
            switch sourceFormat
            {
            case .RGB16, .Gray16: pixelFormat = .RGBA16
            case .RGB8, .Gray8:   pixelFormat = alphaFormat == .Gray16 ? .RGBA16 : .RGBA8
            default: fail UnsupportedFormatError{"HEIF alpha auxiliary requires monochrome or RGB color samples"}
            }
        }

        if not options.decodePixels
        {
            try checkGeometry(size.width, size.height, options, pixelFormat)
            var result = Image.describe(size.width, size.height, pixelFormat, alphaMode: resolved.alpha.mode)
            if options.decodeMetadata
            {
                if isJpeg2000
                {
                    result.metadata = #move jpeg2000.metadata
                }

                .writeMetadata(id, layout, ref result)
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
            var planes: PlanarFrame
            let components = try .decodeGrid(item, resolved.sourceId, source, options, ref planes)
            if layout.hasColor
            {
                planes.studioRange = not layout.fullRange
                planes.matrix      = layout.matrix
            }

            if components.monochrome
            {
                convertMonochromeToRgb!{u8}(ref result, planes.width, planes.height, planes.luma.storage(),
                                            planes.strideLuma, 0, planes.studioRange)
            }
            else
            {
                let identity = layout.hasColor ? layout.identityMatrix : components.identityMatrix
                try convertColorToRgb(ref planes, ref result, identity)
            }
        }
        else
        {
            var decoder: ItemDecoder
            let frame = try decoder.decode(me, item, source, options)
            let color = decoder.color(layout, frame)
            if av1.monochrome
            {
                result = #move grayscaleImage(frame, sourceFormat, color.studioRange)
            }
            else if frame.chromaWidth
            {
                if color.identityMatrix
                {
                    if frame.subWidthC != 1 or frame.subHeightC != 1
                    {
                        fail InvalidFormatError{"HEIF identity color matrix requires full-resolution color planes"}
                    }

                    let left  = cast(s32, frame.cropLeft)
                    let top   = cast(s32, frame.cropTop)
                    let red   = frame.chromaAtMutable(1, left, top)
                    let green = unwrap frame.lumaAt(left, top)
                    let blue  = frame.chromaAtMutable(0, left, top)
                    convertIdentityToRgb!{u16}(ref result, source.width, source.height, red, green, blue,
                                               frame.strideLuma, frame.bitDepth - 8, color.studioRange)
                }
                else
                {
                    var planes: PlanarFrame
                    frame.writePlanar(ref planes)
                    planes.studioRange = color.studioRange
                    planes.matrix      = color.matrix
                    planes.view().convertToRgb(ref result)
                }
            }
            else
            {
                let samples = unwrap frame.lumaAt(cast(s32, frame.cropLeft), cast(s32, frame.cropTop))
                convertMonochromeToRgb!{u16}(ref result, source.width, source.height, samples,
                                             frame.strideLuma, frame.bitDepth - 8, color.studioRange)
            }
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
            .writeMetadata(id, layout, ref result)
        }

        return #move result
    }

    mtd const resolveAlpha(id: u32, size: {width, height: s32})->ResolvedImage fail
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

    mtd const attachAlpha(image: *Image, alpha: *const ResolvedImage, mode: AlphaMode, alphaFormat, pixelFormat: PixelFormat, options: DecodeOptions) fail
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
                discard try .decodeGrid(alpha.source, alpha.sourceId, layout, options, null, ref mask)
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

        if pixelFormat == .RGBA16
        {
            image.convertTo(.RGB16)
            mask.convertTo(.Gray16)
            var packed  = Image.create(image.width, image.height, .RGBA16, alphaMode: mode)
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
            deref image     = #move packed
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
                step.hasColor       = parent.hasColor
                step.fullRange      = parent.fullRange
                step.matrix         = parent.matrix
                step.identityMatrix = parent.identityMatrix
            }

            result.transforms.add(step)
        }

        return #move result
    }
}

private struct Aperture
{
    left, top, width, height: s32
    orientation: u32 = 1
}

private struct AlphaAssociation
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
    alpha:             AlphaAssociation
}

private struct ResolvedImage
{
    source:       *const Item
    sourceId:     u32
    sourceLayout: Layout
    transforms:   Array!{Layout}
    alpha:        AlphaAssociation
    alphaSize:    {width, height: s32}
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
    mtd const displaySize()->{width, height: s32}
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
        let width  = try apertureExtent(stream)
        let height = try apertureExtent(stream)
        let turned = .aperture.orientation >= 5
        .aperture.left   = try apertureOrigin(stream, turned ? .height : .width, width)
        .aperture.top    = try apertureOrigin(stream, turned ? .width : .height, height)
        .aperture.width  = width
        .aperture.height = height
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

    mtd const writeIccProfile(image: *Image)
    {
        if .icc.count
        {
            var record = ImageMetadata{signature: ColorId}
            record.tag.add(cast([..] const u8, "ICC"))
            record.value.add(.icc)
            image.metadata.add(#move record)
        }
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
    {
        let kind = try stream.readBigEndian!{u32}()
        switch kind
        {
        case IccProfileId, IccRestrictedId: .icc = stream.remainingBytes()

        case NclxId: discard try stream.readBigEndian!{u16}()     // Color primaries.
            let transfer     = try stream.readBigEndian!{u16}()
            let coefficients = try stream.readBigEndian!{u16}()
            let range        = try stream.readNative!{u8}()
            if transfer == 16 or transfer == 18
            {
                fail UnsupportedFormatError{"HEIF image uses an HDR transfer function"}
            }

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
    mtd const writeMetadata(id: u32, layout: *const Layout, image: *Image)
    {
        layout.writeIccProfile(image)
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

    mtd const decodeGrid(item: *const Item, id: u32, layout: *const Layout, options: DecodeOptions, picture: maybe *PlanarFrame, mask: maybe *Image = null)->{monochrome, identityMatrix: bool} fail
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

        var tiles: Array!{GridTile}
        tiles.reserve(item.sources.count)
        var laneBytes    = 0_u64
        var sharesSource = true
        for sourceId in item.sources
        {
            let tile = try .resolveGridTile(sourceId, id, options, mask != null)
            if tiles.count and
               (tile.region.width != tiles[0].region.width or
                tile.region.height != tiles[0].region.height or
                (picture and tile.chromaFormat != tiles[0].chromaFormat))
            {
                fail InvalidFormatError{"HEIF grid has inconsistent tile geometry or chroma"}
            }

            sharesSource = sharesSource and (not tiles.count or tile.item == tiles[0].item)
            laneBytes    = Math.max(laneBytes, cast(u64, tile.layout.width) * cast(u64, tile.layout.height) * 8)
            tiles.add(tile)
        }

        let tile             = ref tiles[0]
        let subsampledWidth  = tile.chromaFormat == 1 or tile.chromaFormat == 2
        let subsampledHeight = tile.chromaFormat == 1
        let tileWidth        = tile.region.width
        let tileHeight       = tile.region.height
        let fullWidth        = cast(u64, tileWidth) * cast(u64, columns)
        let fullHeight       = cast(u64, tileHeight) * cast(u64, rows)
        if width > fullWidth or
           height > fullHeight or
           width <= fullWidth - cast(u64, tileWidth) or
           height <= fullHeight - cast(u64, tileHeight) or
           (picture and
            ((columns > 1 and subsampledWidth and (tileWidth & 1) != 0) or
             (rows > 1 and subsampledHeight and (tileHeight & 1) != 0)))
        {
            fail InvalidFormatError{"HEIF grid has inconsistent tile dimensions"}
        }

        if picture
        {
            picture.resize(layout.width, layout.height, chromaShift: tile.chromaFormat == 3 ? 0 : 1, fullHeightChroma: tile.chromaFormat == 2)
            if not tile.chromaFormat
            {
                Memory.set(picture.chromaB.storage(), 128, picture.chromaB.count)
                Memory.set(picture.chromaR.storage(), 128, picture.chromaR.count)
            }
        }

        let budget    = Math.max(1_u64, GridScratchBudget / laneBytes)
        let laneCount = sharesSource ? 1_u64 : Math.min(tiles.count, Math.min(MaxGridLanes, Math.min(budget, cast(u64, Swag.workerCount()) + 1)))
        var context   = GridDecode{me, tiles.toSlice(), layout, picture, mask, options, columns, tileWidth, tileHeight, laneCount}
        try parallel for |ref context| lane in laneCount
        {
            try context.decodeLane(lane)
        }

        if not picture
        {
            return {false, false}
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

        picture.studioRange = layout.hasColor ? not layout.fullRange : color.studioRange
        picture.matrix      = layout.hasColor ? layout.matrix : color.matrix
        return {not tile.chromaFormat, layout.hasColor ? layout.identityMatrix : color.identityMatrix}
    }

    mtd const resolveGridTile(id, gridId: u32, options: DecodeOptions, alpha: bool)->GridTile fail
    {
        let resolved = try .resolveImage(id, ancestor: gridId)
        if resolved.alpha.item
        {
            fail UnsupportedFormatError{"HEIF grid tile contains its own alpha auxiliary image"}
        }

        let isAv1 = resolved.source.kind == Av1Id
        if not isAv1 and resolved.source.kind != Hvc1Id and resolved.source.kind != Hev1Id
        {
            fail UnsupportedFormatError{"HEIF grid requires coded HEVC or AV1 tiles"}
        }

        var layout = resolved.sourceLayout
        try checkGeometry(layout.width, layout.height, options, alpha ? .Gray8 : .RGB8)
        let configuration = layout.configuration
        var chromaFormat  = configuration.count >= 23 ? configuration[16] & 3 : 1_u8
        if isAv1
        {
            chromaFormat = (try Av1.readConfigurationRecord(configuration)).chromaFormat()
        }

        var region = TileRegion{width: layout.width, height: layout.height}
        try region.applyCrop(ref layout)
        for ref step in resolved.transforms
        {
            try region.applyCrop(step)
        }

        if not alpha and
           (((chromaFormat == 1 or chromaFormat == 2) and (region.left & 1) != 0) or
            (chromaFormat == 1 and (region.top & 1) != 0))
        {
            fail UnsupportedFormatError{"HEIF grid tile aperture is not aligned with its chroma samples"}
        }

        let output = resolved.outputLayout()
        layout.hasColor       = output.hasColor
        layout.fullRange      = output.fullRange
        layout.matrix         = output.matrix
        layout.identityMatrix = output.identityMatrix
        return GridTile{resolved.source, layout, region, chromaFormat}
    }
}

private const MaxGridLanes      = 8_u64
private const GridScratchBudget = 256 * 1024 * 1024_u64

private struct TileRegion
{
    left, top, width, height: s32
}

impl TileRegion
{
    mtd applyCrop(layout: *const Layout) fail
    {
        if layout.orientation() != 1 or (layout.aperture.width and layout.aperture.orientation != 1)
        {
            fail UnsupportedFormatError{"HEIF grid tiles cannot be rotated or mirrored"}
        }

        if layout.aperture.width
        {
            .left   += layout.aperture.left
            .top    += layout.aperture.top
            .width  = layout.aperture.width
            .height = layout.aperture.height
        }
    }
}

private struct GridTile
{
    item:         *const Item
    layout:       Layout
    region:       TileRegion
    chromaFormat: u8
}

private struct GridDecode
{
    container:  *const Container
    tiles:      [..] const GridTile
    layout:     *const Layout
    picture:    maybe *PlanarFrame
    mask:       maybe *Image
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
                let picture = unwrap .picture
                let chroma  = tile.chromaFormat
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

                frame.writePlanarRegion(picture, left, top, region.left, region.top, region.width, region.height)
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

private struct TileColor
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

private func apertureExtent(stream: *ByteStream)->s32 fail
{
    let numerator   = try stream.readBigEndian!{u32}()
    let denominator = try stream.readBigEndian!{u32}()
    if not numerator or not denominator or numerator / denominator > S32.Max
    {
        fail InvalidFormatError{"HEIF clean aperture has an invalid dimension"}
    }

    if numerator % denominator
    {
        fail UnsupportedFormatError{"HEIF clean aperture dimensions must address whole pixels"}
    }

    return cast(s32, numerator / denominator)
}

private func apertureOrigin(stream: *ByteStream, extent, cleanExtent: s32)->s32 fail
{
    let offset      = cast(s64, try stream.readBigEndian!{s32}())
    let denominator = cast(s64, try stream.readBigEndian!{u32}())
    if not denominator or cleanExtent > extent
    {
        fail InvalidFormatError{"HEIF clean aperture exceeds the image extent"}
    }

    // The offset is measured from the image center and can fall between pixel centers.
    let space   = cast(s64, extent - cleanExtent)
    let origin  = space * denominator + 2 * offset
    let divisor = 2 * denominator
    if origin < 0 or origin / divisor > space
    {
        fail InvalidFormatError{"HEIF clean aperture exceeds the image extent"}
    }

    if origin % divisor
    {
        fail UnsupportedFormatError{"HEIF clean aperture must start at a whole pixel"}
    }

    return cast(s32, origin / divisor)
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
    parallel for |image, samples, stride, shift, studioRange| row in height
    {
        let input  = samples + row * stride
        let output = image.pixels.storage() + (cast(u64, image.height - 1) - row) * cast(u64, image.rowStride)
        if studioRange
        {
            packMonochromeRow!{Sample, true}(output, input, image.width, shift)
        }
        else
        {
            packMonochromeRow!{Sample, false}(output, input, image.width, shift)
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
    parallel for |image, red, green, blue, stride, shift, studioRange| row in height
    {
        let start  = row * stride
        let output = image.pixels.storage() + (cast(u64, image.height - 1) - row) * cast(u64, image.rowStride)
        if studioRange
        {
            packIdentityRow!{Sample, true}(output, red + start, green + start, blue + start, image.width, shift)
        }
        else
        {
            packIdentityRow!{Sample, false}(output, red + start, green + start, blue + start, image.width, shift)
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
        .decoder.allowIdentityMatrix = true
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
                if not Hevc.isIrapNal(nalType) or (started and (bytes[offset + 2] & 0x80) != 0)
                {
                    fail UnsupportedFormatError{"HEIF item must contain one independently coded HEVC picture"}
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
        if layout.hasColor
        {
            return {not layout.fullRange, layout.matrix, layout.identityMatrix}
        }

        // HEIF uses BT.601 when neither the container nor the coded picture names a matrix.
        let coefficients = .av1.decoder ? .av1.matrixCoefficients : .decoder.activeSps!.matrixCoefficients
        let matrix       = coefficients == 2 ? YuvMatrix.Bt601 : frame.matrix
        return {frame.studioRange, matrix, coefficients == 0}
    }

    private mtd const checkSequence(layout: *const Layout, options: DecodeOptions, opacity: bool) fail
    {
        for ref sequence in .decoder.sps where sequence.valid
        {
            if sequence.visibleWidth() != cast(u32, layout.width) or sequence.visibleHeight() != cast(u32, layout.height)
            {
                fail InvalidFormatError{"HEIF item's HEVC geometry does not match its spatial extents"}
            }

            if not opacity and (sequence.transferCharacteristics == 16 or sequence.transferCharacteristics == 18)
            {
                fail UnsupportedFormatError{"HEIF image uses an HDR transfer function"}
            }

            let format = opacity ? PixelFormat.Gray8 : PixelFormat.RGB8
            try checkGeometry(cast(s32, sequence.width), cast(s32, sequence.height), options, format)
        }
    }
}
