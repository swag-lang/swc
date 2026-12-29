//! Format: Subtitles of digital television, ETSI EN 300 743.
//! Supported: Pages of 2, 4, and 8-bit regions, run-length objects with their map tables, default and transmitted color tables, display definitions, and page timeouts.
//! Not supported: Objects made of character codes, progressively coded objects, disparity signalling, and region levels a decoder of lower depth would choose.
//! Role: This file decodes the segments of one subtitle service into the page they compose.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core, Core.Errors, Pixel

private const SegmentSync        = 0x0F_u8
private const PageSegment        = 0x10_u8
private const RegionSegment      = 0x11_u8
private const ColorSegment       = 0x12_u8
private const ObjectSegment      = 0x13_u8
private const DisplaySegment     = 0x14_u8
private const SegmentHeaderBytes = 6_u64

// Dimensions of the canvas when no display definition states them.
private const DefaultWidth  = 720_u32
private const DefaultHeight = 576_u32

// Most regions, color tables, and objects one page keeps.
private const MaxEntries       = 256_u64
private const MaxPlacedObjects = 4096_u64

private struct PlacedRegion
{
    id: u32
    x:  u32
    y:  u32
}

private struct PlacedObject
{
    id: u32
    x:  u32
    y:  u32
}

private struct Region
{
    id:      u32
    width:   u32
    height:  u32
    depth:   u32     // Bits for each pixel: 2, 4, or 8.
    tableId: u32
    pixels:  Array!{u8}
    objects: Array!{PlacedObject}
}

private struct ColorTable
{
    id:      u32
    colors2: [4] u32
    colors4: [16] u32
    colors8: [256] u32
}

struct DvbDecoder
{
    compositionPage = Swag.U32.Max     // Page this service reads, or the maximum before the first one.
    ancillaryPage   = Swag.U32.Max     // Page that several services share.
    width           = DefaultWidth
    height          = DefaultHeight
    windowX: u32
    windowY: u32
    placed:  Array!{PlacedRegion}
    regions: Array!{Region}
    tables:  Array!{ColorTable}
}

private struct Segment
{
    kind: u8
    page: u32
    body: [..] const u8 = []
}

private func word(bytes: [..] const u8, offset: u64)->u32 => Math.make16(bytes[offset], bytes[offset + 1])

// Takes the next segment of `packet` from `offset`. Returns false past the last whole one.
private func nextSegment(packet: [..] const u8, offset: *u64, segment: *Segment)->bool
{
    let at = deref offset
    if packet.count - at < SegmentHeaderBytes or packet[at] != SegmentSync
    {
        return false
    }

    let size = cast(u64, word(packet, at + 4))
    if size > packet.count - at - SegmentHeaderBytes
    {
        return false
    }

    let start = at + SegmentHeaderBytes
    segment.kind = packet[at + 1]
    segment.page = word(packet, at + 2)
    segment.body = packet[start until start + size]
    deref offset = start + size
    return true
}

// Returns where the segments start: a transport stream puts two bytes before them that Matroska drops.
private func segmentsStart(packet: [..] const u8)->u64 => packet.count >= 2 and packet[0] == 0x20 and packet[1] == 0 ? 2 : 0

// Returns the page a Matroska track or a transport stream descriptor names, or the maximum.
private func statedPage(setup: [..] const u8, offset: u64)->u32 => setup.count >= 4 ? word(setup, offset) : Swag.U32.Max

// Reads what a payload states without decoding it. Each one holds what is shown at its time.
func summarizeDvb(payload, setup: [..] const u8)->PacketSummary
{
    let page   = statedPage(setup, 0)
    var offset = segmentsStart(payload)
    var segment: Segment
    while nextSegment(payload, ref offset, ref segment)
    {
        if segment.kind != PageSegment or
           segment.body.count < 2 or
           (page != Swag.U32.Max and segment.page != page)
        {
            continue
        }

        return {
            beginsSet: true,
            isShown: segment.body.count > 2,
            isRestart: (segment.body[1] & 0x0C) != 0,
            duration: segment.body[0]}
    }

    return {}
}

// The color tables a decoder starts with, from clause 10 of the standard.
private func defaultColors2(index: u32)->u32
{
    switch index
    {
    case 1:  return packColor(255, 255, 255, 255)
    case 2:  return packColor(0, 0, 0, 255)
    case 3:  return packColor(127, 127, 127, 255)
    default: return 0
    }
}

private func defaultColors4(index: u32)->u32
{
    if not index
    {
        return 0
    }

    let level = index < 8 ? 255_u32 : 127
    return packColor(index & 1 ? level : 0, index & 2 ? level : 0, index & 4 ? level : 0, 255)
}

