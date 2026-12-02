//! Format: HEIF/HEIC still pictures containing HEVC Main and Main 10.
//! Supported: HEVC Main and Main 10, supported intra 4:2:2 and 4:4:4, grids, identity-derived items, thumbnails, and whole-pixel apertures.
//! Item rotations and mirrors follow the order declared in the file.
//! Supported: HEVC alpha auxiliary images as full-range opacity, including monochrome HEVC.
//! Not supported: Fractional apertures, HDR transfer functions, other image codecs, or sequences.
//! Role: Decodes an HEIF primary image through the native HEVC decoder and the Pixel registry.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

const DecoderFormat = ImageFormat{"HEIF - High Efficiency Image File Format", ".heic;.heif;.hif"}

// Reports whether `fileName` has a registered HEIF still-image extension, ignoring case.
public func matchesFileName(fileName: string)->bool => DecoderFormat.matches(fileName)

// Registers the native decoder of HEIF still pictures with [[Pixel.Image]].
//
// Reads HEVC Main, Main 10, and supported intra 4:2:2 and 4:4:4 stills and grids as upright RGB8 pixels.
// An HEVC alpha auxiliary image produces RGBA8 and preserves the container's alpha mode.
// Identity-derived images apply their source transformations first. The decoder applies
// whole-pixel clean apertures, rotations, and mirrors in item property order. Grid tile apertures must align
// with their chroma sampling grid.
// Call during startup, before using the shared image registry from worker threads. Registration
// is idempotent. Files are selected by `.heic`, `.heif`, or `.hif`.
public func registerImageDecoder()
{
    Image.registerDecoder!{Decoder}()
}

// Loads an upright RGB8 or RGBA8 thumbnail stored in an HEIF still picture.
//
// A zero `preferredSide` selects the largest supported thumbnail. Otherwise, selects the
// smallest one whose longer side reaches `preferredSide` pixels and falls back to the largest.
// Selection uses pixel area. HEVC and JPEG thumbnails are decoded under the input and output
// limits in `options`. An unusable candidate is skipped when a different thumbnail can decode.
// Fails with `UnsupportedFormatError` when the container has no supported thumbnail and
// propagates file access or decoding errors when none of the available thumbnails can be read.
public func loadThumbnail(fileName: string, options: DecodeOptions = {}, preferredSide: u32 = 0)->Image fail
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
    return try container.decodeThumbnail(preferredSide, options)
}

private struct Decoder {}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: const [..] u8, options: DecodeOptions)->Image fail
    {
        let container = try openContainer(bytes)
        return try container.decodeItem(container.primary, options)
    }
}

