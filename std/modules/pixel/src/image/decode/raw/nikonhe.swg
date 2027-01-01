//! Format: Nikon High Efficiency CFA codestreams.
//! Supported: Four 14-bit components, one full-width precinct, one vertical level, and the Nikon 5/5/0/5 horizontal layout.
//! Role: Validates the Nikon JPEG XS profile and reconstructs its output mosaic.
//! Format evidence: ISO/IEC 21122-1 and https://github.com/lukaj99/ticoraw/blob/v0.2.0/docs/FORMAT.md.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

internal const NikonHeBands = 25_u32
internal const NikonHePrecinctHeader = 12_u64

internal struct NikonHeBand
{
    width, column:       u32
    groupOffset, groups: u32
    gain, priority:      s32
}

internal struct NikonHePacket
{
    first, count: u32
}

internal struct NikonHeLayout
{
    width, height:     u32
    sliceRows:         u32
    fracBits, rawBits: u32
    maxGroup:          s32
    uniform, runMode:  bool
    black, gain, knee: s64
    groups:            u32
    bands:             [NikonHeBands] NikonHeBand
    packets:           [8] NikonHePacket
}

private func heBe16(data: [..] const u8, offset: u64)->u32 fail
{
    if offset > data.count or data.count - offset < 2
    {
        fail InvalidFormatError{"Nikon HE codestream ends in a marker field"}
    }

    return Math.readBigEndian!{u16}(data, offset)
}

private func makeNikonHeBands(layout: *NikonHeLayout, weights: [..] const u8)
{
    const Starts: [4] u32 = [0, 8, 16, 17]
    let width = layout.width
    var halves: [6] u32
    halves[0] = width
    for level in 1_u32 to 5
    {
        halves[level] = (halves[level - 1] + 1) / 2
    }

    for component in 4_u32
    {
        let first = Starts[component]
        if component == 2
        {
            layout.bands[first].width     = width
            layout.packets[component]     = {first, 1}
            layout.packets[component + 4] = {first, 1}
            continue
        }

        layout.bands[first].width = halves[5]
        for band in 1_u32 to 5
        {
            layout.bands[first + band].width = halves[5 - band] / 2
        }

        var column: u32
        for band in 6_u32
        {
            layout.bands[first + band].column = column
            column += layout.bands[first + band].width
        }

        layout.bands[first + 6].width  = halves[1]
        layout.bands[first + 7].width  = width / 2
        layout.bands[first + 7].column = halves[1]
        layout.packets[component]      = {first, 6}
        layout.packets[component + 4]  = {first + 6, 2}
    }

    // Weights follow the first appearance of each band in the packet order.
    var weight: u32
    for packet, index in layout.packets
    {
        if index == 6
        {
            continue
        }

        for band in packet.first until packet.first + packet.count
        {
            layout.bands[band].gain     = cast(s32, weights[weight])
            layout.bands[band].priority = cast(s32, weights[weight + 1])
            weight += 2
        }
    }

    for band in NikonHeBands
    {
        let entry = ref layout.bands[band]
        entry.groupOffset = layout.groups
        entry.groups      = (entry.width + 3) / 4
        layout.groups     += entry.groups
    }
}

private func readNikonHeLayout(bytes: [..] const u8, width, height: u32, firstSlice: *u64)->NikonHeLayout fail
{
    if try heBe16(bytes, 0) != 0xFF10
    {
        fail InvalidFormatError{"Nikon HE strip has no codestream signature"}
    }

    var picture, components, weights: [..] const u8 = []
    var vendor: bool
    var offset = 2_u64
    for
    {
        let marker = try heBe16(bytes, offset)
        if marker == 0xFF20
        {
            break
        }

        let length = cast(u64, try heBe16(bytes, offset + 2))
        if length < 2 or length > bytes.count - offset - 2
        {
            fail InvalidFormatError{"Nikon HE marker segment has an invalid length"}
        }

        let payload = bytes[offset + 4 until offset + 2 + length]
        switch marker
        {
        case 0xFF50:
            const Signature = "CONTACT_INTOPIX_"
            vendor = payload.count >= Signature.count and Slice.equals(payload[until Signature.count], Signature)

        case 0xFF12:
            picture = payload

        case 0xFF13:
            components = payload

        case 0xFF14:
            weights = payload

        case 0xFF15:
            break

        default:
            fail UnsupportedFormatError{"unsupported Nikon HE header segment"}
        }

        offset += length + 2
    }

    if not vendor or picture.count < 36 or components.count != 12 or weights.count != 2 * NikonHeBands
    {
        fail InvalidFormatError{"Nikon HE codestream is missing required profile data"}
    }

    let declared = Math.readBigEndian!{u32}(picture, 0)
    let wf       = Math.readBigEndian!{u16}(picture, 8)
    let hf       = Math.readBigEndian!{u16}(picture, 10)
    let slices   = Math.readBigEndian!{u16}(picture, 14)
    if wf != width or hf != height or declared != bytes.count or cast(u64, wf) * hf > bytes.count * 16
    {
        fail InvalidFormatError{"Nikon HE geometry or length differs from its stored strip"}
    }

    let frac      = cast(u32, picture[20] >> 4)
    let raw       = cast(u32, picture[20] & 15)
    let maxGroup  = cast(s32, picture[19])
    let quantizer = (picture[23] >> 4) & 3
    let runMode   = picture[23] & 3
    if wf < 64 or
       wf % 2 or
       hf < 4 or
       hf % 4 or
       not slices or
       Math.readBigEndian!{u16}(picture, 12) or
       picture[16] != 4 or
       picture[17] != 4 or
       picture[18] != 8 or
       maxGroup > 20 or
       frac > 8 or
       not raw or
       raw > 8 or
       picture[21] != 0x10 or
       ((picture[23] >> 2) & 3) != 1 or
       quantizer > 1 or
       runMode > 1
    {
        fail UnsupportedFormatError{"unsupported Nikon HE codestream profile"}
    }

    for component in 4
    {
        let at      = component * 3
        let profile = component == 2 ? 0_u8 : 0x51_u8
        if components[at] != 14 or components[at + 1] != 0x11 or components[at + 2] != profile
        {
            fail UnsupportedFormatError{"unsupported Nikon HE component decomposition"}
        }
    }

    var result = NikonHeLayout{width: wf / 2, height: hf / 2, sliceRows: slices, fracBits: frac, rawBits: raw,
                               maxGroup: maxGroup, uniform: quantizer == 1, runMode: runMode == 1}
    result.black = (cast(s64, picture[27] & 15) << 8) | picture[28]
    result.gain  = (cast(s64, picture[31] & 3) << 16) | (cast(s64, picture[32]) << 8) | picture[33]
    result.knee  = Math.readBigEndian!{u16}(picture, 34)
    makeNikonHeBands(ref result, weights)
    deref firstSlice = offset
    return result
}

