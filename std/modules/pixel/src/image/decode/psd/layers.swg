//! Format: Adobe Photoshop document decoder.
//! Supported: PSD and PSB files in bitmap, grayscale, duotone, indexed, RGB, CMYK, CIE L*a*b* and multichannel color,
//!            at 1, 8, 16 or 32 bits, with raw, PackBits, ZIP or predicted ZIP channels.
//!            The merged composite and every raster layer decode independently, with optional alpha.
//!            Layer masks, saved selections and spot inks decode as images of their own.
//!            CMYK follows an embedded lookup profile.
//! Not supported: The application of masks, layer effects and blend modes.
//! Role: This file indexes and decodes raster layers.
//
#global #[Swag.StrictSafety]
#global namespace Psd

using Core, Core.Errors, Core.Math

private const SignatureBlock     = 0x3842494D_u32     // "8BIM"
private const SignatureWideBlock = 0x38423634_u32     // "8B64"

// Channel identifiers of a layer's transparency, then of its masks.
private const TransparencyId   = -1_s16
private const MaskIds: [2] s16 = [-2, -3]

struct LayerChannel
{
    id:    s16
    count: u64

    #[Swag.View]
    bytes: [..] const u8 = []
}

// Settings of a layer effect, as the document stores them.
struct LayerEffect
{
    #[Swag.View]
    key: string = ""     // Key of the block that holds the settings.

    #[Swag.View]
    bytes: [..] const u8 = []
}

struct Layer
{
    info:     ImageFrameInfo
    effects:  Array!{LayerEffect}
    channels: Array!{LayerChannel}
    masks:    [2] ImageFrameInfo     // The mask that applies, then the user mask alone when a vector mask joins it.
}

private func isBlockSignature(value: u32)->bool => value == SignatureBlock or value == SignatureWideBlock

// Large documents use 64-bit sizes for these blocks only.
private func hasWideSize(key: string)->bool
{
    const Keys = ["LMsk", "Lr16", "Lr32", "Layr", "Mt16", "Mt32", "Mtrn", "Alph", "FMsk", "lnk2", "FEid", "FXid", "PxSD"]
    for one in Keys where one == key
    {
        return true
    }

    return false
}

// Walks the tagged blocks that follow a layer record or the layer list.
private struct BlockWalker
{
    #[Swag.View]
    section: [..] const u8 = []

    big: bool

    #[Swag.View]
    key: string = ""     // Key of the current block.

    #[Swag.View]
    data: [..] const u8 = []     // Payload of the current block.
}

private impl BlockWalker
{
    // Advances to the next block. Writers disagree on the padding between blocks.
    mtd next()->bool fail
    {
        for _ in 4
        {
            if .section.count < 12 or isBlockSignature(Math.readBigEndian!{u32}(.section, 0))
            {
                break
            }

            .section = .section[1 to]
        }

        if .section.count < 12 or not isBlockSignature(Math.readBigEndian!{u32}(.section, 0))
        {
            return false
        }

        .key = cast(string, .section[4 until 8])
        let wide  = .big and hasWideSize(.key)
        let start = wide ? 16_u64 : 12_u64
        if .section.count < start
        {
            fail InvalidFormatError{"PSD additional block is truncated"}
        }

        let size = wide ? Math.readBigEndian!{u64}(.section, 8) : Math.readBigEndian!{u32}(.section, 8)
        if size > .section.count - start
        {
            fail InvalidFormatError{"PSD additional block exceeds its section"}
        }

        .data    = .section[start until start + size]
        .section = .section[start + size to]
        return true
    }
}

private func readBlend(key: string)->ImageLayerBlend
{
    switch key
    {
    case "norm": return .Normal
    case "pass": return .PassThrough
    case "diss": return .Dissolve
    case "dark": return .Darken
    case "mul ": return .Multiply
    case "idiv": return .ColorBurn
    case "lbrn": return .LinearBurn
    case "dkCl": return .DarkerColor
    case "lite": return .Lighten
    case "scrn": return .Screen
    case "div ": return .ColorDodge
    case "lddg": return .LinearDodge
    case "lgCl": return .LighterColor
    case "over": return .Overlay
    case "sLit": return .SoftLight
    case "hLit": return .HardLight
    case "vLit": return .VividLight
    case "lLit": return .LinearLight
    case "pLit": return .PinLight
    case "hMix": return .HardMix
    case "diff": return .Difference
    case "smud": return .Exclusion
    case "fsub": return .Subtract
    case "fdiv": return .Divide
    case "hue ": return .Hue
    case "sat ": return .Saturation
    case "colr": return .Color
    case "lum ": return .Luminosity
    }

    return .Unknown
}