private struct ThumbnailCandidate
{
    item:          u32
    area:          u64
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
            let item = resolved.source
            let isHevc = item.kind == Hvc1Id or item.kind == Hev1Id
            if not isHevc and item.kind != GridId and item.kind != JpegId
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
            let area = cast(u64, size.width) * cast(u64, size.height)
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
                return try .decodeItem(candidate.item, options, allowJpeg: true)
            }

            // A wrong geometry or unsupported bitstream in one candidate need not hide a
            // separately coded thumbnail. Keep the error if none of the candidates work.
            let image = catch .decodeItem(candidate.item, options, allowJpeg: true) { continue }
            return #move image
        }

        fail UnsupportedFormatError{"HEIF contains no supported thumbnail"}
    }

    mtd const decodeItem(id: u32, options: DecodeOptions, allowJpeg = false)->Image fail
    {
        try checkDecodeCancellation()
        let resolved = try .resolveImage(id)
        let item = resolved.source
        let isJpeg = allowJpeg and item.kind == JpegId
        if item.kind != GridId and item.kind != Hvc1Id and item.kind != Hev1Id and not isJpeg
        {
            fail UnsupportedFormatError{"HEIF image item uses an unsupported image codec"}
        }

        let layout = resolved.outputLayout()
        let size = layout.displaySize()
        let pixelFormat = resolved.alpha.item ? PixelFormat.RGBA8 : PixelFormat.RGB8
        if not options.decodePixels
        {
            try checkGeometry(size.width, size.height, options, pixelFormat)
            if resolved.alpha.item
            {
                discard try .resolveAlpha(resolved.alpha.item, resolved.alphaSize)
            }

            var result = Image.describe(size.width, size.height, pixelFormat, alphaMode: resolved.alpha.mode)
            if options.decodeMetadata
            {
                .writeMetadata(id, layout, &result)
            }

            return #move result
        }

        let source = &resolved.sourceLayout
        var format = PixelFormat.RGB8
        try source.checkTransformGeometry(options, format)
        try source.checkAlphaGeometry(options)
        if source.alpha.item
        {
            format = .RGBA8
        }

        for &step in resolved.transforms
        {
            try step.checkTransformGeometry(options, format)
            try step.checkAlphaGeometry(options)
            if step.alpha.item
            {
                format = .RGBA8
            }
        }

        var result: Image
        if isJpeg
        {
            var storage: Array!{u8}
            let bytes = try .itemBytes(item, &storage)
            result = #move try Image.decode("thumbnail.jpg", bytes, options)
            if result.width != source.width or result.height != source.height
            {
                fail InvalidFormatError{"HEIF JPEG thumbnail does not match its spatial extents"}
            }

            result.convertTo(.RGB8)
            Exif.resetOrientation(&result.metadata)
        }
        else
        {
            var planes: PlanarFrame
            if item.kind == GridId
            {
                try .decodeGrid(item, resolved.sourceId, source, options, &planes)
                if layout.hasColor
                {
                    planes.studioRange = not layout.fullRange
                    planes.matrix      = layout.matrix
                }
            }
            else
            {
                var decoder: ItemDecoder = {}
                let frame = try decoder.decode(me, item, source, options)
                let color = decoder.color(layout, frame)
                frame.writePlanar(&planes)
                planes.studioRange = color.studioRange
                planes.matrix      = color.matrix
            }

            planes.view().convertToRgb(&result)
        }

        source.transform(&result)
        if source.alpha.item
        {
            try .attachAlpha(&result, source.alpha, options)
        }

        for &step in resolved.transforms
        {
            step.transform(&result)
            if step.alpha.item
            {
                try .attachAlpha(&result, step.alpha, options)
            }
        }

        if options.decodeMetadata
        {
            .writeMetadata(id, layout, &result)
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

        if mask.source.kind != Hvc1Id and mask.source.kind != Hev1Id and mask.source.kind != GridId
        {
            fail UnsupportedFormatError{"HEIF alpha auxiliary image requires coded HEVC or a grid of HEVC tiles"}
        }

        let dimensions = mask.outputLayout().displaySize()
        if dimensions.width != size.width or dimensions.height != size.height
        {
            fail UnsupportedFormatError{"HEIF alpha and color require matching display dimensions"}
        }

        return #move mask
    }

    mtd const attachAlpha(image: *Image, association: AlphaAssociation, options: DecodeOptions) fail
    {
        let alpha = try .resolveAlpha(association.item, {width: image.width, height: image.height})
        let layout = &alpha.sourceLayout
        try layout.checkTransformGeometry(options, .Gray8)
        for &step in alpha.transforms
        {
            try step.checkTransformGeometry(options, .Gray8)
        }

        try checkDecodeCancellation()
        var mask = Image.create(layout.width, layout.height, .Gray8)
        if alpha.source.kind == GridId
        {
            try .decodeGrid(alpha.source, alpha.sourceId, layout, options, null, &mask)
        }
        else
        {
            var decoder: ItemDecoder = {}
            decoder.decoder.allowMonochrome = true
            let frame = try decoder.decode(me, alpha.source, layout, options)
            frame.writeAlphaRegion(&mask, 0, 0, 0, 0, mask.width, mask.height)
        }
        layout.transform(&mask)
        for &step in alpha.transforms
        {
            step.transform(&mask)
        }

        var packed = Image.create(image.width, image.height, .RGBA8, alphaMode: association.mode)
        let pixels = image.pixels.storage()
        let samples = mask.pixels.storage()
        let output = packed.pixels.storage()
        for index in mask.pixels.count
        {
            let source = pixels + 3 * index
            let destination = output + 4 * index
            destination[0] = source[0]
            destination[1] = source[1]
            destination[2] = source[2]
            destination[3] = samples[index]
        }

        packed.metadata = #move image.metadata
        image[] = #move packed
    }

    // An identity has no coded data. Resolve its inputs before looking at any pixels, so the
    // geometry probe and the decoder share the same validation and transform order.
    mtd const resolveImage(id: u32, ancestor = 0_u32)->ResolvedImage fail
    {
        var links: Array!{u32}
        var visited: HashTable!{u32, bool}
        var sourceId = id
        var item = try .requireItem(sourceId)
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
            item = try .requireItem(sourceId)
        }

        if sourceId == ancestor
        {
            fail InvalidFormatError{"HEIF derived image references form a cycle"}
        }

        var result = ResolvedImage{source: item, sourceId: sourceId, sourceLayout: try .imageLayout(item)}
        result.sourceLayout.alpha = try .findAlphaImage(sourceId)
        result.alpha = result.sourceLayout.alpha
        result.alphaSize = result.sourceLayout.displaySize()
        for index in links.count
        {
            let parent = result.outputLayout()
            let size = parent.displaySize()
            let stepId = links[links.count - 1 - index]
            var step = try .imageLayout(try .requireItem(stepId), size.width, size.height)
            step.alpha = try .findAlphaImage(stepId)
            if step.alpha.item
            {
                if result.alpha.item
                {
                    fail UnsupportedFormatError{"HEIF identity chain has multiple alpha images"}
                }

                result.alpha = step.alpha
                result.alphaSize = step.displaySize()
            }
            if not step.icc.count
            {
                step.icc = parent.icc
            }

            if not step.hasColor
            {
                step.hasColor  = parent.hasColor
                step.fullRange = parent.fullRange
                step.matrix    = parent.matrix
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

private struct Layout
{
    width:        s32
    height:       s32
    configuration: const [..] u8 = ""
    rotation:     u8       // Clockwise turns, followed by a horizontal mirror when set.
    mirrored:     bool
    aperture:     Aperture
    icc:          const [..] u8 = ""
    hasColor:     bool
    fullRange:    bool
    matrix:       YuvMatrix = .Bt601
    alpha:        AlphaAssociation
}

private struct ResolvedImage
{
    source:       const *Item
    sourceId:     u32
    sourceLayout: Layout
    transforms:   Array!{Layout}
    alpha:        AlphaAssociation
    alphaSize:    {width, height: s32}
}

impl ResolvedImage
{
    mtd const outputLayout()->const *Layout
    {
        return .transforms.count ? &.transforms[.transforms.count - 1] : &.sourceLayout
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

    mtd const checkAlphaGeometry(options: DecodeOptions) fail
    {
        if .alpha.item
        {
            let size = .displaySize()
            try checkGeometry(size.width, size.height, options, .RGBA8)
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

            image[] = #move image.cropped(.aperture.left, .aperture.top, .aperture.width, .aperture.height)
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
        .aperture.left = try apertureOrigin(stream, turned ? .height : .width, width)
        .aperture.top  = try apertureOrigin(stream, turned ? .width : .height, height)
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
            record.tag.add(cast(const [..] u8, "ICC"))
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
        case IccProfileId, IccRestrictedId:
            .icc = stream.remainingBytes()
        case NclxId:
            discard try stream.readBigEndian!{u16}()    // Color primaries.
            let transfer     = try stream.readBigEndian!{u16}()
            let coefficients = try stream.readBigEndian!{u16}()
            let range        = try stream.readNative!{u8}()
            if transfer == 16 or transfer == 18
            {
                fail UnsupportedFormatError{"HEIF image uses an HDR transfer function"}
            }

            .hasColor  = true
            .fullRange = (range & 0x80) != 0
            switch coefficients
            {
            case 1:          .matrix = .Bt709
            case 2, 5, 6:    .matrix = .Bt601
            case 9:          .matrix = .Bt2020
            default:
                fail UnsupportedFormatError{"HEIF image uses an unsupported color matrix"}
            }
        }
    }
}

impl Container
{
    mtd const writeMetadata(id: u32, layout: const *Layout, image: *Image)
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

            let bytes  = catch .itemBytes(item, &storage) { continue }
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
            record.tag.add(cast(const [..] u8, "Exif"))
            record.value.add(payload)
            image.metadata.add(#move record)
            Exif.resetOrientation(&image.metadata)
            break
        }
    }

    mtd const imageLayout(item: const *Item, inheritedWidth = 0_s32, inheritedHeight = 0_s32)->Layout fail
    {
        var result: #returntype = {}
        var apertureBytes: const [..] u8 = ""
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

                try result.readDimensions(&stream)
            case ConfigId:
                result.configuration = stream.remainingBytes()
            case ColorId:
                try result.readColor(&stream)
            case RotationId:
                result.addRotation(try stream.readNative!{u8}())
            case MirrorId:
                result.addMirror(try stream.readNative!{u8}())
            case ApertureId:
                if apertureBytes.count or stream.remainingBytes().count != 32
                {
                    fail InvalidFormatError{"HEIF image has an invalid or repeated clean aperture"}
                }

                apertureBytes = stream.remainingBytes()
                result.aperture.orientation = result.orientation()
                result.rotation = 0
                result.mirrored = false
            case PixelInfoId:
                // The HEVC parameter sets report the decoded planes and precision.
                continue
            case AuxTypeId:
                discard try readVersion(&stream, 0)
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
            try result.readAperture(&aperture)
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
                discard try readVersion(&stream, 0)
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

    mtd const decodeGrid(item: const *Item, id: u32, layout: const *Layout, options: DecodeOptions, picture: *PlanarFrame?, mask: *Image? = null) fail
    {
        var storage: Array!{u8}
        let descriptor = try .itemBytes(item, &storage)
        var reader = ByteStream.openRead(descriptor)
        if try reader.readNative!{u8}() != 0
        {
            fail UnsupportedFormatError{"HEIF grid uses an unknown version"}
        }

        let flags   = try reader.readNative!{u8}()
        let rows    = cast(u32, try reader.readNative!{u8}()) + 1
        let columns = cast(u32, try reader.readNative!{u8}()) + 1
        let size    = (flags & 1) != 0 ? 4_u32 : 2_u32
        let width   = try readSized(&reader, size)
        let height  = try readSized(&reader, size)
        if item.sources.count != cast(u64, rows) * cast(u64, columns) or
           width != cast(u64, layout.width) or height != cast(u64, layout.height)
        {
            fail InvalidFormatError{"HEIF grid geometry does not match its tiles or properties"}
        }

        var tiles: Array!{GridTile}
        tiles.reserve(item.sources.count)
        var laneBytes = 0_u64
        var sharesSource = true
        for sourceId in item.sources
        {
            let tile = try .resolveGridTile(sourceId, id, options, mask != null)
            if tiles.count and (tile.region.width != tiles[0].region.width or tile.region.height != tiles[0].region.height or
                                (picture and tile.chromaFormat != tiles[0].chromaFormat))
            {
                fail InvalidFormatError{"HEIF grid has inconsistent tile geometry or chroma"}
            }

            sharesSource = sharesSource and (not tiles.count or tile.item == tiles[0].item)
            laneBytes = Math.max(laneBytes, cast(u64, tile.layout.width) * cast(u64, tile.layout.height) * 8)
            tiles.add(tile)
        }

        let tile = &tiles[0]
        let subsampledWidth = tile.chromaFormat != 3
        let subsampledHeight = tile.chromaFormat == 1
        let tileWidth  = tile.region.width
        let tileHeight = tile.region.height
        let fullWidth  = cast(u64, tileWidth) * cast(u64, columns)
        let fullHeight = cast(u64, tileHeight) * cast(u64, rows)
        if width > fullWidth or height > fullHeight or width <= fullWidth - cast(u64, tileWidth) or
           height <= fullHeight - cast(u64, tileHeight) or
           (picture and ((columns > 1 and subsampledWidth and (tileWidth & 1) != 0) or
                         (rows > 1 and subsampledHeight and (tileHeight & 1) != 0)))
        {
            fail InvalidFormatError{"HEIF grid has inconsistent tile dimensions"}
        }

        if picture
        {
            picture.resize(layout.width, layout.height, chromaShift: subsampledWidth ? 1 : 0,
                           fullHeightChroma: tile.chromaFormat == 2)
        }
        let budget    = Math.max(1_u64, GridScratchBudget / laneBytes)
        let laneCount = sharesSource ? 1_u64 : Math.min(tiles.count, Math.min(MaxGridLanes, Math.min(budget, cast(u64, Swag.workerCount()) + 1)))
        var context = GridDecode{me, tiles.toSlice(), layout, picture, mask, options, columns, tileWidth, tileHeight, laneCount}
        try parallel for |&context| lane in laneCount
        {
            try context.decodeLane(lane)
        }

        if not picture
        {
            return
        }

        let color = context.colors[0]
        if not layout.hasColor
        {
            for lane in laneCount where context.colors[lane].studioRange != color.studioRange or context.colors[lane].matrix != color.matrix
            {
                fail UnsupportedFormatError{"HEIF grid tiles use inconsistent color encoding"}
            }
        }

        picture.studioRange = layout.hasColor ? not layout.fullRange : color.studioRange
        picture.matrix      = layout.hasColor ? layout.matrix : color.matrix

    }
    mtd const resolveGridTile(id, gridId: u32, options: DecodeOptions, alpha: bool)->GridTile fail
    {
        let resolved = try .resolveImage(id, ancestor: gridId)
        if resolved.alpha.item
        {
            fail UnsupportedFormatError{"HEIF grid tile contains its own alpha auxiliary image"}
        }

        if resolved.source.kind != Hvc1Id and resolved.source.kind != Hev1Id
        {
            fail UnsupportedFormatError{"HEIF grid requires coded HEVC tiles"}
        }

        var layout = resolved.sourceLayout
        try checkGeometry(layout.width, layout.height, options, alpha ? .Gray8 : .RGB8)
        let configuration = layout.configuration
        let chromaFormat = configuration.count >= 23 ? configuration[16] & 3 : 1_u8
        if not alpha and not chromaFormat
        {
            fail UnsupportedFormatError{"HEIF color grid tile has no chroma"}
        }
        var region = TileRegion{width: layout.width, height: layout.height}
        try region.applyCrop(&layout)
        for &step in resolved.transforms
        {
            try region.applyCrop(step)
        }

        if not alpha and ((chromaFormat != 3 and (region.left & 1) != 0) or (chromaFormat == 1 and (region.top & 1) != 0))
        {
            fail UnsupportedFormatError{"HEIF grid tile aperture is not aligned with its chroma samples"}
        }

        let output = resolved.outputLayout()
        layout.hasColor  = output.hasColor
        layout.fullRange = output.fullRange
        layout.matrix    = output.matrix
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
    mtd applyCrop(layout: const *Layout) fail
    {
        if layout.orientation() != 1 or (layout.aperture.width and layout.aperture.orientation != 1)
        {
            fail UnsupportedFormatError{"HEIF grid tiles cannot be rotated or mirrored"}
        }

        if layout.aperture.width
        {
            .left   += layout.aperture.left
            .top    += layout.aperture.top
            .width   = layout.aperture.width
            .height  = layout.aperture.height
        }
    }
}

private struct GridTile
{
    item:             const *Item
    layout:           Layout
    region:           TileRegion
    chromaFormat:     u8
}

private struct GridDecode
{
    container:  const *Container
    tiles:      const [..] GridTile
    layout:     const *Layout
    picture:    *PlanarFrame?
    mask:       *Image?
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
        var decoder: ItemDecoder = {}
        decoder.decoder.allowWavefrontWorkers = .lanes == 1
        let mask = .mask
        decoder.decoder.allowMonochrome = mask != null
        var previous: const *Item?
        var decoded: *Hevc.Frame?
        var index = lane
        while index < .tiles.count
        {
            try checkDecodeCancellation()
            let tile = &.tiles[index]
            // The decoder keeps the frame alive until another coded item replaces it.
            if tile.item != previous
            {
                decoded = try decoder.decode(.container, tile.item, &tile.layout, .options)
                previous = tile.item
            }

            let frame = unwrap decoded
            let left  = cast(s32, index % cast(u64, .columns)) * .tileWidth
            let top   = cast(s32, index / cast(u64, .columns)) * .tileHeight
            let region = &tile.region
            if mask
            {
                frame.writeAlphaRegion(mask, left, top, region.left, region.top, region.width, region.height)
            }
            else
            {
                let picture = unwrap .picture
                if frame.subWidthC != (tile.chromaFormat == 3 ? 1 : 2) or
                   frame.subHeightC != (tile.chromaFormat == 1 ? 2 : 1)
                {
                    fail InvalidFormatError{"HEIF grid tile chroma does not match the grid layout"}
                }

                let color = decoder.color(&tile.layout, frame)
                if index == lane
                {
                    .colors[lane] = color
                }
                else if not .layout.hasColor and (.colors[lane].studioRange != color.studioRange or .colors[lane].matrix != color.matrix)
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

private func checkDecodeCancellation() fail
{
    if Swag.isCancelled()
    {
        fail DecodeCancelledError{"HEIF decoding stopped after a cancellation request"}
    }
}

private struct TileColor
{
    studioRange: bool
    matrix:      YuvMatrix
}

// Tests the hvcC precision and subsampling before a thumbnail is chosen. A HIF file
// can expose multiple HEVC sampling formats and JPEG alternatives for the same primary image.
private func hasSupportedHevcConfiguration(configuration: const [..] u8)->bool
{
    return configuration.count >= 23 and
           configuration[0] == 1 and
           (configuration[16] & 3) != 0 and
           (configuration[17] & 7) <= 2 and
           (configuration[17] & 7) == (configuration[18] & 7)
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
    let space       = cast(s64, extent - cleanExtent)
    let origin      = space * denominator + 2 * offset
    let divisor     = 2 * denominator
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

private func checkGeometry(width, height: s32, options: DecodeOptions, format = PixelFormat.RGB8) fail
{
    if width > S32.Max / cast(s32, format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"HEIF image row exceeds the packed pixel limit"}
    }

    try options.checkImage(width, height, format)
}

#[Swag.NoCopy]
private struct ItemDecoder
{
    decoder:       Hevc.Decoder
    configuration: const [..] u8 = ""
    lengthSize:    u32
    storage:       Array!{u8}
}

impl ItemDecoder
{
    mtd decode(container: const *Container, item: const *Item, layout: const *Layout, options: DecodeOptions)->*Hevc.Frame fail
    {
        if item.kind != Hvc1Id and item.kind != Hev1Id
        {
            fail UnsupportedFormatError{"HEIF image item uses an unsupported image codec"}
        }

        if not layout.configuration.count
        {
            fail InvalidFormatError{"HEIF image item has no HEVC configuration"}
        }

        let bytes = try container.itemBytes(item, &.storage)
        .decoder.reset()
        if .configuration.buffer != layout.configuration.buffer or item.kind == Hev1Id
        {
            for &sequence in .decoder.sps
            {
                sequence.valid = false
            }

            for &picture in .decoder.pps
            {
                picture.valid = false
            }

            .configuration = layout.configuration
            .lengthSize    = try Hevc.readConfigurationArrays(&.decoder, .configuration, parameterSetsOnly: true)
        }

        try .checkSequence(layout, options)
        var offset = 0_u64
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
                try .checkSequence(layout, options)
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

    mtd const color(layout: const *Layout, frame: const *Hevc.Frame)->TileColor
    {
        if layout.hasColor
        {
            return {not layout.fullRange, layout.matrix}
        }

        // HEIF uses the BT.601 default when neither the container nor SPS names a matrix.
        let matrix = .decoder.activeSps!.matrixCoefficients == 2 ? YuvMatrix.Bt601 : frame.matrix
        return {frame.studioRange, matrix}
    }

    private mtd const checkSequence(layout: const *Layout, options: DecodeOptions) fail
    {
        for &sequence in .decoder.sps where sequence.valid
        {
            if sequence.visibleWidth() != cast(u32, layout.width) or sequence.visibleHeight() != cast(u32, layout.height)
            {
                fail InvalidFormatError{"HEIF item's HEVC geometry does not match its spatial extents"}
            }

            if sequence.bitDepthLuma > 10
            {
                fail UnsupportedFormatError{"HEIF image items accept at most 10-bit samples"}
            }
            if not .decoder.allowMonochrome and (sequence.transferCharacteristics == 16 or sequence.transferCharacteristics == 18)
            {
                fail UnsupportedFormatError{"HEIF image uses an HDR transfer function"}
            }

            let format = .decoder.allowMonochrome ? PixelFormat.Gray8 : PixelFormat.RGB8
            try checkGeometry(cast(s32, sequence.width), cast(s32, sequence.height), options, format)
        }
    }
}
