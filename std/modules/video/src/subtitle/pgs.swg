//! Format: Presentation graphics subtitles of Blu-ray discs.
//! Supported: Composition, palette, and object segments, objects split over several segments, cropped objects, palette updates, and forced objects.
//! Not supported: Interactive graphics, and the lead time a player needs to decode and to draw.
//! Role: This file decodes the segments of one track into the picture they compose.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core, Core.Errors, Pixel

private const PaletteSegment     = 0x14_u8
private const ObjectSegment      = 0x15_u8
private const CompositionSegment = 0x16_u8

private const SegmentHeaderBytes     = 3_u64
private const CompositionHeaderBytes = 11_u64
private const CroppedObject          = 0x80_u8
private const ForcedObject           = 0x40_u8

// Canvas height above which colors use the matrix of high definition.
private const MaxStandardHeight = 576_u32

// Most objects one composition shows, and bytes of object data one epoch holds.
private const MaxComposedObjects = 64_u8
private const MaxObjectBytes     = 64 * 1024 * 1024_u64

private struct PgsObject
{
    id:       u32
    width:    u32
    height:   u32
    expected: u64     // Bytes of run-length data the first segment announces.
    data:     Array!{u8}
}

private struct PgsPalette
{
    id:     u32
    colors: [256] u32     // Alpha, luma, blue, and red difference, from the lowest byte.
}

private struct ComposedObject
{
    id:         u32
    x:          u32
    y:          u32
    isCropped:  bool
    cropX:      u32
    cropY:      u32
    cropWidth:  u32
    cropHeight: u32
}

struct PgsDecoder
{
    width:     u32
    height:    u32
    paletteId: u32
    composed:  Array!{ComposedObject}
    objects:   Array!{PgsObject}
    palettes:  Array!{PgsPalette}
    dataBytes: u64
}

// Reads what a payload states without decoding it. A display set opens with its composition.
func summarizePgs(payload: [..] const u8)->PacketSummary
{
    if payload.count < SegmentHeaderBytes + CompositionHeaderBytes or payload[0] != CompositionSegment
    {
        return {}
    }

    let body = payload[SegmentHeaderBytes until payload.count]
    var result: #returntype
    result.beginsSet = true
    result.isShown   = body[10] != 0
    result.isRestart = (body[7] & 0xC0) != 0
    if body.count >= CompositionHeaderBytes + 4
    {
        result.isForced = result.isShown and (body[CompositionHeaderBytes + 3] & ForcedObject) != 0
    }

    return result
}

private func word(bytes: [..] const u8, offset: u64)->u32 => Math.make16(bytes[offset], bytes[offset + 1])

private impl PgsDecoder
{
    mtd readComposition(body: [..] const u8) fail
    {
        if body.count < CompositionHeaderBytes
        {
            fail InvalidFormatError{"PGS composition is truncated"}
        }

        // An epoch start and an acquisition point both repeat everything they need.
        if body[7] & 0xC0
        {
            .objects.clear()
            .palettes.clear()
            .dataBytes = 0
        }

        .width     = word(body, 0)
        .height    = word(body, 2)
        .paletteId = body[9]
        .composed.clear()
        if body[10] > MaxComposedObjects
        {
            fail InvalidFormatError{"PGS composition has too many objects"}
        }

        var offset = CompositionHeaderBytes
        for _ in body[10]
        {
            if body.count - offset < 8
            {
                fail InvalidFormatError{"PGS composition is truncated"}
            }

            var object: ComposedObject
            object.id        = word(body, offset)
            object.isCropped = (body[offset + 3] & CroppedObject) != 0
            object.x         = word(body, offset + 4)
            object.y         = word(body, offset + 6)
            offset           += 8
            if object.isCropped
            {
                if body.count - offset < 8
                {
                    fail InvalidFormatError{"PGS composition is truncated"}
                }

                object.cropX      = word(body, offset)
                object.cropY      = word(body, offset + 2)
                object.cropWidth  = word(body, offset + 4)
                object.cropHeight = word(body, offset + 6)
                offset            += 8
            }

            .composed.add(object)
        }
    }

    mtd readPalette(body: [..] const u8) fail
    {
        if body.count < 2
        {
            fail InvalidFormatError{"PGS palette is truncated"}
        }

        var found: maybe *PgsPalette
        for ref palette in .palettes where palette.id == body[0]
        {
            found = palette
            break
        }

        if not found
        {
            .palettes.add({id: body[0]})
            found = ref .palettes[.palettes.count - 1]
        }

        // Each entry holds its index, then luma, red and blue differences, and alpha.
        let palette = found
        var offset  = 2_u64
        while body.count - offset >= 5
        {
            palette.colors[body[offset]] = Math.make32(body[offset + 2], body[offset + 3], body[offset + 1], body[offset + 4])
            offset += 5
        }
    }