// Reads a rectangle as its top, left, bottom and right edges.
private func readBounds(source: [..] const u8)->struct { x, y, width, height: s32 } fail
{
    let top    = cast #bit(s32, Math.readBigEndian!{u32}(source, 0))
    let left   = cast #bit(s32, Math.readBigEndian!{u32}(source, 4))
    let bottom = cast #bit(s32, Math.readBigEndian!{u32}(source, 8))
    let right  = cast #bit(s32, Math.readBigEndian!{u32}(source, 12))
    let width  = cast(s64, right) - left
    let height = cast(s64, bottom) - top
    if width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"PSD layer dimensions are invalid"}
    }

    // A reversed rectangle is empty. Photoshop writes some for layers without pixels.
    return {left, top, cast(s32, Math.max(width, 0)), cast(s32, Math.max(height, 0))}
}

// Reads the rectangle and the rules of a mask, and returns them as a frame.
private func readMask(bounds: [..] const u8, outside, flags: u8, format: PixelFormat)->ImageFrameInfo fail
{
    let area = try readBounds(bounds)
    var result: #returntype
    result.kind                      = .Mask
    result.x                         = area.x
    result.y                         = area.y
    result.width                     = area.width
    result.height                    = area.height
    result.pixelFormat               = format
    result.layerState.maskOutside    = cast(f32, outside) / 255
    result.layerState.isMaskDisabled = (flags & 2) != 0
    result.layerState.isMaskInverted = (flags & 4) != 0
    result.layerState.isMaskJoined   = (flags & 8) != 0
    result.layerState.isMaskAdjusted = (flags & 16) != 0
    return result
}

