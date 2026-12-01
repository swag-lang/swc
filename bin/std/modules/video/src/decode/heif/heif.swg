//! Format: HEIF/HEIC still pictures containing HEVC Main and Main 10.
//! Supported: HEVC Main and Main 10, intra 4:2:2, grids, embedded thumbnails, rotation, and mirroring.
//! Not supported: Alpha auxiliary images, clean aperture, HDR transfer functions, other image codecs, or sequences.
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
// The decoder reads HEVC Main, Main 10, and supported intra 4:2:2 images and grids as upright RGB8 pixels.
// Call during startup, before using the shared image registry from worker threads. Registration
// is idempotent. Files are selected by `.heic`, `.heif`, or `.hif`.
public func registerImageDecoder()
{
    Image.registerDecoder!{Decoder}()
}

// Loads an upright RGB8 thumbnail stored in an HEIF still picture.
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
            let item = catch .requireItem(reference.from) { continue }
            let isHevc = item.kind == Hvc1Id or item.kind == Hev1Id
            if not isHevc and item.kind != GridId and item.kind != JpegId
            {
                continue
            }

            let layout = catch .imageLayout(item) { continue }
            if isHevc and not hasSupportedHevcConfiguration(layout.configuration)
            {
                continue
            }

            let turns = layout.orientation() >= 5
            catch checkGeometry(turns ? layout.height : layout.width, turns ? layout.width : layout.height, options) { continue }
            let area = cast(u64, layout.width) * cast(u64, layout.height)
            let reaches = preferredSide != 0 and preferredSide <= Math.max(layout.width, layout.height)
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
        let item = try .requireItem(id)
        let isJpeg = allowJpeg and item.kind == JpegId
        if item.kind != GridId and item.kind != Hvc1Id and item.kind != Hev1Id and not isJpeg
        {
            fail UnsupportedFormatError{"HEIF image item uses an unsupported image codec"}
        }

        let layout = try .imageLayout(item)
        try .checkAuxiliaryImages(id)
        let orientation = layout.orientation()
        let turned = orientation >= 5
        let width  = turned ? layout.height : layout.width
        let height = turned ? layout.width : layout.height
        try checkGeometry(width, height, options)
        if not options.decodePixels
        {
            var result = Image.describe(width, height, .RGB8)
            if options.decodeMetadata
            {
                .writeMetadata(id, &layout, &result)
            }

            return #move result
        }

        var result: Image
        if isJpeg
        {
            var storage: Array!{u8}
            let bytes = try .itemBytes(item, &storage)
            result = #move try Image.decode("thumbnail.jpg", bytes, options)
            if result.width != layout.width or result.height != layout.height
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
                try .decodeGrid(item, &layout, options, &planes)
            }
            else
            {
                var decoder: ItemDecoder = {}
                try decoder.decode(me, item, &layout, options, &planes)
            }

            planes.view().convertToRgb(&result)
        }

        if orientation != 1
        {
            result.orient(orientation, keepWorkingBuffer: false)
        }

        if options.decodeMetadata
        {
            .writeMetadata(id, &layout, &result)
        }

        return #move result
    }
}

private struct Layout
{
    width:        s32
    height:       s32
    configuration: const [..] u8 = ""
    rotation:     u8       // Clockwise turns, followed by a horizontal mirror when set.
    mirrored:     bool
    icc:          const [..] u8 = ""
    hasColor:     bool
    fullRange:    bool
    matrix:       YuvMatrix = .Bt601
}

impl Layout
{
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

    mtd const imageLayout(item: const *Item)->Layout fail
    {
        var result: #returntype = {}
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
            case PixelInfoId:
                continue
                // The HEVC parameter sets report the decoded planes and precision.
            case PixelAspectId:
                let horizontal = try stream.readBigEndian!{u32}()
                let vertical   = try stream.readBigEndian!{u32}()
                if not horizontal or horizontal != vertical
                {
                    fail UnsupportedFormatError{"HEIF image has nonsquare pixels"}
                }
            default:
                if (association & 0x8000) != 0 or property.kind == boxType("clap")
                {
                    fail UnsupportedFormatError{"HEIF image requires an unsupported item property"}
                }
            }
        }

        if not result.width
        {
            fail InvalidFormatError{"HEIF image item has no spatial extents"}
        }

        return #move result
    }

    mtd const checkAuxiliaryImages(id: u32) fail
    {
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
                   Utf8.startsWith(name, "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha\0")
                {
                    fail UnsupportedFormatError{"HEIF image uses an unsupported alpha auxiliary image"}
                }
            }
        }
    }

    mtd const decodeGrid(item: const *Item, layout: const *Layout, options: DecodeOptions, picture: *PlanarFrame) fail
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
        if item.tiles.count != cast(u64, rows) * cast(u64, columns) or
           width != cast(u64, layout.width) or height != cast(u64, layout.height)
        {
            fail InvalidFormatError{"HEIF grid geometry does not match its tiles or properties"}
        }

        let first = try .requireItem(item.tiles[0])
        let tile  = try .imageLayout(first)
        let configuration = tile.configuration
        let fullHeightChroma = configuration.count >= 23 and (configuration[16] & 3) == 2
        let fullWidth  = cast(u64, tile.width) * cast(u64, columns)
        let fullHeight = cast(u64, tile.height) * cast(u64, rows)
        if width > fullWidth or height > fullHeight or width <= fullWidth - cast(u64, tile.width) or
           height <= fullHeight - cast(u64, tile.height) or (columns > 1 and (tile.width & 1) != 0) or
           (rows > 1 and not fullHeightChroma and (tile.height & 1) != 0)
        {
            fail InvalidFormatError{"HEIF grid has inconsistent tile dimensions"}
        }

        picture.resize(layout.width, layout.height, fullHeightChroma: fullHeightChroma)
        let tileCount = item.tiles.count
        let laneBytes = cast(u64, tile.width) * cast(u64, tile.height) * 8
        let budget    = Math.max(1_u64, GridScratchBudget / laneBytes)
        let laneCount = Math.min(tileCount, Math.min(MaxGridLanes, Math.min(budget, cast(u64, Swag.workerCount()) + 1)))
        var context = GridDecode{me, item, layout, picture, options, columns, tile.width, tile.height, laneCount}
        try parallel for |&context| lane in laneCount
        {
            try context.decodeLane(lane)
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
}