    mtd readObject(body: [..] const u8) fail
    {
        const FirstPart = 0x80_u8
        if body.count < 4
        {
            fail InvalidFormatError{"PGS object is truncated"}
        }

        let id = word(body, 0)
        var found: maybe *PgsObject
        for ref object in .objects where object.id == id
        {
            found = object
            break
        }

        var data = body[4 until body.count]
        if body[3] & FirstPart
        {
            if data.count < 7
            {
                fail InvalidFormatError{"PGS object is truncated"}
            }

            if not found
            {
                .objects.add({id: id})
                found = ref .objects[.objects.count - 1]
            }

            let object = found
            .dataBytes -= object.data.count
            object.data.clear()

            // The announced size counts the dimensions.
            let size = Math.make32(0, data[0], data[1], data[2])
            object.width    = word(data, 3)
            object.height   = word(data, 5)
            object.expected = size < 4 ? 0 : size - 4
            data            = data[7 until data.count]
        }

        if not found
        {
            fail InvalidFormatError{"PGS object goes on without a beginning"}
        }

        let object = found
        if data.count > object.expected - object.data.count
        {
            fail InvalidFormatError{"PGS object is longer than it announces"}
        }

        .dataBytes += data.count
        if .dataBytes > MaxObjectBytes
        {
            fail UnsupportedFormatError{"PGS objects exceed the supported size"}
        }

        object.data.add(data)
    }

    // Expands the runs of `object` to one palette index for each pixel.
    mtd const expand(object: *const PgsObject)->Array!{u8} fail
    {
        let width = cast(u64, object.width)
        let total = width * object.height
        let data  = object.data.toSlice()
        if data.count != object.expected
        {
            fail InvalidFormatError{"PGS object is truncated"}
        }

        var result: #returntype
        result.resize(total)
        var offset, at, row: u64
        while offset < data.count and row < object.height
        {
            var color = data[offset]
            var run   = 1_u64
            offset += 1
            if not color
            {
                if offset == data.count
                {
                    fail InvalidFormatError{"PGS object run is truncated"}
                }

                let flags = data[offset]
                offset += 1
                let extra = cast(u64, (flags & 0x40) != 0) + cast(u64, (flags & 0x80) != 0)
                if extra > data.count - offset
                {
                    fail InvalidFormatError{"PGS object run is truncated"}
                }

                run = flags & 0x3F
                if flags & 0x40
                {
                    run    = (run << 8) | data[offset]
                    offset += 1
                }

                if flags & 0x80
                {
                    color  = data[offset]
                    offset += 1
                }

                if not run
                {
                    // End of line.
                    if at != width
                    {
                        fail InvalidFormatError{"PGS object line has a wrong length"}
                    }

                    at  = 0
                    row += 1
                    continue
                }
            }

            if run > width - at
            {
                fail InvalidFormatError{"PGS object line has a wrong length"}
            }

            let start = row * width + at
            Slice.fill(result.toSlice()[start until start + run], color)
            at += run
        }

        if row != object.height
        {
            fail InvalidFormatError{"PGS object is truncated"}
        }

        return result
    }
}

impl IPictureDecoder for PgsDecoder
{
    mtd impl decode(packet: [..] const u8) fail
        where ends .composed
        where ends .objects
        where ends .palettes
    {
        var offset = 0_u64
        while packet.count - offset >= SegmentHeaderBytes
        {
            let kind = packet[offset]
            let size = cast(u64, word(packet, offset + 1))
            offset += SegmentHeaderBytes
            if size > packet.count - offset
            {
                fail InvalidFormatError{"PGS segment is truncated"}
            }

            let body = packet[offset until offset + size]
            offset += size
            switch kind
            {
            case PaletteSegment:     try .readPalette(body)
            case ObjectSegment:      try .readObject(body)
            case CompositionSegment: try .readComposition(body)
            }
        }
    }

    mtd const impl picture()->Picture fail
    {
        var result: #returntype
        result.canvasWidth  = cast(s32, .width)
        result.canvasHeight = cast(s32, .height)

        // A pixel without a palette entry stays transparent.
        var colors: [256] u32
        for ref palette in .palettes where palette.id == .paletteId
        {
            for entry, index in palette.colors
            {
                colors[index] = colorOfYCbCr((entry >> 8) & 255, (entry >> 16) & 255, (entry >> 24) & 255, entry & 255, .height > MaxStandardHeight)
            }
        }

        var budget = MaxPicturePixels
        for ref placed in .composed
        {
            var found: maybe *const PgsObject
            for ref object in .objects where object.id == placed.id
            {
                found = object
                break
            }

            if not found
            {
                fail InvalidFormatError{"PGS composition shows an object that is not there"}
            }

            let object = found
            let pixels = cast(u64, object.width) * object.height
            if pixels > budget
            {
                fail UnsupportedFormatError{"PGS picture exceeds the supported size"}
            }

            budget -= pixels
            var left, top: u32
            var width  = object.width
            var height = object.height
            if placed.isCropped
            {
                left   = Math.min(placed.cropX, width)
                top    = Math.min(placed.cropY, height)
                width  = Math.min(placed.cropWidth, width - left)
                height = Math.min(placed.cropHeight, height - top)
            }

            if not width or not height
            {
                continue
            }

            let indices = try .expand(object)
            var output: Array!{u32}
            output.reserve(cast(u64, width) * height)
            for row in height
            {
                let start = cast(u64, top + row) * object.width + left
                for index in indices.toSlice()[start until start + width]
                {
                    output.add(colors[index])
                }
            }

            result.parts.add({cast(s32, placed.x), cast(s32, placed.y), imageOfColors(output.toSlice(), width, height)})
        }

        return result
    }
}