private func defaultColors8(index: u32)->u32
{
    if not index
    {
        return 0
    }

    let r = index & 1
    let g = (index >> 1) & 1
    let b = (index >> 2) & 1
    if index < 8
    {
        return packColor(r * 255, g * 255, b * 255, 63)
    }

    let highR = (index >> 4) & 1
    let highG = (index >> 5) & 1
    let highB = (index >> 6) & 1
    switch index & 0x88
    {
    case 0x00: return packColor(r * 85 + highR * 170, g * 85 + highG * 170, b * 85 + highB * 170, 255)
    case 0x08: return packColor(r * 85 + highR * 170, g * 85 + highG * 170, b * 85 + highB * 170, 127)
    case 0x80: return packColor(127 + r * 43 + highR * 85, 127 + g * 43 + highG * 85, 127 + b * 43 + highB * 85, 255)
    default:   return packColor(r * 43 + highR * 85, g * 43 + highG * 85, b * 43 + highB * 85, 255)
    }
}

private func defaultTable(id: u32)->ColorTable
{
    var result = ColorTable{id: id}
    for ref color, index in result.colors2
    {
        deref color = defaultColors2(cast(u32, index))
    }

    for ref color, index in result.colors4
    {
        deref color = defaultColors4(cast(u32, index))
    }

    for ref color, index in result.colors8
    {
        deref color = defaultColors8(cast(u32, index))
    }

    return result
}

// Reads the pixels of one field of an object.
private struct PixelReader
{
    bytes:  [..] const u8
    offset: u64     // In bits.
}

private impl PixelReader
{
    mtd bits(count: u32)->u32
    {
        var result = 0_u32
        for _ in count
        {
            let byte = .offset / 8 < .bytes.count ? .bytes[.offset / 8] : 0_u8
            result  = (result << 1) | ((byte >> (7 - (.offset & 7))) & 1)
            .offset += 1
        }

        return result
    }

    mtd const isAtEnd()->bool => .offset / 8 >= .bytes.count
    mtd align() { .offset = (.offset + 7) & ~7_u64 }

    // Reads the next run of a 2-bit string. A run of zero pixels ends the string.
    mtd run2()->struct { count, value: u32 }
    {
        let value = .bits(2)
        if value
        {
            return {1, value}
        }

        if .bits(1)
        {
            let count = 3 + .bits(3)
            return {count, .bits(2)}
        }

        if .bits(1)
        {
            return {1, 0}
        }

        switch .bits(2)
        {
        case 1:
            return {2, 0}

        case 2:
            let count = 12 + .bits(4)
            return {count, .bits(2)}

        case 3:
            let count = 29 + .bits(8)
            return {count, .bits(2)}

        default:
            return {0, 0}
        }
    }

    mtd run4()->struct { count, value: u32 }
    {
        let value = .bits(4)
        if value
        {
            return {1, value}
        }

        if not .bits(1)
        {
            let count = .bits(3)
            return {count ? count + 2 : 0, 0}
        }

        if not .bits(1)
        {
            let count = 4 + .bits(2)
            return {count, .bits(4)}
        }

        switch .bits(2)
        {
        case 0:
            return {1, 0}

        case 1:
            return {2, 0}

        case 2:
            let count = 9 + .bits(4)
            return {count, .bits(4)}

        default:
            let count = 25 + .bits(8)
            return {count, .bits(4)}
        }
    }

    mtd run8()->struct { count, value: u32 }
    {
        let value = .bits(8)
        if value
        {
            return {1, value}
        }

        let hasColor = .bits(1) != 0
        let count    = .bits(7)
        return {count, hasColor ? .bits(8) : 0}
    }
}

private impl DvbDecoder
{
    mtd readDisplay(body: [..] const u8) fail
    {
        const HasWindow = 0x08_u8
        if body.count < 5
        {
            fail InvalidFormatError{"DVB subtitle display definition is truncated"}
        }

        .width   = word(body, 1) + 1
        .height  = word(body, 3) + 1
        .windowX = 0
        .windowY = 0
        if body[0] & HasWindow
        {
            if body.count < 13
            {
                fail InvalidFormatError{"DVB subtitle display definition is truncated"}
            }

            .windowX = word(body, 5)
            .windowY = word(body, 9)
        }
    }

    mtd readPage(body: [..] const u8) fail
    {
        const ModeChange = 0x08_u8
        if body.count < 2
        {
            fail InvalidFormatError{"DVB subtitle page is truncated"}
        }

        if body[1] & ModeChange
        {
            .regions.clear()
            .tables.clear()
        }

        .placed.clear()
        var offset = 2_u64
        while body.count - offset >= 6
        {
            .placed.add({body[offset], word(body, offset + 2), word(body, offset + 4)})
            offset += 6
        }
    }

