//! Format: Adobe Photoshop document decoder.
//! Supported: PSD and PSB files in bitmap, grayscale, duotone, indexed, RGB, CMYK and CIE L*a*b* color,
//!            at 1, 8, 16 or 32 bits, with raw, PackBits, ZIP or predicted ZIP channels.
//!            The merged composite and every raster layer decode independently, with optional alpha.
//! Not supported: Multichannel color, layer masks, layer effects, blend modes, and embedded CMYK profiles.
//! Role: This file indexes and decodes raster layers.
//
#global namespace Psd

using Core, Core.Errors, Core.Math

private const SignatureBlock     = 0x3842494D_u32     // "8BIM"
private const SignatureWideBlock = 0x38423634_u32     // "8B64"

// Channel identifier of a layer's transparency. Lower values are masks.
private const TransparencyId = -1_s16

struct LayerChannel
{
    id:    s16
    count: u64
    bytes: [..] const u8 = []
}

struct Layer
{
    info:     ImageFrameInfo
    channels: Array!{LayerChannel}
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
    section: [..] const u8 = []
    big:     bool
    key:     string        = ""     // Key of the current block.
    data:    [..] const u8 = []     // Payload of the current block.
}

private impl BlockWalker
{
    // Advances to the next block. Writers disagree on the padding between blocks.
    mtd next()->bool fail
    {
        for 4
        {
            if .section.count < 12 or isBlockSignature(Math.readBigEndian!{u32}(.section.buffer))
            {
                break
            }

            .section = .section[1 to]
        }

        if .section.count < 12 or not isBlockSignature(Math.readBigEndian!{u32}(.section.buffer))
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

        let size = wide ? Math.readBigEndian!{u64}(.section.buffer + 8) : Math.readBigEndian!{u32}(.section.buffer + 8)
        if size > .section.count - start
        {
            fail InvalidFormatError{"PSD additional block exceeds its section"}
        }

        .data    = .section[start until start + size]
        .section = .section[start + size to]
        return true
    }
}

// Reads a layer name from the end of its record. The Unicode block replaces the short name.
private func readLayerName(extra: [..] const u8, offset: u64, big: bool)->String fail
{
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
    if blocksAt < extra.count
    {
        var walker = BlockWalker{section: extra[blocksAt to], big: big}
        while try walker.next()
        {
            if walker.key != "luni" or walker.data.count < 4
            {
                continue
            }

            let units = Math.min(cast(u64, Math.readBigEndian!{u32}(walker.data.buffer)), (walker.data.count - 4) / 2)
            var text: Array!{u16}
            for i in units
            {
                let unit = Math.readBigEndian!{u16}(walker.data.buffer + 4 + i * 2)
                if not unit
                {
                    break
                }

                text.add(unit)
            }

            return Utf8.fromUtf16(text.toSlice())
        }
    }

    return String.from(cast(string, extra[offset + 1 until offset + 1 + nameLength]))
}

impl Decoder
{
    // Indexes the layers of the document. `section` holds the layer and mask information.
    mtd indexDocument(section: [..] const u8, options: DecodeOptions) fail
    {
        let sizeBytes = .header.sizeBytes()
        if section.count < sizeBytes
        {
            fail InvalidFormatError{"PSD layer information length is truncated"}
        }

        let layerLength = .header.readSize(section.buffer)
        if layerLength > section.count - sizeBytes
        {
            fail InvalidFormatError{"PSD layer information exceeds its section"}
        }

        if layerLength
        {
            try .indexLayers(section[sizeBytes until sizeBytes + layerLength], options)
        }

        var tail = sizeBytes + layerLength
        if tail >= section.count
        {
            return
        }

        try skipSection(section, ref tail)
        let deepKey = .header.layout.depth == 16 ? "Lr16" : .header.layout.depth == 32 ? "Lr32" : "Layr"
        var walker  = BlockWalker{section: section[tail to], big: .header.big}
        while try walker.next()
        {
            if walker.key == deepKey
            {
                try .indexLayers(walker.data, options)
            }
        }
    }

