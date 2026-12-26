//! Format: Kodak Photo CD differential image levels.
//! Role: Expands Image Pac predictors and applies signed Huffman-coded row corrections.
//
#global #[Swag.StrictSafety]
#global namespace Pcd

using Swag, Core, Core.Errors

private const BaseWidth   = 768_u64
private const BaseHeight  = 512_u64
private const BaseSector  = 96_u64
private const Table4      = 388_u64
private const Data4       = 389_u64
private const Stop4Offset = 0x0E03
private const RowSync     = 0xFFFFFE_u32
private const MaxCodeBits = 16

private struct PlaneView
{
    #[Swag.View]
    y, cb, cr: [..] u8
}

private struct Planes
{
    bytes:         Array!{u8}
    width, height: u64
}

private struct HuffmanLookup
{
    values: Array!{u16}
    bits:   u32
}

internal struct BitReader
{
    source: [..] const u8
    offset: u64
    window: u32
    bits:   u32
}

impl BitReader
{
    #[Swag.Inline]
    mtd fill(count: u32) fail
    {
        while .bits < count
        {
            if .offset == .source.count
            {
                fail InvalidFormatError{"Photo CD Huffman stream is truncated"}
            }

            .window = (.window << 8) | .source[.offset]
            .offset += 1
            .bits   += 8
        }
    }

    #[Swag.Inline]
    mtd read(count: u32)->u32 fail
    {
        try .fill(count)
        let result = (.window >> (.bits - count)) & ((1_u32 << count) - 1)
        .bits -= count
        return result
    }
}

private func newPlanes(width, height: u64)->Planes
{
    var result = Planes{width: width, height: height}
    let size   = width * height * 3 / 2
    result.bytes.resizeUninitialized(size)
    return #move result
}

impl Planes
{
    mtd view()->PlaneView
    {
        let luma   = .width * .height
        let chroma = luma / 4
        let bytes  = .bytes.toSlice()
        return {bytes[until luma], bytes[luma until luma + chroma], bytes[luma + chroma until luma + 2 * chroma]}
    }
}

private func readBasePlanes(source: [..] const u8)->Planes
{
    var planes = newPlanes(BaseWidth, BaseHeight)
    let target = planes.view()
    for i in BaseHeight / 2
    {
        const Half = BaseWidth / 2
        let row = source[i * BaseWidth * 3 until (i + 1) * BaseWidth * 3]
        Slice.copy(target.y[i * BaseWidth * 2 until (i + 1) * BaseWidth * 2], row[0 until BaseWidth * 2])
        Slice.copy(target.cb[i * Half until (i + 1) * Half], row[BaseWidth * 2 until BaseWidth * 2 + Half])
        Slice.copy(target.cr[i * Half until (i + 1) * Half], row[BaseWidth * 2 + Half until BaseWidth * 3])
    }

    return #move planes
}

private func upscalePlane(source: [..] const u8, target: [..] u8, width, height: u64)
{
    let stride = width * 2
    for y in height
    {
        let next  = y + 1 < height ? y + 1 : y
        let row0  = source[y * width until y * width + width]
        let row1  = source[next * width until next * width + width]
        let dest0 = target[2 * y * stride until 2 * y * stride + stride]
        let dest1 = target[(2 * y + 1) * stride until (2 * y + 1) * stride + stride]
        for x in width
        {
            let right = Math.min(x + 1, width - 1)
            let a     = cast(u32, row0[x])
            let b     = cast(u32, row0[right])
            let c     = cast(u32, row1[x])
            let d     = cast(u32, row1[right])
            dest0[x * 2]     = cast(u8, a)
            dest0[x * 2 + 1] = cast(u8, (a + b + 1) >> 1)
            dest1[x * 2]     = cast(u8, (a + c + 1) >> 1)
            dest1[x * 2 + 1] = cast(u8, (a + b + c + d + 2) >> 2)
        }
    }
}

private func upscale(source: *Planes)->Planes
{
    let from   = source.view()
    var result = newPlanes(source.width * 2, source.height * 2)
    let target = result.view()
    upscalePlane(from.y, target.y, source.width, source.height)
    upscalePlane(from.cb, target.cb, source.width / 2, source.height / 2)
    upscalePlane(from.cr, target.cr, source.width / 2, source.height / 2)
    return #move result
}