    mtd findRegion(id: u32)->maybe *Region
    {
        for ref region in .regions where region.id == id
        {
            return region
        }

        return null
    }

    mtd readRegion(body: [..] const u8) fail
    {
        const FillsRegion = 0x08_u8
        if body.count < 10
        {
            fail InvalidFormatError{"DVB subtitle region is truncated"}
        }

        let id     = cast(u32, body[0])
        let width  = word(body, 2)
        let height = word(body, 4)
        let depth  = 1_u32 << ((body[6] >> 2) & 7)
        if not width or not height or depth < 2 or depth > 8
        {
            fail InvalidFormatError{"DVB subtitle region has invalid dimensions"}
        }

        if cast(u64, width) * height > MaxPicturePixels
        {
            fail UnsupportedFormatError{"DVB subtitle region exceeds the supported size"}
        }

        var found = .findRegion(id)
        if not found
        {
            if .regions.count == MaxEntries
            {
                fail InvalidFormatError{"DVB subtitle page has too many regions"}
            }

            .regions.add({id: id})
            found = ref .regions[.regions.count - 1]
        }

        let region = found
        let isNew  = region.width != width or region.height != height or region.depth != depth
        region.width   = width
        region.height  = height
        region.depth   = depth
        region.tableId = body[7]
        if isNew
        {
            region.pixels.clear()
            region.pixels.resize(cast(u64, width) * height)
        }

        if isNew or body[1] & FillsRegion
        {
            let value = depth == 8 ? body[8] : (depth == 4 ? body[9] >> 4 : (body[9] >> 2) & 3)
            region.pixels.fill(value)
        }

        region.objects.clear()
        var offset = 10_u64
        while body.count - offset >= 6 and region.objects.count < MaxPlacedObjects
        {
            let kind = body[offset + 2] >> 6
            region.objects.add({word(body, offset), word(body, offset + 2) & 0x0FFF, word(body, offset + 4) & 0x0FFF})

            // Objects of characters state their two colors.
            offset += kind == 1 or kind == 2 ? 8_u64 : 6
            if offset > body.count
            {
                break
            }
        }
    }

    mtd readColors(body: [..] const u8) fail
    {
        if body.count < 2
        {
            fail InvalidFormatError{"DVB subtitle color table is truncated"}
        }

        var found: maybe *ColorTable
        for ref table in .tables where table.id == body[0]
        {
            found = table
            break
        }

        if not found
        {
            .tables.add(defaultTable(body[0]))
            found = ref .tables[.tables.count - 1]
        }

        let table  = found
        var offset = 2_u64
        while body.count - offset >= 4
        {
            let entry = body[offset]
            let flags = body[offset + 1]
            var y, cr, cb, transparency: u32
            if flags & 1
            {
                if body.count - offset < 6
                {
                    break
                }

                y            = body[offset + 2]
                cr           = body[offset + 3]
                cb           = body[offset + 4]
                transparency = body[offset + 5]
                offset       += 6
            }
            else
            {
                let packed = word(body, offset + 2)
                y            = (packed >> 8) & 0xFC
                cr           = (packed >> 2) & 0xF0
                cb           = (packed << 2) & 0xF0
                transparency = (packed << 6) & 0xC0
                offset       += 4
            }

            // A luma of zero, which no color has, means a transparent entry.
            let color = colorOfYCbCr(y, cb, cr, y ? 255 - transparency : 0, false)
            if flags & 0x80 and entry < 4
            {
                table.colors2[entry] = color
            }

            if flags & 0x40 and entry < 16
            {
                table.colors4[entry] = color
            }

            if flags & 0x20
            {
                table.colors8[entry] = color
            }
        }
    }

    mtd readObject(body: [..] const u8) fail
    {
        if body.count < 3
        {
            fail InvalidFormatError{"DVB subtitle object is truncated"}
        }

        let id       = word(body, 0)
        let coding   = (body[2] >> 2) & 3
        let keepsOne = (body[2] & 2) != 0
        if coding
        {
            fail UnsupportedFormatError{"DVB subtitle object is not coded as runs of pixels"}
        }

        if body.count < 7
        {
            fail InvalidFormatError{"DVB subtitle object is truncated"}
        }

        let topBytes    = cast(u64, word(body, 3))
        let bottomBytes = cast(u64, word(body, 5))
        if topBytes + bottomBytes > body.count - 7
        {
            fail InvalidFormatError{"DVB subtitle object is truncated"}
        }

        let top    = body[7 until 7 + topBytes]
        let bottom = bottomBytes ? body[7 + topBytes until 7 + topBytes + bottomBytes] : top
        for ref region in .regions
        {
            for object in region.objects where object.id == id
            {
                drawField(region, object, 0, top, keepsOne)
                drawField(region, object, 1, bottom, keepsOne)
            }
        }
    }
}