// Reads the density and the feather that soften the masks of a layer.
private func readMaskParameters(state: *ImageLayerState, bytes: [..] const u8)
{
    if not bytes.count
    {
        return
    }

    let stored = bytes[0]
    var rest   = bytes[1 to]
    for field in 4_u32 where (stored >> field) & 1
    {
        // Densities take one byte and feathers are doubles.
        let size = field & 1 ? 8_u64 : 1_u64
        if rest.count < size
        {
            return
        }

        let feather = field & 1 ? cast(f32, cast #bit(f64, Math.readBigEndian!{u64}(rest, 0))) : 0
        let density = cast(f32, rest[0]) / 255
        rest = rest[size to]
        switch field
        {
        case 0:                   state.maskDensity = density
        case 1 where feather > 0: state.maskFeather = feather
        case 2:                   state.vectorMaskDensity = density
        case 3 where feather > 0: state.vectorMaskFeather = feather
        }
    }
}

// Reads big-endian UTF-16 text until its end or its first zero.
func readUnicode(bytes: [..] const u8)->String
{
    var text: Array!{u16}
    for i in bytes.count / 2
    {
        let unit = Math.readBigEndian!{u16}(bytes, i * 2)
        if not unit
        {
            break
        }

        text.add(unit)
    }

    return Utf8.fromUtf16(text.toSlice())
}

// Reads the name and effects at the end of a layer record, and stores its fill opacity in `state`. The Unicode name
// replaces the short one.
private func readLayerBlocks(state: *ImageLayerState, extra: [..] const u8, offset: u64, big: bool)->struct { name: String, effects: Array!{LayerEffect} } fail
    where result from extra
{
    var result: #returntype
    if offset >= extra.count
    {
        fail InvalidFormatError{"PSD layer name is truncated"}
    }

    let nameLength = cast(u64, extra[offset])
    if nameLength + 1 > extra.count - offset
    {
        fail InvalidFormatError{"PSD layer name exceeds its record"}
    }

    let blocksAt = offset + ((nameLength + 4) & ~3_u64)
    result.name = String.from(cast(string, extra[offset + 1 until offset + 1 + nameLength]))
    if blocksAt < extra.count
    {
        var walker = BlockWalker{section: extra[blocksAt to], big: big}
        while try walker.next()
        {
            switch walker.key
            {
            case "lrFX", "lfx2", "lmfx", "lfxs":
                state.hasEffects = true
                result.effects.add({walker.key, walker.data})

            case "iOpa" where walker.data.count:
                state.fillOpacity = cast(f32, walker.data[0]) / 255
            }

            if walker.key != "luni" or walker.data.count < 4
            {
                continue
            }

            let units = Math.min(cast(u64, Math.readBigEndian!{u32}(walker.data, 0)), (walker.data.count - 4) / 2)
            result.name = readUnicode(walker.data[4 until 4 + units * 2])
        }
    }

    return result
}

impl Header
{
    // Finds one of the blocks after the global mask, which starts at `offset`.
    mtd const findBlock(section: [..] const u8, offset: u64, key: string)->maybe [..] const u8 fail
        where result from section
    {
        var tail = offset
        if tail >= section.count or section.count - tail < 4
        {
            // Some writers pad the layers without a global mask.
            return null
        }

        try skipSection(section, ref tail)
        var walker = BlockWalker{section: section[tail to], big: .big}
        while try walker.next()
        {
            if walker.key == key
            {
                return walker.data
            }
        }

        return null
    }

    // Finds the layers of documents with deeper samples. Returns an empty slice without them.
    mtd const deepLayers(section: [..] const u8, offset: u64)->[..] const u8 fail
        where result from section =>
            try .findBlock(section, offset, .layout.depth == 16 ? "Lr16" : .layout.depth == 32 ? "Lr32" : "Layr") orelse []

    // Reads the layers of the document. `section` holds the layer and mask information.
    mtd const readDocument(section: [..] const u8, options: DecodeOptions)->Array!{Layer} fail
        where result from section
    {
        let sizeBytes = .sizeBytes()
        if section.count < sizeBytes
        {
            fail InvalidFormatError{"PSD layer information length is truncated"}
        }

        let layerLength = .readSize(section)
        if layerLength > section.count - sizeBytes
        {
            fail InvalidFormatError{"PSD layer information exceeds its section"}
        }

        // The layers of deeper samples replace the others, which are read all the same for their errors.
        var result: #returntype
        if layerLength
        {
            result = try .readLayers(section[sizeBytes until sizeBytes + layerLength], options)
        }

        let tail = sizeBytes + layerLength
        let deep = try .deepLayers(section, tail)
        if deep.count
        {
            result = try .readLayers(deep, options)
        }

        return result
    }

    private mtd const readLayers(buffer: [..] const u8, options: DecodeOptions)->Array!{Layer} fail
        where result from buffer
    {
        if buffer.count < 2
        {
            fail InvalidFormatError{"PSD layer count is truncated"}
        }

        let signedCount  = cast(s32, cast #bit(s16, Math.readBigEndian!{u16}(buffer, 0)))
        let count        = cast(u32, Math.abs(signedCount))
        let format       = try .layout.pixelFormat(true)
        let maskFormat   = try .maskLayout().pixelFormat(false)
        let channelBytes = 2 + .sizeBytes()
        try options.checkFrameCount(cast(u64, count) + 1)
        var result: #returntype
        var offset = 2_u64
        for index in count
        {
            if buffer.count - offset < 18
            {
                fail InvalidFormatError{"PSD layer record is truncated"}
            }

            let bounds   = try readBounds(buffer[offset until offset + 16])
            let channels = Math.readBigEndian!{u16}(buffer, offset + 16)
            offset += 18
            if cast(u64, channels) * channelBytes + 16 > buffer.count - offset
            {
                fail InvalidFormatError{"PSD layer channels are truncated"}
            }

            var layer: Layer
            layer.info = {kind: .Layer, width: bounds.width, height: bounds.height, x: bounds.x, y: bounds.y, pixelFormat: format, layer: index}
            if bounds.width and bounds.height
            {
                try options.checkImage(layer.info.width, layer.info.height, format)
            }

            for _ in channels
            {
                let id = cast #bit(s16, Math.readBigEndian!{u16}(buffer, offset))
                layer.channels.add({id: id, count: .readSize(buffer, offset + 2)})
                offset += channelBytes
            }

            if Math.readBigEndian!{u32}(buffer, offset) != SignatureBlock
            {
                fail InvalidFormatError{"PSD layer blend signature is invalid"}
            }

            // The record names the blend mode, then stores the opacity, the clipping and the flags.
            let record = buffer[offset + 4 to]
            let state  = ref layer.info.layerState
            state.blend     = readBlend(cast(string, record[until 4]))
            state.opacity   = cast(f32, record[4]) / 255
            state.isClipped = record[5] != 0
            state.isHidden  = (record[6] & 2) != 0
            let extraLength = cast(u64, Math.readBigEndian!{u32}(buffer, offset + 12))
            offset += 16
            if extraLength > buffer.count - offset
            {
                fail InvalidFormatError{"PSD layer extra data is truncated"}
            }

            let extra       = buffer[offset until offset + extraLength]
            var extraOffset = 0_u64
            let mask        = try readSection(extra, ref extraOffset)
            try skipSection(extra, ref extraOffset)     // Blending ranges.
            var blocks = try readLayerBlocks(state, extra, extraOffset, .big)
            layer.info.name = #move blocks.name
            layer.effects   = #move blocks.effects
            if mask.count >= 18
            {
                layer.masks[0] = try readMask(mask[until 16], mask[16], mask[17], maskFormat)
            }

            // With a vector mask, the first mask joins both and the second is the user mask alone.
            // Adjustments can fill the same bytes, so the channel tells whether it is stored.
            let hasUserMask = mask.count >= 36 and layer.findChannel(MaskIds[1]) != null
            if hasUserMask
            {
                layer.masks[1] = try readMask(mask[20 until 36], mask[19], mask[18], maskFormat)
            }

            if layer.masks[0].layerState.isMaskAdjusted
            {
                readMaskParameters(ref layer.masks[0].layerState, mask[hasUserMask ? 36 : 18 to])
            }

            try layer.finishMasks(options)
            offset += extraLength
            result.add(#move layer)
        }

        for ref layer in result
        {
            for ref channel in layer.channels
            {
                if channel.count > buffer.count - offset
                {
                    fail InvalidFormatError{"PSD layer channel data is truncated"}
                }

                channel.bytes = buffer[offset until offset + channel.count]
                offset        += channel.count
            }
        }

        return result
    }
}

// A missing color is zero and a missing transparency is opaque.
private func fillerRow(rowBytes: u64, depth: u16, opaque: bool)->Array!{u8}
{
    const FloatOne = [0x3F_u8, 0x80, 0, 0]
    var result: #returntype
    result.reserve(rowBytes)
    for i in rowBytes
    {
        result.add(not opaque ? 0 : depth == 32 ? FloatOne[i & 3] : 255)
    }

    return result
}

impl Layer
{
    // Copies the state of the layer to its masks and drops the ones without samples.
    private mtd finishMasks(options: DecodeOptions) fail
    {
        for ref mask, index in .masks
        {
            if mask.kind != .Mask
            {
                continue
            }

            // The adjustments of both masks follow the first one.
            let rules  = mask.layerState
            let common = .masks[0].layerState
            mask.layerState                   = .info.layerState
            mask.layerState.isMaskDisabled    = rules.isMaskDisabled
            mask.layerState.isMaskInverted    = rules.isMaskInverted
            mask.layerState.isMaskJoined      = rules.isMaskJoined
            mask.layerState.isMaskAdjusted    = rules.isMaskAdjusted
            mask.layerState.maskOutside       = rules.maskOutside
            mask.layerState.maskDensity       = common.maskDensity
            mask.layerState.maskFeather       = common.maskFeather
            mask.layerState.vectorMaskDensity = common.vectorMaskDensity
            mask.layerState.vectorMaskFeather = common.vectorMaskFeather
            mask.layer                        = .info.layer
            mask.name                         = String.from(.info.name)

            // A mask without samples of its own still decides what the layer shows.
            if index == 0
            {
                .info.layerState = mask.layerState
            }

            if not mask.width or not mask.height or not .findChannel(MaskIds[index])
            {
                mask.width = 0
                continue
            }

            try options.checkImage(mask.width, mask.height, mask.pixelFormat)
        }
    }

    private mtd const findChannel(id: s16)->maybe *const LayerChannel
    {
        for ref channel in .channels where channel.id == id
        {
            return channel
        }

        return null
    }

    // Checks how the samples of a channel are stored, and inflates the ones that are packed as a whole into `storage`.
    private func unpackChannel(channel: *const LayerChannel, header: *const Header, rowBytes, rows: u64, storage: *Array!{u8}) fail
        where ends storage
    {
        if channel.bytes.count < 2
        {
            fail InvalidFormatError{"PSD layer channel compression is missing"}
        }

        let source      = channel.bytes[2 to]
        let compression = Math.readBigEndian!{u16}(channel.bytes, 0)
        switch compression
        {
        case CompressionRaw:
            if source.count != rows * rowBytes
            {
                fail InvalidFormatError{"PSD raw layer channel has an invalid size"}
            }

        case CompressionPackBits:
            var plane: Plane
            try plane.openPacked(source, rows, header.big)

        case CompressionZip, CompressionPredictedZip:
            deref storage = try inflatePlanes(source, rowBytes, rows, header.layout.depth, compression)

        default:
            fail UnsupportedFormatError{"PSD layer compression is not supported"}
        }
    }

    // Returns the samples of a channel that [[unpackChannel]] accepted. `inflated` holds the ones that it inflated.
    private func openChannel(channel: *const LayerChannel, header: *const Header, rowBytes, rows: u64, inflated: [..] const u8)->Plane fail
        where result from channel.bytes or inflated
    {
        let source = channel.bytes[2 to]
        switch Math.readBigEndian!{u16}(channel.bytes, 0)
        {
        case CompressionRaw:
            return {stored: source, stride: rowBytes}

        case CompressionPackBits:
            var plane: Plane
            try plane.openPacked(source, rows, header.big)
            return plane

        default:
            return {stored: inflated, stride: rowBytes}
        }
    }

    // Decodes the stored samples of a mask, without the layer.
    mtd const decodeMask(header: *const Header, index: u32, options: DecodeOptions)->Image fail
    {
        let info = ref .masks[index]
        var result: #returntype
        result.init(info.width, info.height, info.pixelFormat)
        if not options.decodePixels
        {
            return result
        }

        let layout   = header.maskLayout()
        let rows     = cast(u64, result.height)
        let rowBytes = layout.rowBytes(cast(u64, result.width))
        var storage: Array!{u8}
        let channel  = unwrap .findChannel(MaskIds[index])
        try unpackChannel(channel, header, rowBytes, rows, ref storage)
        var planes: [1] Plane = [try openChannel(channel, header, rowBytes, rows, storage.toSlice())]
        result.allocPixels()
        try layout.storeRows(ref result, planes)
        return result
    }

    // Returns the index of the plane that `id` fills, or `MaxPlanes` for masks and spot colors.
    private func planeIndex(id: s16, colors: u32)->u32 =>
        id == TransparencyId ? colors : id >= 0 and cast(u32, id) < colors ? cast(u32, id) : MaxPlanes

    mtd const decode(header: *const Header, options: DecodeOptions)->Image fail
    {
        var result: #returntype
        result.init(.info.width, .info.height, .info.pixelFormat)
        if .info.pixelFormat.isFloat()
        {
            result.setColorEncoding(.Linear)
        }

        if options.decodeMetadata
        {
            for effect in .effects
            {
                result.metadata.add({SignatureBlock, effect.key, effect.bytes})
            }
        }

        if not options.decodePixels
        {
            return result
        }

        result.allocPixels()
        let layout   = ref header.layout
        let rows     = cast(u64, result.height)
        let rowBytes = layout.rowBytes(cast(u64, result.width))
        let colors   = layout.colors()
        var buffers: [MaxPlanes] Array!{u8}
        for i in colors + 1
        {
            buffers[i] = fillerRow(rowBytes, layout.depth, i == colors)
        }

        for ref channel in .channels
        {
            let index = planeIndex(channel.id, colors)
            if index != MaxPlanes
            {
                try unpackChannel(channel, header, rowBytes, rows, ref buffers[index])
            }
        }

        try .storeSamples(ref result, header, buffers, rowBytes)
        return result
    }

    // Converts the samples of the layer. `buffers` holds the ones that are inflated or missing, by plane.
    private mtd const storeSamples(image: *Image, header: *const Header, buffers: [..] const Array!{u8}, rowBytes: u64) fail
    {
        let layout = ref header.layout
        let colors = layout.colors()
        var planes: [MaxPlanes] Plane
        for i in colors + 1
        {
            planes[i].stored = buffers[i].toSlice()
        }

        for ref channel in .channels
        {
            let index = planeIndex(channel.id, colors)
            if index != MaxPlanes
            {
                planes[index] = try openChannel(channel, header, rowBytes, cast(u64, image.height), buffers[index].toSlice())
            }
        }

        try layout.storeRows(image, planes)
        for plane in planes where not plane.stored.count and plane.packed.count
        {
            fail InvalidFormatError{"PSD layer channel has trailing bytes"}
        }
    }
}