private func readLookup(source: [..] const u8, result: *HuffmanLookup)->u64 fail
    where ends result.values
{
    if not source.count
    {
        fail InvalidFormatError{"Photo CD Huffman tables are truncated"}
    }

    let count = cast(u64, source[0]) + 1
    let size  = count * 4 + 1
    if size > source.count
    {
        fail InvalidFormatError{"Photo CD Huffman table entries are truncated"}
    }

    var maxBits = 1_u32
    for entry in count
    {
        maxBits = Math.max(maxBits, cast(u32, source[1 + entry * 4]) + 1)
    }

    if maxBits > MaxCodeBits
    {
        fail InvalidFormatError{"Photo CD Huffman code length exceeds sixteen bits"}
    }

    result.bits = maxBits
    result.values.resize(1_u64 << maxBits)
    let lookup = result.values.toSlice()
    for entry in count
    {
        let item = source[1 + entry * 4 until 5 + entry * 4]
        let bits = cast(u32, item[0]) + 1
        let code = (cast(u32, item[1]) << 8) | item[2]
        if code & ((1_u32 << (MaxCodeBits - bits)) - 1)
        {
            fail InvalidFormatError{"Photo CD Huffman code is not left-aligned"}
        }

        let span   = 1_u32 << (maxBits - bits)
        let prefix = code >> (MaxCodeBits - maxBits)
        let data   = cast(u16, (cast(u32, item[3]) << 8) | bits)
        for i in span
        {
            if lookup[prefix + i]
            {
                fail InvalidFormatError{"Photo CD Huffman table contains overlapping prefixes"}
            }

            lookup[prefix + i] = data
        }
    }

    return size
}

private func applyRows(encoded: [..] const u8, tables: [..] const HuffmanLookup, planes: *Planes) fail
{
    var reader     = BitReader{source: encoded}
    let components = planes.view()
    let width      = planes.width
    let height     = planes.height
    var rows: [3] u64
    while true
    {
        if (try reader.read(24)) != RowSync
        {
            fail InvalidFormatError{"Photo CD Huffman row has no synchronization marker"}
        }

        let header = try reader.read(16)
        let plane  = header >> 14
        let row    = cast(u64, (header >> 1) & 0x1FFF)
        if row == height
        {
            break
        }

        var target    = components.y
        var scanWidth = width
        var rowIndex  = row
        var table     = 0_u64
        if plane != 0
        {
            if plane < 2 or tables.count < 3 or (row & 1)
            {
                fail InvalidFormatError{"Photo CD Huffman row identifies an invalid component"}
            }

            table     = plane - 1
            target    = plane == 2 ? components.cb : components.cr
            scanWidth /= 2
            rowIndex  /= 2
        }

        if row >= height or rowIndex != rows[table]
        {
            fail InvalidFormatError{"Photo CD Huffman rows are out of sequence"}
        }

        rows[table] += 1
        let output = target[scanWidth * rowIndex until scanWidth * (rowIndex + 1)]
        let lookup = tables[table].values.toSlice()
        let want   = tables[table].bits
        let mask   = (1_u32 << want) - 1
        for x in scanWidth
        {
            try reader.fill(want)
            let item = lookup[(reader.window >> (reader.bits - want)) & mask]
            let len  = cast(u32, item & 0xFF)
            if not len
            {
                fail InvalidFormatError{"Photo CD Huffman stream contains an unknown symbol"}
            }

            reader.bits -= len
            let delta = cast(s32, (item >> 8) ^ 0x80) - 0x80
            output[x] = cast(u8, Math.clamp(cast(s32, output[x]) + delta, 0, 255))
        }
    }

    if rows[0] != height or (tables.count == 3 and (rows[1] != height / 2 or rows[2] != height / 2))
    {
        fail InvalidFormatError{"Photo CD Huffman component is missing rows"}
    }
}

private func applyDeltas(buffer: [..] const u8, tableSector, streamSector, count: u64, planes: *Planes) fail
{
    let stream = streamSector * SectorBytes
    let table  = tableSector * SectorBytes
    if stream >= buffer.count or table >= stream
    {
        fail InvalidFormatError{"Photo CD differential level has invalid sector offsets"}
    }

    var lookups: [3] HuffmanLookup
    let source = buffer[table until stream]
    var cursor:  u64
    for i in count
    {
        let decoded = try readLookup(source[cursor to], ref lookups[i])
        cursor += decoded
    }

    try applyRows(buffer[stream until buffer.count], lookups[until count], planes)
}

internal func readEnhanced(buffer: [..] const u8, level: u32)->Array!{u8} fail
{
    var base   = readBasePlanes(buffer[BaseSector * SectorBytes to])
    var planes = upscale(ref base)
    try applyDeltas(buffer, Table4, Data4, 1, ref planes)
    if level == 4
    {
        var larger = upscale(ref planes)
        let stop4  = (cast(u64, buffer[Stop4Offset]) << 8) | buffer[Stop4Offset + 1]
        if stop4 < Data4
        {
            fail InvalidFormatError{"Photo CD Base4 ending sector is invalid"}
        }

        try applyDeltas(buffer, stop4 + 12, stop4 + 14, 3, ref larger)
        planes = #move larger
    }

    var packed: Array!{u8}
    let width = planes.width
    let size  = width * planes.height * 3 / 2
    packed.resizeUninitialized(size)
    let output = packed.toSlice()
    let source = planes.view()
    for i in planes.height / 2
    {
        let half  = width / 2
        let group = output[i * width * 3 until (i + 1) * width * 3]
        Slice.copy(group[0 until width * 2], source.y[i * width * 2 until (i + 1) * width * 2])
        Slice.copy(group[width * 2 until width * 2 + half], source.cb[i * half until (i + 1) * half])
        Slice.copy(group[width * 2 + half until width * 3], source.cr[i * half until (i + 1) * half])
    }

    return #move packed
}