    private mtd indexLayers(buffer: [..] const u8, options: DecodeOptions) fail
    {
        .layers.clear()
        if buffer.count < 2
        {
            fail InvalidFormatError{"PSD layer count is truncated"}
        }

        let signedCount  = cast(s32, cast #bit(s16, Math.readBigEndian!{u16}(buffer.buffer)))
        let count        = cast(u32, Math.abs(signedCount))
        let format       = try .header.layout.pixelFormat(true)
        let channelBytes = 2 + .header.sizeBytes()
        try options.checkFrameCount(cast(u64, count) + 1)
        var offset = 2_u64
        for index in count
        {
            if buffer.count - offset < 18
            {
                fail InvalidFormatError{"PSD layer record is truncated"}
            }

            let top      = cast #bit(s32, Math.readBigEndian!{u32}(buffer.buffer + offset))
            let left     = cast #bit(s32, Math.readBigEndian!{u32}(buffer.buffer + offset + 4))
            let bottom   = cast #bit(s32, Math.readBigEndian!{u32}(buffer.buffer + offset + 8))
            let right    = cast #bit(s32, Math.readBigEndian!{u32}(buffer.buffer + offset + 12))
            let channels = Math.readBigEndian!{u16}(buffer.buffer + offset + 16)
            offset += 18
            let width  = cast(s64, right) - left
            let height = cast(s64, bottom) - top
            if width < 0 or height < 0 or width > Swag.S32.Max or height > Swag.S32.Max
            {
                fail InvalidFormatError{"PSD layer dimensions are invalid"}
            }

            if cast(u64, channels) * channelBytes + 16 > buffer.count - offset
            {
                fail InvalidFormatError{"PSD layer channels are truncated"}
            }

            var layer: Layer
            layer.info = {kind: .Layer, width: cast(s32, width), height: cast(s32, height), x: left, y: top, pixelFormat: format, layer: index}
            if width and height
            {
                try options.checkImage(layer.info.width, layer.info.height, format)
            }

            for channels
            {
                let id = cast #bit(s16, Math.readBigEndian!{u16}(buffer.buffer + offset))
                layer.channels.add({id: id, count: .header.readSize(buffer.buffer + offset + 2)})
                offset += channelBytes
            }

            if Math.readBigEndian!{u32}(buffer.buffer + offset) != SignatureBlock
            {
                fail InvalidFormatError{"PSD layer blend signature is invalid"}
            }

            let extraLength = cast(u64, Math.readBigEndian!{u32}(buffer.buffer + offset + 12))
            offset += 16
            if extraLength > buffer.count - offset
            {
                fail InvalidFormatError{"PSD layer extra data is truncated"}
            }

            let extra       = buffer[offset until offset + extraLength]
            var extraOffset = 0_u64
            try skipSection(extra, ref extraOffset)     // Mask.
            try skipSection(extra, ref extraOffset)     // Blending ranges.
            layer.info.name = try readLayerName(extra, extraOffset, .header.big)
            offset += extraLength
            .layers.add(#move layer)
        }

        for ref layer in .layers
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
    // Returns the index of the plane that `id` fills, or `MaxPlanes` for masks and spot colors.
    private func planeIndex(id: s16, colors: u32)->u32 =>
        id == TransparencyId ? colors : id >= 0 and cast(u32, id) < colors ? cast(u32, id) : MaxPlanes

    mtd const decode(header: Header, options: DecodeOptions)->Image fail
    {
        var result: #returntype
        result.init(.info.width, .info.height, .info.pixelFormat)
        if not options.decodePixels
        {
            return result
        }

        result.allocPixels()
        let layout   = ref header.layout
        let rows     = cast(u64, result.height)
        let rowBytes = layout.rowBytes(cast(u64, result.width))
        let colors   = layout.colors()
        var planes:  [MaxPlanes] Plane
        var buffers: [MaxPlanes] Array!{u8}
        for i in colors + 1
        {
            buffers[i]       = fillerRow(rowBytes, layout.depth, i == colors)
            planes[i].stored = buffers[i].storage()
        }

        for channel in .channels
        {
            let index = planeIndex(channel.id, colors)
            if index == MaxPlanes
            {
                continue
            }

            if channel.bytes.count < 2
            {
                fail InvalidFormatError{"PSD layer channel compression is missing"}
            }

            let source      = channel.bytes[2 to]
            var plane: Plane
            let compression = Math.readBigEndian!{u16}(channel.bytes.buffer)
            switch compression
            {
            case CompressionRaw:
                if source.count != rows * rowBytes
                {
                    fail InvalidFormatError{"PSD raw layer channel has an invalid size"}
                }

                plane.stored = source.buffer
                plane.stride = rowBytes

            case CompressionPackBits:
                try plane.openPacked(source, rows, header.big)

            case CompressionZip, CompressionPredictedZip:
                buffers[index] = try inflatePlanes(source, rowBytes, rows, layout.depth, compression)
                plane.stored   = buffers[index].storage()
                plane.stride   = rowBytes

            default:
                fail UnsupportedFormatError{"PSD layer compression is not supported"}
            }

            planes[index] = plane
        }

        try layout.storeRows(ref result, planes)
        for plane in planes where not plane.stored and plane.packed.count
        {
            fail InvalidFormatError{"PSD layer channel has trailing bytes"}
        }

        return result
    }
}