// Draws every other line of an object, from line `field`.
private func drawField(region: *Region, object: PlacedObject, field: u32, bytes: [..] const u8, keepsOne: bool)
{
    const Pixels2 = 0x10_u32
    const Pixels4 = 0x11_u32
    const Pixels8 = 0x12_u32
    const Map2To4 = 0x20_u32
    const Map2To8 = 0x21_u32
    const Map4To8 = 0x22_u32
    const LineEnd = 0xF0_u32

    var map2To4: [4] u8  = [0, 7, 8, 15]
    var map2To8: [4] u8  = [0, 0x77, 0x88, 0xFF]
    var map4To8: [16] u8 = [0, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
    var reader           = PixelReader{bytes}
    var x                = object.x
    var y                = object.y + field
    while not reader.isAtEnd()
    {
        let kind = reader.bits(8)
        switch kind
        {
        case Map2To4:
            for ref entry in map2To4
            {
                deref entry = cast(u8, reader.bits(4))
            }

        case Map2To8:
            for ref entry in map2To8
            {
                deref entry = cast(u8, reader.bits(8))
            }

        case Map4To8:
            for ref entry in map4To8
            {
                deref entry = cast(u8, reader.bits(8))
            }

        case LineEnd:
            x = object.x
            y += 2

        case Pixels2, Pixels4, Pixels8:
            while not reader.isAtEnd()
            {
                let {count, value} = kind == Pixels2 ? reader.run2() : (kind == Pixels4 ? reader.run4() : reader.run8())
                if not count
                {
                    break
                }

                // The value one can stand for what is already there.
                let isKept = keepsOne and value == 1
                var pixel  = cast(u8, value)
                if kind == Pixels2 and region.depth > 2
                {
                    pixel = region.depth == 4 ? map2To4[value] : map2To8[value]
                }
                else if kind == Pixels4 and region.depth == 8
                {
                    pixel = map4To8[value]
                }

                let first = Math.min(x, region.width)
                let end   = Math.min(x + count, region.width)
                if y < region.height and not isKept
                {
                    let line = cast(u64, y) * region.width
                    Slice.fill(region.pixels.toSlice()[line + first until line + end], pixel)
                }

                x = end
            }

            reader.align()

        default:
            return
        }
    }
}

impl DvbDecoder
{
    // Takes the pages of the service: two bytes for its own and two for the one services share.
    mtd configure(setup: [..] const u8)
    {
        .compositionPage = statedPage(setup, 0)
        .ancillaryPage   = statedPage(setup, 2)
    }
}

impl IPictureDecoder for DvbDecoder
{
    mtd impl decode(packet: [..] const u8) fail
        where ends .placed
        where ends .regions
        where ends .tables
    {
        var offset = segmentsStart(packet)
        var segment: Segment
        while nextSegment(packet, ref offset, ref segment)
        {
            if .compositionPage != Swag.U32.Max and
               segment.page != .compositionPage and
               segment.page != .ancillaryPage
            {
                continue
            }

            switch segment.kind
            {
            case PageSegment:    try .readPage(segment.body)
            case RegionSegment:  try .readRegion(segment.body)
            case ColorSegment:   try .readColors(segment.body)
            case ObjectSegment:  try .readObject(segment.body)
            case DisplaySegment: try .readDisplay(segment.body)
            }
        }
    }

    mtd const impl picture()->Picture fail
    {
        var result: #returntype
        result.canvasWidth  = cast(s32, .width)
        result.canvasHeight = cast(s32, .height)
        for place in .placed
        {
            for ref region in .regions where region.id == place.id
            {
                .addRegion(place, region, ref result)
            }
        }

        return result
    }

    private mtd const addRegion(place: PlacedRegion, region: *const Region, result: *Picture)
    {
        var table = defaultTable(region.tableId)
        for ref known in .tables where known.id == region.tableId
        {
            table = deref known
        }

        var colors: [..] const u32 = table.colors8
        switch region.depth
        {
        case 2: colors = table.colors2
        case 4: colors = table.colors4
        }

        var output: Array!{u32}
        output.reserve(region.pixels.count)
        for value in region.pixels
        {
            output.add(colors[value & (colors.count - 1)])
        }

        result.parts.add({
            cast(s32, .windowX + place.x),
            cast(s32, .windowY + place.y),
            imageOfColors(output.toSlice(), region.width, region.height)})
    }
}