private const MaxGridLanes      = 8_u64
private const GridScratchBudget = 256 * 1024 * 1024_u64

private struct GridDecode
{
    container:  const *Container
    item:       const *Item
    layout:     const *Layout
    picture:    *PlanarFrame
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
        var planes: PlanarFrame
        var index = lane
        while index < .item.tiles.count
        {
            try checkDecodeCancellation()
            let item       = try .container.requireItem(.item.tiles[index])
            let properties = try .container.imageLayout(item)
            if properties.width != .tileWidth or properties.height != .tileHeight or properties.orientation() != 1
            {
                fail UnsupportedFormatError{"HEIF grid has inconsistent or transformed tiles"}
            }

            try decoder.decode(.container, item, &properties, .options, &planes)
            if planes.fullHeightChroma != .picture.fullHeightChroma
            {
                fail InvalidFormatError{"HEIF grid tile chroma does not match the grid layout"}
            }

            let color = TileColor{planes.studioRange, planes.matrix}
            if index == lane
            {
                .colors[lane] = color
            }
            else if not .layout.hasColor and (.colors[lane].studioRange != color.studioRange or .colors[lane].matrix != color.matrix)
            {
                fail UnsupportedFormatError{"HEIF grid tiles use inconsistent color encoding"}
            }

            let left = cast(s32, index % cast(u64, .columns)) * .tileWidth
            let top  = cast(s32, index / cast(u64, .columns)) * .tileHeight
            copyTile(.picture, &planes, left, top)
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
// can expose 4:2:2, 4:2:0 and JPEG alternatives for the same primary image.
private func hasSupportedHevcConfiguration(configuration: const [..] u8)->bool
{
    return configuration.count >= 23 and
           configuration[0] == 1 and
           ((configuration[16] & 3) == 1 or (configuration[16] & 3) == 2) and
           (configuration[17] & 7) <= 2 and
           (configuration[17] & 7) == (configuration[18] & 7)
}

private func checkGeometry(width, height: s32, options: DecodeOptions) fail
{
    if width > S32.Max / 3
    {
        fail UnsupportedFormatError{"HEIF image row exceeds the packed pixel limit"}
    }

    try options.checkImage(width, height, .RGB8)
}

private func copyTile(target, source: *PlanarFrame, left, top: s32)
{
    let width  = Math.min(source.width, target.width - left)
    let height = Math.min(source.height, target.height - top)
    copyPlane(target.luma.storage(), source.luma.storage(), target.strideLuma, source.strideLuma, left, top, width, height)
    let chromaTop    = source.fullHeightChroma ? top : top / 2
    let chromaHeight = source.fullHeightChroma ? height : (height + 1) / 2
    let chromaWidth  = (width + 1) / 2
    copyPlane(target.chromaB.storage(), source.chromaB.storage(), target.strideChroma, source.strideChroma, left / 2, chromaTop, chromaWidth, chromaHeight)
    copyPlane(target.chromaR.storage(), source.chromaR.storage(), target.strideChroma, source.strideChroma, left / 2, chromaTop, chromaWidth, chromaHeight)
}

private func copyPlane(target, source: [*] u8, targetStride, sourceStride: u32, left, top, width, height: s32)
{
    let destination = target + cast(u64, top) * targetStride + cast(u64, left)
    for y in cast(u64, height)
    {
        Memory.copy(destination + y * targetStride, source + y * sourceStride, cast(u64, width))
    }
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
    mtd decode(container: const *Container, item: const *Item, layout: const *Layout, options: DecodeOptions, planes: *PlanarFrame) fail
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
        .decoder.allowIntra422 = true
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

        frame.writePlanar(planes)
        if layout.hasColor
        {
            planes.studioRange = not layout.fullRange
            planes.matrix      = layout.matrix
        }
        else if .decoder.activeSps!.matrixCoefficients == 2
        {
            // HEIF uses the BT.601 default when neither the container nor SPS names a matrix.
            planes.matrix = .Bt601
        }
    }

    private mtd const checkSequence(layout: const *Layout, options: DecodeOptions) fail
    {
        for &sequence in .decoder.sps where sequence.valid
        {
            if sequence.visibleWidth() != cast(u32, layout.width) or sequence.visibleHeight() != cast(u32, layout.height)
            {
                fail InvalidFormatError{"HEIF item's HEVC geometry does not match its spatial extents"}
            }

            if sequence.transferCharacteristics == 16 or sequence.transferCharacteristics == 18
            {
                fail UnsupportedFormatError{"HEIF image uses an HDR transfer function"}
            }

            try checkGeometry(cast(s32, sequence.width), cast(s32, sequence.height), options)
        }
    }
}