private func frameNikonHeSlices(bytes: [..] const u8, start: u64, layout: *const NikonHeLayout)->Array!{ByteRange} fail
{
    var offset    = start
    let precincts = layout.height / 2
    let count     = 1 + (precincts - 1) / layout.sliceRows
    var ranges: Array!{ByteRange}
    ranges.reserve(count)
    for sliceIndex in count
    {
        if try heBe16(bytes, offset) != 0xFF20 or
           try heBe16(bytes, offset + 2) != 4 or
           try heBe16(bytes, offset + 4) != sliceIndex
        {
            fail InvalidFormatError{"Nikon HE slice header is missing or out of sequence"}
        }

        offset += 6
        let first = offset
        let rows  = Math.min(layout.sliceRows, precincts - sliceIndex * layout.sliceRows)
        for _ in rows
        {
            if bytes.count - offset < NikonHePrecinctHeader
            {
                fail InvalidFormatError{"Nikon HE precinct header is truncated"}
            }

            let length = (cast(u64, bytes[offset]) << 16) |
                         (cast(u64, bytes[offset + 1]) << 8) |
                         bytes[offset + 2]
            offset += NikonHePrecinctHeader
            if length > bytes.count - offset
            {
                fail InvalidFormatError{"Nikon HE precinct body exceeds its strip"}
            }

            offset += length
        }

        ranges.add({first, offset - first})
    }

    if try heBe16(bytes, offset) != 0xFF11
    {
        fail InvalidFormatError{"Nikon HE codestream has no end marker"}
    }

    return #move ranges
}

private func unpackNikonHeSliceRange(bytes: [..] const u8, ranges: [..] const ByteRange, layout: *const NikonHeLayout, planes: Swag.Tile!{s32}, first, last: u32) fail
{
    for index in first until last
    {
        let range = ranges[index]
        let rows  = bytes[range.offset until range.offset + range.length]
        try unpackNikonHeSlice(rows, layout, index * layout.sliceRows, first * layout.sliceRows, planes)
    }
}

private struct NikonHeSlices
{
    #[Swag.View]
    bytes: [..] const u8 = []

    #[Swag.View]
    ranges: [..] const ByteRange = []

    #[Swag.View]
    layout: *const NikonHeLayout
}

private func unpackNikonHeSlices(bytes: [..] const u8, ranges: [..] const ByteRange, layout: *const NikonHeLayout, planes: [..] s32) fail
    where lends planes
{
    let count = cast(u32, ranges.count)
    let lanes = planes.count >= 1_000_000 ? Math.min(count, Swag.workerCount(), cast(u32, planes.count / 250_000)) : 1_u32

    // Slice prediction resets, and each run of slices has its own rows of each plane. A plane is a row here, so that a run is a tile.
    let chunk   = (count + lanes - 1) / lanes
    let stride  = planes.count / 4
    let samples = Math.min(cast(u64, chunk) * layout.sliceRows * 2 * layout.width, stride)
    let parts   = Swag.tilesOf(planes, stride, cast(u32, samples), 4)
    if lanes < 2
    {
        try unpackNikonHeSliceRange(bytes, ranges, layout, parts[0], 0, count)
        return
    }

    let slices = NikonHeSlices{bytes, ranges, layout}
    let work   = ref slices
    var runs   = parts.runs(lanes)
    var group: Swag.TaskGroup
    for lane in cast(u32, parts.count())
    {
        let run   = runs.take()
        let first = lane * chunk
        let last  = Math.min(count, first + chunk)
        group.spawn(func|work, run, first, last|() fail
        {
            try unpackNikonHeSliceRange(work.bytes, work.ranges, work.layout, run[0], first, last)
        })
    }

    try group.join()
}

internal func decodeNikonHe(samples: [..] u16, bytes: [..] const u8, width, height: u32) fail
{
    var firstSlice: u64
    let layout = try readNikonHeLayout(bytes, width, height, ref firstSlice)
    let slices = try frameNikonHeSlices(bytes, firstSlice, ref layout)
    let count  = cast(u64, width) * height
    if samples.count != count
    {
        fail InvalidFormatError{"Nikon HE output does not match the mosaic geometry"}
    }

    var coeff: Array!{s32}
    coeff.resize(count)
    let planes = coeff.toSlice()
    try unpackNikonHeSlices(bytes, slices.toSlice(), ref layout, planes)
    try reconstructNikonHe(samples, planes, ref layout)
}
